// 编辑精选详情页（IpDetailPage）液态玻璃适配回归钉。
//
// 被测缺陷：「打开液态玻璃 → 编辑精选卡片 → 详情页，顶部 5 个页签透不出
// 背后内容」。根因不是 prism 采样失效，而是本页**只换了页签组件、没做浮顶栏
// 改造**：body 不在栏下（没有 extendBodyBehindAppBar）、栏体还是不透明
// Material、没有 alpha 渐变遮罩、列表也没让出页签高度，玻璃页签背后永远是
// 一片纯色背景。
//
// 钉六件事：
// 1. 玻璃开 → 栏体透明 + scrolledUnderElevation/surfaceTint 关掉 + 遮罩只到工具栏；
// 2. 玻璃开 → body 顶到 y=0（内容能滚到页签背后被采样）；
// 3. 玻璃开 → 首屏首项正好落在「状态栏 + 工具栏 + 页签条」下方，不被压住；
// 4. 玻璃开 → 切到「专辑」页签后网格仍有同一份顶内衬；
// 5. 玻璃关 → 逐像素回落（无遮罩/无 Dock/body 不在栏下/仍是 Material TabBar）；
// 6. 运行时翻转开关 → 两态即时互换（缺 ListenableBuilder 时此条必失败）。
//
// 宿主与 app.dart 同构：GlassLayer + GlassUiLocalizations.delegate + Provider 全集；
// 页面经 push 进入（canPop 为真），玻璃返回键才会渲染。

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
import 'package:md3music/modules/ip/ip_detail_page.dart';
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
import 'package:md3music/widgets/glass/glass_tab_bar.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:md3music/widgets/pinchable_grid_view.dart';
import 'package:md3music/widgets/song_list_item.dart';

