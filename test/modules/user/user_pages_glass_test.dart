// 「我的」板块 5 个二级页（播放历史 / 听歌排行 / 听歌统计 / 年度总结 / 已购）
// 的液态玻璃适配回归钉。
//
// 这批页面的共同缺陷（与 charts / scene / ip_detail 同源）：顶栏是裸 `AppBar`
// （不透明栏体、body 不从栏下开始），玻璃态下既没有内容从顶栏背后经过、也
// 没有 alpha 渐变遮罩，玻璃开关对它们等于失效；页面还不订阅开关，冷启动
// 载入后内衬会一直停在 0。
//
// 钉四件事（每页各跑一遍）：
// 1. 玻璃开：有遮罩 + body 顶到 y=0 + 首块内容落在栏底之外 + 二级页有正圆
//    玻璃返回键；
// 2. 玻璃关：无遮罩 / body 不在栏下 / 滚动视图顶边 == 栏底（逐像素回落）；
// 3. 切换条：玻璃开走 prism Dock（`GlassSegmentBar`），关掉回落
//    `M3EToggleButtonGroup`；
// 4. 「播放全部」：玻璃态上提到顶栏 actions（列表行内不再重复），关掉退回
//    列表首行。

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart' show M3EToggleButtonGroup;
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kupod_musicdisk/core/glass/glass_layer.dart';
import 'package:kupod_musicdisk/core/glass/glass_localizations.dart';
import 'package:kupod_musicdisk/core/glass/glass_mode.dart';
import 'package:kupod_musicdisk/core/glass/glass_style.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/modules/user/listen_ranking_page.dart';
import 'package:kupod_musicdisk/modules/user/listen_stats_page.dart';
import 'package:kupod_musicdisk/modules/user/listen_wrapped_page.dart';
import 'package:kupod_musicdisk/modules/user/play_history_page.dart';
import 'package:kupod_musicdisk/modules/user/purchased_page.dart';
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/favorites_provider.dart';
import 'package:kupod_musicdisk/providers/kugou_provider.dart';
import 'package:kupod_musicdisk/providers/listen_stats_provider.dart';
import 'package:kupod_musicdisk/providers/local_favorites_provider.dart';
import 'package:kupod_musicdisk/providers/local_listen_stats_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/providers/tab_config_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:kupod_musicdisk/services/kugou_api/kugou_api_client.dart';
import 'package:kupod_musicdisk/widgets/glass/glass_controls.dart';
import 'package:kupod_musicdisk/widgets/glass/glass_segment_bar.dart';
import 'package:kupod_musicdisk/widgets/glass/glass_tab_bar.dart';
import 'package:kupod_musicdisk/widgets/glass/glass_top_mask.dart';
import 'package:kupod_musicdisk/widgets/song_list_item.dart';

