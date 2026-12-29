// 发现页 Launcher 编辑态回归：进入/退出编辑（真实内容 + 覆盖层）、长按拖动占位
// 与让位、取消回弹、⋯ 悬浮窗改尺寸/外形/卡片 UI/隐藏、圆角把手调大小、撤销。

import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/core/layout/bottom_chrome_frost.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/discover/discover_card_shape.dart';
import 'package:md3music/modules/discover/discover_page.dart';
import 'package:md3music/modules/discover/discover_section_popover.dart';
import 'package:md3music/modules/discover/discover_sections.dart';
import 'package:md3music/modules/discover/discover_tile.dart';
import 'package:md3music/modules/personal_fm/personal_fm_section.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/favorites_provider.dart';
import 'package:md3music/providers/grid_columns_provider.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';

class _FakeKugou extends KugouProvider {
  _FakeKugou() : super(registerDeviceOnStart: false);

  @override
  List<KugouSongDetail> get recommendSongs => const [
        KugouSongDetail(hash: 'd1', songName: '日推一', artistName: '甲'),
        KugouSongDetail(hash: 'd2', songName: '日推二', artistName: '乙'),
        KugouSongDetail(hash: 'd3', songName: '日推三', artistName: '丙'),
        KugouSongDetail(hash: 'd4', songName: '日推四', artistName: '丁'),
      ];

  @override
  List<KugouSongDetail> get homeDiscoverSongs => const [
        KugouSongDetail(hash: 'h1', songName: '刷一', artistName: '甲'),
        KugouSongDetail(hash: 'h2', songName: '刷二', artistName: '乙'),
      ];

  @override
  List<KugouSongDetail> get newSongs => const [
        KugouSongDetail(hash: 'n1', songName: '新一', artistName: '甲'),
        KugouSongDetail(hash: 'n2', songName: '新二', artistName: '乙'),
      ];

  @override
  Future<void> getRecommendDaily({bool forceRefresh = false}) async {}

  @override
  Future<void> getHomeDiscover({bool forceRefresh = false}) async {}

  @override
  Future<void> getNewSongs({bool forceRefresh = false}) async {}
}

class _FakePlayer extends PlayerProvider {
  _FakePlayer()
      : super(playbackDiagnosticSampleInterval: const Duration(seconds: 3600));

  @override
  Song? get currentSong => null;
}

class _Harness {
  _Harness(this.tester, this.kugou);

  final WidgetTester tester;
  final _FakeKugou kugou;

  late CarModeProvider carMode;
  late FavoritesProvider favorites;
  late LocalFavoritesProvider localFavorites;
  late DeviceProvider device;
  late GridColumnsProvider grid;
  late ThemeProvider theme;
  late TabConfigProvider tabs;
  late _FakePlayer player;

