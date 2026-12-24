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
    } on FileSystemException catch (error) {
      // Windows can still be releasing a handle (32) or finishing a write
      // during recursive cleanup (145). Always fail if the retry expires.
      if (!Platform.isWindows ||
          !const {32, 145}.contains(error.osError?.errorCode)) {
        rethrow;
      }
    }
    if (deadline.elapsed >= const Duration(seconds: 3)) {
      await root.delete(recursive: true);
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
