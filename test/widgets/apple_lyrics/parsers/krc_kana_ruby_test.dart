import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/lyric_parser_chain.dart';

import '../../../test_helpers/krc_fixture.dart';

/// KRC `[kana:]` 到逐字注音的确定性最小契约。
void main() {
  test('带时间的 kana token 产出逐字注音', () {
    final lines = KrcParser.parse(readKrcFixture('japanese_kana_minimal.krc'));

    expect(lines, isNotEmpty);
    final words = lines.expand((line) => line.words).toList();
    expect(words.where((word) => word.hasRuby), hasLength(3));
    expect(words.map((word) => word.text), ['夢', '忘', '物']);
  });

  test('注音内容与汉字对应：夢←ゆめ / 忘←わす / 物←もの', () {
    final lines = KrcParser.parse(readKrcFixture('japanese_kana_minimal.krc'));
    final pairs = <String, String>{
      for (final line in lines)
        for (final word in line.words)
          if (word.hasRuby) word.text: word.ruby.first.text,
    };

    expect(pairs, {'夢': 'ゆめ', '忘': 'わす', '物': 'もの'});
  });

  test('正文文本与逐字时间不被注音改动', () {
    final lines = KrcParser.parse(readKrcFixture('japanese_kana_minimal.krc'));

    for (final line in lines) {
      if (line.words.isEmpty) continue;
      expect(line.words.map((word) => word.text).join(), line.text);
      expect(line.words.first.startTime, greaterThanOrEqualTo(0));
    }
  });

  test('在线 LyricParserChain 同样识别 KRC 并保留注音', () {
    final source = readKrcFixture('japanese_kana_minimal.krc');
    final lines = LyricParserChain.parse(source);

    expect(LyricParserChain.detectFormat(source), LyricFormat.krc);
    expect(lines.expand((line) => line.words).where((word) => word.hasRuby),
        hasLength(3));
  });

  test('无 kana 的中文 KRC 完全不受影响', () {
    const chineseKrc = '[id:\$00000000]\n'
        '[ar:某歌手]\n'
        '[ti:某歌名]\n'
        '[12500,4200]<0,300,0>晴<300,400,0>天\n';

    final lines = KrcParser.parse(chineseKrc);

    expect(lines, hasLength(1));
    expect(lines.first.text, '晴天');
    expect(lines.first.hasRuby, isFalse);
    expect(lines.first.words.every((word) => word.ruby.isEmpty), isTrue);
  });

  test('kana token 无时间时被忽略', () {
    const onlyMeta = '[0,1000]<0,1000,0>あ\n'
        '[kana:1し1きょく1へん1きょく]\n';

    final lines = KrcParser.parse(onlyMeta);

    expect(lines, hasLength(1));
    expect(lines.first.hasRuby, isFalse);
  });
}
