// 频道详情订阅回归：
// - 订阅请求返回 status=0 / error_code=0 仍按成功处理（部分 youth 接口形态）；
// - 点订阅后，晚到的旧频道详情响应（is_subscribe=0）不得把按钮打回「订阅」。
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/data/repositories/channel_cache.dart';
import 'package:md3music/modules/channel/channel_detail_page.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/playlist_collection_notifier.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

class _SubscribeAdapter implements HttpClientAdapter {
  final Completer<ResponseBody> detailCompleter = Completer<ResponseBody>();
  int subCalls = 0;
  int? lastT;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final path = options.uri.path;
    if (path == '/youth/channel/detail') {
      return detailCompleter.future;
    }
    if (path == '/youth/channel/sub') {
      subCalls++;
      lastT = int.tryParse('${options.queryParameters['t'] ?? ''}');
      return Future.value(_json({'status': 0, 'error_code': 0, 'data': {}}));
    }
    if (path == '/youth/channel/amway' ||
        path == '/youth/channel/song' ||
        path == '/youth/channel/similar') {
      return Future.value(
        _json({'status': 1, 'error_code': 0, 'data': {'list': []}}),
      );
    }
    return Future.value(_json({'status': 1, 'error_code': 0}));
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
  late HttpClientAdapter previousAdapter;
  late _SubscribeAdapter adapter;
  late PlayerProvider player;
  late CarModeProvider carMode;
  late ThemeProvider theme;
  late PlaylistCollectionNotifier collection;

  const channel = KugouYouthChannel(
    id: '9001',
    name: '青春·解忧列车',
    coverUrl: null,
    desc: null,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    installFakeSecureStorage();
    client = KugouApiClient();
    await client.clearCookies();
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    previousAdapter = client.dio.httpClientAdapter;
    adapter = _SubscribeAdapter();
    client.dio.httpClientAdapter = adapter;
    await client.setLoginCookies('token-test', '10086');
    player = PlayerProvider();
    carMode = CarModeProvider();
    theme = ThemeProvider();
    collection = PlaylistCollectionNotifier();
  });

  tearDown(() async {
    player.dispose();
    carMode.dispose();
    theme.dispose();
    collection.dispose();
    client.dio.httpClientAdapter = previousAdapter;
    await client.clearCookies();
    uninstallFakeSecureStorage();
  });

  Future<void> pumpFrames(WidgetTester tester, {int frames = 30}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('订阅成功后晚到的旧详情响应不覆盖已订阅状态', (tester) async {
    // 先写入上次详情快照（未订阅），让页面立即渲染并进入可点击状态。
    final oldDetailResponse = {
      'status': 1,
      'error_code': 0,
      'data': {
        'global_collection_id': '9001',
        'name': '青春·解忧列车',
        'is_subscribe': 0,
      },
    };
    await ChannelCache.saveDetail(
      '9001',
      ChannelDetailSnapshot(
        detail: oldDetailResponse,
        amway: {'status': 1, 'error_code': 0, 'data': {}},
        song: {'status': 1, 'error_code': 0, 'data': {'list': []}},
        similar: {'status': 1, 'error_code': 0, 'data': {'list': []}},
      ),
    );

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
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
        child: const MaterialApp(home: ChannelDetailPage(channel: channel)),
      ),
    );
    await pumpFrames(tester);

    expect(find.widgetWithText(FilledButton, '订阅'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '订阅'));
    await pumpFrames(tester);

    expect(adapter.subCalls, 1);
    expect(adapter.lastT, 1);
    expect(find.widgetWithText(OutlinedButton, '已订阅'), findsOneWidget);

    // 模拟晚到的订阅前详情响应（is_subscribe=0）：不得把按钮打回「订阅」。
    adapter.detailCompleter.complete(
      adapter._json({
        'status': 1,
        'error_code': 0,
        'data': {
          'global_collection_id': '9001',
          'name': '青春·解忧列车',
          'is_subscribe': 0,
        },
      }),
    );
    await pumpFrames(tester);
    expect(find.widgetWithText(OutlinedButton, '已订阅'), findsOneWidget);
  });
}
