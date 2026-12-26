import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kupod_musicdisk/modules/settings/offline_cache_songs_page.dart';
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
      Directory('tmp/settings-offline-cache-entries-test').absolute.path;
}

void main() {
  testWidgets('兩列容量各自進入自己的歌曲頁，不再有「管理离线歌曲」', (tester) async {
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
    await tester.tap(find.widgetWithText(ListTile, '缓存与数据'));
    await tester.pumpAndSettle();
    expect(find.text('管理离线歌曲'), findsNothing);

    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    for (final (title, finalized) in [('离线固化数据', true), ('临时歌曲缓存', false)]) {
      await tester.tap(find.widgetWithText(ListTile, title));
      await settle();
      final page = tester.widget<OfflineCacheSongsPage>(
        find.byType(OfflineCacheSongsPage),
      );
      expect(page.finalized, finalized);
      await tester.pageBack();
      await settle();
      expect(find.byType(OfflineCacheSongsPage), findsNothing);
    }
    expect(tester.takeException(), isNull);
  });
}
