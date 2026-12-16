import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';

/// 真机反馈「音译没有逐字动画」的回归测试。
///
/// 判据：同一行音译带里，**已播字的读音必须比未播字的读音更亮**。
/// 早期实现整行同色（或逐字独立居中导致重叠），本测试用左右两半的平均亮度
/// 差来钉住「扫光前沿确实把带切成两段」。
void main() {
  const double fontSize = 44;
  const int canvasW = 900;
  const int canvasH = 340;
  const double boxTop = 40;

  LyricLine line() => LyricLine(
        startTime: 0,
        duration: 2000,
        text: '天真得',
        words: <LyricWord>[
          LyricWord(
            startTime: 0,
            duration: 700,
            text: '天',
            pronunciation: 'tin',
          ),
          LyricWord(
            startTime: 700,
            duration: 700,
            text: '真',
            pronunciation: 'zan',
          ),
          LyricWord(
            startTime: 1400,
            duration: 600,
            text: '得',
            pronunciation: 'da',
          ),
        ],
      );

  /// 渲染到 timeMs，返回音译带内 (左段亮度, 右段亮度)。
  Future<(double, double)> renderAt(int timeMs) async {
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

    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(canvasW, canvasH);
    picture.dispose();
    final ByteData data =
        (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final Uint8List bytes = data.buffer.asUint8List();
    image.dispose();

    // 音译带纵向范围
    final double bodyBottom = boxTop + fontSize * LyricLayout.lineHeight;
    final double gap = LyricRubyLayout.pronunciationBandGap(fontSize);
    final int top = (bodyBottom + gap).floor().clamp(0, canvasH);
    final int bottom = canvasH;

    // 带内实际墨迹的横向包围盒，再按中线一分为二
    int minX = canvasW, maxX = -1;
    for (int y = top; y < bottom; y++) {
      for (int x = 0; x < canvasW; x++) {
        final int i = (y * canvasW + x) * 4;
        final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum < 25) continue;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
      }
    }
    if (maxX < 0) return (0.0, 0.0);
    final int mid = (minX + maxX) ~/ 2;

    double sumL = 0, sumR = 0;
    int nL = 0, nR = 0;
    for (int y = top; y < bottom; y++) {
      for (int x = minX; x <= maxX; x++) {
        final int i = (y * canvasW + x) * 4;
        final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (x <= mid) {
          sumL += lum;
          nL++;
        } else {
          sumR += lum;
          nR++;
        }
      }
    }
    return (
      nL == 0 ? 0.0 : sumL / nL,
      nR == 0 ? 0.0 : sumR / nR,
    );
  }

  test('S1. 唱到第二字时：音译带左半明显亮于右半（扫光前沿存在）', () async {
    // 时刻 900ms：第一字已唱完、第二字唱到一半、第三字未唱
    final (double left, double right) = await renderAt(900);
    expect(
      left,
      greaterThan(right + 3),
      reason: '已播侧应比未播侧亮；left=$left right=$right',
    );
  });

  test('S2. 刚开唱时整条带几乎全暗；唱完后整条带几乎全亮', () async {
    final (double leftEarly, double rightEarly) = await renderAt(0);
    final (double leftLate, double rightLate) = await renderAt(1900);
    // ignore: avoid_print
    print('[sweep] early=($leftEarly, $rightEarly) '
        'late=($leftLate, $rightLate)');

    // 开唱：两段都暗（未播色），差值不应大到「一半亮一半暗」
    expect(
      (leftEarly - rightEarly).abs(),
      lessThan((leftLate - leftEarly).abs().clamp(1.0, double.infinity)),
    );
    // 唱完：两段都变亮
    expect(leftLate, greaterThan(leftEarly + 2));
    expect(rightLate, greaterThan(rightEarly + 2));
  });

  test('S3. 音译带是连续排布（不是逐字居中留大洞）', () async {
    // 全亮态下统计带内墨迹覆盖率：连续排布应显著高于逐字居中
    final LyricLine l = line();
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(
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
    r.tick(0.3, 1900);
    r.paintLine(
      canvas,
      const Offset(20, boxTop),
      l,
      fontSize,
      maxWidth: canvasW - 40,
      viewportWidth: canvasW.toDouble(),
    );
    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(canvasW, canvasH);
    picture.dispose();
    final ByteData data =
        (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final Uint8List bytes = data.buffer.asUint8List();
    image.dispose();

    final double bodyBottom = boxTop + fontSize * LyricLayout.lineHeight;
    final double gap = LyricRubyLayout.pronunciationBandGap(fontSize);
    final int top = (bodyBottom + gap).floor().clamp(0, canvasH);

    // 逐列判断该列是否在带内有墨迹，统计「有墨迹列」数量与跨度
    int firstCol = -1;
    int lastCol = -1;
    int inkedCols = 0;
    for (int x = 0; x < canvasW; x++) {
      bool has = false;
      for (int y = top; y < canvasH; y++) {
        final int i = (y * canvasW + x) * 4;
        final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum < 25) continue;
        has = true;
        break;
      }
      if (!has) continue;
      inkedCols++;
      if (firstCol < 0) firstCol = x;
      lastCol = x;
    }
    expect(firstCol, greaterThanOrEqualTo(0));
    final int span = lastCol - firstCol + 1;
    // 连续排布：有墨迹列占跨度的比例应较高（留白只在字母间，不是整字空洞）
    expect(
      inkedCols / span,
      greaterThan(0.45),
      reason: '音译应是连续一条带 (inked=$inkedCols span=$span)',
    );
  });
}
