/// 液态玻璃「上划下沉」的**行内几何**（纯函数，不建 widget、不订阅 notifier）。
///
/// 终态（一行三件，三者**同高**）：
///
/// ```
/// ┌──┬─────────────────────────┬──┐
/// │● │ 封面  歌名 / 歌手   ▶︎    │● │
/// └──┴─────────────────────────┴──┘
///  16  56  4            4   56  16
/// ```
///
/// 收起过程是一段**阈值触发的一次性动画**（滚动位移过阈值后，进度 0 → 1 走
/// iOS 通用弹簧 `IosMotion.smooth`，约 0.55s 落定，见 `responsive_layout.dart`
/// 的 `_settleScrollCollapse`）。同一进度 t **同步**驱动所有几何（2026-12-26
/// 第二版：按 Apple HIG · Motion / WWDC23《Animate with springs》的「同一组
/// 协调转场共用一条弹簧」口径，不再按阶段切三段）：
///
/// - **Dock 轮廓收成左圆钮**：玻璃轮廓从底部整行（prism 药丸）左锚收缩到
///   左侧圆钮（左缘 21→16、右缘 屏宽−21 → 72、高 62→56，圆角恒为半高 →
///   终点正圆）；当前页图标从 Dock 选中项连续移到左圆钮中心（28→24，选中色
///   不变）；右侧圆钮外轮廓**单独浮现**（不参与收缩），「我的」图标从 Dock
///   末项连续移到右圆钮中心；
/// - **胶囊同步收窄 + 下移**：横向内收 16→76、高度 64→56（与圆钮等高）、
///   竖直位置从 Dock 上方（抬升 = 槽位高）落到收起行（底距 safe+12）三者用
///   **同一个 t 线性推进**（linear-in-spring：曲线由进度本身的弹簧提供，不再
///   叠加第二层 easing）；中间页签图标与标签「快出」（ease-out cubic，前 40~45%
///   就收干净），缩窄与位移继续走完 —— 对应 HIG 里离场内容「快速淡出、位移
///   继续」的节奏；
/// - **层叠关系**：胶囊永远画在收缩中的 Dock 轮廓**之上**（参考视频的观感：
///   胶囊从轮廓上方滑落并盖住它）。形变层因此不能挂在壳层外层 Stack（那是
///   Scaffold 之上、胶囊之下），而是经 [BottomChromeSinkOverlaySlot 对应的
///   `BottomChromeScope.sinkOverlaySlot`] 交给胶囊宿主，插在「页面内容」与
///   「胶囊」之间（见 `glass_sink_morph_layer.dart` / `_buildHost`）。
///
/// **本文件的三条硬约束**：
/// 1. 只由**滚动**那一位进度驱动（`BottomChromeScope.scrollCollapseProgress`），
///    进二级页的路由转场不得触发任何一项 —— 否则每次 push 都会看到胶囊先收窄
///    再弹回；
/// 2. 壳层（形变叠加层 `glass_sink_morph_layer.dart`）与胶囊宿主
///    （`secondary_mini_player.dart`）读的是**同一组表达式**，两边各算各的必然
///    裂出缝或错位；
/// 3. 端点可直接断言：`scroll = 0` 时全部回到收起前形态（Dock 满场、胶囊仍是
///    左右各 16dp 的通栏悬浮条、64 高）；`scroll = 1` 时三者同高一行。
library;

import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size, lerpDouble;

import 'bottom_chrome_dimens.dart';
import 'glass_wide_row.dart'
    show
        kDockBarPadding,
        kDockEdgeMargin,
        kDockFullWidthCount,
        kDockMaxItemExtent,
        kGlassCapsuleRestGap;

/// 下沉行里圆钮的直径（dp）。
///
/// 与 `glass_controls.dart` 的 `kGlassFabSide`（56）同档：既是够大的点按目标
/// （无障碍最小 48dp），又与胶囊终态**等高**（用户 2026-12-26 明确要求：mini
/// player 高度和两侧按钮一致）。
const double kGlassSinkButtonSize = 56.0;

/// 圆钮与胶囊之间的间隙（dp）。
///
/// 三件「几乎相接」：圆钮与胶囊的圆弧最近点只隔几个 dp，故取 4，否则一行会
/// 被撑散、读成三块互不相干的控件。
const double kGlassSinkButtonGap = 4.0;

