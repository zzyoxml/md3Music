import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/utils/lyric_identity.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/data/repositories/song_match_repository.dart';

Song _song({
  String id = 'song-1',
  String title = '晴天',
  String artist = '周杰伦',
  bool isOnline = true,
  String? localPath,
  int durationMs = 180000,
  String? albumAudioId,
}) => Song(
  id: id,
  title: title,
  artist: artist,
  album: '叶惠美',
  duration: Duration(milliseconds: durationMs),
  isOnline: isOnline,
  localPath: localPath,
  albumAudioId: albumAudioId,
);

void main() {
  group('resolveLyricIdentity', () {
    test('在线歌曲用 id 作为 hash，检索词为「歌名 艺术家」', () {
      final identity = resolveLyricIdentity(_song());

      expect(identity.hash, 'song-1');
      expect(identity.key, 'song-1');
      expect(identity.searchName, '晴天 周杰伦');
      expect(identity.localIdentity, isNull);
      expect(identity.durationMs, 180000);
    });

    test('本地歌曲 hash 为空，身份键用本地路径', () {
      final identity = resolveLyricIdentity(
        _song(isOnline: false, localPath: '/storage/Music/晴天.mp3'),
      );

      expect(identity.hash, '');
      expect(identity.localIdentity, '/storage/Music/晴天.mp3');
      expect(identity.key, 'local_/storage/Music/晴天.mp3');
      expect(identity.canSearchByKeywords, isTrue);
    });

    test('检索词剥离 .mp3/.flac 等音频扩展名后缀', () {
      final identity = resolveLyricIdentity(
        _song(title: '晴天.mp3'),
      );

      expect(identity.searchName, '晴天 周杰伦');
    });

    test('本地歌曲无路径时，身份键退化为剥离后缀后的检索词', () {
      final local = resolveLyricIdentity(
        _song(
          title: '歌曲名.flac',
          artist: '未知艺术家',
          isOnline: false,
          localPath: null,
        ),
      );

      expect(local.searchName, '歌曲名');
      expect(local.key, 'local_歌曲名');
    });

    test('歌手未知时检索词只取歌名', () {
      final identity = resolveLyricIdentity(
        _song(artist: '未知艺术家', title: '夜曲'),
      );

      expect(identity.searchName, '夜曲');
    });

    test('命中匹配记忆时用记忆里的官方 hash', () {
      final match = SongMatchInfo(
        localId: 'local-1',
        hash: 'matched-hash',
        title: '晴天',
        artist: '周杰伦',
      );
      final identity = resolveLyricIdentity(_song(), match: match);

      expect(identity.hash, 'matched-hash');
      expect(identity.key, 'matched-hash');
    });

    test('匹配记忆被否决或未命中时退回在线 id', () {
      final dismissed = SongMatchInfo(
        localId: 'local-1',
        hash: '',
        dismissed: true,
      );
      final identity = resolveLyricIdentity(_song(), match: dismissed);

      expect(identity.hash, 'song-1');
    });
  });
}