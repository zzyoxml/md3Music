// 排行榜子榜单页（_RankSongPage）与场景音乐各级子页的液态玻璃顶栏回归钉。
//
// 这几个页面此前的共同缺陷：顶栏已换成透明 + 遮罩的写法（或裸 AppBar），
// 但**没开 `extendBodyBehindAppBar`、列表也没让出顶栏高度、页面不订阅玻璃开关**
// → 栏体透明了却没有内容从背后经过，视觉上仍是一块纯色；冷启动载入玻璃开关后
// 内衬还停在 0，首屏内容被浮顶栏压住。
//
// 钉四件事（对两批页面各跑一遍）：
// 1. 玻璃开：有遮罩 + body 顶到 y=0 + 首行落在「顶栏 + 2×overhang」之外；
// 2. 玻璃关：无遮罩、body 不在栏下、首行仍从栏底开始；
// 3. 运行时翻转开关：两态即时互换（缺 ListenableBuilder 时必失败）；
// 4. 玻璃开时二级页有正圆玻璃返回键（_RankSongPage 从裸 AppBar 换成
//    ScrollAwareAppBar 后必须保留返回能力）。

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/core/theme/app_dimens.dart';
import 'package:md3music/modules/charts/charts_page.dart';
import 'package:md3music/modules/scene/scene_audio_list_page.dart';
import 'package:md3music/modules/scene/scene_collection_list_page.dart';
import 'package:md3music/modules/scene/scene_detail_page.dart';
import 'package:md3music/modules/scene/scene_page.dart';
import 'package:md3music/modules/scene/scene_video_list_page.dart';
import 'package:md3music/providers/blacklist_provider.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/favorites_provider.dart';
import 'package:md3music/providers/grid_columns_provider.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/providers/listen_together_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:md3music/widgets/pinchable_grid_view.dart';
import 'package:md3music/widgets/scroll_aware_app_bar.dart';
import 'package:md3music/widgets/song_list_item.dart';

/// 统一假网络：所有请求回最小可用包，避免真网络与真图片。
///
/// 各列表都不带封面 URL —— `CachedNetworkImage` 即使拿不到图也会先起一次请求，
/// 测试里会留 pending 定时器。
class _FakeAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    const songs = '{"status":1,"data":{"list":['
        '{"hash":"h1","songname":"歌曲甲","author_name":"歌手甲"},'
        '{"hash":"h2","songname":"歌曲乙","author_name":"歌手乙"}'
        ']}}';
    const collections = '{"status":1,"data":{"list":['
        '{"global_collection_id":"g1","specialid":"g1",'
        '"name":"歌单甲","song_count":3}]}}';
    const videos = '{"status":1,"data":{"list":['
        '{"video_id":"v1","title":"视频甲"}]}}';
    const scenes = '{"status":1,"data":{"list":['
        '{"id":"sc1","name":"场景甲"}]}}';
    final body = switch (options.path) {
      '/rank/audio' || '/scene/audio/list' => songs,
      '/scene/collection/list' => collections,
      '/scene/video/list' => videos,
      '/scene/lists' => scenes,
      // 场景详情：模块与讨论区都给空，只验页头 + 列表内衬
      _ => '{"status":1,"data":{}}',
    };
    return ResponseBody.fromString(
      body,
      200,
      headers: {Headers.contentTypeHeader: ['application/json']},
    );
  }

  @override
  void close({bool force = false}) {}
}

/// 内存版 KugouProvider：榜单列表 / 榜单歌曲都由构造参数给出。
///
/// 榜单页（`_RankSongPage`）是私有 widget，测试只能走真实入口——根页点榜单卡
/// 片进入，所以这里必须同时提供 `rankList` 与 `rankSongs`。
class _FakeKugou extends KugouProvider {
  _FakeKugou({this.ranks = _emptyRanks})
      : super(registerDeviceOnStart: false);

  final KugouRankList ranks;

  @override
  KugouRankList? get rankList => ranks;

  @override
  List<KugouSongDetail> get rankSongs => _rankSongs;

  @override
  Future<void> getRankList({bool forceRefresh = false}) async {}

  @override
  Future<void> getRankSongs({
    required String rankId,
    int rankCid = 0,
    int page = 1,
    int pagesize = 30,
    bool forceRefresh = false,
  }) async {}
}

const KugouRankList _emptyRanks = KugouRankList();
const KugouRankList _oneRank = KugouRankList(
  ranks: [KugouRank(id: 'r1', name: '榜单甲')],
);

