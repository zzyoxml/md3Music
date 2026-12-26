import 'dart:math' as math;

import 'package:flutter/material.dart';

/// AM 切歌键方向：上一首是下一首的水平镜像。
enum SkipMorphDirection { previous, next }

/// 参考视频单次按压时长：原视频 38 帧 @60fps ≈ 633ms。
const Duration kSkipMorphDuration = Duration(milliseconds: 633);

/// 24×24 设计视箱的换算比例：静止竖条高 196 视频像素 → 17 设计单位。
///
/// 17 单位在 38px 按钮里可见高度约 27px，与旧 15 单位描边图标以及中央
/// 54px 播放三角保持原有主次层级；其余尺寸按视频实测像素等比换算。
const double kSkipMorphDesignScale = 17.0 / 196.0;

/// 视频静止包围盒中心（三角与竖条共用中心 y=153，裁切区 x 中心 145.5）。
const double _restCenterX = 145.5;

/// 参考视频 60fps 逐帧实测数据（原视频第 64..102 帧，共 39 帧）。
///
/// 每帧：[三角左边, 三角宽, 三角高, 竖条中心X, 竖条宽, 竖条高]，单位为
/// 340×340 裁切区像素，所有部件垂直居中。动作机制：
/// - 第 0..6 帧：整组向竖条收缩，三角先缩小、竖条同步压矮；
/// - 第 6..17 帧：三角回弹，竖条脱开向右弹出并持续压扁；
/// - 第 17..28 帧：竖条到达最右后回收、逐步长高，三角回到原尺寸附近；
/// - 第 28..38 帧：竖条并回、恢复全高，整体精确落回静止。
///
/// 这些采样点直接来自原视频逐帧暗像素包围盒测量，插值后与视频逐帧对齐，
/// 不额外套用弹簧曲线（原视频本身的节奏就是数据的一部分）。
const List<List<double>> _skipSamples = <List<double>>[
  <double>[54, 151, 181, 219.5, 36, 196],
  <double>[64, 137, 173, 218.5, 34, 188],
  <double>[74, 123, 165, 215.0, 36, 185],
  <double>[74, 123, 165, 215.0, 36, 185],
  <double>[76, 122, 163, 216.0, 36, 185],
  <double>[84, 117, 149, 218.0, 34, 171],
  <double>[86, 124, 149, 226.5, 34, 165],
  <double>[85, 128, 151, 239.5, 32, 160],
  <double>[85, 129, 151, 248.0, 33, 156],
  <double>[84, 130, 153, 255.5, 32, 152],
  <double>[84, 130, 155, 259.5, 32, 150],
  <double>[80, 133, 157, 261.5, 32, 150],
  <double>[78, 134, 160, 264.0, 33, 150],
  <double>[75, 136, 164, 265.0, 33, 151],
  <double>[71, 140, 165, 265.0, 33, 152],
  <double>[70, 141, 166, 265.0, 33, 152],
  <double>[67, 143, 170, 264.5, 34, 156],
  <double>[65, 145, 171, 263.0, 33, 158],
  <double>[63, 148, 174, 262.0, 35, 161],
  <double>[60, 150, 176, 260.5, 34, 165],
  <double>[59, 151, 178, 259.0, 35, 165],
  <double>[58, 150, 180, 254.5, 36, 169],
  <double>[58, 151, 181, 251.0, 35, 172],
  <double>[57, 152, 182, 247.0, 35, 174],
  <double>[56, 153, 181, 244.0, 35, 177],
  <double>[55, 153, 181, 240.5, 34, 180],
  <double>[55, 153, 181, 237.5, 36, 182],
  <double>[55, 153, 181, 236.0, 35, 182],
  <double>[55, 153, 181, 233.0, 35, 183],
  <double>[55, 153, 181, 229.5, 36, 187],
  <double>[54, 155, 182, 228.0, 35, 189],
  <double>[54, 153, 182, 225.5, 36, 191],
  <double>[54, 152, 182, 223.5, 35, 192],
  <double>[54, 151, 181, 221.0, 36, 192],
  <double>[54, 151, 181, 220.5, 36, 194],
  <double>[54, 151, 181, 220.0, 36, 195],
  <double>[54, 151, 181, 219.5, 36, 195],
  <double>[54, 151, 181, 219.5, 36, 195],
  <double>[54, 151, 181, 219.5, 36, 196],
];

