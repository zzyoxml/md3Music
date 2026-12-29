import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/duet_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// P2-1 像素级验证：注音确实画在正文上方、且不影响无注音行的落点。
///
/// 用 WordRenderer（当前行）真实绘制到 Picture 再取像素：
/// - 有注音的行：注音带区域（正文上方 `带高` 范围内）必须有墨迹；
/// - 无注音的行：同一区域必须完全空白（证明注音带只在有注音时出现）；
/// - 正文自身：注音带以下必须有墨迹。
void main() {
  const double fontSize = 40;
  const int canvasW = 520;
  const int canvasH = 260;

  // setShowRuby 会写 SharedPreferences：未装 mock 时会永久挂起。
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  LyricLine rgbLine({required bool withRuby}) => LyricLine(
        startTime: 0,
        duration: 1000,
        text: '花',
        words: <LyricWord>[
          LyricWord(
            startTime: 0,
            duration: 1000,
            text: '花',
            ruby: withRuby
                ? const <LyricRuby>[LyricRuby('はな')]
                : const <LyricRuby>[],
          ),
        ],
      );

  /// 画一行并返回 (整图, 注音带区域墨迹数, 墨迹包围盒)。
  ///
  /// 行盒顶固定为 `offset.dy = 40`。按 LyricKt 的行盒模型，注音带占据
  /// `[40, 40 + band)`，正文本体从 `40 + band` 开始。
  Future<(ui.Image, int, InkBox)> render(bool withRuby) async {
    const double boxTop = 40;
    final LyricLine line = rgbLine(withRuby: withRuby);
    final frameSize = ui.Size(canvasW.toDouble(), canvasH.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Offset.zero & frameSize);
    canvas.drawRect(
      Offset.zero & frameSize,
      Paint()..color = const Color(0xFF000000),
    );

    final WordRenderer renderer = WordRenderer();
    renderer.setLineState(isActive: true, scale: 1.0, blurActive: false);
    renderer.tick(0.2, 0); // 推一下 alpha
    renderer.paintLine(
      canvas,
      const Offset(20, boxTop),
      line,
      fontSize,
      maxWidth: canvasW - 40,
      viewportWidth: canvasW.toDouble(),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(canvasW, canvasH);
    picture.dispose();

    final byteData =
        await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final Uint8List bytes = byteData!.buffer.asUint8List();

    final double band = LyricRubyLayout.bandHeightForLine(line, fontSize);
    // 注音墨迹锚在主行墨迹顶点上方（rubyInkShift 按行盒几何自适应），
    // 故采样区取「行盒顶 → 主行墨迹顶点」之间的整段：注音在此区域内，
    // 无注音时此区域必须完全空白（主行墨迹从 mainInkTop 才开始）。
    final double mainInkTop = boxTop +
        band +
        (fontSize * LyricLayout.lineHeight - fontSize) / 2 *
            LyricRubyLayout.rubyMainPadFactor;
    final int bandTopY = boxTop.floor();
    final int bandBottomY = mainInkTop.ceil().clamp(0, canvasH);

    int bandInk = 0;
    int top = canvasH;
    int bottom = -1;
    int count = 0;
    for (int y = 0; y < canvasH; y++) {
      for (int x = 0; x < canvasW; x++) {
        final int i = (y * canvasW + x) * 4;
        final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum < 40) continue;
        count++;
        if (y < top) top = y;
        if (y > bottom) bottom = y;
        if (y >= bandTopY && y < bandBottomY) bandInk++;
      }
    }
    return (
      image,
      bandInk,
      InkBox(top: top, bottom: bottom, count: count),
    );
  }

  test('P1. 有注音：行盒顶的注音带内确实画出假名', () async {
    final (ui.Image image, int bandInk, InkBox ink) = await render(true);
    image.dispose();
    expect(ink.count, greaterThan(0), reason: '正文与注音都应绘制');
    expect(bandInk, greaterThan(0), reason: '注音带内必须有假名墨迹');
  });

  test('P2. 无注音：行盒顶的同一区域完全空白（零回归）', () async {
    final (ui.Image image, int bandInk, InkBox ink) = await render(false);
    image.dispose();
    expect(ink.count, greaterThan(0), reason: '正文必须照常绘制');
    expect(bandInk, 0, reason: '无注音行不得在行盒顶画出任何东西');
  });

  test('P3. 有注音时正文本体整体下移一条带高', () async {
    final (ui.Image imgWith, _, InkBox inkWith) = await render(true);
    final (ui.Image imgWithout, _, InkBox inkWithout) = await render(false);
    imgWith.dispose();
    imgWithout.dispose();

    // 墨迹最低点：有注音时正文下移 band，故底沿应比无注音时低约 band
    final double band = LyricRubyLayout.bandHeightForLine(
      rgbLine(withRuby: true),
      fontSize,
    );
    expect(band, greaterThan(0));
    expect(inkWith.bottom - inkWithout.bottom, closeTo(band, 4));
  });

  test('P4. 换行行（第二个视觉行）的注音不右偏：落在该行首字正上方', () async {
    // 构造一个必须换行到第二行的行：可用宽只够每行两个字。
    // 第二行的首字带注音，若落点误用整行累计值，注音会整体右偏一整行宽度。
    const double fsz = 40;
    final LyricLine line = LyricLine(
      startTime: 0,
      duration: 2000,
      text: '花鳥',
      words: <LyricWord>[
        LyricWord(startTime: 0, duration: 1000, text: '花'),
        LyricWord(
          startTime: 1000,
          duration: 1000,
          text: '鳥',
          ruby: const <LyricRuby>[LyricRuby('とり')],
        ),
      ],
    );

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 200, 300));
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 200, 300),
      Paint()..color = const Color(0xFF000000),
    );
    final WordRenderer renderer = WordRenderer();
    renderer.setLineState(isActive: true, scale: 1.0, blurActive: false);
    renderer.tick(0.2, 0);
    renderer.paintLine(
      canvas,
      const Offset(10, 40),
      line,
      fsz,
      // 每行只放得下一个字 → 必然换行
      maxWidth: fsz * 1.2,
      viewportWidth: 200,
    );
    final picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(200, 300);
    picture.dispose();

    final byteData =
        await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final Uint8List bytes = byteData!.buffer.asUint8List();
    image.dispose();

    final double band = LyricRubyLayout.fontSize(fsz) *
        LyricRubyLayout.rubyLineHeight;
    // 找出所有墨迹行，取最右墨迹：每行只放一个字（宽 ≈ fsz）、起始 x = 10，
    // 故右沿应在 10 + fsz + 注音溢出内。若落点误用整行累计值，第二个
    // 视觉行的注音会右偏整整一个字的宽度，右沿将明显超过本上限。
    int rightMost = -1;
    for (int y = 0; y < 300; y++) {
      for (int x = 0; x < 200; x++) {
        final int i = (y * 200 + x) * 4;
        final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum < 40) continue;
        if (x > rightMost) rightMost = x;
      }
    }
    expect(rightMost, lessThan(10 + fsz + fsz / 2 + 12));
    expect(band, greaterThan(0));
  });

  test('P5. 关闭注音开关：注音带区域完全空白（不画假名）', () async {
    await LyricPreferences.instance.setShowRuby(false);
    addTearDown(() => LyricPreferences.instance.setShowRuby(true));

    final (ui.Image image, int bandInk, InkBox ink) = await render(true);
    image.dispose();
    expect(ink.count, greaterThan(0), reason: '正文必须照常绘制');
    expect(bandInk, 0, reason: '关闭注音后行盒顶不得有任何假名墨迹');
  });

  test('P6. 关闭注音开关：正文本体上移一条带高（行距收紧）', () async {
    final (ui.Image onImg, _, InkBox inkOn) = await render(true);
    onImg.dispose();
    await LyricPreferences.instance.setShowRuby(false);
    addTearDown(() => LyricPreferences.instance.setShowRuby(true));
    final (ui.Image offImg, _, InkBox inkOff) = await render(true);
    offImg.dispose();

    // 关闭后注音带不再把正文下推，墨迹底沿应上移一条带高。
    final double band = LyricRubyLayout.fontSize(fontSize) *
        LyricRubyLayout.rubyLineHeight;
    expect(band, greaterThan(0));
    expect(inkOn.bottom - inkOff.bottom, closeTo(band, 4));
  });
}

/// 墨迹包围盒。
class InkBox {
  const InkBox({
    required this.top,
    required this.bottom,
    required this.count,
  });

  final int top;
  final int bottom;
  final int count;

  @override
  String toString() => 'InkBox(top: $top, bottom: $bottom, count: $count)';
}
