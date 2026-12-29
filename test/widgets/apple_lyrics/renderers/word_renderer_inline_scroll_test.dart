import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/word_renderer.dart';

void main() {
  ui.Canvas recorderCanvas() => ui.Canvas(ui.PictureRecorder());

  final line = LyricLine(
    startTime: 0,
    duration: 4000,
    text: 'ABCDEFGH',
    words: [
      for (int i = 0; i < 8; i++)
        LyricWord(startTime: i * 500, duration: 500, text: String.fromCharCode(65 + i)),
    ],
  );

  test('240ms smoothstep tween：首帧慢、中段快、末帧慢，15 帧内到位', () {
    final r = WordRenderer()
      ..setLineState(isActive: true, scale: 1.0)
      ..viewportHeight = 600
      ..currentLineAnchorY = 180;
    r.debugSetInlineScrollTargetForTest(-400);
    final positions = <double>[];
    for (int i = 0; i < 20; i++) {
      r.tick(0.016, 3500, isPlaying: true);
      positions.add(r.inlineScrollY);
    }
    final firstStep = positions[0].abs();
    final midStep = (positions[7] - positions[6]).abs();
    final lastActiveStep = (positions[14] - positions[13]).abs();
    expect(firstStep, lessThan(10));                 // 慢起步
    expect(midStep, greaterThan(firstStep * 4));     // 中段快
    expect(lastActiveStep, lessThan(midStep));       // 慢收尾
    expect(positions[14], closeTo(-400, 0.5));       // 240ms 内到位
    expect(positions[19], closeTo(-400, 0.5));       // 之后稳定
    expect(r.isConverged, isTrue);
  });
  // 注：isConverged 还受逐字 alpha/上浮状态影响。若此断言因 alpha 仍在收敛而偶发失败，
  // 把 currentTimeMs 换成该行所有字都已唱完的时刻（如 4500），只锁行内滚动本身的收敛。

  test('动画途中目标变化：只改终点不重置进度（跟随逐字推进）', () {
    final r = WordRenderer()
      ..setLineState(isActive: true, scale: 1.0)
      ..viewportHeight = 600
      ..currentLineAnchorY = 180;
    r.debugSetInlineScrollTargetForTest(-400);
    for (int i = 0; i < 5; i++) {
      r.tick(0.016, 3500, isPlaying: true);
    }
    final before = r.inlineScrollY;
    r.debugSetInlineScrollTargetForTest(-500); // 目标继续下移
    r.tick(0.016, 3500, isPlaying: true);
    // 仍在原 tween 时间线上（第 6 帧），不是重新从 0 起步
    expect(r.inlineScrollY, lessThan(before));
    expect(r.inlineScrollY, greaterThan(-500));
  });

  test('目标归零时缓动回 0；paintLine 施加 y 位移；无视口退化', () {
    final r = WordRenderer()
      ..setLineState(isActive: true, scale: 1.0)
      ..viewportHeight = 600
      ..currentLineAnchorY = 180;
    r.debugSetInlineScrollTargetForTest(-300);
    for (int i = 0; i < 16; i++) {
      r.tick(0.016, 3500, isPlaying: true);
    }
    expect(r.inlineScrollY, closeTo(-300, 0.5));
    r.debugSetInlineScrollTargetForTest(0);
    r.tick(0.016, 3500, isPlaying: true);
    expect(r.inlineScrollY, greaterThan(-300));
    expect(r.inlineScrollY, lessThan(0));

    r.paintLine(recorderCanvas(), ui.Offset.zero, line, 24);
    expect(r.debugLastPaintOffsetY, closeTo(r.inlineScrollY, 0.5));

    final noViewport = WordRenderer()..setLineState(isActive: true, scale: 1.0);
    noViewport.paintLine(recorderCanvas(), ui.Offset.zero, line, 24);
    expect(noViewport.debugLastPaintOffsetY, 0);
    expect(noViewport.inlineScrollY, 0);
  });
}