/// 某一帧的实心切歌图标姿态，坐标以图标中心为原点、单位为 24×24 视箱。
@immutable
class SkipMorphPose {
  const SkipMorphPose({
    required this.triangleLeft,
    required this.triangleWidth,
    required this.triangleHeight,
    required this.triangleCornerRadius,
    required this.barCenterX,
    required this.barWidth,
    required this.barHeight,
    required this.pointsLeft,
  });

  final double triangleLeft;
  final double triangleWidth;
  final double triangleHeight;
  final double triangleCornerRadius;
  final double barCenterX;
  final double barWidth;
  final double barHeight;

  /// 三角是否朝左（上一首为 true，下一首为 false）。
  ///
  /// 镜像不能只翻包围盒的 x 坐标——还要把三角的尖端和竖直底边对调，
  /// 否则上一首会留下一个朝右的三角。
  final bool pointsLeft;

  double get triangleRight => triangleLeft + triangleWidth;
  double get barLeft => barCenterX - barWidth / 2;
  double get barRight => barCenterX + barWidth / 2;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is SkipMorphPose &&
            other.triangleLeft == triangleLeft &&
            other.triangleWidth == triangleWidth &&
            other.triangleHeight == triangleHeight &&
            other.triangleCornerRadius == triangleCornerRadius &&
            other.barCenterX == barCenterX &&
            other.barWidth == barWidth &&
            other.barHeight == barHeight &&
            other.pointsLeft == pointsLeft;
  }

  @override
  int get hashCode => Object.hash(
    triangleLeft,
    triangleWidth,
    triangleHeight,
    triangleCornerRadius,
    barCenterX,
    barWidth,
    barHeight,
    pointsLeft,
  );

  @override
  String toString() {
    return 'SkipMorphPose(tri=$triangleLeft+${triangleWidth}x$triangleHeight, '
        'bar=${barCenterX}w${barWidth}h$barHeight, left=$pointsLeft)';
  }
}

double _lerp(double a, double b, double t) => a + (b - a) * t;

/// 按进度 [progress]（0..1）采样参考视频的图标姿态。
///
/// 39 个实测样本等间隔分布在 0..1，段间线性插值；[direction] 为
/// [SkipMorphDirection.previous] 时所有横向坐标按 x→-x 严格镜像。
SkipMorphPose sampleSkipMorphPose(
  double progress,
  SkipMorphDirection direction,
) {
  final double t = progress.clamp(0.0, 1.0).toDouble();
  final double frame = t * (_skipSamples.length - 1);
  final int i0 = frame.floor();
  final int i1 = math.min(i0 + 1, _skipSamples.length - 1);
  final double k = frame - i0;
  final List<double> a = _skipSamples[i0];
  final List<double> b = _skipSamples[i1];

  final double videoLeft = _lerp(a[0], b[0], k);
  final double videoWidth = _lerp(a[1], b[1], k);
  final double videoHeight = _lerp(a[2], b[2], k);
  final double videoBarCenter = _lerp(a[3], b[3], k);
  final double videoBarWidth = _lerp(a[4], b[4], k);
  final double videoBarHeight = _lerp(a[5], b[5], k);

  double triLeft = (videoLeft - _restCenterX) * kSkipMorphDesignScale;
  final double triWidth = videoWidth * kSkipMorphDesignScale;
  final double triHeight = videoHeight * kSkipMorphDesignScale;
  double barCenterX = (videoBarCenter - _restCenterX) * kSkipMorphDesignScale;

  if (direction == SkipMorphDirection.previous) {
    triLeft = -(triLeft + triWidth);
    barCenterX = -barCenterX;
  }

  return SkipMorphPose(
    triangleLeft: triLeft,
    triangleWidth: triWidth,
    triangleHeight: triHeight,
    // 视频峰值帧（三角高 178px）实测圆角约 13px，随三角高度等比缩放。
    triangleCornerRadius:
        13.0 * (videoHeight / 178.0) * kSkipMorphDesignScale,
    barCenterX: barCenterX,
    barWidth: videoBarWidth * kSkipMorphDesignScale,
    barHeight: videoBarHeight * kSkipMorphDesignScale,
    pointsLeft: direction == SkipMorphDirection.previous,
  );
}

