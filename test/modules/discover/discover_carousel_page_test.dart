// 发现页全页渲染回归（轮播化后）。
//
// 钉两件事：
// 1. 页面构建不抛异常——核心回归点是横向 viewport（PageView）放进
//    Column 拿到无界高度：debug 抛渲染异常、release（便携版）静默空白。
//    修复是轮播容器定死高度（见 DiscoverSongCarousel）。
// 2. 区块标题与轮播卡在场（假 provider 供数）。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kupod_musicdisk/core/glass/glass_localizations.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/modules/discover/discover_page.dart';
import 'package:kupod_musicdisk/modules/discover/discover_sections.dart';
import 'package:kupod_musicdisk/modules/discover/discover_skeleton.dart'
    show DiscoverSectionPanel;
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/favorites_provider.dart';
import 'package:kupod_musicdisk/providers/grid_columns_provider.dart';
import 'package:kupod_musicdisk/providers/kugou_provider.dart';
import 'package:kupod_musicdisk/providers/local_favorites_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/providers/tab_config_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:kupod_musicdisk/services/kugou_api/kugou_models.dart';
import 'package:kupod_musicdisk/widgets/discover_song_card.dart';
import 'package:kupod_musicdisk/widgets/song_list_item.dart';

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

  @override
  Future<List<KugouSongDetail>> fetchMoreHomeDiscover({
    int minCount = KugouProvider.homeDiscoverBatchSize,
    int maxAttempts = KugouProvider.homeDiscoverMaxAttempts,
  }) async =>
      const [];

  @override
  Future<List<KugouSongDetail>> fetchMoreNewSongs() async => const [];
}

class _FakePlayer extends PlayerProvider {
  _FakePlayer() : super(playbackDiagnosticSampleInterval: const Duration(seconds: 3600));
  @override
  Song? get currentSong => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('发现页全页渲染不抛异常且轮播卡在场', (tester) async {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 「卡片发现UI」默认关闭（关闭为列表），本用例验证卡片形态，先显式开启。
    // 卡片 UI 按模块独立设置，且只有整行档才呈现轮播；这里把主要模块设为整行。
    var config = const DiscoverSectionConfig(hidden: {}).withCardUi(true);
    for (final s in [
      DiscoverSection.personalFm,
      DiscoverSection.daily,
      DiscoverSection.newSongs,
      DiscoverSection.newAlbums,
      DiscoverSection.homeDiscover,
    ]) {
      config = config.withSize(s, DiscoverSectionSize.full);
    }
    await config.save();
    // 自建实例便于 dispose：部分 provider 构造即起周期 Timer（如 DeviceProvider），
    // 不 dispose 会在 _verifyInvariants 判「Timer still pending」。
    final kugou = _FakeKugou();
    final player = _FakePlayer();
    final carMode = CarModeProvider();
    final favorites = FavoritesProvider(syncOnStart: false);
    final localFavorites = LocalFavoritesProvider();
    final device = DeviceProvider();
    final grid = GridColumnsProvider();
    final theme = ThemeProvider();
    final tabs = TabConfigProvider();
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
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>.value(value: kugou),
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider<CarModeProvider>.value(value: carMode),
          ChangeNotifierProvider<FavoritesProvider>.value(value: favorites),
          ChangeNotifierProvider<LocalFavoritesProvider>.value(
            value: localFavorites,
          ),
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

    final exc = tester.takeException();
    expect(exc, isNull, reason: '页面构建异常：$exc');
    expect(find.text('每日推荐'), findsWidgets);
    // 核心回归：横向 viewport 在 Column 内拿到有界高度（修复无界高度导致的
    // release 静默空白），轮播在场且首区块卡片渲染
    expect(find.byType(PageView), findsWidgets);
    expect(find.byType(DiscoverSongCard), findsWidgets);

    // 收尾：页面 init 会经 apiClient 发若干真实请求（假 provider 未拦住的
    // 路径，如私人 FM / 新碟区块），每个在 LocalServerLifecycle 起 8s 等待
    // 计时器（连接错误后还会补发）。循环泵过虚拟时间让这些计时器全部落地，
    // 否则 _verifyInvariants 判「Timer still pending」。
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
  });

  testWidgets('整行区块点标题行空白处即可进入二级页', (tester) async {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
    await config.save();
    // 自建实例便于 dispose：部分 provider 构造即起周期 Timer（如 DeviceProvider），
    // 不 dispose 会在 _verifyInvariants 判「Timer still pending」。
    final kugou = _FakeKugou();
    final player = _FakePlayer();
    final carMode = CarModeProvider();
    final favorites = FavoritesProvider(syncOnStart: false);
    final localFavorites = LocalFavoritesProvider();
    final device = DeviceProvider();
    final grid = GridColumnsProvider();
    final theme = ThemeProvider();
    final tabs = TabConfigProvider();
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
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>.value(value: kugou),
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider<CarModeProvider>.value(value: carMode),
          ChangeNotifierProvider<FavoritesProvider>.value(value: favorites),
          ChangeNotifierProvider<LocalFavoritesProvider>.value(
            value: localFavorites,
          ),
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

    // 歌曲行（按压底色的范围）左右贴齐区块外框。
    final row = find.byType(SongListItem).first;
    final panel = tester.getRect(find
        .descendant(
          of: find.ancestor(
              of: row, matching: find.byType(DiscoverSectionPanel)),
          matching: find.byType(Material),
        )
        .first);
    final ink = tester.getRect(
        find.descendant(of: row, matching: find.byType(InkWell)).first);
    expect(ink.left, panel.left);
    expect(ink.right, panel.right);

    // 标题行正中：离标题文字与右侧「›」都很远，过去点这里没有反应。
    final title = tester.getRect(find.text('每日推荐'));
    final more = tester.getRect(find.byTooltip('查看全部每日推荐'));
    await tester.tapAt(Offset(more.left - 40, title.center.dy));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(DailyRecommendDetailPage), findsOneWidget);

    // 收尾：页面 init 会经 apiClient 发若干真实请求（假 provider 未拦住的
    // 路径，如私人 FM / 新碟区块），每个在 LocalServerLifecycle 起 8s 等待
    // 计时器（连接错误后还会补发）。循环泵过虚拟时间让这些计时器全部落地，
    // 否则 _verifyInvariants 判「Timer still pending」。
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
  });
}