/// 下沉行里圆钮 / 胶囊内图标的边长（dp）。
const double kGlassSinkIconSize = 24.0;

/// 形变叠加层里左右圆钮可点按的进度门槛（Dock 形变过半后接管点击）。
const double kGlassSinkTapMorphThreshold = 0.6;

/// 液态玻璃收起态右侧圆钮的默认 tab id（及所选 tab 被隐藏时的回退项）。
const String kGlassSinkRightTabDefaultId = 'user';

/// 解析右侧圆钮对应的 Dock 页签下标。
///
/// 优先使用配置的 [preferredTabId]；该 tab 不在当前可见列表（例如已被隐藏）
/// 时回退 [kGlassSinkRightTabDefaultId]（「我的」）；仍不存在则返回 -1。
int resolveGlassSinkRightTabIndex(
  List<String> tabIds,
  String preferredTabId,
) {
  final int preferred = tabIds.indexOf(preferredTabId);
  if (preferred >= 0) return preferred;
  return tabIds.indexOf(kGlassSinkRightTabDefaultId);
}

// —— prism `FloatingNavigationBar` 的私有常量（库内 navigation_dock.dart）——
// 只能抄值：prism 升级后必须回来核对（同 glass_wide_row.dart 的说明）。

/// 镜片最小宽（库内 `_minLensWidth`）。
const double kDockMinLensWidth = 84.0;

/// 项内图标边长（库内 `_iconSize`）。
const double kDockIconSize = 28.0;

/// 图标与标签间距（库内 `_labelGap`）。
const double kDockIconLabelGap = 2.0;

/// 标签字号与行高（库内 `_labelSize` / `_labelLeading`）。
const double kDockLabelSize = 10.0;
const double kDockLabelLeading = 14.5;

/// 标签左右内缩（库内 `_labelInset`）。
const double kDockLabelInset = 2.0;

/// 标签最小缩放（库内 `_minLabelSize / _labelSize`）。
const double kDockMinLabelScale = 0.9;

double _unit(double t) => t.isFinite ? t.clamp(0.0, 1.0) : 0.0;

/// 把 `[a, b]` 区间内的进度线性归一到 0~1（区间外钳到端点）。
double _ramp(double t, double a, double b) => ((_unit(t) - a) / (b - a)).clamp(0.0, 1.0);

double _lerp(double a, double b, double t) => lerpDouble(a, b, t)!;

/// ease-out cubic（Apple 对「离场淡出」的常用口径：起步快、尾巴长，别拖住
/// 主位移）。只用于透明度 / 宽度收空这类次要量；位移与尺寸直接线性吃弹簧进度。
double _easeOutCubic(double x) {
  final double u = 1.0 - _unit(x);
  return 1.0 - u * u * u;
}

/// 胶囊横向内收 / 降高 / 封面缩小的进度（= 弹簧进度本身，与下移**同步**）。
double resolveGlassSinkCapsuleCollapse(double scroll) => _unit(scroll);

/// 胶囊可见本体在收起过程中的**左右内收**（dp，含静止态的 16dp）。
///
/// `scroll = 0` → [BottomChromeDimens.capsuleSideInset]（16，与改动前逐值相同）；
/// `scroll = 1` → 16 + 56 + 4 = 76，胶囊正好落在两颗圆钮之间。
/// 与进度线性（缓动由进度本身携带：它是 iOS smooth 弹簧的逐帧值）。
double resolveGlassSinkCapsuleInset(double scroll) {
  return BottomChromeDimens.capsuleSideInset +
      (kGlassSinkButtonSize + kGlassSinkButtonGap) *
          resolveGlassSinkCapsuleCollapse(scroll);
}

/// 收起过程中胶囊的可见高度（dp）：64 → 56（与两侧圆钮等高）。
///
/// 与 [resolveGlassSinkCapsuleInset] 同一条进度，宽度收缩与下移同步。
double resolveGlassSinkCapsuleHeight(double scroll) {
  return _lerp(
    BottomChromeDimens.discDiameter,
    kGlassSinkButtonSize,
    resolveGlassSinkCapsuleCollapse(scroll),
  );
}

/// Dock 轮廓 → 左圆钮的形变进度：0 → 1（= 弹簧进度，与胶囊同步起落）。
double resolveGlassSinkDockMorph(double t) => _unit(t);

