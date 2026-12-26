import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../layout/responsive_layout.dart' show kSecondaryPlayerEnabled;

/// 背景页完全展开后的缩放比例（观感调参点）。
///
/// launcher 式展开：背景内容整体缩小让位于上层播放面板。取值越小「让位感」越强，
/// 但过小会让内容四周露出底色。
const double kPageRevealScaleEnd = 0.93;

/// launcher 式背景退场层：播放器展开期间把背景内容区缩小（底栏等底部 chrome
/// 区不参与——它们有各自的下沉/淡出动画）。
///
/// 驱动源是全局展开进度（`playerExpansion`）——拖拽跟手期它就是「拖动距离 /
/// 迷你条高度」（1:1 线性），松手/点击/收起才套缓动曲线。因此缩放**严格跟随
/// 手指行程**，收起时 p 逐帧回落原路反向，无跳变（曲线连续）。
///
/// 圆角：缩放外层按设备上报的屏幕 r 角（`MediaQuery.displayCornerRadiiOf`）
/// 裁剪**上两角**——内容区顶边贴屏幕顶，裁上角才不出现尖锐方角；底边是否贴
/// 屏幕底随 miniplayer 形态分岔——**悬浮 miniplayer**（[kSecondaryPlayerEnabled]）
/// 启用时常驻条不存在、内容区底边落到屏幕底缘，下方两角也按设备 r 角裁；
/// 普通 miniplayer 时底边在屏幕内部（底栏与常驻条挂在下方），不裁底角，
/// 否则会把列表底部裁出大弧。可信度判定与 `player_panel_frame.dart` 的
/// `resolvePanelScreenRadii` 同口径：只有部分角有值（小窗 / 分屏，窗口没铺满
/// 显示屏）时按方角处理，免得裁出「左方右圆」。
///
/// 性能口径（渲染性能规范 §10.1/§10.4）：转场必须满帧，本组件零新增驱动
/// （复用 `playerExpansion` 通知），逐帧只是一个 `ClipRRect` + `Transform.scale`，
/// 活页子树作 [ListenableBuilder.child] 一次构建、逐帧零重建。
class PageRevealBackdrop extends StatelessWidget {
  const PageRevealBackdrop({
    super.key,
    required this.expansion,
    required this.child,
  });

  /// 背景内容区（tab 内容、页面顶栏等；不含底部 chrome 区）。
  final Widget child;

  /// 展开进度 0..1（通常为全局 `playerExpansion`）。
  final ValueListenable<double> expansion;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return ListenableBuilder(
      // 悬浮形态开关一并订阅：裁剪口径（下方两角是否启用）随它切换。
      listenable: Listenable.merge([expansion, kSecondaryPlayerEnabled]),
      // 活页子树一次构建：逐帧只重建下面的薄包装。
      child: child,
      builder: (context, child) {
        final p = expansion.value.clamp(0.0, 1.0);
        // 静止态 / 减弱动态效果：原样直出，零成本。
        if (reduceMotion || p <= 0.0) return child!;
        // 缩放与裁剪：clip 在缩放外层（屏幕空间）。上两角恒按屏幕 r 角裁——
        // 内容区顶边贴屏幕顶，上角裁圆才不尖锐；下方两角**只在悬浮 miniplayer
        // 形态启用**（[kSecondaryPlayerEnabled]）：此时常驻条不存在、内容区
        // 底边落到屏幕底缘，方角会硬切断设备圆角。普通 miniplayer 时底边在
        // 屏幕内部（底栏与常驻条挂在下方），按屏幕下缘 r 角裁会把列表底部
        // 裁出大弧（真机反馈：迷你条上方出现大 r 角裁切内容）。
        final scale = ui.lerpDouble(1.0, kPageRevealScaleEnd, p)!;
        final radii = trustedScreenRadii(
          MediaQuery.displayCornerRadiiOf(context),
        );
        final bool clipBottom = kSecondaryPlayerEnabled.value;
        // **裁剪必须在缩放层之内**：内容区缩到 kPageRevealScaleEnd 后四角向内
        // 缩进约 3.5%，此时若 clip 在外层（屏幕空间），裁的是**屏幕四角**，
        // 而内容块自己的四角落在裁剪弧之内 → 看起来仍是直角（真机报障
        // 「上拉时背景 r 角还是直角」）。放进 `Transform.scale` 内侧，圆角
        // 才会落在内容块自身的四个角上，缩放后依然圆。
        //
        // 半径按缩放比反除：内层盒在缩放前的坐标空间里，视觉半径要等于设备
        // r 角，内层半径就得是 `r / scale`（缩放会把视觉半径乘以 scale）。
        final double inv = 1.0 / scale;
        Radius r(Radius radius) => Radius.elliptical(
          radius.x * inv,
          radius.y * inv,
        );
        return _RevealScaleMarker(
          scale: scale,
          child: Transform.scale(
            scale: scale,
            child: ClipRRect(
              borderRadius: BorderRadius.only(
                topLeft: r(radii.topLeft),
                topRight: r(radii.topRight),
                bottomLeft: clipBottom ? r(radii.bottomLeft) : Radius.zero,
                bottomRight: clipBottom ? r(radii.bottomRight) : Radius.zero,
              ),
              child: child!,
            ),
          ),
        );
      },
    );
  }
}

