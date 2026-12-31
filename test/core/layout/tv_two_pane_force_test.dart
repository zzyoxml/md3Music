import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/build_flags.dart';
import 'package:md3music/core/layout/adaptive_navigator.dart';
import 'package:md3music/widgets/resizable_splitter.dart';

/// tv: TV 构建全局禁用双栏（固定单栏）。
///
/// 旧契约是「TV 强制双栏」（当年为绕开单栏焦点问题）；本轮改为：
/// DesktopTwoPane 在 TV 下直接回退 master，不创建 DetailPaneScope，也不渲染
/// 分隔条/详情面板；二级页统一经 AdaptiveNav 落中央栈整屏路由。
///
/// 本用例在 `MD3_TV=true` 下运行（`kTvBuild` 为 const，单栏回退分支整段树摇剔除）：
/// `flutter test --dart-define=MD3_TV=true test/core/layout/tv_two_pane_force_test.dart`
void main() {
  for (final entry in [
    (label: '720p TV 视口（1280×720）', size: const Size(1280, 720)),
    (label: '1080p TV 视口（1920×1080）', size: const Size(1920, 1080)),
    (label: '960×540 设计坐标', size: const Size(960, 540)),
  ]) {
    testWidgets('TV ${entry.label}：DesktopTwoPane 回退单栏，不渲染分隔条/详情面板',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = entry.size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: DesktopTwoPane(
            responsive: true,
            master: const SizedBox.expand(key: Key('tv-master')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byType(ResizableSplitter),
        findsNothing,
        reason: 'TV 下不得出现双栏分隔条',
      );
      expect(
        find.byType(DetailPaneScope),
        findsNothing,
        reason: '无 DetailPaneScope，openDetail 才会落中央栈整屏路由',
      );
      expect(
        find.byKey(const ValueKey('responsive-detail')),
        findsNothing,
      );
      expect(
        tester.getSize(find.byKey(const Key('tv-master'))).width,
        entry.size.width,
        reason: 'master 占满整宽（单栏）',
      );
      expect(tester.takeException(), isNull);
    }, skip: !kTvBuild);
  }
}