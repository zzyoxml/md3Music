// 频道两页（频道详情 / 故事详情）的液态玻璃五件套回归钉。
//
// 这两页此前只接了 `ScrollAwareAppBar`，**漏了五件套第 1 条**
// `extendBodyBehindAppBar`：顶栏浮不起来，遮罩背后永远是空的 —— 玻璃开关对它们
// 等于半失效（用户反馈「频道详情页没做玻璃优化，缺少 alpha 遮罩」）。
//
// 钉四件事（每页各跑一遍）：
// 1. 玻璃开：有 alpha 遮罩 + body 顶到 y=0 + 首块内容落在栏底之外；
// 2. 玻璃关：无遮罩 / body 不在栏下 / 列表顶边 == 0（逐像素回落）；
// 3. 运行时翻转开关两态互换（页面自己订阅了 `kLiquidGlassEnabled`）；
// 4. 首屏内容不被浮顶栏压住（顶部内衬真的算进去了）。

import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/modules/channel/channel_detail_page.dart';
import 'package:md3music/modules/channel/channel_story_detail_page.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/playlist_collection_notifier.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:md3music/widgets/scroll_aware_app_bar.dart';

import '../../test_helpers/fake_secure_storage.dart';

/// 统一空响应：两页都只关心布局，不关心数据。
class _EmptyAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    '{}',
    200,
    headers: {Headers.contentTypeHeader: ['application/json']},
  );

  @override
  void close({bool force = false}) {}
}

const KugouYouthChannel _channel = KugouYouthChannel(
  id: '9001',
  name: '电台频道',
  coverUrl: null,
  desc: null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late PlayerProvider player;
  late CarModeProvider carMode;
  late ThemeProvider theme;
  late PlaylistCollectionNotifier collection;
  late KugouApiClient client;
  late HttpClientAdapter previousAdapter;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    installFakeSecureStorage();
    client = KugouApiClient();
    previousAdapter = client.dio.httpClientAdapter;
    client.dio.httpClientAdapter = _EmptyAdapter();
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    player = PlayerProvider();
    carMode = CarModeProvider();
    theme = ThemeProvider();
    collection = PlaylistCollectionNotifier();
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
    player.dispose();
    carMode.dispose();
    theme.dispose();
    collection.dispose();
    client.dio.httpClientAdapter = previousAdapter;
    uninstallFakeSecureStorage();
  });

  /// 玻璃件含持续动效，`pumpAndSettle` 会超时；有界帧泵代替。
  Future<void> pumpFrames(WidgetTester tester, {int frames = 40}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 把 [page] 作为二级路由 push 进去。
  ///
  /// 视口显式定死且 DPR=1：`tester.view.padding` 是**物理像素**。
  /// 状态栏 24 → 顶栏高 80。
  Future<void> pumpDetail(
    WidgetTester tester, {
    required Widget page,
    required bool glass,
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

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider<CarModeProvider>.value(value: carMode),
          ChangeNotifierProvider<DeviceProvider>(create: (_) => DeviceProvider()),
          ChangeNotifierProvider<ThemeProvider>.value(value: theme),
          ChangeNotifierProvider<PlaylistCollectionNotifier>.value(
            value: collection,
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

  double appBarBottom(WidgetTester tester) =>
      tester.getRect(find.byType(AppBar)).bottom;

  /// 页面里第一条滚动列表的顶边（玻璃态应为 0：body 顶到栏下）。
  double listTop(WidgetTester tester) =>
      tester.getRect(find.byType(ListView).first).top;

  /// 首块可见内容（页头封面 / 标题）的顶边：必须落在栏底之外。
  double firstContentTop(WidgetTester tester) {
    final lists = find.byType(ListView);
    final scope = lists.evaluate().isEmpty
        ? find.byType(Scaffold).last
        : lists.first;
    final texts = find.descendant(of: scope, matching: find.byType(Text));
    final rects = texts
        .evaluate()
        .map((e) => e.renderObject)
        .whereType<RenderBox>()
        .where((b) => b.hasSize && b.size.height > 0)
        .map((b) => b.localToGlobal(Offset.zero).dy)
        .where((y) => y.isFinite)
        .toList()
      ..sort();
    return rects.isEmpty ? -1 : rects.first;
  }

  group('频道详情页', () {
    testWidgets('玻璃开：有遮罩 + body 顶到 y=0 + 首块内容在栏底之外', (tester) async {
      await pumpDetail(
        tester,
        page: const ChannelDetailPage(channel: _channel),
        glass: true,
      );

      expect(find.byType(GlassTopMask), findsOneWidget,
          reason: '玻璃态必须有 alpha 遮罩');
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isTrue,
        reason: '五件套第 1 条：body 要顶到栏下，遮罩才有内容可透',
      );
      expect(listTop(tester), 0, reason: '列表视口应顶到 y=0');
      expect(firstContentTop(tester), greaterThanOrEqualTo(appBarBottom(tester)),
          reason: '首块内容必须落在栏底之外，不能被浮顶栏压住');
    });

    testWidgets('玻璃关：无遮罩 + body 不在栏下', (tester) async {
      await pumpDetail(
        tester,
        page: const ChannelDetailPage(channel: _channel),
        glass: false,
      );

      expect(find.byType(GlassTopMask), findsNothing);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isFalse,
      );
      expect(listTop(tester), appBarBottom(tester),
          reason: '非玻璃态列表顶边应贴着栏底，逐像素等于改造前');
    });

    testWidgets('运行时翻转开关：两态互换', (tester) async {
      await pumpDetail(
        tester,
        page: const ChannelDetailPage(channel: _channel),
        glass: false,
      );
      expect(find.byType(GlassTopMask), findsNothing);

      kLiquidGlassEnabled.value = true;
      await pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsOneWidget,
          reason: '页面必须自己订阅 kLiquidGlassEnabled，否则缓存的子树不重建');

      kLiquidGlassEnabled.value = false;
      await pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsNothing);
    });
  });

  group('频道故事详情页', () {
    const storyPage = ChannelStoryDetailPage(
      channelId: '9001',
      fileId: '8801',
      title: '故事标题',
    );

    testWidgets('玻璃开：有遮罩 + body 顶到 y=0', (tester) async {
      await pumpDetail(
        tester,
        page: storyPage,
        glass: true,
      );

      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isTrue,
      );
      expect(listTop(tester), 0);
      expect(firstContentTop(tester), greaterThanOrEqualTo(appBarBottom(tester)));
    });

    testWidgets('玻璃关：无遮罩 + body 不在栏下', (tester) async {
      await pumpDetail(
        tester,
        page: storyPage,
        glass: false,
      );

      expect(find.byType(GlassTopMask), findsNothing);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isFalse,
      );
      expect(listTop(tester), appBarBottom(tester));
    });
  });
}