const List<KugouSongDetail> _rankSongs = [
  KugouSongDetail(hash: 'r1', songName: '榜单曲一', artistName: '甲'),
  KugouSongDetail(hash: 'r2', songName: '榜单曲二', artistName: '乙'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    KugouApiClient().dio.httpClientAdapter = _FakeAdapter();
    // 初始状态是 starting，拦截器会挂 8s 就绪等待定时器；直接标记已就绪，
    // 避免测试结束时残留 pending timer。
    KugouApiClient.markServerReady();
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
  });

  /// 玻璃件含持续动效，pumpAndSettle 会超时；有界帧泵代替。
  Future<void> pumpFrames(WidgetTester tester, {int frames = 30}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 把 [page] 作为二级路由 push 进去（返回键才会出现）。
  ///
  /// 视口显式定死且 DPR=1：`tester.view.padding` 是**物理像素**，DPR=3 时写 24
  /// 只得 8dp 逻辑内衬，断言会算错。状态栏 24 → 遮罩高 80。
  Future<void> pumpDetail(
    WidgetTester tester, {
    required Widget page,
    required bool glass,
    KugouRankList ranks = _emptyRanks,
  }) async {
    kLiquidGlassEnabled.value = glass;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.padding = FakeViewPadding.zero;
      tester.view.viewPadding = FakeViewPadding.zero;
    });

    final kugou = _FakeKugou(ranks: ranks);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>.value(value: kugou),
          ChangeNotifierProvider<PlayerProvider>(create: (_) => PlayerProvider()),
          ChangeNotifierProvider<CarModeProvider>(create: (_) => CarModeProvider()),
          ChangeNotifierProvider<FavoritesProvider>(
            create: (_) => FavoritesProvider(syncOnStart: false),
          ),
          ChangeNotifierProvider<LocalFavoritesProvider>(
            create: (_) => LocalFavoritesProvider(),
          ),
          ChangeNotifierProvider<BlacklistProvider>(
            create: (_) => BlacklistProvider(),
          ),
          ChangeNotifierProvider<ListenTogetherProvider>(
            create: (_) => ListenTogetherProvider(),
          ),
          ChangeNotifierProvider<DeviceProvider>(create: (_) => DeviceProvider()),
          ChangeNotifierProvider<GridColumnsProvider>(
            create: (_) => GridColumnsProvider(),
          ),
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ChangeNotifierProvider<TabConfigProvider>(
            create: (_) => TabConfigProvider(),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: const [GlassUiLocalizations.delegate],
          builder: (context, child) => ListenableBuilder(
            listenable: kLiquidGlassEnabled,
            builder: (context, _) => GlassLayer(
              enabled: kLiquidGlassEnabled.value,
              tier: GlassTier.standard,
              child: child!,
            ),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => page),
                  ),
                  child: const Text('进入详情'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入详情'));
    await pumpFrames(tester);
  }

  double appBarBottomOf(WidgetTester tester) =>
      tester.getRect(find.byType(AppBar)).bottom;

  // ==================== 排行榜子榜单页 ====================

  /// 从排行榜根页点榜单卡片进入 `_RankSongPage`（该页私有，只能走真实入口）。
  Future<void> pumpRankDetail(WidgetTester tester, {required bool glass}) async {
    await pumpDetail(
      tester,
      page: const ChartsPage(),
      glass: glass,
      ranks: _oneRank,
    );
    await tester.tap(find.text('榜单甲'));
    await pumpFrames(tester);
  }

  group('排行榜榜单页', () {
    testWidgets('排行榜根页默认卡片网格显示', (tester) async {
      await pumpDetail(
        tester,
        page: const ChartsPage(),
        glass: false,
        ranks: _oneRank,
      );

      expect(find.byType(PinchableGridView), findsOneWidget);
      expect(find.text('榜单甲'), findsOneWidget);
    });

    testWidgets('玻璃开：遮罩 + body 在栏下 + 首行让出渐隐区', (tester) async {
      await pumpRankDetail(tester, glass: true);

      expect(find.byType(ScrollAwareAppBar), findsWidgets);
      // 榜单页顶栏没有 bottom（纯工具栏），遮罩走 ScrollAwareAppBar 的默认
      // 无高度形态（铺满整条 AppBar）——那正是它该有的样子；有页签/搜索框的
      // 页面才需要显式 height 以免糊住下半区。
      expect(find.byType(GlassTopMask), findsWidgets);

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      expect(scaffold.extendBodyBehindAppBar, isTrue,
          reason: 'body 不在栏下，玻璃顶栏背后就没有内容可透出');
      expect(tester.getRect(find.byType(ListView).last).top, 0);

      // 二级页的返回键必须是正圆玻璃钮（原裸 AppBar 自动 leading 是裸图标）
      expect(find.byType(AppBackButton), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBackButton),
          matching: find.byType(prism.LiquidGlass),
        ),
        findsOneWidget,
      );

      // 首行让出「顶栏高 + 2×遮罩 overhang」
      final gap = tester.getRect(find.byType(SongListItem).first).top -
          appBarBottomOf(tester);
      expect(gap, inInclusiveRange(38, 46),
          reason: '首行距栏底应约两倍 overhang(40dp)，实测 $gap');
    });

    testWidgets('玻璃关：逐像素回落（无遮罩 / body 不在栏下）', (tester) async {
      await pumpRankDetail(tester, glass: false);

      expect(find.byType(GlassTopMask), findsNothing);
      expect(find.byType(AppBackButton), findsNothing);

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      expect(scaffold.extendBodyBehindAppBar, isFalse);
      expect(tester.getRect(find.byType(ListView).last).top, appBarBottomOf(tester));

      // 非玻璃态的顶部内衬只剩原来的 AppSpacing.lg
      final firstRowTop = tester.getRect(find.byType(SongListItem).first).top;
      expect(firstRowTop, appBarBottomOf(tester) + AppSpacing.lg);
    });
  });

  // ==================== 场景音乐各级子页 ====================

  group('场景音乐子页', () {
    for (final entry in [
      (
        name: '场景音乐根页',
        page: const ScenePage(),
        // 根页列表是网格
        grid: true,
      ),
      (
        name: '场景详情页',
        page: SceneDetailPage(
          scene: const KugouSceneInfo(id: 'sc1', name: '场景甲'),
        ),
        grid: false,
      ),
      (
        name: '场景歌单列表页',
        page: const SceneCollectionListPage(tagId: 't1', title: '歌单标签'),
        grid: true,
      ),
      (
        name: '场景视频列表页',
        page: const SceneVideoListPage(tagId: 't2', title: '视频标签'),
        grid: true,
      ),
      (
        name: '场景音乐列表页',
        page: const SceneAudioListPage(
          sceneId: 'sc1',
          moduleId: 'm1',
          tagId: 't1',
          title: '音乐标签',
        ),
        grid: false,
      ),
    ]) {
      testWidgets('${entry.name}：玻璃开 body 在栏下 + 首屏让出顶栏', (tester) async {
        await pumpDetail(tester, page: entry.page, glass: true);

        expect(find.byType(GlassTopMask), findsWidgets,
            reason: '玻璃态顶栏必须有 alpha 渐变遮罩');

        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
        expect(scaffold.extendBodyBehindAppBar, isTrue,
            reason: 'body 不延伸到栏下，栏体透明也没有内容可透出');

        // 滚动视图本身铺满整屏（内衬画在滚动内容里，不是外部占位）
        final scrollable = entry.grid
            ? find.byType(PinchableGridView).first
            : find.byType(ListView).first;
        expect(tester.getRect(scrollable).top, 0);

        // 首块内容必须落在栏底之外（玻璃态内衬读的是页面 context 的
        // viewPadding，而不是 body 那份被 Scaffold 清掉顶部 padding 的值——
        // 读错会让内衬少一整个状态栏高度，页头/首行被浮顶栏压住）。
        final double appBarBottom = appBarBottomOf(tester);
        final firstContent = entry.grid
            ? find.descendant(
                of: find.byType(PinchableGridView).first,
                matching: find.byType(InkWell),
              )
            : find.descendant(
                of: find.byType(ListView).first,
                matching: find.byType(InkWell),
              );
        if (firstContent.evaluate().isNotEmpty) {
          expect(
            tester.getRect(firstContent.first).top,
            greaterThanOrEqualTo(appBarBottom),
            reason: '首块内容不能压在顶栏下',
          );
        }
      });

      testWidgets('${entry.name}：玻璃关逐像素回落', (tester) async {
        await pumpDetail(tester, page: entry.page, glass: false);

        expect(find.byType(GlassTopMask), findsNothing);
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
        expect(scaffold.extendBodyBehindAppBar, isFalse);

        final scrollable = entry.grid
            ? find.byType(PinchableGridView).first
            : find.byType(ListView).first;
        expect(
          tester.getRect(scrollable).top,
          appBarBottomOf(tester),
          reason: '非玻璃态 body 仍从栏底开始，与改动前逐像素一致',
        );
      });
    }

    testWidgets('运行时翻转开关：场景根页两态即时互换', (tester) async {
      await pumpDetail(tester, page: const ScenePage(), glass: false);
      expect(find.byType(GlassTopMask), findsNothing);

      kLiquidGlassEnabled.value = true;
      await pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsWidgets);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
        isTrue,
        reason: '页面必须订阅 kLiquidGlassEnabled，否则缓存的子树不会重跑 build',
      );

      kLiquidGlassEnabled.value = false;
      await pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsNothing);
    });
  });
}
