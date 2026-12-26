// 「我的收藏」页分组操作底部弹层的液态玻璃回归钉。
//
// **背景**（2026-12-02 用户反馈）：「我的收藏页面的底部弹层没适配液态玻璃」。
// 该弹层原先直调 `showM3EModalBottomSheet`，绕过了玻璃入口
// （`lib/widgets/glass/glass_sheet.dart`），玻璃开时仍是一块不透明 M3E 底板，
// 与全站其它弹层（云盘 / 设置 / 歌单详情 / 播放页）观感断裂。
//
// 钉三件事：
// 1. 玻璃开：点分组「⋯」后出现 prism 玻璃托盘（`LiquidGlass` + 拖拽把手），
//    四条动作行可见；
// 2. 点动作行仍能关闭弹层并执行动作（行为不回归）；
// 3. 玻璃关：不出现 prism 玻璃托盘（回落原 M3E 底板）。

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kupod_musicdisk/core/glass/glass_layer.dart';
import 'package:kupod_musicdisk/core/glass/glass_localizations.dart';
import 'package:kupod_musicdisk/core/glass/glass_mode.dart';
import 'package:kupod_musicdisk/core/glass/glass_style.dart';
import 'package:kupod_musicdisk/modules/user/favorites_page.dart';
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/playlist_collection_notifier.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/providers/tab_config_provider.dart';
import 'package:kupod_musicdisk/services/kugou_api/kugou_api_client.dart';

import '../../test_helpers/fake_secure_storage.dart';

/// 两个自建歌单：够渲染出「我创建的歌单」分组与它的 ⋯ 入口。
class _FavoritesAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path == '/user/playlist') {
      return ResponseBody.fromString(
        jsonEncode({
          'status': 1,
          'data': {
            'total_ver': 9,
            'info': [
              for (final id in ['11', '22'])
                {
                  'listid': id,
                  'specialid': id,
                  'global_collection_id': 'gid_$id',
                  'name': '歌单$id',
                  'list_create_userid': '10086',
                  'type': 0,
                  'source': 0,
                  'songcount': 2,
                },
            ],
          },
        }),
        200,
        headers: const {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode(const {'status': 1, 'data': {}}),
      200,
      headers: const {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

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
    kGlassStyleOverrides.value = const GlassStyleOverrides();
  });

  Future<void> pumpFrames(WidgetTester tester, {int frames = 40}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> pumpPage(WidgetTester tester, {required bool glass}) async {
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
          ChangeNotifierProvider(create: (_) => CarModeProvider()),
          ChangeNotifierProvider(create: (_) => DeviceProvider()),
          ChangeNotifierProvider<PlaylistCollectionNotifier>.value(
            value: notifier,
          ),
          ChangeNotifierProvider<TabConfigProvider>.value(value: tabConfig),
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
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
          home: const Scaffold(body: FavoritesPage()),
        ),
      ),
    );
    await pumpFrames(tester);
  }

  /// 打开「我创建的歌单」分组头的 ⋯ 操作弹层。
  Future<void> openGroupSheet(WidgetTester tester) async {
    await tester.tap(find.byTooltip('更多操作').first);
    await pumpFrames(tester);
  }

  testWidgets('玻璃开：分组操作弹层是 prism 玻璃托盘（含拖拽把手）', (tester) async {
    await pumpPage(tester, glass: true);
    final int glassBefore = find.byType(prism.LiquidGlass).evaluate().length;

    await openGroupSheet(tester);

    // 弹层内容出现（四条动作行，自建组才有「新建/导入」两条）
    expect(find.text('我创建的歌单'), findsWidgets);
    expect(find.text('新建歌单'), findsOneWidget);
    expect(find.text('导入外部歌单'), findsOneWidget);
    expect(find.text('手动排序'), findsOneWidget);
    expect(find.text('批量管理'), findsOneWidget);

    // 玻璃托盘：比打开前多出 prism 面板，且有库内拖拽把手
    expect(
      find.byType(prism.LiquidGlass).evaluate().length,
      greaterThan(glassBefore),
      reason: '弹层应走 glass_sheet 的玻璃分支，而不是不透明 M3E 底板',
    );
    expect(
      find.byType(prism.SheetDragHandle),
      findsOneWidget,
      reason: '玻璃托盘的拖拽把手由 glass_sheet 提供',
    );
  });

  testWidgets('玻璃开：点动作行关闭弹层并执行动作（行为不回归）', (tester) async {
    await pumpPage(tester, glass: true);
    await openGroupSheet(tester);
    expect(find.text('手动排序'), findsOneWidget);

    await tester.tap(find.text('手动排序'));
    await pumpFrames(tester);

    // 弹层关闭
    expect(find.text('手动排序'), findsNothing);
    // 动作已执行：分组进入排序模式（⋯ 原位变 ✓「完成排序」）
    expect(find.byTooltip('完成排序'), findsWidgets);
  });

  testWidgets('玻璃关：不出现 prism 玻璃托盘（回落 M3E 底板）', (tester) async {
    await pumpPage(tester, glass: false);
    expect(find.byType(prism.LiquidGlass), findsNothing);

    await openGroupSheet(tester);

    expect(find.text('手动排序'), findsOneWidget);
    expect(
      find.byType(prism.LiquidGlass),
      findsNothing,
      reason: '玻璃关时弹层必须逐像素回落原 M3E 底板',
    );
    expect(find.byType(prism.SheetDragHandle), findsNothing);
  });
}
