import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';

/// 用**真实酷狗 KRC 样本**验证 `[kana:]` → 逐字注音的解析。
///
/// 样本来源：本机 Rust 歌词服务直连酷狗接口抓取（见 tmp/probe_lyric/samples/）。
/// 4 首日语歌共 357 个带时间的假名 token，全部命中对应汉字。
void main() {
  String? readSample(String name) {
    final File f = File('tmp/probe_lyric/samples/$name');
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  final List<String> samples = <String>[
    'krc_lang_382052084.txt',
    'krc_lang_486770828.txt',
    'krc_lang_713209529.txt',
    'krc_lang_380483556.txt',
  ];

  test('真实样本：日语 KRC 的 [kana:] 能产出逐字注音', () {
    int checked = 0;
    int rubyWords = 0;
    for (final String name in samples) {
      final String? raw = readSample(name);
      if (raw == null) continue;
      checked++;
      final List<LyricLine> lines = KrcParser.parse(raw);
      expect(lines, isNotEmpty, reason: '$name 应解析出歌词行');
      final int count = lines
          .expand((LyricLine l) => l.words)
          .where((LyricWord w) => w.hasRuby)
          .length;
      rubyWords += count;
      expect(count, greaterThan(0), reason: '$name 应产出注音');
    }
    // 本机无样本时（CI / 干净检出）跳过，不让测试变成环境依赖
    if (checked == 0) {
      markTestSkipped('本机无真实 KRC 样本，跳过');
      return;
    }
    expect(checked, greaterThanOrEqualTo(3));
    expect(rubyWords, greaterThan(100));
  });

  test('真实样本：注音内容与汉字语义对应（夢←ゆめ / 忘←わす）', () {
    final String? raw = readSample('krc_lang_382052084.txt');
    if (raw == null) {
      markTestSkipped('本机无样本');
      return;
    }
    final List<LyricLine> lines = KrcParser.parse(raw);
    final Map<String, String> pairs = <String, String>{};
    for (final LyricLine l in lines) {
      for (final LyricWord w in l.words) {
        if (w.hasRuby) pairs[w.text] = w.ruby.first.text;
      }
    }
    // 实测样本里这几个字必然出现且读音确定
    expect(pairs['夢'], 'ゆめ');
    expect(pairs['忘'], 'わす');
    expect(pairs['物'], 'もの');
  });

  test('真实样本：正文文本与时间不被注音改动（零回归）', () {
    final String? raw = readSample('krc_lang_382052084.txt');
    if (raw == null) {
      markTestSkipped('本机无样本');
      return;
    }
    final List<LyricLine> lines = KrcParser.parse(raw);
    // 注音只是附加层：任一行的 text 必须等于其 words 拼接
    for (final LyricLine l in lines) {
      if (l.words.isEmpty) continue;
      expect(l.words.map((LyricWord w) => w.text).join(), l.text);
    }
    // 逐字时间仍在
    final LyricLine first = lines.firstWhere(
      (LyricLine l) => l.words.isNotEmpty,
    );
    expect(first.words.first.startTime, greaterThanOrEqualTo(0));
  });

  test('无 [kana:] 的中文 KRC 完全不受影响（零回归）', () {
    const String chineseKrc = '[id:\$00000000]\n'
        '[ar:某歌手]\n'
        '[ti:某歌名]\n'
        '[12500,4200]<0,300,0>晴<300,400,0>天\n';
    final List<LyricLine> lines = KrcParser.parse(chineseKrc);
    expect(lines, hasLength(1));
    expect(lines.first.text, '晴天');
    expect(lines.first.hasRuby, isFalse);
    expect(
      lines.first.words.every((LyricWord w) => w.ruby.isEmpty),
      isTrue,
    );
  });

  test('kana token 无时间时被忽略（作词/作曲元信息）', () {
    // 只有无时间 token，不应产出任何注音
    const String onlyMeta = '[0,1000]<0,1000,0>あ\n'
        '[kana:1し1きょく1へん1きょく]\n';
    final List<LyricLine> lines = KrcParser.parse(onlyMeta);
    expect(lines, hasLength(1));
    expect(lines.first.hasRuby, isFalse);
  });
}
