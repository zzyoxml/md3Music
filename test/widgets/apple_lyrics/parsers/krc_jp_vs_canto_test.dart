import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';

import '../../../test_helpers/krc_fixture.dart';

/// 日语注音与粤语罗马字是互斥的两条读音通道。
void main() {
  test('日语有 kana 时走注音，不叠加罗马字音译', () {
    final lines = KrcParser.parse(readKrcFixture('japanese_kana_minimal.krc'));

    expect(lines.any((line) => line.hasRuby), isTrue);
    expect(lines.every((line) => !line.hasWordPronunciation), isTrue);
  });

  test('日语无 kana 时允许走逐字音译', () {
    final krc = '[0,3000]'
        '<0,400,0>単<400,400,0>純<800,400,0>な'
        '\n[kana:]'
        '\n[language:eyJjb250ZW50IjpbeyJsYW5ndWFnZSI6MCwibHlyaWNDb250ZW50IjpbWyJ0YSBuICIsImp1IG4gIiwibmEgIl1dfV19]';

    final lines = KrcParser.parse(krc);

    expect(lines, hasLength(1));
    expect(lines.first.hasWordPronunciation, isTrue);
    expect(lines.first.hasRuby, isFalse);
  });

  test('粤语走逐字音译且无注音', () {
    final lines = KrcParser.parse(readKrcFixture('canto_pronunciation_minimal.krc'));

    expect(lines.any((line) => line.hasWordPronunciation), isTrue);
    expect(lines.every((line) => !line.hasRuby), isTrue);
  });

  test('两种元数据同时存在时只保留假名注音', () {
    final withBoth = '[0,3000]'
        '<0,1000,0>夢<1000,1000,0>な<2000,1000,0>ら'
        '\n[kana:1ゆ(0,1000)1な(1000,1000)1ら(2000,1000)]'
        '\n[language:eyJjb250ZW50IjpbeyJsYW5ndWFnZSI6MCwibHlyaWNDb250ZW50IjpbWyJ5dW1lICIsIm5hICIsInJhICJdXX1dfQ==]';

    final line = KrcParser.parse(withBoth).single;

    expect(line.hasRuby, isTrue);
    expect(line.hasWordPronunciation, isFalse);
  });
}
