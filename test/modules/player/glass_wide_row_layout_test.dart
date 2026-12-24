import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/layout/bottom_chrome_dimens.dart';
import 'package:md3music/core/layout/bottom_chrome_sink.dart';
import 'package:md3music/core/layout/glass_wide_row.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/core/services/desktop_lyric_service.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/player/secondary_mini_player.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';

/// 液态玻璃**宽屏同排**布局的端到端几何回归（壳层 Dock + 悬浮胶囊）。
///
/// 断言的是「用户看到的关系」：胶囊在左、Dock 在右、间距固定、整组左右留白
/// 相等、两者底边齐平。算法本身另由 `test/core/layout/glass_wide_row_test.dart`
/// 覆盖；这里验的是**两个真身确实落在同一份几何上**。
///
/// 只比解析几何、不比 prism 内部药丸的像素矩形：`FloatingNavigationBar` 的
/// `_PressTransform` 在静止态也有极小的内缩（实测左右各 3dp），拿它的矩形去
/// 比对会引入与布局无关的噪声。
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

void _setViewport(WidgetTester tester, Size logical) {
  tester.view.devicePixelRatio = 3.0;
  tester.view.physicalSize = Size(logical.width * 3, logical.height * 3);
  addTearDown(tester.view.reset);
}

void main() {
  late _Player player;
  late CarModeProvider carMode;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // 胶囊文字按钮会取 `DesktopLyricService.instance`，其构造器启动的周期巡检
    // 定时器不参与用例收尾的 pending 检查；走测试专用 API 取消并禁止重启。
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();
    kLiquidGlassEnabled.value = true;
    kSecondaryPlayerEnabled.value = true;
    kSecondaryPlayerOnPrimaryPages.value = true;
    kSecondaryPlayerDock.value = SecondaryPlayerDockSide.center;
    glassDockRowSlot = GlassWideRowGeometry.inactive;
    PlayerPanelSignal.expansion.value = 0.0;
    PlayerPanelSignal.publishAnchor(top: 0, bottom: 0);
    player = _Player();
    carMode = CarModeProvider();
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kSecondaryPlayerEnabled.value = false;
    kSecondaryPlayerOnPrimaryPages.value = true;
    kSecondaryPlayerDock.value = SecondaryPlayerDockSide.center;
    glassDockRowSlot = GlassWideRowGeometry.inactive;
    PlayerPanelSignal.expansion.value = 0.0;
    PlayerPanelSignal.publishAnchor(top: 0, bottom: 0);
    player.dispose();
    carMode.dispose();
  });

  Widget host({bool capsulePresent = true}) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerProvider>.value(value: player),
        ChangeNotifierProvider<CarModeProvider>.value(value: carMode),
        ChangeNotifierProvider<DeviceProvider>(create: (_) => DeviceProvider()),
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
        ChangeNotifierProvider<TabConfigProvider>(
          create: (_) => TabConfigProvider(),
        ),
      ],
      child: MaterialApp(
        home: ResponsiveScaffold(
          // 五项：与默认可见 tab 数一致，Dock 按自然宽 446 排布。
          destinations: const <NavigationDestination>[
            NavigationDestination(icon: Icon(Icons.home_outlined), label: '发现'),
            NavigationDestination(
              icon: Icon(Icons.favorite_outline),
              label: '收藏',
            ),
            NavigationDestination(
              icon: Icon(Icons.grid_view_outlined),
              label: 'LaunchPad',
            ),
            NavigationDestination(
              icon: Icon(Icons.library_music_outlined),
              label: '本地音乐',
            ),
            NavigationDestination(icon: Icon(Icons.person_outline), label: '我的'),
          ],
          railDestinations: const <NavigationRailDestination>[],
          drawerDestinations: const <NavigationDrawerDestination>[],
          selectedIndex: 0,
          onDestinationSelected: (int _) {},
          glassWideRowCapsulePresent: capsulePresent,
          body: SecondaryMiniPlayerHost(
            ownsBottomBar: true,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }

  /// 胶囊可见本体：玻璃态是 prism `LiquidGlass`，非玻璃态是 32dp 圆角 Material。
  Rect capsuleRect(WidgetTester tester) {
    final byMaterial = find.descendant(
      of: find.byType(SecondaryMiniPlayer),
      matching: find.byWidgetPredicate(
        (w) => w is Material && w.borderRadius == BorderRadius.circular(32),
      ),
    );
    final byGlass = find.descendant(
      of: find.byType(SecondaryMiniPlayer),
      matching: find.byType(prism.LiquidGlass),
    );
    final finder = byMaterial.evaluate().isNotEmpty ? byMaterial : byGlass;
    expect(finder, findsWidgets, reason: '胶囊应可定位');
    return tester.getRect(finder.first);
  }

  testWidgets('1280×800：胶囊在左、Dock 在右、间距固定、整组居中', (tester) async {
    _setViewport(tester, const Size(1280, 800));
    await tester.pumpWidget(host());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final row = glassDockRowSlot;
    expect(row.active, isTrue, reason: '宽屏同排应生效');
    final capsule = capsuleRect(tester);
    final dock = tester.getRect(find.byType(prism.NavigationDock));

    // 1) 胶囊真身严格落在发布几何给的槽位上（左缘 + 宽）。
    expect(capsule.left, closeTo(row.clusterLeft, 0.5));
    expect(capsule.width, closeTo(row.capsuleWidth, 0.5));
    expect(capsule.width, BottomChromeDimens.discTrackMaxWidth);

    // 2) Dock 根盒严格落在发布几何给的位置上。
    expect(dock.left, closeTo(row.dockBoxLeft, 0.5));
    expect(dock.width, closeTo(row.dockBoxWidth, 0.5));

    // 3) 因此「胶囊右缘 → Dock 药丸左缘」= kGlassRowGap（几何口径）。
    expect(row.dockPillLeft - capsule.right, closeTo(kGlassRowGap, 0.5));

    // 4) 整组居中：两侧留白相等。
    expect(row.clusterLeft, closeTo(1280 - row.clusterRight, 0.5));

    // 5) 底边齐平（同一个 bottomMargin 基线）。
    expect(capsule.bottom, closeTo(800 - row.bottomMargin, 0.5));
  });

  testWidgets('869×400：手机横屏同样同排且居中', (tester) async {
    _setViewport(tester, const Size(869, 400));
    await tester.pumpWidget(host());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final row = glassDockRowSlot;
    expect(row.active, isTrue);
    final capsule = capsuleRect(tester);
    expect(capsule.left, closeTo(row.clusterLeft, 0.5));
    expect(capsule.width, closeTo(row.capsuleWidth, 0.5));
    expect(capsule.width, greaterThanOrEqualTo(kGlassRowMinCapsuleWidth));
    expect(
      row.dockPillLeft - capsule.right,
      closeTo(kGlassRowGap, 0.5),
      reason: '胶囊与 Dock 间距固定',
    );
    expect(row.clusterLeft, closeTo(869 - row.clusterRight, 0.5));
  });

  testWidgets('800×1280（Pad 竖屏）：不进入同排，胶囊仍居中', (tester) async {
    _setViewport(tester, const Size(800, 1280));
    await tester.pumpWidget(host());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(glassDockRowSlot.active, isFalse, reason: '竖屏必须保持堆叠形态');
    final capsule = capsuleRect(tester);
    // 中心停靠 + Pad 限宽 400 → 左右各留 (800 − 400) / 2。
    expect(capsule.width, closeTo(BottomChromeDimens.discTrackMaxWidth, 0.5));
    expect(capsule.left, closeTo((800 - 400) / 2, 0.5));
  });

  testWidgets('无胶囊（无歌 / 车机）：Dock 独占一行并居中', (tester) async {
    _setViewport(tester, const Size(1280, 800));
    await tester.pumpWidget(host(capsulePresent: false));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final row = glassDockRowSlot;
    expect(row.active, isTrue);
    expect(row.capsuleWidth, 0);
    final dock = tester.getRect(find.byType(prism.NavigationDock));
    expect(dock.left, closeTo(row.dockBoxLeft, 0.5));
    expect(
      dock.left,
      closeTo(1280 - dock.right, 0.5),
      reason: '没有胶囊时 Dock 必须整体居中，不能留半行空白',
    );
  });

  /// 拖动胶囊展开播放页时，右侧 Dock **必须一动不动**。
  ///
  /// 用户实测反馈（2026-11-27）：同排形态下 Dock 会先跳下去一段、再跟着手指
  /// 继续下移 —— 那是面板下沉链（[BottomChromeSink] 吃
  /// `PlayerPanelSignal.expansion`）造成的，而右侧并不是被拖动的对象。
  /// 修法：同排时不给 Dock 接下沉源。本用例把展开进度从 0 推到 1 逐档验证。
  testWidgets('同排：面板展开过程中 Dock 位置/尺寸完全不变', (tester) async {
    _setViewport(tester, const Size(1280, 800));
    await tester.pumpWidget(host());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final Rect before = tester.getRect(find.byType(prism.NavigationDock));

    // 模拟拖拽展开：把展开进度按 0.05 步长推到 1，每一档都重建一帧。
    for (var i = 1; i <= 20; i++) {
      PlayerPanelSignal.expansion.value = i / 20;
      await tester.pump();
      final Rect now = tester.getRect(find.byType(prism.NavigationDock));
      expect(
        now,
        before,
        reason: '展开进度 ${i / 20}：Dock 不得发生任何位移或缩放',
      );
    }

    // 收回去同样不动。
    PlayerPanelSignal.expansion.value = 0.0;
    await tester.pump();
    expect(tester.getRect(find.byType(prism.NavigationDock)), before);
  });

  /// 竖屏堆叠形态**保留**面板下沉（既有观感），不能被上一条误改。
  testWidgets('竖屏堆叠：面板展开仍会推动 Dock 下沉（既有行为）', (tester) async {
    _setViewport(tester, const Size(400, 869));
    await tester.pumpWidget(host());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(glassDockRowSlot.active, isFalse);
    final Rect before = tester.getRect(find.byType(prism.NavigationDock));
    PlayerPanelSignal.expansion.value = 1.0;
    await tester.pump(const Duration(milliseconds: 16));
    final Rect after = tester.getRect(find.byType(prism.NavigationDock));
    expect(
      after.top,
      greaterThan(before.top),
      reason: '竖屏堆叠形态下 Dock 仍应被面板推下去（既有行为不变）',
    );
    PlayerPanelSignal.expansion.value = 0.0;
    await tester.pump();
  });

  // ── 收起行程的末帧连续性（2026-11-28 报障「动画太生硬」的成因一）──
  //
  // 旧实现按 `slot.row` 二选一摆位：`collapse` 一到 1，`row` 翻 false，宿主
  // 立刻切成 `left:0, right:0` 全宽 —— 胶囊两侧各丢 16dp，末帧硬跳 32dp。
  // 修法是改按 `slot.wide`（几何是否完整接管）判。下面两条钉住它。

  /// 用**真实**收起动画把进度推到 `hideNavigation` 目标后再泵一段时间，
  /// 让 `_chromeHide` 走完 260ms，然后量胶囊矩形。
  ///
  /// 不能用外层合成 `BottomChromeScope`：`ResponsiveScaffold` 自己在 build 里
  /// 提供 scope，外层会被覆盖（实测拿到的是同排端点）。
  Future<Rect> capsuleAtSettledCollapse(
    WidgetTester tester, {
    required bool hidden,
  }) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider<CarModeProvider>.value(value: carMode),
          ChangeNotifierProvider<DeviceProvider>(create: (_) => DeviceProvider()),
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ChangeNotifierProvider<TabConfigProvider>(
            create: (_) => TabConfigProvider(),
          ),
        ],
        child: MaterialApp(
          home: ResponsiveScaffold(
            destinations: const <NavigationDestination>[
              NavigationDestination(
                icon: Icon(Icons.home_outlined),
                label: '发现',
              ),
              NavigationDestination(
                icon: Icon(Icons.favorite_outline),
                label: '收藏',
              ),
            ],
            railDestinations: const <NavigationRailDestination>[],
            drawerDestinations: const <NavigationDrawerDestination>[],
            selectedIndex: 0,
            onDestinationSelected: (int _) {},
            hideNavigation: hidden,
            glassWideRowCapsulePresent: true,
            body: SecondaryMiniPlayerHost(
              ownsBottomBar: true,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return capsuleRect(tester);
  }

  testWidgets('横屏：收起动画临近结束（0.999 → 1.0）胶囊不得跳变', (tester) async {
    _setViewport(tester, const Size(1280, 800));
    // 展开态：Dock 在场（collapse = 0）。
    final shown = await capsuleAtSettledCollapse(tester, hidden: false);
    // 收起态：Dock 已让位（collapse = 1）。
    final hidden = await capsuleAtSettledCollapse(tester, hidden: true);

    // 两端的宽度必须相同（旧实现在此处从 400 跳到全宽，差 880dp）。
    expect(
      hidden.width,
      closeTo(shown.width, 1.0),
      reason: '收起前后胶囊宽度应一致，实际 ${shown.width} → ${hidden.width}',
    );
    // 左缘两端的差应等于「槽位横移量」，而不是忽然归 0。
    expect(hidden.left, greaterThan(0.0), reason: '不得贴屏幕左缘（全出血）');
    expect(hidden.right, lessThan(1280.0), reason: '不得贴屏幕右缘（全出血）');
  });

  testWidgets('横屏收起后：胶囊仍保持两侧 16dp 内缩，不是全出血', (tester) async {
    _setViewport(tester, const Size(1280, 800));
    final hidden = await capsuleAtSettledCollapse(tester, hidden: true);
    expect(
      hidden.width,
      lessThan(1280.0 - 2 * BottomChromeDimens.capsuleSideInset + 1.0),
      reason: '可见宽必须小于「屏宽 − 两侧内缩」，实际 ${hidden.width}',
    );
    expect(hidden.left, greaterThanOrEqualTo(0.0));
    expect(hidden.right, lessThanOrEqualTo(1280.0));
  });
}
