import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';

/// P2-2：换行带行的前沿不得双重计数（frontBias 历史 bug 回归）。
///
/// 历史 bug：调用方把「当前带行自己的已完成宽度」先累加再传给 painter，
/// 与 painter 内部前沿循环双重计数 → effectiveFront 虚增 → 早早越过行宽
/// 命中 done 分支 → **整条带提前全亮**（真机「罗马音整条亮完时中文才唱到
/// 行中间」）。修复后：前沿只按本行字进度累积，第 0 字完成、第 1 字半程时，
/// 右侧应保持暗态。
void main() {
  test('带行前沿无双重计数：前字完成+当前字半程时右侧保持暗态', () async {
    const double fontSize = 40;
    final painter = RubyBandPainter();

    // 两个字：to（已完成）/ fei（半程）
    final words = <LyricWord>[
      LyricWord(startTime: 0, duration: 500, text: '陀', pronunciation: 'to '),
      LyricWord(startTime: 500, duration: 500, text: '飛', pronunciation: 'fei '),
    ];
    final style = LyricRubyLayout.pronunciationStyle(fontSize);
    final w0 = RubyWidthCache.of('to ', style);
    final w1 = RubyWidthCache.of('fei ', style);
    final total = w0 + w1;

    Future<Uint8List> render(List<double> progress) async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, 800, 60));
      painter.paintPronunciation(
        canvas,
        rowWords: words,
        wordWidths: [w0, w1],
        wordProgress: progress,
        baseX: 0,
        bandTop: 0,
        mainFontSize: fontSize,
        playedColor: const Color.fromRGBO(255, 255, 255, 1.0),
        unplayedColor: const Color.fromRGBO(255, 255, 255, 0.2),
        bandHeight: 30,
        feather: 12,
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(800, 60);
      picture.dispose();
      final bd = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return bd!.buffer.asUint8List();
    }

    int lumAt(Uint8List bytes, int x, int y) {
      final i = (y * 800 + x) * 4;
      return (bytes[i] + bytes[i + 1] + bytes[i + 2]) ~/ 3;
    }

    // 进度 [1.0, 0.5]：前沿应落在第 1 字字形中部（total 的 ~55% 处），
    // 右侧 ~35% 应保持暗态。旧 bug（双重计数）：前沿虚增越过行宽 → 整条全亮。
    final mid = await render([1.0, 0.5]);
    final darkRight = <int>{};
    for (int y = 5; y < 55; y++) {
      for (int x = (total * 0.65).floor(); x < total.floor(); x++) {
        if (lumAt(mid, x, y) < 100) darkRight.add(x);
      }
    }
    expect(
      darkRight,
      isNotEmpty,
      reason: '第 1 字半程时右侧必须仍有暗像素（前沿无双重计数）；'
          '总宽=$total，右侧暗像素列数=${darkRight.length}',
    );

    // 对照：进度 [1.0, 1.0] 时整条全亮（done 分支正常工作）
    final done = await render([1.0, 1.0]);
    int litCount = 0;
    for (int y = 5; y < 55; y++) {
      for (int x = 0; x < total.floor(); x++) {
        if (lumAt(done, x, y) >= 100) litCount++;
      }
    }
    expect(litCount, greaterThan(0), reason: '全部完成时整条必须全亮');
  });
}
