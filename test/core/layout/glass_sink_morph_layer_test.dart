import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_tab_glyphs.dart';
import 'package:md3music/core/layout/bottom_chrome_sink.dart';
import 'package:md3music/core/layout/glass_sink_morph_layer.dart';
import 'package:md3music/core/layout/glass_sink_row.dart';
import 'package:md3music/core/layout/glass_wide_row.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/core/services/desktop_lyric_service.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/player/full_player_route.dart';
import 'package:md3music/modules/player/secondary_mini_player.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';

/// 液态玻璃上划下沉（2026-12-26 重做）的端到端回归：
/// 1. 左轮廓收缩 + 右圆钮独立浮现、图标连续过渡；
/// 2. MiniPlayer 文字不缺失；
/// 3. 胶囊降高到与两侧圆钮等高；
/// 4. 右钮点击后既跳转又还原导航栏。
class _Player extends PlayerProvider {
  @override
  Song? get currentSong => Song(
    id: 's0',
    title: '那些年',
    artist: '胡夏',
    album: '专辑',
    duration: const Duration(seconds: 60),
  );

  @override
  bool get isPlaying => true;
}

void _setViewport(WidgetTester tester) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(400, 800);
  tester.view.padding = const FakeViewPadding(bottom: 16);
  tester.view.viewPadding = const FakeViewPadding(bottom: 16);
  addTearDown(() {
    tester.view.reset();
  });
}

/// 带真实选中态切换的壳层宿主：右钮点按后 `selectedIndex` 真的改成「我的」，
/// 回程动画按新选中项收束（模拟 app.dart 的 setState 链路）。
class _SinkTestHost extends StatefulWidget {
  const _SinkTestHost({
    required this.player,
    required this.carMode,
    required this.onSelected,
    this.hideNavigation = false,
  });

  final PlayerProvider player;
  final CarModeProvider carMode;
  final void Function(int) onSelected;
  final bool hideNavigation;

  @override
  State<_SinkTestHost> createState() => _SinkTestHostState();
}

class _SinkTestHostState extends State<_SinkTestHost> {
  int _selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerProvider>.value(value: widget.player),
        ChangeNotifierProvider<CarModeProvider>.value(value: widget.carMode),
        ChangeNotifierProvider<DeviceProvider>(create: (_) => DeviceProvider()),
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
        ChangeNotifierProvider<TabConfigProvider>(
          create: (_) => TabConfigProvider(),
        ),
      ],
      child: MaterialApp(
        home: ResponsiveScaffold(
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
          selectedIndex: _selectedIndex,
          onDestinationSelected: (int index) {
            widget.onSelected(index);
            setState(() => _selectedIndex = index);
          },
          scrollCollapseEnabled: true,
          hideNavigation: widget.hideNavigation,
          body: SecondaryMiniPlayerHost(
            ownsBottomBar: true,
            tabId: 'discover',
            child: ListView.builder(
              key: const Key('list'),
              itemCount: 60,
              itemExtent: 80,
              itemBuilder: (BuildContext context, int i) =>
                  SizedBox(height: 80, child: Text('row $i')),
            ),
          ),
        ),
      ),
    );
  }
}

