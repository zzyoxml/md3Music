import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';

/// 发现页模块卡片的 MD3E 形状。
///
/// 复用 m3e_core 内置的 [Shapes] 路径库（与下拉刷新、加载指示器、歌手页按钮
/// 同一套形状引擎）；`rounded` 是保留的圆角矩形兜底。
enum DiscoverCardShape {
  rounded,
  arch,
  puffy,
  cookie,
  flower,
  clover,
  bun,
  gem,
  circle,
  sunny,
}

extension DiscoverCardShapeInfo on DiscoverCardShape {
  String get label => switch (this) {
        DiscoverCardShape.rounded => '圆角',
        DiscoverCardShape.arch => '拱形',
        DiscoverCardShape.puffy => '软方',
        DiscoverCardShape.cookie => '饼干',
        DiscoverCardShape.flower => '花形',
        DiscoverCardShape.clover => '四叶草',
        DiscoverCardShape.bun => '圆团',
        DiscoverCardShape.gem => '宝石',
        DiscoverCardShape.circle => '圆形',
        DiscoverCardShape.sunny => '太阳',
      };

  /// 对应的 m3e_core 形状；`rounded` 没有原生形状（走圆角矩形）。
  Shapes? get shapesEnum => switch (this) {
        DiscoverCardShape.rounded => null,
        DiscoverCardShape.arch => Shapes.arch,
        DiscoverCardShape.puffy => Shapes.puffy,
        DiscoverCardShape.cookie => Shapes.c4SidedCookie,
        DiscoverCardShape.flower => Shapes.flower,
        DiscoverCardShape.clover => Shapes.l4LeafClover,
        DiscoverCardShape.bun => Shapes.bun,
        DiscoverCardShape.gem => Shapes.gem,
        DiscoverCardShape.circle => Shapes.circle,
        DiscoverCardShape.sunny => Shapes.sunny,
      };

  /// 曲线更「吃角」的形状需要额外内边距，避免内容被轮廓裁到。
  double get contentInset => switch (this) {
        DiscoverCardShape.rounded => 0,
        DiscoverCardShape.arch => 4,
        DiscoverCardShape.puffy => 3,
        DiscoverCardShape.cookie => 4,
        DiscoverCardShape.flower => 6,
        DiscoverCardShape.clover => 6,
        DiscoverCardShape.bun => 6,
        DiscoverCardShape.gem => 5,
        DiscoverCardShape.circle => 6,
        DiscoverCardShape.sunny => 4,
      };

  /// 以卡片中心为基准、能完整放进轮廓的最大内接矩形占宽高的比例。
  ///
  /// 由 `m3e_core` 各形状路径实测（1×1 / 2×1 / 2×2 三种尺寸一致）：
  /// 异形卡片的内容只排在这个内接矩形里，标题与按钮就不会落进轮廓缺口。
  double get safeFraction => switch (this) {
        DiscoverCardShape.rounded => 1,
        DiscoverCardShape.arch => 0.71,
        DiscoverCardShape.puffy => 0.74,
        DiscoverCardShape.cookie => 0.74,
        DiscoverCardShape.flower => 0.63,
        DiscoverCardShape.clover => 0.82,
        DiscoverCardShape.bun => 0.62,
        DiscoverCardShape.gem => 0.64,
        DiscoverCardShape.circle => 0.71,
        DiscoverCardShape.sunny => 0.70,
      };
}

/// 某个实际尺寸下该形状的安全内边距（上下左右对称，居中内接矩形的「吃角」量）。
///
/// [rotation] 为 90/270 时，轮廓按交换宽高生成后再旋转，因此安全区也要按
/// 交换后的宽高比例计算并转置（水平留白按旋转前的垂直比例算）。
/// `rounded` 与非法尺寸返回 0。
EdgeInsets discoverShapeSafeInsets(DiscoverCardShape shape, Size size, {int rotation = 0}) {
  if (shape == DiscoverCardShape.rounded) return EdgeInsets.zero;
  if (size.width <= 0 || size.height <= 0) return EdgeInsets.zero;
  final fraction = shape.safeFraction;
  final quarter = ((rotation % 360) + 360) % 360 % 180 != 0;
  final drawW = quarter ? size.height : size.width;
  final drawH = quarter ? size.width : size.height;
  final dx = drawW * (1 - fraction) / 2;
  final dy = drawH * (1 - fraction) / 2;
  return quarter
      ? EdgeInsets.symmetric(horizontal: dy, vertical: dx)
      : EdgeInsets.symmetric(horizontal: dx, vertical: dy);
}

