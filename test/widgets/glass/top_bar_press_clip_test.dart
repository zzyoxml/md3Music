// 顶栏玻璃按钮「按住跟手位移」不被裁切的回归钉。
//
// 真机反馈：液态玻璃下按住顶栏按钮不松手拖动，按钮会跟随手指位移；拉到极端
// 位置时按钮上下端被 AppBar 硬裁切（AppBar 内部 ClipRect 按工具栏 56dp 裁切，
// 最末动作按钮右侧还贴着屏幕边）。
//
// 这里直接驱动 ElasticPress 的按压 + 跟手位移，逐帧取峰值绘制边界（含按压
// 弹簧过冲、拉伸、位移），钉住它始终落在 AppIconButton 自己的宿主盒内。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/scroll_aware_app_bar.dart';

Future<void> _pumpFrames(WidgetTester tester, {int frames = 30}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Widget _page({required Widget button}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => Scaffold(
        appBar: glassAppBar(
          context,
          chrome: GlassAppBarChrome.always,
          leading: AppIconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () {},
          ),
          title: const Text('测试'),
          actions: [button],
        ),
        body: const SizedBox.expand(),
      ),
    ),
  );
}

Rect _paintedBounds(WidgetTester tester, RenderBox box) {
  final Rect local = prism.ElasticPress.paintBoundsOf(box);
  return local.shift(box.localToGlobal(Offset.zero));
}

/// 按住按钮拖到极端位置并全程逐帧采样，返回绘制边界的并集。
Future<Rect> _extremePressBounds(
  WidgetTester tester, {
  required Finder button,
  required RenderBox box,
  required Offset drag,
}) async {
  Rect union = _paintedBounds(tester, box);
  void sample() {
    union = union.expandToInclude(_paintedBounds(tester, box));
  }

  final TestGesture gesture = await tester.startGesture(
    tester.getCenter(button),
  );
  await tester.pump();
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    sample();
  }
  await gesture.moveBy(drag);
  for (var i = 0; i < 60; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    sample();
  }
  await gesture.up();
  for (var i = 0; i < 60; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    sample();
  }
  return union;
}

void main() {
  tearDown(() => kLiquidGlassEnabled.value = false);

  testWidgets('极端跟手位移（上下 + 靠边最末按钮向右）：峰值绘制不超出按钮宿主盒',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(
      _page(
        button: AppIconButton(
          icon: const Icon(Icons.search),
          tooltip: '搜索',
          onPressed: () {},
        ),
      ),
    );
    await _pumpFrames(tester);

    // 最末一枚动作按钮贴屏幕右边：横向余量最紧，同时校验上下方向。
    final Finder button = find.byType(AppIconButton).last;
    final Finder glass = find.descendant(
      of: button,
      matching: find.byType(prism.LiquidGlass),
    );
    final RenderBox box = tester.renderObject<RenderBox>(glass.first);
    final Rect host = tester.getRect(button);
    final Rect appBar = tester.getRect(find.byType(AppBar));

    for (final Offset drag in const <Offset>[
      Offset(0, -300),
      Offset(0, 300),
      Offset(300, 0),
    ]) {
      final Rect painted = await _extremePressBounds(
        tester,
        button: button,
        box: box,
        drag: drag,
      );
      expect(
        host.contains(painted.topLeft) &&
            host.contains(painted.bottomRight - const Offset(0.01, 0.01)),
        isTrue,
        reason: '拖拽 $drag 时峰值绘制 $painted 必须留在按钮宿主盒 $host 内'
            '（AppBar 会按工具栏边界裁切）',
      );
      expect(
        appBar.contains(painted.topLeft) &&
            appBar.contains(painted.bottomRight - const Offset(0.01, 0.01)),
        isTrue,
        reason: '拖拽 $drag 时峰值绘制 $painted 不得越出 AppBar $appBar',
      );
    }
  });
}