void main() {
  late _Player player;
  late CarModeProvider carMode;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();
    kLiquidGlassEnabled.value = true;
    kGlassSinkRightTabId.value = 'user';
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
    kGlassSinkRightTabId.value = 'user';
    kSecondaryPlayerEnabled.value = false;
    kSecondaryPlayerOnPrimaryPages.value = true;
    kSecondaryPlayerDock.value = SecondaryPlayerDockSide.center;
    glassDockRowSlot = GlassWideRowGeometry.inactive;
    PlayerPanelSignal.expansion.value = 0.0;
    PlayerPanelSignal.publishAnchor(top: 0, bottom: 0);
    player.dispose();
    carMode.dispose();
  });

  Widget host({
    required void Function(int) onSelected,
    bool hideNavigation = false,
  }) {
    return _SinkTestHost(
      player: player,
      carMode: carMode,
      onSelected: onSelected,
      hideNavigation: hideNavigation,
    );
  }

  Rect capsuleRect(WidgetTester tester) {
    final Finder glass = find.descendant(
      of: find.byType(SecondaryMiniPlayer),
      matching: find.byType(prism.LiquidGlass),
    );
    expect(glass, findsWidgets, reason: '胶囊玻璃面应可定位');
    return tester.getRect(glass.first);
  }

  /// 上滑过阈值并把收起动画推到落点（手指仍按住，避免甩动/惯性干扰）。
  Future<void> collapseByScroll(WidgetTester tester) async {
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    await gesture.moveBy(const Offset(0, -16));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -16));
    await tester.pump();
    for (int i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 16));
  }

  testWidgets('多指：上拉按住时滚动收起立即取消上拉，胶囊 State 不重建，收起后可再上拉', (
    WidgetTester tester,
  ) async {
    _setViewport(tester);
    playerDragActive.value = false;
    PlayerPanelSignal.expansion.value = 0.0;
    addTearDown(() {
      playerDragActive.value = false;
      PlayerPanelSignal.expansion.value = 0.0;
    });
    await tester.pumpWidget(host(onSelected: (_) {}));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final State beforeState = tester.state(find.byType(SecondaryMiniPlayer));

    // 一指按住上拉（不松手）：跟手覆盖层激活、进度 > 0。
    final TestGesture pull = await tester.startGesture(
      capsuleRect(tester).center,
      pointer: 1,
    );
    addTearDown(pull.removePointer);
    await pull.moveBy(const Offset(0, -80));
    await tester.pump();
    expect(playerDragActive.value, isTrue);
    expect(PlayerPanelSignal.expansion.value, greaterThan(0.0));

    // 另一指滚动页面触发下沉形变：必须立即取消上拉、清空覆盖层进度。
    final TestGesture scroll = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
      pointer: 2,
    );
    addTearDown(scroll.removePointer);
    await scroll.moveBy(const Offset(0, -16));
    await tester.pump();
    await scroll.moveBy(const Offset(0, -16));
    await tester.pump();
    // 收敛动画起步：第一帧记录起点、第二帧进度才进入 (0,1)，形变监听随之取消上拉。
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      playerDragActive.value,
      isFalse,
      reason: '另一指滚动触发形变时，按住中的上拉必须立刻取消，不能停在半途',
    );
    expect(PlayerPanelSignal.expansion.value, 0.0);
    for (int i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await scroll.up();
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      identical(tester.state(find.byType(SecondaryMiniPlayer)), beforeState),
      isTrue,
      reason: '形变层出现 / 消失不得因 Stack 子项换位而销毁重建胶囊 State',
    );
    expect(tester.takeException(), isNull);

    // 第一指抬起不能抛 defunct 异常，也不能触发进入播放页。
    await pull.up();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(activePlayerRoute, isNull);
    expect(tester.takeException(), isNull);

    // 形变落定后，新的上拉仍照常可用。
    final TestGesture pull2 = await tester.startGesture(
      capsuleRect(tester).center,
      pointer: 3,
    );
    addTearDown(pull2.removePointer);
    await pull2.moveBy(const Offset(0, -80));
    await tester.pump();
    expect(playerDragActive.value, isTrue, reason: '收起落定后上拉必须恢复正常');
    expect(PlayerPanelSignal.expansion.value, greaterThan(0.0));
    await pull2.up();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(PlayerPanelSignal.expansion.value, 0.0);
    expect(playerDragActive.value, isFalse);
  });

  testWidgets('上划收起到终态：轮廓 / 圆钮 / 图标 / 胶囊几何与文字逐项达标', (
    WidgetTester tester,
  ) async {
    _setViewport(tester);
    final List<int> taps = <int>[];
    await tester.pumpWidget(host(onSelected: taps.add));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(prism.NavigationDock), findsOneWidget);
    expect(find.byKey(const ValueKey('glass-sink-morph-layer')), findsNothing);
    final Rect expandedCapsule = capsuleRect(tester);

    // 起步阶段抽取一帧：动画中途形变层已接管、Dock 已隐藏，且形变层挂在
    // 「胶囊宿主内部、胶囊之下」（参考视频的层叠：胶囊压在收缩中的轮廓上）。
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    await gesture.moveBy(const Offset(0, -16));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -16));
    await tester.pump();
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      find.byKey(const ValueKey('glass-sink-morph-layer')),
      findsOneWidget,
      reason: '滚动收起开始后由形变叠加层接管视觉',
    );
    expect(find.byType(prism.NavigationDock), findsNothing);
    expect(
      find.descendant(
        of: find.byType(SecondaryMiniPlayerHost),
        matching: find.byKey(const ValueKey('glass-sink-morph-layer')),
      ),
      findsOneWidget,
      reason: '形变层必须挂在胶囊宿主内部（胶囊之下），胶囊才能浮在轮廓之上',
    );
    // 同步：同一帧里胶囊宽度已经开始收缩、底边也已经开始下移（不再等收窄完再落）。
    final Rect midCapsule = capsuleRect(tester);
    expect(
      midCapsule.width,
      lessThan(expandedCapsule.width - 1),
      reason: '宽度收缩进行中',
    );
    expect(
      midCapsule.bottom,
      greaterThan(expandedCapsule.bottom + 1),
      reason: '下移与宽度收缩同步进行',
    );
    expect(
      midCapsule.height,
      lessThan(expandedCapsule.height - 0.1),
      reason: '高度同比收缩（最终与圆钮等高）',
    );
    for (int i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 16));

    // 终态几何（400×800、系统底部净空 16dp）：
    // 收起行底边 = 800 − (16 + 12) = 772，行高 56 → 顶边 716。
    const Rect leftRect = Rect.fromLTRB(16, 716, 72, 772);
    const Rect rightRect = Rect.fromLTRB(328, 716, 384, 772);
    expect(
      tester.getRect(find.byKey(const ValueKey('glass-sink-morph-pill'))),
      leftRect,
      reason: 'navbar 外轮廓从底部整行左锚收缩成左侧圆钮',
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('glass-sink-right-bubble'))),
      rightRect,
      reason: '右侧圆钮外轮廓单独浮现，位置固定',
    );
    expect(
      tester.getCenter(find.byKey(const ValueKey('glass-sink-left-icon'))),
      leftRect.center,
      reason: '当前页图标连续过渡到左圆钮中心',
    );
    expect(
      tester.getCenter(find.byKey(const ValueKey('glass-sink-right-icon'))),
      rightRect.center,
      reason: '「我的」图标连续过渡到右圆钮中心',
    );

    // 胶囊：左右内收到两钮之间、高度 56 = 圆钮高、底边与圆钮齐平。
    final Rect capsule = capsuleRect(tester);
    expect(capsule.left, closeTo(76, 0.6));
    expect(capsule.right, closeTo(324, 0.6));
    expect(capsule.top, closeTo(716, 0.6));
    expect(capsule.bottom, closeTo(772, 0.6));
    expect(capsule.height, closeTo(kGlassSinkButtonSize, 0.6));

    // 文字不缺失（旧实现 0.55 处已整体淡出）。
    expect(find.text('那些年'), findsOneWidget);
    expect(find.text('胡夏'), findsOneWidget);
    final Finder title = find.text('那些年');
    expect(tester.getRect(title).overlaps(capsule), isTrue);

    // 圆钮可点 + 无障碍标签。
    expect(find.byKey(const ValueKey('glass-sink-left-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('glass-sink-right-button')), findsOneWidget);
    expect(find.byTooltip('还原导航栏'), findsOneWidget);
    expect(find.byTooltip('我的'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SecondaryMiniPlayerHost),
        matching: find.byKey(const ValueKey('glass-sink-morph-layer')),
      ),
      findsOneWidget,
    );
  });

  testWidgets('右钮点击：既跳转「我的」又还原导航栏（Dock 回场）', (
    WidgetTester tester,
  ) async {
    _setViewport(tester);
    final List<int> taps = <int>[];
    await tester.pumpWidget(host(onSelected: taps.add));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await collapseByScroll(tester);
    expect(find.byType(prism.NavigationDock), findsNothing);

    await tester.tap(find.byKey(const ValueKey('glass-sink-right-button')));
    await tester.pump();
    expect(taps, <int>[4], reason: '右钮 = 「我的」tab 下标');

    for (int i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      find.byType(prism.NavigationDock),
      findsOneWidget,
      reason: '点右钮后导航栏必须回来',
    );
    expect(find.byKey(const ValueKey('glass-sink-morph-layer')), findsNothing);
    final Rect capsule = capsuleRect(tester);
    expect(capsule.height, closeTo(64, 0.6), reason: '胶囊恢复展开态高度');
    expect(capsule.width, closeTo(368, 0.6), reason: '胶囊恢复通栏宽');
  });

  testWidgets('右钮按配置跳转：设为「收藏」后图标、名称与下标都跟随', (
    WidgetTester tester,
  ) async {
    _setViewport(tester);
    kGlassSinkRightTabId.value = 'favorites';
    final List<int> taps = <int>[];
    await tester.pumpWidget(host(onSelected: taps.add));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await collapseByScroll(tester);

    const Rect rightRect = Rect.fromLTRB(328, 716, 384, 772);
    expect(
      tester.getCenter(find.byKey(const ValueKey('glass-sink-right-icon'))),
      rightRect.center,
      reason: '所选「收藏」图标应落到右圆钮中心',
    );
    expect(find.byTooltip('收藏'), findsOneWidget);
    expect(find.byTooltip('我的'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('glass-sink-right-button')));
    await tester.pump();
    expect(taps, <int>[1], reason: '右钮应转到收藏 tab 下标');
    for (int i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(prism.NavigationDock), findsOneWidget);
  });

  testWidgets('左钮点击：还原导航栏（不重复触发切 tab 之外的跳转）', (
    WidgetTester tester,
  ) async {
    _setViewport(tester);
    final List<int> taps = <int>[];
    await tester.pumpWidget(host(onSelected: taps.add));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await collapseByScroll(tester);

    await tester.tap(find.byKey(const ValueKey('glass-sink-left-button')));
    await tester.pump();
    expect(taps, <int>[0]);
    for (int i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(prism.NavigationDock), findsOneWidget);
    expect(find.byKey(const ValueKey('glass-sink-morph-layer')), findsNothing);
  });

  testWidgets('进入二级页面（路由转场）：Dock 随槽位收缩下移并裁出屏外', (
    WidgetTester tester,
  ) async {
    _setViewport(tester);
    await tester.pumpWidget(host(onSelected: (_) {}));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final Finder dock = find.byType(prism.NavigationDock);
    expect(dock, findsOneWidget);
    final Rect before = tester.getRect(dock);

    // 进入二级页：hideNavigation 翻真，驱动转场收起动画。
    await tester.pumpWidget(host(onSelected: (_) {}, hideNavigation: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final Finder midDock = find.byType(prism.NavigationDock);
    expect(midDock, findsOneWidget);
    final Rect mid = tester.getRect(midDock);
    expect(
      mid.top,
      greaterThan(before.top + 2),
      reason: '路由转场中 Dock 应随槽位收缩整体下移（不是原地停到结束瞬间消失）',
    );
    expect(
      find.byKey(const ValueKey('glass-sink-morph-layer')),
      findsNothing,
      reason: '路由转场不得触发上划形变层',
    );
    await tester.pumpAndSettle();
    expect(find.byType(prism.NavigationDock), findsNothing);
  });

  testWidgets('标签度量缓存：tabs 文案变化后同 State 重建仍刷新文本', (
    WidgetTester tester,
  ) async {
    Widget buildLayer(List<String> labels) {
      return MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => GlassSinkMorphLayer(
              progress: 0.1,
              screen: const Size(400, 800),
              safeBottom: 16,
              barHeight: 62,
              tabs: <GlassSinkTab>[
                for (int i = 0; i < labels.length; i++)
                  GlassSinkTab(
                    glyph: glassGlyphForTab(i == 0 ? 'discover' : 'favorites'),
                    label: labels[i],
                    tabId: i == 0 ? 'discover' : 'favorites',
                  ),
              ],
              selectedIndex: 0,
              onTap: (_) {},
              style: prism.LiquidGlassStyle.pill(
                prismColorSchemeFrom(context),
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildLayer(const <String>['发现', '收藏']));
    await tester.pump();
    expect(find.text('发现'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);

    await tester.pumpWidget(buildLayer(const <String>['搜索', '本地']));
    await tester.pump();
    expect(find.text('发现'), findsNothing);
    expect(find.text('收藏'), findsNothing);
    expect(find.text('搜索'), findsOneWidget);
    expect(find.text('本地'), findsOneWidget);
  });

  testWidgets('形变层同步中途（t=0.5）：图标沿连线走、标签已淡出、点击未接管', (
    WidgetTester tester,
  ) async {
    final List<GlassSinkTab> tabs = <GlassSinkTab>[
      GlassSinkTab(glyph: glassGlyphForTab('discover'), label: '发现', tabId: 'discover'),
      GlassSinkTab(glyph: glassGlyphForTab('favorites'), label: '收藏', tabId: 'favorites'),
      GlassSinkTab(glyph: glassGlyphForTab('launchpad'), label: 'LaunchPad', tabId: 'launchpad'),
      GlassSinkTab(glyph: glassGlyphForTab('library'), label: '本地音乐', tabId: 'library'),
      GlassSinkTab(glyph: glassGlyphForTab('user'), label: '我的', tabId: 'user'),
    ];
    const double progress = 0.5;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => GlassSinkMorphLayer(
              progress: progress,
              screen: const Size(400, 800),
              safeBottom: 16,
              barHeight: 62,
              tabs: tabs,
              selectedIndex: 0,
              onTap: (_) {},
              style: prism.LiquidGlassStyle.pill(
                prismColorSchemeFrom(context),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 轮廓处于半程：宽 = lerp(358, 56, 0.5) = 207，左缘 = lerp(21, 16, 0.5)。
    final Rect pill = tester.getRect(
      find.byKey(const ValueKey('glass-sink-morph-pill')),
    );
    expect(pill.width, closeTo((358 + 56) / 2, 0.6));
    expect(pill.left, closeTo(18.5, 0.6));
    // 右轮廓已浮现（t=0.5 时 ease-out 已接近满不透明度）。
    expect(
      find.byKey(const ValueKey('glass-sink-right-bubble')),
      findsOneWidget,
    );
    // 标签前 40% 进度 ease-out 淡出完毕。
    expect(find.text('发现'), findsNothing);
    // 形变过半（kGlassSinkTapMorphThreshold=0.6）前不接管点击。
    expect(find.byKey(const ValueKey('glass-sink-left-button')), findsNothing);
    expect(find.byKey(const ValueKey('glass-sink-right-button')), findsNothing);
    // 图标尺寸处于 28 → 24 的中段（26），位置在 Dock 项与圆钮中心之间。
    final Rect leftIcon = tester.getRect(
      find.byKey(const ValueKey('glass-sink-left-icon')),
    );
    expect(leftIcon.width, closeTo(26, 0.6));
    expect(leftIcon.center.dx, closeTo((67 + 44) / 2, 0.6));
    final Rect rightIcon = tester.getRect(
      find.byKey(const ValueKey('glass-sink-right-icon')),
    );
    expect(rightIcon.width, closeTo(26, 0.6));
    expect(rightIcon.center.dx, closeTo((333 + 356) / 2, 0.6));
  });

  testWidgets('右钮 tab 与当前页相同：左右图标分别落到左右圆钮中心', (
    WidgetTester tester,
  ) async {
    _setViewport(tester);
    final List<GlassSinkTab> tabs = <GlassSinkTab>[
      GlassSinkTab(
        glyph: glassGlyphForTab('discover'),
        label: '发现',
        tabId: 'discover',
      ),
      GlassSinkTab(
        glyph: glassGlyphForTab('favorites'),
        label: '收藏',
        tabId: 'favorites',
      ),
      GlassSinkTab(
        glyph: glassGlyphForTab('launchpad'),
        label: 'LaunchPad',
        tabId: 'launchpad',
      ),
      GlassSinkTab(
        glyph: glassGlyphForTab('library'),
        label: '本地音乐',
        tabId: 'library',
      ),
      GlassSinkTab(
        glyph: glassGlyphForTab('user'),
        label: '我的',
        tabId: 'user',
      ),
    ];
    final List<int> taps = <int>[];
    Widget buildLayer({required String rightTabId}) {
      return MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => GlassSinkMorphLayer(
              progress: 1.0,
              screen: const Size(400, 800),
              safeBottom: 16,
              barHeight: 62,
              tabs: tabs,
              selectedIndex: 1,
              rightTabId: rightTabId,
              onTap: taps.add,
              style: prism.LiquidGlassStyle.pill(
                prismColorSchemeFrom(context),
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildLayer(rightTabId: 'favorites'));
    await tester.pump();
    const Rect leftRect = Rect.fromLTRB(16, 716, 72, 772);
    const Rect rightRect = Rect.fromLTRB(328, 716, 384, 772);
    expect(
      tester.getCenter(find.byKey(const ValueKey('glass-sink-left-icon'))),
      leftRect.center,
    );
    expect(
      tester.getCenter(find.byKey(const ValueKey('glass-sink-right-icon'))),
      rightRect.center,
      reason: '当前页与右钮同 tab 时右图标必须去右圆钮，不能跟到左侧',
    );
    expect(find.byTooltip('收藏'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('glass-sink-right-button')));
    expect(taps, <int>[1]);

    // 配置的 tab 不在可见列表：回退「我的」。
    await tester.pumpWidget(buildLayer(rightTabId: 'search'));
    await tester.pump();
    expect(find.byTooltip('我的'), findsOneWidget);
    expect(
      tester.getCenter(find.byKey(const ValueKey('glass-sink-right-icon'))),
      rightRect.center,
    );
    taps.clear();
    await tester.tap(find.byKey(const ValueKey('glass-sink-right-button')));
    expect(taps, <int>[4]);
  });
}