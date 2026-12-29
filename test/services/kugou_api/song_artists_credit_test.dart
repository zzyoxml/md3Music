// 多歌手合唱曲署名（authors）的模型/客户端契约。
//
// 钉住：
// 1. `/artist/audios/new` 每首带 `authors`，解析为 SongArtistCredit 列表并随
//    toSong() 带到 Song（artistName 仍是「、」连接的全歌手名，artistId 取首位
//    有 id 的作者）；
// 2. 旧接口的 `singerinfo[]` / `Singers[]` 也归一成同一份署名；
// 3. Song 的 JSON 往返 / copyWith 不丢署名，findSongArtistIdByName 能按名
//    查到非首位歌手的 id（大小写/空白不敏感），查不到返回 null；
// 4. 客户端 getArtistAudiosNew 解析 data.info 并回传页面大小（上限 100）。
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

Map<String, dynamic> _duetJson() => {
      'hash': 'H_DUET',
      'songname': '合唱曲',
      'album_name': '专辑',
      'album_audio_id': 'aa-1',
      'authors': [
        {'author_id': '1001', 'author_name': '甲歌手'},
        {'author_id': '2002', 'author_name': '乙歌手'},
      ],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('KugouSongDetail 多歌手署名解析', () {
    test('authors[] 解析成 SongArtistCredit，artistName 连接全部作者，artistId 取首位', () {
      final d = KugouSongDetail.fromJson(_duetJson());
      expect(d.artistCredits, hasLength(2));
      expect(d.artistCredits[0], const SongArtistCredit(id: '1001', name: '甲歌手'));
      expect(d.artistCredits[1], const SongArtistCredit(id: '2002', name: '乙歌手'));
      expect(d.artistName, '甲歌手、乙歌手');
      expect(d.artistId, '1001');

      final song = d.toSong();
      expect(song.artist, '甲歌手、乙歌手');
      expect(song.artistId, '1001');
      expect(song.artistCredits, hasLength(2));
      expect(song.artistCredits.last, const SongArtistCredit(id: '2002', name: '乙歌手'));
    });

    test('旧接口 Singers[] / singerinfo[] 也归一成同一份署名', () {
      final singers = KugouSongDetail.fromJson({
        'hash': 'H1',
        'songname': '搜索曲',
        'Singers': [
          {'id': '11', 'name': '歌手一'},
          {'id': '22', 'name': '歌手二'},
        ],
      });
      expect(singers.artistCredits.map((c) => c.id), ['11', '22']);
      expect(singers.artistCredits.map((c) => c.name), ['歌手一', '歌手二']);
      expect(singers.artistName, '歌手一、歌手二');

      final singerinfo = KugouSongDetail.fromJson({
        'hash': 'H2',
        'songname': '旧曲',
        'singerinfo': [
          {'id': '33', 'name': '歌手三'},
        ],
      });
      expect(singerinfo.artistCredits, const [SongArtistCredit(id: '33', name: '歌手三')]);
      expect(singerinfo.artistId, '33');
    });

    test('authors 与 singerinfo 同时存在：署名列表优先用 authors，展示名沿用历史优先级', () {
      final d = KugouSongDetail.fromJson({
        'hash': 'H3',
        'songname': '混合',
        'singerinfo': [
          {'id': 'old-1', 'name': '旧名'},
        ],
        'authors': [
          {'author_id': 'new-1', 'author_name': '新名一'},
          {'author_id': 'new-2', 'author_name': '新名二'},
        ],
      });
      expect(d.artistCredits.map((c) => c.id), ['new-1', 'new-2']);
      // 展示名仍是 singerinfo 优先（不改变既有接口展示）。
      expect(d.artistName, '旧名');
    });

    test('authors 含无效条目/重复项时跳过去重，空作者名不污染 artistName', () {
      final d = KugouSongDetail.fromJson({
        'hash': 'H4',
        'songname': '脏数据',
        'authors': [
          {'author_id': '1', 'author_name': '甲'},
          {'author_id': '1', 'author_name': '甲'},
          {'author_id': '2', 'author_name': ''},
          {'author_id': '', 'author_name': ''},
          'not-a-map',
        ],
      });
      expect(d.artistCredits, hasLength(2));
      expect(d.artistCredits[0], const SongArtistCredit(id: '1', name: '甲'));
      expect(d.artistCredits[1], const SongArtistCredit(id: '2', name: ''));
      expect(d.artistName, '甲');
    });

    test('作者本体嵌在 base 子对象里（/artist/audios/new 真实形态）也能解析', () {
      final d = KugouSongDetail.fromJson({
        'hash': 'H5',
        'audio_name': '1% Battery Girl 低电量女孩',
        'author_name': 'ChiliChill乐团、三Z-STUDIO、HOYO-MiX',
        'author_id': 997765,
        'authors': [
          {
            'identity': 743,
            'sisp': 1,
            'base': {'author_id': 997765, 'author_name': 'ChiliChill乐团'},
          },
          {
            'identity': 1,
            'sisp': 1,
            'base': {'author_id': 13223694, 'author_name': '三Z-STUDIO'},
          },
          {
            'identity': 15,
            'sisp': 1,
            'base': {'author_id': 789658, 'author_name': 'HOYO-MiX'},
          },
        ],
      });
      expect(
        d.artistCredits.map((c) => '${c.id}:${c.name}').toList(),
        ['997765:ChiliChill乐团', '13223694:三Z-STUDIO', '789658:HOYO-MiX'],
      );
      expect(d.artistId, '997765');
      expect(d.artistName, 'ChiliChill乐团、三Z-STUDIO、HOYO-MiX');
      expect(d.toSong().artistCredits, hasLength(3));
    });
  });

  group('Song 署名持久化与按名查 id', () {
    test('toJson/fromJson 往返保留 artistCredits', () {
      final song = KugouSongDetail.fromJson(_duetJson()).toSong();
      final restored = Song.fromJson(jsonDecode(jsonEncode(song.toJson())));
      expect(restored.artistCredits, song.artistCredits);
      expect(restored.artistId, '1001');
    });

    test('旧 JSON 缺 artistCredits 时回落空列表', () {
      final restored = Song.fromJson({
        'id': 'h',
        'title': 't',
        'artist': 'a',
        'album': 'b',
        'duration': 1000,
      });
      expect(restored.artistCredits, isEmpty);
    });

    test('copyWith 不传 artistCredits 时保留原值，传了则覆盖', () {
      final song = KugouSongDetail.fromJson(_duetJson()).toSong();
      expect(song.copyWith(artistId: '2002').artistCredits, song.artistCredits);
      expect(song.copyWith(artistCredits: const []).artistCredits, isEmpty);
    });

    test('findSongArtistIdByName 能找到非首位歌手，大小写与空白不敏感', () {
      final song = KugouSongDetail.fromJson({
        'hash': 'h',
        'songname': 's',
        'authors': [
          {'author_id': '1001', 'author_name': 'Jay'},
          {'author_id': '2002', 'author_name': 'JJ Lin'},
        ],
      }).toSong();
      expect(findSongArtistIdByName(song, 'JJ Lin'), '2002');
      expect(findSongArtistIdByName(song, '  jj lin '), '2002');
      expect(findSongArtistIdByName(song, 'jay'), '1001');
      expect(findSongArtistIdByName(song, '不存在'), isNull);
      // 没有署名的旧数据：返回 null，调用方回落按名搜索。
      final legacy = song.copyWith(artistCredits: const []);
      expect(findSongArtistIdByName(legacy, 'JJ Lin'), isNull);
    });
  });

  group('KugouArtistAudios.fromJson（/artist/audios/new）', () {
    test('解析 data.info + total，并带出每首的 authors', () {
      final r = KugouArtistAudios.fromJson({
        'status': 1,
        'data': {
          'total': 2,
          'info': [
            _duetJson(),
            {'hash': 'H_SOLO', 'songname': '独唱', 'authors': [
              {'author_id': '1001', 'author_name': '甲歌手'},
            ]},
          ],
        },
      });
      expect(r.total, 2);
      expect(r.songs, hasLength(2));
      expect(r.songs.first.artistCredits.map((c) => c.id), ['1001', '2002']);
      expect(r.songs.last.artistCredits, hasLength(1));
    });

    test('data 缺失列表键时剥掉多余的一层 data 包装', () {
      final r = KugouArtistAudios.fromJson({
        'data': {
          'data': {
            'info': [
              {'hash': 'H1', 'songname': '曲'},
            ],
            'total': 1,
          },
        },
      });
      expect(r.songs, hasLength(1));
      expect(r.total, 1);
    });

    test('列表里的非 Map 元素被跳过不抛异常', () {
      final r = KugouArtistAudios.fromJson({
        'data': {
          'info': [
            'bad',
            3,
            {'hash': 'H1', 'songname': '曲'},
          ],
        },
      });
      expect(r.songs, hasLength(1));
    });
  });

  group('KugouApiClient.getArtistAudiosNew', () {
    late HttpClientAdapter previous;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      installFakeSecureStorage();
      KugouApiClient.markServerReady(KugouApiClient.markServerStarting());
      previous = KugouApiClient().dio.httpClientAdapter;
    });

    tearDown(() {
      KugouApiClient().dio.httpClientAdapter = previous;
      uninstallFakeSecureStorage();
    });

    test('下发 id/sort/page/pagesize 并解析出带署名的歌曲列表', () async {
      final adapter = _ArtistAudiosAdapter();
      KugouApiClient().dio.httpClientAdapter = adapter;

      final res = await KugouApiClient().getArtistAudiosNew(
        id: '999',
        sort: 'hot',
        page: 2,
        pageSize: 100,
      );

      expect(adapter.paths.single, '/artist/audios/new');
      expect(adapter.queries.single['id'], '999');
      expect(adapter.queries.single['sort'], 'hot');
      expect(adapter.queries.single['page'], 2);
      expect(adapter.queries.single['pagesize'], 100);
      expect(res, isNotNull);
      expect(res!.total, 1);
      expect(res.songs.single.artistCredits.map((c) => c.name), ['甲歌手', '乙歌手']);
    });
  });
}

class _ArtistAudiosAdapter implements HttpClientAdapter {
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
    return ResponseBody.fromString(
      jsonEncode({
        'status': 1,
        'data': {
          'total': 1,
          'info': [_duetJson()],
        },
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}