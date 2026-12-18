import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

/// 收藏页歌单封面的「圆角三角 ↔ 中央波形」形变元素（纯自绘，可单测）。
///
/// 两条路径（指向右的圆角三角闭合描边、中央水平正弦线）经路径度量
/// 按路径长度归一化各采样 64 点，逐点 lerp 得中间形态（t=0 三角、t=1 波形）。
/// 接缝选在三角右侧顶点（三角指向右），波形同样从右端起笔，展开读感为
/// 「轮廓向右打开、铺平成中央波动线」，中间帧无跳变/交叉。
/// 重绘由 [phase]（共享 60fps 节拍，仅波形态驱动）与 morph/振幅隐式动画
/// 重建共同驱动，本 painter 不含 Ticker。
///
/// 路径构建与采样拆为公开函数（[buildRoundedTrianglePath] /
/// [buildWavePath] / [sampleMorphPoints]），供测试直接对采样点断言。
class PlaylistCoverMorphPainter extends CustomPainter {
  // 形变元素描边色：白色微透明（用户指定，约 70%）——三角与波形同色
  // 同描边风格，集中一处。遮罩仍走主题 token（见 overlay build）。
  // 等价 Colors.white.withValues(alpha: 0.70) 的 const 写法。
  static const Color morphStroke = Color(0xB3FFFFFF);

  PlaylistCoverMorphPainter({
    required Listenable repaint,
    required this.morphT,
    required this.amplitude,
    required this.phase,
  }) : super(repaint: repaint);

  /// 形变参数：0=圆角三角，1=中央波形。
  final double morphT;

  /// 波形振幅（0→2 ramp），中间帧按此缩放正弦偏移。
  final double amplitude;

  /// 波形相位（0→1 一个波长周期），仅波形态推进。
  final Animation<double> phase;

  // 三角外接半径（指向右的等边三角；圆角后包围盒 ≈19.3×21.3，整体约 20px）
  // 与顶点圆角半径。
  static const double triRadius = 14.0;
  static const double corner = 4.0;
  static const double wavelength = 18.0;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    // 描边圆端帽向两端外探半个线宽，波形两端内缩，可见范围即给定宽度。
    final left = 1.0;
    final right = size.width - 1.0;
    final t = morphT.clamp(0.0, 1.0);

    final points = sampleMorphPoints(
      triangle: buildRoundedTrianglePath(size),
      wave: buildWavePath(
        size,
        left: left,
        right: right,
        cy: cy,
        amplitude: amplitude,
        phase: phase.value,
      ),
      t: t,
    );
    final path = Path();
    for (var i = 0; i < points.length; i++) {
      final p = points[i];
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = morphStroke,
    );
  }

  /// 指向右的圆角三角闭合描边路径：顶点 A=右、B=左上、C=左下，
  /// 每个顶点沿两邻边各内缩圆角半径后以二次贝塞尔过渡。
  /// 路径起点取右侧顶点圆角弧后（接缝点），终点精确回到起点闭合。
  static Path buildRoundedTrianglePath(Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final a = c + const Offset(triRadius, 0);
    final b = c + const Offset(-triRadius / 2, -triRadius * 0.8660254);
    final d = c + const Offset(-triRadius / 2, triRadius * 0.8660254);

    Offset toward(Offset from, Offset to) {
      final v = to - from;
      return from + v * (corner / v.distance);
    }

    return Path()
      ..moveTo(toward(a, b).dx, toward(a, b).dy)
      ..lineTo(toward(b, a).dx, toward(b, a).dy)
      ..quadraticBezierTo(b.dx, b.dy, toward(b, d).dx, toward(b, d).dy)
      ..lineTo(toward(d, b).dx, toward(d, b).dy)
      ..quadraticBezierTo(d.dx, d.dy, toward(d, a).dx, toward(d, a).dy)
      ..lineTo(toward(a, d).dx, toward(a, d).dy)
      ..quadraticBezierTo(a.dx, a.dy, toward(a, b).dx, toward(a, b).dy);
  }

  /// 中央水平正弦波形路径：从右端起笔向左（与三角接缝侧对应）。
  /// 振幅为 0 时退化为中央直线（lerp 的收敛形态）。
  static Path buildWavePath(
    Size size, {
    required double amplitude,
    required double phase,
    double left = 1.0,
    double right = -1.0,
    double cy = -1.0,
  }) {
    if (right < 0) right = size.width - 1.0;
    if (cy < 0) cy = size.height / 2;
    final shift = phase * 2 * math.pi;
    double y(double x) =>
        cy + amplitude * math.sin(x / wavelength * 2 * math.pi - shift);
    final path = Path()..moveTo(right, y(right));
    for (var x = right - 1.5; x > left; x -= 1.5) {
      path.lineTo(x, y(x));
    }
    path.lineTo(left, y(left));
    return path;
  }

  /// 两条路径按各自长度归一化均匀采样 [samples] 点后逐点 lerp（正向采样）。
  ///
  /// 两条路径方向一致的正向遍历：f=0 均为各自起点（三角=右侧顶点接缝、
  /// 波形=右端起笔），f=1 均为各自终点，中间帧读感为「闭合轮廓收拢成线 /
  /// 张开铺平成波形」，不会出现反向牵引折叠。offset = length × f，f=1 端
  /// 以 epsilon 钳到略小于全长（f=0 时 offset=0 天然在界内），规避
  /// [PathMetric.getTangentForOffset] 对全长/越界距离返回 null 的版本差异。
  /// 经 [Path.computeMetrics] 取 [PathMetric]（dart:ui 的 PathMeasure 为
  /// 私有类、getPosTan 未公开）。
  static List<Offset> sampleMorphPoints({
    required Path triangle,
    required Path wave,
    required double t,
    int samples = 64,
  }) {
    final metricA = triangle.computeMetrics().first;
    final metricB = wave.computeMetrics().first;
    final lengthA = metricA.length;
    final lengthB = metricB.length;
    final points = <Offset>[];
    for (var i = 0; i <= samples; i++) {
      final f = i / samples;
      final distScale = f * (1.0 - 1e-6);
      final pa = metricA.getTangentForOffset(lengthA * distScale)!;
      final pb = metricB.getTangentForOffset(lengthB * distScale)!;
      points.add(
        Offset(
          pa.position.dx + (pb.position.dx - pa.position.dx) * t,
          pa.position.dy + (pb.position.dy - pa.position.dy) * t,
        ),
      );
    }
    return points;
  }

  @override
  bool shouldRepaint(covariant PlaylistCoverMorphPainter oldDelegate) {
    // phase 变化走 repaint listenable（不重建 widget），此处只比形态参数。
    return oldDelegate.morphT != morphT || oldDelegate.amplitude != amplitude;
  }
}