/// 卡片配色角色（MD3E「rich colors」· P1-2）：按模块族给非整行卡片壳 / 空态 /
/// 无封面兜底分配容器底色与成对 `on*` 前景色。
///
/// `surface` = 保持现行表面色（整行模块、运行态图片内容与未分配模块族）。
enum DiscoverCardTone { surface, primary, secondary, tertiary }

/// [DiscoverCardTone] 在给定配色方案下的实际取色。
///
/// 前景色一律取成对 `on*` 角色：`onContainer` 供强调内容，`onContainerMuted`
/// 供次要图标 / 提示文字（`surface` 档回落到现行的 `onSurfaceVariant`，保持
/// 现有表面观感不变）。
typedef DiscoverCardToneColors = ({
  Color container,
  Color onContainer,
  Color onContainerMuted,
});

DiscoverCardToneColors discoverCardToneColors(
  ColorScheme cs,
  DiscoverCardTone tone,
) =>
    switch (tone) {
      DiscoverCardTone.primary => (
          container: cs.primaryContainer,
          onContainer: cs.onPrimaryContainer,
          onContainerMuted: cs.onPrimaryContainer,
        ),
      DiscoverCardTone.secondary => (
          container: cs.secondaryContainer,
          onContainer: cs.onSecondaryContainer,
          onContainerMuted: cs.onSecondaryContainer,
        ),
      DiscoverCardTone.tertiary => (
          container: cs.tertiaryContainer,
          onContainer: cs.onTertiaryContainer,
          onContainerMuted: cs.onTertiaryContainer,
        ),
      DiscoverCardTone.surface => (
          container: cs.surfaceContainerLow,
          onContainer: cs.onSurface,
          onContainerMuted: cs.onSurfaceVariant,
        ),
    };

/// 运行态卡片的外形上下文：格子层提供，[DiscoverMiniCard] 读取后按安全区内缩居中。
///
/// 独立使用的卡片（没有祖先）与 `rounded` 行为一致。
class DiscoverSlotShape extends InheritedWidget {
  const DiscoverSlotShape({
    super.key,
    required this.shape,
    this.rotation = 0,
    this.tone = DiscoverCardTone.surface,
    required super.child,
  });

  final DiscoverCardShape shape;

  /// 外形旋转角度（0/90/180/270，顺时针）；内容保持正向，只有轮廓旋转。
  final int rotation;

  /// 模块族配色角色（卡片壳底色 / 空态 / 无封面兜底取色）。
  final DiscoverCardTone tone;

  static DiscoverCardShape shapeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DiscoverSlotShape>()?.shape ??
      DiscoverCardShape.rounded;

  static int rotationOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DiscoverSlotShape>()?.rotation ?? 0;

  static DiscoverCardTone toneOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DiscoverSlotShape>()?.tone ??
      DiscoverCardTone.surface;

  @override
  bool updateShouldNotify(DiscoverSlotShape oldWidget) =>
      oldWidget.shape != shape ||
      oldWidget.rotation != rotation ||
      oldWidget.tone != tone;
}

/// 形状路径缓存。
///
/// m3e_core 的 `M3EClipper.getClip` 每次调用都会重新解析 SVG 路径，且
/// `shouldReclip` 恒为 `false`——直接拿来做可切换形状会既浪费又切不了形状。
/// 这里按 `(shape, size, rotation)` 缓存解析结果，并给 clipper 正确的 `shouldReclip`。
final Map<String, Path> _pathCache = <String, Path>{};
const int _kPathCacheLimit = 192;

/// 计算形状在 [size] 下、旋转 [rotation]（0/90/180/270，顺时针）后的路径；
/// `rounded` 返回 null（不走 ClipPath）。
///
/// 旋转的是「外形方向」：90/270 度时先按交换宽高的尺寸生成轮廓，再绕卡片
/// 中心旋转，所以旋转后的轮廓仍贴合卡片边界（例如拱形的拱顶从上方转到侧面）。
Path? discoverCardShapePath(DiscoverCardShape shape, Size size, {int rotation = 0}) {
  final native = shape.shapesEnum;
  if (native == null) return null;
  if (size.width <= 0 || size.height <= 0) return null;
  final deg = ((rotation % 360) + 360) % 360;
  final quarter = deg % 180 != 0; // 90 或 270
  final drawSize = quarter ? Size(size.height, size.width) : size;
  final key =
      '${shape.name}:${size.width.toStringAsFixed(1)}x${size.height.toStringAsFixed(1)}@$deg';
  final cached = _pathCache[key];
  if (cached != null) return cached;
  var path = M3EClipper(native).getClip(drawSize);
  if (deg != 0) {
    // 以「生成尺寸」的中心为轴旋转，再平移到卡片中心：旋转后的轮廓贴合卡片边界。
    final matrix = Matrix4.identity()
      ..translateByDouble(size.width / 2, size.height / 2, 0, 1)
      ..rotateZ(deg * math.pi / 180)
      ..translateByDouble(-drawSize.width / 2, -drawSize.height / 2, 0, 1);
    path = path.transform(matrix.storage);
  }
  if (_pathCache.length >= _kPathCacheLimit) {
    _pathCache.remove(_pathCache.keys.first);
  }
  _pathCache[key] = path;
  return path;
}

