import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/agent/skills/manage_pkm/pkm_processing_agent.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/pkm_processing/pkm_sources.dart';
import 'package:memex/data/services/pkm_processing/pkm_store.dart';
import 'package:memex/data/services/pkm_processing/pkm_structure_document.dart';
import 'package:memex/data/services/pkm_processing/pkm_structure_engine.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/pkm_structure.dart';
import 'package:path/path.dart' as p;

const _uid = 'outline-owner';
const _garden = 'Areas/种植 (记录).md';
const _other = 'Projects/书架.md';
const _id = '0123456789abcdef0123456789abcdef';
const _private = '手写记录，保留原文。';
const _synthesis = '阳台种植从播种到收获。';
const _preface = '# 阳台\n\n$_private\n\n';

PkmSource _source(String body) => PkmSource(
      key: 'notion:$_id',
      title: '种植观察',
      date: '2026-02-18',
      text: body,
      revision: pkmHash(body),
      url: 'https://www.notion.so/$_id',
    );

String _section(int i) => '## 第$i阶段\n\n观察点$i\n${'浇水\n' * 55}\n';
String get _longNote => _preface + List.generate(4, _section).join();

// Decode the URI targets only. Markdown outside them contains Unicode prose.
Iterable<String> _destinations(String markdown) => RegExp(r'\]\(([^()\n]+)\)')
    .allMatches(markdown)
    .map((match) => Uri.decodeComponent(match[1]!));

/// Return indices out of order so rendering must retain each topic's chronology.
PkmOutline _plan(PkmOutlineInput input) {
  if (!input.split) return const PkmOutline(summary: _synthesis);
  return PkmOutline(summary: _synthesis, groups: [
    PkmTopic(title: '播种', summary: '春天播种。', indices: [
      for (var i = input.units.length - 1; i >= 0; i--)
        if (i.isEven) i
    ]),
    PkmTopic(title: '收获', summary: '夏天收获。', indices: [
      for (var i = input.units.length - 1; i >= 0; i--)
        if (i.isOdd) i
    ]),
  ]);
}

