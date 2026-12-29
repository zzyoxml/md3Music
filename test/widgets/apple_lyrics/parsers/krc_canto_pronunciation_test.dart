import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';

import '../../../test_helpers/krc_fixture.dart';

/// 粤语 KRC `[language:]` 逐字罗马字契约。
void main() {
  List<LyricLine> parseCanto() =>
      KrcParser.parse(readKrcFixture('canto_pronunciation_minimal.krc'));

  test('逐字罗马字被解析到 pronunciation', () {
    final lines = parseCanto();
    final words = lines.expand((line) => line.words).toList();

    expect(words.where((word) => word.hasPronunciation), hasLength(6));
    expect(lines.first.hasWordPronunciation, isTrue);
  });

  test('天真得只有你的读音与词间空格保持正确', () {
    final pairs = <String, String>{};
    for (final line in parseCanto()) {
      for (final word in line.words) {
        if (word.hasPronunciation) pairs[word.text] = word.pronunciation;
      }
    }

    expect(
      pairs.map((word, pronunciation) => MapEntry(word, pronunciation.trim())),
      {'天': 'tin', '真': 'zan', '得': 'da', '只': 'zi', '有': 'yau', '你': 'nei'},
    );
    expect(
      pairs.values.any((value) => value.endsWith(' ')),
      isTrue,
      reason: '必须保留词间空格，否则罗马字会连成一串',
    );
  });

  test('逐字音译成功后整行 roma 置空', () {
    final lines = parseCanto();

    expect(lines.any((line) => line.hasWordPronunciation), isTrue);
    expect(lines.every((line) => line.roma == null), isTrue);
  });

  test('音译只挂到 CJK 或假名等可读文字', () {
    for (final line in parseCanto()) {
      for (final word in line.words) {
        if (!word.hasPronunciation) continue;
        final readable = word.text.runes.any(
          (r) =>
              (r >= 0x3400 && r <= 0x4DBF) ||
              (r >= 0x4E00 && r <= 0x9FFF) ||
              (r >= 0x3040 && r <= 0x30FF),
        );
        expect(readable, isTrue, reason: '「${word.text}」不该挂音译');
      }
    }
  });

  test('无 language 的中文 KRC 完全不受影响', () {
    const mandarin = '[id:\$00000000]\n'
        '[ti:晴天]\n'
        '[12500,4200]<0,300,0>晴<300,400,0>天\n';

    final lines = KrcParser.parse(mandarin);

    expect(lines, hasLength(1));
    expect(lines.first.text, '晴天');
    expect(lines.first.hasWordPronunciation, isFalse);
    expect(lines.first.roma, isNull);
  });

  test('行数不匹配时整体放弃，不给错位读音', () {
    final langJson =
        '{"content":[{"language":0,"lyricContent":[["a","b"]]}]}';
    final b64 = base64Encode(utf8.encode(langJson));
    final krc = '[0,1000]<0,500,0>天<500,500,0>真\n'
        '[2000,1000]<0,500,0>得<500,500,0>只\n'
        '[language:$b64]\n';

    final lines = KrcParser.parse(krc);

    expect(lines, hasLength(2));
    expect(lines.every((line) => !line.hasWordPronunciation), isTrue);
  });
}
