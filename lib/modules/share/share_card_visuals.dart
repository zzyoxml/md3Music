/// 分享卡片共用视觉元素：应用图标与年度回顾多边形底纹。
library;

import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

/// 分享卡片品牌位里的应用图标；素材缺失时回退到音符图标。
class ShareCardAppIcon extends StatelessWidget {
  const ShareCardAppIcon({
    super.key,
    this.size = 24,
    this.fallbackColor,
  });

  static const String asset = 'assets/images/app_icon.webp';

  final double size;
  final Color? fallbackColor;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.28),
      child: Image.asset(
        asset,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => SizedBox.square(
          dimension: size,
          child: Icon(
            Icons.graphic_eq_rounded,
            size: size * 0.84,
            color: fallbackColor,
          ),
        ),
      ),
    ),
  );
}

/// 年度回顾背景同款的多边形底纹（静态，供分享卡片导出）。
class ShareCardShapes extends StatelessWidget {
  const ShareCardShapes({
    super.key,
    required this.foreground,
    required this.accent,
  });

  final Color foreground;
  final Color accent;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(
      painter: _ShareCardShapesPainter(
        foreground: foreground,
        accent: accent,
      ),
      child: const SizedBox.expand(),
    ),
  );
}

class _ShareCardShapesPainter extends CustomPainter {
  const _ShareCardShapesPainter({
    required this.foreground,
    required this.accent,
  });

  final Color foreground;
  final Color accent;

  /// 与年度回顾背景一样，把 SVG 形状归一化到 1×1 后缓存路径。
  static final Map<Shapes, Path> _unitPaths = <Shapes, Path>{};

  static Path _unitPath(Shapes shape) => _unitPaths.putIfAbsent(
    shape,
    () => M3EClipper(shape).getClip(const Size(1, 1)),
  );

  void _draw(
    Canvas canvas,
    Offset center,
    double size,
    double rotation,
    Shapes kind,
    Color color,
  ) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(rotation);
    canvas.scale(size);
    canvas.translate(-0.5, -0.5);
    canvas.drawPath(_unitPath(kind), Paint()..color = color);
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final short = size.shortestSide;
    final big = short * 0.62;
    final small = short * 0.17;
    _draw(
      canvas,
      Offset(size.width * 0.96, size.height * 0.07),
      big,
      0.18,
      Shapes.softBurst,
      foreground.withValues(alpha: 0.07),
    );
    _draw(
      canvas,
      Offset(size.width * 0.04, size.height * 0.92),
      big * 0.82,
      -0.25,
      Shapes.c12SidedCookie,
      foreground.withValues(alpha: 0.07),
    );
    _draw(
      canvas,
      Offset(size.width * 0.84, size.height * 0.68),
      small * 0.9,
      0.3,
      Shapes.c9SidedCookie,
      accent.withValues(alpha: 0.32),
    );
    _draw(
      canvas,
      Offset(size.width * 0.14, size.height * 0.2),
      small * 0.58,
      -0.4,
      Shapes.softBurst,
      accent.withValues(alpha: 0.3),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ShareCardShapesPainter oldDelegate) =>
      oldDelegate.foreground != foreground || oldDelegate.accent != accent;
}