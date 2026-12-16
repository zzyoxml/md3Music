import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';

/// P2-2 数据源打通：粤语歌 KRC 的 `[language:]` 是**逐字罗马字**。
///
/// 样本由本机 Rust 歌词服务直连酷狗抓取（tmp/probe_lyric/canto/）。
/// 实测 4 首共 202 行全部逐字对齐。
void main() {
  LyricLine? firstPronLine(List<LyricLine> lines) {
    for (final LyricLine l in lines) {
      if (l.hasWordPronunciation) return l;
    }
    return null;
  }

  List<String> sampleFiles() {
    final Directory dir = Directory('tmp/probe_lyric/canto');
    if (!dir.existsSync()) return <String>[];
    return dir
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith('.txt'))
        .map((File f) => f.path)
        .toList();
  }

  test('真实粤语样本：逐字罗马字被解析到 pronunciation', () {
    final List<String> files = sampleFiles();
    if (files.isEmpty) {
      markTestSkipped('本机无粤语 KRC 样本');
      return;
    }
    int parsed = 0;
    int pronWords = 0;
    for (final String path in files) {
      final List<LyricLine> lines = KrcParser.parse(File(path).readAsStringSync());
      if (lines.isEmpty) continue;
      parsed++;
      for (final LyricLine l in lines) {
        for (final LyricWord w in l.words) {
          if (w.hasPronunciation) pronWords++;
        }
      }
    }
    expect(parsed, greaterThan(0));
    expect(pronWords, greaterThan(0), reason: '应解析出逐字音译');
  });

  test('《任我行》：天→tin、真→zan、得→da、只→zi、有→yau、你→nei', () {
    final List<String> files = sampleFiles();
    if (files.isEmpty) {
      markTestSkipped('本机无粤语 KRC 样本');
      return;
    }
    // 找到含「任我行」的那份
    String? target;
    for (final String path in files) {
      final String c = File(path).readAsStringSync();
      if (c.contains('[ti:任我行]') || c.contains('任我行')) {
        target = path;
        break;
      }
    }
    if (target == null) {
      markTestSkipped('本机无《任我行》样本');
      return;
    }
    final List<LyricLine> lines =
        KrcParser.parse(File(target).readAsStringSync());
    final LyricLine? line = firstPronLine(lines);
    expect(line, isNotNull, reason: '应有带逐字音译的行');

    final Map<String, String> pairs = <String, String>{};
    for (final LyricLine l in lines) {
      for (final LyricWord w in l.words) {
        if (w.hasPronunciation) pairs[w.text] = w.pronunciation;
      }
    }
    // 读音**保留尾随空格**（酷狗 roma 的 `"tin "` 形式，空格是词间分隔）
    expect(pairs['天']?.trim(), 'tin');
    expect(pairs['真']?.trim(), 'zan');
    expect(pairs['得']?.trim(), 'da');
    expect(pairs['只']?.trim(), 'zi');
    expect(pairs['有']?.trim(), 'yau');
    expect(pairs['你']?.trim(), 'nei');
    // 至少有一个读音带尾随空格 —— 否则拼成整条带会连成一团
    expect(
      pairs.values.any((String v) => v.endsWith(' ')),
      isTrue,
      reason: '必须保留词间空格，否则罗马字会连成一串',
    );
  });

  test('逐字音译成功后整行 roma 置空（不重复显示两遍）', () {
    final List<String> files = sampleFiles();
    if (files.isEmpty) {
      markTestSkipped('本机无粤语 KRC 样本');
      return;
    }
    for (final String path in files) {
      final List<LyricLine> lines =
          KrcParser.parse(File(path).readAsStringSync());
      if (!lines.any((LyricLine l) => l.hasWordPronunciation)) continue;
      // 有逐字音译的样本里，不应再有整行 roma 重复同一信息
      expect(
        lines.every((LyricLine l) => l.roma == null),
        isTrue,
        reason: '逐字音译已覆盖，整行 roma 应置空（$path）',
      );
      return;
    }
    markTestSkipped('无带逐字音译的样本');
  });

  test('标点/空格/拉丁不挂音译（只给可读文字挂：CJK / 假名）', () {
    final List<String> files = sampleFiles();
    if (files.isEmpty) {
      markTestSkipped('本机无粤语 KRC 样本');
      return;
    }
    for (final String path in files) {
      final List<LyricLine> lines =
          KrcParser.parse(File(path).readAsStringSync());
      for (final LyricLine l in lines) {
        for (final LyricWord w in l.words) {
          if (!w.hasPronunciation) continue;
          // 挂了音译的词必须含可读文字：CJK 表意文字或日文假名。
          // （假名的纳入见 krc_japanese_pronunciation_test：日语逐字罗马音
          // 按词给，假名助词与送假名同样带读音，不能按「全 CJK」假设丢弃。）
          final bool readable = w.text.runes.any(
            (int r) =>
                (r >= 0x3400 && r <= 0x4DBF) ||
                (r >= 0x4E00 && r <= 0x9FFF) ||
                (r >= 0x3040 && r <= 0x30FF),
          );
          expect(readable, isTrue, reason: '「${w.text}」不该挂音译（$path）');
        }
      }
    }
  });

  test('无 [language:] 的中文 KRC 完全不受影响（零回归）', () {
    const String mandarin = '[id:\$00000000]\n'
        '[ti:晴天]\n'
        '[12500,4200]<0,300,0>晴<300,400,0>天\n';
    final List<LyricLine> lines = KrcParser.parse(mandarin);
    expect(lines, hasLength(1));
    expect(lines.first.text, '晴天');
    expect(lines.first.hasWordPronunciation, isFalse);
    expect(lines.first.roma, isNull);
  });

  test('行数不匹配时整体放弃（不给错位读音）', () {
    // 构造：2 行歌词，但 language 只给 1 行 → 结构不可信
    final String langJson =
        '{"content":[{"language":0,"lyricContent":[["a","b"]]}]}';
    final String b64 = base64Encode(utf8.encode(langJson));
    final String krc = '[0,1000]<0,500,0>天<500,500,0>真\n'
        '[2000,1000]<0,500,0>得<500,500,0>只\n'
        '[language:$b64]\n';
    final List<LyricLine> lines = KrcParser.parse(krc);
    expect(lines, hasLength(2));
    // 不可信 → 不挂任何逐字音译
    expect(lines.every((LyricLine l) => !l.hasWordPronunciation), isTrue);
  });
}
