// 频道 Tab 底部「推荐频道」区回归：
// - 并行拉取订阅频道（/youth/channel/all）与概念版发现页频道推荐卡片（/discovery/card/channel，card 3104）；
// - 推荐区展示在订阅网格下方，并剔除已订阅频道与重复项；
// - 推荐接口失败时不影响订阅列表（保留已有推荐，不整页报错）。
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/modules/channel/channel_page.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

class _ChannelPageAdapter implements HttpClientAdapter {
  bool failRecommended = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    if (path == '/youth/channel/all') {
      return _json({
        'status': 1,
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

  testWidgets('订阅网格下方展示推荐频道并剔除已订阅/重复项', (tester) async {
    await pumpPage(tester);

    expect(find.text('已订阅频道'), findsOneWidget);
    expect(find.text('推荐频道'), findsOneWidget);
    expect(find.text('推荐频道A'), findsOneWidget);
    expect(find.text('推荐频道B'), findsOneWidget);

    // 推荐区位于订阅频道卡片下方
    final subscribedY = tester.getTopLeft(find.text('已订阅频道')).dy;
    final recommendedHeaderY = tester.getTopLeft(find.text('推荐频道')).dy;
    expect(recommendedHeaderY, greaterThan(subscribedY));
  });

  testWidgets('推荐接口失败时仍展示订阅频道，不出现推荐区', (tester) async {
    adapter.failRecommended = true;
    await pumpPage(tester);

    expect(find.text('已订阅频道'), findsOneWidget);
    expect(find.text('推荐频道'), findsNothing);
    expect(find.text('推荐频道A'), findsNothing);
  });
}