/// 统一假网络：所有请求回最小可用包，避免真网络与真图片。
///
/// 列表项都不带封面 URL —— `CachedNetworkImage` 即使拿不到图也会先起一次
/// 请求，测试里会留 pending 定时器。
class _FakeAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    // /user/history：两条「刚刚听过」的云端记录。时间戳取当下，排行页的
    // 「最近一周」窗口才会命中它们（否则只有空态、验不到列表内衬）。
    final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final history = '{"status":1,"data":{"list":['
        '{"hash":"h1","filename":"云端曲一","timestamp":${now - 600}},'
        '{"hash":"h2","filename":"云端曲二","timestamp":${now - 1200}}'
        ']}}';
    const empty = '{"status":1,"data":{}}';
    final body = switch (options.uri.path) {
      '/user/history' => history,
      _ => empty,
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

/// 内存版 KugouProvider：只关心登录态，网络方法一律 no-op。
class _FakeKugou extends KugouProvider {
  _FakeKugou({required this.loggedIn}) : super(registerDeviceOnStart: false);

  final bool loggedIn;

  @override
  bool get isLoggedIn => loggedIn;

  @override
  Future<void> refreshUserInfo() async {}
}

/// 记录播放调用的 PlayerProvider：不真起 audio_service。
class _FakePlayer extends PlayerProvider {
  final List<List<Song>> playCalls = [];

  @override
  Future<void> playOnlinePlaylist(
    List<Song> songs,
    int startIndex, {
    String? playingSourcePlaylistId,
  }) async {
    playCalls.add(songs);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'settings_play_history_read_source': 'standard',
    });
    KugouApiClient().dio.httpClientAdapter = _FakeAdapter();
    // 初始状态是 starting，拦截器会挂 8s 就绪等待定时器；直接标记已就绪。
    KugouApiClient.markServerReady();
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
  });

  /// 玻璃件含持续动效，pumpAndSettle 会超时；有界帧泵代替。
  ///
  /// 60 帧 × 20ms = 1.2s：覆盖听歌统计页 `_StaggeredBar` 的 600ms 入场延迟
  /// 定时器，否则测试会以 "Pending timers" 失败。
  Future<void> pumpFrames(WidgetTester tester, {int frames = 60}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 把 [page] 作为二级路由 push 进去（返回键才会出现）。
  ///
  /// 视口显式定死且 DPR=1：`tester.view.padding` 是**物理像素**，DPR=3 时写 24
  /// 只得 8dp 逻辑内衬，断言会算错。状态栏 24 → 遮罩高 80。
  Future<_FakePlayer> pumpDetail(
    WidgetTester tester, {
    required Widget page,
    required bool glass,
    bool loggedIn = true,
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

    final kugou = _FakeKugou(loggedIn: loggedIn);
    final player = _FakePlayer();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => CarModeProvider()),
          ChangeNotifierProvider(create: (_) => DeviceProvider()),
          ChangeNotifierProvider<KugouProvider>.value(value: kugou),
          ChangeNotifierProvider<ListenStatsProvider>(
            create: (_) => ListenStatsProvider(),
          ),
          ChangeNotifierProvider<LocalListenStatsProvider>(
            create: (_) => LocalListenStatsProvider(),
          ),
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          // SongListItem.build 硬 select 收藏集合，harness 必须提供；
          // syncOnStart=false 防止构造期自动同步云收藏（FakeAsync 下 Timer 挂起）
          ChangeNotifierProvider<FavoritesProvider>(
            create: (_) => FavoritesProvider(syncOnStart: false),
          ),
          ChangeNotifierProvider<LocalFavoritesProvider>(
            create: (_) => LocalFavoritesProvider(),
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
    return player;
  }

  double appBarBottomOf(WidgetTester tester) =>
      tester.getRect(find.byType(AppBar)).bottom;

  /// 页面里第一条滚动列表的顶边（玻璃态应为 0：body 顶到栏下）。
  double listTopOf(WidgetTester tester) =>
      tester.getRect(find.byType(ListView).first).top;

  /// Dock 页签角标里的所有数字文案（与本地音乐页签同一套角标）。
  ///
  /// 角标是 `GlassTabBar._TabBadge`（私有类），只能按「GlassTabBar 子树里的
  /// 短数字 Text」定位：角标文案恒为纯数字，页签标签是中文，不会误命中。
  /// 注意角标与 `NavigationDock` 是**兄弟**（同挂在 GlassTabBar 的 Stack 下），
  /// 所以查找根必须是 GlassTabBar 而不是 Dock。
  List<String> badgeTextsOf(WidgetTester tester) {
    final bar = find.byType(GlassTabBar);
    if (bar.evaluate().isEmpty) return const [];
    return tester
        .widgetList<Text>(
          find.descendant(of: bar, matching: find.byType(Text)),
        )
        .map((t) => t.data ?? '')
        .where((s) => s.isNotEmpty && int.tryParse(s) != null)
        .toList();
  }

  // ==================== 播放历史 ====================

  group('播放历史页', () {
    testWidgets('玻璃开：遮罩 + body 在栏下 + 玻璃返回键 + 切换条走 Dock',
        (tester) async {
      await pumpDetail(tester, page: const PlayHistoryPage(), glass: true);

      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isTrue,
        reason: 'body 不在栏下，玻璃顶栏背后就没有内容可透出',
      );
      expect(listTopOf(tester), 0);
      // 二级页返回键必须是正圆玻璃钮
      expect(find.byType(AppBackButton), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBackButton),
          matching: find.byType(prism.LiquidGlass),
        ),
        findsOneWidget,
      );
      // 切换条在玻璃态换成 prism Dock，不再是 Material 分段控件
      expect(find.byType(GlassSegmentBar), findsOneWidget);
      expect(find.byType(prism.NavigationDock), findsOneWidget);
      expect(find.byType(M3EToggleButtonGroup), findsNothing);

      // 首块内容让出「天头 + 遮罩 overhang」，不被半透明渐隐区压住
      final gap =
          tester.getRect(find.byType(SongListItem).first).top - appBarBottomOf(tester);
      expect(gap, greaterThanOrEqualTo(0),
          reason: '首行不能压进顶栏/切换条，实测 gap=$gap');
      // 条数走页签角标（本地音乐同款），不再有占位的「共 N 条」行
      expect(find.text('共 2 条'), findsNothing);
      expect(badgeTextsOf(tester), containsAll(<String>['2']));
    });

    testWidgets('玻璃关：逐像素回落（无遮罩 / body 不在栏下 / Material 切换条）',
        (tester) async {
      await pumpDetail(tester, page: const PlayHistoryPage(), glass: false);

      expect(find.byType(GlassTopMask), findsNothing);
      expect(find.byType(AppBackButton), findsNothing);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isFalse,
      );
      // 非玻璃态列表仍在计数行之下（Column(header, Expanded(list))），
      // 只钉「没有顶到栏下」这一条即可。
      expect(listTopOf(tester), greaterThan(appBarBottomOf(tester)));
      expect(find.byType(prism.NavigationDock), findsNothing);
      expect(find.byType(M3EToggleButtonGroup), findsWidgets);
    });

    testWidgets('运行时翻转开关：两态即时互换', (tester) async {
      await pumpDetail(tester, page: const PlayHistoryPage(), glass: false);
      expect(find.byType(GlassTopMask), findsNothing);

      kLiquidGlassEnabled.value = true;
      await pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isTrue,
        reason: '页面必须订阅 kLiquidGlassEnabled，否则缓存的子树不会重跑 build',
      );

      kLiquidGlassEnabled.value = false;
      await pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsNothing);
    });
  });

  // ==================== 听歌排行 ====================

  group('听歌排行页', () {
    testWidgets('玻璃开：遮罩 + body 在栏下 + 玻璃返回键 + 切换条走 Dock',
        (tester) async {
      await pumpDetail(tester, page: const ListenRankingPage(), glass: true);

      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isTrue,
      );
      expect(listTopOf(tester), 0);
      expect(find.byType(AppBackButton), findsOneWidget);
      expect(find.byType(prism.NavigationDock), findsOneWidget);
      // 播放全部上提到顶栏右上角
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byTooltip('播放全部'),
        ),
        findsOneWidget,
      );
      expect(find.text('播放全部'), findsNothing,
          reason: '玻璃态列表行内不再渲染文字版「播放全部」');
      // 条数走页签角标（本地音乐同款），不再有占位的「共 N 首」行
      expect(find.textContaining('共 ', findRichText: true), findsNothing);
      expect(badgeTextsOf(tester), isNotEmpty,
          reason: '玻璃态页签应带计数角标');
    });

    testWidgets('玻璃开：点顶栏播放全部按第一首起播整份榜单', (tester) async {
      final player = await pumpDetail(
        tester,
        page: const ListenRankingPage(),
        glass: true,
      );

      await tester.tap(find.byTooltip('播放全部'));
      await pumpFrames(tester, frames: 3);

      expect(player.playCalls, hasLength(1));
      expect(player.playCalls.first, isNotEmpty);
    });

    testWidgets('玻璃关：逐像素回落', (tester) async {
      await pumpDetail(tester, page: const ListenRankingPage(), glass: false);

      expect(find.byType(GlassTopMask), findsNothing);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isFalse,
      );
      // 非玻璃态列表仍在计数行之下（Column(header, Expanded(list))），
      // 只钉「没有顶到栏下」这一条即可。
      expect(listTopOf(tester), greaterThan(appBarBottomOf(tester)));
      expect(find.byType(M3EToggleButtonGroup), findsWidgets);
      expect(find.text('播放全部'), findsOneWidget);
    });
  });

  // ==================== 听歌统计 ====================

  group('听歌统计页', () {
    testWidgets('玻璃开：遮罩 + body 在栏下 + 切换条浮在顶栏下方', (tester) async {
      await pumpDetail(tester, page: const ListenStatsPage(), glass: true);

      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isTrue,
      );
      expect(find.byType(AppBackButton), findsOneWidget);
      // 内容页铺满整屏（从 y=0 起），顶栏背后才有内容可被玻璃采样
      expect(tester.getRect(find.byType(SingleChildScrollView).first).top, 0);
      // 切换条是 Positioned 浮层，落在栏底之下而不是占 body 顶部。
      final switchFinder = find.byType(M3EToggleButtonGroup);
      expect(switchFinder, findsOneWidget);
      final switchRect = tester.getRect(switchFinder);
      expect(switchRect.top, greaterThanOrEqualTo(appBarBottomOf(tester)),
          reason: '浮切换条不能压在顶栏里，实测 top=${switchRect.top}');
    });

    testWidgets('玻璃关：逐像素回落', (tester) async {
      await pumpDetail(tester, page: const ListenStatsPage(), glass: false);

      expect(find.byType(GlassTopMask), findsNothing);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isFalse,
      );
    });
  });

  // ==================== 年度总结 ====================

  group('年度总结页', () {
    testWidgets('玻璃开：遮罩 + body 在栏下 + 玻璃返回键', (tester) async {
      // 未登录时的空态同样要套玻璃顶栏（本页读本地库，登录态不影响顶栏）
      await pumpDetail(
        tester,
        page: const ListenWrappedPage(),
        glass: true,
        loggedIn: false,
      );

      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isTrue,
      );
      expect(find.byType(AppBackButton), findsOneWidget);
    });

    testWidgets('玻璃关：逐像素回落', (tester) async {
      await pumpDetail(
        tester,
        page: const ListenWrappedPage(),
        glass: false,
        loggedIn: false,
      );

      expect(find.byType(GlassTopMask), findsNothing);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isFalse,
      );
      expect(find.byType(AppBackButton), findsNothing);
    });
  });

  // ==================== 已购 ====================

  group('已购页', () {
    testWidgets('玻璃开：遮罩 + body 在栏下 + 切换条走 Dock（带计数文案）',
        (tester) async {
      await pumpDetail(
        tester,
        page: const PurchasedPage(),
        glass: true,
        loggedIn: false,
      );

      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isTrue,
      );
      expect(find.byType(AppBackButton), findsOneWidget);
      expect(find.byType(GlassSegmentBar), findsOneWidget);
      expect(find.byType(prism.NavigationDock), findsOneWidget);
    });

    testWidgets('玻璃关：逐像素回落', (tester) async {
      await pumpDetail(
        tester,
        page: const PurchasedPage(),
        glass: false,
        loggedIn: false,
      );

      expect(find.byType(GlassTopMask), findsNothing);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isFalse,
      );
      expect(find.byType(M3EToggleButtonGroup), findsWidgets);
    });
  });
}
