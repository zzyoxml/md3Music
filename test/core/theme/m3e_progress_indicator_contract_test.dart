// 源码契约（架构约定，非可观察行为）：发现页 / 全仓进度指示器统一走 m3e_core。
//
// 理由：MD3E 二轮优化 P1-4 已把剩余 Material `CircularProgressIndicator` /
// `LinearProgressIndicator` 收尾替换为 M3E 形变加载指示器（`M3ELoadingIndicator`）
// / 扁平圆环（`M3ECircularProgressIndicator`）/ 波浪进度
// （`M3ELinearWavyProgressIndicator`）。这条约定只能靠源码扫描守护：单个调用点
// 的渲染行为由各页面自己的 widget test 覆盖，这里只钉「别再把 Material 转圈
// 加回来」。注释行（含文档注释）不参与扫描。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Material 版进度指示器（前置不是 M3E / Wavy / 任意标识符字符）。
final RegExp _forbidden = RegExp(
  r'(?<![A-Za-z0-9_])(?:CircularProgressIndicator|LinearProgressIndicator)\s*\(',
);

void main() {
  test('lib/ 下不再直接使用 Material 的 CircularProgressIndicator / LinearProgressIndicator', () {
    final List<String> offenders = <String>[];
    for (final FileSystemEntity entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final List<String> lines = entity.readAsLinesSync();
      for (int n = 0; n < lines.length; n++) {
        final String line = lines[n].trim();
        if (line.startsWith('//')) continue;
        if (_forbidden.hasMatch(lines[n])) {
          offenders.add('${entity.path}:${n + 1}: ${line.trim()}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: '请改用 M3ELoadingIndicator / M3ECircularProgressIndicator / '
          'M3ELinearWavyProgressIndicator：\n${offenders.join('\n')}',
    );
  });
}