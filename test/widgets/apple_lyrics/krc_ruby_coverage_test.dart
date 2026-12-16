import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/lyric_parser_chain.dart';

/// 核实「在线播放的 KRC 歌词能否显示注音」。
///
/// 结论锁定为可执行断言：KRC 的 `<offset,duration,property>` 里没有注音槽位，
/// 解析出的 word.ruby 恒为空 → P2-1 的注音渲染对 KRC 不生效。
void main() {
  // 酷狗真实 KRC 结构（含 [kana:] 元数据头与逐字标签）
  const String sampleKrc = '[id:\$00000000]\r\n'
      '[ar:トゲナシトゲアリ]\r\n'
      '[ti:運命の華]\r\n'
      '[kana:かな]\r\n'
      '[12500,4200]<0,300,0>運<300,400,0>命<700,500,0>の<1200,600,0>華\r\n'
      '[16700,3800]<0,250,0>が<250,350,0>咲<600,500,0>く';

  test('K1. 在线 KRC 解析后无任何注音（word.ruby 恒为空）', () {
    final List<LyricLine> lines = KrcParser.parse(sampleKrc);

    expect(lines, hasLength(2));
    expect(lines[0].text, '運命の華');
    expect(lines[0].words, hasLength(4));
    // 正文与逐字时间都正常
    expect(lines[0].words.first.text, '運');
    expect(lines[0].words.first.startTime, 12500);

    // 关键：没有任何注音
    for (final LyricLine line in lines) {
      expect(line.hasRuby, isFalse, reason: 'KRC 不携带注音');
      for (final LyricWord w in line.words) {
        expect(w.ruby, isEmpty, reason: 'KRC word 无 ruby 字段');
      }
    }
  });

  test('K2. 走在线播放同一条链路（LyricParserChain）仍然无注音', () {
    final List<LyricLine> lines = LyricParserChain.parse(sampleKrc);
    expect(LyricParserChain.detectFormat(sampleKrc), LyricFormat.krc);
    expect(lines, isNotEmpty);
    expect(lines.every((LyricLine l) => !l.hasRuby), isTrue);
  });

  test('K3. [kana:] 只是被跳过的元数据头，不产生注音数据', () {
    final List<LyricLine> lines = KrcParser.parse(sampleKrc);
    // 元数据行不会变成歌词行
    expect(
      lines.any((LyricLine l) => l.text.contains('kana')),
      isFalse,
    );
    // 也不会把 kana 值挂到任何字上
    expect(
      lines.any((LyricLine l) => l.hasRuby),
      isFalse,
    );
  });

  test('K4. 对照：TTML 才带注音（说明注音来源是 TTML，不是 KRC）', () {
    const String ttml = '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:s="http://www.w3.org/ns/ttml#styling">
  <body><div>
    <p begin="1" end="3">
      <span s:ruby="container"><span s:ruby="base">花</span><span s:ruby="text">はな</span></span>
    </p>
  </div></body>
</tt>''';
    final List<LyricLine> lines = LyricParserChain.parse(ttml);
    expect(LyricParserChain.detectFormat(ttml), LyricFormat.ttml);
    expect(lines.single.hasRuby, isTrue);
  });
}
