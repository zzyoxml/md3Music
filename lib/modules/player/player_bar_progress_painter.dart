import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';


/// 播放条的直线进度（TV 顶栏迷你条）。几何与 `M3ELinearProgressIndicator`
/// 的 determinate 分支一致：贴顶直线、圆端帽、已播放段与轨道之间留间隙、
/// 轨道末端一个 stop 点。
const double kPlayerBarProgressLineStroke = 2.0;
const double kPlayerBarProgressLineGap = 4.0;
const double kPlayerBarProgressLineStopSize = 4.0;

/// 直线进度的分段（沿 x 轴，单位 dp；端点已按圆端帽夹取，不会画出盒子）。
@visibleForTesting
({double start, double activeEnd, double trackStart, double trackEnd})
resolveBarProgressLine({
  required double width,
  required double progress,
  double stroke = kPlayerBarProgressLineStroke,
  double gap = kPlayerBarProgressLineGap,
}) {
  final double cap = stroke <= width ? stroke / 2 : 0.0;
  final double end = math.max(width - cap, cap);
  final double head = progress.clamp(0.0, 1.0) * width;
  // 进度很小时间隙同比缩短（M3E 同式）。
  final double track = head + math.min(head, gap + 2 * cap);
  return (
    start: cap,
    activeEnd: head.clamp(cap, end),
    trackStart: track.clamp(cap, end),
    trackEnd: end,
  );
}

/// M3E 轨道末端 stop 点的解算（`m3e_progress_indicator_utils.dart:30-91` 的移植，
/// 纯函数、便于断言）：返回圆点直径（0 = 不画）与圆心 x。
///
/// 只在直线态使用 —— M3E 的位置按**盒宽**定（右端取 `size.width`），对闭合的胶囊
/// 包边无意义。直径先被 [strokeWidth] 钳制（:43），[progress] 逼近末端时再收缩并入
/// active（:55-58）；描边宽不大于 stop 直径时（常驻条 2 < 4 → 钳到 2）它与轨道自己
/// 的圆端帽同心同径，效果就是「轨道最右端画成进度色」。
@visibleForTesting
({double dotSize, double centerX}) resolveStopIndicator({
  required Size size,
  required double progress,
  required double strokeWidth,
  required double stopSize,
}) {
  if (stopSize <= 0) return (dotSize: 0.0, centerX: 0.0);
  // 注意 M3E 这里恒取 `strokeWidth / 2`（`:42`），与端帽形状无关。
  final double capOffset = strokeWidth / 2;
  double dotSize = math.min(stopSize, strokeWidth);
  final double dotOffset = math.min((strokeWidth - dotSize) / 2, 6.0);
  double x = size.width - dotSize - dotOffset;
  final double progressX = size.width * progress.clamp(0.0, 1.0) + capOffset;
  if (x <= progressX) {
    dotSize = math.max(0.0, dotSize - (progressX - x));
    x = progressX;
  }
  return (dotSize: dotSize, centerX: x + dotSize / 2);
}

/// 见 [resolveBarProgressLine]。
class PlayerBarProgressPainter extends CustomPainter {
  PlayerBarProgressPainter({
    required this.progress,
    required this.trackColor,
    required this.activeColor,
    this.stroke = kPlayerBarProgressLineStroke,
  });

  /// 播放进度 0..1。
  final double progress;
  final Color trackColor;
  final Color activeColor;

  /// 线宽；TV 顶栏加粗。
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final s = resolveBarProgressLine(
      width: size.width,
      progress: progress,
      stroke: stroke,
    );
    final double y = size.height / 2;
    Paint line(Color color) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    if (s.trackStart < s.trackEnd) {
      canvas.drawLine(
        Offset(s.trackStart, y),
        Offset(s.trackEnd, y),
        line(trackColor),
      );
    }
    if (progress > 0) {
      canvas.drawLine(
        Offset(s.start, y),
        Offset(s.activeEnd, y),
        line(activeColor),
      );
    }
    final stop = resolveStopIndicator(
      size: size,
      progress: progress,
      strokeWidth: stroke,
      stopSize: kPlayerBarProgressLineStopSize,
    );
    if (stop.dotSize > 0) {
      canvas.drawCircle(
        Offset(stop.centerX, y),
        stop.dotSize / 2,
        Paint()..color = activeColor,
      );
    }
  }

  @override
  bool shouldRepaint(PlayerBarProgressPainter old) =>
      old.progress != progress ||
      old.trackColor != trackColor ||
      old.activeColor != activeColor ||
      old.stroke != stroke;
}

/// 圓形／膠囊外圈的 MD3 進度環：已播放段與軌道之間看得到的間隙。
/// 進度環描邊寬（膠囊與圓形同寬）。
const double kPlayerBarProgressRimStroke = 3.0;

