/// 液态玻璃「上划下沉」终态的**行内几何**（纯函数，不建 widget、不订阅 notifier）。
///
/// 视频口径（用户 2026-12-11 指定的终态）：手指上划、玻璃 Dock 跟手收起后，
/// 屏幕底部只剩**一行三件** —— 左圆钮（当前页）、中间胶囊、右圆钮（「我的」）：
///
/// ```
/// ┌──┬─────────────────────────┬──┐
/// │● │ 封面  歌名 / 歌手   ▶︎    │● │
/// └──┴─────────────────────────┴──┘
///  16  56  4            4   56  16
/// ```
///
/// - 胶囊**左右内收**到两颗圆钮之间（内收量随滚动进度线性跟手）；
/// - 胶囊内**只留播放按钮**（下一首 / 桌面歌词在过阈值后让位）；
/// - 两颗圆钮随滚动进度淡入，取代已经沉出屏幕的 Dock。
///
/// **本文件的三条硬约束**：
/// 1. 只由**滚动**那一位进度驱动（`BottomChromeScope.scrollCollapseProgress`），
///    进二级页的路由转场不得触发任何一项 —— 否则每次 push 都会看到胶囊先收窄
///    再弹回；
/// 2. 壳层（圆钮）与胶囊宿主（内收）读的是**同一个表达式**，两边各算各的必然
///    裂出一条缝；
/// 3. 端点可直接断言：`scroll = 0` 时三项全部回到改动前的形态（圆钮不可见、
///    胶囊仍是左右各 16dp 的通栏悬浮条、按钮齐全）。
library;

import 'bottom_chrome_dimens.dart';

/// 下沉行里圆钮的直径（dp）。
///
/// 与 `glass_controls.dart` 的 `kGlassFabSide`（56）同档：既是够大的点按目标
/// （无障碍最小 48dp），又比 64dp 的胶囊矮一圈，读起来是「两端的小圆钮」而不是
/// 「三块一样大的药丸」。
const double kGlassSinkButtonSize = 56.0;

/// 圆钮与胶囊之间的间隙（dp）。
///
/// 视频里三件「几乎相接」：圆钮与胶囊的圆弧最近点只隔几个 dp，故取 4 而不是
/// 常规的 8~12，否则一行会被撑散、读成三块互不相干的控件。
const double kGlassSinkButtonGap = 4.0;

/// 胶囊可见本体在上划下沉过程中的**左右内缩**（dp，含静止态的 16dp）。
///
/// `scroll = 0` → [BottomChromeDimens.capsuleSideInset]（16，与改动前逐值相同）；
/// `scroll = 1` → 16 + 56 + 4 = 76，胶囊正好落在两颗圆钮之间。
///
/// **线性**：Dock 的下沉是 1:1 跟手的（位移 / 槽位高），内收若插缓动就会与
/// 手指脱节、读成「胶囊自己在动」。松手后的 180ms 吸附负责把剩下的行程走完。
double resolveGlassSinkCapsuleInset(double scroll) {
  final double t = scroll.isFinite ? scroll.clamp(0.0, 1.0) : 0.0;
  return BottomChromeDimens.capsuleSideInset +
      (kGlassSinkButtonSize + kGlassSinkButtonGap) * t;
}

/// 圆钮在上划下沉过程中的可见度（0 = 不可见且不参与命中测试，1 = 完整在场）。
///
/// 淡入区间刻意落在行程末段 `[0.6, 1]`：胶囊的左缘要到 `scroll = 1` 才完全让出
/// 圆钮的位置（内收量线性），圆钮若提前出现就会压在还没收进来的胶囊封面上；
/// 末段起步时 Dock 已沉过大半，圆钮正好补位。
double resolveGlassSinkButtonOpacity(double scroll) {
  final double t = scroll.isFinite ? scroll.clamp(0.0, 1.0) : 0.0;
  return ((t - 0.6) / 0.4).clamp(0.0, 1.0);
}

/// 圆钮距屏幕底的距离（dp）—— 与胶囊可见本体**同一行、垂直居中**。
///
/// [capsuleBottom]：胶囊**可见本体**底边距屏幕底的距离（宿主槽位的
/// `bottomOffset` + 卡片自带的 12dp 底内边距）；[capsuleHeight]：胶囊可见高
/// （恒为 [BottomChromeDimens.discDiameter]）。
double resolveGlassSinkButtonBottom({
  required double capsuleBottom,
  double capsuleHeight = BottomChromeDimens.discDiameter,
}) {
  final double bottom = capsuleBottom.isFinite ? capsuleBottom : 0.0;
  final double height = capsuleHeight.isFinite && capsuleHeight > 0
      ? capsuleHeight
      : BottomChromeDimens.discDiameter;
  return bottom + (height - kGlassSinkButtonSize) / 2;
}

/// 胶囊内的播放控制是否收成「只留播放按钮」。
///
/// 过半（`scroll >= 0.5`）即切换：**二值而非逐帧**是性能口径 —— 展开态行是
/// 外层造好、跨形变帧复用的稳定子树，逐帧改它的排布会把文字与按钮拖进每帧
/// 重建（实测代价见 `secondary_mini_player.dart` 的 `_expandedRow` 说明）；
/// 切换点落在 Dock 正往下沉的途中，两次重建被手势本身盖住。
bool resolveGlassSinkCompactTransport(double scroll) {
  if (!scroll.isFinite) return false;
  return scroll.clamp(0.0, 1.0) >= 0.5;
}
