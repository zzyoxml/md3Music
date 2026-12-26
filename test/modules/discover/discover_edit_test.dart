// 发现页 Launcher 编辑态回归：进入/退出编辑、长按拖动占位与让位、取消回弹、
// 尺寸档位切换、隐藏与撤销、每模块卡片 UI 开关。

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/discover/discover_card_shape.dart';
import 'package:md3music/modules/discover/discover_page.dart';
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

  Future<void> pump({double width = 420, double height = 2400}) async {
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

Future<void> _enterEditing(WidgetTester tester) async {
  final editButton = find.byKey(const ValueKey('discover-edit'));
  // 页尾按钮在懒加载 sliver 末尾，可能尚未构建；先滚到出现再 ensureVisible。
  await tester.scrollUntilVisible(editButton, 300,
      scrollable: find.byType(Scrollable).first);
  await tester.ensureVisible(editButton);
  await tester.pumpAndSettle();
  await tester.tap(editButton);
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

  testWidgets('进入编辑态：出现管理手柄与完成按钮，模块内容收起；退出恢复', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump();
    expect(find.byKey(const ValueKey('discover-more-daily')), findsNothing);
    await _enterEditing(tester);
    expect(find.text('完成'), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-more-daily')), findsOneWidget);
    // 编辑态下真实内容收起：列表行不再可见（Offstage）。
    expect(find.text('日推一').hitTestable(), findsNothing);
    // 退出（点完成）
    await tester.tap(find.byKey(const ValueKey('discover-edit')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('discover-more-daily')), findsNothing);
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('返回键先退出编辑态', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump();
    await _enterEditing(tester);
    expect(find.text('完成'), findsOneWidget);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
    await navigator.maybePop();
    await tester.pumpAndSettle();
    expect(find.text('完成'), findsNothing);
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
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 260));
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

  testWidgets('拖动期间页面滚动被锁住，松手后恢复滚动', (tester) async {
    // 把页面所有模块都设为整行，保证内容超出一屏可滚动、且首屏能选中模块。
    // 以平台默认配置为基例保存（保留默认隐藏的概念槽位，避免页尾懒加载块推出视口）。
    var config = DiscoverSectionConfig.platformDefaults();
    for (final s in DiscoverSection.values) {
      config = config.withSize(s, DiscoverSectionSize.full);
    }
    await config.save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 520);
    // 矮视口下页尾「编辑」按钮在屏外（懒加载），这里走真实用户路径：长按模块进入编辑态。
    final initialDaily = _slotRect(tester, DiscoverSection.daily).center;
    await tester.longPressAt(initialDaily);
    await tester.pumpAndSettle();
    // 矮视口下页尾按钮在懒加载 sliver 之外（见同文件其它用例注释），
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
    // 网格左右页边距各 32（见 DiscoverGridMetrics.gridHorizontalPadding），
    // 4 列间距 12×3=36；格宽 = (420 - 32*2 - 12*3) / 4。
    final cell = (420 - 64 - 36) / 4;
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
    // 横向选择条：gem 在屏外，先横向滚到可见再点。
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
    // 浮起卡是简化面：不带管理/拖动/长宽比把手。
    expect(find.descendant(of: floating, matching: find.byIcon(Icons.more_horiz)), findsNothing);
    expect(find.descendant(of: floating, matching: find.byType(DiscoverResizeCornerHandle)), findsNothing);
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

  testWidgets('六点圆钮已移除：网格编辑块无拖动钮；整行条显示「拖动排序」；1×1 整块点开管理', (tester) async {
    // 以平台默认配置为基例保存（保留默认隐藏的概念槽位，避免页尾懒加载块推出视口）。
    await DiscoverSectionConfig.platformDefaults()
        .withSize(DiscoverSection.daily, DiscoverSectionSize.compact)
        .save();
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    // 网格非整行编辑块不再有拖动手柄 key（只有整行拖动条保留 discover-drag-*）。
    expect(find.byKey(const ValueKey('discover-drag-daily')), findsNothing);
    expect(find.byKey(const ValueKey('discover-drag-newSongs')), findsNothing);
    // 整行编辑条：FM 有拖动排序条（带文字），其它整行模块同样。
    final fmDrag = find.byKey(const ValueKey('discover-drag-personalFm'));
    expect(fmDrag, findsOneWidget);
    expect(find.descendant(of: fmDrag, matching: find.text('拖动排序')), findsOneWidget);
    // 非紧凑编辑块有管理 ⋯ 和长宽比把手；1×1 紧凑块没有右上 ⋯（整块点按打开管理），
    // 但右下角调整长宽比的把手保留，不再消失。
    expect(find.byKey(const ValueKey('discover-more-newSongs')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-resize-handle-newSongs')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-more-daily')), findsNothing);
    expect(find.byKey(const ValueKey('discover-resize-handle-daily')), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-edit-daily')), findsOneWidget);
    // 旧的「改形状」把手已全部移除。
    expect(find.byKey(const ValueKey('discover-shape-handle-newSongs')), findsNothing);
    expect(find.byKey(const ValueKey('discover-shape-handle-daily')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('discover-edit-daily')));
    await tester.pumpAndSettle();
    expect(find.text('管理每日推荐'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await h.settleTimers();
  });

  testWidgets('右下把手：按住拖动实时改长宽比（宽高各自跟手），松手吸附最近档位并落盘；回弹有轻过冲后归位', (tester) async {
    final h = _Harness(tester, _FakeKugou());
    await h.pump(width: 420, height: 2400);
    await _enterEditing(tester);
    final cell = (420 - 64 - 36) / 4;
    final wideH = cell;
    final large = cell * 2 + 12;
    final songsBefore = _slotRect(tester, DiscoverSection.newSongs);
    expect(songsBefore.width, closeTo(large, 0.5));
    expect(songsBefore.height, closeTo(wideH, 0.5));
    final handle = find.byKey(const ValueKey('discover-resize-handle-newSongs'));
    expect(handle, findsOneWidget);
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    // 只往下拖 40：高从格宽 80 变 120，宽保持大卡边长 172 —— 实时变形预览，不落盘。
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
    // 再往下拖到总位移 100：高吸附到大卡边长 172，最近档位大 2×2。
    await gesture.moveBy(const Offset(0, 60));
    await tester.pump();
    rect = tester.getRect(preview);
    expect(rect.height, closeTo(large, 0.6));
    expect(rect.width, closeTo(large, 0.6));
    // 往右再拖 30：宽能继续超过 2×2 上限时有夹取（172 是上限），不崩。
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    // 等落位动画与回弹都结束。
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 100));
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.sizeOf(DiscoverSection.newSongs), DiscoverSectionSize.large);
    // 只改被调的模块；其它模块档位、外形保持。
    expect(loaded.sizeOf(DiscoverSection.homeDiscover), DiscoverSectionSize.full);
    // 四个主区块配置默认外形回落圆角（见 DiscoverSectionConfig.platformDefaults）。
    expect(loaded.shapeOf(DiscoverSection.homeDiscover), DiscoverCardShape.rounded);
    expect(loaded.shapeOf(DiscoverSection.newSongs), DiscoverCardShape.rounded);
    // 回弹：easeOutBack 曲线在中后段过一次 1（有轻微过冲）。
    final pop = find.byKey(const ValueKey('discover-resize-pop-newSongs'));
    expect(pop, findsOneWidget);
    var sawOvershoot = false;
    for (var i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      final scales = tester
          .widgetList<Transform>(
              find.descendant(of: pop, matching: find.byType(Transform)))
          .map((t) => t.transform.getMaxScaleOnAxis())
          .toList();
      if (scales.any((s) => s > 1.0)) sawOvershoot = true;
    }
    expect(sawOvershoot, isTrue, reason: '回弹应有一次轻微过冲（scale 超过 1）');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('discover-resize-pop-newSongs')), findsNothing);
    expect(find.byKey(const ValueKey('discover-resize-preview')), findsNothing);
    final songsAfter = _slotRect(tester, DiscoverSection.newSongs);
    expect(songsAfter.width, closeTo(large, 0.5));
    expect(songsAfter.height, closeTo(large, 0.5));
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

  testWidgets('外形横向选择条支持鼠标左键按住拖动', (tester) async {
    await _onAndroid(() async {
      final h = _Harness(tester, _FakeKugou());
      await h.pump(width: 420, height: 2400);
      tester
          .widget<DiscoverSectionsSliver>(find.byType(DiscoverSectionsSliver))
          .onEdit();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('discover-more-personalFm')));
      await tester.pumpAndSettle();
      final strip = find.byKey(const ValueKey('discover-shape-strip-personalFm'));
      final scrollable = find.descendant(
        of: strip,
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(position.pixels, 0);
      final gesture = await tester.startGesture(
        tester.getCenter(strip),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-150, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0), reason: '鼠标左键按住应能左右拖动外形条');
      expect(tester.takeException(), isNull);
      await h.settleTimers();
    });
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
    // 宽已是 2×1 上限（172）不能再变大，高度按位移 +10 跟手。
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
    // 整行模块与私人 FM 没有调整长宽比的把手。
    expect(find.byKey(const ValueKey('discover-resize-handle-personalFm')), findsNothing);
    expect(find.byKey(const ValueKey('discover-resize-handle-conceptNewSong')), findsNothing);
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
    // 格宽 = (420 - 左右各 32 - 间距 12×3) / 4。
    final cell = (420 - 64 - 36) / 4;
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
    expect(find.byKey(const ValueKey('discover-more-daily')), findsNothing);
    // 1×1 整块点按（不碰把手）仍打开管理面板。
    await tester.tapAt(_slotRect(tester, DiscoverSection.daily).topLeft + const Offset(16, 16));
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
    final cell = (420 - 64 - 36) / 4;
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
}
