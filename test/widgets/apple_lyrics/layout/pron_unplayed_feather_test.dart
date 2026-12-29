import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';

/// P2-2：未开唱的音译带行不得出现「常亮羽化段」（换行续行伪影回归）。
///
/// 历史 bug：带行进度全 0 时前沿恰好落在带首（front == rect.left），
/// sweepRampFor 判「过渡带可见」→ 左端 feather/2 宽被画成「已播亮色 →
/// 未播暗色」的羽化段；换行后的续行长期未开唱，这一段一直亮着
/// （真机「换行后罗马音开头一直亮一小截」）。修复：未播即按未播色
/// 均匀直绘（与主歌词「前沿未到 → 退化均匀色」同口径）。
void main() {
  const double fontSize = 40;
  const double feather = 12;
  const int canvasW = 400;
  const int canvasH = 80;

  final words = <LyricWord>[
    LyricWord(startTime: 0, duration: 500, text: '花', pronunciation: 'hana '),
    LyricWord(startTime: 500, duration: 500, text: '鳥', pronunciation: 'tori '),
  ];

  /// 黑底渲染一条带，返回像素数据。白=已播、灰(80)=未播，强对比便于探测。
  Future<Uint8List> render(List<double> progress) async {
    final painter = RubyBandPainter();
    final style = LyricRubyLayout.pronunciationStyle(fontSize);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 400, 80));
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 400, 80),
      Paint()..color = const Color(0xFF000000),
    );
    painter.paintPronunciation(
      canvas,
      rowWords: words,
      wordWidths: words.map((w) => RubyWidthCache.of(w.pronunciation, style)).toList(),
      wordProgress: progress,
      baseX: 0,
      bandTop: 10,
      mainFontSize: fontSize,
      playedColor: const Color.fromRGBO(255, 255, 255, 1.0),
      unplayedColor: const Color.fromRGBO(80, 80, 80, 1.0),
      bandHeight: 40,
      feather: feather,
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(canvasW, canvasH);
    picture.dispose();
    final bd = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return bd!.buffer.asUint8List();
  }

  int lumAt(Uint8List bytes, int x, int y) {
    final i = (y * canvasW + x) * 4;
    return (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
  }

  /// 带左端 feather/2 + 2px 区域内的最大亮度（伪影探测器）。
  int maxLumLeftEdge(Uint8List bytes) {
    int maxLum = 0;
    for (int y = 10; y < 50; y++) {
      for (int x = 0; x < (feather / 2 + 2).ceil(); x++) {
        final lum = lumAt(bytes, x, y);
        if (lum > maxLum) maxLum = lum;
      }
    }
    return maxLum;
  }

  test('进度全 0：左端不得有亮于未播色的羽化像素', () async {
    final bytes = await render(const <double>[0.0, 0.0]);
    final maxLum = maxLumLeftEdge(bytes);
    // 未播灰 80，白 255。羽化伪影像素会落在 (80, 255] 区间；
    // 阈值 120 给抗锯齿留余量，同时远小于伪影亮度。
    expect(maxLum, lessThanOrEqualTo(120),
        reason: '未开唱带行左端必须整体为未播色（灰 80），'
            '不得出现常亮羽化段；实测最大亮度=$maxLum');
  });

  test('对照：唱到首字半程时左端应有已播亮像素（探测器有效性）', () async {
    final bytes = await render(const <double>[0.5, 0.0]);
    final maxLum = maxLumLeftEdge(bytes);
    expect(maxLum, greaterThan(120),
        reason: '首字半程时前沿已越过左端，探测器应能检出亮像素；'
            '实测最大亮度=$maxLum');
  });

  test('进度全 1：整条为已播亮色（done 分支不受闸口影响）', () async {
    final bytes = await render(const <double>[1.0, 1.0]);
    final maxLum = maxLumLeftEdge(bytes);
    expect(maxLum, greaterThan(120), reason: '全部唱完时左端应为已播亮色');
  });
}
