// 「我的收藏」页页签的液态玻璃浮层回归钉。
//
// **背景**（2026-12-02 用户反馈）：「我的收藏页面和本地音乐顶部页签底下无法透过
// 内容」。根因是页签为了「随滚动收起」被从 `AppBar.bottom` 搬进了 body 的
// `Column` 里**占位** —— 列表只能从页签下方才开始，页签胶囊背后永远是空白页面
// 底，玻璃读起来就是一块实色（与云盘页 / 设置页同一条教训，见
// docs/agents/glass-pages.md §5.2）。
//
// 钉四件事：
// 1. 玻璃开：页签/离线横幅是浮层头部，列表视口顶在 y=0（页签背后有内容经过），
//    且首个歌单行不被浮层压住；
// 2. 玻璃关：无浮层、无遮罩，回落「占位头部 + 列表」；
// 3. 运行时翻转：两态同帧互换（页面必须订阅 kLiquidGlassEnabled）；
// 4. 上滑收起页签后，让位随实测头部高度收缩，首行仍不被压住。

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/core/layout/bottom_chrome_frost.dart';
import 'package:md3music/modules/user/favorites_page.dart';
import 'package:md3music/providers/playlist_collection_notifier.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/widgets/glass/glass_tab_bar.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:md3music/widgets/glass/top_bar_frost.dart';
import 'package:md3music/widgets/glass_floating_header.dart';

import '../../test_helpers/fake_secure_storage.dart';

/// 两个自建歌单的假网络：够渲染出「我创建的歌单」分组与两行歌单。
class _FavoritesAdapter implements HttpClientAdapter {
  _FavoritesAdapter({this.playlistCount = 2});

