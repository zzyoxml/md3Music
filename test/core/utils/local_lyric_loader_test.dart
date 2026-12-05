import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/utils/local_lyric_loader.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/lyric_parser_chain.dart';

/// LocalLyricLoader 单元测试
///
/// 覆盖：同目录 .lrc / .ttml 文件查找与读取、内嵌优先（无内嵌时回退文件）、
/// 无歌词文件返回 null。用临时目录模拟本地歌曲。
void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('lyric_loader_test');
  });

  tearDown(() {
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  File _write(String name, String content) {
    final f = File('${tempDir.path}${Platform.pathSeparator}$name');
    f.writeAsStringSync(content);
    return f;
  }

  test('L1. 音频无内嵌歌词时读取同目录同名 .lrc', () {
    // 构造一个无内嵌歌词的音频文件（用任意非音频内容模拟，readEmbeddedLyrics 会失败）
    final audio = _write('song.mp3', 'not a real mp3');
    _write('song.lrc', '[00:10.00]Hello world');

    final result = LocalLyricLoader.loadForAudio(audio.path);
    expect(result, '[00:10.00]Hello world');
  });

  test('L2. 无 .lrc 时回退 .ttml', () {
    final audio = _write('song.mp3', 'not a real mp3');
    _write('song.ttml', '<tt xmlns="http://www.w3.org/ns/ttml"></tt>');

    final result = LocalLyricLoader.loadForAudio(audio.path);
    expect(result, contains('<tt'));
  });

  test('L3. 无任何歌词文件返回 null', () {
    final audio = _write('song.mp3', 'not a real mp3');
    expect(LocalLyricLoader.loadForAudio(audio.path), isNull);
  });

  test('L4. 扩展名优先级：.lrc 优先于 .ttml', () {
    final audio = _write('song.mp3', 'not a real mp3');
    _write('song.lrc', '[00:10.00]LRC content');
    _write('song.ttml', '<tt xmlns="http://www.w3.org/ns/ttml">TTML</tt>');

    final result = LocalLyricLoader.loadForAudio(audio.path);
    expect(result, '[00:10.00]LRC content');
  });

  test('L5. 文件不存在返回 null', () {
    expect(
      LocalLyricLoader.loadForAudio(
          '${tempDir.path}${Platform.pathSeparator}missing.mp3'),
      isNull,
    );
  });
  test('L6. FLAC 内嵌歌词含 = 不被截断（audio_metadata_reader 1.4.1 bug 回归）', () {
    // 构造最小 FLAC：fLaC + STREAMINFO + VORBIS_COMMENT（LYRICS 为含 = 的 TTML XML）
    const lyrics = '<?xml version="1.0" encoding="utf-8"?><tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="0.000" end="5000">飞云之下</p></div></body></tt>';
    final flac = _buildFlacWithLyrics(lyrics);
    final f = File('${tempDir.path}${Platform.pathSeparator}song.flac');
    f.writeAsBytesSync(flac);

    final result = LocalLyricLoader.loadForAudio(f.path);
    // 必须是完整 XML，而非被 `=` 截断成 `<?xml version`
    expect(result, lyrics);
  });

  test('L7. MP3 内嵌 SYLT 同步歌词转换为普通 LRC', () {
    final f = File('${tempDir.path}${Platform.pathSeparator}song.mp3');
    f.writeAsBytesSync(_buildMp3WithSylt());

    final result = LocalLyricLoader.loadForAudio(f.path);

    expect(result, '[00:01.000]第一句\n[00:02.500]第二句');
  });

  test('L8. 本地双行 .lrc → 解析后第二行进 translation、第三行进 roma', () {
    final audio = _write('song.mp3', 'not a real mp3');
    _write(
      'song.lrc',
      '[00:19.25]今天我寒夜里看雪飘过\n'
      '[00:19.25]gam1 tin1 ngo5 hon4 je6 leoi5 hon3 syut3 piu1 gwo3\n'
      '[00:19.25]Today I watch the snow drift by\n'
      '[00:24.31]怀着冷却了的心窝漂远方',
    );

    final raw = LocalLyricLoader.loadForAudio(audio.path);
    expect(raw, isNotNull);

    final lines = LyricParserChain.parse(raw!);
    expect(lines, hasLength(2));
    expect(lines.first.startTime, 19250);
    expect(lines.first.text, '今天我寒夜里看雪飘过');
    expect(
      lines.first.translation,
      'gam1 tin1 ngo5 hon4 je6 leoi5 hon3 syut3 piu1 gwo3',
    );
    expect(lines.first.roma, 'Today I watch the snow drift by');
    expect(lines.last.text, '怀着冷却了的心窝漂远方');
  });

  test('L9. MP3 内嵌 USLT 歌词保留完整 LRC（audio_metadata_reader 1.8.1 吞首字符回归）', () {
    // 真实文件（浮光 - 周深.mp3）的 USLT：UTF-8 + 语言码 XXX + 描述符 LYRICS，
    // 正文首字符是 '['。第三方库取正文时会吞掉它，导致首行变成
    // `00:26.400]...` 被 LyricParserChain 判成静态歌词。
    const lyrics =
        '[00:26.400]<00:26.400>看<00:26.770>指<00:27.210>尖\n'
        '[00:38.380]<00:38.380>我<00:38.780>推<00:39.320>开';
    final f = File('${tempDir.path}${Platform.pathSeparator}song.mp3');
    f.writeAsBytesSync(_buildMp3WithUslt(lyrics));

    final result = LocalLyricLoader.loadForAudio(f.path);

    expect(result, isNotNull);
    expect(result!.startsWith('['), isTrue, reason: '歌词正文首字符不能被吞');
    final lines = LyricParserChain.parse(result);
    expect(LyricParserChain.detectFormat(result), LyricFormat.lrc);
    expect(lines, hasLength(2));
    expect(lines.first.startTime, 26400);
    expect(lines.first.text, '看指尖');
    expect(lines.first.words, isNotEmpty, reason: '增强型 LRC 应解析出逐字时间戳');
  });

  test('SAF content URI 优先使用 Song 缓存歌词', () async {
    final lyrics = await LocalLyricLoader.loadForSongAsync(
      localPath: 'content://media/audio/42',
      cachedLyrics: '[00:03.00]cached',
    );

    expect(lyrics, '[00:03.00]cached');
  });

  test('快速切换歌曲时串行排队读取下一首歌词', () async {
    final first = _write('first.mp3', 'not a real mp3');
    final next = _write('next.mp3', 'not a real mp3');
    _write('first.lrc', '[00:01.00]first');
    _write('next.lrc', '[00:02.00]next');
    final firstRead = LocalLyricLoader.loadForAudioAsync(first.path);
    final nextRead = LocalLyricLoader.loadForAudioAsync(next.path);

    expect(await firstRead, '[00:01.00]first');
    expect(await nextRead, '[00:02.00]next');
  });

  // issue #249 回归：高码率无损 m4a 动辄 45~95MB，旧实现按 16MB 整文件闸门
  // 直接放弃读取，播放页于是「暂无歌词」，而编辑页（走扫描快照）却有内容。
  // 新的 MP4 路径只读 moov，与文件体积无关。
  test('L10. 超过 16MB 闸门的 m4a 仍能读到 moov 内嵌 ©lyr', () {
    const lyrics = '[00:01.00]高码率也能读到\n[00:05.50]第二行';
    final file = File(
      '${tempDir.path}${Platform.pathSeparator}big.m4a',
    );
    file.writeAsBytesSync(_buildMp4WithLyrics(lyrics, padToBytes: 20 * 1024 * 1024));

    expect(file.lengthSync(), greaterThan(16 * 1024 * 1024));
    expect(LocalLyricLoader.loadForAudio(file.path), lyrics);
  });

  test('L11. moov 位于文件尾部的 m4a 也能读到 ©lyr', () {
    const lyrics = '[00:02.00]尾置 moov';
    final file = File(
      '${tempDir.path}${Platform.pathSeparator}trailing.m4a',
    );
    file.writeAsBytesSync(
      _buildMp4WithLyrics(lyrics, padToBytes: 1024 * 1024, trailingMoov: true),
    );

    expect(LocalLyricLoader.loadForAudio(file.path), lyrics);
  });
}

/// 构造含 `moov/udta/meta/ilst/©lyr` 的最小 MP4 二进制。
///
/// [padToBytes] 用于把文件撑到指定体积（模拟高码率无损 m4a 的 mdat 巨大体积）；
/// [trailingMoov] 为 true 时把 mdat 放前面、moov 放最后（QuickTime 常见封装）。
List<int> _buildMp4WithLyrics(
  String lyrics, {
  int padToBytes = 0,
  bool trailingMoov = false,
}) {
  // data box：4 字节类型标志(1=UTF-8) + 4 字节 locale + 文本
  final textBytes = utf8.encode(lyrics);
  final dataPayload = <int>[0, 0, 0, 1, 0, 0, 0, 0, ...textBytes];
  final dataBox = _mp4Box('data', dataPayload);
  // ©lyr box（fourcc 首字节 0xA9）
  final lyrBox = <int>[
    ..._u32be(8 + dataBox.length),
    0xA9,
    ...'lyr'.codeUnits,
    ...dataBox,
  ];
  final ilstBox = _mp4Box('ilst', lyrBox);
  // meta 是 full box：多 4 字节 version/flags
  final metaBox = _mp4Box('meta', <int>[0, 0, 0, 0, ...ilstBox]);
  final udtaBox = _mp4Box('udta', metaBox);
  final moovBox = _mp4Box('moov', udtaBox);

  // ftyp（最小合法头）
  final ftypBox = _mp4Box('ftyp', 'M4A '.codeUnits);

  final out = <int>[...ftypBox];
  if (trailingMoov) {
    if (padToBytes > 0) out.addAll(_mp4Box('mdat', List<int>.filled(padToBytes, 0)));
    out.addAll(moovBox);
  } else {
    out.addAll(moovBox);
    if (padToBytes > 0) out.addAll(_mp4Box('mdat', List<int>.filled(padToBytes, 0)));
  }
  return out;
}

List<int> _mp4Box(String type, List<int> payload) => [
  ..._u32be(8 + payload.length),
  ...type.codeUnits,
  ...payload,
];

List<int> _u32be(int v) =>
    [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];

/// 构造含 LYRICS 标签的最小 FLAC 二进制（fLaC + STREAMINFO + VORBIS_COMMENT）。
List<int> _buildFlacWithLyrics(String lyrics) {
  final out = <int>[];
  out.addAll('fLaC'.codeUnits);
  // STREAMINFO：type=0，非末块，len=34
  _appendFlacBlock(out, 0, false, List<int>.filled(34, 0));
  // VORBIS_COMMENT：type=4，末块
  final vendor = utf8.encode('test');
  final comment = utf8.encode('LYRICS=$lyrics');
  final vorbis = <int>[]
    ..addAll(_u32le(vendor.length))
    ..addAll(vendor)
    ..addAll(_u32le(1)) // comment 数
    ..addAll(_u32le(comment.length))
    ..addAll(comment);
  _appendFlacBlock(out, 4, true, vorbis);
  return out;
}

void _appendFlacBlock(List<int> out, int type, bool isLast, List<int> data) {
  out.add((isLast ? 0x80 : 0) | type);
  out.add((data.length >> 16) & 0xFF);
  out.add((data.length >> 8) & 0xFF);
  out.add(data.length & 0xFF);
  out.addAll(data);
}

List<int> _u32le(int v) =>
    [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

List<int> _buildMp3WithUslt(String lyrics) {
  final payload = <int>[
    3, // UTF-8
    ...'XXX'.codeUnits, // 语言码
    ...utf8.encode('LYRICS'),
    0, // 内容描述符终止符
    ...utf8.encode(lyrics),
  ];

  final frame = <int>[
    ...'USLT'.codeUnits,
    ..._synchsafe(payload.length),
    0,
    0,
    ...payload,
  ];
  final header = <int>[
    ...'ID3'.codeUnits,
    4,
    0,
    0,
    ..._synchsafe(frame.length),
  ];
  return [...header, ...frame];
}

List<int> _buildMp3WithSylt() {
  final payload = <int>[
    3, // UTF-8
    ...utf8.encode('eng'),
    2, // 时间戳单位：毫秒
    1, // 内容类型：歌词
    0, // 空描述
  ];
  _appendSyltEntry(payload, '第一句', 1000);
  _appendSyltEntry(payload, '第二句', 2500);

  final frame = <int>[
    ...'SYLT'.codeUnits,
    ..._synchsafe(payload.length),
    0,
    0,
    ...payload,
  ];
  final header = <int>[
    ...'ID3'.codeUnits,
    4,
    0,
    0,
    ..._synchsafe(frame.length),
  ];
  return [...header, ...frame];
}

void _appendSyltEntry(List<int> payload, String text, int timestamp) {
  payload
    ..addAll(utf8.encode(text))
    ..add(0)
    ..addAll([
      (timestamp >> 24) & 0xFF,
      (timestamp >> 16) & 0xFF,
      (timestamp >> 8) & 0xFF,
      timestamp & 0xFF,
    ]);
}

List<int> _synchsafe(int value) => [
  (value >> 21) & 0x7F,
  (value >> 14) & 0x7F,
  (value >> 7) & 0x7F,
  value & 0x7F,
];
