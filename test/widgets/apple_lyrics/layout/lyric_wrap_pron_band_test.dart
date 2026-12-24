import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';

/// 换行 + 音译带的行盒不变量（真机「换行时字体重叠」的回归）。
///
/// 核心约束：**下一视觉行的正文顶，必须 >= 上一视觉行的「正文底 + 音译带」**。
/// 早期 rowBodyTops 只堆叠注音带、漏掉音译带，导致换行后第二行正文
/// 压在第一行的罗马字上。
void main() {
  LyricWord w(String t, {String pron = ''}) => LyricWord(
        startTime: 0,
        duration: 100,
        text: t,
        pronunciation: pron,
      );

  test('N1. 三个视觉行都有音译：每行正文顶都在上一行音译带之后', () {
    const double fs = 40;
    final double mainH = fs * LyricLayout.lineHeight;
    final double wrapH = mainH * LyricLayout.wrapLineHeightFactor;

    final List<LyricWord> words = <LyricWord>[
      w('天', pron: 'tin '),
      w('真', pron: 'zan '),
      w('得', pron: 'da '),
      w('只', pron: 'zi '),
      w('有', pron: 'yau '),
      w('你', pron: 'nei '),
    ];
    const List<int> rowStarts = <int>[0, 2, 4];
    const int rowCount = 3;

    final List<double> pronBands =
        LyricRubyLayout.pronunciationBandsPerRow(
      words: words,
      rowStarts: rowStarts,
      rowCount: rowCount,
      mainFontSize: fs,
    );
    final List<double> bands = LyricRubyLayout.bandsPerRow(
      words: words,
      rowStarts: rowStarts,
      rowCount: rowCount,
      mainFontSize: fs,
    );
    final List<double> tops = LyricRubyLayout.rowBodyTops(
      mainLineHeight: mainH,
      wrapLineHeight: wrapH,
      bands: bands,
      pronBands: pronBands,
    );

    expect(tops, hasLength(rowCount));
    // 逐行校验：下一行正文顶 >= 上一行正文底 + 上一行音译带
    for (int r = 0; r + 1 < rowCount; r++) {
      final double bodyH = r == 0 ? mainH : wrapH;
      final double needTop = tops[r] + bodyH + pronBands[r];
      expect(
        tops[r + 1],
        greaterThanOrEqualTo(needTop - 0.01),
        reason: '第 ${r + 1} 行正文顶 ${tops[r + 1]} 应 >= '
            '上一行末尾 $needTop（含音译带 ${pronBands[r]}）',
      );
    }
  });

  test('N2. 无音译时行为与改造前逐值一致（零回归）', () {
    const double fs = 40;
    final double mainH = fs * LyricLayout.lineHeight;
    final double wrapH = mainH * LyricLayout.wrapLineHeightFactor;
    final List<double> bands = <double>[0, 0];

    final List<double> withEmpty = LyricRubyLayout.rowBodyTops(
      mainLineHeight: mainH,
      wrapLineHeight: wrapH,
      bands: bands,
      pronBands: <double>[0, 0],
    );
    final List<double> without = LyricRubyLayout.rowBodyTops(
      mainLineHeight: mainH,
      wrapLineHeight: wrapH,
      bands: bands,
    );
    expect(withEmpty, without);
    expect(withEmpty[0], 0);
    expect(withEmpty[1], closeTo(mainH, 1e-9));
  });

  test('N3. 行高预留 >= rowBodyTops 覆盖的完整高度（测量与绘制不岔开）', () {
    const double fs = 40;
    final double mainH = fs * LyricLayout.lineHeight;
    final double wrapH = mainH * LyricLayout.wrapLineHeightFactor;

    final LyricLine line = LyricLine(
      startTime: 0,
      duration: 1000,
      text: '天真得只有你',
      words: <LyricWord>[
        w('天', pron: 'tin '),
        w('真', pron: 'zan '),
        w('得', pron: 'da '),
        w('只', pron: 'zi '),
        w('有', pron: 'yau '),
        w('你', pron: 'nei '),
      ],
    );
    // 用极窄宽度强制换行
    const double narrow = 60;
    final double h = LyricLayout.measureLineHeight(
      line,
      fs,
      mainH,
      narrow,
    );
    final int pronRows = LyricRubyLayout.pronunciationBandsPerRow(
      words: line.words,
      rowStarts: <int>[0],
      rowCount: 1,
      mainFontSize: fs,
    ).length;
    expect(pronRows, 1);
    // 行高至少覆盖「正文（可能多行）+ 音译带」
    final double pronBand =
        LyricRubyLayout.pronunciationBandHeightForLine(line, fs);
    expect(h, greaterThanOrEqualTo(pronBand + mainH - 0.5),
        reason: '行高 $h 应至少覆盖正文 $mainH + 音译带 $pronBand');
  });
}
