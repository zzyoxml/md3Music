// 钉住有状态端点的免缓存契约：
// /newsong/recommend（批次流，语义全在 body 的 since_id/session/history）与
// /youth/playhistory/upload（写上报，语义全在 body 的播放记录）一旦被任何缓存命中，
// 就会静默丢上报或永远拿到同一批结果。Rust 侧已把它们加入 apicache 旁路；
// Dart 侧除调用方强制 noCache 外，拦截器也对这两个路径做兜底强制 bypass。
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_endpoints.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.captured);

  final List<RequestOptions> captured;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    captured.add(options);
    return ResponseBody.fromString(
      jsonEncode({'status': 1, 'error_code': 0, 'data': <String, dynamic>{}}),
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
  late String originalBaseUrl;
  final captured = <RequestOptions>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    KugouApiClient.markServerReady();
    client = KugouApiClient();
    await client.clearCookies();
    captured.clear();
    originalAdapter = client.dio.httpClientAdapter;
    client.dio.httpClientAdapter = _RecordingAdapter(captured);
    originalBaseUrl = KugouEndpoints.baseUrl;
    client.updateBaseUrl('http://stateful-nocache-fixture.invalid');
  });

  tearDown(() {
    client.dio.httpClientAdapter = originalAdapter;
    client.updateBaseUrl(originalBaseUrl);
    uninstallFakeSecureStorage();
  });

  void expectBypassed(RequestOptions options, {bool expectNoCacheExtra = true}) {
    if (expectNoCacheExtra) {
      expect(options.extra['noCache'], isTrue);
    }
    expect(options.headers['x-apicache-bypass'], '1');
    expect(options.headers['Cache-Control'], 'no-cache');
    expect(options.queryParameters['t'], isA<int>());
  }

  group('概念新歌速递 /newsong/recommend', () {
    test('调用方请求强制 noCache 并带上旁路头与 t= 戳', () async {
      await client.getNewsongRecommend(
        refreshType: 2,
        sinceId: 123,
        session: 'sess-1',
        history: const ['song-1'],
      );

      expect(captured, hasLength(1));
      expect(captured.single.path, KugouEndpoints.newsongRecommend);
      expectBypassed(captured.single);
    });

    test('即使 extra.noCache 未置真，拦截器也兜底强制绕过缓存', () async {
      await client.dio.post(
        KugouEndpoints.newsongRecommend,
        data: const {'refresh_type': 1},
        options: Options(extra: const {'noCache': false}),
      );

      expectBypassed(captured.single, expectNoCacheExtra: false);
    });
  });

  group('概念版听歌历史上传 /youth/playhistory/upload', () {
    test('上传请求强制 noCache 并带上旁路头与 t= 戳', () async {
      await client.uploadYouthPlayHistory('mx-1', playCount: 3, ot: 1700000000);

      expect(captured, hasLength(1));
      expect(captured.single.path, KugouEndpoints.youthPlayhistoryUpload);
      expect(captured.single.queryParameters['mxid'], 'mx-1');
      expect(captured.single.queryParameters['ot'], 1700000000);
      expect(captured.single.queryParameters['pc'], 3);
      expectBypassed(captured.single);
    });

    test('即使 extra.noCache 未置真，拦截器也兜底强制绕过缓存', () async {
      await client.dio.post(
        KugouEndpoints.youthPlayhistoryUpload,
        data: const {'songs': <Map<String, dynamic>>[]},
        options: Options(extra: const {'noCache': false}),
      );

      expectBypassed(captured.single, expectNoCacheExtra: false);
    });
  });

  test('负向对照：普通读接口未被强制旁路', () async {
    await client.dio.get(
      '/search',
      queryParameters: const {'keyword': 'test'},
      options: Options(extra: const {'noCache': false}),
    );

    final options = captured.single;
    expect(options.headers.containsKey('x-apicache-bypass'), isFalse);
    expect(options.headers.containsKey('Cache-Control'), isFalse);
    expect(options.queryParameters.containsKey('t'), isFalse);
  });
}