import '../../test_helpers/filesystem.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/modules/settings/settings_page.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:md3music/core/services/desktop_lyric_service.dart';

void main() {
    for (final width in [400.0, 900.0]) {
    testWidgets('设置三级导航进入与返回方向正确（宽 $width）', (tester) async {
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();

      useTestPathProvider('settings_transition');
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
            ChangeNotifierProvider(create: (_) => DeviceProvider()),
            ChangeNotifierProvider(create: (_) => CarModeProvider()),
            ChangeNotifierProvider(create: (_) => TabConfigProvider()),
          ],
          child: const MaterialApp(home: SettingsPage()),
        ),
      );
      await tester.pumpAndSettle();
      // 一级总览只显示「图标 + 标题」：分类说明不再作为副标题出现。
      expect(find.text('外观'), findsOneWidget);
      expect(find.text('主题、字体、导航与界面背景'), findsNothing);
      expect(find.text('音质、音效、播放行为与输出'), findsNothing);
      expect(find.text('版本、帮助与许可'), findsNothing);
      // 单行后行高与字号放大，避免一级总览显得拥挤。
      final appearanceTile = tester.widget<ListTile>(
        find.widgetWithText(ListTile, '外观'),
      );
      expect(appearanceTile.minTileHeight, 72);
      final appearanceTitle = tester.widget<Text>(
        find.descendant(
          of: find.widgetWithText(ListTile, '外观'),
          matching: find.text('外观'),
        ),
      );
      expect(appearanceTitle.style?.fontSize, 18);
      await tester.tap(find.widgetWithText(ListTile, '播放'));
      await tester.pumpAndSettle();

      double slideX(String page) {
        final list = find.byKey(PageStorageKey<String>(page));
        final slide = find.ancestor(
          of: list,
          matching: find.byType(SlideTransition),
        );
        return tester.widget<SlideTransition>(slide.first).position.value.dx;
      }

      const category = 'settings|category|播放';
      const subpage = 'settings|subpage|播放|屏幕、视频与弹幕';
      for (var round = 0; round < 2; round++) {
        // 返回后再次进入，覆盖上一次导航方向为 backward 的情况。
        await tester.tap(find.widgetWithText(ListTile, '屏幕、视频与弹幕'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 45));
        expect(slideX(category), lessThan(0), reason: '进入时旧页应向左退出');
        await tester.pump(const Duration(milliseconds: 45));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        expect(slideX(subpage), greaterThan(0), reason: '进入时新页应从右侧推进');
        await tester.pumpAndSettle();
        expect(slideX(subpage), 0);
        expect(find.descendant(of: find.byType(AppBar),
          matching: find.text('播放')), findsNothing,
          reason: '三级页顶栏只显示当前页标题，不重复上一级分类');
        expect(find.descendant(of: find.byType(AppBar),
          matching: find.text('屏幕、视频与弹幕')), findsOneWidget);

        await tester.tap(find.byIcon(Icons.arrow_back));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 45));
        expect(slideX(subpage), greaterThan(0), reason: '返回时旧页应向右退出');
        await tester.pump(const Duration(milliseconds: 45));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        expect(slideX(category), lessThan(0), reason: '返回时上级页应从左侧进入');
        await tester.pumpAndSettle();
        expect(slideX(category), 0);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}




