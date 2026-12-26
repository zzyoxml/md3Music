// 概念新歌速递在 Provider 层的批次续拉 / 去重 / 缓存行为。
//
// 上游没有页码：首屏拿第一批，续拉靠 `data.session` 锚点 + 已展示 songid 去重
// （history）。这里守住：续拉请求带上一批的 session 与历史 songid、本地按
// albumAudioId 二次去重、清缓存后整组回到未取过。
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/fake_secure_storage.dart';

Map<String, dynamic> _song(int id) => {
      'songid': '$id',
      'album_audio_id': 'album-$id',
      'hash': 'hash-$id',
      'song_name': '歌名$id',
      'album_name': '专辑$id',
      'author_name': '歌手$id',
      'timelength': 200000,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpClientAdapter originalAdapter;
  late _ConceptApiAdapter adapter;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    adapter = _ConceptApiAdapter();
    final apiClient = KugouApiClient();
    originalAdapter = apiClient.dio.httpClientAdapter;
    apiClient.dio.httpClientAdapter = adapter;
    installFakeSecureStorage();
    KugouApiClient.markServerReady(KugouApiClient.markServerStarting());
  });

  tearDown(() {
    KugouApiClient().dio.httpClientAdapter = originalAdapter;
    uninstallFakeSecureStorage();
  });

  group('概念新歌速递批次续拉', () {
    late KugouProvider provider;

    setUp(() => provider = KugouProvider());
    tearDown(() => provider.dispose());

    test('首屏拿到第一批 50 首，session 锚点留在 provider', () async {
      await provider.getConceptNewSongs();

      expect(provider.conceptNewSongs, hasLength(50));
      expect(provider.conceptNewSongHasMore, isTrue);
      expect(adapter.newsongBodies, hasLength(1));
    });

    test('续拉带上一批 session 与历史 songid，本地二次去重', () async {
      await provider.getConceptNewSongs();
      final before = provider.conceptNewSongs.length;

      final fresh = await provider.fetchMoreConceptNewSongs();

      // 第二批 50 首全是新的。
      expect(fresh, hasLength(50));
      expect(provider.conceptNewSongs, hasLength(before + 50));

      final second = adapter.newsongBodies.last;
      expect(second['session'], '1000');
      expect(second['since_id'], 1000);
      final history = (second['history'] as List<dynamic>).map((e) => '$e').toList();
      expect(history, hasLength(50));
      expect(history.first, '1');
      expect(history.last, '50');
    });

    test('上游整批重放同一批歌时 seen 拦掉，列表不重复', () async {
      await provider.getConceptNewSongs();
      final firstBatch = provider.conceptNewSongs.map((s) => s.songId).toList();

      // 重放首屏同一批。
      adapter.replayFirstBatch = true;
      final fresh = await provider.fetchMoreConceptNewSongs();

      expect(fresh, isEmpty);
      expect(provider.conceptNewSongs, hasLength(firstBatch.length));
    });

    test('短批即到底：第二批少于 50 首后置 hasMore=false', () async {
      adapter.secondBatchSize = 20;
      await provider.getConceptNewSongs();
      await provider.fetchMoreConceptNewSongs();

      expect(provider.conceptNewSongs, hasLength(50 + 20));
      expect(provider.conceptNewSongHasMore, isFalse);
    });

    test('清缓存后整组回到未取过，session 锚点一并复位', () async {
      await provider.getConceptNewSongs();
      await provider.fetchMoreConceptNewSongs();

      provider.clearMemoryCache();
      expect(provider.conceptNewSongs, isEmpty);
      expect(provider.conceptNewSongHasMore, isTrue);

      await provider.getConceptNewSongs();
      expect(provider.conceptNewSongs, hasLength(50));
      expect(adapter.newsongBodies, hasLength(3));
    });
  });

  group('概念发现卡片', () {
    late KugouProvider provider;

    setUp(() => provider = KugouProvider());
    tearDown(() => provider.dispose());

    test('歌曲类卡片聚合进 provider，非歌曲类被过滤', () async {
      await provider.getDiscoverCards();

      expect(provider.discoverCards, hasLength(3));
      expect(provider.discoverCards.first.songs, hasLength(2));
    });

    test('卡片流为空不写时间戳，下次进入可重试', () async {
      adapter.emptyCards = true;
      await provider.getDiscoverCards();
      expect(provider.discoverCards, isEmpty);

      adapter.emptyCards = false;
      await provider.getDiscoverCards(forceRefresh: true);
      expect(provider.discoverCards, hasLength(3));
    });
  });
}

/// 只认 `/newsong/recommend` 与 `/discovery/card/recommend`，按调用次序出批次。
class _ConceptApiAdapter implements HttpClientAdapter {
  final List<Map<String, dynamic>> newsongBodies = [];

  /// 续拉时重放首屏同一批（模拟服务端不认 history 的场景）。
  bool replayFirstBatch = false;
  int secondBatchSize = 50;
  bool emptyCards = false;

  int _newsongBatch = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path.contains('/newsong/recommend')) {
      final body = options.data is Map<String, dynamic>
          ? Map<String, dynamic>.from(options.data as Map)
          : options.data is String
              ? jsonDecode(options.data as String) as Map<String, dynamic>
              : <String, dynamic>{};
      newsongBodies.add(body);

      int size;
      String session;
      if (replayFirstBatch) {
        size = 50;
        session = '1000';
      } else if (_newsongBatch == 0) {
        size = 50;
        session = '1000';
      } else {
        size = secondBatchSize;
        session = '2000';
      }
      final batchIndex = _newsongBatch;
      _newsongBatch++;

      final songs = List.generate(size, (i) {
        final id = replayFirstBatch
            ? i + 1
            : batchIndex == 0
                ? i + 1
                : 50 + i + 1;
        return _song(id);
      });

      return ResponseBody.fromString(
        jsonEncode({
          'errcode': 0,
          'data': {'info': songs, 'session': session},
        }),
        200,
        headers: {Headers.contentTypeHeader: ['application/json']},
      );
    }

    if (options.path.contains('/discovery/card/recommend')) {
      if (emptyCards) {
        return ResponseBody.fromString(
          jsonEncode({
            'status': 1,
            'data': {'responses': <dynamic>[]},
          }),
          200,
          headers: {Headers.contentTypeHeader: ['application/json']},
        );
      }
      final responses = [
        {
          'module': 'y_song_module_1',
          'body': {
            'data': {
              'card_info': {'card_title': '私人专属好歌'},
              'song_list': [_song(1), _song(2)],
            },
          },
        },
        {
          'module': 'y_channel',
          'body': {
            'data': {'song_list': [_song(3)]},
          },
        },
        {
          'module': 'y_hot',
          'body': {
            'data': {
              'card_info': {'card_title': '概念er新推'},
              'song_list': [_song(4), _song(5)],
            },
          },
        },
        {
          'module': 'y_aisong',
          'body': {
            'data': {
              'card_info': {'card_title': 'AI免费听'},
              'list': [_song(6)],
            },
          },
        },
      ];
      return ResponseBody.fromString(
        jsonEncode({'status': 1, 'data': {'responses': responses}}),
        200,
        headers: {Headers.contentTypeHeader: ['application/json']},
      );
    }

    return ResponseBody.fromString(
      jsonEncode({'status': 1, 'data': <String, dynamic>{}}),
      200,
      headers: {Headers.contentTypeHeader: ['application/json']},
    );
  }

  @override
  void close({bool force = false}) {}
}
