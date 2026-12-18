import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/line_renderer.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';

/// 注音行「重影」回归测试（真机 `Screenshot_2026-12-10-19-56-27`）。
///
/// 用户反馈：含注音的当前行看起来「叠在一起」。逐层分离真机像素后确认
/// 现象是**同一行被画了两遍**：
/// - 清晰亮层（已播字）墨迹高 75px、宽 147px；
/// - 暗层墨迹高 122px、宽 179px，宽高比 ≈ 1.22 ≈ `1 / inactiveScale(0.85)`，
///   且纵向中心与亮层几乎重合 → 是「绕自身中心放大」的副本。
///
/// 本文件把这条判据固化成断言：一行只允许有一份墨迹。
/// 只测 `WordRenderer`（当前行）单次绘制，因此失败即说明**同一绘制路径内部**
/// 出现了重复；跨层重复由 `AppleLyricsView` 层的门控负责，见
/// `_paintBlurLayers` 的入场模糊层分支。
void main() {
  const double fontSize = 40;
  const int canvasW = 560;
  const int canvasH = 260;
  const double boxTop = 30;
  const double boxLeft = 20;

  LyricLine rubyLine({String text = '花鳥'}) => LyricLine(
    startTime: 0,
    duration: 2000,
    text: text,
    words: <LyricWord>[
      LyricWord(
        startTime: 0,
        duration: 1000,
        text: '花',
        ruby: const <LyricRuby>[LyricRuby('はな')],
      ),
      LyricWord(startTime: 1000, duration: 1000, text: '鳥'),
    ],
  );

  /// 画一行并返回灰度像素（行优先）。
  Future<_Ink> render(LyricLine line) async {
    final frameSize = ui.Size(canvasW.toDouble(), canvasH.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Offset.zero & frameSize);
    canvas.drawRect(
      Offset.zero & frameSize,
      Paint()..color = const Color(0xFF000000),
    );

    final WordRenderer renderer = WordRenderer();
    renderer.setLineState(isActive: true, scale: 1.0, blurActive: false);
    renderer.tick(0.2, 0);
    renderer.paintLine(
      canvas,
      const Offset(boxLeft, boxTop),
      line,
      fontSize,
      maxWidth: canvasW - boxLeft * 2,
      viewportWidth: canvasW.toDouble(),
    );
    final picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(canvasW, canvasH);
    picture.dispose();

    final ByteData data = (await image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    image.dispose();
    final Uint8List bytes = data.buffer.asUint8List();
    final List<int> gray = List<int>.filled(canvasW * canvasH, 0);
    for (int i = 0; i < gray.length; i++) {
      final int o = i * 4;
      gray[i] = (bytes[o] + bytes[o + 1] + bytes[o + 2]) ~/ 3;
    }
    return _Ink(gray, canvasW, canvasH);
  }

  test('D1. 含注音行只画一遍：正文墨迹纵向只有一个连续带', () async {
    final _Ink ink = await render(rubyLine());
    // 正文（注音带以下）的墨迹纵向投影必须连续：出现两个分离的带
    // 就是「清晰层 + 放大副本」叠在一起的典型特征。
    final List<(int, int)> bands = ink.rowBands(threshold: 40);
    expect(bands, isNotEmpty, reason: '正文必须画出来');
    // 注音带在正文上方，正文带是最后一个。
    final (int top, int bottom) = bands.last;
    expect(
      bottom - top,
      lessThan(fontSize * 1.6),
      reason: '正文墨迹高度不应超过一个行盒（放大副本会把高度顶大）',
    );
  });

  test('D2. 正文墨迹宽度 = 该行字宽之和（放大副本会明显更宽）', () async {
    final LyricLine line = rubyLine();
    final _Ink ink = await render(line);

    // 用与绘制同源的样式量出两字自然宽度之和。
    final TextPainter measure = TextPainter(
      text: TextSpan(
        text: line.text,
        style: TextStyle(
          fontSize: fontSize,
          height: LyricLayout.lineHeight,
          fontFamily: LyricLayout.fontFamily,
          fontWeight: LyricLayout.fontWeight,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final double expected = measure.width;
    measure.dispose();

    final (int left, int right) = ink.columnExtent(threshold: 40);
    final double actual = (right - left + 1).toDouble();
    // 字形自带 side bearing，实测略宽于 advance 之和；但放大副本会宽 ~18%。
    expect(
      actual,
      lessThan(expected * 1.10),
      reason: '墨迹宽 $actual 不应超过字宽之和 $expected 的 110%',
    );
  });

  test('D3. 注音落在自己的字正上方（落点与正文列宽同源）', () async {
    final LyricLine line = rubyLine();
    final _Ink ink = await render(line);

    final double band = LyricRubyLayout.bandHeightForLine(line, fontSize);
    expect(band, greaterThan(0));

    // 注音墨迹锚在主行墨迹顶点上方（rubyInkShift 自适应），采样区取
    // 「行盒顶 → 主行墨迹顶点」：注音在此区间内，且不会混入正文墨迹。
    final double mainInkTop = boxTop +
        band +
        (fontSize * LyricLayout.lineHeight - fontSize) / 2 *
            LyricRubyLayout.rubyMainPadFactor;
    // 注音带（行盒顶 ~ 主行墨迹顶点）内应有墨迹，且水平位置落在首字列内。
    final (int left, int right) = ink.columnExtent(
      threshold: 40,
      fromY: boxTop.round(),
      toY: mainInkTop.round(),
    );
    expect(right, greaterThan(left), reason: '注音带内必须有假名墨迹');

    // 首字列宽（含 side bearing 余量）：注音「はな」比「花」宽，允许溢出，
    // 但不得整块跑到第二个字上方。
    final TextPainter one = TextPainter(
      text: TextSpan(
        text: '花',
        style: TextStyle(
          fontSize: fontSize,
          height: LyricLayout.lineHeight,
          fontFamily: LyricLayout.fontFamily,
          fontWeight: LyricLayout.fontWeight,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final double firstCharWidth = one.width;
    one.dispose();
    final double rubyCenter = (left + right) / 2;
    final double firstCharCenter = boxLeft + firstCharWidth / 2;
    expect(
      (rubyCenter - firstCharCenter).abs(),
      lessThan(firstCharWidth * 0.75),
      reason: '注音中心 $rubyCenter 应贴近首字中心 $firstCharCenter',
    );
  });

  test('D4. 换行且第二行带注音：两行墨迹不重叠（真机「一换行就重叠」回归）', () async {
    // 构造必须换行、且**第二行**首字带注音的行：历史缺陷是换行推进时用
    // 推进前的 visualLineIndex 查 rubyBodyTops，导致第 1 个视觉行取到
    // 第 0 行的 y，把换行后的正文与注音画回上一行位置（重叠）。
    const double fsz = 40;
    final LyricLine line = LyricLine(
      startTime: 0,
      duration: 3000,
      text: '花鳥風月',
      words: <LyricWord>[
        LyricWord(startTime: 0, duration: 700, text: '花'),
        LyricWord(startTime: 700, duration: 700, text: '鳥'),
        LyricWord(
          startTime: 1400,
          duration: 700,
          text: '風',
          ruby: const <LyricRuby>[LyricRuby('かぜ')],
        ),
        LyricWord(startTime: 2100, duration: 900, text: '月'),
      ],
    );

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 260, 420));
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 260, 420),
      Paint()..color = const Color(0xFF000000),
    );
    final WordRenderer renderer = WordRenderer();
    renderer.setLineState(isActive: true, scale: 1.0, blurActive: false);
    renderer.tick(0.2, 0);
    renderer.paintLine(
      canvas,
      const Offset(10, 30),
      line,
      fsz,
      // 每行只放得下两个字 → 必然换行为 2 个视觉行
      maxWidth: fsz * 2.2,
      viewportWidth: 260,
    );
    final picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(260, 420);
    picture.dispose();
    final ByteData data = (await image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    image.dispose();
    final Uint8List bytes = data.buffer.asUint8List();
    final List<int> gray = List<int>.filled(260 * 420, 0);
    for (int i = 0; i < gray.length; i++) {
      final int o = i * 4;
      gray[i] = (bytes[o] + bytes[o + 1] + bytes[o + 2]) ~/ 3;
    }
    final _Ink ink = _Ink(gray, 260, 420);

    // 两个视觉行 = 两段分离的正文墨迹（阈值取与其它用例一致的 40，
    // 未播放字 alpha 很低，高阈值会数不到）。
    final List<(int, int)> bodyBands = ink.rowBands(threshold: 40);
    expect(
      bodyBands.length,
      greaterThanOrEqualTo(3),
      reason: '换行行带注音时应有 3 段墨迹（第0行正文 + 第1行注音 + 第1行正文），'
          '实际 ${bodyBands.length} 段：$bodyBands；'
          '2 段说明换行行的正文/注音被画回了第 0 行的 y 上（重叠）',
    );

    // 决定性判据：换行行的正文必须落在「第 1 行」的 y 上，而不是第 0 行。
    // 第 1 行正文顶 = boxTop + mainLineHeight + 注音带高，其底沿必然越过
    // boxTop + mainLineHeight + wrapLineHeight。旧实现把第 1 行画回第 0 行，
    // 墨迹底沿只到第 0 行的行底，明显低于该阈值。
    final double mainLineH = fontSize * LyricLayout.lineHeight;
    final double wrapLineH = mainLineH * LyricLayout.wrapLineHeightFactor;
    final int bottomMost = bodyBands.last.$2;
    // 容差 2px：行盒下界是几何值，字形墨迹底沿未必占到行盒底（差 1px 属
    // 正常）；「画回第 0 行」时墨迹底沿只有 ~boxTop+mainLineH+字形高，
    // 远低于该阈值，判据依然决定性。
    expect(
      bottomMost.toDouble(),
      greaterThan(boxTop + mainLineH + wrapLineH - 2),
      reason: '墨迹底沿 $bottomMost 未越过第 1 行的下界 '
          '${(boxTop + mainLineH + wrapLineH).toStringAsFixed(1)}；'
          '说明换行行没有下移一行（被画回第 0 行 = 重叠）',
    );
  });

  test('D5. LineRenderer 多行+注音：首行正文顶只下移一条带（不得双重计带）', () async {
    // 非当前行（LRC / 非活动 KRC 行）走 LineRenderer。它的多行分支内部用
    // `rubyBodyTops` 定位，而 `rubyBodyTops` 已含注音带；若调用点再传
    // `mainOffset`（= 行顶 + 整行 rubyBand），注音带就被算两遍，
    // 清晰字会整体比模糊图**低一条带高** —— 真机表现为「换行时显示为
    // 消失的字偏下重叠」。本用例锁死首行正文顶 = boxTop + 一条带高。
    const double fsz = 40;
    final LyricLine line = LyricLine(
      startTime: 0,
      duration: 3000,
      text: '花鳥風月',
      words: <LyricWord>[
        LyricWord(startTime: 0, duration: 700, text: '花'),
        LyricWord(startTime: 700, duration: 700, text: '鳥'),
        LyricWord(
          startTime: 1400,
          duration: 700,
          text: '風',
          ruby: const <LyricRuby>[LyricRuby('かぜ')],
        ),
        LyricWord(startTime: 2100, duration: 900, text: '月'),
      ],
    );

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 260, 420));
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 260, 420),
      Paint()..color = const Color(0xFF000000),
    );
    final LineRenderer renderer = LineRenderer();
    renderer.setLineState(isActive: false, scale: 1.0, blurActive: false);
    renderer.paintLine(
      canvas,
      const Offset(10, 30),
      line,
      fsz,
      maxWidth: fsz * 2.2,
      viewportWidth: 260,
    );
    final picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(260, 420);
    picture.dispose();
    final ByteData data = (await image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!;
    image.dispose();
    final Uint8List bytes = data.buffer.asUint8List();
    final List<int> gray = List<int>.filled(260 * 420, 0);
    for (int i = 0; i < gray.length; i++) {
      final int o = i * 4;
      gray[i] = (bytes[o] + bytes[o + 1] + bytes[o + 2]) ~/ 3;
    }
    final _Ink ink = _Ink(gray, 260, 420);

    final double band =
        LyricRubyLayout.fontSize(fsz) * LyricRubyLayout.rubyLineHeight;
    final List<(int, int)> bands = ink.rowBands(threshold: 30);
    expect(bands, isNotEmpty);

    // 首行墨迹顶 = boxTop + 字形上留白（本行无注音、不下移带）。阈值取
    // 「单带 + 一行字号余量」：双重计带会把首行再多推一条带（实测
    // ≈ +band ≈ 101），仍能被本阈值拦下；直接拿 2×band 当阈值会在
    // band 收紧（1.3→1.1）后误报（字形上留白 ~1.2em 已超过 band）。
    final int firstBodyTop = bands.first.$1;
    expect(
      firstBodyTop.toDouble(),
      lessThan(boxTop + band + fsz),
      reason: '首行墨迹顶 $firstBodyTop 超过了 boxTop+band+fsz '
          '${(boxTop + band + fsz).toStringAsFixed(1)}；'
          '说明注音带被算了两遍（清晰层比模糊层低一条带高）',
    );
  });
}

/// 一张画布上的墨迹统计（灰度）。
class _Ink {
  _Ink(this.gray, this.width, this.height);

  final List<int> gray;
  final int width;
  final int height;

  int at(int x, int y) => gray[y * width + x];

  /// 逐行是否有墨迹 → 连续带列表（`[top, bottom]`，含端点）。
  List<(int, int)> rowBands({required int threshold}) {
    final List<(int, int)> out = <(int, int)>[];
    int? start;
    for (int y = 0; y < height; y++) {
      bool any = false;
      for (int x = 0; x < width; x++) {
        if (at(x, y) > threshold) {
          any = true;
          break;
        }
      }
      if (any && start == null) {
        start = y;
      } else if (!any && start != null) {
        out.add((start, y - 1));
        start = null;
      }
    }
    if (start != null) out.add((start, height - 1));
    return out;
  }

  /// 指定纵向区间内的墨迹水平范围（`[left, right]`）。
  (int, int) columnExtent({
    required int threshold,
    int fromY = 0,
    int? toY,
  }) {
    final int end = toY ?? height;
    int left = width;
    int right = -1;
    for (int y = fromY.clamp(0, height - 1); y < end.clamp(0, height); y++) {
      for (int x = 0; x < width; x++) {
        if (at(x, y) > threshold) {
          if (x < left) left = x;
          if (x > right) right = x;
        }
      }
    }
    return (left == width ? 0 : left, right);
  }
}
