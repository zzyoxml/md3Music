// PageRevealBackdrop：launcher 式背景缩放层（内容区缩小跟随展开进度，底栏不参与）。
// - 缩放线性映射 p（跟手严格跟随）；
// - 缩放外层按屏幕 r 角裁剪（部分角无值的小窗按方角）；
// - 活页子树零重建（ListenableBuilder.child 复用）；
// - p=0 原样直出；reduce-motion 不缩放。

import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/layout/responsive_layout.dart'
    show kSecondaryPlayerEnabled;
import 'package:md3music/core/widgets/page_reveal_backdrop.dart'
    show PageRevealBackdrop, kPageRevealScaleEnd, trustedScreenRadii;

/// 构建计数子页：验证「活页子树一次构建」的性能口径。
class _CountingChild extends StatefulWidget {
  const _CountingChild(this.builds);

  final List<int> builds;

  @override
  State<_CountingChild> createState() => _CountingChildState();
}

class _CountingChildState extends State<_CountingChild> {
  @override
  Widget build(BuildContext context) {
    widget.builds[0] += 1;
    return const SizedBox.expand(child: Text('背景页'));
  }
}

Widget _host(
  Widget child, {
  bool reduceMotion = false,
  BorderRadius? cornerRadii,
}) {
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(
        disableAnimations: reduceMotion,
        displayCornerRadii: cornerRadii,
      ),
      child: Scaffold(body: child),
    ),
  );
}

/// 展开进度驱动器（模拟 playerExpansion：跟手线性 / 动画期任意写入）。
ValueNotifier<double> _expansion(double initial) =>
    ValueNotifier<double>(initial);

