// 歌曲分享链接协议（md3music://song/<hash>）往返与校验。
//
// 分享/接收两端共用同一套编码，任何一侧放宽校验都会让「点了链接没反应」这种
// 静默失败复活，这里把约定钉住。
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/song_share_link.dart';
import 'package:md3music/data/models/song.dart';

Song _onlineSong({String id = '0123456789ABCDEF0123456789abcdef'}) {
  return Song(
    id: id,
    title: '晴天',
    artist: '周杰伦',
    album: '叶惠美',
    duration: const Duration(seconds: 269),
    isOnline: true,
    albumId: '123',
    albumAudioId: '456',
  );
}

void main() {
  test('在线歌曲生成分享目标：hash 归一为小写，字段齐全', () {
    final target = songShareTargetFromSong(_onlineSong());
    expect(target, isNotNull);
    expect(target!.hash, '0123456789abcdef0123456789abcdef');
    expect(target.albumId, '123');
    expect(target.albumAudioId, '456');
    expect(target.title, '晴天');
    expect(target.artist, '周杰伦');
  });

  test('本地歌曲 / 非 32 位 id 不生成分享目标', () {
    expect(
      songShareTargetFromSong(
        const Song(
          id: 'local-1',
          title: '本地曲目',
          artist: '未知歌手',
          album: '',
          duration: Duration.zero,
        ),
      ),
      isNull,
    );
    expect(songShareTargetFromSong(_onlineSong(id: 'abc')), isNull);
    expect(songShareTargetFromSong(_onlineSong(id: 'z' * 32)), isNull);
  });

  test('分享链接往返解析：链接与 query 完整保留', () {
    final target = songShareTargetFromSong(_onlineSong())!;
    final uri = buildSongShareUri(target);
    expect(uri, startsWith('md3music://song/0123456789abcdef0123456789abcdef'));
    expect(uri, contains('albumId=123'));
    expect(uri, contains('albumAudioId=456'));

    final parsed = parseSongShareLink(uri);
    expect(parsed, target);
  });

  test('分享文案里能抠出链接（带前后文本与聊天标点）', () {
    final target = songShareTargetFromSong(_onlineSong())!;
    final text = buildSongShareText(target);
    expect(text, contains('MD3Music 给你分享了歌曲「晴天」'));
    expect(text, contains('md3music://song/'));

    final chat = '看看这个：\n$text\n。';
    final parsed = parseSongShareLink(chat);
    expect(parsed, isNotNull);
    expect(parsed!.hash, target.hash);
    expect(parsed.title, '晴天');
    expect(parsed.artist, '周杰伦');
  });

  test('分享文案使用自定义署名（当前登录用户昵称），空白署名回退 MD3Music', () {
    final target = songShareTargetFromSong(_onlineSong())!;
    final named = buildSongShareText(target, sharer: '小明');
    expect(named, startsWith('小明 给你分享了歌曲「晴天」'));
    expect(named, contains('md3music://song/'));
    expect(
      buildSongShareText(target, sharer: '   '),
      startsWith('MD3Music 给你分享了歌曲「晴天」'),
    );
  });

  test('缺失 query 的裸链接也可解析', () {
    const hash = '0123456789abcdef0123456789abcdef';
    final parsed = parseSongShareLink('md3music://song/$hash');
    expect(parsed, isNotNull);
    expect(parsed!.hash, hash);
    expect(parsed.title, '');
    expect(parsed.displayTitle, '未知歌曲');
  });

  test('拒绝非法结构：错误 host / hash 位数 / 多余路径 / 普通文本', () {
    const hash = '0123456789abcdef0123456789abcdef';
    expect(parseSongShareLink('md3music://album/$hash'), isNull);
    expect(parseSongShareLink('md3music://song/1234'), isNull);
    expect(parseSongShareLink('md3music://song/$hash/extra'), isNull);
    expect(parseSongShareLink('https://example.com/song/$hash'), isNull);
    expect(parseSongShareLink('随便聊聊 md3music 很好用'), isNull);
    expect(parseSongShareLink(''), isNull);
  });

  test('非法 hash 生成链接时直接抛错，不产出无效链接', () {
    const bad = SongShareTarget(hash: 'not-a-hash', title: 'x');
    expect(() => buildSongShareUri(bad), throwsArgumentError);
  });
}