void main() {
  late Directory root;
  late FileSystemService fs;
  late PkmStore store;
  late List<PkmOutlineInput> calls;
  late List<PkmStructureProgress> events;

  File file(String path) => File(p.join(fs.getPkmPath(_uid), path));
  Future<void> seed(String path, String text) async {
    await file(path).parent.create(recursive: true);
    await file(path).writeAsString(text);
  }

  Future<void> addSource(String text) => store.apply(_source(text),
      PkmProposal(path: _garden, body: text, insight: '猜测，不作事实依据。'));

  Future<PkmStructureProgress> run({
    String? path,
    bool automatic = false,
    Set<String> changed = const {},
    bool Function()? stopped,
    StructureWorker? planner,
  }) async {
    calls.clear();
    events.clear();
    return PkmStructureEngine(
      fs,
      _uid,
      worker: (input, attempt, cancel) async {
        calls.add(input);
        if (planner != null) return planner(input, attempt, cancel);
        return _plan(input);
      },
      retryDelay: Duration.zero,
    ).run(
        stopped: stopped ?? () => false,
        onProgress: events.add,
        automatic: automatic,
        path: path,
        changed: changed);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('memex-structure-engine-');
    fs = FileSystemService.detached(dataRoot: root.path);
    store = PkmStore(fs, _uid);
    calls = [];
    events = [];
  });
  tearDown(() => root.delete(recursive: true));

  test('a single requested article retains exact source bytes and handwriting',
      () async {
    await seed(_garden, _preface);
    await seed(_other, '自己组装书架。');
    await addSource('第一朵花开了。');
    final old = await file(_garden).readAsString();
    final result = await run(path: _garden);
    expect(result.failed, 0);
    expect(result.saved, 1);
    expect(events.last.running, isFalse);
    expect(calls.single.split, isFalse);
    final material = calls.single.units.join();
    expect(material, contains('第一朵花开了。'));
    for (final hidden in [_id, '猜测', '组装书架', 'memex-pkm', 'https://']) {
      expect(material, isNot(contains(hidden)));
    }
    final updated = StructureDocument.read(await file(_garden).readAsString());
    expect(updated.header, contains(_synthesis));
    expect(updated.body, old);
    expect(updated.current, isTrue);
    expect(await file(_other).readAsString(), '自己组装书架。');
    final snapshot = await store.structureSnapshot();
    await run(path: _garden);
    expect(calls, isEmpty);
    expect(await store.structureSnapshot(), snapshot);
  });

  test('automatic work is local and unchanged revisions survive a fresh engine',
      () async {
    await seed(_garden, _preface);
    await seed(_other, '组装书架。');
    await run(automatic: true);
    expect(calls, isEmpty);
    await run(automatic: true, changed: {_garden});
    expect(calls.single.units.single, contains(_private));
    final first = await file(_garden).readAsString();
    expect(StructureDocument.read(first).current, isTrue);
    await run(automatic: true, changed: {_garden});
    expect(calls, isEmpty);
    await file(_garden).writeAsString('观察花期。', mode: FileMode.append);
    await run(automatic: true);
    expect(calls.single.units.single, contains('观察花期'));
    final changed = StructureDocument.read(await file(_garden).readAsString());
    expect(changed.body, '$_preface观察花期。');
    expect(changed.current, isTrue);
    expect(_synthesis.allMatches(changed.header!), hasLength(1));
    final before = await file(_garden).readAsString();
    await run();
    expect(calls.single.units.single, contains('组装书架'));
    expect(await file(_garden).readAsString(), before);
    await run();
    expect(calls, isEmpty);
  });

  test(
      'dense notes split into navigable siblings and keep exactly one diary owner',
      () async {
    await seed(_garden, _longNote);
    await seed(_other, '留在原处。');
    await addSource('秋季再播种。');
    final progress = await run(automatic: true);
    expect(progress.failed, 0);
    expect(calls.single.split, isTrue);
    expect(calls.single.units, hasLength(5));
    expect(progress.created, 2);
    final catalog = await store.structureSnapshot();
    final parent = StructureDocument.read(catalog[_garden]!);
    expect(parent.body, _preface);
    expect(parent.childLinks, hasLength(2));
    expect(catalog[_other], '留在原处。');
    final children = catalog.keys
        .where((path) => !{_garden, _other, pkmNavigationPath}.contains(path))
        .toList();
    expect(children, hasLength(2));
    final bodies = <String>[];
    for (final path in children) {
      expect(p.posix.dirname(path), p.posix.dirname(_garden));
      expect(_destinations(parent.header!), contains(p.posix.basename(path)));
      final child = StructureDocument.read(catalog[path]!);
      expect(child.current, isTrue);
      expect(_destinations(child.header!), contains(p.posix.basename(_garden)));
      bodies.add(child.body);
    }
    for (var i = 0; i < 4; i++) {
      expect(_section(i).allMatches(bodies.join()), hasLength(1));
    }
    final even = bodies.singleWhere((s) => s.contains('观察点0'));
    expect(even.indexOf('观察点2'), greaterThan(even.indexOf('观察点0')));
    expect('https://www.notion.so/$_id'.allMatches(catalog.values.join()),
        hasLength(1));
    final owner = store.diarySection('notion:$_id')!.path;
    expect(children, contains(owner));
    expect(store.revisionFor('notion:$_id'), pkmHash('秋季再播种。'));
    await run(automatic: true);
    expect(calls, isEmpty);
    await addSource('秋季改为休耕。');
    await run(automatic: true, changed: {owner});
    expect(calls.single.units.join(), contains('秋季改为休耕'));
    final after = await store.structureSnapshot();
    expect(store.diarySection('notion:$_id')!.path, owner);
    expect(after[owner], isNot(contains('秋季再播种。')));
    expect(StructureDocument.read(after[owner]!).current, isTrue);
    for (final path in [
      _garden,
      _other,
      ...children.where((p) => p != owner)
    ]) {
      expect(after[path], catalog[path], reason: path);
    }
  });

  test('manual edits to a generated summary or navigation remain protected',
      () async {
    await seed(_garden, _preface);
    await run();
    final index = await file(pkmNavigationPath).readAsString();
    expect(StructureDocument.validIndex(index), isTrue);
    expect(_destinations(index), contains('../$_garden'));
    final edited =
        (await file(_garden).readAsString()).replaceFirst(_synthesis, '手写归纳。');
    await seed(_garden, edited);
    final manualIndex = '$index归档规则由本人维护。\n';
    await seed(pkmNavigationPath, manualIndex);
    await seed(_other, '新增书架。');
    final progress = await run();
    expect(calls.single.units.join(), contains('新增书架'));
    expect(progress.protected, greaterThan(0));
    expect(progress.error, 'conflict');
    expect(await file(_garden).readAsString(), edited);
    expect(await file(pkmNavigationPath).readAsString(), manualIndex);
  });

  test('no unsafe splitting in a document with fenced examples', () async {
    const fence = '\x60\x60\x60';
    final md = '$_preface$fence\n$_longNote\n$fence\n';
    await seed(_garden, md);
    await run();
    expect(calls.single.split, isFalse);
    expect(StructureDocument.read(await file(_garden).readAsString()).body, md);
  });

  test('cancelling during planning discards all pending writes', () async {
    await seed(_garden, _longNote);
    var cancelled = false;
    await run(
        stopped: () => cancelled,
        planner: (input, attempt, cancel) async {
          cancelled = true;
          return _plan(input);
        });
    expect(calls, hasLength(1));
    expect(await store.structureSnapshot(), {_garden: _longNote});
  });

  test('concurrent handwriting wins over the in-flight model proposal',
      () async {
    await seed(_garden, _longNote);
    final changed = '$_longNote\n稍后手动追加。';
    final result = await run(planner: (input, attempt, cancel) async {
      await seed(_garden, changed);
      return _plan(input);
    });
    expect(result.error, 'conflict');
    final notes = await store.structureSnapshot();
    notes.remove(pkmNavigationPath);
    expect(notes, {_garden: changed});
  });

  test('a failed proposal can be retried without rewriting a saved sibling',
      () async {
    await seed(_garden, _preface);
    await seed(_other, '书架。');
    final attempts = <int>[];
    final status = await run(planner: (input, attempt, cancel) async {
      if (input.units.join().contains('书架')) {
        attempts.add(attempt);
        throw PkmProcessingException.invalidProposal;
      }
      return _plan(input);
    });
    expect(attempts, [0, 1, 2]);
    expect(status.failed, 1);
    expect(status.error, 'model');
    final saved = await file(_garden).readAsString();
    expect(StructureDocument.read(saved).current, isTrue);
    expect(await file(_other).readAsString(), '书架。');
    final retry = await run();
    expect(retry.failed, 0);
    expect(calls.single.units.join(), contains('书架'));
    expect(await file(_garden).readAsString(), saved);
  });

  test(
      'model and timeout failures report safe codes and retain all source bytes',
      () async {
    await seed(_garden, _longNote);
    for (final entry in {
      'model': Exception('private input'),
      'timeout': TimeoutException('private input')
    }.entries) {
      final result = await run(
          path: _garden,
          planner: (input, attempt, cancel) async => throw entry.value);
      expect(result.error, entry.key);
      expect(result.failed, 1);
      expect(result.saved, 0);
      expect(result.created, 0);
      expect(await file(_garden).readAsString(), _longNote);
      expect(events.last.running, isFalse);
    }
  });
}
