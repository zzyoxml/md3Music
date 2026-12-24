import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// 为每个用例创建系统临时目录，并在此用例结束时可靠清理。
Directory createTestTempDir(String prefix) {
  final directory = Directory.systemTemp.createTempSync('md3music-$prefix-');
  addTearDown(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });
  return directory;
}

class _TestPathProvider extends PathProviderPlatform {
  _TestPathProvider(this.externalStoragePath);

  final String externalStoragePath;

  @override
  Future<String?> getExternalStoragePath() async => externalStoragePath;
}

/// 将 path_provider 指向本用例独占目录，并自动恢复平台单例。
void useTestPathProvider(String prefix) {
  final previous = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _TestPathProvider(
    createTestTempDir(prefix).path,
  );
  addTearDown(() => PathProviderPlatform.instance = previous);
}
