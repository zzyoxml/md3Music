import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/glass/glass_mode.dart';
import 'package:kupod_musicdisk/core/layout/bottom_chrome_scope.dart';
import 'package:kupod_musicdisk/core/layout/covered_navigation.dart';
import 'package:kupod_musicdisk/core/layout/glass_dock_raise.dart';
import 'package:kupod_musicdisk/core/layout/responsive_layout.dart';
import 'package:kupod_musicdisk/core/services/desktop_lyric_service.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/modules/library/library_page.dart';
import 'package:kupod_musicdisk/modules/player/secondary_mini_player.dart';
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/library_provider.dart';
import 'package:kupod_musicdisk/providers/local_favorites_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/providers/tab_config_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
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
  // 常驻计时器放到测试区之外，否则测试结束时会被当成泄漏。
  Zone.root.run<void>(() => DesktopLyricService.instance);

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    installFakeSecureStorage();
    // 玻璃 + 悬浮形态全开（与真实 app 的 apply 口径一致）。
    kLiquidGlassEnabled.value = true;
    glassDockSlotHeight = 94;
  });

  tearDown(() {
    uninstallFakeSecureStorage();
    kLiquidGlassEnabled.value = false;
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
    // ignore: avoid_print
    print('GEOMETRY fab=$fab');
    // ignore: avoid_print
    print('GEOMETRY capsule=${tester.getRect(find.byType(SecondaryMiniPlayer))}');
    // 加号底缘（距屏底）须 ≥ 胶囊抬高 + 本体高 64 + 间隙 8。
    // 悬浮胶囊坐在 Dock 顶之上：抬高 = glassDockSlotHeight(94)。
    const viewportBottom = 869.0;
    expect(
      viewportBottom - fab.bottom,
      greaterThanOrEqualTo(94 + 64 + 8),
      reason: '加号应完整露出在悬浮胶囊之上：fab=$fab',
    );
  });

  // 手機直向的真實外殼：底欄放在一級頁裡，頁面的底部留白已含 Dock 高度，
  // 加號與列表都不能再加一次。
  testWidgets('玻璃开：底栏在一级页里时，加号贴着胶囊，不会浮高一截', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 869);
    tester.view.padding = const FakeViewPadding(top: 30, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 30, bottom: 24);
    addTearDown(tester.view.reset);
    kHideNavBarOnSecondaryPages.value = true;
    kSecondaryCoverProgress.value = 0;

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => LibraryProvider()),
          ChangeNotifierProvider<PlayerProvider>(create: (_) => _Player()),
          ChangeNotifierProvider(create: (_) => LocalFavoritesProvider()),
          ChangeNotifierProvider(create: (_) => TabConfigProvider()),
          ChangeNotifierProvider(create: (_) => CarModeProvider()),
          ChangeNotifierProvider(create: (_) => DeviceProvider()),
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ],
        child: MaterialApp(
          home: ResponsiveScaffold(
            destinations: const [
              NavigationDestination(icon: Icon(Icons.home), label: '甲'),
              NavigationDestination(icon: Icon(Icons.search), label: '乙'),
            ],
            railDestinations: const [
              NavigationRailDestination(
                icon: Icon(Icons.home),
                label: Text('甲'),
              ),
              NavigationRailDestination(
                icon: Icon(Icons.search),
                label: Text('乙'),
              ),
            ],
            drawerDestinations: const [],
            selectedIndex: 0,
            onDestinationSelected: (_) {},
            hideNavigation: false,
            secondaryCover: kSecondaryCoverProgress,
            body: const SecondaryMiniPlayerHost(
              ownsBottomBar: true,
              tabId: 'library',
              child: ActiveTabScope(
                tabId: 'library',
                child: RootPageChrome(
                  tabId: 'library',
                  child: TickerMode(enabled: false, child: LibraryPage()),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle(const Duration(seconds: 5));

    final fab = tester.getRect(find.byTooltip('扫描本地音乐'));
    final capsule = tester.getRect(find.byType(SecondaryMiniPlayer));
    expect(capsule.top - fab.bottom, inInclusiveRange(8, 32));

    // 列表等用的共用避讓量也不得重複計入。
    expect(
      floatingPlayerBottomAvoidance(tester.element(find.byType(LibraryPage))),
      0,
    );
  });
}
