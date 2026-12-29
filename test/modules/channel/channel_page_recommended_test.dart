// 频道页回归：
// - 顶部居中「推荐 / 我的」两分页，一级页面禁止左右横滑切换；
// - 推荐页并行拉取概念版发现页频道推荐卡片（/discovery/card/channel，card 3104），
//   并剔除已订阅频道与重复项；「我的」展示订阅频道（/youth/channel/all）；
// - 两个列表先用本地缓存秒开，网络响应未返回时也不停在加载态；
// - 推荐接口失败时不影响订阅列表。
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/data/repositories/channel_cache.dart';
import 'package:md3music/modules/channel/channel_page.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

class _ChannelPageAdapter implements HttpClientAdapter {
  bool failRecommended = false;

  /// 模拟部分 youth 接口「status=0 但 error_code=0 仍为成功」的响应形态。
  bool zeroStatusSuccess = false;

  /// 为 true 时按 bi_index 返回分页推荐数据（每页 2 条，到底返回重复项）。
  bool paginateRecommended = false;
  final List<String> recommendedBiRequests = [];

  /// 记录各路径是否带 x-apicache-bypass（频道接口不得被本地 120s 缓存拦截）。
  final Map<String, bool> bypassHeaders = {};

  /// 为 true 时请求挂起，直到 [releaseAll] 放行，用于验证缓存先展示。
  bool holdResponses = false;
  final Map<String, Completer<ResponseBody>> _pending = {};

  void releaseAll() {
    final entries = Map<String, Completer<ResponseBody>>.from(_pending);
    _pending.clear();
    for (final entry in entries.entries) {
      if (!entry.value.isCompleted) {
        entry.value.complete(_respond(entry.key));
      }
    }
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final path = options.uri.path;
    final query = options.uri.queryParameters;
    bypassHeaders[path] = options.headers['x-apicache-bypass'] == '1';
    if (path == '/discovery/card/channel') {
      recommendedBiRequests.add(query['bi_index'] ?? '0');
    }
    if (holdResponses) {
      final completer = Completer<ResponseBody>();
      _pending[path] = completer;
      return completer.future;
    }
    return Future.value(_respond(path, query));
  }

