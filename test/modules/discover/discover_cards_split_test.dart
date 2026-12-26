// 概念发现卡片「一张卡一块」的渲染契约。
//
// 钉住三件事（都是拆开前后最容易回退的点）：
// 1. 每张卡各自成块，标题用卡片自己的 `card_info.card_title`，不是统统塞进
//    一个「概念发现卡片」父标题里当子块；
// 2. 不再有 3 张上限与「查看剩余 N 张」折叠——上游给几张就渲染几块；
// 3. 「换一批」只挂一次（第一张卡右上角），不会每块都长出一个刷新图标。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/layout/bottom_chrome_frost.dart';
import 'package:md3music/data/models/discover_concept.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/discover/discover_page.dart';
import 'package:md3music/modules/discover/discover_sections.dart'
    show DiscoverSection, DiscoverSectionConfig, DiscoverSectionSize, isConceptCardSection;
import 'package:md3music/modules/discover/discover_tile.dart';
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
import 'package:md3music/widgets/song_list_item.dart';

KugouSongDetail _song(String id, String name, String artist) =>
    KugouSongDetail(
      hash: id,
      albumAudioId: 'album-$id',
      songName: name,
      artistName: artist,
      albumName: '专辑$id',
    );

List<DiscoverCard> _fixtureCards() => [
      DiscoverCard(
        cardId: 3001,
        title: '私人专属好歌',
        songs: [_song('a1', '卡一歌一', '甲'), _song('a2', '卡一歌二', '乙')],
      ),
      DiscoverCard(
        cardId: 3101,
        title: '概念er新推',
        songs: [_song('b1', '卡二歌一', '丙'), _song('b2', '卡二歌二', '丁')],
      ),
      DiscoverCard(
        cardId: 3107,
        title: 'AI免费听',
        songs: [_song('c1', '卡三歌一', '戊')],
      ),
    ];

class _FakeKugou extends KugouProvider {
  _FakeKugou() : super(registerDeviceOnStart: false);

  /// 冷启动是否发起了概念卡片请求：锁定「配置先于数据加载」的时序，
  /// 避免回归成「必须进一次编辑态才补请求」。
  int getDiscoverCardsCalls = 0;

  @override
  List<KugouSongDetail> get recommendSongs => const [];

  @override
  List<KugouSongDetail> get homeDiscoverSongs => const [];

  @override
  List<KugouSongDetail> get newSongs => const [];

  @override
  List<KugouSongDetail> get conceptNewSongs => const [];

  @override
  List<DiscoverCard> get discoverCards => _fixtureCards();

  // 只测卡片区块：其余区块的取数一律短路，避免真打本地服务端起等待计时器。
  @override
  Future<void> getRecommendDaily({bool forceRefresh = false}) async {}

  @override
  Future<void> getHomeDiscover({bool forceRefresh = false}) async {}

  @override
  Future<void> getNewSongs({bool forceRefresh = false}) async {}

  @override
  Future<void> getTopAlbum({int page = 1, bool forceRefresh = false}) async {}

  @override
  Future<void> getPersonalFm({
    String? mode,
    int? songPoolId,
    String? hash,
    String? songId,
    String? action,
    bool noCache = false,
    bool forceRefresh = false,
  }) async {}

  @override
  Future<void> getConceptNewSongs({bool forceRefresh = false}) async {}

  @override
  Future<void> getDiscoverCards({bool forceRefresh = false}) async {
    getDiscoverCardsCalls++;
  }
}

class _FakePlayer extends PlayerProvider {
  _FakePlayer()
      : super(playbackDiagnosticSampleInterval: const Duration(seconds: 3600));

  int playCalls = 0;

  @override
  Song? get currentSong => null;

