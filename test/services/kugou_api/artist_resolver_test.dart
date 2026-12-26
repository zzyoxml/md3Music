// 多歌手点击解析（artist_resolver）与刷歌推荐署名补全。
//
// 钉住 Chevy 案例的根因与修复：
// 1. 酷狗 /search/artist?keyword=Chevy 首位是 "chevy rockets"，同名 "chevy"
//    有多个且真歌手 12849880 根本不在结果里 → 搜索只能当最后兜底，且只接受
//    唯一同名候选，绝不盲取 result.first；
// 2. 歌曲自带署名可直接拿到 id（不发任何请求）；
// 3. 署名缺失时按 albumAudioId 拉 /krm/audio 的 authors.base（真歌手
//    12849880），不走搜索；
// 4. 刷歌推荐（/home/discover）只给歌手名，_completeHomeDiscoverDetails
//    用 krm 补齐时必须把 artistCredits 一并拷回，否则多歌手菜单必走搜索。
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/utils/artist_resolver.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

/// 真实 krm 响应的精简版：authors[].base 带 author_id / author_name。
Map<String, dynamic> _krmAuthorsResponse() => {
      'status': 1,
      'error_code': 0,
      'data': [
        {
          'authors': [
            {
              'base': {'author_id': 12949331, 'author_name': '知更鸟'},
            },
            {
              'base': {'author_id': 789658, 'author_name': 'HOYO-MiX'},
            },
            {
              'base': {'author_id': 12849880, 'author_name': 'Chevy'},
            },
          ],
          'base': {
            'album_audio_id': 629632347,
            'album_id': 92700551,
            'songname': '在银河中孤独摇摆 (Sway to My Beat in Cosmos)',
            'author_name': '知更鸟、HOYO-MiX、Chevy',
            'album_name': '崩坏星穹铁道-空气蛹 INSIDE',
          },
        },
      ],
    };

/// 酷狗 /search/artist?keyword=Chevy 的真实排序（节选）：首位是 chevy rockets。
Map<String, dynamic> _chevySearchResponse() => {
      'status': 1,
      'data': [
        {'singername': 'chevy rockets', 'singerid': 691879},
        {'singername': 'chevy go', 'singerid': 699772},
        {'singername': 'chevy', 'singerid': 255613},
        {'singername': 'chevy', 'singerid': 6518208},
      ],
    };