void main() {
  testWidgets('p=0 原样直出：无关卡、无缩放', (tester) async {
    final expansion = _expansion(0);
    await tester.pumpWidget(
      _host(PageRevealBackdrop(expansion: expansion, child: _CountingChild(<int>[0]))),
    );
    expect(find.text('背景页'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PageRevealBackdrop),
        matching: find.byType(Transform),
      ),
      findsNothing,
      reason: 'p=0 时不应出现缩放层',
    );
    expect(
      find.descendant(
        of: find.byType(PageRevealBackdrop),
        matching: find.byType(ClipRRect),
      ),
      findsNothing,
      reason: 'p=0 时不应有圆角裁剪层',
    );
  });

  testWidgets('缩放线性跟随展开进度，外层按屏幕 r 角裁剪', (tester) async {
    // 普通 miniplayer 形态：仅上两角按屏幕 r 角裁，下两角恒方角。
    addTearDown(() => kSecondaryPlayerEnabled.value = false);
    kSecondaryPlayerEnabled.value = false;
    const reported = BorderRadius.only(
      topLeft: Radius.circular(28),
      topRight: Radius.circular(28),
      bottomLeft: Radius.circular(28),
      bottomRight: Radius.circular(28),
    );
    final expansion = _expansion(0);
    await tester.pumpWidget(
      _host(
        PageRevealBackdrop(
          expansion: expansion,
          child: _CountingChild(<int>[0]),
        ),
        cornerRadii: reported,
      ),
    );

    for (final p in <double>[0.5, 0.8, 1.0, 0.3]) {
      expansion.value = p;
      await tester.pump();
      final transform = find.descendant(
        of: find.byType(PageRevealBackdrop),
        matching: find.byType(Transform),
      );
      expect(transform, findsOneWidget, reason: '缩放层恒一层');
      final scale = tester.widget<Transform>(transform).transform[0];
      expect(
        scale,
        closeTo(lerpDouble(1.0, kPageRevealScaleEnd, p)!, 1e-9),
        reason: '缩放应等于 lerp(1.0, $kPageRevealScaleEnd, $p)',
      );
      // 裁剪必须在**缩放层之内**：内容块四角缩进后，外层裁剪只能裁到屏幕角，
    // 内容自身的角仍是直角（真机报障）。这里同时钉住层级关系。
      expect(
        find.descendant(
          of: find.byType(PageRevealBackdrop),
          matching: find.byType(ClipRRect),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(
          of: find.byType(ClipRRect),
          matching: find.byType(Transform),
        ),
        findsWidgets,
        reason: '裁剪必须在缩放层内侧，否则裁的是屏幕角而非内容块四角',
      );
      final clip = tester.widget<ClipRRect>(
        find.descendant(
          of: find.byType(PageRevealBackdrop),
          matching: find.byType(ClipRRect),
        ),
      );
      final radius = clip.borderRadius as BorderRadius;
      // 内层半径按 1/scale 反除，视觉半径才等于设备 r 角。
      expect(
        radius.topLeft.x * scale,
        closeTo(reported.topLeft.x, 1e-6),
        reason: 'p=$p 上角视觉半径应适配设备 r 角',
      );
      expect(
        radius.topRight.x * scale,
        closeTo(reported.topRight.x, 1e-6),
        reason: 'p=$p 上角视觉半径应适配设备 r 角',
      );
      // 底两角必须是方角：内容区底边在屏幕内部（底栏/迷你条在下方），
      // 按屏幕下缘 r 角裁会把列表底部裁出大弧（真机反馈）。
      expect(radius.bottomLeft, Radius.zero, reason: 'p=$p 下方两角必须方角');
      expect(radius.bottomRight, Radius.zero, reason: 'p=$p 下方两角必须方角');
    }
  });

  testWidgets('悬浮 miniplayer 形态：下方两角也按设备 r 角裁', (tester) async {
    // 悬浮形态（kSecondaryPlayerEnabled）：常驻条不存在、内容区底边落到屏幕
    // 底缘，下方两角必须适配设备 r 角——普通形态「只裁上两角」的口径不适用。
    addTearDown(() => kSecondaryPlayerEnabled.value = false);
    kSecondaryPlayerEnabled.value = true;
    const reported = BorderRadius.only(
      topLeft: Radius.circular(28),
      topRight: Radius.circular(28),
      bottomLeft: Radius.circular(28),
      bottomRight: Radius.circular(28),
    );
    final expansion = _expansion(0);
    await tester.pumpWidget(
      _host(
        PageRevealBackdrop(
          expansion: expansion,
          child: _CountingChild(<int>[0]),
        ),
        cornerRadii: reported,
      ),
    );

    for (final p in <double>[0.5, 1.0]) {
      expansion.value = p;
      await tester.pump();
      final clip = tester.widget<ClipRRect>(
        find.descendant(
          of: find.byType(PageRevealBackdrop),
          matching: find.byType(ClipRRect),
        ),
      );
      final radius = clip.borderRadius as BorderRadius;
      final double sc = lerpDouble(1.0, kPageRevealScaleEnd, p)!;
      expect(
        radius.topLeft.x * sc,
        closeTo(reported.topLeft.x, 1e-6),
        reason: 'p=$p 上角视觉半径',
      );
      expect(
        radius.topRight.x * sc,
        closeTo(reported.topRight.x, 1e-6),
        reason: 'p=$p 上角视觉半径',
      );
      expect(
        radius.bottomLeft.x * sc,
        closeTo(reported.bottomLeft.x, 1e-6),
        reason: 'p=$p 下角视觉半径应适配设备 r 角',
      );
      expect(
        radius.bottomRight.x * sc,
        closeTo(reported.bottomRight.x, 1e-6),
        reason: 'p=$p 下角视觉半径应适配设备 r 角',
      );
    }

    // 开关切回普通形态：下方两角立即回到方角（开关订阅生效）。
    kSecondaryPlayerEnabled.value = false;
    await tester.pump();
    final clip = tester.widget<ClipRRect>(
      find.descendant(
        of: find.byType(PageRevealBackdrop),
        matching: find.byType(ClipRRect),
      ),
    );
    final radius = clip.borderRadius as BorderRadius;
    expect(radius.bottomLeft, Radius.zero, reason: '切回普通形态下角应方角');
    expect(radius.bottomRight, Radius.zero, reason: '切回普通形态下角应方角');
  });

  testWidgets('活页子树一次构建（性能口径）', (tester) async {
    final builds = <int>[0];
    final expansion = _expansion(0);
    await tester.pumpWidget(
      _host(PageRevealBackdrop(expansion: expansion, child: _CountingChild(builds))),
    );
    expect(builds[0], 1);
    // 首个 p>0 帧：直出 → ClipRRect 的结构切换会让活页子树重建一次（一次性挂载成本）。
    expansion.value = 0.2;
    await tester.pump();
    final afterStructuralSwitch = builds[0];
    expect(afterStructuralSwitch, 2);
    for (final p in <double>[0.6, 1.0, 0.4, 0.9, 0.55, 1.0]) {
      expansion.value = p;
      await tester.pump();
    }
    expect(
      builds[0],
      afterStructuralSwitch,
      reason: '结构切换后逐帧只重建薄包装，活页子树必须零重建（ListenableBuilder.child 复用）',
    );
  });

  testWidgets('reduce-motion：不缩放', (tester) async {
    final expansion = _expansion(0);
    await tester.pumpWidget(
      _host(
        PageRevealBackdrop(expansion: expansion, child: _CountingChild(<int>[0])),
        reduceMotion: true,
      ),
    );
    expansion.value = 1.0;
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(PageRevealBackdrop),
        matching: find.byType(Transform),
      ),
      findsNothing,
      reason: '减弱动态效果时不应缩放',
    );
    expect(find.text('背景页'), findsOneWidget);
  });

  testWidgets('展开→收起→再展开可循环', (tester) async {
    final expansion = _expansion(0);
    await tester.pumpWidget(
      _host(PageRevealBackdrop(expansion: expansion, child: _CountingChild(<int>[0]))),
    );

    expansion.value = 1.0;
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(PageRevealBackdrop),
        matching: find.byType(Transform),
      ),
      findsOneWidget,
      reason: '展开态缩放层在位',
    );

    expansion.value = 0.0;
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(PageRevealBackdrop),
        matching: find.byType(Transform),
      ),
      findsNothing,
      reason: '收起后回到直出',
    );

    expansion.value = 0.7;
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(PageRevealBackdrop),
        matching: find.byType(Transform),
      ),
      findsOneWidget,
      reason: '再展开复用周期不崩溃',
    );
  });

  group('trustedScreenRadii', () {
    test('未上报 = 方角', () {
      expect(trustedScreenRadii(null), BorderRadius.zero);
    });

    test('四角全有值 = 原样透传', () {
      const reported = BorderRadius.all(Radius.circular(24));
      expect(trustedScreenRadii(reported), reported);
    });

    test('部分角有值（小窗/分屏）= 方角，避免左方右圆', () {
      const reported = BorderRadius.only(
        topLeft: Radius.circular(24),
        topRight: Radius.circular(24),
        bottomRight: Radius.circular(0),
        bottomLeft: Radius.circular(0),
      );
      expect(trustedScreenRadii(reported), BorderRadius.zero);
    });
  });
}