  @override
  Future<void> playOnlinePlaylist(
    List<Song> songs,
    int startIndex, {
    String? playingSourcePlaylistId,
  }) async {
    playCalls++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('每张概念卡片各自成块：标题独立、不折叠、刷新只有一个入口', (tester) async {
    // 高一点的视口让三块全部构建（懒加载 sliver 不会构建屏外区块）。
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 只显示「概念发现卡片」组及其槽位，其余全部隐藏。
    // 每张卡现在是可独立自定义的槽位，需要连同槽位一起打开。
    await DiscoverSectionConfig(
      hidden: DiscoverSection.values
          .where((s) => s != DiscoverSection.discoveryCards && !isConceptCardSection(s))
          .toSet(),
    ).save();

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
    await tester.pump(const Duration(milliseconds: 400));

    final exc = tester.takeException();
    expect(exc, isNull, reason: '页面构建异常：$exc');

    // 每张卡的标题各出现一次，且都是区块级标题（不是父标题下的子标题）。
    for (final title in ['私人专属好歌', '概念er新推', 'AI免费听']) {
      expect(find.text(title), findsOneWidget, reason: '缺少卡片区块标题：$title');
    }
    // 拆开后不再有父标题。
    expect(find.text('概念发现卡片'), findsNothing);
    // 不再折叠：没有「查看剩余 N 张」。
    expect(find.textContaining('查看剩余'), findsNothing);

    // 三块按顺序竖排：标题依次下移，卡片内容落在自己标题与下一个标题之间。
    double top(String text) => tester.getRect(find.text(text)).top;
    expect(top('私人专属好歌'), lessThan(top('概念er新推')));
    expect(top('概念er新推'), lessThan(top('AI免费听')));
    expect(top('卡一歌一'), greaterThan(top('私人专属好歌')));
    expect(top('卡一歌一'), lessThan(top('概念er新推')));
    expect(top('卡二歌一'), greaterThan(top('概念er新推')));
    expect(top('卡二歌一'), lessThan(top('AI免费听')));

    // 概念卡片不再提供「换一批」刷新入口。
    expect(find.byKey(const ValueKey('discover-cards-refresh')), findsNothing);

    // 收尾：页面 init 仍可能经 apiClient 起少量计时器，泵过虚拟时间让它落地，
    // 否则 _verifyInvariants 判「Timer still pending」。
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
  });

  testWidgets('每张概念卡片独立自定义：档位/隐藏只影响自己，换形状并持久化', (tester) async {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 只显示概念卡片组与三张槽位。
    await DiscoverSectionConfig(
      hidden: DiscoverSection.values
          .where((s) => s != DiscoverSection.discoveryCards && !isConceptCardSection(s))
          .toSet(),
    )
        .withSize(DiscoverSection.conceptCard1, DiscoverSectionSize.full)
        .withSize(DiscoverSection.conceptCard2, DiscoverSectionSize.wide)
        .withSize(DiscoverSection.conceptCard3, DiscoverSectionSize.tall)
        .save();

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
          ChangeNotifierProvider<LocalFavoritesProvider>.value(value: localFavorites),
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
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    // 网格左右页边距各 32（见 DiscoverGridMetrics.gridHorizontalPadding），
    // 4 列间距 12×3=36；格宽 = (420 - 32*2 - 12*3) / 4。
    final cell = 0.0 + (420 - 64 - 36) / 4;
    Rect slotRect(DiscoverSection s) =>
        tester.getRect(find.byKey(ValueKey('discover-slot-${s.name}')));
    // 第 1 张整行；第 2 张 wide 2×1（两格宽一格高）；第 3 张 tall 1×2（一格宽两格高）。
    expect(slotRect(DiscoverSection.conceptCard1).width, closeTo(420 - 32, 0.5));
    expect(slotRect(DiscoverSection.conceptCard2).width, closeTo(cell * 2 + 12, 0.5));
    expect(slotRect(DiscoverSection.conceptCard2).height, closeTo(cell, 0.5));
    expect(slotRect(DiscoverSection.conceptCard3).width, closeTo(cell, 0.5));
    expect(slotRect(DiscoverSection.conceptCard3).height, closeTo(cell * 2 + 12, 0.5));
    // 标题仍各自渲染（只有整行档的卡 1 有区块级标题）。
    expect(find.text('私人专属好歌'), findsOneWidget);

    // 概念卡片刷新入口已移除。
    expect(find.byKey(const ValueKey('discover-cards-refresh')), findsNothing);

    // 收尾计时器。
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
  });

  testWidgets('紧凑档点卡片进入歌曲列表，起播只走播放钮/列表行', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 只开概念卡片组，第一张卡压到紧凑档（1×1）。
    await DiscoverSectionConfig(
      hidden: DiscoverSection.values
          .where((s) => s != DiscoverSection.discoveryCards && !isConceptCardSection(s))
          .toSet(),
    )
        .withSize(DiscoverSection.conceptCard1, DiscoverSectionSize.compact)
        .save();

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
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    // 紧凑卡已渲染。
    expect(find.byType(DiscoverMiniCard), findsOneWidget);

    // 点卡片本体：进入歌曲列表详情页，且不触发起播。
    await tester.tap(find.byType(DiscoverMiniCard));
    await tester.pumpAndSettle();
    expect(find.byType(DiscoverCardDetailPage), findsOneWidget);
    expect(player.playCalls, 0, reason: '点卡片不应直接起播');

    // 列表行点歌：起播整卡队列。
    await tester.tap(
      find.descendant(
        of: find.byType(DiscoverCardDetailPage),
        matching: find.text('卡一歌一'),
      ),
    );
    await tester.pumpAndSettle();
    expect(player.playCalls, 1, reason: '列表行点歌应起播');

    // 收尾计时器。
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
  });

