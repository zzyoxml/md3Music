import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';

/// 端到端：真实 KRC 的 `[kana:]` → 解析出逐字注音 → 真正画进画面。
///
/// 这是「数据源打通」的最终验证：之前 P2-1 只能在 TTML 上生效，
/// 现在在线 KRC（日语歌）也能出注音。
void main() {
  const double fontSize = 44;
  const int canvasW = 720;
  const int canvasH = 360;
  const double boxTop = 60;

  String? readSample() {
    final File f = File('tmp/probe_lyric/samples/krc_lang_382052084.txt');
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  test('E2E. 真实 KRC 注音能渲染到正文上方（像素证据）', () async {
    final String? raw = readSample();
    if (raw == null) {
      markTestSkipped('本机无真实 KRC 样本');
      return;
    }
    final List<LyricLine> lines = KrcParser.parse(raw);
    // 找一行既有注音、又不是空占位的
    final LyricLine line = lines.firstWhere(
      (LyricLine l) => l.hasRuby && l.text.trim().isNotEmpty,
      orElse: () => lines.first,
    );
    expect(line.hasRuby, isTrue);

    final double band = LyricRubyLayout.bandHeightForLine(line, fontSize);
    expect(band, greaterThan(0));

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
    r.prepareFor(line, fontSize);
    r.tick(0.2, line.startTime);
    r.paintLine(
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

    final ByteData data =
        (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final Uint8List bytes = data.buffer.asUint8List();
    image.dispose();

    // 注音带 = 行盒顶起的 [boxTop, boxTop + band)
    final int bandTop = boxTop.floor();
    final int bandBottom = (boxTop + band).ceil();
    int bandInk = 0;
    int totalInk = 0;
    for (int y = 0; y < canvasH; y++) {
      for (int x = 0; x < canvasW; x++) {
        final int i = (y * canvasW + x) * 4;
        final int lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum < 30) continue;
        totalInk++;
        if (y >= bandTop && y < bandBottom) bandInk++;
      }
    }
    expect(totalInk, greaterThan(0), reason: '整行应有墨迹');
    expect(bandInk, greaterThan(0), reason: '注音带内应有假名墨迹');
  });

  test('行高因 KRC 注音而变大（同一行去掉注音后恰好少一条带）', () {
    final String? raw = readSample();
    if (raw == null) {
      markTestSkipped('本机无真实 KRC 样本');
      return;
    }
    final List<LyricLine> lines = KrcParser.parse(raw);
    final List<LyricLine> rubyLines =
        lines.where((LyricLine l) => l.hasRuby).toList();
    if (rubyLines.isEmpty) {
      markTestSkipped('样本里没有带注音的行');
      return;
    }
    const double fs = 40;
    final double mainH = fs * LyricLayout.lineHeight;
    final LyricLine rubyLine = rubyLines.first;

    // 对照：把同一行的注音剥掉（文本与时间完全不变）再测一次，
    // 这样视觉行数、换行断点全部一致，差值只可能来自注音带。
    final LyricLine stripped = rubyLine.copyWith(
      words: rubyLine.words
          .map((LyricWord w) => LyricWord(
                startTime: w.startTime,
                duration: w.duration,
                text: w.text,
              ))
          .toList(),
    );

    final double hRuby =
        LyricLayout.measureLineHeight(rubyLine, fs, mainH, 600);
    final double hPlain =
        LyricLayout.measureLineHeight(stripped, fs, mainH, 600);
    final double band = LyricRubyLayout.bandHeightForLine(rubyLine, fs);
    expect(band, greaterThan(0));
    expect(hRuby - hPlain, closeTo(band, 0.5));
  });
}
