import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';

/// 用户要求「一比一复刻主歌词的渐变」——本测试钉住两件事：
/// 1. 音译带是**羽化渐变**，不是硬边界（前沿两侧有连续过渡像素）；
/// 2. 词与词之间**保留空格**（不再连成一团）。
void main() {
  const double fontSize = 44;
  const int canvasW = 980;
  const int canvasH = 340;
  const double boxTop = 40;

  LyricLine line() => LyricLine(
        startTime: 0,
        duration: 2000,
        text: '令神',
        words: <LyricWord>[
          LyricWord(
            startTime: 0,
            duration: 1000,
            text: '令',
            // 注意尾随空格：这是酷狗真实数据形态
            pronunciation: 'ling ',
          ),
          LyricWord(
            startTime: 1000,
            duration: 1000,
            text: '神',
            pronunciation: 'san ',
          ),
        ],
      );

  Future<Uint8List> renderAt(int timeMs, LyricLine l) async {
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
    r.prepareFor(l, fontSize);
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
    final ByteData data =
        (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final Uint8List bytes = data.buffer.asUint8List();
    image.dispose();
    return bytes;
  }

  /// 音译带每列的亮度（取该列最大亮度，避免行高留白稀释）。
  List<int> columnLum(Uint8List bytes) {
    final double bodyBottom = boxTop + fontSize * LyricLayout.lineHeight;
    final double gap = LyricRubyLayout.pronunciationBandGap(fontSize);
    final int top = (bodyBottom + gap).floor().clamp(0, canvasH);
    final List<int> out = <int>[];
    for (int x = 0; x < canvasW; x++) {
      int best = 0;
      for (int y = top; y < canvasH; y++) {
        final int i = (y * canvasW + x) * 4;
        final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum > best) best = lum;
      }
      out.add(best);
    }
    return out;
  }

  test('G1. 音译带是羽化渐变：前沿处存在多个中间亮度台阶', () async {
    // 时刻 800ms：第一字接近唱完、第二字未唱 → 前沿落在两字之间
    final List<int> cols = columnLum(await renderAt(800, line()));
    // 只看有墨迹的列
    final int peak = cols.reduce((int a, int b) => a > b ? a : b);
    expect(peak, greaterThan(60), reason: '应有可观的亮度');

    // 统计中间亮度（介于 20% 与 80% 峰值之间）的列数：
    // 硬边界只有 0~1 列过渡；羽化渐变会有明显一段。
    final int lowBand = (peak * 0.20).round();
    final int highBand = (peak * 0.80).round();
    int midCols = 0;
    for (final int v in cols) {
      if (v > lowBand && v < highBand) midCols++;
    }
    // ignore: avoid_print
    print('[feather] peak=$peak midCols=$midCols cols=${cols.where((int v) => v > 20).length}');
    expect(
      midCols,
      greaterThanOrEqualTo(4),
      reason: '羽化过渡应有连续中间台阶（硬边界只会 0~1 列）；实测 midCols=$midCols',
    );
  });

  test('G2. 词间保留空格：整条带中间有空白间隙', () async {
    final List<int> cols = columnLum(await renderAt(1999, line()));
    // 全亮态下，找「有墨迹 → 空白 → 有墨迹」的中间断点
    int firstInk = -1;
    int lastInk = -1;
    for (int x = 0; x < cols.length; x++) {
      if (cols[x] < 25) continue;
      if (firstInk < 0) firstInk = x;
      lastInk = x;
    }
    expect(firstInk, greaterThanOrEqualTo(0));
    // 中间找一个连续空白段（宽度 ≥ 4px）
    int gapRun = 0;
    int maxGap = 0;
    for (int x = firstInk; x <= lastInk; x++) {
      if (cols[x] < 25) {
        gapRun++;
        if (gapRun > maxGap) maxGap = gapRun;
      } else {
        gapRun = 0;
      }
    }
    expect(
      maxGap,
      greaterThanOrEqualTo(4),
      reason: '词与词之间应有空格间隙（实测最大空白=$maxGap px）',
    );
  });
}
