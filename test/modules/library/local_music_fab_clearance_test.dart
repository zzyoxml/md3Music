import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/layout/bottom_chrome_scope.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/core/services/desktop_lyric_service.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/library/library_page.dart';
import 'package:md3music/modules/player/secondary_mini_player.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/library_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
// 同上：material_ui 自家的 MaterialLocalizations 与 flutter/material 同名不同型。
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

class _Player extends PlayerProvider {
  @override
  Song? get currentSong => Song(
        id: 's0',
        title: '标题',
        artist: '歌手',
        album: '专辑',
        duration: const Duration(seconds: 60),
      );

  @override
  bool get isPlaying => true;
}

/// 主页场景下的 FAB 与悬浮胶囊几何：加号必须完整露在胶囊之上，
/// 不被遮挡（玻璃开启、Dock 槽位高 94 的机型等效口径）。
void main() {
  // 桌面歌词按钮（PlayerBarLyricButton）在 build 时会取 DesktopLyricService
  // 单例，其构造器启动周期巡检 Timer；在根 Zone 预热，避免 FakeAsync 区收尾
  // 被判「A Timer is still pending」（同 secondary_mini_player_test）。
  Zone.root.run<void>(() => DesktopLyricService.instance);

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    installFakeSecureStorage();
    // 玻璃 + 悬浮形态全开（与真实 app 的 apply 口径一致）。
    kLiquidGlassEnabled.value = true;
    kSecondaryPlayerEnabled.value = true;
    kSecondaryPlayerOnPrimaryPages.value = true;
    glassDockSlotHeight = 94;
  });

  tearDown(() {
    uninstallFakeSecureStorage();
    kLiquidGlassEnabled.value = false;
    kSecondaryPlayerEnabled.value = false;
    kSecondaryPlayerOnPrimaryPages.value = false;
    glassDockSlotHeight = 0;
  });

  testWidgets('玻璃开：主页加号完整露出在悬浮胶囊之上', (tester) async {
    tester.view.devicePixelRatio = 3.0;
    tester.view.physicalSize = const Size(400 * 3, 869 * 3);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: const MediaQueryData(
              size: Size(400, 869),
              padding: EdgeInsets.only(bottom: 24),
              viewPadding: EdgeInsets.only(bottom: 24),
            ),
            child: MultiProvider(
              providers: [
                ChangeNotifierProvider<LibraryProvider>.value(
                    value: LibraryProvider()),
                ChangeNotifierProvider<PlayerProvider>.value(value: _Player()),
                ChangeNotifierProvider<LocalFavoritesProvider>(
                  create: (_) => LocalFavoritesProvider(),
                ),
                ChangeNotifierProvider<TabConfigProvider>(
                  create: (_) => TabConfigProvider(),
                ),
                ChangeNotifierProvider<CarModeProvider>(
                  create: (_) => CarModeProvider(),
                ),
                ChangeNotifierProvider<DeviceProvider>(
                  create: (_) => DeviceProvider(),
                ),
                ChangeNotifierProvider<ThemeProvider>(
                  create: (_) => ThemeProvider(),
                ),
              ],
              child: Scaffold(
                appBar: AppBar(title: const Text('外壳')),
                // 玻璃壳层与 Dock 同款口径：body 延伸到 Dock 背后。
                extendBody: true,
                bottomNavigationBar: NavigationBar(
                  selectedIndex: 0,
                  destinations: [
                    NavigationDestination(
                      icon: const Icon(Icons.library_music_outlined),
                      label: '音乐库',
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.album_outlined),
                      label: '封面流',
                    ),
                  ],
                ),
                body: BottomChromeScope(
                  hasBottomChrome: true,
                  bottomChromeCollapse: 0,
                  // 与 app._buildBody 同款壳层宿主：注入播放条预留 padding、
                  // 承载悬浮胶囊（与真实几何一致）。
                  child: SecondaryMiniPlayerHost(
                    ownsBottomBar: true,
                    child: TickerMode(
                      enabled: false,
                      child: Column(
                        children: [Expanded(child: const LibraryPage())],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(seconds: 5));

    final fab = tester.getRect(find.byTooltip('扫描本地音乐'));
    expect(find.byType(SecondaryMiniPlayer), findsWidgets);
    // 加号底缘（距屏底）须 ≥ 胶囊抬高 + 本体高 64 + 间隙 8。
    // 悬浮胶囊坐在 Dock 顶之上：抬高 = glassDockSlotHeight(94)。
    const viewportBottom = 869.0;
    expect(
      viewportBottom - fab.bottom,
      greaterThanOrEqualTo(94 + 64 + 8),
      reason: '加号应完整露出在悬浮胶囊之上：fab=$fab',
    );
  });
}