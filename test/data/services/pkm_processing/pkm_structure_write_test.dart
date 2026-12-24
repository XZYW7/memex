import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/pkm_processing/pkm_store.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:path/path.dart' as p;

const _uid = 'structure-test';
const _main = 'Areas/Outdoors.md';
const _topic = 'Areas/Climbing.md';
const _other = 'Areas/Birds.md';
const _header = '<!-- memex-outline:v1 synthetic -->\n';
const _overview = '${_header}Overview';
const _handwriting = '\ufeff# Outdoor notes\r\nMy own text  \r\n';
const _id = '0123456789abcdef0123456789abcdef';
String _hash(String value) => sha256.convert(utf8.encode(value)).toString();
PkmSource _diary(String text) => PkmSource(
    key: 'notion:$_id',
    date: '2026-01-02',
    title: 'Outdoor notes',
    text: text,
    revision: _hash(text),
    url: 'https://www.notion.so/$_id');
PkmProposal _proposal(String text) =>
    PkmProposal(path: _main, body: text, insight: '');

void main() {
  late Directory temp;
  late FileSystemService fs;
  late PkmStore store;
  late File journal;
  File file(String path) => File(p.join(fs.getPkmPath(_uid), path));
  Future<void> seed(String path, String text) async {
    await file(path).parent.create(recursive: true);
    await file(path).writeAsString(text);
  }

  Future<void> commit(
          String? before, String after, Map<String, String> children,
          {String path = _main, bool Function()? stop}) =>
      store.commitStructure(
          path: path,
          before: before,
          after: after,
          children: children,
          stopped: stop ?? () => false);
  final conflict = throwsA(isA<PkmConflictException>());

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('memex-structure-');
    fs = FileSystemService.detached(dataRoot: temp.path);
    store = PkmStore(fs, _uid);
    journal =
        File(p.join(fs.getSystemPath(_uid), 'pkm-structure-pending-v1.json'));
  });
  tearDown(() => temp.delete(recursive: true));

  test(
      'moving an intact block preserves ownership on incremental edits and reload',
      () async {
    await seed(_main, _handwriting);
    final original = _diary('summit');
    await store.apply(original, _proposal('summit'));
    final old = (await store.structureSnapshot())[_main]!;
    expect(old, startsWith(_handwriting));
    final child = _header + old.substring(_handwriting.length);
    const parent = '$_handwriting\n$_overview';
    final other = PkmStore(fs, _uid);
    await other.load();
    await commit(old, parent, {_topic: child});
    expect(store.diarySection(original.key)?.path, _topic);
    expect(await file(_main).readAsBytes(), utf8.encode(parent));
    expect(await file(_topic).readAsString(), child);
    await other.apply(_diary('alpine'), _proposal('alpine'));
    await store.load();
    expect(store.diarySection(original.key)?.path, _topic);
    expect(store.revisionFor(original.key), _hash('alpine'));
    expect(await file(_topic).readAsString(), contains('alpine'));
    expect(await file(_topic).readAsString(), isNot(contains('summit')));
    expect(await file(_main).readAsBytes(), utf8.encode(parent));
    expect(await journal.exists(), isFalse);
  });

  test(
      'rejects dropped, changed, duplicated and invented sources before creating files',
      () async {
    await store.apply(_diary('summit'), _proposal('summit'));
    final old = (await store.structureSnapshot())[_main]!;
    await expectLater(commit(old, _overview, {}), conflict);
    await expectLater(
        commit(old, _overview, {_topic: old.replaceFirst('summit', 'EDIT')}),
        conflict);
    await expectLater(
        commit(old, _overview, {_topic: old, _other: old}), conflict);
    await expectLater(commit(null, old, {}, path: _other), conflict);
    await seed(_other, 'manual <!-- fact_id: old-card -->');
    final other = (await store.structureSnapshot())[_other]!;
    await expectLater(commit(other, _overview, {}), conflict);
    expect(await file(_main).readAsString(), old);
    expect(await file(_topic).exists(), isFalse);
    expect(await journal.exists(), isFalse);
  });

  test(
      'unsafe, malformed and duplicate notes stay protected while siblings are available',
      () async {
    await store.apply(_diary('summit'), _proposal('summit'));
    final old = await file(_main).readAsString();
    await seed(_topic, old);
    await seed(_other, old.replaceFirst('summit', 'hand edited'));
    await seed('Areas/Broken.md', old.split('<!-- /memex-pkm:').first);
    await seed('Elsewhere/Keep.md', 'foreign');
    await seed('Areas/Good.md', 'good');
    await file('Areas/Binary.md').writeAsBytes([0xff, 0xff]);
    await file('Areas/Large.md').create();
    final handle = await file('Areas/Large.md').open(mode: FileMode.write);
    await handle.truncate(10 * 1024 * 1024 + 1);
    await handle.close();
    expect(await store.structureSnapshot(), {'Areas/Good.md': 'good'});
    await expectLater(commit(old, '$_overview\n$old', {}), conflict);
    await commit('good', '$_overview\ngood', {}, path: 'Areas/Good.md');
    expect(await file('Areas/Good.md').readAsString(), endsWith('good'));
  });

  test(
      'only new siblings are allowed and an existing document cannot be clobbered',
      () async {
    await seed(_main, 'parent');
    await seed(_other, 'existing');
    for (final child in [
      _main,
      _other,
      'Areas/BIRDS.md',
      'Resources/Birds.md',
      '../escaped.md',
      'Areas/../Other.md',
      'Areas/.hidden.md'
    ]) {
      await expectLater(
          commit('parent', _overview, {child: '$_header child'}), conflict);
    }
    await expectLater(commit(null, _overview, {}), conflict);
    await expectLater(
        commit('parent', _overview, {_topic: 'X', 'Areas/CLIMBING.md': 'Y'}),
        conflict);
    await seed(_main, 'changed by human');
    await expectLater(commit('parent', _overview, {_topic: 'X'}), conflict);
    expect(await file(_main).readAsString(), 'changed by human');
    expect(await file(_other).readAsString(), 'existing');
    expect(await file(_topic).exists(), isFalse);
    await commit(null, 'navigation', {}, path: 'Resources/Memex 知识导航.md');
    expect(await file('Resources/Memex 知识导航.md').readAsString(), 'navigation');
  });

  test(
      'cancellation after publishing a child rolls back only transaction-owned bytes',
      () async {
    await seed(_main, 'parent');
    String? pending;
    for (final edited in [false, true]) {
      await expectLater(
          commit('parent', _overview, {
            _topic: '$_header private passage',
            _other: '$_header second'
          }, stop: () {
            if (!file(_topic).existsSync()) return false;
            pending = journal.readAsStringSync();
            if (edited) file(_topic).writeAsStringSync('new handwriting');
            return true;
          }),
          conflict);
      expect(pending, isNotNull);
      expect(pending, isNot(contains('private passage')));
      expect(await file(_topic).exists(), edited);
      if (edited) expect(await file(_topic).readAsString(), 'new handwriting');
      expect(await file(_main).readAsString(), 'parent');
      expect(await file(_other).exists(), isFalse);
      expect(await journal.exists(), isFalse);
    }
  });

  test('a backup requested mid-split waits for all children and their parent',
      () async {
    await seed(_main, 'parent');
    Future<List<Object>>? backup;
    await commit('parent', _overview,
        {_topic: '$_header child', _other: '$_header other'}, stop: () {
      if (file(_topic).existsSync()) {
        backup ??= PkmStore.withStableSnapshot(() async => <Object>[
              await file(_main).readAsString(),
              await file(_topic).exists(),
              await file(_other).exists(),
              await journal.exists()
            ]);
      }
      return false;
    });
    expect(await backup!, [_overview, true, true, false]);
  });

  test(
      'restart rolls back exact children only before parent commit, never while reading for chat',
      () async {
    const generated = '$_header child';
    for (final parent in ['parent', _overview, 'owner edit']) {
      await seed(_main, parent);
      await seed(_topic, generated);
      await seed(_other, 'owner edit');
      await journal.parent.create(recursive: true);
      await journal.writeAsString(jsonEncode({
        'path': _main,
        'before': _hash('parent'),
        'after': _hash(_overview),
        'children': {_topic: _hash(generated), _other: _hash(generated)}
      }));
      await store.load(cancelled: () => false);
      final archived = await PkmStore.withStableSnapshot(() async =>
          [await journal.exists(), await file(_main).readAsString()]);
      expect(archived, [true, parent]);
      expect(await journal.exists(), isTrue);
      expect(await file(_topic).exists(), isTrue);
      await PkmStore(fs, _uid).load();
      expect(await file(_main).readAsString(), parent);
      expect(await file(_topic).exists(), parent != 'parent');
      expect(await file(_other).readAsString(), 'owner edit');
      expect(await journal.exists(), isFalse);
    }
  });
}
