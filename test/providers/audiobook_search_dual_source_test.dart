// 听书搜索双源互补（Provider 层）。
//
// 钉住：
// 1. 同时请求旧源 `/search/audiobook`（keyword）与新源 `/longaudio/search`
//    （keywords），两源结果按 AlbumID 合并去重、旧源在前；
// 2. 旧源失败/为空时新源兜底，新源失败时旧源照常返回；
// 3. 两源都空时返回空列表，不抛异常；
// 4. 解析仍清理 <em> 高亮与封面包裹 `"`、{size} 占位。
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/fake_secure_storage.dart';

Map<String, dynamic> _chapter(
  String albumId,
  String albumName,
  String singer, {
  String image = '`https://img.example/{size}.jpg`',
}) =>
    {
      'AlbumID': albumId,
      'AlbumName': albumName,
      'SingerName': singer,
      'Image': image,
      'trans_param': {'union_cover': image},
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpClientAdapter previousAdapter;
  late _DualSourceAdapter adapter;
  late KugouProvider provider;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    adapter = _DualSourceAdapter();
    final client = KugouApiClient();
    previousAdapter = client.dio.httpClientAdapter;
    client.dio.httpClientAdapter = adapter;
    installFakeSecureStorage();
    KugouApiClient.markServerReady(KugouApiClient.markServerStarting());
    provider = KugouProvider();
  });

  tearDown(() {
    provider.dispose();
    KugouApiClient().dio.httpClientAdapter = previousAdapter;
    uninstallFakeSecureStorage();
  });

  group('searchLongAudio 双源互补', () {
    test('两源并行请求，按 AlbumID 合并去重且旧源在前', () async {
      adapter.oldLists = [
        _chapter('1', '三国<em>演义</em>', '甲'),
        _chapter('2', '共享书', '乙'),
      ];
      adapter.newLists = [
        _chapter('2', '共享书（新源标题）', '乙'),
        _chapter('3', '新源独有', '丙'),
      ];

      final albums = await provider.searchLongAudio('三国');

      expect(adapter.oldQueries, hasLength(1));
      expect(adapter.newQueries, hasLength(1));
      expect(adapter.oldQueries.single['keyword'], '三国');
      expect(adapter.newQueries.single['keywords'], '三国');
      expect(adapter.newQueries.single['page'], 1);
      expect(adapter.newQueries.single['pagesize'], 30);

      expect(albums.map((a) => a.id), ['1', '2', '3']);
      // 去重后保留旧源那条（旧源在前、同名专辑以旧源为准）。
      expect(albums[1].name, '共享书');
      // 高亮标签与封面包裹仍被清理。
      expect(albums.first.name, '三国演义');
      expect(albums.first.author, '甲');
      expect(albums.first.coverUrl, 'https://img.example/400.jpg');
      expect(albums.last.name, '新源独有');
    });

    test('旧源 HTTP 502 失败时由新源兜底', () async {
      adapter.oldStatus = 502;
      adapter.newLists = [_chapter('9', '新源兜底', '丁')];

      final albums = await provider.searchLongAudio('三国');

      expect(adapter.oldQueries, hasLength(1));
      expect(adapter.newQueries, hasLength(1));
      expect(albums.map((a) => a.id), ['9']);
      expect(albums.single.name, '新源兜底');
    });

    test('旧源返回空列表时由新源兜底', () async {
      adapter.oldLists = const [];
      adapter.newLists = [_chapter('8', '新源补位', '戊')];

      final albums = await provider.searchLongAudio('三国');

      expect(albums.map((a) => a.id), ['8']);
    });

    test('新源失败时旧源结果照常返回', () async {
      adapter.newStatus = 502;
      adapter.oldLists = [_chapter('1', '旧源结果', '甲')];

      final albums = await provider.searchLongAudio('三国');

      expect(adapter.newQueries, hasLength(1));
      expect(albums.map((a) => a.id), ['1']);
    });

    test('两源都为空返回空列表，不抛异常', () async {
      adapter.oldLists = const [];
      adapter.newLists = const [];

      final albums = await provider.searchLongAudio('不存在');

      expect(albums, isEmpty);
    });

    test('单源内部章节重复时按 AlbumID 去重', () async {
      adapter.oldLists = [
        _chapter('1', '同一本', '甲'),
        _chapter('1', '同一本', '甲'),
      ];
      adapter.newLists = const [];

      final albums = await provider.searchLongAudio('同一本');

      expect(albums, hasLength(1));
    });
  });
}

/// 只认 `/search/audiobook`（旧源）与 `/longaudio/search`（新源），按配置回包。
class _DualSourceAdapter implements HttpClientAdapter {
  List<Map<String, dynamic>> oldLists = const [];
  List<Map<String, dynamic>> newLists = const [];
  int oldStatus = 200;
  int newStatus = 200;
  final List<Map<String, dynamic>> oldQueries = [];
  final List<Map<String, dynamic>> newQueries = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.path;
    if (path.contains('/longaudio/search')) {
      newQueries.add(Map<String, dynamic>.from(options.queryParameters));
      if (newStatus != 200) {
        return ResponseBody.fromString('', newStatus);
      }
      return _json({
        'status': 1,
        'data': {'lists': newLists},
      });
    }
    if (path.contains('/search/audiobook')) {
      oldQueries.add(Map<String, dynamic>.from(options.queryParameters));
      if (oldStatus != 200) {
        return ResponseBody.fromString('', oldStatus);
      }
      return _json({
        'status': 1,
        'data': {'lists': oldLists},
      });
    }
    return _json({'status': 1, 'data': <String, dynamic>{}});
  }

  ResponseBody _json(Map<String, dynamic> body) => ResponseBody.fromString(
        jsonEncode(body),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );

  @override
  void close({bool force = false}) {}
}