import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';

import '../../../test_helpers/krc_fixture.dart';

/// KRC 注音从解析到像素和行高的端到端契约。
void main() {
  const fontSize = 44.0;
  const canvasW = 720;
  const canvasH = 360;
  const boxTop = 60.0;

  LyricLine rubyLine() {
    final lines = KrcParser.parse(readKrcFixture('japanese_kana_minimal.krc'));
    final line = lines.firstWhere((line) => line.hasRuby && line.text.trim().isNotEmpty);
    expect(line.hasRuby, isTrue);
    return line;
  }

  test('KRC 注音渲染到正文上方', () async {
    final line = rubyLine();
    final band = LyricRubyLayout.bandHeightForLine(line, fontSize);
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

    var bandInk = 0;
    var totalInk = 0;
    final rubyTop = boxTop +
        LyricRubyLayout.rubyInkShift(
          mainFontSize: fontSize,
          mainLineHeight: fontSize * LyricLayout.lineHeight,
        );
    for (var y = 0; y < canvasH; y++) {
      for (var x = 0; x < canvasW; x++) {
        final i = (y * canvasW + x) * 4;
        final lum = (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
        if (lum < 30) continue;
        totalInk++;
        if (y >= rubyTop.floor() && y < (rubyTop + band).ceil()) bandInk++;
      }
    }
    expect(totalInk, greaterThan(0));
    expect(bandInk, greaterThan(0), reason: '注音带内应有假名墨迹');
  });

  test('行高因 KRC 注音恰好增加一条注音带', () {
    final line = rubyLine();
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

    final withRuby = LyricLayout.measureLineHeight(line, fs, mainH, 600);
    final withoutRuby = LyricLayout.measureLineHeight(stripped, fs, mainH, 600);
    final band = LyricRubyLayout.bandHeightForLine(line, fs);

    expect(band, greaterThan(0));
    expect(withRuby - withoutRuby, closeTo(band, 0.5));
  });
}
