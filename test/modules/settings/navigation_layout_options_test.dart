import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart' show M3EToggleButtonGroup;
import 'package:material_ui/material_ui.dart';
import 'package:kupod_musicdisk/core/layout/responsive_layout.dart';
import 'package:kupod_musicdisk/modules/settings/settings_page.dart';
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:kupod_musicdisk/providers/tab_config_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
// path_provider 的平台测试接口，用于隔离设置页初始化时的原生缓存目录查询。
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:kupod_musicdisk/core/services/desktop_lyric_service.dart';

class _TestPaths extends PathProviderPlatform {
  @override
  Future<String?> getExternalStoragePath() async =>
      Directory('tmp/settings-navigation-options-test').absolute.path;
}

void main() {
  Future<void> open(WidgetTester tester) async {
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths();
    addTearDown(() => PathProviderPlatform.instance = paths);
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 2600);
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
    await tester.tap(find.text('导航与布局'));
    await tester.pumpAndSettle();
  }

  testWidgets('「导航与布局」只留有作用的選項', (tester) async {
    await open(tester);
    expect(find.text('滚动时收起导航栏'), findsOneWidget);
    // 底欄文字預設「仅当前页」，且排在第一個。
    final labels = tester.widget<M3EToggleButtonGroup>(
      find.widgetWithText(M3EToggleButtonGroup, '始终不显示').first,
    );
    expect((labels.actions.first.label! as Text).data, '仅当前页');
    expect(labels.selectedIndex, 0);
    expect(find.text('悬浮迷你播放器'), findsNothing);
    expect(find.text('封面连贯过渡'), findsNothing);
    expect(find.text('二级页面隐藏菜单底栏'), findsOneWidget);
    expect(find.text('一级页面使用悬浮底栏'), findsNothing);
    expect(find.text('滚动时播放条下沉'), findsNothing, reason: '只有液態玻璃用得到');
    expect(tester.takeException(), isNull);
  });

  testWidgets('播放進度可調', (tester) async {
    await open(tester);
    final before = kSecondaryPlayerProgressEnabled.value;
    addTearDown(() => kSecondaryPlayerProgressEnabled.value = before);
    await tester.tap(find.text('显示播放进度'));
    await tester.pumpAndSettle();
    expect(kSecondaryPlayerProgressEnabled.value, !before);
  });
}
