import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/utils/windows_smooth_wheel.dart';

void main() {
  Future<void> sendWheel(
    WidgetTester tester,
    Offset position,
    Offset delta,
  ) async {
    final pointer = TestPointer(1, PointerDeviceKind.mouse)..hover(position);
    await tester.sendEventToBinding(pointer.scroll(delta));
    await tester.pump();
  }

  Widget buildApp({
    required bool enabled,
    required ScrollController controller,
    ScrollPhysics physics = const ClampingScrollPhysics(),
  }) {
    return MaterialApp(
      home: WindowsSmoothWheelScope(
        enabled: enabled,
        child: Scaffold(
          body: ListView.builder(
            controller: controller,
            physics: physics,
            itemCount: 100,
            itemBuilder: (_, i) => SizedBox(height: 50, child: Text('item $i')),
          ),
        ),
      ),
    );
  }

  testWidgets('关闭平滑时保持框架默认瞬跳（对照组）', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildApp(enabled: false, controller: controller));

    await sendWheel(tester, tester.getCenter(find.byType(ListView)), const Offset(0, 120));

    expect(controller.offset, 120.0);
  });

  testWidgets('开启平滑时滚轮渐进过渡而非瞬跳到位', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildApp(enabled: true, controller: controller));

    await sendWheel(tester, tester.getCenter(find.byType(ListView)), const Offset(0, 120));

    // 鼠标滚轮放大 2.75 倍：120 -> 330。推进一小段后已离开起点但远未到达 330。
    await tester.pump(const Duration(milliseconds: 16));
    final earlyOffset = controller.offset;
    expect(earlyOffset, greaterThan(0.0));
    expect(earlyOffset, lessThan(165.0));

    await tester.pump(const Duration(milliseconds: 30));
    expect(controller.offset, greaterThan(earlyOffset));
    expect(controller.offset, lessThan(330.0));

    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(330.0, 0.001));
  });

  testWidgets('连续滚轮在上一段目标上累加，不因中途衔接丢距离', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildApp(enabled: true, controller: controller));

    final center = tester.getCenter(find.byType(ListView));
    await sendWheel(tester, center, const Offset(0, 100));
    await tester.pump(const Duration(milliseconds: 20));
    await sendWheel(tester, center, const Offset(0, 100));

    await tester.pumpAndSettle();
    // 两格各 100 * 2.75 = 275，累加应为 550。
    expect(controller.offset, closeTo(550.0, 0.001));
  });

  testWidgets('到达边界后目标偏移夹在 min/max 内不越界', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildApp(enabled: true, controller: controller));

    final center = tester.getCenter(find.byType(ListView));
    for (var i = 0; i < 60; i++) {
      await sendWheel(tester, center, const Offset(0, 500));
    }
    await tester.pumpAndSettle();

    expect(controller.offset, controller.position.maxScrollExtent);
  });

  testWidgets('顶部向上滚不抢占滚轮（让位下拉刷新等外层监听）', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var outerWheelSeen = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: WindowsSmoothWheelScope(
          enabled: true,
          child: Scaffold(
            body: Listener(
              onPointerSignal: (event) {
                if (event is PointerScrollEvent) {
                  outerWheelSeen++;
                  GestureBinding.instance.pointerSignalResolver.register(
                    event,
                    (_) {},
                  );
                }
              },
              child: ListView.builder(
                controller: controller,
                physics: const ClampingScrollPhysics(),
                itemCount: 100,
                itemBuilder: (_, i) => SizedBox(height: 50, child: Text('item $i')),
              ),
            ),
          ),
        ),
      ),
    );

    await sendWheel(tester, tester.getCenter(find.byType(ListView)), const Offset(0, -120));
    await tester.pump(const Duration(milliseconds: 100));

    expect(outerWheelSeen, 1);
    expect(controller.offset, 0.0);
  });
}