/// Dock 槽位高度系数（1 = 满高，0 = 收尽）。
///
/// 视觉本体由形变叠加层接管后，槽位仍在后 40% 收尽（body 底部预留 / 移除
/// 底栏槽位的时机保持原节奏）。
double resolveGlassDockSlotFactor(double t) => 1.0 - _ramp(t, 0.6, 1.0);

/// 展开态 Dock 药丸宽度（dp）。
///
/// 复刻 prism `NavigationDock.build`：左右各留 [kDockEdgeMargin]=21；项数
/// 达到 [kDockFullWidthCount] 时铺满可用宽，否则按
/// `count × 86 + 4 × 4` 收口（和同排布局 `glassDockNaturalPillWidth` 同口径）。
double resolveGlassSinkDockPillWidth({
  required double screenWidth,
  required int count,
}) {
  if (!screenWidth.isFinite || screenWidth <= 0 || count <= 0) return 0.0;
  final double available =
      math.max(0.0, screenWidth - kDockEdgeMargin * 2);
  if (count >= kDockFullWidthCount) return available;
  final double natural =
      count * kDockMaxItemExtent + kDockBarPadding * 4;
  return math.min(available, natural);
}

/// 展开态 Dock 药丸在屏幕坐标里的矩形（与 prism `NavigationDock` 的玻璃面
/// 逐值对齐）。
///
/// [barHeight] 取 `prism.NavigationDock.heightOf(context)`（含字体缩放增量），
/// [safeBottom] 取 `glassSystemBottomInset`（只读 viewPadding.bottom）。
Rect resolveGlassSinkDockPillRect({
  required Size screen,
  required double safeBottom,
  required double barHeight,
  required int count,
}) {
  final double w = screen.width;
  final double pillW =
      resolveGlassSinkDockPillWidth(screenWidth: w, count: count);
  final double margin = safeBottom.isFinite && safeBottom > kDockEdgeMargin
      ? safeBottom
      : kDockEdgeMargin;
  final double h = barHeight.isFinite && barHeight > 0 ? barHeight : 62.0;
  final double left = kDockEdgeMargin + (w - kDockEdgeMargin * 2 - pillW) / 2;
  return Rect.fromLTWH(left, screen.height - margin - h, pillW, h);
}

/// 收起行底边距屏幕底的高度（dp）—— 胶囊卡片自带 [kGlassCapsuleRestGap]=12
/// 底内边距，终态槽位 `bottomOffset` 落在系统净空上，可见底边就是这里。
double resolveGlassSinkRowBottomOffset(double safeBottom) {
  final double safe =
      safeBottom.isFinite && safeBottom > 0 ? safeBottom : 0.0;
  return safe + kGlassCapsuleRestGap;
}

/// 收起行底边在屏幕坐标里的 y。
double resolveGlassSinkRowBottomY({
  required double screenHeight,
  required double safeBottom,
}) {
  return screenHeight - resolveGlassSinkRowBottomOffset(safeBottom);
}

/// 左圆钮终态矩形：左缘 16、底边对齐收起行、边长 56。
Rect resolveGlassSinkLeftRect({required double rowBottomY}) {
  return Rect.fromLTWH(
    BottomChromeDimens.capsuleSideInset,
    rowBottomY - kGlassSinkButtonSize,
    kGlassSinkButtonSize,
    kGlassSinkButtonSize,
  );
}

/// 右圆钮终态矩形：右缘 16、底边对齐收起行、边长 56。
Rect resolveGlassSinkRightRect({
  required double screenWidth,
  required double rowBottomY,
}) {
  return Rect.fromLTWH(
    screenWidth - BottomChromeDimens.capsuleSideInset - kGlassSinkButtonSize,
    rowBottomY - kGlassSinkButtonSize,
    kGlassSinkButtonSize,
    kGlassSinkButtonSize,
  );
}

/// 形变中的玻璃轮廓矩形：从 [dockPill] **左锚**收缩到左圆钮矩形。
///
/// 竖直方向同时从 Dock 药丸带（底边距屏底 21、高 62）过渡到收起行
/// （底边距屏底 safe+12、高 56）；圆角半径 = 高度的一半，起点是药丸、
/// 终点（宽=高=56）即正圆。
Rect resolveGlassSinkMorphRect({
  required Rect dockPill,
  required double rowBottomY,
  required double t,
}) {
  final double m = resolveGlassSinkDockMorph(t);
  final double left = _lerp(dockPill.left, BottomChromeDimens.capsuleSideInset, m);
  final double right = _lerp(
    dockPill.right,
    BottomChromeDimens.capsuleSideInset + kGlassSinkButtonSize,
    m,
  );
  final double bottom = _lerp(dockPill.bottom, rowBottomY, m);
  final double height = _lerp(dockPill.height, kGlassSinkButtonSize, m);
  return Rect.fromLTRB(left, bottom - height, right, bottom);
}

