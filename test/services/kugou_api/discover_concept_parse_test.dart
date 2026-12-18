// 概念新歌速递 / 概念发现卡片的模型层解析契约。
//
// 上游响应形态：
// - 新歌速递：`{errcode:0, data:{info:[...], session:"1000", timestamp, retry}}`；
// - 卡片流：`{data:{responses:[{module, status, body:{status, data:{card_info, song_list|list}}}]}}`。
//
// 这里守住两件容易在结构漂移时悄悄失效的事：歌曲数组的落点（info / song_list
// 回落 list）、以及非歌曲类模块在模型层被过滤。
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/models/discover_concept.dart';

Map<String, dynamic> _song(int id, {String? module}) => {
      'songid': '$id',
      'album_audio_id': 'album-$id',
      'hash': 'hash-$id',
      'song_name': '歌名$id',
      'album_name': '专辑$id',
      'author_name': '歌手$id',
      'timelength': 200000,
      if (module != null) 'module': module,
    };

void main() {
  group('ConceptNewsongBatch.fromJson', () {
    test('解析 data.info 歌曲列表与 data.session 锚点', () {
      final batch = ConceptNewsongBatch.fromJson({
        'errcode': 0,
        'data': {
          'session': '1000',
          'timestamp': 1734240000000,
          'info': [_song(1), _song(2), _song(3)],
        },
      });

      expect(batch.songs, hasLength(3));
      expect(batch.session, '1000');
      expect(batch.errcode, 0);
      expect(batch.songs.first.songId, '1');
      expect(batch.songs.first.albumAudioId, 'album-1');
    });

    test('info 缺失或为空时得到空批次，不抛异常', () {
      final empty = ConceptNewsongBatch.fromJson({
        'errcode': 20010,
        'data': <String, dynamic>{},
      });
      expect(empty.songs, isEmpty);
      expect(empty.session, isNull);
      expect(empty.errcode, 20010);
    });

    test('响应体里 data 不是对象时不崩', () {
      final batch = ConceptNewsongBatch.fromJson({'errcode': 0});
      expect(batch.songs, isEmpty);
      expect(batch.session, isNull);
    });
  });

  group('DiscoverCard.feedFromResponses', () {
    Map<String, dynamic> card(String module, List<Map<String, dynamic>> songs) => {
          'module': module,
          'status': 1,
          'body': {
            'status': 1,
            'data': {
              'card_info': {'card_id': 0, 'card_title': '卡片-$module'},
              'song_list': songs,
            },
          },
        };

    test('只保留歌曲类模块，非歌曲类被过滤', () {
      final feed = DiscoverCard.feedFromResponses([
        card('y_song_module_1', [_song(1)]),
        card('y_hot', [_song(2)]),
        card('y_aisong', [_song(3)]),
        // 频道 / 长音频 / 实验室 / 盲盒：首版不渲染。
        card('y_channel', [_song(4)]),
        card('y_longaudio', [_song(5)]),
        card('y_lab', [_song(6)]),
        card('y_style', [_song(7)]),
      ]);

      expect(feed, hasLength(3));
      expect(feed.map((c) => c.title), ['卡片-y_song_module_1', '卡片-y_hot', '卡片-y_aisong']);
    });

    test('song_list 缺失时回落到 data.list', () {
      final feed = DiscoverCard.feedFromResponses([
        {
          'module': 'y_tag',
          'body': {
            'data': {
              'card_info': {'card_title': '喜欢周杰伦的也在听'},
              'list': [_song(9), _song(10)],
            },
          },
        },
      ]);

      expect(feed, hasLength(1));
      expect(feed.first.songs, hasLength(2));
      expect(feed.first.title, '喜欢周杰伦的也在听');
    });

    test('空歌曲卡片被丢弃，不进发现页', () {
      final feed = DiscoverCard.feedFromResponses([
        card('y_song_module_4', []),
        card('y_song_module_5', [_song(11)]),
      ]);
      expect(feed, hasLength(1));
      expect(feed.first.songs.first.songId, '11');
    });

    test('坏条目 / 坏卡片逐卡容错，不影响其余卡片', () {
      final feed = DiscoverCard.feedFromResponses([
        'not-a-map',
        {
          'module': 'y_song_module_6',
          // body 结构损坏：song_list 不是数组。
          'body': {
            'data': {
              'card_info': {'card_title': '坏卡'},
              'song_list': {'unexpected': true},
            },
          },
        },
        card('y_song_module_7', [_song(12)]),
      ]);

      expect(feed, hasLength(1));
      expect(feed.first.songs.first.songId, '12');
    });

    test('card_id 缺失时按 module 反查', () {
      final feed = DiscoverCard.feedFromResponses([
        {
          'module': 'y_song_module_14',
          'body': {
            'data': {'list': [_song(13)]},
          },
        },
      ]);
      expect(feed.first.cardId, 3014);
    });
  });
}