/// 可切换形状的裁剪器：形状/旋转变化时重新裁剪（对比 M3EClipper 恒 false）。
class DiscoverShapeClipper extends CustomClipper<Path> {
  const DiscoverShapeClipper(this.shape, {this.rotation = 0});

  final DiscoverCardShape shape;
  final int rotation;

  @override
  Path getClip(Size size) {
    final cached = discoverCardShapePath(shape, size, rotation: rotation);
    if (cached != null) return cached;
    // 注意：这里必须加括号。若写成 `cached ?? Path()..addRect(...)`，级联 `..`
    // 的优先级低于 `??`，addRect 会作用在返回的**缓存路径实例**上——每 build 一次
    // 就往同一 Path 追加一个整块矩形轮廓（非零环绕下把中间挖空、四角填满），
    // 真机上表现为异形全部变成直角矩形/反相。
    return Path()..addRect(Offset.zero & size);
  }

  @override
  bool shouldReclip(covariant DiscoverShapeClipper oldClipper) =>
      oldClipper.shape != shape || oldClipper.rotation != rotation;
}

// ---------------------------------------------------------------------------
// 形状形变（MD3E shape morph · P1-2）
// ---------------------------------------------------------------------------

/// 形变用的归一化多边形缓存（key = 形状 + 绘制尺寸 + 圆角）。
final Map<String, RoundedPolygon> _morphPolygonCache =
    <String, RoundedPolygon>{};
final Map<String, Morph> _morphCache = <String, Morph>{};
const int _kMorphCacheLimit = 64;

/// 旋转后实际「绘制尺寸」：90/270 度按交换宽高生成轮廓（与
/// [discoverCardShapePath] 同一口径）。
Size _morphDrawSize(Size size, int rotation) {
  final deg = ((rotation % 360) + 360) % 360;
  return deg % 180 != 0 ? Size(size.height, size.width) : size;
}

/// 多边形实际轮廓的包围盒 `[minX, minY, maxX, maxY]`。
///
/// 不用 `RoundedPolygon.calculateBounds()`：它的 approximate=true 口径会把控制点
/// 算进包围盒（四叶草这类圆弧外凸形状会被估大、拉伸后缩一圈），approximate=false
/// 在部分形状（饼干）上又会漏算曲线极值、归一化后轮廓反而越界。这里沿每条三次
/// 曲线等距采样取极值：只会比真实轮廓小不到 0.2%（亚像素），对齐误差可忽略。
List<double> _polygonOutlineBounds(RoundedPolygon polygon) {
  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = -double.infinity;
  var maxY = -double.infinity;
  // 不写类型标注：`Cubic` 在 material_ui（动画缓动）与 m3e_core（形状曲线）
  // 同名，标注会歧义；由 `polygon.cubics` 推断到 m3e_core 的曲线类型。
  for (final cubic in polygon.cubics) {
    for (var i = 0; i <= 24; i++) {
      final p = cubic.pointOnCurve(i / 24);
      if (p.x < minX) minX = p.x;
      if (p.x > maxX) maxX = p.x;
      if (p.y < minY) minY = p.y;
      if (p.y > maxY) maxY = p.y;
    }
  }
  return <double>[minX, minY, maxX, maxY];
}

