import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';

/// 日语 vs 粤语：两条读音通道必须区别开。
///
/// 实测数据差异（同一接口、同一字段名，语义完全不同）：
///
/// | 歌                 | `[kana:]` 假名 | `[language:]` 罗马字 |
/// |--------------------|---------------|---------------------|
/// | adrenaline (日语)  | 无            | 逐字罗马字 19/19    |
/// | Lemon (日语)       | 有（带时间）   | 只有翻译            |
/// | 任我行 (粤语)      | 无            | 逐字罗马字 59/59    |
///
/// 规则：**有假名就走注音（ruby），不再叠加罗马字音译**；无假名才走
/// 逐字音译（pronunciation）。否则同一个字会叠两层读音。
void main() {
  File? findFile(String dir, String dirContains) {
    final Directory d = Directory(dir);
    if (!d.existsSync()) return null;
    for (final File f in d.listSync().whereType<File>()) {
      if (!f.path.endsWith('.txt')) continue;
      if (f.readAsStringSync().contains(dirContains)) return f;
    }
    return null;
  }

  test('日语歌有 [kana:]（Lemon）：走注音，不叠加罗马字音译', () {
    final File? f = findFile('tmp/probe_lyric/jp', '[kana:');
    final File? lemon = f ??
        (File('tmp/probe_lyric/jp/krc_382052084.txt').existsSync()
            ? File('tmp/probe_lyric/jp/krc_382052084.txt')
            : null);
    if (lemon == null) {
      markTestSkipped('本机无 Lemon 样本');
      return;
    }
    final String raw = lemon.readAsStringSync();
    final bool hasKana =
        RegExp(r'\[kana:([^\]]*)\]').firstMatch(raw)?.group(1)?.trim().isNotEmpty ??
            false;
    if (!hasKana) {
      markTestSkipped('该样本无 [kana:]');
      return;
    }
    final List<LyricLine> lines = KrcParser.parse(raw);
    expect(lines.any((LyricLine l) => l.hasRuby), isTrue, reason: '应有假名注音');
    // 关键：有假名时不得再挂罗马字音译
    expect(
      lines.every((LyricLine l) => !l.hasWordPronunciation),
      isTrue,
      reason: '有假名时不应叠加罗马字音译（否则一层字两种读音）',
    );
  });

  test('日语歌无 [kana:]（adrenaline）：走逐字音译', () {
    // 构造等价结构：逐字罗马字，无 kana
    final String krc = '[0,3000]'
        '<0,400,0>単<400,400,0>純<800,400,0>な'
        '\n[kana:]'
        '\n[language:eyJjb250ZW50IjpbeyJsYW5ndWFnZSI6MCwibHlyaWNDb250ZW50IjpbWyJ0YSBuICIsImp1IG4gIiwibmEgIl1dfV19]';
    final List<LyricLine> lines = KrcParser.parse(krc);
    expect(lines, hasLength(1));
    // 无 kana → 应走逐字音译
    expect(lines.first.hasWordPronunciation, isTrue, reason: 'adrenaline 类型应走音译');
    expect(lines.first.hasRuby, isFalse, reason: '无 kana 不应有注音');
  });

  test('粤语歌（任我行）：走逐字音译，且无注音', () {
    final Directory dir = Directory('tmp/probe_lyric/canto');
    if (!dir.existsSync()) {
      markTestSkipped('本机无粤语样本');
      return;
    }
    File? target;
    for (final File f in dir.listSync().whereType<File>()) {
      if (!f.path.endsWith('.txt')) continue;
      if (f.readAsStringSync().contains('任我行')) {
        target = f;
        break;
      }
    }
    if (target == null) {
      markTestSkipped('本机无《任我行》样本');
      return;
    }
    final List<LyricLine> lines =
        KrcParser.parse(target.readAsStringSync());
    expect(lines.any((LyricLine l) => l.hasWordPronunciation), isTrue);
    expect(lines.every((LyricLine l) => !l.hasRuby), isTrue,
        reason: '粤语歌无 [kana:]，不应有注音');
  });

  test('两者都有时只保留假名（Lemon 类型不会被罗马字污染）', () {
    // 构造：同时有 kana 与逐字罗马字
    final String withBoth = '[0,3000]'
        '<0,1000,0>夢<1000,1000,0>な<2000,1000,0>ら'
        '\n[kana:1ゆ(0,1000)1な(1000,1000)1ら(2000,1000)]'
        '\n[language:eyJjb250ZW50IjpbeyJsYW5ndWFnZSI6MCwibHlyaWNDb250ZW50IjpbWyJ5dW1lICIsIm5hICIsInJhICJdXX1dfQ==]';
    final List<LyricLine> lines = KrcParser.parse(withBoth);
    expect(lines, hasLength(1));
    final LyricLine line = lines.first;
    // 有假名 → 走注音
    expect(line.hasRuby, isTrue, reason: '应优先走假名注音');
    // 不叠加罗马字
    expect(line.hasWordPronunciation, isFalse,
        reason: '有假名时不应再挂罗马字音译');
  });
}

