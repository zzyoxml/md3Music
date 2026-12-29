import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';

/// P2-2 第二条扫光：音译亮度必须**跟随该字的逐字进度**。
///
/// 做法：同一行在两个不同演唱时刻渲染，只统计**音译带左半区**（第一个字
/// 的读音）的平均亮度：
/// - 第一字未开唱 → 音译应为暗色（未播 alpha）；
/// - 第一字唱完后 → 同区域音译应变亮。
/// 亮度上升即证明「音译扫光由逐字进度驱动」，而不是恒定色或独立时钟。
void main() {
  const double fontSize = 40;
  const int canvasW = 640;
  const int canvasH = 320;
  const double boxTop = 40;

  LyricLine line() => LyricLine(
        startTime: 0,
        duration: 2000,
        text: '花鳥',
        words: <LyricWord>[
          LyricWord(
            startTime: 0,
            duration: 1000,
            text: '花',
            pronunciation: 'hana',
          ),
          LyricWord(
            startTime: 1000,
            duration: 1000,
            text: '鳥',
            pronunciation: 'tori',
          ),
        ],
      );

  /// 在指定时刻渲染，返回音译带左半区的平均亮度。
  Future<double> brightnessAt(int timeMs) async {
    final LyricLine l = line();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Offset.zero & ui.Size(canvasW.toDouble(), canvasH.toDouble()),
    );
    canvas.drawRect(
      Offset.zero & ui.Size(canvasW.toDouble(), canvasH.toDouble()),
      Paint()..color = const Color(0xFF000000),
    );

    final WordRenderer r = WordRenderer();
    r.setLineState(isActive: true, scale: 1.0, blurActive: false);
    // **必须先绑定行**：tick 在 _boundLine == null 时直接返回，
    // 否则进度永远不推进（这是本测试最初失败的原因）。
    r.prepareFor(l, fontSize);
    // 用多次 tick 推进到目标时刻，让字内进度/alpha 自然收敛
    int clock = 0;
    while (clock < timeMs) {
      final int step = (timeMs - clock) > 16 ? 16 : (timeMs - clock);
      r.tick(step / 1000.0, clock);
      clock += step;
    }
    r.tick(0.016, timeMs);
    r.paintLine(
      canvas,
      const Offset(20, boxTop),
      l,
      fontSize,
      maxWidth: canvasW - 40,
      viewportWidth: canvasW.toDouble(),
    );
    final picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(canvasW, canvasH);
    picture.dispose();

    final double bodyBottom = boxTop + fontSize * LyricLayout.lineHeight;
    final double gap = LyricRubyLayout.pronunciationBandGap(fontSize);
    final int top = (bodyBottom + gap).floor().clamp(0, canvasH);
    final int bottom = canvasH;

    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final Uint8List bytes = data!.buffer.asUint8List();
    image.dispose();
    // 只取左半区（第一个字的读音大致落在这里）
    int sum = 0;
    int n = 0;
    for (int y = top; y < bottom; y++) {
      for (int x = 20; x < canvasW ~/ 2; x++) {
        final int i = (y * canvasW + x) * 4;
        sum += (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        n++;
      }
    }
    return n == 0 ? 0 : sum / n;
  }

  test('T1. 音译亮度随逐字进度上升（第二条扫光确实在动）', () async {
    // 时刻 0：第一字还没唱，音译应偏暗
    final double early = await brightnessAt(0);
    // 时刻 1500：第一字已唱完，音译应变亮
    final double late = await brightnessAt(1500);
    expect(
      late,
      greaterThan(early),
      reason: '首字唱完后其读音应变亮；early=$early late=$late',
    );
  });

  test('T2. 音译带存在时不会把正文推出画布', () async {
    final double b = await brightnessAt(1500);
    expect(b, greaterThan(0));
  });
}
