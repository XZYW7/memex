import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/file_operation_service.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/pkm_processing/pkm_store.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:path/path.dart' as p;

const _uid = 'isolated';
const _target = 'Areas/Topic.md';
const _fact = '2026/01/02.md#ts_3';
const _page = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
PkmSource _source(
        {String revision = 'a',
        bool diary = false,
        String? url,
        String? key}) =>
    PkmSource(
        key: key ?? (diary ? 'notion:$_page' : 'card:$_fact'),
        date: '2026-01-02',
        title: 'Mountains',
        text: 'Hiking',
        revision: revision * 64,
        factId: diary ? null : _fact,
        url: diary ? (url ?? 'https://www.notion.so/$_page') : null);
PkmProposal _proposal(
        {String path = _target,
        String body = 'New text',
        String insight = 'An idea'}) =>
    PkmProposal(path: path, body: body, insight: insight);

void main() {
  late Directory temp;
  late FileSystemService fs;
  late PkmStore store;
  File file([String path = _target]) => File(p.join(fs.getPkmPath(_uid), path));
  Future<void> seed(String path, String text) async {
    final f = file(path);
    await f.parent.create(recursive: true);
    await f.writeAsString(text);
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('memex-pkm-store-');
    fs = FileSystemService.detached(dataRoot: temp.path);
    store = PkmStore(fs, _uid);
  });
  tearDown(() => temp.delete(recursive: true));

  test('load is read-only, detached changes refresh its cache only', () async {
    final ops = FileOperationService.instance;
    final previous = ops.onFileChanged;
    final events = <String>[];
    ops.onFileChanged = (file, kind, {oldFilePath}) => events.add(kind);
    addTearDown(() => ops.onFileChanged = previous);
    await store.load();
    expect(await Directory(fs.getPkmPath(_uid)).exists(), isFalse);
    expect(await fs.getRecentPkmFiles(_uid), isEmpty);
    final card = _source();
    await store.apply(card, _proposal());
    final first = await file().readAsString();
    expect(first, contains('<!-- fact_id: $_fact -->'));
    expect(first, contains('AI 推测'));
    expect(store.hasFact(_fact), isTrue);
    expect(store.revisionFor(card.key), card.revision);
    expect((await fs.getRecentPkmFiles(_uid)).single['path'], _target);
    expect(events, isEmpty);
    // No queue metadata survives a simulated restart, just the Markdown.
    final reopened = PkmStore(fs, _uid);
    await reopened.load();
    expect(reopened.revisionFor(card.key), card.revision);
    await reopened.apply(
        card, _proposal(path: 'Projects/Other.md', body: 'retry'));
    expect(await file().readAsString(), first);
    expect(await file('Projects/Other.md').exists(), isFalse);
  });

  test('replace exactly one section, preserving adjacent sources and user text',
      () async {
    const original = '\ufeff# My topic\r\n\r\nHandwriting  \r\n';
    await seed(_target, original);
    await store.load();
    final diary = _source(diary: true);
    await store.apply(diary, _proposal(body: 'Diary evidence'));
    final first = await file().readAsString();
    expect(first, contains('[2026-01-02](https://www.notion.so/$_page)'));
    expect(first, isNot(contains('fact_id')));
    await store.apply(_source(), _proposal(body: 'Card version one'));
    await file().writeAsString('\nHandwritten tail', mode: FileMode.append);
    final changed = _source(revision: 'b');
    await store.apply(changed,
        _proposal(body: 'Card version two', path: 'Resources/Discard.md'));
    final after = await file().readAsString();
    expect(after, startsWith(first));
    expect(after, endsWith('\nHandwritten tail'));
    expect(after, contains('Card version two'));
    expect(after, isNot(contains('Card version one')));
    expect((await file().readAsBytes()).take(utf8.encode(original).length),
        utf8.encode(original));
    expect(await file('Resources/Discard.md').exists(), isFalse);
    await store.load();
    expect(store.revisionFor(diary.key), diary.revision);
    expect(store.revisionFor(changed.key), changed.revision);
  });

  test('a hand edit before or after reload conflicts instead of being lost',
      () async {
    final diary = _source(diary: true);
    await store.load();
    await store.apply(diary, _proposal());
    final edited =
        (await file().readAsString()).replaceFirst('New text', 'Human edit');
    await file().writeAsString(edited);
    Future<void> update() =>
        store.apply(_source(diary: true, revision: 'c'), _proposal());
    await expectLater(update(), throwsA(isA<PkmConflictException>()));
    await store.load();
    expect(() => store.revisionFor(diary.key),
        throwsA(isA<PkmConflictException>()));
    await expectLater(update(), throwsA(isA<PkmConflictException>()));
    expect(await file().readAsString(), edited);
  });

  test('duplicate or truncated managed sections cannot be overwritten',
      () async {
    final card = _source();
    await store.apply(card, _proposal());
    final contents = await file().readAsString();
    await seed('Areas/Copy.md', contents);
    await store.load();
    expect(() => store.revisionFor(card.key),
        throwsA(isA<PkmConflictException>()));
    await expectLater(
        store.apply(card, _proposal()), throwsA(isA<PkmConflictException>()));
    await file('Areas/Copy.md').delete();
    await file().writeAsString(contents.split('<!-- /memex-pkm:').first);
    await store.load();
    expect(() => store.revisionFor(card.key),
        throwsA(isA<PkmConflictException>()));
  });

  test(
      'catalog prefers the original source, includes related paths and stays bounded',
      () async {
    await seed('Areas/Source.md', 'Original evidence <!--fact_id:$_fact-->');
    await seed(
        'Resources/Mountains.md', 'Hiking notes [source](fact:old-link)');
    await seed('Projects/A.md', '[source](fact:2025%2F12%2F31.md%23ts_9)');
    await seed('.hidden/Private.md', '<!-- fact_id: private -->');
    for (var i = 0; i < 12; i++) {
      await seed('Archives/Topic $i.md', 'Mountains ${'quote "text" ' * 100}');
    }
    await store.load();
    expect(store.hasFact(_fact), isTrue);
    expect(store.hasFact('old-link'), isTrue);
    expect(store.hasFact('2025/12/31.md#ts_9'), isTrue);
    expect(store.hasFact('private'), isFalse);
    final context = store.contextFor(_source());
    expect(context.keys.first, 'Areas/Source.md');
    expect(context.values.first, contains('Original evidence'));
    expect(context['Resources/Mountains.md'], contains('Hiking notes'));
    expect(context, hasLength(15));
    expect(jsonEncode(context).length, lessThanOrEqualTo(5500));
  });

  test(
      'paths, generated annotations, links and inconsistent identities are rejected',
      () async {
    await store.load();
    for (final path in [
      '../secret.md',
      '/Areas/page.md',
      'Areas/../secret.md',
      'Areas//A.md',
      'Areas/.hidden.md',
      'Areas/A.md:other',
      'Areas/CON.md',
      'C:/folder/page.md',
      r'Areas\..\file.md',
      'tmp/page.md',
      'Areas/demo.json',
      'Resources/%2e%2e/tmp.md',
      '项目/new.md'
    ]) {
      await expectLater(
          store.apply(_source(), _proposal(path: path)), throwsFormatException,
          reason: path);
    }
    expect(PkmStore.validPath('项目/已有.md', existing: true), isTrue);
    for (final value in [
      '<!-- fact_id: fake -->',
      '<!-- /memex-pkm:v1 -->',
      'fact:fake',
      '[example](https://example.org)',
      'https://bad.example',
      '2026/01/02.md#ts_99',
      '<img src=x>',
      '\x00'
    ]) {
      await expectLater(store.apply(_source(), _proposal(body: value)),
          throwsFormatException);
      await expectLater(store.apply(_source(), _proposal(insight: value)),
          throwsFormatException);
    }
    await expectLater(store.apply(_source(key: 'card:wrong'), _proposal()),
        throwsFormatException);
    await expectLater(
        store.apply(_source(diary: true, url: 'https://example.org/$_page'),
            _proposal()),
        throwsFormatException);
    expect(await file().exists(), isFalse);
  });

  test('a directory link cannot redirect a proposal outside PKM', () async {
    final outside = await Directory(p.join(temp.path, 'elsewhere')).create();
    final root = await Directory(fs.getPkmPath(_uid)).create(recursive: true);
    final link = Link(p.join(root.path, 'Areas'));
    try {
      await link.create(outside.path);
    } on FileSystemException {
      if (!Platform.isWindows) rethrow;
      final result = await Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'New-Item -ItemType Junction -Path $env:MEMEX_LINK -Target $env:MEMEX_TARGET -ErrorAction Stop'
      ], environment: {
        'MEMEX_LINK': link.path,
        'MEMEX_TARGET': outside.path
      });
      expect(result.exitCode, 0);
    }
    await store.load();
    await expectLater(store.apply(_source(), _proposal()),
        throwsA(isA<PkmConflictException>()));
    expect(await outside.list().isEmpty, isTrue);
  });

  test(
      'concurrent store instances cannot duplicate one source across two paths',
      () async {
    final other = PkmStore(fs, _uid);
    await store.load();
    await other.load();
    final card = _source();
    await Future.wait([
      store.apply(card, _proposal()),
      other.apply(card, _proposal(path: 'Projects/Other.md')),
    ]);
    expect(await fs.getRecentPkmFiles(_uid), hasLength(1));
    await other.load();
    expect(other.revisionFor(card.key), card.revision);
  });

  test('check cancellation immediately before rename and clean temporary data',
      () async {
    await store.load();
    await expectLater(
        store.apply(_source(), _proposal(), guard: () async {
          expect(await file().parent.list().length, 1);
          throw const PkmConflictException();
        }),
        throwsA(isA<PkmConflictException>()));
    expect(await file().exists(), isFalse);
    expect(await file().parent.list().isEmpty, isTrue);
  });
}
