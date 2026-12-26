import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/get_knowledge_insight_detail.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/local_asset_server.dart';
import 'package:memex/domain/models/insight_detail_model.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const user = 'insight-owner';
  late FileSystemService files;
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('memex-insight-notes-');
    SharedPreferences.setMockInitialValues({'user_id': user});
    await FileSystemService.init(root.path);
    files = FileSystemService.instance;
  });
  tearDown(() async {
    await LocalAssetServer.stopServer();
    await root.delete(recursive: true);
  });

  Future<File> note(String path) async {
    final file = File(p.join(files.getPkmPath(user), path));
    await file.parent.create(recursive: true);
    return file.writeAsString('Private note');
  }

  Future<void> saveInsight(Object? references) =>
      files.writeKnowledgeInsightCard(user, 'focus', {
        'id': 'focus',
        'title': 'Focus',
        'template_id': 'summary_card_v1',
        'insight': 'A small pattern',
        'data': {
          'insight_title': 'Focus',
          'related_pkm': ['template-injection.md'],
        },
        if (references != null) 'related_pkm': references,
      });

  test('only listed and visible PKM documents are local navigation targets',
      () async {
    final target = await note('Areas/Walking.md');
    await note('Areas/.hidden.md');
    await note('.private/Walking.md');
    await note('Areas/Walking.txt');
    await saveInsight([
      'Areas/.hidden.md',
      'Areas/missing.md',
      '.private/Walking.md',
      'Areas/../Areas/Walking.md',
      '/PKM/Areas/Walking.md',
      'Areas/Walking.txt',
      'Areas/Walking.md',
      'Areas/Walking.md',
    ]);
    final detail = await getKnowledgeInsightDetail('focus');
    expect(detail.relatedPkm, ['Areas/Walking.md']);
    expect(detail.relatedCards, isEmpty);
    expect(detail.widgetData?['insight_title'], 'Focus');
    expect(detail.widgetData?.containsKey('related_pkm'), isFalse);
    expect(detail.toJson().toString(), isNot(contains('Walking.md')));
    expect(
        InsightDetailModel.fromJson({
          ...detail.toJson(),
          'related_pkm': ['Areas/Walking.md'],
        }).relatedPkm,
        isEmpty);

    await target.delete();
    final stale = await getKnowledgeInsightDetail('focus');
    expect(stale.relatedPkm, isEmpty);
    expect(stale.content, 'A small pattern');
  });

  test('unavailable notes, malformed lists and legacy cards remain readable',
      () async {
    await note('Areas/Walking.md');
    for (final raw in [
      null,
      'Areas/Walking.md',
      [...List.filled(24, 'Missing.md'), 'Areas/Walking.md'],
    ]) {
      await saveInsight(raw);
      final detail = await getKnowledgeInsightDetail('focus');
      expect(detail.relatedPkm, isEmpty);
      expect(detail.content, 'A small pattern');
    }
  });
}