/// 静止 SVG 路径的实际轮廓包围盒（绘制尺寸坐标系）。
///
/// `M3EClipper` 缩放 SVG 时用的是含控制点的保守包围盒（`Path.getBounds`），
/// 像「饼干」这类控制点外扩的形状，真实轮廓会内缩约 6%。形变多边形要贴合
/// 静止态外观，就必须对齐到「真实轮廓」而不是拉满整卡：这里沿路径度量等距
/// 采样取紧贴轮廓的包围盒。采样失败返回整块绘制矩形（按拉满处理）。
Rect _svgOutlineBounds(DiscoverCardShape shape, Size drawSize) {
  final Path? path = discoverCardShapePath(shape, drawSize);
  final Rect fallback = Offset.zero & drawSize;
  if (path == null) return fallback;
  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = -double.infinity;
  var maxY = -double.infinity;
  for (final metric in path.computeMetrics()) {
    final len = metric.length;
    if (len <= 0) continue;
    for (var i = 0; i <= 48; i++) {
      final p = metric.getTangentForOffset(len * i / 48)?.position;
      if (p == null) continue;
      if (p.dx < minX) minX = p.dx;
      if (p.dx > maxX) maxX = p.dx;
      if (p.dy < minY) minY = p.dy;
      if (p.dy > maxY) maxY = p.dy;
    }
  }
  if (!(minX <= maxX && minY <= maxY)) return fallback;
  return Rect.fromLTRB(minX, minY, maxX, maxY);
}

/// 把形状转成「绘制像素坐标系」里的 [RoundedPolygon]（供 [Morph] 使用）：
/// - 原生形状：`Shapes.<x>.polygon` 按真实轮廓包围盒对齐到静止 SVG 路径的
///   真实轮廓包围盒（见 [_svgOutlineBounds]）——端点与静止态外观对齐；
/// - `rounded`：与圆角 [radius] 等圆的圆角矩形（像素坐标系里圆角各向同性）。
RoundedPolygon _morphPolygonFor(
  DiscoverCardShape shape,
  Size drawSize,
  double radius,
) {
  final key =
      '${shape.name}:${drawSize.width.toStringAsFixed(1)}x${drawSize.height.toStringAsFixed(1)}:${radius.toStringAsFixed(1)}';
  final cached = _morphPolygonCache[key];
  if (cached != null) return cached;
  final RoundedPolygon polygon;
  final native = shape.shapesEnum;
  if (native == null) {
    polygon = RoundedPolygon.rectangle(
      width: drawSize.width,
      height: drawSize.height,
      rounding: CornerRounding(radius: radius),
      centerX: drawSize.width / 2,
      centerY: drawSize.height / 2,
    );
  } else {
    final base = native.polygon;
    final b = _polygonOutlineBounds(base);
    final bw = b[2] - b[0];
    final bh = b[3] - b[1];
    final target = _svgOutlineBounds(shape, drawSize);
    final sx = bw <= 0 ? 1.0 : target.width / bw;
    final sy = bh <= 0 ? 1.0 : target.height / bh;
    polygon = base.transformed(
      (x, y) => (target.left + (x - b[0]) * sx, target.top + (y - b[1]) * sy),
    );
  }
  if (_morphPolygonCache.length >= _kMorphCacheLimit) {
    _morphPolygonCache.remove(_morphPolygonCache.keys.first);
  }
  _morphPolygonCache[key] = polygon;
  return polygon;
}

/// 缓存的 [Morph]：形变帧内只取同一实例（`Morph` 构造要做曲线匹配，不能逐帧建）。
Morph _morphBetween(
  DiscoverCardShape fromShape,
  Size fromDraw,
  DiscoverCardShape toShape,
  Size toDraw,
  double radius,
) {
  final key =
      '${fromShape.name}:${fromDraw.width.toStringAsFixed(1)}x${fromDraw.height.toStringAsFixed(1)}'
      '>${toShape.name}:${toDraw.width.toStringAsFixed(1)}x${toDraw.height.toStringAsFixed(1)}'
      ':${radius.toStringAsFixed(1)}';
  final cached = _morphCache[key];
  if (cached != null) return cached;
  final morph = Morph(
    _morphPolygonFor(fromShape, fromDraw, radius),
    _morphPolygonFor(toShape, toDraw, radius),
  );
  if (_morphCache.length >= _kMorphCacheLimit) {
    _morphCache.remove(_morphCache.keys.first);
  }
  _morphCache[key] = morph;
  return morph;
}

