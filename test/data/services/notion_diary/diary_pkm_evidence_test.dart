import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/notion_diary/diary_cache.dart';
import 'package:memex/data/services/notion_diary/diary_pkm_evidence.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/data/services/pkm_processing/pkm_sources.dart';
import 'package:memex/data/services/pkm_processing/pkm_store.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:path/path.dart' as p;

const _uid = 'isolated';
const _topic = 'Areas/旅行.md';

DiaryEntry _entry(int id, String day, {String? author, String text = '日记原文'}) =>
    (
      page: DiaryPage(
          id: id.toRadixString(16).padLeft(32, '0'),
          date: day,
          edited: '',
          title: author == null ? day : '${day.replaceAll('-', '')}-$author',
          shared: author != null,
          parentId: 'root'),
      text: text,
    );

void main() {
  late Directory temp;
  late FileSystemService files;
  late PkmStore store;
  File file(String path) => File(p.join(files.getPkmPath(_uid), path));
  Future<void> add(DiaryEntry entry, String path, String body) => store.apply(
      diarySource(entry)!,
      PkmProposal(path: path, body: body, insight: '未经核实的推测'));
  Future<String> check(List<DiaryEntry> entries) =>
      diaryPkmEvidence(files, _uid, entries, () => false);

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('memex-pkm-evidence-');
    files = FileSystemService.detached(dataRoot: temp.path);
    store = PkmStore(files, _uid);
    await store.load();
  });
  tearDown(() => temp.delete(recursive: true));

  test('counts scoped sources across months, never uses article previews',
      () async {
    final oct = _entry(1, '2026-10-01', author: '七');
    final nov = _entry(2, '2026-11-22');
    final dec = _entry(3, '2026-12-01');
    final other = _entry(4, '2026-09-09');
    await add(other, _topic, '不相关的九月摘录');
    await add(oct, _topic, '看到雪山');
    await add(nov, _topic, '另一篇记录');
    await add(dec, 'Projects/旧文.md', '旧版摘录');
    await file(_topic).writeAsString('\n私人手写段落', mode: FileMode.append);
    final before = await file(_topic).readAsBytes();
    final report = await check([
      oct,
      oct,
      nov,
      (page: dec.page, text: '修订后'),
      _entry(5, '2026-12-02'),
      _entry(6, '2026-10-02', author: '檬'),
    ]);
    expect(report, contains('共 4 篇，版本一致 2 篇（涉及 1 篇笔记）'));
    expect(report, contains('2026-10 1/1/0/0/0'));
    expect(report, contains('2026-11 1/1/0/0/0'));
    expect(report, contains('2026-12 2/0/1/0/1'));
    expect(report, contains('$_topic · 关联 2 篇'));
    expect(report, contains('看到雪山'));
    for (final hidden in [
      oct.page.id,
      'notion.so',
      '日记原文',
      '推测',
      '九月',
      '私人手写',
      '旧文',
      '旧版摘录'
    ]) {
      expect(report, isNot(contains(hidden)));
    }
    expect(await file(_topic).readAsBytes(), before);
  });

  test('edited sections and duplicate links are protected, not current',
      () async {
    final a = _entry(1, '2026-10-02');
    final b = _entry(2, '2026-10-03');
    await add(a, _topic, '原始段落');
    await add(b, 'Areas/第二篇.md', '重复段落');
    final note = file(_topic);
    await note.writeAsString(
        (await note.readAsString()).replaceFirst('原始段落', '手动修改'));
    await file('Areas/第二篇.md').copy(file('Areas/副本.md').path);
    final report = await check([a, b]);
    expect(report, contains('2026-10 2/0/0/2/0'));
    expect(report, isNot(contains('手动修改')));
    expect(report, isNot(contains('重复段落')));
    expect(await note.readAsString(), contains('手动修改'));
  });

  test('no evidence, cancellation and read failures do not fabricate counts',
      () async {
    final entry = _entry(1, '2026-10-02');
    expect(await check([]), contains('无法判断'));
    expect(await check([_entry(2, '2026-10-01', text: ' ')]), contains('无法判断'));
    expect(await check([entry]), contains('2026-10 1/0/0/0/1'));
    expect(await temp.list().isEmpty, isTrue);
    expect(await diaryPkmEvidence(files, '../unsafe', [entry], () => false),
        contains('覆盖情况未知'));
    await add(entry, _topic, '有效摘录');
    var calls = 0;
    expect(await diaryPkmEvidence(files, _uid, [entry], () => ++calls >= 4),
        isEmpty);
    final large = await file('Areas/过大.md').open(mode: FileMode.write);
    await large.truncate(10 * 1024 * 1024 + 1);
    await large.close();
    final report = await check([entry]);
    expect(report, contains('覆盖情况未知'));
    expect(report, isNot(contains('有效摘录')));
  });

  test('limits excerpts, redacts paths and secrets, represents later months',
      () async {
    final entries = [
      _entry(1, '2026-10-02', text: '长' * 25000),
      for (int i = 2; i <= 25; i++)
        _entry(i, '2026-11-${i.toString().padLeft(2, '0')}'),
      _entry(26, '2026-12-09'),
    ];
    await add(
        entries.first, 'Areas/${entries.first.page.id}.md', '密钥 ghp_example');
    for (int i = 1; i < 25; i++) {
      await add(entries[i], 'Areas/主题$i.md', '运动' * 100);
    }
    await add(entries.last, 'Projects/慢跑.md', '本月运动记录');
    final report = await check(entries);
    expect(report.length, lessThanOrEqualTo(2000));
    expect(report, contains('版本一致 26 篇'));
    expect(report, contains('2026-12 摘录「本月运动记录」'));
    expect(report, contains('路径已隐藏'));
    expect(report, isNot(contains(entries.first.page.id)));
    expect(report, isNot(contains('ghp_example')));
  });
}
