import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';

import '../../../test_helpers/krc_fixture.dart';

/// 粤语逐字音译从解析到第二条像素轨道和行高的端到端契约。
void main() {
  const fontSize = 42.0;
  const canvasW = 760;
  const canvasH = 300;
  const boxTop = 40.0;

  LyricLine cantoLine() {
    final lines = KrcParser.parse(readKrcFixture('canto_pronunciation_minimal.krc'));
    final line = lines.firstWhere(
      (line) => line.hasWordPronunciation && line.text.trim().length >= 4,
    );
    expect(line.hasWordPronunciation, isTrue);
    return line;
  }

  test('粤语逐字音译渲染到正文下方', () async {
    final line = cantoLine();
    final band = LyricRubyLayout.pronunciationBandHeightForLine(line, fontSize);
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
    final renderer = WordRenderer();
    renderer.setLineState(isActive: true, scale: 1.0, blurActive: false);
    renderer.prepareFor(line, fontSize);
    renderer.tick(0.2, line.startTime);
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
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    final bytes = data.buffer.asUint8List();
    image.dispose();
    renderer.dispose();

    final bodyBottom = boxTop + fontSize * LyricLayout.lineHeight;
    final bandTop = (bodyBottom + LyricRubyLayout.pronunciationBandGap(fontSize)).floor();
    var bandInk = 0;
    var totalInk = 0;
    for (var y = 0; y < canvasH; y++) {
      for (var x = 0; x < canvasW; x++) {
        final i = (y * canvasW + x) * 4;
        final lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum < 30) continue;
        totalInk++;
        if (y >= bandTop) bandInk++;
      }
    }
    expect(totalInk, greaterThan(0));
    expect(bandInk, greaterThan(0), reason: '正文下方的音译带里应有罗马字墨迹');
  });

  test('行高因粤语音译恰好增加一条音译带', () {
    final line = cantoLine();
    const fs = 40.0;
    final mainH = fs * LyricLayout.lineHeight;
    final stripped = line.copyWith(
      words: line.words
          .map(
            (word) => LyricWord(
              startTime: word.startTime,
              duration: word.duration,
              text: word.text,
            ),
          )
          .toList(),
    );

    final withPronunciation = LyricLayout.measureLineHeight(line, fs, mainH, 600);
    final withoutPronunciation = LyricLayout.measureLineHeight(stripped, fs, mainH, 600);
    final band = LyricRubyLayout.pronunciationBandHeightForLine(line, fs);

    expect(band, greaterThan(0));
    expect(withPronunciation - withoutPronunciation, closeTo(band, 0.5));
  });
}
