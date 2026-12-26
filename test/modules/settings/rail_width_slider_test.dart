import '../../test_helpers/filesystem.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/core/services/desktop_lyric_service.dart';
import 'package:md3music/modules/settings/settings_page.dart';
import 'package:md3music/modules/settings/settings_slider_row.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('侧边栏宽度滑块无节点（连续可调）', (tester) async {
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();
    useTestPathProvider('rail_width_slider');
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 900);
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
    await tester.tap(find.widgetWithText(ListTile, '外观'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '导航与窗口布局'));
    await tester.pumpAndSettle();
    final railRow = tester.widget<SettingsSliderRow>(
      find.byWidgetPredicate(
        (w) => w is SettingsSliderRow && w.title == '侧边栏宽度',
      ),
    );
    expect(railRow.divisions, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}