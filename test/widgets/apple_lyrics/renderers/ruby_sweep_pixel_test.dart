import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// P2-1 优化验证：注音带与主行**同款逐字效果**。
///
/// 用 WordRenderer（当前行）真实绘制到 Picture 再取像素：
/// - 当前演唱行（当前字 = 第 0 字）：首字注音亮度 > 次字注音亮度
///   （首字注音被光前沿扫亮、次字仍是暗态 —— 与主行逐字亮暗同步）；
/// - 非当前行（均匀路径）：两处注音亮度相等（测试环境无模糊，亮态 alpha），
///   与演唱行的明显亮度差对照，证明逐字效果只在演唱行生效。
void main() {
  const double fontSize = 40;
  const int canvasW = 520;
  const int canvasH = 260;
  const double boxTop = 40;

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  /// 双字行：花（はな）/ 鳥（とり），各带注音。
  LyricLine twoCharLine() => LyricLine(
        startTime: 0,
        duration: 2000,
        text: '花鳥',
        words: <LyricWord>[
          LyricWord(
            startTime: 0,
            duration: 1000,
            text: '花',
            ruby: const <LyricRuby>[LyricRuby('はな')],
          ),
          LyricWord(
            startTime: 1000,
            duration: 1000,
            text: '鳥',
            ruby: const <LyricRuby>[LyricRuby('とり')],
          ),
        ],
      );

  /// 画一行并返回注音带内「首字中心窗口 / 次字中心窗口」的平均墨迹亮度。
  ///
  /// 字中心按正文 advance 实测（CJK↔CJK 无自动间距，与 WordRenderer 落字同源）。
  Future<({double first, double second})> renderRubyBrightness({
    required bool isActive,
    required int currentTimeMs,
  }) async {
    final LyricLine line = twoCharLine();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Offset.zero & ui.Size(canvasW.toDouble(), canvasH.toDouble()));
    canvas.drawRect(
      Offset.zero & ui.Size(canvasW.toDouble(), canvasH.toDouble()),
      Paint()..color = const Color(0xFF000000),
    );

    final WordRenderer renderer = WordRenderer();
    renderer.setLineState(isActive: isActive, scale: 1.0, blurActive: false);
    // 先空画一次完成行绑定（_ensureBound 测量字宽/墨迹区间）；
    // tick 在行未绑定时是 no-op（_boundLine == null 直接 return），
    // 不先绑定则 _maskX / _sweepFront 永远无效、注音退化为均匀色。
    renderer.paintLine(
      canvas,
      const Offset(20, boxTop),
      line,
      fontSize,
      maxWidth: canvasW - 40,
      viewportWidth: canvasW.toDouble(),
    );
    renderer.tick(0.2, currentTimeMs);
    renderer.paintLine(
      canvas,
      const Offset(20, boxTop),
      line,
      fontSize,
      maxWidth: canvasW - 40,
      viewportWidth: canvasW.toDouble(),
    );
    final picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(canvasW, canvasH);
    picture.dispose();

    final ByteData? byteData =
        await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final Uint8List bytes = byteData!.buffer.asUint8List();
    image.dispose();

    final double band = LyricRubyLayout.bandHeightForLine(line, fontSize);
    // 注音墨迹锚在主行墨迹顶点上方（rubyInkShift 自适应），采样区取
    // 「行盒顶 → 主行墨迹顶点」：注音在此区间内，主行墨迹不在此区间。
    final double mainInkTop = boxTop +
        band +
        (fontSize * LyricLayout.lineHeight - fontSize) / 2 *
            LyricRubyLayout.rubyMainPadFactor;
    final int bandBottomY = mainInkTop.ceil().clamp(0, canvasH);

    // 正文 advance 实测 → 两个字中心（与 paintLine 的 dx 累加同源）
    final TextStyle mainStyle = LyricLayout.mainStyle(fontSize);
    final double w0 = RubyWidthCache.of('花', mainStyle);
    final double w1 = RubyWidthCache.of('鳥', mainStyle);
    const double dx0 = 20; // offset.dx
    final double center0 = dx0 + w0 / 2;
    final double center1 = dx0 + w0 + w1 / 2;

    double meanLuminance(double centerX) {
      double sum = 0;
      int count = 0;
      for (int y = boxTop.floor(); y < bandBottomY; y++) {
        for (int x = (centerX - 10).floor(); x < (centerX + 10).floor(); x++) {
          if (x < 0 || x >= canvasW) continue;
          final int i = (y * canvasW + x) * 4;
          final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
          if (lum < 40) continue;
          sum += lum;
          count++;
        }
      }
      return count == 0 ? 0 : sum / count;
    }

    return (first: meanLuminance(center0), second: meanLuminance(center1));
  }

  test('S1. 当前演唱行：首字注音亮、次字注音暗（逐字效果与主行同步）', () async {
    final ({double first, double second}) b =
        await renderRubyBrightness(isActive: true, currentTimeMs: 500);
    expect(b.first, greaterThan(0), reason: '首字注音必须画出');
    expect(b.second, greaterThan(0), reason: '次字注音必须画出');
    expect(
      b.first,
      greaterThan(b.second * 1.5),
      reason: '首字注音应被光前沿扫亮，明显亮于暗态的次字注音',
    );
  });

  test('S2. 非当前行：两处注音同为均匀亮态（无逐字效果）', () async {
    final ({double first, double second}) active =
        await renderRubyBrightness(isActive: true, currentTimeMs: 500);
    final ({double first, double second}) inactive =
        await renderRubyBrightness(isActive: false, currentTimeMs: 500);

    expect(inactive.first, greaterThan(100), reason: '非当前行注音照常绘制（测试环境无模糊，alpha 为亮态）');
    final double inactiveSplit = (inactive.first - inactive.second).abs();
    expect(
      inactiveSplit,
      lessThan(5),
      reason: '非当前行两处注音亮度应相等（均匀路径，无逐字效果）',
    );
    final double activeSplit = (active.first - active.second).abs();
    expect(
      activeSplit,
      greaterThan(inactiveSplit * 3),
      reason: '同帧对照：演唱行两处注音存在明显亮度差（逐字效果），'
              '非当前行则完全均匀',
    );
  });

  test('S3. classic 字内渐变模式：注音同样逐字亮暗（maskX 前沿）', () async {
    // 默认 fillMode 为 sweep（S1/S2 已覆盖）；切到 classic 验证
    // maskX 过渡中心作为注音光前沿的另一条分支。
    await LyricPreferences.instance.setFillMode(LyricFillMode.classic);
    addTearDown(() => LyricPreferences.instance.setFillMode(LyricFillMode.sweep));

    // 字内 25%：maskX 落在首字内、远离次字，classic 过渡带（宽 = 整字宽）
    // 不会波及次字注音，亮度差最干净。
    final ({double first, double second}) b =
        await renderRubyBrightness(isActive: true, currentTimeMs: 250);
    expect(b.first, greaterThan(0), reason: '首字注音必须画出');
    expect(b.second, greaterThan(0), reason: '次字注音必须画出');
    expect(
      b.first,
      greaterThan(b.second * 1.5),
      reason: 'classic 模式下首字注音应被过渡带提亮，亮于暗态的次字注音',
    );
  });

  // ====================== 换行行注音前沿（S4/S5）======================

  /// 换行行：花(ruby はな) 鳥 / 風(ruby かぜ) 月(ruby つき)，每行两字。
  LyricLine wrappedLine() => LyricLine(
        startTime: 0,
        duration: 3000,
        text: '花鳥風月',
        words: <LyricWord>[
          LyricWord(
            startTime: 0,
            duration: 700,
            text: '花',
            ruby: const <LyricRuby>[LyricRuby('はな')],
          ),
          LyricWord(startTime: 700, duration: 700, text: '鳥'),
          LyricWord(
            startTime: 1400,
            duration: 700,
            text: '風',
            ruby: const <LyricRuby>[LyricRuby('かぜ')],
          ),
          LyricWord(
            startTime: 2100,
            duration: 900,
            text: '月',
            ruby: const <LyricRuby>[LyricRuby('つき')],
          ),
        ],
      );

  /// 画换行行并返回第 1 视觉行（風/月）两处注音的平均墨迹亮度。
  ///
  /// 第 1 行正文顶 = boxTop + band0 + mainLineH + band1；注音墨迹锚在
  /// 该行主行墨迹顶点上方（rubyInkShift 按 wrapLineHeight 自适应）。
  Future<({double kaze, double tuki})> renderWrappedRow1Ruby({
    required int currentTimeMs,
  }) async {
    const double fsz = 40;
    const double wTop = 30;
    const int wW = 260;
    const int wH = 420;
    final LyricLine line = wrappedLine();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, wW.toDouble(), wH.toDouble()),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, wW.toDouble(), wH.toDouble()),
      Paint()..color = const Color(0xFF000000),
    );
    final WordRenderer renderer = WordRenderer();
    renderer.setLineState(isActive: true, scale: 1.0, blurActive: false);
    renderer.paintLine(
      canvas,
      const Offset(10, wTop),
      line,
      fsz,
      // 每行只放得下两个字 → 必然换行为 2 个视觉行
      maxWidth: fsz * 2.2,
      viewportWidth: wW.toDouble(),
    );
    renderer.tick(0.2, currentTimeMs);
    renderer.paintLine(
      canvas,
      const Offset(10, wTop),
      line,
      fsz,
      maxWidth: fsz * 2.2,
      viewportWidth: wW.toDouble(),
    );
    final picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(wW, wH);
    picture.dispose();
    final ByteData? bd =
        await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final Uint8List bytes = bd!.buffer.asUint8List();
    image.dispose();

    final double mainLineH = fsz * LyricLayout.lineHeight;
    final double wrapH = mainLineH * LyricLayout.wrapLineHeightFactor;
    final double band = LyricRubyLayout.fontSize(fsz) * LyricRubyLayout.rubyLineHeight;
    // 第 1 行正文顶（逐行注音带 + 主行行盒）
    final double row1BodyTop = wTop + band + mainLineH + band;
    // 第 1 行主行墨迹顶点（采样下界之外，避免混入正文墨迹）
    final double row1MainInkTop =
        row1BodyTop + (wrapH - fsz) / 2 * LyricRubyLayout.rubyMainPadFactor;

    double meanLum(double centerX, int fromY, int toY) {
      double sum = 0;
      int count = 0;
      for (int y = fromY; y < toY; y++) {
        for (int x = (centerX - 10).floor(); x < (centerX + 10).floor(); x++) {
          if (x < 0 || x >= wW) continue;
          final int i = (y * wW + x) * 4;
          final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
          if (lum < 40) continue;
          sum += lum;
          count++;
        }
      }
      return count == 0 ? 0 : sum / count;
    }

    // 第 1 行注音墨迹在 [row1BodyTop-10, row1MainInkTop) 内（锚定公式同源；
    // 下界再往下会带进第 0 行正文墨迹底沿，污染采样）
    final int fromY = (row1BodyTop - 10).floor();
    final int toY = row1MainInkTop.floor();
    // 第 1 行字中心：風 [10,50]→30，月 [50,90]→70（advance 同源）
    return (
      kaze: meanLum(30, fromY, toY),
      tuki: meanLum(70, fromY, toY),
    );
  }

  test('S4. 换行行注音：当前字在第 1 行时按真实进度逐字亮暗', () async {
    // 当前字 = 風（第 1 行，字内 50%）：風注音半亮、月注音暗。
    final ({double kaze, double tuki}) b =
        await renderWrappedRow1Ruby(currentTimeMs: 1750);
    expect(b.kaze, greaterThan(0), reason: '風注音必须画出');
    expect(b.tuki, greaterThan(0), reason: '月注音必须画出');
    expect(
      b.kaze,
      greaterThan(b.tuki * 1.3),
      reason: '風注音应被光前沿半亮，明显亮于暗态的月注音',
    );
  });

  test('S5. 换行行注音：当前字在第 0 行时第 1 行注音保持暗态（不跟随第一行进度）', () async {
    // 当前字 = 花（第 0 行，字内 50%）：光前沿未到第 1 行，
    // 第 1 行两处注音必须都是暗态。修复前：整行坐标直接当该行前沿，
    // 第 1 行注音跟随第 0 行进度整体提亮（真机「已播进度异常」）。
    final ({double kaze, double tuki}) b =
        await renderWrappedRow1Ruby(currentTimeMs: 350);
    expect(
      b.kaze,
      lessThan(100),
      reason: '当前字在第 0 行时第 1 行風注音必须保持暗态，'
              '实测 ${b.kaze}（跟随第一行进度会明显提亮）',
    );
    expect(
      b.tuki,
      lessThan(100),
      reason: '当前字在第 0 行时第 1 行月注音必须保持暗态，'
              '实测 ${b.tuki}',
    );
    expect(
      (b.kaze - b.tuki).abs(),
      lessThan(15),
      reason: '第 1 行两处注音同为暗态、亮度应接近',
    );
  });
}
