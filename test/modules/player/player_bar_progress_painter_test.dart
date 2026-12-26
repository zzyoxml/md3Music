import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/modules/player/player_bar_progress_painter.dart';

/// 直线进度逐项复刻 `M3ELinearProgressIndicator(minHeight: 2)`。
void main() {
  test('分段：圆端帽不出盒子，已播放段与轨道之间留 4dp', () {
    final s = resolveBarProgressLine(width: 200, progress: 0.5);
    expect(s.start, 1);
    expect(s.activeEnd, 100);
    expect(s.trackStart, 106);
    expect(s.trackEnd, 199);
  });

  test('刚开始播放时间隙同比缩短，接近播完时没有轨道', () {
    final tiny = resolveBarProgressLine(width: 200, progress: 0.01);
    expect(tiny.activeEnd, 2);
    expect(tiny.trackStart, 4);
    final zero = resolveBarProgressLine(width: 200, progress: 0);
    expect(zero.activeEnd, zero.start);
    expect(zero.trackStart, 1);
    final near = resolveBarProgressLine(width: 200, progress: 0.99);
    expect(near.trackStart, near.trackEnd);
  });

  test('stop 点直径不超过描边宽，逼近末端时并入已播放段', () {
    ({double dotSize, double centerX}) stop(double p) => resolveStopIndicator(
      size: const Size(200, 2),
      progress: p,
      strokeWidth: 2,
      stopSize: kPlayerBarProgressLineStopSize,
    );
    expect(stop(0.5).dotSize, 2);
    expect(stop(0.5).centerX, 199);
    expect(stop(0.995).dotSize, 0);
  });

  test('只有外观参数变化才重绘', () {
    PlayerBarProgressPainter at({double p = 0.5, double stroke = 2}) =>
        PlayerBarProgressPainter(
          progress: p,
          trackColor: Colors.grey,
          activeColor: Colors.blue,
          stroke: stroke,
        );
    expect(at().shouldRepaint(at()), isFalse);
    expect(at().shouldRepaint(at(p: 0.6)), isTrue);
    expect(at().shouldRepaint(at(stroke: 4)), isTrue);
  });
}
