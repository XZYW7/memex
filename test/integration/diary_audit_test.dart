import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/notion_diary/diary_audit.dart';
import 'package:memex/data/services/notion_diary/legacy_diary_match.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
      'audit crosses YAML batches, preserves every file and scopes references to this account',
      () async {
    final temp = await Directory.systemTemp.createTemp('diary-audit-');
    addTearDown(() => temp.delete(recursive: true));
    final fs = FileSystemService.detached(dataRoot: temp.path);
    const user = 'sample';
    const page = DiaryPage(
        id: '00000000000000000000000000000003',
        title: '20261210-七',
        date: '2026-12-10',
        shared: true,
        edited: '',
        parentId: 'root');
    const entry = (page: page, text: 'Quiet afternoon');
    final id = legacyDiaryId(page)!;
    expect(indexLegacyPages([entry, entry]), isEmpty);
    Future<void> put(String path, String data) async {
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsString(data);
    }

    String card(String key, {bool deleted = false}) => jsonEncode({
          'fact_id': key,
          'timestamp': 123,
          'status': 'completed',
          'tags': ['Notion'],
          'fact': entry.text,
          'title': page.title,
          'deleted': deleted,
          'ui_configs': [
            {
              'template_id': 'classic_card',
              'data': {'content': entry.text}
            }
          ],
        });
    await put(fs.getCardPath(user, id), card(id));
    await put(fs.getCardPath('other', id), card(id));
    for (var i = 0; i < 26; i++) {
      final key = '2026/12/10.md#ts_$i';
      await put(fs.getCardPath(user, key), card(key, deleted: i == 25));
    }
    await put(fs.getCardPath(user, '2026/12/10.md#ts_42'), 'bad: [');
    await put(fs.getCardPath(user, '2026/12/10.md#ts_45'), card(id));
    for (final file in ['a.md', 'b.md']) {
      await put(p.join(fs.getPkmPath(user), 'study', file),
          '# Idea\n<!-- fact_id: $id -->');
    }
    await put(p.join(fs.getPkmPath(user), 'mixed.md'),
        '<!-- fact_id: $id -->\n<!-- fact_id: 2026/12/10.md#ts_5 -->');
    await put(p.join(fs.getPkmPath(user), 'plain.md'), '# Handwritten');
    await put(p.join(fs.getPkmPath('other'), 'outside.md'), 'unrelated');
    Future<Map<String, String>> snapshot() async => {
          await for (final item in temp.list(recursive: true))
            if (item is File) item.path: base64Encode(await item.readAsBytes()),
        };
    final before = await snapshot();
    final report = await DiaryAudit.scan(user,
        files: fs, entries: [entry], cancelled: () => false);
    expect(report.failedCards, 2);
    expect(report.cards, hasLength(26));
    expect(report.cards.where((c) => c.exactCopy).single.id, id);
    expect(report.cards.where((c) => c.match == LegacyMatch.unknown),
        hasLength(25));
    expect(report.pkm.failed, 0);
    expect(report.pkm.items, hasLength(4));
    expect(
        report.pkm.items.where((d) => d.duplicateOf != null).single.duplicateOf,
        'study/a.md');
    final mixed = report.pkm.items.singleWhere((d) => d.path == 'mixed.md');
    expect(mixed.sourceCount, 2);
    expect(mixed.legacyCount, 1);
    final disconnected = await DiaryAudit.scan(user,
        files: fs, entries: [], cancelled: () => false);
    expect(disconnected.cards.every((c) => c.match == LegacyMatch.unknown),
        isTrue);
    expect(disconnected.pkm.items.every((d) => d.legacyCount == 0), isTrue);
    final edited = await DiaryAudit.scan(user,
        files: fs,
        entries: [(page: page, text: 'newer text')],
        cancelled: () => false);
    expect(edited.cards.where((c) => c.match == LegacyMatch.changed).single.id,
        id);
    expect(edited.pkm.items.every((d) => d.legacyCount == 0), isTrue);
    expect(await snapshot(), before);
  });
}
