import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/utils/lyric_wrap_plan.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/line_renderer.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// P2-2 像素级验证：逐字音译真的画在正文下方，且逐字进度驱动第二条扫光。
void main() {
  const double fontSize = 40;
  const int canvasW = 640;
  const int canvasH = 300;
  const double boxTop = 40;

  LyricLine line({required bool withPronunciation}) => LyricLine(
        startTime: 0,
        duration: 2000,
        text: '花鳥',
        words: <LyricWord>[
          LyricWord(
            startTime: 0,
            duration: 1000,
            text: '花',
            pronunciation: withPronunciation ? 'hana' : '',
          ),
          LyricWord(
            startTime: 1000,
            duration: 1000,
            text: '鳥',
            pronunciation: withPronunciation ? 'tori' : '',
          ),
        ],
      );

  /// 音译带落点基准：**正文基线 + 降部余量**
  /// （`LyricRubyLayout.pronunciationTopOffset`）。带从这里起画、落在行盒自带的
  /// 空白里——不是从行盒底起画（2026-12-14「间奏点偏下、行距偏大」修复后口径）。
  double bandAnchor(double boxTopY) =>
      boxTopY +
      LyricRubyLayout.pronunciationTopOffset(
        fontSize,
        fontSize * LyricLayout.lineHeight,
      );

  /// 渲染并返回 (图, 墨迹包围盒, 音译带区域内墨迹数)。
  ///
  /// 音译带区间（与渲染器同口径）：
  ///   带基准 = 正文基线 + 降部余量；带起点 = 基准；带高 = pronunciationBandHeight
  Future<(ui.Image, _Box, int)> render({
    required bool withPronunciation,
  }) async {
    final LyricLine l = line(withPronunciation: withPronunciation);
    final frame = ui.Size(canvasW.toDouble(), canvasH.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Offset.zero & frame);
    canvas.drawRect(
      Offset.zero & frame,
      Paint()..color = const Color(0xFF000000),
    );
    final WordRenderer r = WordRenderer();
    r.setLineState(isActive: true, scale: 1.0, blurActive: false);
    r.tick(0.3, 0);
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

    final double anchorY = bandAnchor(boxTop);
    final double bandHeight =
        LyricRubyLayout.pronunciationBandHeightForLine(l, fontSize);
    final int bandTopY = (anchorY).floor().clamp(0, canvasH);
    final int bandBottomY =
        (anchorY + bandHeight).ceil().clamp(0, canvasH);

    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final Uint8List bytes = data!.buffer.asUint8List();
    int top = canvasH;
    int bottom = -1;
    int count = 0;
    int bandInk = 0;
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
    return (image, _Box(top: top, bottom: bottom, count: count), bandInk);
  }

  test('S1. 有逐字音译：音译带区域内确实有墨迹', () async {
    final (ui.Image image, _Box box, int bandInk) =
        await render(withPronunciation: true);
    image.dispose();

    final double bandHeight = LyricRubyLayout.pronunciationBandHeightForLine(
      line(withPronunciation: true),
      fontSize,
    );
    expect(bandHeight, greaterThan(0));
    expect(box.count, greaterThan(0), reason: '正文应正常绘制');
    expect(bandInk, greaterThan(0), reason: '正文下方的音译带里应有罗马字墨迹');
  });

  test('S2. 无逐字音译：同一区域完全空白（零回归）', () async {
    final (ui.Image image, _Box box, int bandInk) =
        await render(withPronunciation: false);
    image.dispose();
    expect(box.count, greaterThan(0), reason: '正文应正常绘制');
    expect(bandInk, 0, reason: '无逐字音译时正文下方不得画出任何东西');
  });

  test('S3. 行高预留包含音译带（measureLineHeight 必须变大）', () async {
    final LyricLine withPron = line(withPronunciation: true);
    final LyricLine withoutPron = line(withPronunciation: false);
    const double mainLineHeight = fontSize;
    final double hWith = LyricLayout.measureLineHeight(
      withPron,
      fontSize,
      mainLineHeight,
      600,
    );
    final double hWithout = LyricLayout.measureLineHeight(
      withoutPron,
      fontSize,
      mainLineHeight,
      600,
    );
    final double pronBand =
        LyricRubyLayout.pronunciationBandHeightForLine(withPron, fontSize);
    expect(pronBand, greaterThan(0));
    expect(hWith - hWithout, closeTo(pronBand, 0.5));
  });

  test('S4. 进度归零（隐藏位）：音译带区域零墨迹', () async {
    SharedPreferences.setMockInitialValues({});
    await LyricPreferences.instance.load();
    addTearDown(() {
      SharedPreferences.setMockInitialValues({});
      LyricPreferences.instance.reset();
    });

    final LyricLine l = line(withPronunciation: true);
    final frame = ui.Size(canvasW.toDouble(), canvasH.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Offset.zero & frame);
    canvas.drawRect(Offset.zero & frame, Paint()..color = const Color(0xFF000000));
    // 渲染器只认展开进度（**不读 showTranslation 短路**——关闭开关时由
    // 视图把进度动画置 0，带随淡出消失；渲染器自身在进度 0 时不画带）
    final WordRenderer r = WordRenderer();
    r.setLineState(isActive: true, scale: 1.0, blurActive: false);
    r.pronProgress = 0;
    r.tick(0.3, 0);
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

    final double anchorY = bandAnchor(boxTop);
    final double bandHeight =
        LyricRubyLayout.pronunciationBandHeightForLine(l, fontSize);
    final int bandTopY = (anchorY).floor().clamp(0, canvasH);
    final int bandBottomY =
        (anchorY + bandHeight).ceil().clamp(0, canvasH);

    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final bytes = data!.buffer.asUint8List();
    int bandInk = 0;
    for (int y = 0; y < canvasH; y++) {
      for (int x = 0; x < canvasW; x++) {
        final int i = (y * canvasW + x) * 4;
        final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum < 40) continue;
        if (y >= bandTopY && y < bandBottomY) bandInk++;
      }
    }
    image.dispose();
    expect(bandInk, 0, reason: '进度 0（隐藏位）时正文下方不得画逐字罗马音');
  });

  test('S5. 重新开启总开关：音译带恢复墨迹', () async {
    await LyricPreferences.instance.setShowTranslation(true);

    final (ui.Image image, _Box box, int bandInk) =
        await render(withPronunciation: true);
    image.dispose();
    expect(box.count, greaterThan(0), reason: '正文应正常绘制');
    expect(bandInk, greaterThan(0), reason: '重新开启后音译带应恢复罗马字墨迹');
  });

  test('S6. 罗马音过长自动换行：堆叠带行有墨迹且不越右缘', () async {
    SharedPreferences.setMockInitialValues({});
    await LyricPreferences.instance.load();
    addTearDown(() {
      SharedPreferences.setMockInitialValues({});
      LyricPreferences.instance.reset();
    });

    // 8 个长读音（每词 20+ 字符）：600px 可用宽度下每带行放不下全部，
    // 必须断成多条带行向下堆叠
    final LyricLine longLine = LyricLine(
      startTime: 0,
      duration: 8000,
      text: '字字字字字字字字',
      words: List<LyricWord>.generate(
        8,
        (int i) => LyricWord(
          startTime: i * 1000,
          duration: 1000,
          text: '字',
          pronunciation: 'romaji${'a' * 20} ',
        ),
      ),
    );
    final frame = ui.Size(canvasW.toDouble(), canvasH.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Offset.zero & frame);
    canvas.drawRect(Offset.zero & frame, Paint()..color = const Color(0xFF000000));
    final WordRenderer r = WordRenderer();
    r.setLineState(isActive: true, scale: 1.0, blurActive: false);
    r.tick(0.3, 0);
    r.paintLine(
      canvas,
      const Offset(20, boxTop),
      longLine,
      fontSize,
      maxWidth: canvasW - 40,
      viewportWidth: canvasW.toDouble(),
    );
    final picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(canvasW, canvasH);
    picture.dispose();

    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final bytes = data!.buffer.asUint8List();

    final double bandHeight =
        LyricRubyLayout.pronunciationBandHeight(fontSize, hasPronunciation: true);
    final double anchorY = bandAnchor(boxTop);
    // 换行后的全部带行区域（词级贪心断行，行数 >= 2）
    final int bandTop = (anchorY).floor();
    final List<List<LyricWord>> bandLines = LyricRubyLayout.wrapPronunciationWords(
      rowWords: longLine.words,
      mainFontSize: fontSize,
      availableWidth: canvasW - 40,
    );
    expect(bandLines.length, greaterThan(1), reason: '长读音必须断成多条带行');
    final int stackedBottom = (anchorY + bandLines.length * bandHeight).ceil();

    int stackedInk = 0;
    int rightOverflow = 0;
    for (int y = 0; y < canvasH; y++) {
      for (int x = 0; x < canvasW; x++) {
        final int i = (y * canvasW + x) * 4;
        final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum < 40) continue;
        if (y >= bandTop && y < stackedBottom) stackedInk++;
        // 右缘余量 = 左边距（startX = fontSize），带行内容不得越过
        if (x >= canvasW - fontSize) rightOverflow++;
      }
    }
    image.dispose();
    expect(stackedInk, greaterThan(0), reason: '堆叠的带行里应有罗马字墨迹');
    expect(rightOverflow, 0, reason: '换行后音译带不得超出屏幕右缘');
  });

  test('S7. 退场行音译带随进度淡出（切行不再直接消失）', () async {
    SharedPreferences.setMockInitialValues({});
    await LyricPreferences.instance.load();
    addTearDown(() {
      SharedPreferences.setMockInitialValues({});
      LyricPreferences.instance.reset();
    });

    final LyricLine pronLine = line(withPronunciation: true);
    final frame = ui.Size(canvasW.toDouble(), canvasH.toDouble());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Offset.zero & frame);
    canvas.drawRect(Offset.zero & frame, Paint()..color = const Color(0xFF000000));
    // LineRenderer（退场行路径）：pronProgress=0.5 时带必须仍在画（淡出中），
    // 而不是直接消失
    final LineRenderer r = LineRenderer();
    r.setLineState(isActive: false, scale: 0.85, blurActive: false);
    r.pronProgress = 0.5;
    r.paintLine(
      canvas,
      const Offset(20, boxTop),
      pronLine,
      fontSize,
      maxWidth: canvasW - 40,
      viewportWidth: canvasW.toDouble(),
    );
    final picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(canvasW, canvasH);
    picture.dispose();

    final double anchorY = bandAnchor(boxTop);
    final double bandHeight =
        LyricRubyLayout.pronunciationBandHeightForLine(pronLine, fontSize);
    final int bandTopY = (anchorY).floor();
    final int bandBottomY =
        (anchorY + bandHeight * 0.5).ceil().clamp(0, canvasH);

    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final bytes = data!.buffer.asUint8List();
    int bandInk = 0;
    for (int y = 0; y < canvasH; y++) {
      for (int x = 0; x < canvasW; x++) {
        final int i = (y * canvasW + x) * 4;
        final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum < 40) continue;
        if (y >= bandTopY && y < bandBottomY) bandInk++;
      }
    }
    image.dispose();
    expect(bandInk, greaterThan(0), reason: '退场行淡出中的音译带应有墨迹（不得直接消失）');
  });

  test('S8. 退场行音译带不被主行 blurFade 吞掉（pronClearFade 驱动）', () async {
    SharedPreferences.setMockInitialValues({});
    await LyricPreferences.instance.load();
    addTearDown(() {
      SharedPreferences.setMockInitialValues({});
      LyricPreferences.instance.reset();
    });

    /// 用 LineRenderer 渲染退场行，返回音译带区域墨迹数。
    /// [blurFade] 为 1（主行已被模糊层完全覆盖），[clearFade] 为清晰层系数。
    Future<int> renderExitBand({
      required double blurFade,
      required double clearFade,
      required double pronProgress,
    }) async {
      final LyricLine l = line(withPronunciation: true);
      final frame = ui.Size(canvasW.toDouble(), canvasH.toDouble());
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, Offset.zero & frame);
      canvas.drawRect(
        Offset.zero & frame,
        Paint()..color = const Color(0xFF000000),
      );
      final LineRenderer r = LineRenderer();
      // 退场行：非当前行 + 高斯模糊全开，主行 alpha 随 blurFade→1 归零。
      r.setLineState(
        isActive: false,
        scale: 0.85,
        blurFade: blurFade,
        blurActive: true,
      );
      // 让主行 alpha 收敛到目标（blurFade=1 → ≈0），隔离音译带自身的墨迹。
      r.tick(1.0);
      r.pronProgress = pronProgress;
      r.pronClearFade = clearFade;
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

      final double anchorY = bandAnchor(boxTop);
      final double bandHeight =
          LyricRubyLayout.pronunciationBandHeightForLine(l, fontSize);
      final int bandTopY = (anchorY).floor().clamp(0, canvasH);
      final int bandBottomY =
          (anchorY + bandHeight).ceil().clamp(0, canvasH);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final Uint8List bytes = data!.buffer.asUint8List();
      int bandInk = 0;
      for (int y = 0; y < canvasH; y++) {
        for (int x = 0; x < canvasW; x++) {
          final int i = (y * canvasW + x) * 4;
          final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
          if (lum < 40) continue;
          if (y >= bandTopY && y < bandBottomY) bandInk++;
        }
      }
      image.dispose();
      return bandInk;
    }

    // 模糊层已完全覆盖主行（blurFade≈1），带仍在收起中：painter 注入
    // pronClearFade=1，带必须由 pronProgress 独占驱动、仍有墨迹（可见收起）。
    final int exitingInk = await renderExitBand(
      blurFade: 1.0,
      clearFade: 1.0,
      pronProgress: 0.5,
    );
    expect(exitingInk, greaterThan(0),
        reason: '退场收起中（blurFade=1、pronClearFade=1）音译带应仍可见，不得被主行模糊吞掉');
    // 收起完成（进度归零）：无墨迹。
    final int settledInk = await renderExitBand(
      blurFade: 1.0,
      clearFade: 1.0,
      pronProgress: 0.0,
    );
    expect(settledInk, 0, reason: '收起完成后音译带应完全消失');
    // 稳态非当前行（非退场）：clearFade=0 时带 alpha 归零。用「同参数下
    // clearFade=0 vs 1」的相对差验证，避免正文下缘字形伸入取样带造成假阳性。
    final int coveredInk = await renderExitBand(
      blurFade: 1.0,
      clearFade: 0.0,
      pronProgress: 1.0,
    );
    final int visibleInk = await renderExitBand(
      blurFade: 1.0,
      clearFade: 1.0,
      pronProgress: 1.0,
    );
    expect(visibleInk, greaterThan(coveredInk),
        reason: 'pronClearFade=1 时音译带应比 =0 时更亮（模糊层覆盖语义）');
  });

  test('S9. 换行行：当前行与退场行的续行正文位置一致（行距不跳变）', () async {
    SharedPreferences.setMockInitialValues({});
    await LyricPreferences.instance.load();
    addTearDown(() {
      SharedPreferences.setMockInitialValues({});
      LyricPreferences.instance.reset();
    });

    const double maxW = 300; // 强制主歌词断成两个视觉行
    final LyricLine longLine = LyricLine(
      startTime: 0,
      duration: 8000,
      text: '第一行字字字字第二行字字字字',
      words: List<LyricWord>.generate(
        12,
        (int i) => LyricWord(
          startTime: i * 600,
          duration: 600,
          text: '字',
          pronunciation: 'romaji${'a' * 12} ',
        ),
      ),
    );
    final plan = LyricWrapPlanner.forLine(
      longLine,
      LyricLayout.mainStyle(fontSize),
      maxW,
      balanced: false,
    );
    expect(plan.rowCount, greaterThan(1), reason: '必须真的换行');

    /// 渲染换行行，返回所有墨迹像素的 y 行号集合。
    Future<Set<int>> inkRows({
      required bool wordRenderer,
      required double pronProgress,
    }) async {
      final frame = ui.Size(canvasW.toDouble(), 700);
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, Offset.zero & frame);
      canvas.drawRect(Offset.zero & frame, Paint()..color = const Color(0xFF000000));
      if (wordRenderer) {
        final WordRenderer r = WordRenderer()
          ..setLineState(isActive: true, scale: 1.0, blurActive: false)
          ..pronProgress = pronProgress;
        r.tick(0.3, 0);
        r.paintLine(
          canvas,
          const Offset(20, boxTop),
          longLine,
          fontSize,
          maxWidth: maxW,
          viewportWidth: canvasW.toDouble(),
          wrapPlan: plan,
        );
      } else {
        final LineRenderer r = LineRenderer()
          ..setLineState(isActive: false, scale: 0.85, blurActive: false)
          ..pronProgress = pronProgress;
        r.pronClearFade = 1.0;
        r.paintLine(
          canvas,
          const Offset(20, boxTop),
          longLine,
          fontSize,
          maxWidth: maxW,
          viewportWidth: canvasW.toDouble(),
          wrapPlan: plan,
        );
      }
      final picture = recorder.endRecording();
      final ui.Image image = await picture.toImage(canvasW, 700);
      picture.dispose();
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final Uint8List bytes = data!.buffer.asUint8List();
      final Set<int> rows = <int>{};
      for (int y = 0; y < 700; y++) {
        for (int x = 0; x < canvasW; x++) {
          final int i = (y * canvasW + x) * 4;
          final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
          if (lum >= 40) { rows.add(y); break; }
        }
      }
      image.dispose();
      return rows;
    }

    // 切行瞬间（两者 pronProgress 都是 1）：当前行 WordRenderer 与退场行
    // LineRenderer 的续行正文 + 音译带墨迹必须落在同一批 y 行上，否则切行
    // 时续行会跳位（真机「换行行行内间距异常」）。
    final Set<int> wordRows = await inkRows(wordRenderer: true, pronProgress: 1.0);
    final Set<int> lineRows = await inkRows(wordRenderer: false, pronProgress: 1.0);
    expect(lineRows.difference(wordRows).length, lessThanOrEqualTo(2),
        reason: '退场行不应有超出当前行的墨迹行（续行位置须一致）');
    expect(wordRows.difference(lineRows).length, lessThanOrEqualTo(2),
        reason: '当前行不应有超出退场行的墨迹行（续行位置须一致）');
  });
}

class _Box {
  const _Box({required this.top, required this.bottom, required this.count});
  final int top;
  final int bottom;
  final int count;

  @override
  String toString() => '_Box(top: $top, bottom: $bottom, count: $count)';
}
