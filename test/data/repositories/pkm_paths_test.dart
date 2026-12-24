import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/pkm.dart';
import 'package:memex/data/services/api_exception.dart';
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

  test('a link in PKM cannot expose a Markdown file outside the library',
      () async {
    const user = 'library-links';
    final temp = await Directory.systemTemp.createTemp('memex-pkm-link-');
    addTearDown(() => temp.delete(recursive: true));
    addTearDown(LocalAssetServer.stopServer);
    SharedPreferences.setMockInitialValues({'user_id': user});
    await FileSystemService.init(temp.path);
    final pkm = Directory(FileSystemService.instance.getPkmPath(user));
    await pkm.create(recursive: true);
    final sibling = await Directory(path.join(temp.path, 'sibling')).create();
    await File(path.join(sibling.path, 'private.md')).writeAsString('private');
    final link = Link(path.join(pkm.path, 'Areas'));
    try {
      await link.create(sibling.path);
    } on FileSystemException {
      if (!Platform.isWindows) rethrow;
      final result = await Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'New-Item -ItemType Junction -Path $env:MEMEX_LINK -Target $env:MEMEX_TARGET -ErrorAction Stop'
      ], environment: {
        'MEMEX_LINK': link.path,
        'MEMEX_TARGET': sibling.path
      });
      expect(result.exitCode, 0);
    }
    expect(await File(path.join(link.path, 'private.md')).exists(), isTrue);
    await expectLater(
        readPkmFileEndpoint('Areas/private.md'), throwsA(isA<ApiException>()));
  });
}
