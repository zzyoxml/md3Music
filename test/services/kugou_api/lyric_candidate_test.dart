import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/services/kugou_api/lyric_candidate.dart';

void main() {
  group('LyricCandidate.fromJson', () {
    test('解析完整候选并归一字段', () {
      final candidate = LyricCandidate.fromJson({
        'id': 'lyric-1',
        'accesskey': 'key-1',
        'download_id': 'dl-1',
        'krctype': 1,
        'contenttype': 0,
        'content_format': 2,
        'score': 87,
        'duration': 245000,
        'product_from': '官方推荐歌词',
        'song': '晴天',
        'singer': '周杰伦',
        'language': '国语',
        'nickname': '上传者',
        'adjust': 120,
      });

      expect(candidate.id, 'lyric-1');
      expect(candidate.accesskey, 'key-1');
      expect(candidate.downloadId, 'dl-1');
      expect(candidate.krctype, 1);
      expect(candidate.contenttype, 0);
      expect(candidate.contentFormat, 2);
      expect(candidate.score, 87);
      expect(candidate.durationMs, 245000);
      expect(candidate.productFrom, '官方推荐歌词');
      expect(candidate.song, '晴天');
      expect(candidate.singer, '周杰伦');
      expect(candidate.language, '国语');
      expect(candidate.nickname, '上传者');
      expect(candidate.adjust, 120);
    });

    test('兼容下划线/驼峰两套字段名与字符串数字', () {
      final candidate = LyricCandidate.fromJson({
        'id': 42,
        'access_key': 'key-42',
        'krc_type': '1',
        'content_type': '2',
        'productFrom': 'ugc',
        'song_name': '夜曲',
        'score': '66',
        'duration': '201',
      });

      expect(candidate.id, '42');
      expect(candidate.accesskey, 'key-42');
      expect(candidate.krctype, 1);
      expect(candidate.contenttype, 2);
      expect(candidate.productFrom, 'ugc');
      expect(candidate.song, '夜曲');
      expect(candidate.score, 66);
      // 秒口径（201）归一成毫秒
      expect(candidate.durationMs, 201000);
    });

    test('缺字段时安全降级为空值而非抛错', () {
      final candidate = LyricCandidate.fromJson({'id': 'only-id'});

      expect(candidate.id, 'only-id');
      expect(candidate.accesskey, isNull);
      expect(candidate.score, 0);
      expect(candidate.durationMs, 0);
      expect(candidate.productFrom, isNull);
      expect(candidate.isUsable, isFalse, reason: '缺 accesskey 不可下载');
    });
  });

  group('能力与展示口径', () {
    LyricCandidate build(Map<String, dynamic> extra) => LyricCandidate.fromJson({
      'id': 'x',
      'accesskey': 'k',
      ...extra,
    });

    test('isUsable / isScrollable / isWordByWord', () {
      expect(build({'contenttype': 2}).isScrollable, isFalse);
      expect(build({'contenttype': 0}).isScrollable, isTrue);
      expect(build({'krctype': 1}).isWordByWord, isTrue);
      expect(build({'krctype': 0}).isWordByWord, isFalse);
    });

    test('sourceLabel 区分官方/用户上传/未知', () {
      expect(build({'product_from': '官方推荐歌词'}).sourceLabel, '官方推荐');
      expect(build({'product_from': 'ugc'}).sourceLabel, '用户上传');
      expect(build({'product_from': '第三方'}).sourceLabel, '第三方');
      expect(build({}).sourceLabel, '未知来源');
    });

    test('key 用 id:accesskey，accesskey 缺失时以空串占位', () {
      expect(build({'id': 'aa', 'accesskey': 'bb'}).key, 'aa:bb');
      expect(build({'id': 'aa', 'accesskey': null}).key, 'aa:');
    });
  });

  group('listFromSearchPayload', () {
    test('取 candidates 并跳过无 id 的坏条目', () {
      final list = LyricCandidate.listFromSearchPayload({
        'candidates': [
          {'id': 'a', 'accesskey': 'ka'},
          {'accesskey': 'no-id'},
          {'id': 'b', 'accesskey': 'kb'},
          'not-a-map',
        ],
      });

      expect(list.map((c) => c.id), ['a', 'b']);
    });

    test('candidates 为空时退回 info', () {
      final list = LyricCandidate.listFromSearchPayload({
        'candidates': <Object>[],
        'info': [
          {'id': 'from-info', 'accesskey': 'k'},
        ],
      });

      expect(list.single.id, 'from-info');
    });

    test('兼容 data 包裹与 JSON 字符串', () {
      final wrapped = LyricCandidate.listFromSearchPayload({
        'data': {
          'candidates': [
            {'id': 'wrapped', 'accesskey': 'k'},
          ],
        },
      });
      expect(wrapped.single.id, 'wrapped');

      final asString = LyricCandidate.listFromSearchPayload({
        'candidates':
            '[{"id":"string-candidate","accesskey":"k"}]',
      });
      expect(asString.single.id, 'string-candidate');
    });

    test('结构异常返回空表而不是抛错', () {
      expect(LyricCandidate.listFromSearchPayload(null), isEmpty);
      expect(LyricCandidate.listFromSearchPayload({'candidates': 'oops'}),
          isEmpty);
      expect(LyricCandidate.listFromSearchPayload(<String, dynamic>{}),
          isEmpty);
    });
  });

  test('toJson → fromJson 往返保持版本身份与展示字段', () {
    final source = LyricCandidate.fromJson({
      'id': 'rt',
      'accesskey': 'key',
      'score': 80,
      'duration': 180000,
      'product_from': '官方推荐歌词',
      'krctype': 1,
      'contenttype': 0,
      'song': '歌名',
      'singer': '歌手',
      'language': '粤语',
    });

    final restored = LyricCandidate.fromJson(source.toJson());

    expect(restored, source);
    expect(restored.key, source.key);
  });
}