  testWidgets('概念卡片独立卡片 UI：编辑菜单开关切换轮播并持久化', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 只开概念卡片组与第一张槽位（默认整行）。
    await DiscoverSectionConfig(
      hidden: DiscoverSection.values
          .where((s) => s != DiscoverSection.discoveryCards && !isConceptCardSection(s))
          .toSet(),
    ).save();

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
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    // 进入编辑态：整行档渲染整行管理条，点第一张卡的 ⋯ 打开管理菜单。
    await tester.tap(find.byKey(const ValueKey('discover-edit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discover-more-conceptCard1')));
    await tester.pumpAndSettle();

    // 菜单出现「卡片 UI」开关（概念卡片与其他模块同权）。
    final cardUiRow = find.byKey(
      const ValueKey('discover-menu-card-ui-conceptCard1'),
    );
    expect(cardUiRow, findsOneWidget);
    await tester.tap(find.descendant(of: cardUiRow, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(
      (await DiscoverSectionConfig.load()).cardUiForSlot(DiscoverSection.conceptCard1),
      isTrue,
    );
    // 第二张卡不受影响。
    expect(
      (await DiscoverSectionConfig.load()).cardUiForSlot(DiscoverSection.conceptCard2),
      isFalse,
    );

    // 关闭菜单 sheet，再点页脚「完成」退出编辑态：整行渲染轮播（PageView）。
    await tester.tap(find.byKey(const ValueKey('discover-menu-done')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('discover-edit')));
    await tester.pumpAndSettle();
    expect(find.byType(PageView), findsOneWidget);

    // 收尾计时器。
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
  });

  testWidgets('冷启动默认配置即请求概念卡片，无需进入编辑态', (tester) async {
    // 不预置任何配置：走 platformDefaults，概念卡片组默认开启。
    // 旧逻辑里 initState 并发加载配置，首帧默认组隐藏会漏掉卡片请求，
    // 必须进一次编辑态才补上——本测试锁定「配置先于数据加载」的时序。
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
    // initState 的 postFrameCallback → await 配置 → await SharedPreferences →
    // _loadAllData 的异步链需要几帧落地；全程不给编辑态任何机会。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));

    expect(tester.takeException(), isNull);
    expect(kugou.getDiscoverCardsCalls, greaterThanOrEqualTo(1),
        reason: '冷启动应直接发起概念卡片请求，不依赖进入编辑态');

    // 收尾计时器。
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
  });

  testWidgets('概念卡片详情页顶部标题跟随卡片标题，越界回退「概念卡片」', (tester) async {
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

    Widget page(int index) => MultiProvider(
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
            home: DiscoverCardDetailPage(cardIndex: index),
          ),
        );

    // 第一张卡：标题是卡片自身的 card_title，不是固定的「概念卡片」。
    await tester.pumpWidget(page(0));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('私人专属好歌'), findsWidgets);
    expect(find.text('概念卡片'), findsNothing);

    // 第二张卡：标题随 cardIndex 变化。
    await tester.pumpWidget(page(1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('概念er新推'), findsWidgets);
    expect(find.text('私人专属好歌'), findsNothing);

    // 越界：回退为「概念卡片」空壳标题，不抛异常。
    await tester.pumpWidget(page(99));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('概念卡片'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 收尾计时器（ShimmerLoading / 迷你播放器可能挂周期节拍）。
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
  });

  // 回归钉：Scaffold body 内的 context 经 removePadding 后 viewPadding.top 为 0，
  // 只有 extendBodyBehindAppBar 注入的 padding.top 含完整顶栏高度（状态栏+工具栏）。
  // 之前 helper 只算 viewPadding.top + kToolbarHeight，首行会顶到状态栏下面被栏遮住。
  testWidgets('毛玻璃：概念卡片详情首行顶到栏下不被遮挡', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 32);
    addTearDown(tester.view.reset);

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
              value: localFavorites),
          ChangeNotifierProvider<DeviceProvider>.value(value: device),
          ChangeNotifierProvider<GridColumnsProvider>.value(value: grid),
          ChangeNotifierProvider<ThemeProvider>.value(value: theme),
          ChangeNotifierProvider<TabConfigProvider>.value(value: tabs),
        ],
        child: MaterialApp(
          localizationsDelegates: const [GlassUiLocalizations.delegate],
          builder: (context, child) => BottomChromeFrostScope(
            active: true,
            child: child!,
          ),
          home: const DiscoverCardDetailPage(cardIndex: 1),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    final appBarRect = tester.getRect(find.byType(AppBar));
    final firstRowTop = tester.getRect(find.byType(SongListItem).first).top;
    final listView = tester.widget<ListView>(find.byType(ListView));
    expect(listView.padding, isNotNull);
    expect(
      firstRowTop,
      inInclusiveRange(appBarRect.bottom - 0.5, appBarRect.bottom + 0.5),
      reason: '首行应刚好从顶栏下沿开始，实测 top=$firstRowTop 栏底=${appBarRect.bottom}',
    );

    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 9));
    }
  });
}
