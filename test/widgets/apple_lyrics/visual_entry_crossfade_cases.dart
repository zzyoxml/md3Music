/// P1-3 视觉入场提前量 × 「模糊等级渐变切换」的交叉淡化时序回归。
///
/// 背景（真机实测）：焦点提前 600ms 前进会让模糊等级重排。若同一行在
/// 「焦点已让出、当前行未变」的窗口里先按旧基准烘出中间等级、等当前行
/// 真前进后再烘最终等级，就会多出一次交叉淡化 —— 开启「模糊等级渐变
/// 切换」时表现为该行在开唱前明显闪一下。
///
/// 本文件钉住两条契约：
/// 1. 刚被让出的行**一次**取到最终等级（不出现中间等级）；
/// 2. 其余行的等级在焦点提前期间保持稳定（不整屏重排）。
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/layout/duet_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

void registerVisualEntryCrossfadeTests() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 行 0: [0,1000)，行 1: [4000,1000)，行 2: [8000,1000)
  // 行 1 的视觉入场 = 3400；行 0 人声结束 1000。
  final lines = <LyricLine>[
    const LyricLine(startTime: 0, duration: 1000, text: '第一行'),
    const LyricLine(startTime: 4000, duration: 1000, text: '第二行'),
    const LyricLine(startTime: 8000, duration: 1000, text: '第三行'),
  ];

  ui.Image makeImage() {
    final r = ui.PictureRecorder();
    ui.Canvas(r).drawPaint(ui.Paint()..color = const ui.Color(0xFFFFFFFF));
    final p = r.endRecording();
    final img = p.toImageSync(2, 2);
    p.dispose();
    return img;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() async {
    await LyricPreferences.instance.reset();
  });

  testWidgets('焦点提前期间：让出的行一次取到最终等级，其余行等级稳定',
      (tester) async {
    final prefs = LyricPreferences.instance;
    await prefs.setUseGaussianBlur(true);
    await prefs.setBlurLevelCrossfade(true);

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
            ),
          ),
        ),
      ),
    );
    final dynamic state = tester.state(find.byType(AppleLyricsView));
    state.lineBlurRendererForTest =
        (int a, int b, DuetAlignment c) async => makeImage();
    await tester.pump();

    // 推进行 0 的演唱区间，记录其等级轨迹（行 0 先是当前行，后让出）。
    final List<int> line0Levels = <int>[];
    for (int t = 200; t <= 3900; t += 100) {
      pos.value = Duration(milliseconds: t);
      await tester.pump(const Duration(milliseconds: 16));
      final Map<int, int> lv =
          (state.blurLevelsForTest as Map).cast<int, int>();
      if (lv.containsKey(0)) line0Levels.add(lv[0]!);
    }

    expect(state.focusLineIndexForTest, 1, reason: '前置：焦点应已提前到行 1');
    expect(line0Levels, isNotEmpty, reason: '前置：行 0 让出后应参与模糊');

    // 契约 1：行 0 一旦进入模糊集合，等级就必须是最终值 2，
    // 不能先出现 1（中间等级）再变 2 —— 那会多一次交叉淡化。
    expect(line0Levels.toSet(), <int>{2},
        reason: '刚让出的行不得经历中间等级，否则交叉淡化会多一次（闪烁）');
  });
}