  /// 歌单条数。收起页签那条用例需要列表**真的能滚**（内容超过一屏），
  /// 否则 drag 只会 overscroll、`pixels` 恒 0，滞回判定永远不会触发。
  final int playlistCount;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    if (path == '/user/playlist') {
      return _json({
        'status': 1,
        'data': {
          'total_ver': 9,
          'info': [
            for (var i = 0; i < playlistCount; i++)
              {
                'listid': '${10 + i}',
                'specialid': '${10 + i}',
                // 两行拿到同一个 key 时 M3E 会当成无变化静默丢弃，必须唯一。
                'global_collection_id': 'gid_${10 + i}',
                'name': i == 0 ? '歌单一' : (i == 1 ? '歌单二' : '歌单${i + 1}'),
                'list_create_userid': '10086',
                'type': 0,
                'source': 0,
                'songcount': 2,
              },
          ],
        },
      });
    }
    return _json(const {'status': 1, 'data': {}});
  }

  ResponseBody _json(Map<String, dynamic> obj) => ResponseBody.fromString(
        jsonEncode(obj),
        200,
        headers: const {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpClientAdapter previousAdapter;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    final client = KugouApiClient();
    previousAdapter = client.dio.httpClientAdapter;
    client.dio.httpClientAdapter = _FavoritesAdapter();
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
  });

  tearDown(() {
    KugouApiClient().dio.httpClientAdapter = previousAdapter;
    uninstallFakeSecureStorage();
    kLiquidGlassEnabled.value = false;
    kBottomChromeBlurEnabled.value = false;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
  });

  /// 玻璃件含持续动效，pumpAndSettle 会超时；有界帧泵代替。
  Future<void> pumpFrames(WidgetTester tester, {int frames = 30}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    required bool glass,
    bool frost = false,
    int playlistCount = 2,
  }) async {
    kLiquidGlassEnabled.value = glass;
    kBottomChromeBlurEnabled.value = frost;
    KugouApiClient().dio.httpClientAdapter = _FavoritesAdapter(
      playlistCount: playlistCount,
    );
    // 视口显式定死且 DPR=1：tester.view.padding 是**物理像素**。
    // 状态栏 24 → 玻璃态内衬 = 24 + 56 = 80。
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

    final notifier = PlaylistCollectionNotifier();
    final tabConfig = TabConfigProvider();
    final player = PlayerProvider();
    addTearDown(() {
      notifier.dispose();
      tabConfig.dispose();
      player.dispose();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<PlaylistCollectionNotifier>.value(
            value: notifier,
          ),
          ChangeNotifierProvider<TabConfigProvider>.value(value: tabConfig),
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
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
          home: BottomChromeFrostScope(
            active: frost,
            child: const Scaffold(body: FavoritesPage()),
          ),
        ),
      ),
    );
    await pumpFrames(tester);
  }

  double appBarBottomOf(WidgetTester tester) =>
      tester.getRect(find.byType(AppBar)).bottom;

  /// 页签条底缘（玻璃态是 prism Dock 的裁剪槽位）。
  double tabStripBottomOf(WidgetTester tester) =>
      tester.getRect(find.byType(GlassTabBar)).bottom;

  /// 首个歌单行（分组标题下方的第一条歌单）的顶边。
  double firstPlaylistRowTopOf(WidgetTester tester) =>
      tester.getRect(find.text('歌单一')).top;

  testWidgets('玻璃开：页签是浮层，列表顶到 y=0 从它背后滚过', (tester) async {
    await pumpPage(tester, glass: true);

    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
      isTrue,
      reason: 'body 不在栏下，玻璃顶栏背后就没有内容可透出',
    );
    expect(find.byType(GlassTopMask), findsOneWidget);
    expect(
      find.byType(GlassFloatingHeader),
      findsOneWidget,
      reason: '页签在 Column 里占位时，胶囊背后永远是空白页面底',
    );
    // 页签走 prism Dock（玻璃态的正确形态）
    expect(find.byType(prism.NavigationDock), findsOneWidget);

    // 列表视口必须铺满整个 body：页签背后才有内容经过。
    final listTop = tester.getRect(find.byType(ListView).first).top;
    expect(listTop, 0, reason: '页签若是占位结构，列表会从它下方开始（实测 $listTop）');

    // 首个歌单行必须让出页签的真实高度（浮层可能盖住它，但不能压住它）。
    final double stripBottom = tabStripBottomOf(tester);
    final double firstRow = firstPlaylistRowTopOf(tester);
    expect(
      firstRow,
      greaterThanOrEqualTo(stripBottom),
      reason: '首个歌单行被页签压住了：行顶 $firstRow < 页签底 $stripBottom',
    );
    // 页签本身也要让出浮顶栏（状态栏 24 + 工具栏 56 = 80）。
    expect(
      tester.getRect(find.byType(GlassTabBar)).top,
      greaterThanOrEqualTo(appBarBottomOf(tester)),
      reason: '页签被顶进顶栏，内衬少算了状态栏高度',
    );
  });

  testWidgets('玻璃关：逐像素回落（无浮层 / 无遮罩 / body 不在栏下）', (tester) async {
    await pumpPage(tester, glass: false);

    expect(find.byType(GlassTopMask), findsNothing);
    expect(find.byType(GlassFloatingHeader), findsNothing);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
      isFalse,
    );
    // 非玻璃态仍是「占位页签 + 列表」，列表不在 y=0。
    expect(
      tester.getRect(find.byType(ListView).first).top,
      greaterThan(appBarBottomOf(tester)),
    );
    expect(find.byType(prism.NavigationDock), findsNothing);
    // 内容照常渲染
    expect(find.text('歌单一'), findsOneWidget);
  });

  testWidgets('运行时翻转开关：两态即时互换', (tester) async {
    await pumpPage(tester, glass: false);
    expect(find.byType(GlassFloatingHeader), findsNothing);

    kLiquidGlassEnabled.value = true;
    await pumpFrames(tester);
    expect(
      find.byType(GlassFloatingHeader),
      findsOneWidget,
      reason: '页面必须订阅 kLiquidGlassEnabled，否则缓存的子树不会重跑 build',
    );
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
      isTrue,
    );
    expect(tester.getRect(find.byType(ListView).first).top, 0);

    kLiquidGlassEnabled.value = false;
    await pumpFrames(tester);
    expect(find.byType(GlassFloatingHeader), findsNothing);
  });

  testWidgets('毛玻璃开：页签条进顶栏共享模糊底，列表仍在栏下滚动', (tester) async {
    await pumpPage(tester, glass: false, frost: true);

    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
      isTrue,
    );
    expect(find.byType(TopBarFrostLayer), findsOneWidget);
    // 页签条不再是浮在列表上的独立透明层，而是坐在顶栏（含模糊背景层）里。
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(GlassTabBar),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(BackdropFilter),
      ),
      findsWidgets,
      reason: '顶栏与页签条必须由 TopBarFrostLayer 的模糊底托住，不能透明裸浮',
    );
    final Rect appBarRect = tester.getRect(find.byType(AppBar));
    final Rect tabRect = tester.getRect(find.byType(TabBar));
    expect(
      appBarRect.height,
      greaterThanOrEqualTo(24 + kToolbarHeight + 52),
      reason: '顶栏高度要含状态栏 + 工具栏 + 页签条',
    );
    expect(tabRect.bottom, lessThanOrEqualTo(appBarRect.bottom + 0.5));
    expect(
      firstPlaylistRowTopOf(tester),
      greaterThanOrEqualTo(appBarRect.bottom - 0.5),
      reason: '首个歌单行不能被顶栏压住',
    );
    expect(tester.getRect(find.byType(ListView).first).top, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('上滑收起页签后让位收缩，回顶后页签与首行位置恢复', (tester) async {
    // 20 个歌单 → 列表远超一屏，drag 才能真的推起 scroll offset。
    await pumpPage(tester, glass: true, playlistCount: 20);
    final double expandedRowTop = firstPlaylistRowTopOf(tester);

    // 上滑 220dp（> 120 的收起阈值），触发 _tabsCollapsed。
    await tester.drag(find.byType(ListView).first, const Offset(0, -220));
    await pumpFrames(tester, frames: 40);

    // 收起态页签整块移出树（AnimatedSize 收缩完成后子节点是 SizedBox）。
    expect(
      find.byType(GlassTabBar),
      findsNothing,
      reason: '上滑超过阈值后页签应完全收起',
    );
    // 让位随实测头部收缩：列表视口仍铺在 y=0（不因头部消失而重新占位）。
    expect(
      tester.getRect(find.byType(ListView).first).top,
      0,
      reason: '页签收起后浮层结构不变，列表视口必须仍在 y=0',
    );

    // 滚回顶部（< 20 的展开阈值）→ 页签回来，首行位置恢复到展开态原值。
    await tester.drag(find.byType(ListView).first, const Offset(0, 400));
    await pumpFrames(tester, frames: 40);
    expect(
      find.byType(GlassTabBar),
      findsOneWidget,
      reason: '回顶后页签应重新出现',
    );
    expect(
      firstPlaylistRowTopOf(tester),
      closeTo(expandedRowTop, 0.5),
      reason: '回顶后让位应恢复成展开态的实测值（$expandedRowTop）',
    );
  });

  testWidgets('一级横滑让位：子页签不横滑切页，点击顶部导航按钮切换', (tester) async {
    await pumpPage(tester, glass: true, playlistCount: 20);
    await pumpFrames(tester, frames: 20);

    int? selectedTab() =>
        tester.widget<GlassTabBar>(find.byType(GlassTabBar)).selectedIndex;
    expect(selectedTab(), 0);

    await tester.fling(find.byType(TabBarView), const Offset(-300, 0), 1200);
    await pumpFrames(tester, frames: 40);
    expect(selectedTab(), 0, reason: '向左横滑不应切到专辑页（让位外层一级切页）');
    await tester.fling(find.byType(TabBarView), const Offset(300, 0), 1200);
    await pumpFrames(tester, frames: 40);
    expect(selectedTab(), 0, reason: '向右横滑也不应切子页签');

    final artistTab = find.descendant(
      of: find.byType(GlassTabBar),
      matching: find.text('歌手'),
    );
    expect(artistTab, findsOneWidget);
    await tester.tap(artistTab);
    await pumpFrames(tester, frames: 40);
    expect(selectedTab(), 2, reason: '点击歌手导航按钮应切到歌手页');
  });
}