/// 外形形变路径：[progress] 0 → 旧态 `(fromShape, fromRotation)`，
/// 1 → 新态 `(toShape, toRotation)`。
///
/// 多边形先在各自「绘制像素坐标系」里做 [Morph]（`rounded` → 异形 / 异形 → 异形
/// 同一套插值），再绕卡片中心旋转插值后的角度（旋转按最短角差走，90/270 的
/// 宽高交换已体现在端点多边形里）。端点与 [discoverCardShapePath] 同向同尺寸，
/// 动画结束由调用方落回精确的 SVG 路径。非法尺寸返回 null。
Path? discoverCardMorphPath({
  required DiscoverCardShape fromShape,
  required int fromRotation,
  required DiscoverCardShape toShape,
  required int toRotation,
  required Size size,
  required double radius,
  required double progress,
}) {
  if (size.width <= 0 || size.height <= 0) return null;
  final t = progress.clamp(0.0, 1.0);
  final fromDraw = _morphDrawSize(size, fromRotation);
  final toDraw = _morphDrawSize(size, toRotation);
  final morph = _morphBetween(fromShape, fromDraw, toShape, toDraw, radius);
  final raw = morph.toPath(progress: t);
  final fromDeg = ((fromRotation % 360) + 360) % 360;
  final toDeg = ((toRotation % 360) + 360) % 360;
  var delta = (toDeg - fromDeg) % 360;
  if (delta > 180) delta -= 360;
  final angleRad = (fromDeg + delta * t) * math.pi / 180;
  final pivotX = (fromDraw.width + (toDraw.width - fromDraw.width) * t) / 2;
  final pivotY = (fromDraw.height + (toDraw.height - fromDraw.height) * t) / 2;
  final matrix = Matrix4.identity()
    ..translateByDouble(size.width / 2, size.height / 2, 0, 1)
    ..rotateZ(angleRad)
    ..translateByDouble(-pivotX, -pivotY, 0, 1);
  return raw.transform(matrix.storage);
}

/// 形状边框：可作 `ShapeDecoration.shape`，支持填充、描边与阴影。
class DiscoverShapeBorder extends ShapeBorder {
  const DiscoverShapeBorder(this.shape, {this.rotation = 0, this.side = BorderSide.none});

  final DiscoverCardShape shape;
  final int rotation;
  final BorderSide side;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(side.width);

  Path _path(Rect rect) {
    final native = shape.shapesEnum;
    if (native == null) {
      return Path()..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(24)));
    }
    final raw = discoverCardShapePath(shape, rect.size, rotation: rotation);
    return raw == null ? (Path()..addRect(rect)) : raw.shift(rect.topLeft);
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => _path(rect);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _path(rect);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side == BorderSide.none) return;
    final paint = Paint()
      ..color = side.color
      ..strokeWidth = side.width
      ..style = PaintingStyle.stroke;
    canvas.drawPath(_path(rect), paint);
  }

  @override
  ShapeBorder scale(double t) =>
      DiscoverShapeBorder(shape, rotation: rotation, side: side.scale(t));
}

/// 按形状给容器上底色：rounded 走 BoxDecoration，其余走 ShapeDecoration。
Decoration discoverCardDecoration({
  required DiscoverCardShape shape,
  required double radius,
  required Color color,
  int rotation = 0,
  Color? onTapHighlight,
}) {
  if (shape.shapesEnum == null) {
    return BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(radius),
    );
  }
  return ShapeDecoration(
    color: color,
    shape: DiscoverShapeBorder(shape, rotation: rotation),
  );
}

/// 按形状裁剪内容：rounded 走 ClipRRect，其余走 ClipPath。
Widget discoverCardClip({
  required DiscoverCardShape shape,
  required double radius,
  required Widget child,
  int rotation = 0,
}) {
  if (shape.shapesEnum == null) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: child,
    );
  }
  return ClipPath(
    clipper: DiscoverShapeClipper(shape, rotation: rotation),
    child: child,
  );
}

/// 给 `Material.shape` / `Material.clipBehavior` 用的轮廓：rounded 走圆角矩形，
/// 其余走 [DiscoverShapeBorder]（水波纹与裁剪都跟随外形与旋转）。
ShapeBorder discoverShapeRippleShape(DiscoverCardShape shape, double radius, {int rotation = 0}) {
  if (shape.shapesEnum == null) {
    return RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));
  }
  return DiscoverShapeBorder(shape, rotation: rotation);
}

/// 菜单里的形状微缩预览：小尺寸剪影，直观看到所选形状及其旋转角度。
class DiscoverShapeSwatch extends StatelessWidget {
  const DiscoverShapeSwatch({
    super.key,
    required this.shape,
    this.size = 18,
    this.selected = false,
    this.icon,
    this.rotation = 0,
  });

  final DiscoverCardShape shape;
  final double size;
  final bool selected;
  final IconData? icon;

  /// 外形旋转角度（0/90/180/270）；缩略图跟随旋转，图标保持正向。
  final int rotation;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = selected ? cs.onPrimary : cs.onSecondaryContainer;
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: discoverCardDecoration(
          shape: shape,
          radius: size * 0.28,
          color: selected ? cs.primary : cs.secondaryContainer,
          rotation: rotation,
        ),
        child: Center(
          child: Icon(
            icon ?? Icons.widgets_outlined,
            size: size * 0.52,
            color: fg,
          ),
        ),
      ),
    );
  }
}
