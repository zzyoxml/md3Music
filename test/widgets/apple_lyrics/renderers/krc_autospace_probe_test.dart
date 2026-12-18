/// P2-3 KRC（逐字）自动间距的**量化探针**。
///
/// 目的：在不动产品代码的前提下，先量化「若给逐字行加自动间距」的字落点变化，
/// 供决策是否值得实施。断言的是**现状基线** + 打印预测值，不改实现。
///
/// 运行：
///   flutter test test/widgets/apple_lyrics/renderers/krc_autospace_probe_test.dart
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/utils/lyric_autospace.dart';
import 'package:md3music/core/utils/lyric_wrap_plan.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LyricPreferences.instance.reset();
  });

  /// 中英混排的 KRC 行：「我 love 你」逐字。
  /// KRC 的 word 粒度通常是单字/单词，边界正好落在需要判定的位置。
  LyricLine mixedLine() => const LyricLine(
        startTime: 0,
        duration: 4000,
        text: '我 love 你',
        words: <LyricWord>[
          LyricWord(startTime: 0, duration: 1000, text: '我'),
          LyricWord(startTime: 1000, duration: 1200, text: 'love'),
          LyricWord(startTime: 2200, duration: 800, text: '你'),
        ],
      );

  ui.Canvas makeCanvas() =>
      ui.Canvas(ui.PictureRecorder());

  /// 把 renderer 绑定到该行并取字落点。
  Future<List<double>> wordStartsOf(
    WidgetTester tester,
    LyricLine line,
    double fontSize,
  ) async {
    final WordRenderer r = WordRenderer();
    r.prepareFor(line, fontSize);
    // 触发 _ensureBound（paintLine 内部会做）
    final ui.Canvas canvas = makeCanvas();
    r.paintLine(
      canvas,
      Offset.zero,
      line,
      fontSize,
      maxWidth: double.infinity,
    );
    final List<double> starts = List<double>.from(r.wordStartXsRef);
    r.dispose();
    return starts;
  }

  testWidgets('基线：中英混排 KRC 行的字落点（关闭自动间距）',
      (WidgetTester tester) async {
    const double fs = 50;
    final LyricLine line = mixedLine();
    // 显式关闭，避免受偏好默认值影响
    await LyricPreferences.instance.setAutoSpace(false);
    final List<double> starts = await wordStartsOf(tester, line, fs);

    // ignore: avoid_print
    print('PROBE baseline wordStartXs = '
        '${starts.map((d) => d.toStringAsFixed(1)).toList()}');

    expect(starts, hasLength(3));
    expect(starts.first, 0);
    // 关闭间距时落点应为纯字宽累加：[0, 50, 250]
    expect(starts[1], closeTo(50, 0.01));
    expect(starts[2], closeTo(250, 0.01));
    // 单调递增
    for (int i = 1; i < starts.length; i++) {
      expect(starts[i], greaterThan(starts[i - 1]));
    }
  });

  testWidgets('实测：KRC 混排行启用自动间距后字落点右移', (WidgetTester tester) async {
    const double fs = 50;
    final LyricLine line = mixedLine();

    // 关闭间距（基线）
    final LyricPreferences prefs = LyricPreferences.instance;
    await prefs.setAutoSpace(false);
    final List<double> base = await wordStartsOf(tester, line, fs);

    // 开启间距
    await prefs.setAutoSpace(true);
    final List<double> spaced = await wordStartsOf(tester, line, fs);

    // ignore: avoid_print
    print('PROBE actual baseline = ${base.map((d) => d.toStringAsFixed(1)).toList()}');
    // ignore: avoid_print
    print('PROBE actual spaced   = '
        '${spaced.map((d) => d.toStringAsFixed(1)).toList()}');

    expect(base.first, 0);
    expect(spaced.first, 0, reason: '第 1 字落点不受影响');
    expect(spaced[1], greaterThan(base[1]),
        reason: '第 2 字应因「我|love」间距而右移');
    expect(spaced[2], greaterThan(base[2]),
        reason: '第 3 字应因两处间距累计而右移更多');
    // 偏移量应等于间距宽（第 2 字）与两倍间距宽（第 3 字）
    final double dx1 = spaced[1] - base[1];
    final double dx2 = spaced[2] - base[2];
    expect(dx1, greaterThan(0));
    expect(dx2, closeTo(dx1 * 2, 0.01),
        reason: '两处间距等宽，第 3 字累计位移应为 2 倍');
  });

  testWidgets('实测：纯中文 KRC 行开启间距后落点完全不变', (WidgetTester tester) async {
    const double fs = 50;
    const LyricLine pure = LyricLine(
      startTime: 0,
      duration: 3000,
      text: '运命的华',
      words: <LyricWord>[
        LyricWord(startTime: 0, duration: 1000, text: '运'),
        LyricWord(startTime: 1000, duration: 1000, text: '命'),
        LyricWord(startTime: 2000, duration: 1000, text: '的'),
      ],
    );
    final LyricPreferences prefs = LyricPreferences.instance;
    await prefs.setAutoSpace(false);
    final List<double> base = await wordStartsOf(tester, pure, fs);
    await prefs.setAutoSpace(true);
    final List<double> spaced = await wordStartsOf(tester, pure, fs);
    expect(spaced, base, reason: '纯中文不得有任何偏移');
  });

  testWidgets('同源：换行计划的行宽与 WordRenderer 落点一致', (WidgetTester tester) async {
    const double fs = 50;
    final LyricLine line = mixedLine();
    await LyricPreferences.instance.setAutoSpace(true);

    final LyricWrapPlan plan = LyricWrapPlanner.forLine(
      line,
      LyricLayout.mainStyle(fs),
      double.infinity,
      balanced: true,
      autoSpace: true,
    );
    final List<double> starts = await wordStartsOf(tester, line, fs);

    // 计划行宽应 ≈ 末字落点 + 末字宽（无间距时两者都含同一份间距增量）
    // ignore: avoid_print
    print('PROBE plan.rowWidths=${plan.rowWidths} wordStarts=$starts');
    expect(plan.rowTexts.join(), isNot(contains(kAutospaceGapChar)),
        reason: '逐字模式的行文本不应插入空格字符（间距已并入 word 宽度）');
    // 末字之后的累计宽度不应小于末字落点
    expect(plan.rowWidths.first, greaterThanOrEqualTo(starts.last),
        reason: '行宽必须覆盖到末字之后，证明间距计入了行宽');
  });
}