/// prism 药丸内部的项布局（复刻 `_dockLayout`）：返回项中心相对药丸左缘的
/// 横向距离列表。
///
/// 库内逻辑：
/// - `pitch = (span − 2·barPadding) / count`；当 `pitch + 2·barPadding ≥ 84`
///   时每项按均分 pitch 排；否则镜片以 84 为下限，其余项均分剩余宽
///   （`closed`），整体左右各缩 `inset = (lens − closed) / 2`。
List<double> resolveGlassSinkDockItemCentersX({
  required double pillWidth,
  required int count,
}) {
  if (!pillWidth.isFinite || pillWidth <= 0 || count <= 0) {
    return const <double>[];
  }
  final double span = math.max(0.0, pillWidth - kDockBarPadding * 2);
  final double pitch;
  final double inset;
  if (count == 1) {
    pitch = span - kDockBarPadding * 2;
    inset = kDockBarPadding;
  } else {
    final double even = (span - kDockBarPadding * 2) / count;
    if (even + kDockBarPadding * 2 >= kDockMinLensWidth) {
      pitch = even;
      inset = kDockBarPadding;
    } else {
      final double lens = math.min(kDockMinLensWidth, span);
      final double closed = (span - lens) / (count - 1);
      pitch = closed;
      inset = (lens - closed) / 2;
    }
  }
  return <double>[
    for (int i = 0; i < count; i++)
      kDockBarPadding + inset + pitch * (i + 0.5),
  ];
}

/// prism 药丸内的项间距（用于标签缩放判据）。
double resolveGlassSinkDockItemPitch({
  required double pillWidth,
  required int count,
}) {
  final List<double> centers = resolveGlassSinkDockItemCentersX(
    pillWidth: pillWidth,
    count: count,
  );
  if (centers.length < 2) return math.max(0.0, pillWidth - kDockBarPadding * 2);
  return centers[1] - centers[0];
}

/// 圆钮 / 图标尺寸：Dock 项图标 28 → 圆钮图标 24。
double resolveGlassSinkIconSize(double t) {
  return _lerp(kDockIconSize, kGlassSinkIconSize, resolveGlassSinkDockMorph(t));
}

/// 右圆钮外轮廓的浮现不透明度：与主位移同一条弹簧，**快出**淡入
/// （ease-out cubic，前 12% → 60% 进度内到位，之后恒为 1）。
double resolveGlassSinkRightButtonOpacity(double t) {
  return _easeOutCubic(_ramp(t, 0.12, 0.6));
}

/// 其余页签（既非当前页、也非「我的」）图标的淡出系数：ease-out 快出，
/// 前 45% 进度收干净（HIG：离场内容快淡出，位移继续走完）。
double resolveGlassSinkSecondaryFade(double t) {
  return 1.0 - _easeOutCubic(_ramp(t, 0.0, 0.45));
}

/// 页签标签（图标下方文字）的淡出系数：ease-out 快出，前 40% 进度收干净。
double resolveGlassSinkLabelOpacity(double t) {
  return 1.0 - _easeOutCubic(_ramp(t, 0.0, 0.4));
}

/// 圆钮图标中心：从 Dock 项中心连续移到目标圆钮中心。
Offset resolveGlassSinkIconCenter({
  required Offset dockCenter,
  required Offset targetCenter,
  required double t,
}) {
  return Offset.lerp(dockCenter, targetCenter, resolveGlassSinkDockMorph(t))!;
}

/// 胶囊内桌面歌词 / 下一首按钮随收起收空（只留播放键，与参考视频一致）。
///
/// ease-out 快出（前 50% 进度收空）：胶囊边缘开始内收时右侧按钮就快速让位，
/// 不会出现「胶囊已变窄、按钮被圆角裁掉半截」；播放键始终留在胶囊右缘。
({double opacity, double widthFactor}) resolveGlassSinkButtonGroup(double t) {
  final double e =
      1.0 - _easeOutCubic(_ramp(t, 0.0, 0.5));
  return (opacity: e, widthFactor: e);
}