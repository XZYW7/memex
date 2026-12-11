import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/pkm.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/local_asset_server.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('opens and moves workspace Markdown using portable relative paths',
      () async {
    const user = 'library-paths';
    final root = await Directory.systemTemp.createTemp('memex-pkm-paths');
    addTearDown(() async => root.delete(recursive: true));
    addTearDown(LocalAssetServer.stopServer);
    SharedPreferences.setMockInitialValues({'user_id': user});

    // An imported settings path can contain forward slashes on Windows.
    await FileSystemService.init('${root.path}/selected');
    final fs = FileSystemService.instance;
    final pkm = fs.getPkmPath(user);
    final file = File(path.join(pkm, 'Projects', 'Notes.md'));
    await file.parent.create(recursive: true);
    await file.writeAsString('# Notes\nA useful excerpt');

    final listing = await listPkmDirectory(path: 'Projects');
    expect(listing['current_path'], 'Projects');
    expect((listing['items'] as List).single['path'], 'Projects/Notes.md');
    final detail = await readPkmFileEndpoint('Projects/Notes.md');
    expect(detail['content'], contains('A useful excerpt'));
    expect(detail['path'], 'Projects/Notes.md');

    await moveLibraryDocument(user, 'Projects/Notes.md', 'Projects/Moved.md');
    expect(await file.exists(), isFalse);
    expect(
        (await fs.getRecentPkmFiles(user)).single['path'], 'Projects/Moved.md');
    expect((await readPkmFileEndpoint('Projects/Moved.md'))['content'],
        contains('A useful excerpt'));
  });
}
