import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/utils/lyric_pronunciation.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/ttml_parser.dart';

/// P2-2 逐字音译测试。
///
/// 覆盖：TTML 带时间 span → 逐字配对、整行音译去重、逐字音译存在时整行置空、
/// 无逐字音译时退回整行（现状不变）。
void main() {
  group('LyricPronunciation 去重', () {
    test('D1. 音译与原文实质相同 → 丢弃（罗马字歌）', () {
      expect(
        LyricPronunciation.shouldDropAsDuplicate('Hello', 'Hello'),
        isTrue,
      );
      expect(
        LyricPronunciation.shouldDropAsDuplicate('メロディー', 'メロディー'),
        isTrue,
      );
    });

    test('D2. 仅分词不同的纯拉丁 → 丢弃；非拉丁不算重复', () {
      expect(
        LyricPronunciation.shouldDropAsDuplicate('Good night', 'Goodnight'),
        isTrue,
      );
      // 日文原文配罗马字：必须保留（真音译信息）
      expect(
        LyricPronunciation.shouldDropAsDuplicate('運命の華', 'unmei no hana'),
        isFalse,
      );
      // 中文原文配拼音：保留
      expect(
        LyricPronunciation.shouldDropAsDuplicate('命运', 'ming yun'),
        isFalse,
      );
    });

    test('D3. 空音译不触发丢弃', () {
      expect(LyricPronunciation.shouldDropAsDuplicate('abc', ''), isFalse);
    });

    test('D4. availableReading：逐字音译存在时整行置空（避免重复两遍）', () {
      expect(
        LyricPronunciation.availableReading(
          original: '運命の華',
          lineReading: 'unmei no hana',
          wordLevel: true,
        ),
        '',
      );
      expect(
        LyricPronunciation.availableReading(
          original: '運命の華',
          lineReading: 'unmei no hana',
          wordLevel: false,
        ),
        'unmei no hana',
      );
    });

    test('D5. availableReading：重复音译返回空串', () {
      expect(
        LyricPronunciation.availableReading(
          original: 'Hello',
          lineReading: 'Hello',
          wordLevel: false,
        ),
        '',
      );
    });
  });

  group('TTML 逐字音译解析', () {
    const String ttmlWithWordReadings =
        '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <body><div>
    <p begin="1" end="5">
      <span begin="1" end="1.5">運</span><span begin="1.5" end="2">命</span><span begin="2" end="4">の華</span>
      <span ttm:role="x-romanization">
        <span begin="1" end="1.5">un</span><span begin="1.5" end="2">mei</span><span begin="2" end="4">no hana</span>
      </span>
    </p>
  </div></body>
</tt>''';

    test('P1. 带时间的 x-romanization span → 逐字配对到对应字', () {
      final List<LyricLine> lines = TtmlParser.parse(ttmlWithWordReadings);
      expect(lines, hasLength(1));
      final LyricLine line = lines.first;

      expect(line.text, '運命の華');
      expect(line.words, hasLength(3));
      expect(line.words[0].pronunciation, 'un');
      expect(line.words[1].pronunciation, 'mei');
      expect(line.words[2].pronunciation, 'no hana');
      expect(line.hasWordPronunciation, isTrue);
    });

    test('P2. 逐字音译存在时整行 roma 置空（不重复显示）', () {
      final List<LyricLine> lines = TtmlParser.parse(ttmlWithWordReadings);
      expect(lines.first.roma, isNull);
    });

    test('P3. x-romanization 无内部时间 span → 不产逐字音译，退回整行音译', () {
      const String ttmlLineLevel =
          '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <body><div>
    <p begin="1" end="3">
      <span begin="1" end="3">運命</span>
      <span ttm:role="x-romanization">unmei</span>
    </p>
  </div></body>
</tt>''';
      final List<LyricLine> lines = TtmlParser.parse(ttmlLineLevel);
      final LyricLine line = lines.first;
      expect(line.hasWordPronunciation, isFalse);
      expect(line.words.every((LyricWord w) => w.pronunciation.isEmpty), isTrue);
      // 整行音译保留（现状行为不变）
      expect(line.roma, 'unmei');
    });

    test('P4. 无音译的歌词完全不受影响（零回归）', () {
      const String plain =
          '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml">
  <body><div>
    <p begin="1" end="2"><span begin="1" end="1.5">I</span><span begin="1.5" end="2">had</span></p>
  </div></body>
</tt>''';
      final List<LyricLine> lines = TtmlParser.parse(plain);
      final LyricLine line = lines.first;
      expect(line.hasWordPronunciation, isFalse);
      expect(line.roma, isNull);
      expect(line.words, hasLength(2));
      expect(line.words[0].text, 'I');
      expect(line.words[0].pronunciation, '');
    });

    test('P5. 与 ruby 注音共存：注音与音译互不干扰', () {
      const String both =
          '''<?xml version="1.0" encoding="utf-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:s="http://www.w3.org/ns/ttml#styling"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <body><div>
    <p begin="1" end="3">
      <span begin="1" end="3" s:ruby="container">
        <span s:ruby="base">花</span><span s:ruby="text">はな</span>
      </span>
      <span ttm:role="x-romanization"><span begin="1" end="3">hana</span></span>
    </p>
  </div></body>
</tt>''';
      final List<LyricLine> lines = TtmlParser.parse(both);
      final LyricWord w = lines.first.words.single;
      expect(w.text, '花');
      expect(w.hasRuby, isTrue);
      expect(w.ruby.single.text, 'はな');
      expect(w.pronunciation, 'hana');
    });
  });

  group('LyricWord 音译字段语义', () {
    test('W1. pronunciation 参与相等性与哈希', () {
      const a = LyricWord(
        startTime: 0,
        duration: 100,
        text: '花',
        pronunciation: 'hana',
      );
      const b = LyricWord(
        startTime: 0,
        duration: 100,
        text: '花',
        pronunciation: 'hana',
      );
      const c = LyricWord(startTime: 0, duration: 100, text: '花');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == c, isFalse);
      expect(a.hasPronunciation, isTrue);
      expect(c.hasPronunciation, isFalse);
    });
  });
}
