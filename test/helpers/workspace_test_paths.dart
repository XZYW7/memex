import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class WorkspaceTestPaths extends PathProviderPlatform {
  WorkspaceTestPaths(this.root);
  final String root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getTemporaryPath() async =>
      (await Directory('$root/tmp').create(recursive: true)).path;
}

Future<void> deleteWorkspaceTestRoot(Directory root) async {
  final deadline = Stopwatch()..start();
  while (true) {
    try {
      await root.delete(recursive: true);
      return;
    } on PathNotFoundException {
      if (!await root.exists()) return;
    } on PathAccessException catch (error) {
      // Drift's shared isolate can still be releasing its final database
      // handle after close() returns. Windows refuses to unlink open files.
      if (!Platform.isWindows || error.osError?.errorCode != 32) rethrow;
    }
    if (deadline.elapsed >= const Duration(seconds: 3)) {
      await root.delete(recursive: true);
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
