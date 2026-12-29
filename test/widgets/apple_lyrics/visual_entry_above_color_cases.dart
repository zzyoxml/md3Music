/// P1-3 视觉入场提前量 × 「上方行使用已播颜色」的染色时序回归。
///
/// 背景（真机实测）：焦点提前 600ms 前进后，刚唱完的行会经历
/// 「未染色模糊图 → 闪一下未染色字 → 才变已播色模糊图」的三段跳。
/// 根因是「上方行」判定在部分路径用 `_currentLineIndex`、部分用
/// `_focusLineIndex`，口径不一致：焦点已让出但当前行还没变的窗口里，
/// 该行被判成「非上方行」→ 不染色。
///
/// 本文件钉住：焦点提前到下一行时，刚让出的行**立即**带已播色 tint。
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/layout/duet_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/utils/lyric_line_color.dart';
import 'package:shared_preferences/shared_preferences.dart';

void registerVisualEntryAboveColorTests() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const Color accent = Color(0xFF3366CC);

  // 行 0: [0,1000)，行 1: [4000,1000)，行 2: [8000,1000)
  // 行 1 的视觉入场 = 3400；行 0 人声结束 1000。
  final lines = <LyricLine>[
    const LyricLine(startTime: 0, duration: 1000, text: '第一行'),
    const LyricLine(startTime: 4000, duration: 1000, text: '第二行'),
    const LyricLine(startTime: 8000, duration: 1000, text: '第三行'),
  ];

  ui.Image makeImage() {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawPaint(
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(2, 2);
    picture.dispose();
    return image;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() async {
    await LyricPreferences.instance.reset();
  });

  testWidgets('焦点提前到下一行后，刚唱完的行立即带已播色（不等当前行前进）',
      (tester) async {
    final prefs = LyricPreferences.instance;
    await prefs.setUseDynamicLyricColor(true);
    await prefs.setUseAboveLinesPlayedColor(true);
    await prefs.setDynamicColorMixRatio(0.5);
    await prefs.setUseGaussianBlur(true);

    final pos = ValueNotifier<Duration>(Duration.zero);
    addTearDown(pos.dispose);

    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: AppleLyricsView(
              lines: lines,
              currentTimeMs: 0,
              positionListenable: pos,
              isPlaying: true,
              forceDarkBackground: true,
              accentColor: accent,
            ),
          ),
        ),
      ),
    );
    final dynamic state = tester.state(find.byType(AppleLyricsView));
    state.lineBlurRendererForTest =
        (int lineIndex, int blurLevel, DuetAlignment align) async => makeImage();
    await tester.pump();

    // 推进到 3500ms：焦点已提前到行 1（入场 3400），但行 1 尚未开唱（4000）。
    for (int t = 200; t <= 3500; t += 100) {
      pos.value = Duration(milliseconds: t);
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(state.focusLineIndexForTest, 1, reason: '前置：焦点应已提前到行 1');

    // 此时行 0 是「刚唱完、焦点已让出」的行：它的模糊图必须已带已播色。
    final draws = <({int? tint, double opacity})>[];
    state.debugBlurDraws = draws;
    await tester.pump();
    await tester.pump();

    final int? expected = resolveActiveLineColorValue(
      useDynamicColor: true,
      accentColor: accent,
      customTextColor: null,
      mixRatio: prefs.dynamicColorMixRatio,
    );
    expect(expected, isNotNull, reason: '前置：应解析出已播色');

    expect(draws, isNotEmpty, reason: '前置：应至少绘制一层模糊图');
    expect(
      draws.where((d) => d.tint == expected),
      isNotEmpty,
      reason: '刚唱完的行在焦点让出的同一帧就必须带已播色，'
          '否则会先看到未染色模糊图再闪一下',
    );
  });

  testWidgets('焦点让出前，当前行的模糊图必须已就绪（否则清晰层会闪一下）',
      (tester) async {
    final prefs = LyricPreferences.instance;
    await prefs.setUseDynamicLyricColor(true);
    await prefs.setUseAboveLinesPlayedColor(true);
    await prefs.setUseGaussianBlur(true);

    final pos = ValueNotifier<Duration>(Duration.zero);
    addTearDown(pos.dispose);

    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: AppleLyricsView(
              lines: lines,
              currentTimeMs: 0,
              positionListenable: pos,
              isPlaying: true,
              forceDarkBackground: true,
              accentColor: accent,
            ),
          ),
        ),
      ),
    );
    final dynamic state = tester.state(find.byType(AppleLyricsView));
    state.lineBlurRendererForTest =
        (int a, int b, DuetAlignment c) async => makeImage();
    await tester.pump();

    // 逐帧推进：一旦焦点前进到行 1，行 0 的模糊图必须已经就绪。
    // 未就绪时焦点**不得**让出（清晰层会按上方行样式闪一下）。
    bool checked = false;
    for (int t = 1000; t <= 3900; t += 50) {
      pos.value = Duration(milliseconds: t);
      await tester.pump(const Duration(milliseconds: 16));
      final int focus = state.focusLineIndexForTest as int;
      if (focus > 0) {
        expect(state.lineBlurImageForTest(0), isNotNull,
            reason: '焦点已让出（focus=$focus）但行 0 的模糊图还没就绪 —— '
                '这就是「闪的是非模糊层」的来源');
        checked = true;
        break;
      }
    }
    expect(checked, isTrue, reason: '前置：焦点应在测试区间内前进');
  });

  testWidgets('焦点变化必须触发旧焦点行的清晰层退场交接（否则硬切闪一下）',
      (tester) async {
    final prefs = LyricPreferences.instance;
    await prefs.setUseGaussianBlur(false); // 连模糊都不开，只验清晰层交接

    final pos = ValueNotifier<Duration>(Duration.zero);
    addTearDown(pos.dispose);

    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: AppleLyricsView(
              lines: lines,
              currentTimeMs: 0,
              positionListenable: pos,
              isPlaying: true,
              forceDarkBackground: true,
              accentColor: accent,
            ),
          ),
        ),
      ),
    );
    final dynamic state = tester.state(find.byType(AppleLyricsView));
    await tester.pump();

    // 推进到焦点提前让出的时刻（行 1 入场 3400，行 0 人声结束 1000）
    for (int t = 200; t <= 3500; t += 100) {
      pos.value = Duration(milliseconds: t);
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(state.focusLineIndexForTest, 1, reason: '前置：焦点应已提前到行 1');

    // 行 0 的 LineRenderer 必须已进入退场淡出（alpha 从逐字均值接续），
    // 否则它会在焦点让出的那一帧从明亮硬切到暗色。
    expect(state.lineExitFadingForTest(0), isTrue,
        reason: '焦点让出时必须启动旧焦点行的清晰层退场交接，否则硬切闪一下');
  });
}
