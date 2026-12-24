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

/// 运行态卡片的外形上下文：格子层提供，[DiscoverMiniCard] 读取后按安全区内缩居中。
///
/// 独立使用的卡片（没有祖先）与 `rounded` 行为一致。
class DiscoverSlotShape extends InheritedWidget {
  const DiscoverSlotShape({
    super.key,
    required this.shape,
    this.rotation = 0,
    required super.child,
  });

  final DiscoverCardShape shape;

  /// 外形旋转角度（0/90/180/270，顺时针）；内容保持正向，只有轮廓旋转。
  final int rotation;

  static DiscoverCardShape shapeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DiscoverSlotShape>()?.shape ??
      DiscoverCardShape.rounded;

  static int rotationOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DiscoverSlotShape>()?.rotation ?? 0;

  @override
  bool updateShouldNotify(DiscoverSlotShape oldWidget) =>
      oldWidget.shape != shape || oldWidget.rotation != rotation;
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
