import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';

/// P2-2 音译带的度量测试（与 P2-1 注音带同款口径校验）。
void main() {
  LyricWord word(String text, {String pron = ''}) => LyricWord(
        startTime: 0,
        duration: 100,
        text: text,
        pronunciation: pron,
      );

  /// 渲染一条带并返回「带左端 1/4 区域」的平均亮度（羽化前沿伪影探测器）。
  Future<double> leftBrightness({
    required List<LyricWord> words,
    required List<double> progress,
  }) async {
    final RubyBandPainter painter = RubyBandPainter();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    const double fs = 40;
    const double bandTop = 40;
    final double bandHeight =
        LyricRubyLayout.pronunciationBandHeight(fs, hasPronunciation: true);
    painter.paintPronunciation(
      canvas,
      rowWords: words,
      wordWidths: words
          .map((w) => 100.0 /* 占位：宽度由 painter 内部重测 */)
          .toList(),
      wordProgress: progress,
      baseX: 20,
      bandTop: bandTop,
      mainFontSize: fs,
      playedColor: const Color.fromRGBO(255, 255, 255, 1.0),
      unplayedColor: const Color.fromRGBO(80, 80, 80, 1.0),
      bandHeight: bandHeight,
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(400, 120);
    picture.dispose();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    final bytes = data!.buffer.asUint8List();
    int sum = 0;
    int count = 0;
    // 带左端 1/4 区域（x ∈ [20, 120)）：羽化前沿伪影会落在这里
    for (int y = (bandTop + 10).toInt(); y < (bandTop + bandHeight - 10).toInt(); y++) {
      for (int x = 20; x < 120; x++) {
        final int i = (y * 400 + x) * 4;
        sum += (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        count++;
      }
    }
    return sum / count;
  }

  group('音译带度量', () {
    test('B1. 音译字号 = 正文 × 0.55；带高 = 行盒 + 间隙', () {
      expect(
        LyricRubyLayout.pronunciationFontSize(20),
        closeTo(20 * 0.55, 1e-9),
      );
      final double size = LyricRubyLayout.pronunciationFontSize(20);
      final double expected = size * LyricRubyLayout.pronunciationLineHeight +
          size * LyricRubyLayout.pronunciationBandGapEm;
      expect(
        LyricRubyLayout.pronunciationBandHeight(
          20,
          hasPronunciation: true,
        ),
        closeTo(expected, 1e-9),
      );
      expect(
        LyricRubyLayout.pronunciationBandHeight(
          20,
          hasPronunciation: false,
        ),
        0,
      );
    });

    test('B2. 无逐字音译的行带高恒为 0', () {
      final LyricLine plain = LyricLine(
        startTime: 0,
        duration: 100,
        text: '普通',
        words: <LyricWord>[word('普'), word('通')],
      );
      expect(LyricRubyLayout.lineHasPronunciation(plain), isFalse);
      expect(
        LyricRubyLayout.pronunciationBandHeightForLine(plain, 18),
        0,
      );
    });

    test('B3. 逐视觉行音译带：只有含音译的行为非零，且逐行累加', () {
      final List<LyricWord> words = <LyricWord>[
        word('あ'),
        word('花', pron: 'hana'),
      ];
      final List<double> bands = LyricRubyLayout.pronunciationBandsPerRow(
        words: words,
        rowStarts: const <int>[0, 1],
        rowCount: 2,
        mainFontSize: 20,
      );
      final double one = LyricRubyLayout.pronunciationBandHeight(
        20,
        hasPronunciation: true,
      );
      expect(bands[0], 0);
      expect(bands[1], closeTo(one, 1e-9));

      final double total = LyricRubyLayout.totalPronunciationBandForPlan(
        words: words,
        rowStarts: const <int>[0, 1],
        rowCount: 2,
        mainFontSize: 20,
      );
      expect(total, closeTo(one, 1e-9));
    });

    test('B4. 两行都带音译时总带高是两倍', () {
      final List<LyricWord> words = <LyricWord>[
        word('花', pron: 'hana'),
        word('鳥', pron: 'tori'),
      ];
      final double one = LyricRubyLayout.pronunciationBandHeight(
        20,
        hasPronunciation: true,
      );
      final double total = LyricRubyLayout.totalPronunciationBandForPlan(
        words: words,
        rowStarts: const <int>[0, 1],
        rowCount: 2,
        mainFontSize: 20,
      );
      expect(total, closeTo(one * 2, 1e-9));
    });

    test('B5. 音译与注音带可共存，两者高度互不吞并', () {
      final LyricLine line = LyricLine(
        startTime: 0,
        duration: 100,
        text: '花',
        words: <LyricWord>[
          LyricWord(
            startTime: 0,
            duration: 100,
            text: '花',
            ruby: const <LyricRuby>[LyricRuby('はな')],
            pronunciation: 'hana',
          ),
        ],
      );
      final double ruby = LyricRubyLayout.bandHeightForLine(line, 20);
      final double pron =
          LyricRubyLayout.pronunciationBandHeightForLine(line, 20);
      expect(ruby, greaterThan(0));
      expect(pron, greaterThan(0));
      // 两条带各算各的（注音在上、音译在下）
      expect(ruby + pron, greaterThan(ruby));
      expect(ruby + pron, greaterThan(pron));
    });

    test('B6. 罗马音过长按可用宽度词级换行：窄宽两行、高度随行数增长', () {
      final List<LyricWord> words = <LyricWord>[
        for (int i = 0; i < 6; i++) word('字', pron: 'romaji${'a' * 20} '),
      ];
      final double one =
          LyricRubyLayout.pronunciationBandHeight(20, hasPronunciation: true);
      // 窄宽：每行约放得下 2 个读音 → 3 条带行
      final List<List<LyricWord>> narrow =
          LyricRubyLayout.wrapPronunciationWords(
        rowWords: words,
        mainFontSize: 20,
        availableWidth: 600,
      );
      expect(narrow.length, 3);
      expect(
        LyricRubyLayout.wrappedPronunciationBandHeightForRow(
          rowWords: words,
          mainFontSize: 20,
          availableWidth: 600,
        ),
        closeTo(one * 3, 1e-9),
      );
      // 宽宽：单行放得下 → 1 条带行、高度不变
      final List<List<LyricWord>> wide =
          LyricRubyLayout.wrapPronunciationWords(
        rowWords: words,
        mainFontSize: 20,
        availableWidth: 4000,
      );
      expect(wide.length, 1);
      expect(
        LyricRubyLayout.wrappedPronunciationBandHeightForRow(
          rowWords: words,
          mainFontSize: 20,
          availableWidth: 4000,
        ),
        closeTo(one, 1e-9),
      );
    });

    test('B7. 换行后逐行带高：无读音的行为零，逐行累加与绘制同源', () {
      final List<LyricWord> words = <LyricWord>[
        word('あ'),
        word('花', pron: 'hana'),
        word('鳥', pron: 'tori'),
        word('い'),
      ];
      final List<double> bands = LyricRubyLayout.wrappedPronunciationBandsPerRow(
        words: words,
        rowStarts: const <int>[0, 1],
        rowCount: 2,
        mainFontSize: 20,
        availableWidth: 10000,
      );
      expect(bands[0], 0, reason: '无读音的行不带高');
      expect(bands[1], greaterThan(0));
      final double total = LyricRubyLayout.wrappedPronunciationBandHeightForPlan(
        words: words,
        rowStarts: const <int>[0, 1],
        rowCount: 2,
        mainFontSize: 20,
        availableWidth: 10000,
      );
      expect(total, closeTo(bands[1], 1e-9));
    });

    test('B8. 未开唱带行：左端不得出现常亮羽化段（换行续行伪影消除）', () async {
      // 自动换行后的续行带行长期处于「进度全 0」状态。旧实现前沿恰好落在
      // 带首，sweepRampFor 判过渡带可见 → 左端 f/2 宽被画成「亮→暗」羽化段
      // 且一直亮着（真机反馈）。修复后未播即按未播色均匀直绘。
      // （历史 frontBias 方案因双重计数 bug 已移除，勿再传该参数。）
      final List<LyricWord> words = <LyricWord>[word('花', pron: 'hana')];
      final double dark = await leftBrightness(
        words: words,
        progress: const <double>[0.0],
      );
      final double lit = await leftBrightness(
        words: words,
        progress: const <double>[1.0],
      );
      expect(dark, lessThan(150), reason: '未开唱：带行左端必须整体为未播暗色，不得有羽化亮段');
      expect(lit, greaterThan(150), reason: '整条唱完：带行左端应为已播亮色');
    });
  });
}
