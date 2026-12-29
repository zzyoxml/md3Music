import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/widgets/animated_nav_icon.dart';

/// 导航图标入场动效（[AnimatedNavIcon]，参考 Mornye 的 BouncingIcon /
/// SlidingIcon / SpinIcon）：
/// - 未选中静态显示描边图标，不挂任何 Transform；
/// - 进入选中（含选中态首次挂载）按 [NavIconMotion] 播一次 m3e_core 弹簧：
///   - bounce：缩放 0.1 → 1，`expressiveSpatialFast` 过冲峰值 ≈1.085；
///   - slide：透明度 `expressiveEffectsFast` 淡入 + 从下方 0.5 个图标高度滑入，
///     空间弹簧过冲使 dy 略小于 0；
///   - spin：旋转 0 → 0.5 turns，过冲峰值 ≈0.547；
/// - 系统「移除动画」下不播弹簧，直接落终态。
void main() {
  Widget host({
    required bool selected,
    required NavIconMotion motion,
    bool disable = false,
  }) {
    return MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: disable),
        child: Center(
          child: AnimatedNavIcon(
            selected: selected,
            outlinedIcon: Icons.home_outlined,
            filledIcon: Icons.home,
            motion: motion,
          ),
        ),
      ),
    );
  }

  // 只在自己的子树里找（MaterialApp 路由转场本身也会挂 SlideTransition）。
  Finder inside(Type type) => find.descendant(
        of: find.byType(AnimatedNavIcon),
        matching: find.byType(type),
      );

  ScaleTransition scaleTransition(WidgetTester tester) =>
      tester.widget<ScaleTransition>(inside(ScaleTransition));

  SlideTransition slideTransition(WidgetTester tester) =>
      tester.widget<SlideTransition>(
        find.descendant(
          of: find.byType(AnimatedNavIcon),
          matching: find.byType(SlideTransition),
        ),
      );

  FadeTransition fadeTransition(WidgetTester tester) =>
      tester.widget<FadeTransition>(
        find.descendant(
          of: find.byType(AnimatedNavIcon),
          matching: find.byType(FadeTransition),
        ),
      );

  RotationTransition rotationTransition(WidgetTester tester) =>
      tester.widget<RotationTransition>(
        find.descendant(
          of: find.byType(AnimatedNavIcon),
          matching: find.byType(RotationTransition),
        ),
      );

  testWidgets('bounce：选中后从 0.1 弹簧放大到 1，中途过冲超过 1.02，收敛回 1', (
    tester,
  ) async {
    await tester.pumpWidget(host(selected: false, motion: NavIconMotion.bounce));
    expect(find.byIcon(Icons.home_outlined), findsOneWidget);
    expect(inside(ScaleTransition), findsNothing, reason: '未选中不挂 Transform');

    await tester.pumpWidget(host(selected: true, motion: NavIconMotion.bounce));
    expect(find.byIcon(Icons.home), findsOneWidget);
    expect(
      scaleTransition(tester).scale.value,
      closeTo(0.1, 0.001),
      reason: '首帧应从 0.1 起步',
    );

    double peak = 0;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final double scale = scaleTransition(tester).scale.value;
      if (scale > peak) peak = scale;
    }
    expect(
      peak,
      greaterThan(1.02),
      reason: 'expressiveSpatialFast 应出现可感知过冲（峰值 ~1.085）',
    );

    await tester.pumpAndSettle();
    expect(scaleTransition(tester).scale.value, closeTo(1.0, 0.001));
  });

  testWidgets('slide：淡入 + 从下方 0.5 滑入并越过静止位，收敛回原位', (tester) async {
    await tester.pumpWidget(host(selected: false, motion: NavIconMotion.slide));
    expect(inside(SlideTransition), findsNothing);

    await tester.pumpWidget(host(selected: true, motion: NavIconMotion.slide));
    expect(
      slideTransition(tester).position.value.dy,
      closeTo(0.5, 0.001),
      reason: '首帧应从下方 0.5 个图标高度起步',
    );
    expect(
      fadeTransition(tester).opacity.value,
      closeTo(0.0, 0.001),
      reason: '首帧应完全透明（effectsFast 淡入）',
    );

    double minDy = 1;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final double dy = slideTransition(tester).position.value.dy;
      if (dy < minDy) minDy = dy;
    }
    expect(
      minDy,
      lessThan(-0.005),
      reason: '空间弹簧应过冲，使图标越过静止位（dy < 0）',
    );

    await tester.pumpAndSettle();
    expect(slideTransition(tester).position.value, Offset.zero);
    expect(fadeTransition(tester).opacity.value, closeTo(1.0, 0.001));
  });

  testWidgets('spin：选中后从 0 旋转半圈，中途过冲超过 0.51 turns，收敛到 0.5', (
    tester,
  ) async {
    await tester.pumpWidget(host(selected: false, motion: NavIconMotion.spin));
    expect(inside(RotationTransition), findsNothing);

    await tester.pumpWidget(host(selected: true, motion: NavIconMotion.spin));
    expect(
      rotationTransition(tester).turns.value,
      closeTo(0.0, 0.001),
      reason: '首帧应从 0 圈起步',
    );

    double peak = 0;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final double turns = rotationTransition(tester).turns.value;
      if (turns > peak) peak = turns;
    }
    expect(
      peak,
      greaterThan(0.51),
      reason: 'expressiveSpatialFast 应过冲（峰值 ~0.547 turns）',
    );

    await tester.pumpAndSettle();
    expect(rotationTransition(tester).turns.value, closeTo(0.5, 0.001));
  });

  testWidgets('选中态首次挂载（rail/桌面侧栏/TV 的 selectedIcon 路径）首帧即播弹簧', (
    tester,
  ) async {
    await tester.pumpWidget(host(selected: true, motion: NavIconMotion.bounce));
    expect(
      scaleTransition(tester).scale.value,
      closeTo(0.1, 0.001),
      reason: '挂载即选中时应从 0.1 起步',
    );
    await tester.pumpAndSettle();
    expect(scaleTransition(tester).scale.value, closeTo(1.0, 0.001));
  });

  testWidgets('reduced-motion：选中后直接落终态，无缩放中间帧', (tester) async {
    await tester.pumpWidget(
      host(selected: false, motion: NavIconMotion.bounce, disable: true),
    );
    expect(inside(ScaleTransition), findsNothing);

    await tester.pumpWidget(
      host(selected: true, motion: NavIconMotion.bounce, disable: true),
    );
    expect(find.byIcon(Icons.home), findsOneWidget);
    expect(
      scaleTransition(tester).scale.value,
      1.0,
      reason: 'disableAnimations 下选中当帧即满尺寸，不播弹簧',
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(scaleTransition(tester).scale.value, 1.0);
  });
}