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

/// 粤语歌端到端：KRC `[language:]` → 逐字罗马字 → 真正渲染成第二条轨。
void main() {
  const double fontSize = 42;
  const int canvasW = 760;
  const int canvasH = 300;
  const double boxTop = 40;

  File? findCanto() {
    final Directory dir = Directory('tmp/probe_lyric/canto');
    if (!dir.existsSync()) return null;
    for (final File f in dir.listSync().whereType<File>()) {
      if (!f.path.endsWith('.txt')) continue;
      if (f.readAsStringSync().contains('任我行')) return f;
    }
    return null;
  }

  test('E2E. 粤语逐字音译能渲染到正文下方（像素证据）', () async {
    final File? f = findCanto();
    if (f == null) {
      markTestSkipped('本机无粤语样本');
      return;
    }
    final List<LyricLine> lines = KrcParser.parse(f.readAsStringSync());
    final LyricLine line = lines.firstWhere(
      (LyricLine l) => l.hasWordPronunciation && l.text.trim().length >= 4,
      orElse: () => lines.first,
    );
    expect(line.hasWordPronunciation, isTrue);

    final double band = LyricRubyLayout.pronunciationBandHeightForLine(
      line,
      fontSize,
    );
    expect(band, greaterThan(0));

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
    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(canvasW, canvasH);
    picture.dispose();

    final ByteData data =
        (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final Uint8List bytes = data.buffer.asUint8List();
    image.dispose();

    // 音译带：正文底 + 间隙起
    final double bodyBottom = boxTop + fontSize * LyricLayout.lineHeight;
    final double gap = LyricRubyLayout.pronunciationBandGap(fontSize);
    final int bandTop = (bodyBottom + gap).floor();
    final int bandBottom = canvasH;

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
    expect(bandInk, greaterThan(0), reason: '正文下方的音译带里应有罗马字墨迹');
  });

  test('行高因粤语音译而变大（同一行剥掉音译恰好少一条带）', () {
    final File? f = findCanto();
    if (f == null) {
      markTestSkipped('本机无粤语样本');
      return;
    }
    final List<LyricLine> lines = KrcParser.parse(f.readAsStringSync());
    final LyricLine line = lines.firstWhere(
      (LyricLine l) => l.hasWordPronunciation,
      orElse: () => lines.first,
    );
    const double fs = 40;
    final double mainH = fs * LyricLayout.lineHeight;
    final LyricLine stripped = line.copyWith(
      words: line.words
          .map((LyricWord w) => LyricWord(
                startTime: w.startTime,
                duration: w.duration,
                text: w.text,
              ))
          .toList(),
    );
    final double hWith =
        LyricLayout.measureLineHeight(line, fs, mainH, 600);
    final double hWithout =
        LyricLayout.measureLineHeight(stripped, fs, mainH, 600);
    final double band =
        LyricRubyLayout.pronunciationBandHeightForLine(line, fs);
    expect(band, greaterThan(0));
    expect(hWith - hWithout, closeTo(band, 0.5));
  });
}
