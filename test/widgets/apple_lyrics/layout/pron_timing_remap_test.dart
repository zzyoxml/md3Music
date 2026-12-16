import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// P2-2：逐字音译时间合理性校验（UGC KRC 字时间提前跑完 → 按行时长均摊）。
///
/// 真机反馈：部分粤语歌逐字罗马音扫光快于真实演唱。实测根因是 UGC 上传
/// 歌词的字级时间覆盖远小于行级 duration（如 3 字行只覆盖前 25%），
/// 罗马音轨道逐字继承这些时间 → 扫光提前跑完。修复为每字等分行时长。
void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  group('pronTimingUnreliable', () {
    test('字时间覆盖 ≥ 75% 行时长 → false（原样，零改动）', () {
      final line = LyricLine(
        startTime: 1000,
        duration: 2000,
        text: 'ABCD',
        words: const [
          LyricWord(startTime: 1000, duration: 500, text: 'A'),
          LyricWord(startTime: 1500, duration: 500, text: 'B'),
          LyricWord(startTime: 2000, duration: 500, text: 'C'),
          LyricWord(startTime: 2500, duration: 500, text: 'D'),
        ],
      );
      expect(LyricRubyLayout.pronTimingUnreliable(line), isFalse);
    });

    test('字时间只覆盖 50% 行时长 → true（按行均摊）', () {
      final line = LyricLine(
        startTime: 1000,
        duration: 2000,
        text: 'ABCD',
        words: const [
          LyricWord(startTime: 1000, duration: 250, text: 'A'),
          LyricWord(startTime: 1250, duration: 250, text: 'B'),
          LyricWord(startTime: 1500, duration: 250, text: 'C'),
          LyricWord(startTime: 1750, duration: 250, text: 'D'),
        ],
      );
      expect(LyricRubyLayout.pronTimingUnreliable(line), isTrue);
    });

    test('字覆盖比行还长（覆盖 > 行时长）→ false（不压缩）', () {
      final line = LyricLine(
        startTime: 1000,
        duration: 1000,
        text: 'ABCD',
        words: const [
          LyricWord(startTime: 1000, duration: 600, text: 'A'),
          LyricWord(startTime: 1600, duration: 600, text: 'B'),
          LyricWord(startTime: 2200, duration: 600, text: 'C'),
          LyricWord(startTime: 2800, duration: 600, text: 'D'),
        ],
      );
      expect(LyricRubyLayout.pronTimingUnreliable(line), isFalse);
    });

    test('无逐字时间 → false', () {
      final line = LyricLine(
        startTime: 1000,
        duration: 2000,
        text: 'ABCD',
      );
      expect(LyricRubyLayout.pronTimingUnreliable(line), isFalse);
    });
  });

  group('像素级：均摊生效（扫光铺满整行而非提前跑完）', () {
    const double fontSize = 40;
    const double boxTop = 40;

    /// 字时间只覆盖行前 25% 的行（UGC 劣质时间典型样态）。
    LyricLine badTimingLine() => LyricLine(
          startTime: 1000,
          duration: 2000,
          text: '陀飛輪',
          words: const [
            LyricWord(
              startTime: 1000,
              duration: 166,
              text: '陀',
              pronunciation: 'to',
            ),
            LyricWord(
              startTime: 1166,
              duration: 166,
              text: '飛',
              pronunciation: 'fei',
            ),
            LyricWord(
              startTime: 1332,
              duration: 166,
              text: '輪',
              pronunciation: 'leon',
            ),
          ],
        );

    /// 渲染并返回音译带内「右 1/3」的平均亮度（暗态≈50、亮态≈150+）。
    Future<double> renderRightLuminance({
      required int offsetMs,
    }) async {
      final line = badTimingLine();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(
        recorder,
        const Rect.fromLTWH(0, 0, 300, 260),
      );
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 300, 260),
        Paint()..color = const Color(0xFF000000),
      );
      final WordRenderer renderer = WordRenderer();
      renderer.setLineState(isActive: true, scale: 1.0, blurActive: false);
      renderer.paintLine(
        canvas,
        const Offset(20, boxTop),
        line,
        fontSize,
        maxWidth: 260,
        viewportWidth: 300,
      );
      renderer.tick(0.2, 1000 + offsetMs);
      renderer.paintLine(
        canvas,
        const Offset(20, boxTop),
        line,
        fontSize,
        maxWidth: 260,
        viewportWidth: 300,
      );
      final picture = recorder.endRecording();
      final ui.Image image = await picture.toImage(300, 260);
      picture.dispose();
      final ByteData? bd =
          await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final Uint8List bytes = bd!.buffer.asUint8List();
      image.dispose();

      // 音译带在正文底以下：[bodyBottom+1, bodyBottom + bandH)
      final double mainLineH = fontSize * LyricLayout.lineHeight;
      final double bandH = LyricRubyLayout.pronunciationBandHeight(
        fontSize,
        hasPronunciation: true,
      );
      final int fromY = (boxTop + mainLineH + 1).floor();
      final int toY = (boxTop + mainLineH + bandH).ceil();

      double sum = 0;
      int count = 0;
      for (int y = fromY; y < toY; y++) {
        for (int x = 200; x < 300; x++) {
          final int i = (y * 300 + x) * 4;
          final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
          if (lum < 40) continue; // 跳过空白
          sum += lum;
          count++;
        }
      }
      return count == 0 ? 0 : sum / count;
    }

    test('行中段（t=50%）：右 1/3 保持暗态（均摊铺满整行）', () async {
      // t = 行 start + 1000ms：字时间早已播完（无均摊则整条全亮）。
      // 均摊后第 3 字占行尾 1/3，此刻右侧仍应是暗态字形。
      final double mid = await renderRightLuminance(offsetMs: 1000);
      expect(mid, greaterThan(0), reason: '右侧必须有字形（暗态也算）');
      expect(
        mid,
        lessThan(110),
        reason: '行中段右侧应保持暗态（暗态字形亮度≈99，亮态≈150+；'
            '实测 $mid —— 均摊生效，扫光未提前跑完）',
      );
    });

    test('行尾（t=100%）：右 1/3 全亮（对照组）', () async {
      final double end = await renderRightLuminance(offsetMs: 2000);
      expect(
        end,
        greaterThan(120),
        reason: '行尾右侧必须全亮（亮态字形平均亮度应明显高于暗态 <90）',
      );
    });
  });
}
