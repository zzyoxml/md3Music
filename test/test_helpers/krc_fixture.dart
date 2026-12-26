import 'dart:io';

/// 读取随仓库提供的最小 KRC fixture；缺失必须立即失败，不能静默跳过。
String readKrcFixture(String name) {
  final file = File('test/fixtures/krc/$name');
  if (!file.existsSync()) {
    throw StateError('缺少 KRC fixture: ${file.absolute.path}');
  }
  return file.readAsStringSync();
}
