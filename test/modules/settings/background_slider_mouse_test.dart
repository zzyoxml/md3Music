import '../../test_helpers/filesystem.dart';
import 'package:flutter/gestures.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:md3music/core/services/desktop_lyric_service.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/modules/settings/settings_page.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // 全局服务在假时钟外初始化，避免其 Windows 周期探针遗留测试计时器。
  setUpAll(() {
    DesktopLyricService.instance;
  });
  testWidgets('Windows 背景模糊鼠标长按拖动并持久化', (tester) async {

    useTestPathProvider('background_slider_mouse');
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1600, 1000);
    addTearDown(tester.view.reset);
    final theme = ThemeProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: theme),
          ChangeNotifierProvider(create: (_) => DeviceProvider()),
          ChangeNotifierProvider(create: (_) => CarModeProvider()),
          ChangeNotifierProvider(create: (_) => TabConfigProvider()),
        ],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '外观'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '界面背景'));
    await tester.pumpAndSettle();
    // 模糊 / 透明度 / 文字阴影三条滑轨左右起止一致（文字阴影曾因左侧
    // 50px 空白比上方两条短 38px）。
    final sliders = find.byType(M3ESlider);
    expect(sliders, findsNWidgets(3));
    final blurWidth = tester.getSize(sliders.at(0)).width;
    expect(tester.getSize(sliders.at(1)).width, closeTo(blurWidth, 0.01));
    expect(
      tester.getSize(sliders.at(2)).width,
      closeTo(blurWidth, 0.01),
      reason: '文字阴影滑轨应与上方的模糊、透明度滑轨等长',
    );
    final slider = find.byType(M3ESlider).first;
    final rect = tester.getRect(slider);
    final gesture = await tester.startGesture(
      Offset(rect.left + rect.width * 0.66, rect.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 200));
    await gesture.moveTo(Offset(rect.left + rect.width * 0.3, rect.center.dy));
    await tester.pump();
    await gesture.moveTo(Offset(rect.left + rect.width * 0.15, rect.center.dy));
    await tester.pump();
    expect(tester.widget<M3ESlider>(slider).value, lessThan(10));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(theme.backgroundBlur, lessThan(10));
    final saved = theme.backgroundBlur;
    expect(
      (await SharedPreferences.getInstance()).getDouble('background_blur'),
      saved,
    );
    // 外部 Provider 更新仍须同步，不能为了拖动而永久缓存旧设置。
    await theme.setBackgroundBlur(25);
    await tester.pumpAndSettle();
    expect(tester.widget<M3ESlider>(slider).value, 25);
    await theme.setBackgroundBlur(saved);
    await tester.pumpAndSettle();
    final touch = await tester.startGesture(
      Offset(rect.left + rect.width * 0.2, rect.center.dy),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await touch.moveTo(Offset(rect.left + rect.width * 0.7, rect.center.dy));
    await tester.pump();
    await touch.moveTo(Offset(rect.left + rect.width * 0.8, rect.center.dy));
    await tester.pump();
    await touch.up();
    await tester.pumpAndSettle();
    expect(theme.backgroundBlur, greaterThan(20));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
