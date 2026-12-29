import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/modules/user/playlist_cover_morph.dart';

/// 与 favorites_page 封面 overlay 的形变元素 SizedBox 一致（42×26）。
const Size _kMorphBox = Size(42, 26);

/// 采样形变点集（t=0 三角、t=1 波形）。
List<Offset> _morphPoints(double t, double amplitude, double phase) {
  return PlaylistCoverMorphPainter.sampleMorphPoints(
    triangle: PlaylistCoverMorphPainter.buildRoundedTrianglePath(_kMorphBox),
    wave: PlaylistCoverMorphPainter.buildWavePath(
      _kMorphBox,
      amplitude: amplitude,
      phase: phase,
    ),
    t: t,
  );
}

/// 采样点包围盒。
Rect _bounds(List<Offset> pts) {
  var minX = pts.first.dx, maxX = pts.first.dx;
  var minY = pts.first.dy, maxY = pts.first.dy;
  for (final p in pts) {
    minX = math.min(minX, p.dx);
    maxX = math.max(maxX, p.dx);
    minY = math.min(minY, p.dy);
    maxY = math.max(maxY, p.dy);
  }
  return Rect.fromLTRB(minX, minY, maxX, maxY);
}

/// 采样点到质心的平均距离（塌缩判据：塌缩时全部点重合 → ≈0）。
double _meanCentroidDistance(List<Offset> pts) {
  final cx = pts.fold(0.0, (s, p) => s + p.dx) / pts.length;
  final cy = pts.fold(0.0, (s, p) => s + p.dy) / pts.length;
  final c = Offset(cx, cy);
  return pts.fold(0.0, (s, p) => s + (p - c).distance) / pts.length;
}

void main() {
  group('PlaylistCoverMorph 形变采样', () {
    const phases = [0.0, 0.25, 0.5, 0.75];

    test('t=0：呈圆角三角包围盒（宽 19±3、高 21±3）且 65 个采样点离散', () {
      for (final phase in phases) {
        final pts = _morphPoints(0.0, 2.0, phase);
        expect(pts.length, 65, reason: 'phase=$phase 采样点数');
        final b = _bounds(pts);
        expect(
          b.width,
          inInclusiveRange(16.0, 22.0),
          reason: 'phase=$phase 三角包围盒宽=${b.width}',
        );
        expect(
          b.height,
          inInclusiveRange(18.0, 24.0),
          reason: 'phase=$phase 三角包围盒高=${b.height}',
        );
        for (var i = 1; i < pts.length; i++) {
          expect(
            (pts[i] - pts[i - 1]).distance,
            greaterThan(0.0),
            reason: 'phase=$phase 采样点 $i 与前一点重合（采样区间塌缩）',
          );
        }
      }
    });

    test('t=1（amplitude=2）：包围盒宽 40±2，所有 |y-cy| ≤ amplitude+1', () {
      for (final phase in phases) {
        final pts = _morphPoints(1.0, 2.0, phase);
        final b = _bounds(pts);
        expect(
          b.width,
          inInclusiveRange(38.0, 42.0),
          reason: 'phase=$phase 波形包围盒宽=${b.width}',
        );
        final cy = _kMorphBox.height / 2;
        for (var i = 0; i < pts.length; i++) {
          expect(
            (pts[i].dy - cy).abs(),
            lessThanOrEqualTo(3.0),
            reason: 'phase=$phase 采样点 $i y=${pts[i].dy}（cy=$cy）',
          );
        }
      }
    });

    test('t=0.5（amplitude=1）中间帧不塌缩：平均质心距离 ≥6px、包围盒宽 ≥18', () {
      // 播放↔暂停 morph 的中间帧；塌缩缺陷下全部采样点聚成一点
      // （平均质心距离≈0、包围盒宽≈0），两条断言必然失败。
      // 宽度阈值说明：闭合轮廓（三角首尾同在右侧接缝）配开放波形（首尾
      // 分居右/左）逐点 lerp 的中间帧 x 范围存在结构上限 ≈22px（f 线性
      // 耦合，换接缝/波形反向起笔只能镜像或更窄），修复后实测 20.8，
      // 阈值取 18（远高于塌缩的≈0，低于结构上限留余量）。
      for (final phase in phases) {
        final pts = _morphPoints(0.5, 1.0, phase);
        final b = _bounds(pts);
        final meanDist = _meanCentroidDistance(pts);
        expect(
          meanDist,
          greaterThanOrEqualTo(6.0),
          reason: 'phase=$phase 平均质心距离=$meanDist（塌缩时应≈0）',
        );
        expect(
          b.width,
          greaterThanOrEqualTo(18.0),
          reason: 'phase=$phase 包围盒宽=${b.width}（塌缩时应≈0）',
        );
      }
    });

    test('f=0/f=1 全长边界不抛异常', () {
      // 旧实现 f=0 时 offset 恰为路径全长，getTangentForOffset 在部分引擎
      // 版本返回 null、被 `!` 强解抛异常；f=1 端以 epsilon 钳制覆盖。
      for (final phase in phases) {
        expect(
          () => _morphPoints(0.0, 2.0, phase),
          returnsNormally,
          reason: 'phase=$phase t=0（f=0 全长边界）',
        );
        expect(
          () => _morphPoints(1.0, 2.0, phase),
          returnsNormally,
          reason: 'phase=$phase t=1（f=1 epsilon 边界）',
        );
        expect(
          () => _morphPoints(0.5, 1.0, phase),
          returnsNormally,
          reason: 'phase=$phase t=0.5',
        );
      }
    });
  });
}