/// 三角的内缩尖角顶点（顺时针：底边上方、尖端、底边下方）。
///
/// 绘制器会再叠一圈同色 2r 圆角描边，使外轮廓扩成精确的圆角三角；
/// [SkipMorphPose.pointsLeft] 决定尖端朝左还是朝右。单独暴露以便单测
/// 直接钉住上一首/下一首的朝向，避免再出现「只镜像了位置没翻方向」。
List<Offset> skipTriangleVertices(SkipMorphPose pose) {
  final double r = pose.triangleCornerRadius;
  final double baseX = pose.pointsLeft
      ? pose.triangleLeft + pose.triangleWidth - r
      : pose.triangleLeft + r;
  final double tipX = pose.pointsLeft
      ? pose.triangleLeft + r
      : pose.triangleLeft + pose.triangleWidth - r;
  final double top = -pose.triangleHeight / 2 + r;
  final double bottom = pose.triangleHeight / 2 - r;
  return <Offset>[
    Offset(baseX, top),
    Offset(tipX, 0),
    Offset(baseX, bottom),
  ];
}

/// 实心切歌图标（AM 播放页上一首 / 下一首）。
///
/// 外观按参考视频逐帧测量：竖条是比三角更高的胶囊，三角是圆角约 13px 的
/// 实心圆角三角，静止时三角尖端嵌入竖条左侧。动画由外部 [animation] 驱动
/// （按压时从 0 播到 1），通过 `CustomPainter.repaint` 只重绘画布，不重建
/// Widget、不 `setState`、空闲不产帧。
class SkipMorphIcon extends StatelessWidget {
  const SkipMorphIcon({
    super.key,
    required this.direction,
    required this.animation,
    this.size = 38,
    this.color = Colors.white,
  });

  final SkipMorphDirection direction;
  final Animation<double> animation;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: SkipMorphPainter(
        animation: animation,
        direction: direction,
        color: color,
      ),
    );
  }
}

/// 实心切歌图标的填充绘制器。
class SkipMorphPainter extends CustomPainter {
  SkipMorphPainter({
    required this.animation,
    required this.direction,
    required this.color,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final SkipMorphDirection direction;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final SkipMorphPose pose = sampleSkipMorphPose(
      animation.value,
      direction,
    );
    final double side = math.min(size.width, size.height);
    if (side <= 0) return;

    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(side / 24.0);

    final Paint fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // 竖条：宽度固定、圆角恒为半宽，垂直压扁时始终保持胶囊端帽。
    final double barRadius = pose.barWidth / 2;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(pose.barCenterX, 0),
          width: pose.barWidth,
          height: pose.barHeight,
        ),
        Radius.circular(barRadius),
      ),
      fill,
    );

    // 三角：内缩 r 的尖角三角 + 同色 2r 圆角描边，得到半径精确为 r 的
    // 圆角三角，外包围盒严格等于测量得到的 [left, right] × [-h/2, h/2]。
    final double r = pose.triangleCornerRadius;
    final List<Offset> vertices = skipTriangleVertices(pose);
    final Path triangle = Path()
      ..moveTo(vertices[0].dx, vertices[0].dy)
      ..lineTo(vertices[1].dx, vertices[1].dy)
      ..lineTo(vertices[2].dx, vertices[2].dy)
      ..close();
    canvas.drawPath(triangle, fill);
    canvas.drawPath(
      triangle,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true,
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant SkipMorphPainter oldDelegate) {
    return oldDelegate.animation != animation ||
        oldDelegate.direction != direction ||
        oldDelegate.color != color;
  }
}