/// [box] 在**内容区未缩放时**（展开进度 0）的矩形，坐标系为 [ancestor]（null = 根）。
///
/// 播放页展开期间 [PageRevealBackdrop] 会把内容区缩小，页面内的迷你条直接量出来
/// 会带着这层缩放；而收起动画的落点是缩放归零之后的位置，必须先把它剥掉。
/// 不在 [PageRevealBackdrop] 内、或当前没有缩放时，就是普通的实测矩形。
Rect pageRevealRestingRect(RenderBox box, {RenderObject? ancestor}) {
  final Rect local = Offset.zero & box.size;
  RenderObject? node = box.parent;
  while (node != null &&
      !identical(node, ancestor) &&
      node is! _RenderRevealScaleMarker) {
    node = node.parent;
  }
  if (node is! _RenderRevealScaleMarker || identical(node, ancestor)) {
    return MatrixUtils.transformRect(box.getTransformTo(ancestor), local);
  }
  // 先换到标记层坐标（含缩放），绕中心反除缩放，再换到目标空间。
  final Rect scaled = MatrixUtils.transformRect(box.getTransformTo(node), local);
  final Offset center = node.size.center(Offset.zero);
  final double inv = 1.0 / node.scale;
  final Rect resting = Rect.fromPoints(
    center + (scaled.topLeft - center) * inv,
    center + (scaled.bottomRight - center) * inv,
  );
  return MatrixUtils.transformRect(node.getTransformTo(ancestor), resting);
}

/// 紧贴缩放层外侧的标记：只记录当前缩放比，供 [pageRevealRestingRect] 反除。
class _RevealScaleMarker extends SingleChildRenderObjectWidget {
  const _RevealScaleMarker({required this.scale, required super.child});

  final double scale;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderRevealScaleMarker(scale);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderRevealScaleMarker).scale = scale;
  }
}

class _RenderRevealScaleMarker extends RenderProxyBox {
  _RenderRevealScaleMarker(this.scale);

  /// 只用于测量换算，不影响布局与绘制，故无需标脏。
  double scale;
}

/// 设备上报的屏幕 r 角是否可信（与 `player_panel_frame.dart`
/// `resolvePanelScreenRadii` 同口径：小窗 / 分屏下部分角无值 = 窗口没铺满
/// 显示屏，一律按方角，避免裁出「左方右圆」的非对称轮廓）。
///
/// 始终返回非空 [BorderRadius]（未上报 = 方角），调用方可直接喂 [ClipRRect]。
BorderRadius trustedScreenRadii(BorderRadius? reported) {
  if (reported == null) return BorderRadius.zero;
  // 每角取 x/y 里更大的分量：任一方向有弧即视为该角有值。
  double corner(Radius radius) => math.max(radius.x, radius.y);
  final corners = <double>[
    corner(reported.topLeft),
    corner(reported.topRight),
    corner(reported.bottomRight),
    corner(reported.bottomLeft),
  ];
  // `!(v > 0)` 同时覆盖 0、负数与 NaN（全部读作「该角没上报」）。
  final anyMissing = corners.any((v) => !(v > 0));
  final anyReported = corners.any((v) => v > 0);
  if (anyMissing && anyReported) return BorderRadius.zero;
  return reported;
}