Song _songWithoutCredits({String? albumAudioId = '629632347'}) => Song(
      id: '443AAC24A0821C42964B08DE00AA8BD7',
      title: '在银河中孤独摇摆 (Sway to My Beat in Cosmos)',
      artist: '知更鸟、HOYO-MiX、Chevy',
      album: '崩坏星穹铁道-空气蛹 INSIDE',
      duration: const Duration(seconds: 165),
      isOnline: true,
      artistId: '12949331',
      albumAudioId: albumAudioId,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pickUniqueExactArtistCandidate', () {
    test('首位是模糊词、后面有唯一同名 → 取同名而不是第一位', () {
      final picked = pickUniqueExactArtistCandidate(
        const [
          KugouArtistBrief(id: '691879', name: 'chevy rockets'),
          KugouArtistBrief(id: '12849880', name: 'Chevy'),
        ],
        'Chevy',
      );
      expect(picked?.id, '12849880');
    });

    test('多个同名（真实酷狗结果有 4 个 chevy）→ 不猜，返回 null', () {
      final picked = pickUniqueExactArtistCandidate(
        const [
          KugouArtistBrief(id: '691879', name: 'chevy rockets'),
          KugouArtistBrief(id: '255613', name: 'chevy'),
          KugouArtistBrief(id: '6518208', name: 'chevy'),
        ],
        'Chevy',
      );
      expect(picked, isNull);
    });

    test('只有模糊候选、无同名 → null', () {
      final picked = pickUniqueExactArtistCandidate(
        const [KugouArtistBrief(id: '691879', name: 'chevy rockets')],
        'Chevy',
      );
      expect(picked, isNull);
    });

    test('同名比较忽略大小写与首尾/连续空白；同 id 重复候选只算一个', () {
      expect(
        pickUniqueExactArtistCandidate(
          const [
            KugouArtistBrief(id: '7', name: '  CHEVY   band '),
            KugouArtistBrief(id: '7', name: 'chevy band'),
          ],
          'Chevy Band',
        )?.id,
        '7',
      );
    });
  });

  group('resolveArtistForSong', () {
    late HttpClientAdapter previousAdapter;
    late _ResolverAdapter adapter;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      installFakeSecureStorage();
      KugouApiClient.markServerReady(KugouApiClient.markServerStarting());
      adapter = _ResolverAdapter();
      previousAdapter = KugouApiClient().dio.httpClientAdapter;
      KugouApiClient().dio.httpClientAdapter = adapter;
    });

    tearDown(() {
      KugouApiClient().dio.httpClientAdapter = previousAdapter;
      uninstallFakeSecureStorage();
    });

    test('歌曲自带署名时直接命中，不发请求，也不会被搜索首位带偏', () async {
      final song = _songWithoutCredits().copyWith(
        artistCredits: const [
          SongArtistCredit(id: '12949331', name: '知更鸟'),
          SongArtistCredit(id: '789658', name: 'HOYO-MiX'),
          SongArtistCredit(id: '12849880', name: 'Chevy'),
        ],
      );

      final resolved = await resolveArtistForSong(song, 'Chevy');

      expect(resolved?.id, '12849880');
      expect(adapter.paths, isEmpty);
    });

    test('署名缺失时按 albumAudioId 拉 krm 作者表拿到真歌手 id，不走搜索', () async {
      adapter.handlers['/krm/audio'] = (_) => _krmAuthorsResponse();

      final resolved = await resolveArtistForSong(_songWithoutCredits(), 'Chevy');

      expect(resolved?.id, '12849880');
      expect(resolved?.name, 'Chevy');
      expect(adapter.paths, ['/krm/audio']);
      expect(adapter.queries.single['album_audio_id'], '629632347');
      expect('${adapter.queries.single['fields']}', contains('authors.base'));
    });

    test('krm 拿不到作者表 → 搜索首位是 chevy rockets 且同名多个 → 返回 null（不跳错人）', () async {
      adapter.handlers['/krm/audio'] = (_) => {'status': 1, 'data': []};
      adapter.handlers['/search/artist'] = (_) => _chevySearchResponse();

      final resolved = await resolveArtistForSong(_songWithoutCredits(), 'Chevy');

      expect(resolved, isNull);
      expect(adapter.paths, ['/krm/audio', '/search/artist']);
    });

    test('krm 不可用时，搜索里恰好只有一个同名候选才采用', () async {
      adapter.handlers['/krm/audio'] = (_) => {'status': 1, 'data': []};
      adapter.handlers['/search/artist'] = (_) => {
            'status': 1,
            'data': [
              {'singername': 'chevy rockets', 'singerid': 691879},
              {'singername': 'Chevy', 'singerid': 8888},
            ],
          };

      final resolved = await resolveArtistForSong(_songWithoutCredits(), 'Chevy');

      expect(resolved?.id, '8888');
    });

    test('无 albumAudioId 时跳过 krm，只按唯一同名搜索兜底；只有模糊候选返回 null', () async {
      adapter.handlers['/search/artist'] = (_) => {
            'status': 1,
            'data': [
              {'singername': 'chevy rockets', 'singerid': 691879},
            ],
          };

      final resolved = await resolveArtistForSong(
        _songWithoutCredits(albumAudioId: null),
        'Chevy',
      );

      expect(resolved, isNull);
      expect(adapter.paths, ['/search/artist']);
    });
  });

  group('刷歌推荐补全 artistCredits', () {
    late HttpClientAdapter previousAdapter;
    late _ResolverAdapter adapter;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      installFakeSecureStorage();
      KugouApiClient.markServerReady(KugouApiClient.markServerStarting());
      adapter = _ResolverAdapter();
      previousAdapter = KugouApiClient().dio.httpClientAdapter;
      KugouApiClient().dio.httpClientAdapter = adapter;
    });

    tearDown(() {
      KugouApiClient().dio.httpClientAdapter = previousAdapter;
      uninstallFakeSecureStorage();
    });

    test('/home/discover 只给歌手名，补全 /krm/audio 后 Chevy 可直接解析到真 id', () async {
      adapter.handlers['/home/discover'] = (_) => {
            'status': 1,
            'data': {
              'song_list': [
                {
                  'hash': '443AAC24A0821C42964B08DE00AA8BD7',
                  'song_name': '在银河中孤独摇摆 (Sway to My Beat in Cosmos)',
                  'author_name': '知更鸟、HOYO-MiX、Chevy',
                  'album_name': '崩坏星穹铁道-空气蛹 INSIDE',
                  'album_audio_id': '629632347',
                  'timelength': 165511,
                },
              ],
            },
          };
      adapter.handlers['/krm/audio'] = (_) => _krmAuthorsResponse();

      final songs = await KugouApiClient().getHomeDiscover(pagesize: 4);

      expect(songs, isNotNull);
      final song = songs!.single;
      expect(song.artistId, '12949331');
      expect(song.artistCredits.map((c) => c.id), ['12949331', '789658', '12849880']);
      expect(song.artistCredits.last.name, 'Chevy');

      // 端到端：该首歌在菜单里点 Chevy 直接命中署名，不再触发搜索。
      adapter.paths.clear();
      final resolved = await resolveArtistForSong(song.toSong(), 'Chevy');
      expect(resolved?.id, '12849880');
      expect(adapter.paths, isEmpty);
    });
  });
}

/// 按路径前缀配置回包；未配置的路径回 `{status:1,data:{}}`。
class _ResolverAdapter implements HttpClientAdapter {
  final Map<String, Map<String, dynamic> Function(RequestOptions)> handlers = {};
  final List<String> paths = [];
  final List<Map<String, dynamic>> queries = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    paths.add(options.path);
    queries.add(Map<String, dynamic>.from(options.queryParameters));
    Map<String, dynamic>? body;
    for (final entry in handlers.entries) {
      if (options.path.endsWith(entry.key) || options.path.contains(entry.key)) {
        body = entry.value(options);
        break;
      }
    }
    return ResponseBody.fromString(
      jsonEncode(body ?? {'status': 1, 'data': <String, dynamic>{}}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}