const double kPlayerRingGap = 4.0;

/// 沿外框內緣、從左上切點起**順時針**繞一圈的中心線。
///
/// 圓形時左上切點就是 12 點鐘方向；直角長條時就是左上角，所以常駐條頂端的直線
/// 與圓形的外圈是同一條路徑的兩端。
Path playerRingPath(Size size, {required double inset, required double radius}) {
  final Rect box = (Offset.zero & size).deflate(inset);
  final double r = math.max(
    0.0,
    math.min(radius - inset, math.min(box.width, box.height) / 2),
  );
  final Radius corner = Radius.circular(r);
  return Path()
    ..moveTo(box.left + r, box.top)
    ..lineTo(box.right - r, box.top)
    ..arcToPoint(Offset(box.right, box.top + r), radius: corner)
    ..lineTo(box.right, box.bottom - r)
    ..arcToPoint(Offset(box.right - r, box.bottom), radius: corner)
    ..lineTo(box.left + r, box.bottom)
    ..arcToPoint(Offset(box.left, box.bottom - r), radius: corner)
    ..lineTo(box.left, box.top + r)
    ..arcToPoint(Offset(box.left + r, box.top), radius: corner)
    ..close();
}

/// 播放進度沿 [playerRingPath] 的分段（單位：路徑長度）。
@visibleForTesting
({double activeStart, double activeEnd, double trackStart, double trackEnd})
resolvePlayerRingSegments({
  required double length,
  required double lineLength,
  required double wrap,
  required double progress,
  required double stroke,
}) {
  // 直線時只用頂邊，包起來的過程中逐步用到整圈。
  final double span = lerpDouble(lineLength, length, wrap)!;
  final double cap = stroke / 2 * (1 - wrap);
  final double lo = cap;
  final double hi = math.max(lo, span - cap);
  final double head = progress.clamp(0.0, 1.0) * span;
  // 圓端帽會各吃掉半個描邊寬；剛開始播放時間隙隨已播放段一起長出來。
  final double gap = math.min(head, kPlayerRingGap + stroke);
  return (
    activeStart: lo,
    activeEnd: head.clamp(lo, hi),
    trackStart: (head + gap).clamp(lo, hi),
    trackEnd: math.max(lo, hi - gap * wrap),
  );
}

/// 進度指示：[wrap] 0 = 常駐條頂端的直線，1 = 繞滿外圈的 MD3 進度環。
class PlayerRingProgressPainter extends CustomPainter {
  PlayerRingProgressPainter({
    required this.progress,
    required this.wrap,
    required this.cornerRadius,
    required this.trackColor,
    required this.activeColor,
  }) : super(repaint: progress);

  final ValueListenable<double> progress;
  final double wrap;
  final double cornerRadius;
  final Color trackColor;
  final Color activeColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final double stroke = lerpDouble(
      kPlayerBarProgressLineStroke,
      kPlayerBarProgressRimStroke,
      wrap,
    )!;
    final metric = playerRingPath(
      size,
      // 直線端左右頂滿，只有上緣內縮；包起來後四邊同寬。
      inset: stroke / 2,
      radius: cornerRadius,
    ).computeMetrics().first;
    final s = resolvePlayerRingSegments(
      length: metric.length,
      lineLength: size.width - stroke,
      wrap: wrap,
      progress: progress.value,
      stroke: stroke,
    );
    Paint paintOf(Color color) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (progress.value <= 0 && wrap >= 1) {
      canvas.drawPath(metric.extractPath(0, metric.length), paintOf(trackColor));
      return;
    }
    if (s.trackEnd > s.trackStart) {
      canvas.drawPath(
        metric.extractPath(s.trackStart, s.trackEnd),
        paintOf(trackColor),
      );
    }
    if (progress.value > 0) {
      canvas.drawPath(
        metric.extractPath(s.activeStart, s.activeEnd),
        paintOf(activeColor),
      );
    }
    // 直線端右側的終點圓點，開始包起來時淡出。
    final double dot = (1.0 - wrap / 0.12).clamp(0.0, 1.0);
    if (dot <= 0) return;
    final tangent = metric.getTangentForOffset(s.trackEnd);
    if (tangent == null) return;
    canvas.drawCircle(
      tangent.position,
      stroke / 2,
      Paint()..color = activeColor.withValues(alpha: activeColor.a * dot),
    );
  }

  @override
  bool shouldRepaint(PlayerRingProgressPainter old) =>
      old.progress != progress ||
      old.wrap != wrap ||
      old.cornerRadius != cornerRadius ||
      old.trackColor != trackColor ||
      old.activeColor != activeColor;
}