/// 统一假网络：按路径回最小可用包，避免真请求与真图片。
///
/// 三个列表都给**不带封面**的数据：`CachedNetworkImage` 即使拿不到图也会先
/// 起一次请求，测试里会留 pending 定时器。
class _FakeAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    // `/ip?id=x&type=albums` 之类靠 query 区分，路径本身都是 `/ip`。
    final type = options.queryParameters['type']?.toString();
    final body = switch (options.path) {
      // 音乐 tab：base + audio_info 拍平后即可解析出 KugouSongDetail
      '/ip' when type == 'albums' => '{"data":{"list":['
          '{"base":{"album_id":"al1","album_name":"专辑甲"}},'
          '{"base":{"album_id":"al2","album_name":"专辑乙"}}'
          ']}}',
      '/ip' when type == 'videos' => '{"data":{"list":['
          '{"base":{"mv_name":"视频甲","duration":180,"album_audio_id":"v1"}}'
          ']}}',
      '/ip' when type == 'author_list' => '{"data":{"list":['
          '{"base":{"author_id":"s1","author_name":"歌手甲"}},'
          '{"base":{"author_id":"s2","author_name":"歌手乙"}}'
          ']}}',
      '/ip' => '{"data":{"list":['
          '{"base":{"songname":"歌曲甲","author_name":"歌手甲",'
          '"album_audio_id":"a1"},"audio_info":{"hash":"h1"}},'
          '{"base":{"songname":"歌曲乙","author_name":"歌手乙",'
          '"album_audio_id":"a2"},"audio_info":{"hash":"h2"}}'
          ']}}',
      // 歌单 tab：只要 id/name 有值就会被保留
      '/ip/playlist' => '{"data":{"list":[{"global_collection_id":"g1",'
          '"specialid":"g1","name":"歌单甲","song_count":3}]}}',
      // 专区简介：空 data → 不渲染头部，排除首屏内衬干扰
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

  /// 把 IpDetailPage 作为二级路由 push 进去（返回键才会出现）。
  Future<void> pumpDetail(WidgetTester tester, {required bool glass}) async {
    kLiquidGlassEnabled.value = glass;
    // 显式定死视口与 DPR：`tester.view.padding` 是**物理像素**，默认 DPR=3 时
    // 写 24 只得到 8dp 逻辑内衬，断言会算错。这里 DPR=1、竖屏 400x800、
    // 状态栏 24 → 遮罩高 80，页签条底边 = 24 + 56 + 70。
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

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>(
            create: (_) => KugouProvider(registerDeviceOnStart: false),
          ),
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
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          const IpDetailPage(ipId: 'ip1', title: '专题甲'),
                    ),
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

  /// AppBar 底边 = 状态栏 + 工具栏 + 页签槽位（玻璃态 70 / 非玻璃态 48）。
  double appBarBottomOf(WidgetTester tester) =>
      tester.getRect(find.byType(AppBar)).bottom;

  group('玻璃开', () {
    testWidgets('栏体透明 + 遮罩只到工具栏 + 换 Dock', (tester) async {
      await pumpDetail(tester, glass: true);

      expect(find.byType(GlassTabBar), findsOneWidget);
      expect(find.byType(prism.NavigationDock), findsOneWidget);
      // 玻璃态页签走 Dock，Material TabBar 不再建树
      expect(find.byType(TabBar), findsNothing);

      // 遮罩只覆盖「状态栏 + 工具栏」，不能盖住页签区（否则页签被糊住）
      final mask = tester.widget<GlassTopMask>(find.byType(GlassTopMask));
      expect(mask.height, 24 + kToolbarHeight);

      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.backgroundColor, Colors.transparent,
          reason: '玻璃态栏体必须透明，否则页签背后的内容被不透明 Material 挡住');
      expect(appBar.scrolledUnderElevation, 0,
          reason: 'M3 滚动着色会让栏体越滚越不透明，玻璃态必须关掉');
      expect(appBar.surfaceTintColor, Colors.transparent);
      expect(appBar.flexibleSpace, isNotNull);
    });

    testWidgets('body 顶到 y=0，内容能滚到页签背后', (tester) async {
      await pumpDetail(tester, glass: true);

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      expect(scaffold.extendBodyBehindAppBar, isTrue,
          reason: 'body 不延伸到栏下，页签背后就永远是纯色底，玻璃采不到内容');

      // 列表视口从屏幕顶开始（内衬画在滚动内容里，不是外部占位）
      expect(tester.getRect(find.byType(ListView).first).top, 0);
    });

    testWidgets('首屏首项落在页签条下方，不被压住', (tester) async {
      await pumpDetail(tester, glass: true);

      final appBarBottom = appBarBottomOf(tester);
      // 玻璃态页签槽位 = GlassTabBar.glassHeight(70)
      expect(appBarBottom, 24 + kToolbarHeight + GlassTabBar.glassHeight);

      final songs = find.byType(SongListItem);
      expect(songs, findsWidgets);
      final firstRowTop = tester.getRect(songs.first).top;
      // 首项顶 = 列表 padding.top = 状态栏 + 工具栏 + 页签条，正好贴栏底
      expect(firstRowTop, appBarBottom);
    });

    testWidgets('切到「专辑」页签后网格带同一份顶内衬', (tester) async {
      await pumpDetail(tester, glass: true);

      await tester.tap(find.text('专辑'));
      await pumpFrames(tester);

      final grid = tester.widget<PinchableGridView>(
        find.byType(PinchableGridView),
      );
      final appBarBottom = appBarBottomOf(tester);
      expect(grid.padding.top, appBarBottom + 12,
          reason: '网格顶部内衬 = 顶栏总高 + 原有 12dp 留白，内容才能滚到页签背后');
    });
  });

  group('玻璃关', () {
    testWidgets('回落 Material TabBar：无遮罩 / 无 Dock / body 不在栏下', (tester) async {
      await pumpDetail(tester, glass: false);

      expect(find.byType(GlassTopMask), findsNothing);
      expect(find.byType(prism.NavigationDock), findsNothing);
      expect(find.byType(prism.LiquidGlass), findsNothing);
      expect(find.byType(TabBar), findsOneWidget);

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      expect(scaffold.extendBodyBehindAppBar, isFalse);

      // body 从 AppBar 底边开始（非玻璃态 TabBar 高 48）
      final appBarBottom = appBarBottomOf(tester);
      expect(tester.getRect(find.byType(ListView).first).top, appBarBottom);

      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.backgroundColor, isNull,
          reason: '非玻璃态沿用主题栏体，不显式改色');
      expect(appBar.flexibleSpace, isNull);
    });
  });

  testWidgets('运行时翻转开关：两态结构即时互换', (tester) async {
    await pumpDetail(tester, glass: false);
    expect(find.byType(GlassTopMask), findsNothing);

    kLiquidGlassEnabled.value = true;
    await pumpFrames(tester);
    expect(find.byType(GlassTopMask), findsOneWidget);
    expect(find.byType(prism.NavigationDock), findsOneWidget);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
      isTrue,
      reason: '页面必须订阅 kLiquidGlassEnabled，否则缓存的子树不会重跑 build',
    );

    kLiquidGlassEnabled.value = false;
    await pumpFrames(tester);
    expect(find.byType(GlassTopMask), findsNothing);
    expect(find.byType(TabBar), findsOneWidget);
  });
}
