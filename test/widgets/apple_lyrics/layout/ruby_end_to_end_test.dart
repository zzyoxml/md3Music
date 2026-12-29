import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/lyric_parser_chain.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// P2-1 端到端：TTML 解析 → 行高测量 → 注音带布局。
///
/// 验证「解析出来的注音真的会改变行高，并排出一条可用的注音带」，
/// 以及无注音的歌词在整条链路上逐值不变（零回归）。
void main() {
  const String rubyTtml = '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:s="http://www.w3.org/ns/ttml#styling"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <body><div>
    <p begin="1" end="3">
      <span s:ruby="container">
        <span s:ruby="base">花</span>
        <span s:ruby="text">はな</span>
      </span>
    </p>
    <p begin="4" end="6"><span begin="4" end="6">普通歌词</span></p>
  </div></body>
</tt>''';

  testWidgets('E1. 端到端：TTML 注音被解析，含注音行行高更大，无注音行不变', (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox(width: 400)));
    final List<LyricLine> lines = LyricParserChain.parse(rubyTtml);
    expect(lines, hasLength(2));

    final LyricLine rubyLine = lines[0];
    final LyricLine plainLine = lines[1];
    expect(rubyLine.text, '花');
    expect(rubyLine.hasRuby, isTrue);
    expect(plainLine.hasRuby, isFalse);

    const double fontSize = 20;
    final double mainLineHeight = fontSize * LyricLayout.lineHeight;
    const double maxWidth = 360;

    final double hRuby = LyricLayout.measureLineHeight(
      rubyLine,
      fontSize,
      mainLineHeight,
      maxWidth,
    );
    final double hPlain = LyricLayout.measureLineHeight(
      plainLine,
      fontSize,
      mainLineHeight,
      maxWidth,
    );
    final double band = LyricRubyLayout.bandHeightForLine(rubyLine, fontSize);

    expect(band, greaterThan(0));
    // 含注音行比无注音行恰好多一条注音带（两者都是单视觉行）
    expect(hRuby - hPlain, closeTo(band, 0.5));
  });

  testWidgets('E2. 无注音歌词：行高与改造前逐值一致（零回归）', (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox(width: 400)));
    const String plainTtml = '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml">
  <body><div>
    <p begin="1" end="3"><span begin="1" end="2">Hello</span><span begin="2" end="3"> world</span></p>
  </div></body>
</tt>''';
    final List<LyricLine> lines = LyricParserChain.parse(plainTtml);
    expect(lines, hasLength(1));
    final LyricLine line = lines.single;
    expect(line.hasRuby, isFalse);

    const double fontSize = 20;
    final double mainLineHeight = fontSize * LyricLayout.lineHeight;
    final double measured = LyricLayout.measureLineHeight(
      line,
      fontSize,
      mainLineHeight,
      360,
    );
    // 无注音 → 只由换行计划决定，注音带贡献为 0
    expect(LyricRubyLayout.bandHeightForLine(line, fontSize), 0);
    expect(measured, greaterThan(0));

    // 与「把 words 全清空注音」的同一行相比也必须相等
    final LyricLine stripped = line.copyWith(
      words: line.words
          .map((LyricWord w) => LyricWord(
                startTime: w.startTime,
                duration: w.duration,
                text: w.text,
              ))
          .toList(),
    );
    expect(
      LyricLayout.measureLineHeight(stripped, fontSize, mainLineHeight, 360),
      closeTo(measured, 1e-9),
    );
  });

  testWidgets('E3. 注音带落点覆盖每个带注音的字，且都在该行宽度范围内', (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox(width: 400)));
    final List<LyricLine> lines = LyricParserChain.parse(rubyTtml);
    final LyricLine line = lines.first;
    const double fontSize = 20;

    final List<RubyRun> runs = rubyRunsForRowMeasured(
      words: line.words,
      mainFontSize: fontSize,
    );
    expect(runs, hasLength(line.words.length));
    final List<RubyRun> painted =
        runs.where((RubyRun r) => r.text.isNotEmpty).toList();
    expect(painted, hasLength(1));
    expect(painted.single.text, 'はな');

    // 注音宽度接近正文半号字宽量级，不应异常巨大
    expect(painted.single.width, greaterThan(0));
    expect(painted.single.width, lessThan(200));
  });

  testWidgets('E4. 注音不改变正文文本（渲染文本 = 解析文本）', (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox(width: 400)));
    final List<LyricLine> lines = LyricParserChain.parse(rubyTtml);
    final LyricLine line = lines.first;
    // 正文里不得出现假名或分隔符
    expect(line.text.contains('はな'), isFalse);
    expect(line.text.contains('('), isFalse);
    expect(line.text, '花');
    // words 拼接应等于行文本
    expect(line.words.map((LyricWord w) => w.text).join(), line.text);
  });

  testWidgets('E5. 关闭注音开关：行高恰好少一条注音带，正文逐值不变', (
    WidgetTester tester,
  ) async {
    // setShowRuby 写 SharedPreferences：未装 mock 会永久挂起。
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await tester.pumpWidget(const MaterialApp(home: SizedBox(width: 400)));
    final List<LyricLine> lines = LyricParserChain.parse(rubyTtml);
    final LyricLine rubyLine = lines.first;
    const double fontSize = 20;
    final double mainLineHeight = fontSize * LyricLayout.lineHeight;
    const double maxWidth = 360;

    final double withRuby = LyricLayout.measureLineHeight(
      rubyLine,
      fontSize,
      mainLineHeight,
      maxWidth,
    );
    final double band = LyricRubyLayout.bandHeightForLine(rubyLine, fontSize);
    expect(band, greaterThan(0));

    await LyricPreferences.instance.setShowRuby(false);
    addTearDown(() => LyricPreferences.instance.setShowRuby(true));

    final double withoutRuby = LyricLayout.measureLineHeight(
      rubyLine,
      fontSize,
      mainLineHeight,
      maxWidth,
    );
    // 关闭后行高正好回缩一条带高：证明注音带是**额外**高度，且开关只影响它。
    expect(withoutRuby, closeTo(withRuby - band, 0.5));
    // 源数据不被开关破坏：重新打开仍是原来的文本与注音。
    expect(rubyLine.text, '花');
    expect(rubyLine.hasRuby, isTrue);
  });
}
