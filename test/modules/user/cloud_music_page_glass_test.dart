// 云盘音乐页：容量卡布局 + 百分比文案 + 播放全部方形按钮 + 液态玻璃适配。
//
// 钉四件事：
// 1. 环形中心的百分比是「37%」而不是「% 37」（2026-12-01 报障）；
// 2. 「播放全部」是容量卡右侧的**正方形**按钮，列表行内不再有文字版入口；
// 3. 歌曲数与「剩余 …」同一行，且在其右侧；
// 4. 玻璃开：有遮罩 + body 顶到 y=0 + 容量卡让出浮顶栏 + 玻璃返回键；
//    玻璃关：无遮罩、body 不在栏下。

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/modules/user/cloud_capacity_card.dart';
import 'package:md3music/modules/user/cloud_music_page.dart';
import 'package:md3music/providers/cloud_upload_provider.dart';
import 'package:md3music/providers/favorites_provider.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/providers/library_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_endpoints.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:md3music/widgets/m3e_floating_toolbar.dart';
import 'package:md3music/widgets/song_list_item.dart';

import '../../test_helpers/fake_secure_storage.dart';

/// 云盘列表假网络：两条歌曲 + 权威容量字段。
///
/// 不带封面 URL —— `CachedNetworkImage` 即使拿不到图也会先起请求，测试里会
/// 留 pending 定时器。
class _CloudAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    // 已用 3GB / 额度 10GB → 环形中心 30%
    const cloud = '{"status":1,"data":{"list":['
        '{"hash":"c1","filename":"云盘曲一","filesize":1073741824},'
        '{"hash":"c2","filename":"云盘曲二","filesize":1073741824}'
        '],"used_size":3221225472,"max_size":10737418240,"list_count":2}}';
    const empty = '{"status":1,"data":{}}';
    final body = switch (options.uri.path) {
      KugouEndpoints.userCloud => cloud,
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

/// 记录播放调用的 PlayerProvider：不真起 audio_service。
class _FakePlayer extends PlayerProvider {
  final List<List<dynamic>> playCalls = [];

  @override
  Future<void> playCloudPlaylist(
    List<dynamic> songs,
    int startIndex, {
    String? playingSourcePlaylistId,
  }) async {
    playCalls.add(songs);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    final client = KugouApiClient();
    client.dio.httpClientAdapter = _CloudAdapter();
    // 必须先标记 starting 再 ready 配对：只调 markServerReady 不会解除拦截器
    // 的 8s 就绪等待定时器，云盘请求会挂着不放（测试以 Pending timers 失败）。
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    // 云盘页未登录会直接走「请先登录」空态，验不到容量卡与列表：
    // 先注入登录 cookie（`isLoggedIn` 由它决定）。
    await client.clearCookies();
    await client.setLoginCookies('token-abc', '10086');
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
    uninstallFakeSecureStorage();
  });

  /// 玻璃件含持续动效，pumpAndSettle 会超时；有界帧泵代替。
  Future<void> pumpFrames(WidgetTester tester, {int frames = 60}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 把 [page] 作为二级路由 push 进去（返回键才会出现）。
  Future<_FakePlayer> pumpDetail(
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

    final player = _FakePlayer();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>(
            create: (_) => KugouProvider(registerDeviceOnStart: false),
          ),
          ChangeNotifierProvider<CloudUploadProvider>(
            create: (_) => CloudUploadProvider(),
          ),
          ChangeNotifierProvider<LibraryProvider>(
            create: (_) => LibraryProvider(),
          ),
          // 云盘页不通过 Provider 读 SongMatchProvider（用的是静态 instance），
          // 故这里**不注册**它：实例为 null 时 `onCloudListLoaded` 是空操作，
          // 否则列表就绪会触发自动匹配、留下 5s 的落盘定时器（Pending timers）。
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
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

  // ==================== 容量卡：百分比文案 ====================

  group('容量卡', () {
    /// 单独挂载容量卡（不依赖云盘页的网络与 Provider）。
    Future<void> pumpCard(
      WidgetTester tester, {
      required int usedBytes,
      int? quotaBytes,
      int? songCount,
      VoidCallback? onPlayAll,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: CloudCapacityCard(
                usedBytes: usedBytes,
                quotaBytes: quotaBytes,
                songCount: songCount,
                onPlayAll: onPlayAll,
              ),
            ),
          ),
        ),
      );
      // 环形是 600ms 的一次性入场动画，pump 到收敛再断言终值。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
    }

    testWidgets('百分比是「30%」而不是「% 30」', (tester) async {
      await pumpCard(
        tester,
        usedBytes: 3 * 1024 * 1024 * 1024,
        quotaBytes: 10 * 1024 * 1024 * 1024,
      );

      // 终值文案必须符合「数字在前、% 在后」
      expect(find.text('30%'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^%')), findsNothing,
          reason: '百分比符号不能出现在数字前面（原缺陷「% 数字」）');
      // 环形内的文字不含中文单位，纯数字 + %
      final ringText = tester.widget<Text>(find.text('30%')).data!;
      expect(RegExp(r'^\d+%$').hasMatch(ringText), isTrue);
    });

    testWidgets('额度未知时环形显示「已用」，不显示任何 %', (tester) async {
      await pumpCard(tester, usedBytes: 1234, songCount: 2);

      expect(find.text('已用'), findsOneWidget);
      expect(find.textContaining('%'), findsNothing);
    });

    testWidgets('播放全部按钮是正方形（宽高相等且 48）', (tester) async {
      await pumpCard(
        tester,
        usedBytes: 1024,
        quotaBytes: 4096,
        songCount: 2,
        onPlayAll: () {},
      );

      final button = find.byTooltip('播放全部');
      expect(button, findsOneWidget);
      final Size size = tester.getSize(button.first);
      expect(size.width, size.height,
          reason: '播放全部按钮必须是正方形，实测 ${size.width}×${size.height}');
      expect(size.width, 48);
      // 正方形按钮的载体是 m3e_core 的实心按钮（与私人 FM 主钮同族）。
      // M3EFilledButton 继承 M3EButton，用 byType 会漏（子类不等于父类）。
      expect(
        find.ancestor(
          of: button,
          matching: find.byWidgetPredicate((w) => w is M3EFilledButton),
        ),
        findsOneWidget,
      );
    });

    testWidgets('onPlayAll 为 null 时不渲染按钮', (tester) async {
      await pumpCard(tester, usedBytes: 1024, quotaBytes: 4096, songCount: 2);
      expect(find.byTooltip('播放全部'), findsNothing);
    });

    testWidgets('歌曲数与「剩余 …」同一行且在其右侧', (tester) async {
      await pumpCard(
        tester,
        usedBytes: 3 * 1024 * 1024 * 1024,
        quotaBytes: 10 * 1024 * 1024 * 1024,
        songCount: 7,
      );

      final remain = find.textContaining('剩余 ');
      final count = find.text('共 7 首');
      expect(remain, findsOneWidget);
      expect(count, findsOneWidget);

      final Rect remainRect = tester.getRect(remain);
      final Rect countRect = tester.getRect(count);
      expect((countRect.center.dy - remainRect.center.dy).abs(), lessThan(4),
          reason: '两者应在同一行（垂直中心差 ${(countRect.center.dy - remainRect.center.dy).abs()}）');
      expect(countRect.left, greaterThan(remainRect.right),
          reason: '歌曲数必须在剩余空间右侧');
    });

    testWidgets('容量卡与搜索胶囊之间留有空隙（不贴死）', (tester) async {
      kLiquidGlassEnabled.value = true;
      addTearDown(() => kLiquidGlassEnabled.value = false);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [GlassUiLocalizations.delegate],
          builder: (context, child) => GlassLayer(
            enabled: true,
            tier: GlassTier.standard,
            child: child!,
          ),
          home: Scaffold(
            body: Center(
              child: CloudCapacityCard(
                usedBytes: 3 * 1024 * 1024 * 1024,
                quotaBytes: 10 * 1024 * 1024 * 1024,
                songCount: 7,
                onPlayAll: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));

      // 玻璃面板的视觉边界（LiquidGlass 盒）与卡片自身盒子的高度差 = 上下留白。
      // 下端必须有值：它与下面的搜索胶囊是两个独立面板，贴死会读成一块
      // （真机反馈「两个挨得太近，中间没有空隙」）。
      final Rect cardRect = tester.getRect(find.byType(CloudCapacityCard));
      final Rect glassRect = tester.getRect(
        find.descendant(
          of: find.byType(CloudCapacityCard),
          matching: find.byType(prism.LiquidGlass),
        ).first,
      );
      final double bottomGap = cardRect.bottom - glassRect.bottom;
      expect(bottomGap, greaterThanOrEqualTo(8),
          reason: '容量卡底部需要留出与搜索胶囊之间的空隙，实测 $bottomGap');
    });

    testWidgets('非玻璃：卡片是实色 Material，按钮是 M3E 实心按钮',
        (tester) async {
      await pumpCard(
        tester,
        usedBytes: 1024,
        quotaBytes: 4096,
        songCount: 2,
        onPlayAll: () {},
      );

      expect(find.byType(prism.LiquidGlass), findsNothing,
          reason: '玻璃关时不应有任何 prism 玻璃面板');
      // tooltip 在 M3EFilledButton 内部，故按钮是 tooltip 的**祖先**。
      expect(
        find.ancestor(
          of: find.byTooltip('播放全部'),
          matching: find.byType(M3EFilledButton),
        ),
        findsOneWidget,
      );
      // 卡片底色来自 Material 而非玻璃
      final material = tester.widget<Material>(
        find.ancestor(
          of: find.text('云盘容量'),
          matching: find.byType(Material),
        ).last,
      );
      expect(material.color, isNotNull);
    });

    testWidgets('玻璃开：卡片换成 prism 玻璃面板，按钮也是玻璃', (tester) async {
      kLiquidGlassEnabled.value = true;
      addTearDown(() => kLiquidGlassEnabled.value = false);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [GlassUiLocalizations.delegate],
          builder: (context, child) => GlassLayer(
            enabled: true,
            tier: GlassTier.standard,
            child: child!,
          ),
          home: Scaffold(
            body: Center(
              child: CloudCapacityCard(
                usedBytes: 3 * 1024 * 1024 * 1024,
                quotaBytes: 10 * 1024 * 1024 * 1024,
                songCount: 7,
                onPlayAll: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));

      // 卡片本体 + 按钮各一层玻璃：整卡一块、按钮一块
      expect(find.byType(prism.LiquidGlass), findsNWidgets(2),
          reason: '容量卡与播放按钮都应换成玻璃面板');
      expect(
        find.descendant(
          of: find.byTooltip('播放全部'),
          matching: find.byType(prism.LiquidGlass),
        ),
        findsOneWidget,
        reason: '播放按钮必须是玻璃方钮',
      );
      // 玻璃态按钮仍是 48×48 正方形
      final Size size = tester.getSize(find.byTooltip('播放全部'));
      expect(size.width, 48);
      expect(size.width, size.height);
      // 不再有实心 M3E 按钮
      expect(find.byType(M3EFilledButton), findsNothing);
      // 百分比文案照旧正确
      expect(find.text('30%'), findsOneWidget);
    });
  });

  // ==================== 云盘页：玻璃适配 ====================

  group('云盘音乐页', () {
    testWidgets('玻璃开：遮罩 + body 在栏下 + 玻璃返回键 + 容量卡让出顶栏',
        (tester) async {
      await pumpDetail(tester, page: const CloudMusicPage(), glass: true);

      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isTrue,
        reason: 'body 不在栏下，玻璃顶栏背后就没有内容可透出',
      );
      // 返回键是正圆玻璃钮
      expect(find.byType(AppBackButton), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBackButton),
          matching: find.byType(prism.LiquidGlass),
        ),
        findsOneWidget,
      );
      // 容量卡完整落在顶栏之下，不被浮顶栏压住
      final card = find.byType(CloudCapacityCard);
      expect(card, findsOneWidget);
      expect(tester.getRect(card).top, greaterThanOrEqualTo(appBarBottomOf(tester)),
          reason: '容量卡被浮顶栏压住了（顶部内衬没垫出来）');
      // 播放全部只存在于容量卡里，列表行内不再有文字版入口
      expect(find.byTooltip('播放全部'), findsOneWidget);
      expect(find.text('播放全部'), findsNothing);
      // 百分比不是「% 数字」
      expect(find.textContaining(RegExp(r'^%')), findsNothing);
      // 搜索框也必须换玻璃胶囊（漏它时页面里就只剩一块实色输入框）
      expect(
        find.ancestor(
          of: find.byType(TextField),
          matching: find.byType(prism.LiquidGlass),
        ),
        findsWidgets,
        reason: '玻璃态搜索框应外套 LiquidGlass 胶囊（与搜索页同款）',
      );

      // 头部必须是**浮层**：列表铺满整个 body（viewport 顶在 y=0），滚动的
      // 内容才能从容量卡 / 搜索胶囊背后经过。若头部改回「占位」结构，列表会
      // 从头部下方才开始、玻璃背后永远是空的（真机反馈「底下无法透过内容」）。
      final listTop = tester.getRect(find.byType(ListView)).top;
      expect(listTop, 0,
          reason: '玻璃态列表视口必须铺到 y=0，头部应是浮层而非占位（实测 $listTop）');

      // 列表首行必须紧接**整个浮层头部**（含搜索框）的底边，而不是再空一份
      // 内衬出来。`_headerMeasure` 只量头部内容（不含顶部内衬），列表 padding
      // 是「内衬 + 头部高度」两段相加 —— 若把内衬也量进头部就会翻倍，中部空出
      // 一大条（真机反馈「中部依旧有空白区域」）。
      final headerBottom = tester
          .getRect(find.byType(TextField))
          .bottom;
      final firstSongTop = tester.getRect(find.byType(SongListItem).first).top;
      final gapToFirstSong = firstSongTop - headerBottom;
      expect(gapToFirstSong, lessThan(24),
          reason: '首行应紧接头部底边，不该再多空一份内衬（实测间隙 $gapToFirstSong）');

      // 顶部同理：容量卡顶边到栏底的间隙只应是一份 overhang（20dp 内），
      // 不是两倍内衬（那样会到 60dp 以上）。
      final cardTop = tester.getRect(find.byType(CloudCapacityCard)).top;
      final gapFromBar = cardTop - appBarBottomOf(tester);
      expect(gapFromBar, lessThan(32),
          reason: '容量卡与栏底之间只该留一份遮罩 overhang，实测间隙 $gapFromBar');
    });

    testWidgets('玻璃开：点容量卡播放全部按第一首起播整份云盘列表',
        (tester) async {
      final player = await pumpDetail(
        tester,
        page: const CloudMusicPage(),
        glass: true,
      );

      await tester.tap(find.byTooltip('播放全部'));
      await pumpFrames(tester, frames: 3);

      expect(player.playCalls, hasLength(1));
      expect(player.playCalls.first, isNotEmpty);
    });

    testWidgets('玻璃关：逐像素回落（无遮罩 / body 不在栏下 / 无玻璃返回键）',
        (tester) async {
      await pumpDetail(tester, page: const CloudMusicPage(), glass: false);

      expect(find.byType(GlassTopMask), findsNothing);
      expect(find.byType(AppBackButton), findsNothing);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isFalse,
      );
      // 非玻璃态不垫顶部内衬：容量卡仍从栏底开始
      expect(find.byType(CloudCapacityCard), findsOneWidget);
      expect(find.byTooltip('播放全部'), findsOneWidget);
      // 非玻璃态：搜索框与容量卡都不套玻璃
      expect(find.byType(prism.LiquidGlass), findsNothing);
    });

    testWidgets('多选态（液态玻璃）：底部 Vibrant 悬浮工具栏 + chrome 让位', (tester) async {
      addTearDown(() {
        kPrimaryChromeSuppressed.value = false;
        kLiquidGlassEnabled.value = false;
      });
      await pumpDetail(tester, page: const CloudMusicPage(), glass: true);
      // 进入多选：顶栏动作收起，底部浮出玻璃胶囊工具栏。
      await tester.tap(find.byTooltip('多选删除'));
      await pumpFrames(tester, frames: 30);
      expect(kPrimaryChromeSuppressed.value, isTrue);
      expect(find.byType(M3EFloatingToolbar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(M3EFloatingToolbar),
          matching: find.byType(prism.LiquidGlass),
        ),
        findsWidgets,
        reason: '液态玻璃档悬浮工具栏应走 prism 玻璃胶囊与玻璃圆钮',
      );
      expect(find.text('已选 0 首'), findsOneWidget);
      expect(find.byKey(const ValueKey('cloud-select-all')), findsOneWidget);
      expect(find.byKey(const ValueKey('cloud-select-delete')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('cloud-select-all')));
      await pumpFrames(tester, frames: 20);
      expect(find.text('已选 2 首'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('cloud-select-exit')));
      await pumpFrames(tester, frames: 30);
      expect(find.byType(M3EFloatingToolbar), findsNothing);
      expect(kPrimaryChromeSuppressed.value, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('运行时翻转开关：两态即时互换', (tester) async {
      await pumpDetail(tester, page: const CloudMusicPage(), glass: false);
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
}
