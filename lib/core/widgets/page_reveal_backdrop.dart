import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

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
/// 裁剪**上两角**——内容区顶边贴屏幕顶，裁上角才不出现尖锐方角；底边在屏幕
/// 内部（底栏与常驻 MiniPlayer 挂在下方），不裁底角，否则会把列表底部裁出
/// 大弧。可信度判定与 `player_panel_frame.dart` 的 `resolvePanelScreenRadii`
/// 同口径：只有部分角有值（小窗 / 分屏，窗口没铺满显示屏）时按方角处理，
/// 免得裁出「左方右圆」。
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
      listenable: expansion,
      // 活页子树一次构建：逐帧只重建下面的薄包装。
      child: child,
      builder: (context, child) {
        final p = expansion.value.clamp(0.0, 1.0);
        // 静止态 / 减弱动态效果：原样直出，零成本。
        if (reduceMotion || p <= 0.0) return child!;
        // 缩放与裁剪：clip 在缩放外层（屏幕空间）。**只裁上两角**——内容区
        // 顶边贴屏幕顶，上角按屏幕 r 角裁才不尖锐；底边在屏幕内部（底栏与
        // 常驻 MiniPlayer 挂在下方），按屏幕下缘 r 角裁会把列表底部裁出
        // 大弧（真机反馈：迷你条上方出现大 r 角裁切内容）。
        final scale = ui.lerpDouble(1.0, kPageRevealScaleEnd, p)!;
        final radii = trustedScreenRadii(
          MediaQuery.displayCornerRadiiOf(context),
        );
        return ClipRRect(
          borderRadius: BorderRadius.only(
            topLeft: radii.topLeft,
            topRight: radii.topRight,
          ),
          child: Transform.scale(scale: scale, child: child!),
        );
      },
    );
  }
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