  Future<void> pump({
    double width = 420,
    double height = 2400,
    bool withGlassLayer = false,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    carMode = CarModeProvider();
    favorites = FavoritesProvider(syncOnStart: false);
    localFavorites = LocalFavoritesProvider();
    device = DeviceProvider();
    grid = GridColumnsProvider();
    theme = ThemeProvider();
    tabs = TabConfigProvider();
    player = _FakePlayer();
    addTearDown(() {
      kugou.dispose();
      player.dispose();
      carMode.dispose();
      favorites.dispose();
      localFavorites.dispose();
      device.dispose();
      grid.dispose();
      theme.dispose();
      tabs.dispose();
      tester.view.reset();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>.value(value: kugou),
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider<CarModeProvider>.value(value: carMode),
          ChangeNotifierProvider<FavoritesProvider>.value(value: favorites),
          ChangeNotifierProvider<LocalFavoritesProvider>.value(
              value: localFavorites),
          ChangeNotifierProvider<DeviceProvider>.value(value: device),
          ChangeNotifierProvider<GridColumnsProvider>.value(value: grid),
          ChangeNotifierProvider<ThemeProvider>.value(value: theme),
          ChangeNotifierProvider<TabConfigProvider>.value(value: tabs),
        ],
        child: MaterialApp(
          localizationsDelegates: const [GlassUiLocalizations.delegate],
          // 液态玻璃档的真机宿主会挂 GlassLayer；用到玻璃档的用例显式开启。
          builder: withGlassLayer
              ? (context, child) => ListenableBuilder(
                    listenable: kLiquidGlassEnabled,
                    builder: (context, _) => GlassLayer(
                      enabled: kLiquidGlassEnabled.value,
                      tier: kGlassTier.value,
                      child: child!,
                    ),
                  )
              : null,
          home: const DiscoverPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
  }

  /// 泵过页面 init 起的网络超时计时器，避免测试结束报 Timer still pending。
  Future<void> settleTimers() async {
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
  }
}

Rect _slotRect(WidgetTester tester, DiscoverSection s) =>
    tester.getRect(find.byKey(ValueKey('discover-slot-${s.name}')));

/// 裸挂单模块发现网格，并在下方放固定高度假「播放条/底栏」占位：
/// 模拟 Windows 桌面下滚动视口底边高于屏幕底边、播放条不占 `MediaQuery.padding` 的场景。
Future<void> _pumpSingleCardGrid(
  WidgetTester tester, {
  required Size viewport,
  required DiscoverSection section,
  required DiscoverSectionSize size,
  double topSpacer = 0,
  double bottomChromeHeight = 0,
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final config = DiscoverSectionConfig(
    order: [section],
    hidden: DiscoverSection.values.where((s) => s != section).toSet(),
    sizes: {section: size},
  );
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          Expanded(
            child: CustomScrollView(
              slivers: [
                if (topSpacer > 0)
                  SliverToBoxAdapter(child: SizedBox(height: topSpacer)),
                DiscoverSectionsSliver(
                  config: config,
                  editing: true,
                  onEdit: () {},
                  onConfigChanged: (_) {},
                  sectionBuilder: (_) => const SizedBox(height: 120),
                ),
              ],
            ),
          ),
          if (bottomChromeHeight > 0)
            Container(
              height: bottomChromeHeight,
              color: Colors.black,
            ),
        ],
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _enterEditing(WidgetTester tester) async {
  await _tapFooterButton(tester, find.byKey(const ValueKey('discover-edit')));
  // 编辑态下模块保持真实高度，页尾在视口下方：点完「编辑」后回到顶部，
  // 让首屏模块重新挂载（旧版编辑态整行折成短条，整页都在视口内，不需要）。
  final position = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
  if (position.pixels > 0) {
    position.jumpTo(0);
    await tester.pumpAndSettle();
  }
}

/// 滚到页尾并点某个页尾按钮（页尾在懒加载 sliver 末尾，可能尚未构建）。
Future<void> _tapFooterButton(WidgetTester tester, Finder button) async {
  await tester.scrollUntilVisible(button, 300,
      scrollable: find.byType(Scrollable).first);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

/// 在 Android 平台上跑用例。
///
/// debugDefaultTargetPlatformOverride 必须在测试体内复位：binding 的
/// _verifyInvariants 先于 addTearDown/setUp-setTearDown 链执行，用 addTearDown
/// 复位会在用例末尾报 "foundation debug variable was changed by the test."。
Future<void> _onAndroid(Future<void> Function() body) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  try {
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('悬浮窗锚点按值相等，矩形未变时不会通知重建', () {
    const target = Rect.fromLTWH(0, 0, 200, 120);
    const button = Rect.fromLTWH(160, 8, 48, 48);
    final a = DiscoverPopoverAnchor(target: target, button: button);
    final b = DiscoverPopoverAnchor(target: target, button: button);
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    var notifications = 0;
    final notifier = ValueNotifier<DiscoverPopoverAnchor?>(a)
      ..addListener(() => notifications++);
    addTearDown(notifier.dispose);
    notifier.value = b;
    expect(notifications, 0);
    notifier.value = DiscoverPopoverAnchor(
      target: target,
      button: button,
      above: true,
    );
    expect(notifications, 1);
  });

  testWidgets('液态玻璃：首屏内容让出状态栏+顶栏+遮罩渐隐区，不被遮挡', (tester) async {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = const FakeViewPadding(top: 48);
    tester.view.padding = const FakeViewPadding(top: 48);
    kLiquidGlassEnabled.value = true;
    addTearDown(() {
      kLiquidGlassEnabled.value = false;
      tester.view.reset();
    });
    final h = _Harness(tester, _FakeKugou());
    await h.pump();
    await tester.pump(const Duration(seconds: 2));
    // 首个整行区块（私人 FM）顶部 = 状态栏 48 + 顶栏 56 + 1×遮罩 overhang 20：
    // 留白感较双 overhang 减半，首屏内容仍不被顶栏压住。
    final fm = tester.getRect(find.byType(PersonalFmSection));
    expect(fm.top, greaterThanOrEqualTo(48 + 56 + 20 - 1),
        reason: '玻璃态下首屏内容被顶栏/遮罩遮挡：top=${fm.top}');
    await h.settleTimers();
  });

  testWidgets('卡片 UI 按模块独立：只开每日推荐，每日推荐变轮播，其余保持列表', (tester) async {
    // 把支持卡片 UI 的模块都设为整行，便于观察列表/轮播切换。
    var config = const DiscoverSectionConfig(hidden: {});
    for (final s in [
      DiscoverSection.personalFm,
      DiscoverSection.daily,
      DiscoverSection.newSongs,
      DiscoverSection.newAlbums,
      DiscoverSection.homeDiscover,
    ]) {
      config = config.withSize(s, DiscoverSectionSize.full);
    }
    config = config.withSectionCardUi(DiscoverSection.daily, true);
    await config.save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump();
    expect(tester.takeException(), isNull);
    // 每日推荐整行为轮播（有 PageView）；新歌/刷歌仍是列表形态。
    expect(find.byType(PageView), findsOneWidget);
    expect(find.text('每日推荐'), findsWidgets);
    expect(find.text('新歌速递'), findsWidgets);
    // 卡片 UI 只影响每日推荐：它的骨架/轮播存在，其它模块没有轮播。
    expect((await DiscoverSectionConfig.load()).cardUiFor(DiscoverSection.daily),
        isTrue);
    expect((await DiscoverSectionConfig.load()).cardUiFor(DiscoverSection.newSongs),
        isFalse);
    await h.settleTimers();
  });

  testWidgets('进入编辑态：真实内容留在原位、盖上覆盖层与 ⋯ 且点不中；退出恢复', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump();
    expect(find.byKey(const ValueKey('discover-more-personalFm')), findsNothing);
    expect(find.byType(PersonalFmSection).hitTestable(), findsOneWidget);
    await _enterEditing(tester);
    expect(
      tester.widget<DiscoverSectionsSliver>(find.byType(DiscoverSectionsSliver)).editing,
      isTrue,
    );
    expect(find.byKey(const ValueKey('discover-more-personalFm')), findsOneWidget);
    // 编辑态不再是替身编辑块：真实内容仍在树里、原位不动，只是被覆盖层蒙住。
    expect(find.byType(PersonalFmSection), findsOneWidget);
    final veil = find.byKey(const ValueKey('discover-veil-personalFm'));
    expect(veil, findsOneWidget);
    expect(tester.getRect(veil), tester.getRect(find.byType(PersonalFmSection)));
    // 内容被屏蔽交互：整块 FM 卡片都点不中。
    expect(find.byType(PersonalFmSection).hitTestable(), findsNothing);
    // 退出（页尾点「完成」）：覆盖层与 ⋯ 一起淡出，内容恢复可点。
    await _tapFooterButton(tester, find.byKey(const ValueKey('discover-edit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('discover-more-personalFm')), findsNothing);
    expect(find.byKey(const ValueKey('discover-veil-personalFm')), findsNothing);
    final position = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.byType(PersonalFmSection).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('返回键先退出编辑态', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump();
    await _enterEditing(tester);
    // 页尾在视口下方（懒加载未挂载），用 sliver 的 editing 状态确认编辑态。
    bool editing() => tester
        .widget<DiscoverSectionsSliver>(find.byType(DiscoverSectionsSliver))
        .editing;
    expect(editing(), isTrue);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
    await navigator.maybePop();
    await tester.pumpAndSettle();
    expect(editing(), isFalse);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('长按拖动：出现占位与邻居让位，松手提交新顺序并保存', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    final dailyBefore = _slotRect(tester, DiscoverSection.daily);
    final songsBefore = _slotRect(tester, DiscoverSection.newSongs);
    final gesture = await tester.startGesture(dailyBefore.center);
    // 长按超过 350ms 阈值后拾起。
    await tester.pump(const Duration(milliseconds: 400));
    // 浮起卡片出现在 Overlay 中。
    expect(find.byKey(const ValueKey('discover-floating-card')), findsOneWidget);
    await gesture.moveTo(songsBefore.center);
    // 邻居让位是 500ms 的 iOS smooth 弹簧行程（t=1 精确落位）。
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 270));
    // 占位出现（被拖模块原位），邻居 daily 让位到 newSongs 的位置。
    expect(find.byKey(const ValueKey('discover-placeholder')), findsOneWidget);
    final songsAfter = _slotRect(tester, DiscoverSection.newSongs);
    expect(songsAfter.left, closeTo(dailyBefore.left, 0.5));
    expect(songsAfter.top, closeTo(dailyBefore.top, 0.5));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final loaded = await DiscoverSectionConfig.load();
    final visible = loaded.visible;
    expect(visible.indexOf(DiscoverSection.newSongs),
        lessThan(visible.indexOf(DiscoverSection.daily)));
    // 动画结束后浮起卡片与占位移除。
    expect(find.byKey(const ValueKey('discover-floating-card')), findsNothing);
    expect(find.byKey(const ValueKey('discover-placeholder')), findsNothing);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('跨格子与整行分带拖动：避让重排后仍能在指向的整行位置落位', (tester) async {
    tester.view.physicalSize = const Size(420, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const order = [
      DiscoverSection.daily,
      DiscoverSection.newSongs,
      DiscoverSection.homeDiscover,
    ];
    var config = DiscoverSectionConfig(
      order: order,
      hidden: DiscoverSection.values.where((s) => !order.contains(s)).toSet(),
      sizes: const {
        DiscoverSection.daily: DiscoverSectionSize.compact,
        DiscoverSection.newSongs: DiscoverSectionSize.compact,
        DiscoverSection.homeDiscover: DiscoverSectionSize.full,
      },
    );
    final gridKey = GlobalKey<DiscoverSectionsSliverState>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) => gridKey.currentState?.handlePointerDown(e),
            onPointerMove: (e) => gridKey.currentState?.handlePointerMove(e),
            onPointerUp: (e) => gridKey.currentState?.handlePointerUp(e),
            onPointerCancel: (e) =>
                gridKey.currentState?.handlePointerCancel(e),
            child: CustomScrollView(
              slivers: [
                DiscoverSectionsSliver(
                  key: gridKey,
                  config: config,
                  editing: true,
                  onEdit: () {},
                  onConfigChanged: (next) => setState(() => config = next),
                  sectionBuilder: (s) => SizedBox(
                    height: s == DiscoverSection.homeDiscover ? 240 : 88,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final daily = _slotRect(tester, DiscoverSection.daily);
    final full = _slotRect(tester, DiscoverSection.homeDiscover);
    // 抓在左下角（避开右上 ⋯ 与右下把手），把“卡片中心”送到整行中心；
    // 手指位置与卡片中心不同，落点仍须按卡片中心判定。
    final start = daily.topLeft + const Offset(20, 70);
    final grabOffset = start - daily.topLeft;
    final pointerAtFullCenter =
        full.center + grabOffset - daily.size.center(Offset.zero);
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 400));
    await gesture.moveTo(pointerAtFullCenter);
    await tester.pump(const Duration(milliseconds: 600));
    // 候选顺序已跨分带应用：新歌速递在前，每日推荐落到整行模块之后。
    final previewConfig = tester
        .widget<DiscoverSectionsSliver>(find.byType(DiscoverSectionsSliver))
        .config;
    expect(previewConfig.order, order, reason: '父级尚未提交，候选只影响内部预览');
    expect(
      find.byKey(const ValueKey('discover-placeholder')),
      findsOneWidget,
    );
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(config.visible, const [
      DiscoverSection.newSongs,
      DiscoverSection.homeDiscover,
      DiscoverSection.daily,
    ]);
    expect(find.byKey(const ValueKey('discover-floating-card')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('拖动期间页面滚动被锁住，松手后恢复滚动', (tester) async {
    // 把页面所有模块都设为整行，保证内容超出一屏可滚动、且首屏能选中模块。
    // 以平台默认配置为基例保存（保留默认隐藏的概念槽位，避免页尾懒加载块推出视口）。
    var config = DiscoverSectionConfig.platformDefaults();
    for (final s in DiscoverSection.values) {
      config = config.withSize(s, DiscoverSectionSize.full);
    }
    await config.save();
    // 视口要同时装下 FM / 每日推荐 / 新歌速递三个整行模块：编辑态下它们保持真实
    // 高度（旧版会折成短条），520 高的视口里新歌速递在懒加载区之外、量不到矩形。
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 1000);
    // 页尾「编辑」按钮在屏外（懒加载），这里走真实用户路径：长按模块进入编辑态。
    final initialDaily = _slotRect(tester, DiscoverSection.daily).center;
    await tester.longPressAt(initialDaily);
    await tester.pumpAndSettle();
    // 页尾按钮在懒加载 sliver 之外（见同文件其它用例注释），
    // 用 sliver 的 editing 状态确认已进入编辑态，不依赖页尾按钮挂载。
    expect(
      tester.widget<DiscoverSectionsSliver>(find.byType(DiscoverSectionsSliver)).editing,
      isTrue,
    );
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    final before = scroll.position.pixels;
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    final dailyCenter = _slotRect(tester, DiscoverSection.daily).center;
    final songsCenter = _slotRect(tester, DiscoverSection.newSongs).center;
    final gesture = await tester.startGesture(dailyCenter);
    await tester.pump(const Duration(milliseconds: 400));
    await gesture.moveTo(songsCenter);
    await tester.pump(const Duration(milliseconds: 200));
    expect(scroll.position.pixels, before, reason: '拖动中不应带动页面滚动');
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    // 提交后拖动结束，页面恢复可滚动（试一次滚动有位移）。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, greaterThan(before));
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('多指并行：一指拖组件时另一指可滚页面，拖动不断且松手正常落位', (tester) async {
    var config = DiscoverSectionConfig.platformDefaults();
    for (final s in DiscoverSection.values) {
      config = config.withSize(s, DiscoverSectionSize.full);
    }
    await config.save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 1000);
    await tester.longPressAt(_slotRect(tester, DiscoverSection.daily).center);
    await tester.pumpAndSettle();
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    final before = scroll.position.pixels;
    final dailyCenter = _slotRect(tester, DiscoverSection.daily).center;

    final primary = await tester.startGesture(
      dailyCenter,
      pointer: 11,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 400));
    final floating = find.byKey(const ValueKey('discover-floating-card'));
    expect(floating, findsOneWidget);
    await primary.moveBy(const Offset(0, 24));
    await tester.pump(const Duration(milliseconds: 60));

    final secondary = await tester.startGesture(
      const Offset(380, 520),
      pointer: 12,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump();
    await secondary.moveBy(const Offset(0, -100));
    await tester.pump();
    await secondary.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(scroll.position.pixels, greaterThan(before),
        reason: '第二根手指必须能独立滚动页面');
    expect(floating, findsOneWidget,
        reason: '第二指滚动不能结束或替换主指针的拖动会话');
    expect(find.byKey(const ValueKey('discover-placeholder')), findsOneWidget);

    await secondary.up();
    await tester.pump();
    await primary.moveBy(const Offset(0, 16));
    await tester.pump(const Duration(milliseconds: 80));
    expect(floating, findsOneWidget, reason: '先抬第二指后主指针仍可继续拖动');
    await primary.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(floating, findsNothing);
    expect(find.byKey(const ValueKey('discover-placeholder')), findsNothing);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('多指并行：调尺寸时第二指滚动只移动位置，不改尺寸档位或打断预览', (tester) async {
    var config = DiscoverSectionConfig.platformDefaults();
    for (final s in DiscoverSection.values) {
      config = config.withSize(s, DiscoverSectionSize.full);
    }
    await config.save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 1000);
    await tester.longPressAt(_slotRect(tester, DiscoverSection.daily).center);
    await tester.pumpAndSettle();
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    final before = scroll.position.pixels;
    final handle = find.byKey(const ValueKey('discover-resize-handle-daily'));
    final primary = await tester.startGesture(
      tester.getCenter(handle),
      pointer: 21,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 40));
    await primary.moveBy(const Offset(-12, -12));
    await tester.pump(const Duration(milliseconds: 60));
    final preview = find.byKey(const ValueKey('discover-resize-preview'));
    expect(preview, findsOneWidget);
    final sizeBefore = tester.getSize(preview);

    final secondary = await tester.startGesture(
      const Offset(380, 520),
      pointer: 22,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump();
    await secondary.moveBy(const Offset(0, -100));
    await tester.pump();
    await secondary.moveBy(const Offset(0, -80));
    await tester.pump();
    expect(scroll.position.pixels, greaterThan(before));
    expect(preview, findsOneWidget);
    expect(tester.getSize(preview).height, closeTo(sizeBefore.height, 0.1),
        reason: '第二指滚动只平移浮起预览，不应改变主指针算出的尺寸');
    await secondary.up();
    await tester.pump();
    await primary.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(preview, findsNothing);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('拖动被取消（指针取消）：回弹到原位，顺序不变', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    final dailyBefore = _slotRect(tester, DiscoverSection.daily);
    final songsBefore = _slotRect(tester, DiscoverSection.newSongs);
    final gesture = await tester.startGesture(dailyBefore.center);
    await tester.pump(const Duration(milliseconds: 400));
    await gesture.moveTo(songsBefore.center);
    await tester.pump(const Duration(milliseconds: 200));
    // 系统取消该指针。
    await gesture.cancel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final loaded = await DiscoverSectionConfig.load();
    // 没有存档（重排未提交）→ load 回默认配置，顺序不变。
    expect(loaded.visible.indexOf(DiscoverSection.daily),
        lessThan(loaded.visible.indexOf(DiscoverSection.newSongs)));
    expect(find.byKey(const ValueKey('discover-floating-card')), findsNothing);
    expect(_slotRect(tester, DiscoverSection.daily).left,
        closeTo(dailyBefore.left, 0.5));
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('管理面板改尺寸档位并持久化；只影响该模块', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-daily')));
    await tester.pumpAndSettle();
    expect(find.text('管理每日推荐'), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-size-daily-large')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('discover-size-daily-large')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.sizeOf(DiscoverSection.daily), DiscoverSectionSize.large);
    expect(loaded.sizeOf(DiscoverSection.newSongs), DiscoverSectionSize.wide);
    final dailyRect = _slotRect(tester, DiscoverSection.daily);
    // 网格左右页边距各 16（见 DiscoverGridMetrics.gridHorizontalPadding），
    // 4 列间距 12×3=36；格宽 = (420 - 16*2 - 12*3) / 4。
    final cell = (420 - 32 - 36) / 4;
    expect(dailyRect.width, closeTo(cell * 2 + 12, 0.5));
    expect(dailyRect.height, closeTo(cell * 2 + 12, 0.5));
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('管理面板选择外形：横向选择条只影响该模块并持久化；编辑块/浮起卡/占位同形', (tester) async {
    // 新碟上架默认隐藏；本用例测它的非整行外形，先恢复显示再进入编辑态。
    await DiscoverSectionConfig.platformDefaults()
        .restore(DiscoverSection.newAlbums)
        .save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-newAlbums')));
    await tester.pumpAndSettle();
    expect(find.text('外形'), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-shape-strip-newAlbums')), findsOneWidget);
    final gem = find.byKey(const ValueKey('discover-shape-newAlbums-gem'));
    expect(gem, findsOneWidget);
    // 外形网格：必要时纵向滚到可见再点。
    await tester.ensureVisible(gem);
    await tester.pumpAndSettle();
    await tester.tap(gem);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.shapeOf(DiscoverSection.newAlbums), DiscoverCardShape.gem);
    // 其它模块仍是配置默认外形（四个主区块回落圆角）。
    expect(loaded.shapeOf(DiscoverSection.newSongs), DiscoverCardShape.rounded);
    expect(loaded.shapeOf(DiscoverSection.homeDiscover), DiscoverCardShape.rounded);
    // 编辑块（非整行档）出现形状 ClipPath。
    final editPaths = find.descendant(
      of: find.byKey(const ValueKey('discover-slot-newAlbums')),
      matching: find.byType(ClipPath),
    );
    expect(editPaths, findsOneWidget);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('管理面板切到整行：外形回落圆角并禁用选择条；切回小档后恢复可用', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-daily')));
    await tester.pumpAndSettle();
    // 每日推荐默认 arch；切到整行后自动回落 rounded。
    await tester.tap(find.byKey(const ValueKey('discover-size-daily-full')));
    await tester.pumpAndSettle();
    final afterFull = await DiscoverSectionConfig.load();
    expect(afterFull.sizeOf(DiscoverSection.daily), DiscoverSectionSize.full);
    expect(afterFull.shapeOf(DiscoverSection.daily), DiscoverCardShape.rounded);
    expect(afterFull.displayShapeFor(DiscoverSection.daily), DiscoverCardShape.rounded);
    expect(find.text('外形（整行固定圆角矩形）'), findsOneWidget);
    expect(find.textContaining('整行档位固定为圆角矩形'), findsOneWidget);
    // 选择条被禁用：点 arch 不生效。
    final arch = find.byKey(const ValueKey('discover-shape-daily-arch'));
    await tester.ensureVisible(arch);
    await tester.pumpAndSettle();
    await tester.tap(arch, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).shapeOf(DiscoverSection.daily),
        DiscoverCardShape.rounded);
    // 切回大 2×2：选择条恢复可用，此时形状是回落后的圆角，可再选 arch。
    await tester.tap(find.byKey(const ValueKey('discover-size-daily-large')));
    await tester.pumpAndSettle();
    expect(find.text('外形'), findsOneWidget);
    await tester.ensureVisible(arch);
    await tester.pumpAndSettle();
    await tester.tap(arch);
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).shapeOf(DiscoverSection.daily),
        DiscoverCardShape.arch);
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('运行态：非整行档按模块形状使用 ClipPath，rounded 回退圆角，整行档保持圆角', (tester) async {
    // 自定义外形：每日推荐 rounded、新歌速递 puffy；概念卡片 full（只允许整行）。
    await const DiscoverSectionConfig(hidden: {})
        .withShape(DiscoverSection.daily, DiscoverCardShape.rounded)
        .withShape(DiscoverSection.newSongs, DiscoverCardShape.puffy)
        .save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    final dailySlot = find.byKey(const ValueKey('discover-slot-daily'));
    final songsSlot = find.byKey(const ValueKey('discover-slot-newSongs'));
    expect(
      find.descendant(of: songsSlot, matching: find.byType(ClipPath)),
      findsOneWidget,
      reason: '新歌速递（puffy）应使用形状裁剪',
    );
    // rounded 回退为圆角矩形：卡片容器层是 ClipRRect，不走形状 ClipPath。
    expect(
      find.descendant(of: dailySlot, matching: find.byType(ClipPath)),
      findsNothing,
      reason: 'rounded 不应走 ClipPath',
    );
    expect(
      find.descendant(of: dailySlot, matching: find.byType(ClipRRect)),
      findsWidgets,
      reason: 'rounded 应回退圆角矩形',
    );
    // 整行档 FM 的个性外形不生效：其 slot 内没有形状 ClipPath。
    final fmSlot = find.byKey(const ValueKey('discover-slot-personalFm'));
    expect(find.descendant(of: fmSlot, matching: find.byType(ClipPath)), findsNothing);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('长按拾起瞬间卡片不移动：浮起卡矩形等于原槽位；移动后按位移平移', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    final dailyBefore = _slotRect(tester, DiscoverSection.daily);
    // 从槽位内偏右上（非中心、非按钮）的位置按下。
    final down = dailyBefore.topLeft +
        Offset(dailyBefore.width * 0.62, dailyBefore.height * 0.35);
    final gesture = await tester.startGesture(down);
    await tester.pump(const Duration(milliseconds: 400));
    final floating = find.byKey(const ValueKey('discover-floating-card'));
    expect(floating, findsOneWidget);
    final atPickup = tester.getRect(floating);
    expect(atPickup.left, closeTo(dailyBefore.left, 0.5));
    expect(atPickup.top, closeTo(dailyBefore.top, 0.5));
    expect(atPickup.width, closeTo(dailyBefore.width, 0.5));
    expect(atPickup.height, closeTo(dailyBefore.height, 0.5));
    // 再移动一个固定位移：浮起卡应等于原槽位平移同样位移（抓取点偏移保持不变）。
    await gesture.moveBy(const Offset(18, 22));
    await tester.pump();
    final moved = tester.getRect(floating);
    expect(moved.left - atPickup.left, closeTo(18, 0.5));
    expect(moved.top - atPickup.top, closeTo(22, 0.5));
    // 浮起卡是同一份真实内容 + 覆盖层：不带管理 ⋯ 与圆角把手。
    expect(
      find.descendant(
        of: floating,
        matching: find.byKey(const ValueKey('discover-more-daily')),
      ),
      findsNothing,
    );
    expect(
        find.descendant(of: floating, matching: find.byType(DiscoverResizeCornerHandle)),
        findsNothing);
    expect(
      find.descendant(
        of: floating,
        matching: find.byKey(const ValueKey('discover-veil-daily')),
      ),
      findsOneWidget,
    );
    await gesture.cancel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('拖动期间连续移动页面滚动像素不变；松手结束后恢复可滚', (tester) async {
    var config = const DiscoverSectionConfig(hidden: {});
    for (final s in DiscoverSection.values) {
      config = config.withSize(s, DiscoverSectionSize.full);
    }
    await config.save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 520);
    final initialDaily = _slotRect(tester, DiscoverSection.daily).center;
    await tester.longPressAt(initialDaily);
    await tester.pumpAndSettle();
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    final before = scroll.position.pixels;
    expect(scroll.position.maxScrollExtent, greaterThan(40));
    final dailyCenter = _slotRect(tester, DiscoverSection.daily).center;
    final gesture = await tester.startGesture(dailyCenter);
    await tester.pump(const Duration(milliseconds: 400));
    // 连续向同一方向上下拖：以前滚动会跟随手指移动，现在必须纹丝不动。
    for (final d in const [Offset(0, 20), Offset(0, 24), Offset(0, 30), Offset(0, -18), Offset(0, -26)]) {
      await gesture.moveBy(d);
      await tester.pump(const Duration(milliseconds: 16));
      expect(scroll.position.pixels, before, reason: '拖动中页面不应跟随滚动（位移 $d）');
    }
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    // 提交后拖动结束，页面恢复可滚动。
    final restored = scroll.position.pixels;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, greaterThan(restored));
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('编辑态普通纵向滑动（不拾起）仍可滚动页面', (tester) async {
    var config = const DiscoverSectionConfig(hidden: {});
    for (final s in DiscoverSection.values) {
      config = config.withSize(s, DiscoverSectionSize.full);
    }
    await config.save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 520);
    final initialDaily = _slotRect(tester, DiscoverSection.daily).center;
    await tester.longPressAt(initialDaily);
    await tester.pumpAndSettle();
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('discover-floating-card')), findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, greaterThan(0), reason: '未拖模块时编辑态仍应能滚动');
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('角落控件：不再有拖动条与整块点开；所有模块右上都有 ⋯（含 1×1），圆角把手只给有多个档位的模块', (tester) async {
    // 以平台默认配置为基例保存（保留默认隐藏的概念槽位，避免页尾懒加载块推出视口）。
    await DiscoverSectionConfig.platformDefaults()
        .withSize(DiscoverSection.daily, DiscoverSectionSize.compact)
        .save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    // 拖动排序靠长按覆盖层：任何模块都没有「拖动排序」条。
    for (final s in [DiscoverSection.daily, DiscoverSection.newSongs, DiscoverSection.personalFm]) {
      expect(find.byKey(ValueKey('discover-drag-${s.name}')), findsNothing);
    }
    // 每个模块右上都有 ⋯；右下圆角把手只给有多个档位的模块（私人 FM 只有整行）。
    for (final s in [DiscoverSection.daily, DiscoverSection.newSongs, DiscoverSection.personalFm]) {
      expect(find.byKey(ValueKey('discover-more-${s.name}')), findsOneWidget,
          reason: '${s.name} 右上应有 ⋯');
    }
    expect(find.byKey(const ValueKey('discover-resize-handle-newSongs')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-resize-handle-daily')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-resize-handle-personalFm')), findsNothing);
    // 1×1 不再是「整块点开管理」。
    expect(find.byKey(const ValueKey('discover-edit-daily')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('discover-more-daily')));
    await tester.pumpAndSettle();
    expect(find.text('管理每日推荐'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('右下把手：按住拖动实时改长宽比（宽高各自跟手），松手吸附最近档位并落盘；落位后不再缩放回弹', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    final cell = (420 - 32 - 36) / 4;
    final wideH = cell;
    final large = cell * 2 + 12;
    final songsBefore = _slotRect(tester, DiscoverSection.newSongs);
    expect(songsBefore.width, closeTo(large, 0.5));
    expect(songsBefore.height, closeTo(wideH, 0.5));
    final handle = find.byKey(const ValueKey('discover-resize-handle-newSongs'));
    expect(handle, findsOneWidget);
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    // 只往下拖 40：高从格宽 88 变 128，宽保持大卡边长 188 —— 实时变形预览，不落盘。
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump();
    final preview = find.byKey(const ValueKey('discover-resize-preview'));
    expect(preview, findsOneWidget);
    var rect = tester.getRect(preview);
    expect(rect.width, closeTo(large, 0.6));
    expect(rect.height, closeTo(wideH + 40, 0.6));
    expect(rect.topLeft.dx, closeTo(songsBefore.left, 0.6));
    expect(rect.topLeft.dy, closeTo(songsBefore.top, 0.6));
    final loading = await DiscoverSectionConfig.load();
    expect(loading.sizes.containsKey(DiscoverSection.newSongs), isFalse,
        reason: '拖动预览期间不应写配置');
    // 再往下拖到总位移 100：高吸附到大卡边长 188，最近档位大 2×2。
    await gesture.moveBy(const Offset(0, 60));
    await tester.pump();
    rect = tester.getRect(preview);
    expect(rect.height, closeTo(large, 0.6));
    expect(rect.width, closeTo(large, 0.6));
    // 往右再拖 30：宽能继续超过 2×2 上限时有夹取（188 是上限），不崩。
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.sizeOf(DiscoverSection.newSongs), DiscoverSectionSize.large);
    // 只改被调的模块；其它模块档位、外形保持。
    expect(loaded.sizeOf(DiscoverSection.homeDiscover), DiscoverSectionSize.full);
    // 四个主区块配置默认外形回落圆角（见 DiscoverSectionConfig.platformDefaults）。
    expect(loaded.shapeOf(DiscoverSection.homeDiscover), DiscoverCardShape.rounded);
    expect(loaded.shapeOf(DiscoverSection.newSongs), DiscoverCardShape.rounded);
    // 落位后不再有 0.9→1 的缩放回弹（2026-12 用户反馈：松手「又从小到大缩了下」）：
    // 收敛动画播完、内容接回槽位后，回弹缩放层全程停在 1.0。
    final pop = find.byKey(const ValueKey('discover-resize-pop-newSongs'));
    for (var i = 0; i < 70; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (pop.evaluate().isEmpty) continue;
      expect(
        tester.widget<ScaleTransition>(pop).scale.value,
        1.0,
        reason: '帧 $i：把手提交后不应再播缩放回弹',
      );
    }
    expect(find.byKey(const ValueKey('discover-resize-preview')), findsNothing);
    final songsAfter = _slotRect(tester, DiscoverSection.newSongs);
    expect(songsAfter.width, closeTo(large, 0.5));
    expect(songsAfter.height, closeTo(large, 0.5));
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('把手放大预览：文字字号与播放钮随活尺寸连续变化（无极，不再一档一档跳）', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    // 新歌速递默认 2×1（188×88，shortest=88 → 字号 14、播放钮 36）。
    final handle = find.byKey(const ValueKey('discover-resize-handle-newSongs'));
    final preview = find.byKey(const ValueKey('discover-resize-preview'));
    double titleFont() => tester
        .widget<Text>(find.descendant(of: preview, matching: find.text('新歌速递')))
        .style!
        .fontSize!;
    double playDiameter() => tester
            .widget<Icon>(
              find.descendant(
                of: preview,
                matching: find.byIcon(Icons.play_arrow_rounded),
              ),
            )
            .size! /
        0.55;

    final g = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    expect(titleFont(), closeTo(14, 0.05), reason: '2×1 起点：字号 14');
    expect(playDiameter(), closeTo(36, 0.05), reason: '2×1 起点：播放钮 36');

    // 向下拖 40：活高 128（shortest 128）—— 字号与钮应连续落在中间值，
    // 而不是整档跳（旧实现 160 才 14→24、钮 36→44）。
    await g.moveBy(const Offset(0, 40));
    await tester.pump();
    const tMid = (128 - 88) / 100.0;
    expect(titleFont(), closeTo(14 + (24 - 14) * tMid, 0.05),
        reason: '中间尺寸字号应连续插值');
    expect(playDiameter(), closeTo(36 + (44 - 36) * tMid, 0.05),
        reason: '中间尺寸播放钮应连续插值');
    expect(titleFont(), greaterThan(15));
    expect(titleFont(), lessThan(23));

    // 继续拖到 188（2×2 锚点）：字号 24、钮 44。
    await g.moveBy(const Offset(0, 60));
    await tester.pump();
    expect(titleFont(), closeTo(24, 0.05), reason: '2×2 锚点：字号 24');
    expect(playDiameter(), closeTo(44, 0.05), reason: '2×2 锚点：播放钮 44');

    await g.cancel();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('把手缩小预览：文字与播放钮随之连续变小（不再原样裁切）', (tester) async {
    await DiscoverSectionConfig.platformDefaults()
        .withSize(DiscoverSection.newSongs, DiscoverSectionSize.large)
        .save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    final handle = find.byKey(const ValueKey('discover-resize-handle-newSongs'));
    final preview = find.byKey(const ValueKey('discover-resize-preview'));
    double titleFont() => tester
        .widget<Text>(find.descendant(of: preview, matching: find.text('新歌速递')))
        .style!
        .fontSize!;
    double playDiameter() => tester
            .widget<Icon>(
              find.descendant(
                of: preview,
                matching: find.byIcon(Icons.play_arrow_rounded),
              ),
            )
            .size! /
        0.55;

    final g = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    expect(titleFont(), closeTo(24, 0.05), reason: '2×2 起点：字号 24');
    expect(playDiameter(), closeTo(44, 0.05), reason: '2×2 起点：播放钮 44');

    // 向左上拖 20：活尺寸 168×168（shortest 168）—— 字号与钮连续变小到中间值，
    // 而不是内容保持 2×2 尺寸被裁掉（旧实现裁切，字号仍是 24、钮 44）。
    await g.moveBy(const Offset(-20, -20));
    await tester.pump();
    const tMid = (168 - 88) / 100.0;
    expect(titleFont(), closeTo(14 + (24 - 14) * tMid, 0.05),
        reason: '缩小中字号应随尺寸连续变小');
    expect(playDiameter(), closeTo(36 + (44 - 36) * tMid, 0.05),
        reason: '缩小中播放钮应随尺寸连续变小');

    await g.cancel();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('全平台 FM 卡片视觉宽度与四矩形网格总宽度一致', (tester) async {
    for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
      SharedPreferences.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = platform;
      var config = const DiscoverSectionConfig(hidden: {});
      for (final s in [
        DiscoverSection.daily,
        DiscoverSection.newSongs,
        DiscoverSection.newAlbums,
        DiscoverSection.homeDiscover,
      ]) {
        config = config.withSize(s, DiscoverSectionSize.wide);
      }
      await config.save();
      final h = _Harness(tester, _FakeKugou());
      await h.pump(width: 420, height: 2400);
      final fmCard = find
          .descendant(
            of: find.byType(PersonalFmSection),
            matching: find.byType(Material),
          )
          .first;
      final fmRect = tester.getRect(fmCard);
      final dailyRect = _slotRect(tester, DiscoverSection.daily);
      final songsRect = _slotRect(tester, DiscoverSection.newSongs);
      expect(fmRect.left, closeTo(dailyRect.left, 0.5), reason: '$platform 左缘');
      expect(fmRect.right, closeTo(songsRect.right, 0.5), reason: '$platform 右缘');
      expect(
        fmRect.width,
        closeTo(songsRect.right - dailyRect.left, 0.5),
        reason: '$platform 网格总宽度',
      );
      await h.settleTimers();
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('外形网格完整展示全部形状：不再有横向 Scrollable，饼干等文字不裁切且可直接点选', (tester) async {
    await DiscoverSectionConfig.platformDefaults()
        .restore(DiscoverSection.newAlbums)
        .save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-newAlbums')));
    await tester.pumpAndSettle();

    final strip = find.byKey(const ValueKey('discover-shape-strip-newAlbums'));
    expect(strip, findsOneWidget);
    expect(
      find.descendant(of: strip, matching: find.byType(Scrollable)),
      findsNothing,
      reason: '外形改多行网格后不再需要横向滚动，杜绝右缘切半个文字',
    );
    final stripRect = tester.getRect(strip);
    for (final shape in DiscoverCardShape.values) {
      final opt = find.byKey(
        ValueKey('discover-shape-newAlbums-${shape.name}'),
      );
      expect(opt, findsOneWidget, reason: '${shape.label} 应在面板内直接渲染');
      final r = tester.getRect(opt);
      expect(r.left, greaterThanOrEqualTo(stripRect.left - 0.5),
          reason: '${shape.label} 左缘不得超出网格');
      expect(r.right, lessThanOrEqualTo(stripRect.right + 0.5),
          reason: '${shape.label} 右缘不得超出网格被裁切');
    }
    // 「饼干」在宽屏网格里不横向滚动直接可点选。
    await tester.ensureVisible(find.byKey(const ValueKey('discover-shape-newAlbums-cookie')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discover-shape-newAlbums-cookie')));
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).shapeOf(DiscoverSection.newAlbums),
        DiscoverCardShape.cookie);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('先拖动排序再调整大小：松手收敛后浮起预览必须移除，不能卡在调整大小状态', (tester) async {
    await _onAndroid(() async {
      final h = _Harness(tester, _FakeKugou());
      await h.pump(width: 420, height: 2400);
      // 直接触发 onEdit 进入编辑态（页尾在懒加载 sliver 之外，不依赖滚到底部）。
      tester
          .widget<DiscoverSectionsSliver>(find.byType(DiscoverSectionsSliver))
          .onEdit();
      await tester.pumpAndSettle();
      // 先做一次排序拖动，确保拖动落位动画控制器已经先创建。
      final daily = _slotRect(tester, DiscoverSection.daily);
      final drag = await tester.startGesture(daily.center);
      await tester.pump(const Duration(milliseconds: 400));
      await drag.moveBy(const Offset(0, 20));
      await tester.pump();
      await drag.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('discover-floating-card')), findsNothing);
      // 再拖动右下把手调档位：收敛动画结束时必须移除浮起预览。
      final handle = find.byKey(const ValueKey('discover-resize-handle-newSongs'));
      final g = await tester.startGesture(tester.getCenter(handle));
      await tester.pump();
      await g.moveBy(const Offset(0, 100));
      await tester.pump();
      expect(find.byKey(const ValueKey('discover-resize-preview')), findsOneWidget);
      await g.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('discover-resize-preview')),
        findsNothing,
        reason: '拖动落位后再调整大小，松手不能卡住浮起预览',
      );
      expect((await DiscoverSectionConfig.load()).sizeOf(DiscoverSection.newSongs),
          DiscoverSectionSize.large);
      expect(tester.takeException(), isNull);
      await h.settleTimers();
    });
  });

  testWidgets('鼠标调整大小时抬起事件丢失：悬停回窗口后自动收尾退出调整状态', (tester) async {
    await _onAndroid(() async {
      final h = _Harness(tester, _FakeKugou());
      await h.pump(width: 420, height: 2400);
      tester
          .widget<DiscoverSectionsSliver>(find.byType(DiscoverSectionsSliver))
          .onEdit();
      await tester.pumpAndSettle();
      final handle = find.byKey(const ValueKey('discover-resize-handle-newSongs'));
      final mouse = await tester.startGesture(
        tester.getCenter(handle),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await mouse.moveBy(const Offset(0, 100));
      await tester.pump();
      expect(find.byKey(const ValueKey('discover-resize-preview')), findsOneWidget);
      // 模拟鼠标在窗口外松开：不派发 PointerUp，只派发无按键的悬停事件。
      final state = tester.state<DiscoverSectionsSliverState>(
        find.byType(DiscoverSectionsSliver),
      );
      state.handlePointerHover(
        const PointerHoverEvent(position: Offset(10, 10), kind: PointerDeviceKind.mouse),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('discover-resize-preview')), findsNothing);
      expect((await DiscoverSectionConfig.load()).sizeOf(DiscoverSection.newSongs),
          DiscoverSectionSize.large);
      expect(tester.takeException(), isNull);
      await h.settleTimers();
    });
  });

  testWidgets('右下把手：位移不足不改档位；取消回原位不落盘；整行/私人 FM 没有把手', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    final handle = find.byKey(const ValueKey('discover-resize-handle-newSongs'));
    final before = _slotRect(tester, DiscoverSection.newSongs);
    // 轻点一下：不动任何东西（调整大小只靠拖）。
    await tester.tap(handle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).sizes.containsKey(DiscoverSection.newSongs),
        isFalse);
    expect(_slotRect(tester, DiscoverSection.newSongs), before);
    // 小幅移动（10px）：吸附回原档位，不写配置。
    final g = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    await g.moveBy(const Offset(10, 10));
    await tester.pump();
    final preview = find.byKey(const ValueKey('discover-resize-preview'));
    expect(preview, findsOneWidget);
    // 宽已是 2×1 上限（188）不能再变大，高度按位移 +10 跟手。
    expect(tester.getSize(preview).width, closeTo(before.width, 0.6));
    expect(tester.getSize(preview).height, closeTo(before.height + 10, 0.6));
    await g.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).sizes.containsKey(DiscoverSection.newSongs),
        isFalse);
    expect(find.byKey(const ValueKey('discover-resize-preview')), findsNothing);
    expect(_slotRect(tester, DiscoverSection.newSongs).width, closeTo(before.width, 0.5));
    // 拖动足够多后系统取消：不落盘、回原位。
    final c = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    await c.moveBy(const Offset(0, 100));
    await tester.pump();
    // 吸附到大 2×2：高 = 宽 = 2 格 + 间距（wide 槽位宽即大卡边长）。
    expect(tester.getSize(find.byKey(const ValueKey('discover-resize-preview'))).height,
        closeTo(before.width, 0.6));
    await c.cancel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).sizes.containsKey(DiscoverSection.newSongs),
        isFalse);
    expect(find.byKey(const ValueKey('discover-resize-preview')), findsNothing);
    expect(_slotRect(tester, DiscoverSection.newSongs).width, closeTo(before.width, 0.5));
    expect(_slotRect(tester, DiscoverSection.newSongs).height, closeTo(before.height, 0.5));
    // 私人 FM 只有整行一档，没有圆角把手；其余整行模块有（可以向内拖动收成小档）。
    expect(find.byKey(const ValueKey('discover-resize-handle-personalFm')), findsNothing);
    expect(find.byKey(const ValueKey('discover-resize-handle-homeDiscover')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('整行模块的圆角把手：轻点不改档位；向内拖动收成小档并落盘', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    // 刷歌推荐默认整行；格宽 = (420 - 32 - 36) / 4。
    final cell = (420 - 32 - 36) / 4.0;
    final handle = find.byKey(const ValueKey('discover-resize-handle-homeDiscover'));
    // 刷歌推荐默认排在最后，先滚到可见位置再取把手坐标。
    await tester.ensureVisible(handle);
    await tester.pumpAndSettle();
    final before = _slotRect(tester, DiscoverSection.homeDiscover);
    expect(before.width, closeTo(420, 0.5), reason: '整行档占满内容宽');
    // 轻点：不改变档位。
    await tester.tap(handle);
    await tester.pump();
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).sizeOf(DiscoverSection.homeDiscover),
        DiscoverSectionSize.full);
    // 按住把手向左上拖：宽高各自跟手，松手吸附到最近的「竖 1×2」。
    final g = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    // 整行起手时宽高都超过 2×2 边长：不被夹短，浮起预览等于原槽位。
    var preview = find.byKey(const ValueKey('discover-resize-preview'));
    expect(tester.getRect(preview), before);
    await g.moveBy(Offset(-(before.width - cell), -(before.height - cell * 2 - 12) + 20));
    await tester.pump();
    preview = find.byKey(const ValueKey('discover-resize-preview'));
    expect(tester.getSize(preview).width, closeTo(cell, 0.6));
    await g.up();
    await tester.pump();
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).sizeOf(DiscoverSection.homeDiscover),
        DiscoverSectionSize.tall);
    final after = _slotRect(tester, DiscoverSection.homeDiscover);
    expect(after.width, closeTo(cell, 0.5));
    expect(after.height, closeTo(cell * 2 + 12, 0.5));
    expect(find.byKey(const ValueKey('discover-resize-preview')), findsNothing);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('右下把手语义动作（TalkBack increase/decrease）步进档位并落盘', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    final handle = find.byKey(const ValueKey('discover-resize-handle-newSongs'));
    final node = tester.getSemantics(handle);
    expect(node.label, contains('调整新歌速递长宽比'));
    expect(node.label, contains('宽 2×1'));
    // 增大一档：宽 2×1 → 竖 1×2。
    // ignore: deprecated_member_use
    tester.binding.pipelineOwner.semanticsOwner!
        .performAction(node.id, SemanticsAction.increase);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).sizeOf(DiscoverSection.newSongs),
        DiscoverSectionSize.tall);
    // 再增大一档：竖 1×2 → 大 2×2；再到顶不变。
    final tall = tester.getSemantics(handle);
    expect(tall.label, contains('竖 1×2'));
    // ignore: deprecated_member_use
    tester.binding.pipelineOwner.semanticsOwner!
        .performAction(tall.id, SemanticsAction.increase);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).sizeOf(DiscoverSection.newSongs),
        DiscoverSectionSize.large);
    // 缩小一档：大 2×2 → 竖 1×2。
    final next = tester.getSemantics(handle);
    expect(next.label, contains('大 2×2'));
    // ignore: deprecated_member_use
    tester.binding.pipelineOwner.semanticsOwner!
        .performAction(next.id, SemanticsAction.decrease);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).sizeOf(DiscoverSection.newSongs),
        DiscoverSectionSize.tall);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('1×1 紧凑块保留右下把手：按住拖动可放大到 1×2/2×1，松手落盘；整块点按仍开管理', (tester) async {
    // 以平台默认配置为基例保存（保留默认隐藏的概念槽位，避免页尾懒加载块推出视口）。
    await DiscoverSectionConfig.platformDefaults()
        .withSize(DiscoverSection.daily, DiscoverSectionSize.compact)
        .save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    // 格宽 = (420 - 左右各 16 - 间距 12×3) / 4。
    final cell = (420 - 32 - 36) / 4;
    final handle = find.byKey(const ValueKey('discover-resize-handle-daily'));
    expect(handle, findsOneWidget);
    final before = _slotRect(tester, DiscoverSection.daily);
    expect(before.width, closeTo(cell, 0.5));
    expect(before.height, closeTo(cell, 0.5));
    // 只往下拖 100：1×1 → 竖 1×2。
    final g = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    await g.moveBy(const Offset(0, 100));
    await tester.pump();
    final preview = find.byKey(const ValueKey('discover-resize-preview'));
    expect(preview, findsOneWidget);
    expect(tester.getSize(preview).height, closeTo(cell * 2 + 12, 0.6));
    expect(tester.getSize(preview).width, closeTo(cell, 0.6));
    await g.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.sizeOf(DiscoverSection.daily), DiscoverSectionSize.tall);
    // 落位后 1×2 槽位宽 1 格、高 2 格，且有右上 ⋯ 与右下把手。
    final after = _slotRect(tester, DiscoverSection.daily);
    expect(after.width, closeTo(cell, 0.5));
    expect(after.height, closeTo(cell * 2 + 12, 0.5));
    expect(find.byKey(const ValueKey('discover-more-daily')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-resize-handle-daily')), findsOneWidget);
    // 缩小回 1×1 后把手仍在。
    final c = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    await c.moveBy(const Offset(-10, -100));
    await tester.pump();
    await c.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).sizeOf(DiscoverSection.daily),
        DiscoverSectionSize.compact);
    expect(find.byKey(const ValueKey('discover-resize-handle-daily')), findsOneWidget);
    // 1×1 也有右上 ⋯；整块点按不再打开任何东西（覆盖层不带手势）。
    expect(find.byKey(const ValueKey('discover-more-daily')), findsOneWidget);
    await tester.tapAt(_slotRect(tester, DiscoverSection.daily).topLeft + const Offset(16, 16));
    await tester.pumpAndSettle();
    expect(find.text('管理每日推荐'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('discover-more-daily')));
    await tester.pumpAndSettle();
    expect(find.text('管理每日推荐'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('管理面板可选竖 1×2 档位；选中后槽位为 1 列 2 行并持久化', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-daily')));
    await tester.pumpAndSettle();
    final tall = find.byKey(const ValueKey('discover-size-daily-tall'));
    expect(tall, findsOneWidget);
    expect(find.descendant(of: tall, matching: find.text('竖 1×2')), findsOneWidget);
    await tester.ensureVisible(tall);
    await tester.pumpAndSettle();
    await tester.tap(tall);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.sizeOf(DiscoverSection.daily), DiscoverSectionSize.tall);
    final cell = (420 - 32 - 36) / 4;
    final rect = _slotRect(tester, DiscoverSection.daily);
    expect(rect.width, closeTo(cell, 0.5));
    expect(rect.height, closeTo(cell * 2 + 12, 0.5));
    // 其它模块档位不变。
    expect(loaded.sizeOf(DiscoverSection.newSongs), DiscoverSectionSize.wide);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('管理面板旋转外形：点按每次 +90° 并落盘；缩略图跟随旋转；圆角不可旋转', (tester) async {
    // 每日推荐默认外形回落圆角（圆角不可旋转）；这里先落盘为 arch 外形以开启旋转钮。
    await DiscoverSectionConfig.platformDefaults()
        .withShape(DiscoverSection.daily, DiscoverCardShape.arch)
        .save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-daily')));
    await tester.pumpAndSettle();
    final rotate = find.byKey(const ValueKey('discover-shape-rotate-daily'));
    expect(rotate, findsOneWidget);
    expect(find.text('旋转 0°'), findsOneWidget);
    await tester.tap(rotate);
    await tester.pumpAndSettle();
    var loaded = await DiscoverSectionConfig.load();
    expect(loaded.rotationOf(DiscoverSection.daily), 90);
    expect(loaded.shapeOf(DiscoverSection.daily), DiscoverCardShape.arch);
    expect(find.text('旋转 90°'), findsOneWidget);
    // 旋转只改该模块。
    expect(loaded.rotationOf(DiscoverSection.newSongs), 0);
    // 选中项的缩略图跟随旋转（DiscoverShapeSwatch.rotation）。
    final swatch = tester.widget<DiscoverShapeSwatch>(find.descendant(
      of: find.byKey(const ValueKey('discover-shape-daily-arch')),
      matching: find.byType(DiscoverShapeSwatch),
    ));
    expect(swatch.rotation, 90);
    // 再点两次 → 270°，然后回到 0°。
    await tester.tap(rotate);
    await tester.pumpAndSettle();
    await tester.tap(rotate);
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).rotationOf(DiscoverSection.daily), 270);
    await tester.tap(rotate);
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).rotationOf(DiscoverSection.daily), 0);
    // 切到圆角：旋转按钮不可用。
    final rounded = find.byKey(const ValueKey('discover-shape-daily-rounded'));
    await tester.ensureVisible(rounded);
    await tester.pumpAndSettle();
    await tester.tap(rounded);
    await tester.pumpAndSettle();
    final rotateBtn = tester.widget<TextButton>(rotate);
    expect(rotateBtn.onPressed, isNull);
    expect(find.textContaining('圆角矩形旋转无变化'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('私人 FM：歌曲封面外形可旋转并传给 PersonalFmSection', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-personalFm')));
    await tester.pumpAndSettle();
    expect(find.text('歌曲封面外形'), findsOneWidget);
    final gem = find.byKey(const ValueKey('discover-shape-personalFm-gem'));
    await tester.ensureVisible(gem);
    await tester.pumpAndSettle();
    await tester.tap(gem);
    await tester.pumpAndSettle();
    final rotate = find.byKey(const ValueKey('discover-shape-rotate-personalFm'));
    expect(rotate, findsOneWidget);
    await tester.tap(rotate);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.shapeOf(DiscoverSection.personalFm), DiscoverCardShape.gem);
    expect(loaded.rotationOf(DiscoverSection.personalFm), 90);
    expect(loaded.sizeOf(DiscoverSection.personalFm), DiscoverSectionSize.full);
    final fm = tester.widget<PersonalFmSection>(
        find.byType(PersonalFmSection, skipOffstage: false));
    expect(fm.coverShape, DiscoverCardShape.gem);
    expect(fm.coverRotation, 90);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });


  testWidgets('管理面板：私人 FM 无尺寸 chips、外形标题为「歌曲封面外形」、选择落盘并传给卡片', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-personalFm')));
    await tester.pumpAndSettle();
    expect(find.text('管理私人 FM'), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-size-personalFm-full')), findsNothing);
    expect(find.text('尺寸'), findsNothing);
    expect(find.text('歌曲封面外形'), findsOneWidget);
    expect(find.textContaining('仅可上下移动位置'), findsOneWidget);
    final fmGem = find.byKey(const ValueKey('discover-shape-personalFm-gem'));
    await tester.ensureVisible(fmGem);
    await tester.pumpAndSettle();
    await tester.tap(fmGem);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.shapeOf(DiscoverSection.personalFm), DiscoverCardShape.gem);
    expect(loaded.sizeOf(DiscoverSection.personalFm), DiscoverSectionSize.full);
    // 其它模块仍是配置默认外形（四个主区块回落圆角）。
    expect(loaded.shapeOf(DiscoverSection.newSongs), DiscoverCardShape.rounded);
    // 私人 FM 卡片内部拿到 coverShape（整行卡片仍无外形 ClipPath）。
    final fm = tester.widget<PersonalFmSection>(
        find.byType(PersonalFmSection, skipOffstage: false));
    expect(fm.coverShape, DiscoverCardShape.gem);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('discover-slot-personalFm')),
        matching: find.byType(ClipPath),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('管理面板隐藏模块弹出撤销条，点撤销恢复显示', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-daily')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discover-menu-hide')));
    // 不用 pumpAndSettle：撤销条倒计时 5 秒，settle 会把整个倒计时推完自动确认。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect((await DiscoverSectionConfig.load()).hidden, contains(DiscoverSection.daily));
    expect(find.text('已隐藏每日推荐'), findsOneWidget);
    expect(find.text('撤销'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect((await DiscoverSectionConfig.load()).hidden,
        isNot(contains(DiscoverSection.daily)));
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('⋯ 悬浮窗（经典档）：卡片外不做整页模糊，只留薄遮罩；窗口贴在按钮下方；点空白关闭', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-daily')));
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverPopoverFrame), findsOneWidget);
    expect(find.text('管理每日推荐'), findsOneWidget);
    final frame = find.byType(DiscoverPopoverFrame);
    // 经典档（默认：玻璃关 + 模糊关）：整页不挂 BackdropFilter（低端机省全屏模糊），
    // 也不做挖孔裁剪；卡片是实色 Material。
    expect(find.descendant(of: frame, matching: find.byType(BackdropFilter)), findsNothing,
        reason: '经典档卡片外不得有模糊');
    expect(find.descendant(of: frame, matching: find.byType(ClipPath)), findsNothing,
        reason: '没有整页模糊就不需要挖孔');
    // 悬浮窗在 ⋯ 按钮下方、横向对着按钮（左侧模块右缘对不齐时被屏缘夹回），
    // 宽度不超过「中等尺寸」上限。
    final body = tester.getRect(find.byType(DiscoverSectionPopoverBody));
    final button = tester.getRect(find.byKey(const ValueKey('discover-more-daily')));
    expect(body.top, greaterThan(button.bottom));
    expect(body.left, lessThanOrEqualTo(button.center.dx));
    expect(body.right, greaterThanOrEqualTo(button.center.dx));
    expect(body.left, greaterThanOrEqualTo(12));
    expect(body.width, lessThanOrEqualTo(320));
    final transforms = tester.widgetList<Transform>(
      find.descendant(of: frame, matching: find.byType(Transform)),
    );
    expect(
      transforms.any((t) =>
          t.alignment is Alignment && (t.alignment as Alignment).y == -1),
      isTrue,
      reason: '放在按钮下方时缩放原点应在面板顶边中点',
    );
    // 点空白处关闭：遮罩收下点按，页面收不到。
    await tester.tapAt(const Offset(8, 1200));
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverPopoverFrame), findsNothing);
    // 编辑态不受影响（页尾在视口下方，用 sliver 状态确认）。
    expect(
      tester.widget<DiscoverSectionsSliver>(find.byType(DiscoverSectionsSliver)).editing,
      isTrue,
    );
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('⋯ 悬浮窗（模糊档）：单层模糊渐进加深，面板区域一并垫底且不再挂第二层滤镜', (tester) async {
    kBottomChromeBlurEnabled.value = true;
    addTearDown(() => kBottomChromeBlurEnabled.value = false);
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    final slotBefore = _slotRect(tester, DiscoverSection.daily);
    await tester.tap(find.byKey(const ValueKey('discover-more-daily')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final early = tester
        .widgetList<BackdropFilter>(
          find.descendant(
            of: find.byType(DiscoverPopoverFrame),
            matching: find.byType(BackdropFilter),
          ),
        )
        .map((w) => w.filter)
        .toList();
    expect(early, hasLength(1), reason: '模糊档只能保留卡片外一层 BackdropFilter');
    final targetBlur =
        ImageFilter.blur(sigmaX: 16, sigmaY: 16);
    expect(early.single, isNot(targetBlur), reason: '刚打开时模糊应处于渐进中段，不是硬切终值');

    await tester.pump(const Duration(milliseconds: 100));
    final later = tester
        .widget<BackdropFilter>(find.descendant(
          of: find.byType(DiscoverPopoverFrame),
          matching: find.byType(BackdropFilter),
        ))
        .filter;
    expect(later, isNot(early.single), reason: '模糊强度应随开合动画逐步加深');

    await tester.pumpAndSettle();
    final frame = find.byType(DiscoverPopoverFrame);
    final filters = tester
        .widgetList<BackdropFilter>(
          find.descendant(of: frame, matching: find.byType(BackdropFilter)),
        )
        .map((w) => w.filter)
        .toList();
    expect(filters, hasLength(1));
    expect(filters.single, targetBlur, reason: '完全打开后整页模糊落到固定终值');

    final clipper = tester
        .widget<ClipPath>(find.descendant(of: frame, matching: find.byType(ClipPath)).first)
        .clipper!;
    final hole = clipper.getClip(tester.getSize(frame));
    final frameOrigin = tester.getTopLeft(frame);
    final keepClear = slotBefore.inflate(4);
    final clearPoint = Offset(
      slotBefore.center.dx - frameOrigin.dx,
      keepClear.top + 8 - frameOrigin.dy,
    );
    expect(hole.contains(clearPoint), isFalse,
        reason: '目标模块未被面板覆盖的上沿仍保持清晰');
    expect(hole.contains(Offset(keepClear.left - 6 - frameOrigin.dx, slotBefore.center.dy - frameOrigin.dy)),
        isTrue,
        reason: '模块左侧之外应被模糊');

    // 面板落点压到目标模块内部时，那部分区域加回模糊，由同一层滤镜垫在面板下。
    final body = tester.getRect(find.byType(DiscoverSectionPopoverBody));
    if (body.top + 4 < slotBefore.bottom) {
      final overlapPoint = Offset(
        slotBefore.center.dx - frameOrigin.dx,
        body.top + 4 - frameOrigin.dy,
      );
      expect(hole.contains(overlapPoint), isTrue,
          reason: '面板覆盖到的目标区域也必须被同一层模糊垫底');
    }
    await tester.tapAt(const Offset(8, 1200));
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverPopoverFrame), findsNothing);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('悬浮窗上翻按内容真实高度判断，并从靠近按钮的底边缩放', (tester) async {
    tester.view.physicalSize = const Size(420, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final config = DiscoverSectionConfig(
      order: const [DiscoverSection.daily],
      hidden: DiscoverSection.values
          .where((s) => s != DiscoverSection.daily)
          .toSet(),
      sizes: const {DiscoverSection.daily: DiscoverSectionSize.compact},
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CustomScrollView(
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 400)),
            DiscoverSectionsSliver(
              config: config,
              editing: true,
              onEdit: () {},
              onConfigChanged: (_) {},
              sectionBuilder: (_) => const SizedBox(height: 120),
            ),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final more = find.byKey(const ValueKey('discover-more-daily'));
    final button = tester.getRect(more);
    // 下方只有约 250dp，远小于面板自然高度；上方约 378dp 更大，应积极上翻。
    expect(button.top, greaterThan(350));
    await tester.tap(more);
    await tester.pumpAndSettle();

    final frame = find.byType(DiscoverPopoverFrame);
    final body = tester.getRect(find.byType(DiscoverSectionPopoverBody));
    expect(body.bottom, lessThanOrEqualTo(button.top),
        reason: '下方放不下且上方更宽裕时应翻到按钮上方');
    final transforms = tester.widgetList<Transform>(
      find.descendant(of: frame, matching: find.byType(Transform)),
    );
    expect(
      transforms.any((t) =>
          t.alignment is Alignment && (t.alignment as Alignment).y == 1),
      isTrue,
      reason: '上翻后缩放原点应在面板底边中点，而不是仍从顶边往下长',
    );
    expect(tester.takeException(), isNull);
  });

  for (final size in DiscoverSectionSize.values) {
    for (final topSpacer in const <double>[24, 340]) {
      testWidgets('手机窄屏 ${size.label}（spacer $topSpacer）管理弹窗绝不遮挡卡片本体且不钻到播放条下', (tester) async {
        const viewport = Size(420, 900);
        final chromeTop = viewport.height - 90; // 90dp 模拟底部迷你播放条/导航区
        await _pumpSingleCardGrid(
          tester,
          viewport: viewport,
          section: DiscoverSection.newSongs,
          size: size,
          topSpacer: topSpacer,
          bottomChromeHeight: 90,
        );
        await tester.tap(
            find.byKey(const ValueKey('discover-more-newSongs')));
        await tester.pumpAndSettle();

        final card = _slotRect(tester, DiscoverSection.newSongs);
        final body = tester.getRect(find.byType(DiscoverSectionPopoverBody));
        expect(body.overlaps(card), isFalse,
            reason: '管理弹窗与卡片重叠：card=$card, body=$body');
        expect(body.bottom, lessThanOrEqualTo(chromeTop),
            reason: '弹窗底边不得钻到底部播放条下方：body.bottom=${body.bottom}, chromeTop=$chromeTop');
        expect(body.top, greaterThanOrEqualTo(10),
            reason: '弹窗顶边不得超出屏幕安全区');
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('手机窄屏 大 2×2 靠近屏幕顶部时弹窗放整张卡片下方且「完成」完整可见（复现用户截图）', (tester) async {
    await _pumpSingleCardGrid(
      tester,
      viewport: const Size(420, 900),
      section: DiscoverSection.newSongs,
      size: DiscoverSectionSize.large,
      topSpacer: 24,
      bottomChromeHeight: 80,
    );
    await tester.tap(find.byKey(const ValueKey('discover-more-newSongs')));
    await tester.pumpAndSettle();

    final card = _slotRect(tester, DiscoverSection.newSongs);
    final body = tester.getRect(find.byType(DiscoverSectionPopoverBody));
    expect(body.top, greaterThanOrEqualTo(card.bottom),
        reason: '卡片上方空间不足时弹窗应放在整张卡片下方，让卡片完整露出');
    expect(body.bottom, lessThanOrEqualTo(900 - 80),
        reason: '面板底边必须停在播放条上方，不能钻到播放条下面');
    // 面板内部轻微滚动到底后，「完成」完整露出并可直接点击关闭。
    final doneFinder = find.byKey(const ValueKey('discover-menu-done'));
    await tester.ensureVisible(doneFinder);
    await tester.pumpAndSettle();
    final scrolledDone = tester.getRect(doneFinder);
    expect(scrolledDone.bottom, lessThanOrEqualTo(body.bottom + 0.5));
    expect(scrolledDone.bottom, lessThanOrEqualTo(900 - 80));
    await tester.tap(doneFinder);
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverSectionPopoverBody), findsNothing,
        reason: '点「完成」应正常关闭管理弹窗');
    expect(tester.takeException(), isNull);
  });

  testWidgets('⋯ 悬浮窗（液态玻璃档）：面板玻璃锁定标准档画质，自定义参数不作用于弹层', (tester) async {
    kLiquidGlassEnabled.value = true;
    kGlassTier.value = GlassTier.custom;
    kGlassStyleOverrides.value = const GlassStyleOverrides(
      haze: 4.0,
      hazeBlur: 12.0,
      dispersion: 2.0,
    );
    addTearDown(() {
      kLiquidGlassEnabled.value = false;
      kGlassTier.value = GlassTier.standard;
      kGlassStyleOverrides.value = const GlassStyleOverrides();
    });
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400, withGlassLayer: true);
    await _enterEditing(tester);
    await tester.tap(find.byKey(const ValueKey('discover-more-daily')));
    await tester.pumpAndSettle();
    final frame = find.byType(DiscoverPopoverFrame);
    expect(find.byType(DiscoverPopoverFrame), findsOneWidget);
    // 标准档作用域挂在路由最外层（同底部弹层，包住面板与内容）。
    expect(find.byType(GlassPopupStandardScope), findsOneWidget);
    final glass = tester.widget<prism.LiquidGlass>(
      find.descendant(of: frame, matching: find.byType(prism.LiquidGlass)),
    );
    // 自定义档设了 haze / dispersion，但弹层面板必须是标准档（两者被剥离）。
    expect(glass.style.haze, 0.0, reason: '弹层玻璃锁定标准档：haze 必须为 0');
    expect(glass.style.dispersion, 0.0,
        reason: '弹层玻璃锁定标准档：dispersion 必须为 0');
    // 卡片外仍是整页模糊挖孔（与玻璃档一致）。
    expect(
      find.descendant(of: frame, matching: find.byType(BackdropFilter)),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(8, 1200));
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverPopoverFrame), findsNothing);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('拖动搬运的是同一份内容：拾起、换位、落位全程 State 不重建', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 独立宿主直接驱动网格：sectionBuilder 给会记账 initState 的有状态块。
    final inits = <String>[];
    final config = DiscoverSectionConfig(
      hidden: DiscoverSection.values
          .where((s) =>
              s != DiscoverSection.daily && s != DiscoverSection.newSongs)
          .toSet(),
    )
        .withSize(DiscoverSection.daily, DiscoverSectionSize.compact)
        .withSize(DiscoverSection.newSongs, DiscoverSectionSize.compact);
    final gridKey = GlobalKey<DiscoverSectionsSliverState>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Listener(
          onPointerDown: (e) => gridKey.currentState?.handlePointerDown(e),
          onPointerMove: (e) => gridKey.currentState?.handlePointerMove(e),
          onPointerUp: (e) => gridKey.currentState?.handlePointerUp(e),
          onPointerCancel: (e) => gridKey.currentState?.handlePointerCancel(e),
          child: CustomScrollView(
            slivers: [
              DiscoverSectionsSliver(
                key: gridKey,
                config: config,
                editing: true,
                onEdit: () {},
                onConfigChanged: (_) {},
                sectionBuilder: (s) => _InitProbe(name: s.name, log: inits),
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(inits, hasLength(2), reason: '两个模块各挂载一次');

    final daily = _slotRect(tester, DiscoverSection.daily);
    final songs = _slotRect(tester, DiscoverSection.newSongs);
    final probe = find.byKey(const ValueKey('probe-daily'));
    // 按在左下区域：避开右上 ⋯ 与右下圆角把手的 48dp 热区。
    final gesture = await tester.startGesture(daily.topLeft + const Offset(20, 66));
    await tester.pump(const Duration(milliseconds: 400));
    // 拾起：这块内容原样搬进浮起卡（不是另建一份替身）。
    final floating = find.byKey(const ValueKey('discover-floating-card'));
    expect(floating, findsOneWidget);
    expect(find.descendant(of: floating, matching: probe), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const ValueKey('discover-slot-daily')), matching: probe),
      findsNothing,
      reason: '槽位里换成占位，内容不能同时出现在两处（GlobalKey 不能重复）',
    );
    await gesture.moveTo(songs.center);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.up();
    await tester.pump();
    await tester.pumpAndSettle();
    // 落位：内容回到槽位，全程没有重新 initState（不重复请求、轮播不归零）。
    expect(floating, findsNothing);
    expect(
      find.descendant(of: find.byKey(const ValueKey('discover-slot-daily')), matching: probe),
      findsOneWidget,
    );
    expect(inits, hasLength(2), reason: '拖动全程不得重建模块 State：$inits');
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑态底部浮栏「添加」悬浮窗：列出隐藏模块，点按恢复显示并落盘', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    // 编辑态底部是 Vibrant 悬浮工具栏：完成（主操作）+ 添加 / 恢复默认 / 模块设置
    // （后三枚是带 tooltip 的图标钮，按钮名由 tooltip 提供）。
    expect(find.byKey(const ValueKey('discover-add-module')), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(find.byTooltip('添加'), findsOneWidget);
    expect(find.byTooltip('恢复默认'), findsOneWidget);
    expect(find.text('添加组件'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('discover-add-module')));
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverPopoverFrame), findsOneWidget);
    expect(find.text('添加组件'), findsOneWidget);
    final item = find.byKey(const ValueKey('discover-add-item-newAlbums'));
    // 悬浮窗在按钮上方；条目多时内部可滚，先滚到可见。
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).hidden,
        isNot(contains(DiscoverSection.newAlbums)));
    // 其余隐藏项不受影响。
    expect((await DiscoverSectionConfig.load()).hidden,
        contains(DiscoverSection.conceptNewSong));
    await tester.tap(find.byKey(const ValueKey('discover-add-done')));
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverPopoverFrame), findsNothing);
    expect(find.text('完成'), findsOneWidget, reason: '关闭添加后仍在编辑态');
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('编辑态浮栏「恢复默认」先二次确认：取消不重置，确认后才落默认布局', (tester) async {
    final custom = DiscoverSectionConfig.platformDefaults()
        .toggle(DiscoverSection.daily)
        .withSize(DiscoverSection.daily, DiscoverSectionSize.compact);
    await custom.save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);

    await tester.tap(find.byKey(const ValueKey('discover-reset-default')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('恢复默认布局？'), findsOneWidget);
    // 弹窗未确认前配置保持原样。
    final untouched = await DiscoverSectionConfig.load();
    expect(untouched.hidden, contains(DiscoverSection.daily));
    expect(untouched.sizeOf(DiscoverSection.daily), DiscoverSectionSize.compact);

    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('取消'),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    final afterCancel = await DiscoverSectionConfig.load();
    expect(afterCancel.hidden, contains(DiscoverSection.daily));
    expect(afterCancel.sizeOf(DiscoverSection.daily), DiscoverSectionSize.compact);

    await tester.tap(find.byKey(const ValueKey('discover-reset-default')));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('恢复默认'),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    final afterConfirm = await DiscoverSectionConfig.load();
    expect(afterConfirm.hidden, DiscoverSectionConfig.platformDefaults().hidden);
    expect(afterConfirm.sizeOf(DiscoverSection.daily), DiscoverSectionSize.wide);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('编辑态「恢复默认」二次确认在液态玻璃下走 prism 玻璃对话框', (tester) async {
    kLiquidGlassEnabled.value = true;
    addTearDown(() => kLiquidGlassEnabled.value = false);
    final custom = DiscoverSectionConfig.platformDefaults()
        .toggle(DiscoverSection.daily);
    await custom.save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400, withGlassLayer: true);
    await _enterEditing(tester);

    await tester.tap(find.byKey(const ValueKey('discover-reset-default')));
    for (var i = 0; i < 60 && find.byType(prism.AlertDialog).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(prism.AlertDialog), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing,
        reason: '液态玻璃开启时不能退回 Material AlertDialog');
    expect(find.text('恢复默认布局？'), findsOneWidget);
    expect((await DiscoverSectionConfig.load()).hidden,
        contains(DiscoverSection.daily));

    await tester.tap(find.descendant(
      of: find.byType(prism.AlertDialog),
      matching: find.text('取消'),
    ));
    for (var i = 0; i < 60 && find.byType(prism.AlertDialog).evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(prism.AlertDialog), findsNothing);
    expect((await DiscoverSectionConfig.load()).hidden,
        contains(DiscoverSection.daily),
        reason: '取消后不得重置布局');

    await tester.tap(find.byKey(const ValueKey('discover-reset-default')));
    for (var i = 0; i < 60 && find.byType(prism.AlertDialog).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.tap(find.descendant(
      of: find.byType(prism.AlertDialog),
      matching: find.text('恢复默认'),
    ));
    for (var i = 0; i < 60 && find.byType(prism.AlertDialog).evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).hidden,
        DiscoverSectionConfig.platformDefaults().hidden);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });
}

/// 会记账的有状态块：initState 次数 = 这份内容被（重新）挂载的次数。
class _InitProbe extends StatefulWidget {
  const _InitProbe({required this.name, required this.log});

  final String name;
  final List<String> log;

  @override
  State<_InitProbe> createState() => _InitProbeState();
}

class _InitProbeState extends State<_InitProbe> {
  @override
  void initState() {
    super.initState();
    widget.log.add(widget.name);
  }

  @override
  Widget build(BuildContext context) =>
      SizedBox(key: ValueKey('probe-${widget.name}'), height: 40);
}