  ResponseBody _respond(
    String path, [
    Map<String, dynamic> query = const {},
  ]) {
    if (path == '/youth/channel/all') {
      return _json({
        'status': zeroStatusSuccess ? 0 : 1,
        'error_code': 0,
        'data': {
          'list': [
            {'global_collection_id': '9001', 'name': '已订阅频道'},
          ],
        },
      });
    }
    if (path == '/discovery/card/channel') {
      if (failRecommended) {
        return ResponseBody.fromString('{"status":0,"error_code":51002}',
            502, headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        });
      }
      if (paginateRecommended) {
        final bi = query['bi_index'] ?? '0';
        final list = switch (bi) {
          '0' => [
              {'channel_id': '2001', 'channel_name': '推荐频道A'},
              {'channel_id': '2002', 'channel_name': '推荐频道B'},
            ],
          '2' => [
              {'channel_id': '2003', 'channel_name': '推荐频道C'},
              {'channel_id': '2004', 'channel_name': '推荐频道D'},
            ],
          // 到底：返回与已有页重复的内容，应判定无更多
          '4' => [
              {'channel_id': '2001', 'channel_name': '推荐频道A'},
            ],
          _ => const <Map<String, dynamic>>[],
        };
        return _json({
          'status': 1,
          'error_code': 0,
          'data': {'list': list},
        });
      }
      return _json({
        'status': 1,
        'error_code': 0,
        'data': {
          'card_info': {'card_id': 3104, 'card_title': '频道推荐'},
          'list': [
            {'channel_id': '2001', 'channel_name': '推荐频道A'},
            // 已订阅频道在推荐列表里重复出现，应被剔除
            {'global_collection_id': '9001', 'name': '已订阅频道'},
            {'channel_id': '2002', 'channel_name': '推荐频道B'},
            // 推荐内部重复项也只保留一条
            {'channel_id': '2001', 'channel_name': '推荐频道A'},
          ],
        },
      });
    }
    return _json(const {});
  }

  ResponseBody _json(Map<String, dynamic> body) {
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late KugouApiClient client;
  late HttpClientAdapter originalAdapter;
  late _ChannelPageAdapter adapter;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    client = KugouApiClient();
    await client.clearCookies();
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    originalAdapter = client.dio.httpClientAdapter;
    adapter = _ChannelPageAdapter();
    client.dio.httpClientAdapter = adapter;
    await client.setLoginCookies('token-test', '10086');
  });

  tearDown(() async {
    client.dio.httpClientAdapter = originalAdapter;
    await client.clearCookies();
    uninstallFakeSecureStorage();
  });

  /// 有界帧泵：加载态含持续动效，避免 pumpAndSettle 超时。
  Future<void> pumpFrames(WidgetTester tester, {int frames = 30}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ChangeNotifierProvider<DeviceProvider>(create: (_) => DeviceProvider()),
        ],
        child: const MaterialApp(home: ChannelPage()),
      ),
    );
    await pumpFrames(tester);
  }

  testWidgets('顶部居中展示推荐/我的两分页，推荐页剔除已订阅与重复项', (tester) async {
    await pumpPage(tester);

    expect(find.text('推荐'), findsOneWidget);
    expect(find.text('我的'), findsOneWidget);
    // 两个页签整体居中显示在顶部中间
    final recCenter = tester.getCenter(find.text('推荐'));
    final mineCenter = tester.getCenter(find.text('我的'));
    expect(
      (recCenter.dx + mineCenter.dx) / 2,
      moreOrLessEquals(200, epsilon: 4),
    );
    expect(recCenter.dx, lessThan(mineCenter.dx));

    expect(find.text('推荐频道A'), findsOneWidget);
    expect(find.text('推荐频道B'), findsOneWidget);
    // 已订阅频道不重复出现在推荐页
    expect(find.text('已订阅频道'), findsNothing);
    // 订阅列表接口必须绕过本地 apicache，否则订阅后刷新会拿到旧列表
    expect(adapter.bypassHeaders['/youth/channel/all'], isTrue);

    // 一级页面禁止左右横滑切换页签：拖拽后仍停在推荐页
    await tester.drag(find.byType(TabBarView), const Offset(-300, 0));
    await pumpFrames(tester);
    expect(find.text('推荐频道A'), findsOneWidget);
    expect(find.text('已订阅频道'), findsNothing);

    // 点击「我的」切到订阅频道
    await tester.tap(find.text('我的'));
    await pumpFrames(tester);
    expect(find.text('已订阅频道'), findsOneWidget);
    expect(find.text('推荐频道A'), findsNothing);
  });

  testWidgets('推荐接口失败时仍可在「我的」看到订阅频道', (tester) async {
    adapter.failRecommended = true;
    await pumpPage(tester);

    expect(find.text('暂无推荐频道'), findsOneWidget);
    expect(find.text('推荐频道A'), findsNothing);

    await tester.tap(find.text('我的'));
    await pumpFrames(tester);
    expect(find.text('已订阅频道'), findsOneWidget);
  });

  testWidgets('订阅列表响应 status=0 且 error_code=0 时仍正常展示', (tester) async {
    adapter.zeroStatusSuccess = true;
    await pumpPage(tester);

    await tester.tap(find.text('我的'));
    await pumpFrames(tester);
    expect(find.text('已订阅频道'), findsOneWidget);
  });

  testWidgets('本地缓存先展示，网络未返回也不停在加载态', (tester) async {
    await ChannelCache.saveSubscribed(const [
      KugouYouthChannel(id: '9101', name: '缓存订阅频道'),
    ]);
    await ChannelCache.saveRecommended(const [
      KugouYouthChannel(id: '2101', name: '缓存推荐频道'),
    ]);
    adapter.holdResponses = true;

    await pumpPage(tester);

    expect(find.text('缓存推荐频道'), findsOneWidget);
    expect(find.byType(M3ELoadingIndicator), findsNothing);

    await tester.tap(find.text('我的'));
    await pumpFrames(tester);
    expect(find.text('缓存订阅频道'), findsOneWidget);
    expect(find.byType(M3ELoadingIndicator), findsNothing);

    // 放行挂起的请求，避免测试结束时遗留未完成 future。
    adapter.releaseAll();
    await pumpFrames(tester);
  });

  testWidgets('推荐通过 bi_index 翻页加载更多并去重，到底显示没有更多', (tester) async {
    adapter.paginateRecommended = true;
    await pumpPage(tester);

    expect(find.text('推荐频道A'), findsOneWidget);
    expect(find.text('推荐频道B'), findsOneWidget);
    expect(find.text('加载更多'), findsOneWidget);

    await tester.tap(find.text('加载更多'));
    await pumpFrames(tester);
    expect(find.text('推荐频道C'), findsOneWidget);
    expect(find.text('推荐频道D'), findsOneWidget);
    expect(find.text('推荐频道A'), findsOneWidget);

    // 下一页返回重复项 → 去重后无新增，判定到底
    await tester.ensureVisible(find.text('加载更多'));
    await tester.tap(find.text('加载更多'));
    await pumpFrames(tester);
    expect(find.text('推荐频道A'), findsOneWidget);
    expect(find.text('没有更多了'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);

    // 依次请求偏移 0、2、4（每页 2 条）
    expect(adapter.recommendedBiRequests, ['0', '2', '4']);
  });
}
