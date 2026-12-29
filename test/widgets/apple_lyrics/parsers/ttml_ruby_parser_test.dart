import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/ttml_parser.dart';

/// P2-1 Ruby 注音解析测试。
///
/// 覆盖：六种 `s:ruby` 角色的语义、注音不进正文、时间优先级三级回落、
/// 无注音行完全不受影响。
/// 期望值参照 LyricKt `TtmlLyricsParserTest.parsesRubyBaseAndAnnotationsWithIndependentTiming`。
void main() {
  group('TtmlParser.parse Ruby 注音', () {
    test('R1. container/base/baseContainer/text：正文只留 base，注音按时序拆分', () {
      const input = '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:s="http://www.w3.org/ns/ttml#styling"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <body><div>
    <p begin="1" end="5"><span s:ruby="container">
      <span s:ruby="baseContainer"><span s:ruby="base">別</span><span s:ruby="base">々</span></span>
      <span s:ruby="textContainer">
        <span s:ruby="text" begin="1.1" end="1.4">べつ</span>
        <span s:ruby="text" begin="1.4" end="1.7">べつ</span>
      </span>
      <span s:ruby="delimiter">()</span>
    </span></p>
  </div></body>
</tt>''';
      final result = TtmlParser.parse(input);

      expect(result, hasLength(1));
      final line = result.first;
      // 正文只保留 base，分隔符与假名都不进正文
      expect(line.text, '別々');
      expect(line.words, hasLength(1));

      final LyricWord word = line.words.first;
      expect(word.text, '別々');
      expect(word.ruby, hasLength(2));
      expect(word.ruby[0].text, 'べつ');
      expect(word.ruby[0].startTime, 1100);
      expect(word.ruby[0].endTime, 1400);
      expect(word.ruby[1].text, 'べつ');
      expect(word.ruby[1].startTime, 1400);
      expect(word.ruby[1].endTime, 1700);
      // word 自身无 begin/end，按注音包络取时间
      expect(word.startTime, 1100);
      expect(word.duration, 600);
    });

    test('R2. 注音无时间：word 用自身显式时间，注音时间保持为空', () {
      const input = '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:s="http://www.w3.org/ns/ttml#styling">
  <body><div>
    <p begin="2" end="3">
      <span begin="2" end="3"><span s:ruby="container">
        <span s:ruby="base">辺</span><span s:ruby="text">へん</span>
      </span></span>
    </p>
  </div></body>
</tt>''';
      final result = TtmlParser.parse(input);

      expect(result, hasLength(1));
      final LyricWord word = result.first.words.single;
      expect(word.text, '辺');
      expect(word.startTime, 2000);
      expect(word.duration, 1000);
      expect(word.ruby, hasLength(1));
      expect(word.ruby.first.text, 'へん');
      expect(word.ruby.first.startTime, isNull);
      expect(word.ruby.first.endTime, isNull);
      expect(word.ruby.first.hasTiming, isFalse);
    });

    test('R3. 容器显式 begin/end 优先于注音包络', () {
      const input = '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:s="http://www.w3.org/ns/ttml#styling">
  <body><div>
    <p begin="1" end="5">
      <span s:ruby="container" begin="1.2" end="1.8">
        <span s:ruby="base">漢</span>
        <span s:ruby="text" begin="3" end="4">かん</span>
      </span>
    </p>
  </div></body>
</tt>''';
      final result = TtmlParser.parse(input);

      final LyricWord word = result.first.words.single;
      // 容器区间 (1.2, 1.8) 胜过注音 fragment 的 (3.0, 4.0)
      expect(word.startTime, 1200);
      expect(word.duration, 600);
      expect(word.ruby.single.text, 'かん');
      expect(word.ruby.single.startTime, 3000);
    });

    test('R4. 非注音行完全不受影响（正文/字数/时间与改造前一致）', () {
      const input = '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml">
  <body><div>
    <p begin="1.000" end="2.000">
      <span begin="1.000" end="1.200">I</span><span begin="1.200" end="1.300"> </span><span begin="1.300" end="2.000">had</span>
    </p>
  </div></body>
</tt>''';
      final result = TtmlParser.parse(input);
      final line = result.first;

      expect(line.text, 'I had');
      expect(line.words, hasLength(3));
      expect(line.words[0].text, 'I');
      expect(line.words[0].startTime, 1000);
      expect(line.words[0].duration, 200);
      expect(line.hasRuby, isFalse);
      expect(line.words.every((LyricWord w) => w.ruby.isEmpty), isTrue);
    });

    test('R5. 多个注音 word 逐字排列，每个字带自己的注音', () {
      const input = '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:s="http://www.w3.org/ns/ttml#styling">
  <body><div>
    <p begin="1" end="3">
      <span s:ruby="container"><span s:ruby="base">別</span><span s:ruby="text">べつ</span></span>
      <span s:ruby="container"><span s:ruby="base">々</span><span s:ruby="text">べつ</span></span>
    </p>
  </div></body>
</tt>''';
      final result = TtmlParser.parse(input);

      final line = result.first;
      expect(line.text, '別々');
      expect(line.words, hasLength(2));
      expect(line.words[0].ruby.single.text, 'べつ');
      expect(line.words[1].ruby.single.text, 'べつ');
      expect(line.hasRuby, isTrue);
    });

    test('R6. 注音文本不含分隔符与残留空白', () {
      const input = '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:s="http://www.w3.org/ns/ttml#styling">
  <body><div>
    <p begin="1" end="2">
      <span s:ruby="container">
        <span s:ruby="base">花</span>
        <span s:ruby="textContainer"><span s:ruby="text"> はな </span></span>
        <span s:ruby="delimiter">（）</span>
      </span>
    </p>
  </div></body>
</tt>''';
      final result = TtmlParser.parse(input);

      final line = result.first;
      expect(line.text, '花');
      expect(line.words.single.ruby.single.text, 'はな');
    });

    test('R7. 注音属性缺失（普通 span）不产出注音，也不影响正文', () {
      const input = '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:s="http://www.w3.org/ns/ttml#styling">
  <body><div>
    <p begin="1" end="2"><span begin="1" end="2">普通歌词</span></p>
  </div></body>
</tt>''';
      final result = TtmlParser.parse(input);

      final line = result.first;
      expect(line.text, '普通歌词');
      expect(line.words.single.ruby, isEmpty);
      expect(line.hasRuby, isFalse);
    });
  });

  group('LyricRuby 值对象', () {
    test('相等性与哈希：文本与时间都参与', () {
      const a = LyricRuby('べつ', startTime: 1100, endTime: 1400);
      const b = LyricRuby('べつ', startTime: 1100, endTime: 1400);
      const c = LyricRuby('べつ');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == c, isFalse);
    });

    test('hasTiming：两端已知且区间非负才算有独立时间', () {
      expect(const LyricRuby('あ', startTime: 0, endTime: 0).hasTiming, isTrue);
      expect(const LyricRuby('あ', startTime: 100, endTime: 50).hasTiming, isFalse);
      expect(const LyricRuby('あ', startTime: 100).hasTiming, isFalse);
      expect(const LyricRuby('あ').hasTiming, isFalse);
    });

    test('LyricWord 带注音后相等性把注音纳入比较', () {
      const plain = LyricWord(startTime: 0, duration: 100, text: '別');
      const withRuby = LyricWord(
        startTime: 0,
        duration: 100,
        text: '別',
        ruby: <LyricRuby>[LyricRuby('べつ')],
      );
      expect(plain == withRuby, isFalse);
      expect(withRuby.hasRuby, isTrue);
      expect(plain.hasRuby, isFalse);
    });
  });
}
