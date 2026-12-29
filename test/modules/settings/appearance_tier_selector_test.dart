import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/appearance_tier.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/layout/bottom_chrome_frost.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:md3music/modules/settings/appearance_tier_selector.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    kLiquidGlassEnabled.value = false;
    kBottomChromeBlurEnabled.value = false;
    kSecondaryPlayerEnabled.value = false;
    kSecondaryPlayerOnPrimaryPages.value = true;
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kBottomChromeBlurEnabled.value = false;
    kSecondaryPlayerEnabled.value = false;
    kSecondaryPlayerOnPrimaryPages.value = true;
  });

  Future<void> pumpSelector(
    WidgetTester tester, {
    double width = 360,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 640);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              child: AppearanceTierSelector(
                repository: SettingsRepository(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  M3EToggleButtonGroup groupOf(WidgetTester tester) =>
      tester.widget<M3EToggleButtonGroup>(find.byType(M3EToggleButtonGroup));

  testWidgets('三段等宽铺满整行，默认选中经典', (tester) async {
    await pumpSelector(tester);

    expect(find.text('经典').hitTestable(), findsOneWidget);
    expect(find.text('模糊').hitTestable(), findsOneWidget);
    expect(find.text('液态玻璃').hitTestable(), findsOneWidget);
    final group = groupOf(tester);
    expect(group.selectedIndex, AppearanceTier.classic.index);
    // 360 - 左右内边距 32 - 两段间距 8 = 320，三等分向下取整 106。
    expect(group.actions.map((a) => a.width), everyElement(106.0));
    expect(tester.getSize(find.byType(M3EToggleButtonGroup)).width, 328.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('初始选中档位按现有两键推导', (tester) async {
    kBottomChromeBlurEnabled.value = true;
    await pumpSelector(tester);
    expect(groupOf(tester).selectedIndex, AppearanceTier.blur.index);

    kBottomChromeBlurEnabled.value = false;
    kLiquidGlassEnabled.value = true;
    await tester.pumpAndSettle();
    expect(groupOf(tester).selectedIndex, AppearanceTier.liquidGlass.index);
  });

  testWidgets('点击切换写入两个旧键并即时刷新选中态', (tester) async {
    await pumpSelector(tester);

    await tester.tap(find.text('模糊').hitTestable());
    await tester.pumpAndSettle();
    expect(groupOf(tester).selectedIndex, AppearanceTier.blur.index);
    expect(kBottomChromeBlurEnabled.value, isTrue);
    expect(await SettingsRepository().getBottomChromeBlurEnabled(), isTrue);
    expect(kLiquidGlassEnabled.value, isFalse);

    await tester.tap(find.text('液态玻璃').hitTestable());
    await tester.pumpAndSettle();
    expect(groupOf(tester).selectedIndex, AppearanceTier.liquidGlass.index);
    expect(kLiquidGlassEnabled.value, isTrue);
    expect(await SettingsRepository().getLiquidGlassEnabled(), isTrue);
    expect(await SettingsRepository().getBottomChromeBlurEnabled(), isTrue);
    expect(kSecondaryPlayerEnabled.value, isTrue);

    await tester.tap(find.text('经典').hitTestable());
    await tester.pumpAndSettle();
    expect(groupOf(tester).selectedIndex, AppearanceTier.classic.index);
    expect(kLiquidGlassEnabled.value, isFalse);
    expect(kBottomChromeBlurEnabled.value, isFalse);
    expect(await SettingsRepository().getLiquidGlassEnabled(), isFalse);
    expect(await SettingsRepository().getBottomChromeBlurEnabled(), isFalse);
  });

  testWidgets('窄屏 320dp 下三段不溢出', (tester) async {
    await pumpSelector(tester, width: 320);
    expect(tester.getSize(find.byType(M3EToggleButtonGroup)).width, 288.0);
    expect(tester.takeException(), isNull);
  });
}