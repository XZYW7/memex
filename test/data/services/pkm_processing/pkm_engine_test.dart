import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/notion_diary/diary_cache.dart';
import 'package:memex/data/services/notion_diary/legacy_diary_match.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/data/services/pkm_processing/pkm_engine.dart';
import 'package:memex/data/services/pkm_processing/pkm_sources.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:path/path.dart' as p;

const uid = 'sample';
const cardId = '2026/05/03.md#ts_1';
const day = '2026-05-02';
const one = '11111111111111111111111111111111';
DiaryEntry entry(String body,
        {String id = one, bool shared = false, String title = day}) =>
    (
      page: DiaryPage(
          id: id,
          date: day,
          edited: '',
          title: title,
          shared: shared,
          parentId: 'root'),
      text: body
    );
PkmProposal note(String content) =>
    PkmProposal(path: 'Areas/Study.md', body: content, insight: 'Observation');
void main() {
  late Directory temp;
  late FileSystemService fs;
  late File output;
  late List<DiaryEntry> entries;
  late PkmWorker worker;
  late List<String> calls;
  late bool stopped;
  late bool current;
  Future<void> put(String id, String text,
      {String tag = 'Study',
      String status = 'completed',
      bool deleted = false}) async {
    final file = File(fs.getCardPath(uid, id));
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode({
      'fact_id': id,
      'fact': text,
      'tags': [tag],
      'timestamp': 0,
      'title': 'Study',
      'status': status,
      'deleted': deleted,
      'insight': {'text': 'original'},
      'comments': [
        {'id': '1', 'content': 'author note', 'is_ai': false},
        {'id': '2', 'content': 'bot text', 'is_ai': true}
      ]
    }));
  }

  Future<PkmProgress> run() =>
      PkmEngine(fs, uid, worker: worker, retryDelay: Duration.zero).run(
          diaries: entries,
          stopped: () => stopped,
          currentDiary: (_) => current,
          onProgress: (_) {});
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('memex-processing-');
    fs = FileSystemService.detached(dataRoot: temp.path);
    output = File(p.join(fs.getPkmPath(uid), 'Areas', 'Study.md'));
    calls = [];
    stopped = false;
    current = true;
    entries = [entry('first')];
    worker = (source, context, attempt) async {
      calls.add(source.key);
      return note(source.text);
    };
  });
  tearDown(() async => temp.delete(recursive: true));

  test(
      'historical and incremental runs share chronological, source-keyed writes',
      () async {
    await put(cardId, 'third');
    await put('2026/05/01.md#ts_1', 'earliest');
    await put('2026/05/02.md#ts_2', 'pending', status: 'processing');
    await put('2026/05/02.md#ts_3', 'removed', deleted: true);
    await put('2026/05/02.md#ts_4', 'old import', tag: 'Notion');
    entries.add(
        entry('wrong author', shared: true, title: '20260502-檬', id: '2' * 32));
    entries.add(entry('unsigned', shared: true, title: day, id: '3' * 32));
    final r = await run();
    expect([r.cards, r.diaries, r.saved, r.failed], [2, 1, 3, 0]);
    expect(calls, ['card:2026/05/01.md#ts_1', 'notion:$one', 'card:$cardId']);
    final first = await output.readAsString();
    expect(first, contains('author note'));
    expect(first, isNot(contains('bot text')));
    expect(first, contains('https://www.notion.so/$one'));
    expect((await fs.readCardFile(uid, cardId))?.insight?.text, 'original');
    calls.clear();
    expect((await run()).skipped, 3);
    expect(calls, isEmpty);
    entries = [entry('replacement')];
    await put(cardId, 'new card body');
    expect((await run()).saved, 2);
    expect(calls, ['notion:$one', 'card:$cardId']);
    final edited = await output.readAsString();
    expect(edited, isNot(contains('first')));
    expect(edited, isNot(contains('third')));
    expect('<!-- memex-pkm:v1'.allMatches(edited), hasLength(3));
    expect(edited, contains('new card body'));
    expect(edited, contains('replacement'));
    expect(edited, contains('earliest'));
  });

  test('known facts are baselined; manual edits and deletions are protected',
      () async {
    await put(cardId, 'existing');
    await output.parent.create(recursive: true);
    const manual = 'user writing\n<!-- fact_id: $cardId -->';
    await output.writeAsString(manual);
    final r = await run();
    expect(r.skipped, 1);
    expect(calls, ['notion:$one']);
    final changed =
        (await output.readAsString()).replaceFirst('first', 'personal edit');
    await output.writeAsString(changed);
    entries = [entry('subsequent change')];
    final conflict = await run();
    expect(conflict.error, 'conflict');
    expect(await output.readAsString(), changed);
    await output.writeAsString(manual);
    expect((await run()).error, 'conflict');
    expect(await output.readAsString(), manual);
  });

  test('failed source retries have a limit; only failures rerun after restart',
      () async {
    await put(cardId, 'second');
    worker = (s, c, i) async {
      calls.add(s.key);
      if (s.isDiary) throw const SocketException('offline');
      return note('card');
    };
    final r = await run();
    expect([r.failed, r.saved, r.done], [1, 1, 2]);
    expect(calls, hasLength(4));
    calls.clear();
    worker = (s, c, i) async {
      calls.add(s.key);
      return note('new note');
    };
    expect((await run()).saved, 1);
    expect(calls, ['notion:$one']);
    expect((await run()).skipped, 2);
    expect(calls, hasLength(1));
  });

  test(
      'identical old Notion imports keep their fact reference until the page changes',
      () async {
    final id = legacyDiaryId(entries.single.page)!;
    final file = File(fs.getCardPath(uid, id));
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode({
      'fact_id': id,
      'fact': 'first',
      'title': day,
      'tags': ['Notion'],
      'timestamp': 0,
      'status': 'completed',
      'ui_configs': [
        {
          'template_id': 'classic_card',
          'data': {'content': 'first'}
        }
      ]
    }));
    await output.parent.create(recursive: true);
    await output.writeAsString('Original note <!-- fact_id: $id -->');
    final result = await run();
    expect([result.total, result.skipped, result.failed], [1, 1, 0]);
    expect(calls, isEmpty);
    entries = [entry('edited')];
    expect((await run()).saved, 1);
    expect(calls, ['notion:$one']);
    expect((await output.readAsString()), startsWith('Original note'));
  });

  test(
      'changed segments get a complete replacement, and an empty suggestion is held for review',
      () async {
    entries = [entry('x' * 8500 + 'old ending')];
    worker = (s, c, i) async =>
        note(s.text.startsWith('x') ? 'original finding' : 'previous result');
    expect((await run()).saved, 1);
    entries = [entry('x' * 8500 + 'edited ending')];
    worker = (s, c, i) async {
      calls.add(s.text);
      expect(s.replacing, isTrue);
      expect(c['Areas/Study.md'], isEmpty);
      return note(
          s.text.startsWith('x') ? 'original finding' : 'updated result');
    };
    expect((await run()).saved, 1);
    expect(calls, hasLength(2));
    final replaced = await output.readAsString();
    expect(replaced, contains('original finding'));
    expect(replaced, contains('updated result'));
    expect(replaced, isNot(contains('previous result')));
    entries = [entry('new version')];
    worker = (s, c, i) async {
      calls.add(s.text);
      return null;
    };
    expect((await run()).error, 'conflict');
    expect((await run()).error, 'conflict');
    expect(calls, hasLength(3));
    expect(await output.readAsString(), replaced);
  });

  test('tool response after pause, disconnect or card edit is not applied',
      () async {
    worker = (s, c, i) async {
      stopped = true;
      return note('discard');
    };
    await run();
    expect(output.existsSync(), isFalse);
    stopped = false;
    worker = (s, c, i) async {
      current = false;
      return note('discard');
    };
    expect((await run()).failed, 1);
    expect(output.existsSync(), isFalse);
    entries = [];
    current = true;
    await put(cardId, 'x');
    worker = (s, c, i) async {
      await put(cardId, 'y');
      return note('discard');
    };
    expect((await run()).failed, 1);
    expect(output.existsSync(), isFalse);
  });

  test('segments remain lossless, skip is durable, no plaintext checkpoint',
      () async {
    final longText = "${'文' * 8499}🌱${'abc\n' * 2300}";
    final pieces = pkmSegments(longText).toList();
    expect(pieces.join(), longText);
    for (final part in pieces) {
      expect(part.length, lessThanOrEqualTo(8500));
      expect(utf8.decode(utf8.encode(part)), part);
    }
    entries = [entry(longText)];
    worker = (s, c, i) async {
      calls.add(s.text);
      return null;
    };
    expect((await run()).skipped, 1);
    // Each input is normalized once before computing its revision.
    expect(calls.join(), longText.trim());
    calls.clear();
    expect((await run()).skipped, 1);
    expect(calls, isEmpty);
    final checkpoint =
        await File(p.join(fs.getSystemPath(uid), 'pkm-processing-v1.json'))
            .readAsString();
    expect(checkpoint, isNot(contains('文')));
    expect(checkpoint, isNot(contains(one)));
    entries = [entry('different')];
    await run();
    expect(calls, ['different']);
  });
}
