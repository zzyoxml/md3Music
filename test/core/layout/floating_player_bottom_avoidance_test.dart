import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/layout/bottom_chrome_dimens.dart';
import 'package:md3music/core/layout/bottom_chrome_scope.dart';
import 'package:md3music/core/layout/glass_dock_raise.dart';
import 'package:md3music/core/layout/responsive_layout.dart';

void main() {
  const double dock = 99.0;

  /// 固定竖屏视口：Flutter 测试默认 800×600 是**横屏**，会被宽屏同排判据
  /// （`glassWideRowActive`）命中而恒返 0 —— 本文件绝大多数用例测的是**堆叠**
  /// 口径，必须显式给竖屏。同排口径另有专门用例（见文件末尾）。
  Future<void> usePortrait(WidgetTester tester) async {
    tester.view.devicePixelRatio = 3.0;
    tester.view.physicalSize = const Size(400 * 3, 869 * 3);
    addTearDown(tester.view.reset);
  }

  /// 泵一个带 BottomChromeScope 的最小页面，在 builder 内读避让量写进文本。
  Future<String> pumpAvoidance(
    WidgetTester tester, {
    required bool glass,
    required bool playerEnabled,
    required bool hasBottomChrome,
    required double collapse,
    required bool includeCapsule,
  }) async {
    await usePortrait(tester);
    kLiquidGlassEnabled.value = glass;
    kSecondaryPlayerEnabled.value = playerEnabled;
    glassDockSlotHeight = dock;
    await tester.pumpWidget(MaterialApp(
      home: BottomChromeScope(
        hasBottomChrome: hasBottomChrome,
        bottomChromeCollapse: collapse,
        child: Builder(
          builder: (context) => Text(
            floatingPlayerBottomAvoidance(
              context,
              includeCapsule: includeCapsule,
            ).toString(),
          ),
        ),
      ),
    ));
    return tester.widget<Text>(find.byType(Text)).data!;
  }

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kSecondaryPlayerEnabled.value = false;
    glassDockSlotHeight = 0.0;
  });

  testWidgets('玻璃关 / 悬浮条关：恒零', (tester) async {
    expect(
      await pumpAvoidance(tester,
          glass: false,
          playerEnabled: true,
          hasBottomChrome: true,
          collapse: 0.0,
          includeCapsule: false),
      '0.0',
    );
    expect(
      await pumpAvoidance(tester,
          glass: true,
          playerEnabled: false,
          hasBottomChrome: true,
          collapse: 0.0,
          includeCapsule: false),
      '0.0',
    );
  });

  testWidgets('玻璃开 + 悬浮条开：快照 collapse 参与抬升', (tester) async {
    // 注意：helper 用 collapseStateOf（动画源），无 collapseProgress 时
    // 按 hasBottomChrome 兜底为 0 → 全抬。
    expect(
      await pumpAvoidance(tester,
          glass: true,
          playerEnabled: true,
          hasBottomChrome: true,
          collapse: 0.5,
          includeCapsule: false),
      dock.toString(),
    );
  });

  testWidgets('includeCapsule：叠加胶囊高度 76dp', (tester) async {
    expect(
      await pumpAvoidance(tester,
          glass: true,
          playerEnabled: true,
          hasBottomChrome: true,
          collapse: 0.0,
          includeCapsule: true),
      (dock + BottomChromeDimens.discReservedBottom).toString(),
    );
  });

  testWidgets('无 BottomChromeScope（弹层 route）：归零', (tester) async {
    expect(
      await pumpAvoidance(tester,
          glass: true,
          playerEnabled: true,
          hasBottomChrome: false,
          collapse: 1.0,
          includeCapsule: true),
      BottomChromeDimens.discReservedBottom.toString(),
    );
  });

  /// 宽屏同排（玻璃 + 宽 > 高）：胶囊与 Dock 并排坐在同一段 Dock 槽位里，
  /// 页面只需按 `MediaQuery.padding.bottom` 避让一次 —— 两种口径都恒返 0，
  /// 否则列表底部会露出一整条空带（见 `glass_wide_row.dart`）。
  testWidgets('宽屏同排：避让恒零（含 includeCapsule）', (tester) async {
    tester.view.devicePixelRatio = 3.0;
    tester.view.physicalSize = const Size(1280 * 3, 800 * 3);
    addTearDown(tester.view.reset);
    kLiquidGlassEnabled.value = true;
    kSecondaryPlayerEnabled.value = true;
    glassDockSlotHeight = dock;
    for (final include in [false, true]) {
      await tester.pumpWidget(MaterialApp(
        home: BottomChromeScope(
          hasBottomChrome: true,
          bottomChromeCollapse: 0,
          child: Builder(
            builder: (context) => Text(
              floatingPlayerBottomAvoidance(context, includeCapsule: include)
                  .toString(),
            ),
          ),
        ),
      ));
      expect(
        tester.widget<Text>(find.byType(Text)).data,
        '0.0',
        reason: 'includeCapsule=$include',
      );
    }
  });
}
