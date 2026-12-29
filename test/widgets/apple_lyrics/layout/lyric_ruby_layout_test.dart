import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// P2-1 注音布局（度量与落点）测试。
///
/// 覆盖：注音带高度口径、逐视觉行带高、行顶堆叠、落点居中、无注音零开销。
void main() {
  LyricWord word(String text, {List<LyricRuby> ruby = const <LyricRuby>[]}) =>
      LyricWord(startTime: 0, duration: 100, text: text, ruby: ruby);

  group('LyricRubyLayout 度量', () {
    test('L1. 注音字号 = 正文 × 0.5，带高 = 注音字号 × 1.3', () {
      expect(LyricRubyLayout.fontSize(20), 10);
      expect(
        LyricRubyLayout.bandHeight(20, hasRuby: true),
        closeTo(10 * LyricRubyLayout.rubyLineHeight, 1e-9),
      );
      expect(LyricRubyLayout.bandHeight(20, hasRuby: false), 0);
    });

    test('L2. 无注音的行带高恒为 0（不是「有没有 words」）', () {
      final LyricLine plain = LyricLine(
        startTime: 0,
        duration: 100,
        text: '普通歌词',
        words: <LyricWord>[word('普'), word('通')],
      );
      expect(LyricRubyLayout.bandHeightForLine(plain, 18), 0);
      expect(LyricRubyLayout.lineHasRuby(plain), isFalse);

      final LyricLine withRuby = LyricLine(
        startTime: 0,
        duration: 100,
        text: '花',
        words: <LyricWord>[
          word('花', ruby: const <LyricRuby>[LyricRuby('はな')]),
        ],
      );
      expect(LyricRubyLayout.bandHeightForLine(withRuby, 18), greaterThan(0));
      expect(LyricRubyLayout.lineHasRuby(withRuby), isTrue);
    });

    test('L3. 逐视觉行带高：只有含注音的那一行非零', () {
      final List<LyricWord> words = <LyricWord>[
        word('あ'),
        word('花', ruby: const <LyricRuby>[LyricRuby('はな')]),
        word('い'),
      ];
      final List<double> bands = LyricRubyLayout.bandsPerRow(
        words: words,
        rowStarts: const <int>[0, 1, 2],
        rowCount: 3,
        mainFontSize: 16,
      );
      final double one = LyricRubyLayout.fontSize(16) *
          LyricRubyLayout.rubyLineHeight;
      expect(bands, hasLength(3));
      expect(bands[0], 0);
      expect(bands[1], closeTo(one, 1e-9));
      expect(bands[2], 0);
    });

    test('L4. 行顶堆叠：每行正文顶 = 行盒顶 + 本行带高，与无注音时逐值相等', () {
      final double main = 40;
      final double wrap = 32;
      final List<double> noRuby = <double>[0, 0];
      final List<double> tops0 = LyricRubyLayout.rowBodyTops(
        mainLineHeight: main,
        wrapLineHeight: wrap,
        bands: noRuby,
      );
      // 无注音：第 0 行正文顶 0，第 1 行正文顶 = main
      expect(tops0[0], 0);
      expect(tops0[1], closeTo(main, 1e-9));

      final double band = 12;
      final List<double> tops1 = LyricRubyLayout.rowBodyTops(
        mainLineHeight: main,
        wrapLineHeight: wrap,
        bands: <double>[band, band],
      );
      // 第 0 行：先加带高 → 正文顶 = band
      expect(tops1[0], closeTo(band, 1e-9));
      // 第 1 行：band + main + band
      expect(tops1[1], closeTo(band + main + band, 1e-9));
    });

    test('L5. 行总高 = 换行压缩正文高 + 各行带高之和', () {
      final double main = 40;
      // 1 行无注音：等于 main
      expect(
        LyricRubyLayout.totalHeight(
          mainLineHeight: main,
          rowCount: 1,
          bands: const <double>[0],
        ),
        closeTo(main, 1e-9),
      );
      // 2 行且第 0 行带注音：main + main×0.8 + band
      final double band = 10;
      expect(
        LyricRubyLayout.totalHeight(
          mainLineHeight: main,
          rowCount: 2,
          bands: <double>[band, 0],
        ),
        closeTo(main + main * 0.8 + band, 1e-9),
      );
    });

    test('L6. join 拼接多个注音片段', () {
      expect(
        LyricRubyLayout.join(const <LyricRuby>[
          LyricRuby('べつ'),
          LyricRuby('べつ'),
        ]),
        'べつべつ',
      );
      expect(LyricRubyLayout.join(const <LyricRuby>[]), '');
      expect(LyricRubyLayout.join(const <LyricRuby>[LyricRuby('かん')]), 'かん');
    });

    test('L6b. 换行行在第二行才有注音：带高必须逐行累加（漏算会压住注音）', () {
      // 行 1 无注音、行 2 有注音
      final List<LyricWord> words = <LyricWord>[
        word('あ'),
        word('い'),
        word('花', ruby: const <LyricRuby>[LyricRuby('はな')]),
      ];
      const double fontSize = 20;
      final double one = LyricRubyLayout.fontSize(fontSize) *
          LyricRubyLayout.rubyLineHeight;

      final double total = LyricRubyLayout.totalBandForPlan(
        words: words,
        rowStarts: const <int>[0, 2],
        rowCount: 2,
        mainFontSize: fontSize,
      );
      expect(total, closeTo(one, 1e-9));

      // 两行都带注音 → 两条带之和
      final List<LyricWord> both = <LyricWord>[
        word('花', ruby: const <LyricRuby>[LyricRuby('はな')]),
        word('い'),
        word('鳥', ruby: const <LyricRuby>[LyricRuby('とり')]),
      ];
      final double total2 = LyricRubyLayout.totalBandForPlan(
        words: both,
        rowStarts: const <int>[0, 2],
        rowCount: 2,
        mainFontSize: fontSize,
      );
      expect(total2, closeTo(one * 2, 1e-9));
    });
  });

  group('注音落点', () {
    test('L7. 注音在自己的字上方居中（左偏移 = (字宽 - 注音宽) / 2）', () {
      final List<LyricWord> words = <LyricWord>[
        word('花', ruby: const <LyricRuby>[LyricRuby('はな')]),
      ];
      final List<RubyRun> runs = rubyRunsForRowMeasured(
        words: words,
        mainFontSize: 20,
      );
      expect(runs, hasLength(1));
      final RubyRun run = runs.single;
      expect(run.text, 'はな');
      // 独立测量字宽（不进 ruby 的 memo 口径，避免自证）
      final TextPainter wordPainter = TextPainter(
        text: TextSpan(text: '花', style: LyricLayout.mainStyle(20)),
        textDirection: TextDirection.ltr,
      )..layout();
      final double wordWidth = wordPainter.width;
      wordPainter.dispose();
      expect(run.left, closeTo((wordWidth - run.width) / 2, 1e-6));
    });

    test('L8. 无注音的字落点为空串（调用方跳过绘制）', () {
      final List<RubyRun> runs = rubyRunsForRowMeasured(
        words: <LyricWord>[word('あ'), word('い')],
        mainFontSize: 20,
      );
      expect(runs, hasLength(2));
      expect(runs[0].text, '');
      expect(runs[1].text, '');
    });

    test('L9. 多字时落点随累积前进（后面的注音不会被排到行首）', () {
      final List<LyricWord> words = <LyricWord>[
        word('あ', ruby: const <LyricRuby>[LyricRuby('a')]),
        word('い', ruby: const <LyricRuby>[LyricRuby('i')]),
      ];
      final List<RubyRun> runs = rubyRunsForRowMeasured(
        words: words,
        mainFontSize: 20,
      );
      expect(runs[1].left, greaterThan(runs[0].left));
    });

    test('L10. 空输入返回空列表', () {
      expect(
        rubyRunsForRowMeasured(words: const <LyricWord>[], mainFontSize: 20),
        isEmpty,
      );
    });
  });

  group('rubyWordsForRow', () {
    test('L11. 按 rowStarts 切片，末行取到行尾', () {
      final List<LyricWord> words = <LyricWord>[
        word('a'),
        word('b'),
        word('c'),
      ];
      expect(
        rubyWordsForRow(
          words: words,
          rowStarts: const <int>[0, 2],
          rowIndex: 0,
        ).map((LyricWord w) => w.text),
        <String>['a', 'b'],
      );
      expect(
        rubyWordsForRow(
          words: words,
          rowStarts: const <int>[0, 2],
          rowIndex: 1,
        ).map((LyricWord w) => w.text),
        <String>['c'],
      );
    });

    test('L12. 越界或空计划返回空列表', () {
      final List<LyricWord> words = <LyricWord>[word('a')];
      expect(
        rubyWordsForRow(words: words, rowStarts: const <int>[], rowIndex: 0),
        isEmpty,
      );
      expect(
        rubyWordsForRow(words: words, rowStarts: const <int>[0], rowIndex: 5),
        isEmpty,
      );
    });
  });

  group('注音总开关（showRuby）', () {
    // setShowRuby 会写 SharedPreferences：必须先装 mock，否则真机通道
    // 未注册会一直挂住（不是抛错，而是永不完成）。
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

    final LyricLine rubyLine = LyricLine(
      startTime: 0,
      duration: 100,
      text: '花鳥',
      words: <LyricWord>[
        word('花', ruby: const <LyricRuby>[LyricRuby('はな')]),
        word('鳥'),
      ],
    );

    tearDown(() async {
      // 复位成默认（开启），避免污染其它用例。
      await LyricPreferences.instance.setShowRuby(true);
    });

    test('S1. 默认开启：与原行为一致', () {
      expect(LyricPreferences.instance.showRuby, isTrue);
      expect(LyricRubyLayout.enabled, isTrue);
      expect(LyricRubyLayout.lineHasRuby(rubyLine), isTrue);
      expect(LyricRubyLayout.bandHeightForLine(rubyLine, 20), greaterThan(0));
    });

    test('S2. 关闭后：带高归零、行判定为无注音、落点为空', () async {
      await LyricPreferences.instance.setShowRuby(false);
      expect(LyricRubyLayout.enabled, isFalse);

      // 行高预留必须归零，否则正文被一条空带顶下去。
      expect(LyricRubyLayout.lineHasRuby(rubyLine), isFalse);
      expect(LyricRubyLayout.bandHeightForLine(rubyLine, 20), 0);
      expect(LyricRubyLayout.bandHeight(20, hasRuby: true), 0);

      // 逐视觉行带高全 0（换行行不留空档）。
      expect(
        LyricRubyLayout.bandsPerRow(
          words: rubyLine.words,
          rowStarts: const <int>[0, 1],
          rowCount: 2,
          mainFontSize: 20,
        ),
        <double>[0, 0],
      );

      // 落点为空 → RubyBandPainter 零绘制。
      expect(
        rubyRunsForRowMeasured(words: rubyLine.words, mainFontSize: 20),
        isEmpty,
      );
    });

    test('S3. 关闭再打开：值可逆，且行高回到含注音口径', () async {
      final double on = LyricRubyLayout.bandHeightForLine(rubyLine, 20);
      await LyricPreferences.instance.setShowRuby(false);
      expect(LyricRubyLayout.bandHeightForLine(rubyLine, 20), 0);
      await LyricPreferences.instance.setShowRuby(true);
      expect(LyricRubyLayout.bandHeightForLine(rubyLine, 20), on);
      expect(on, greaterThan(0));
    });
  });
}
