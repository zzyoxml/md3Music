/// 液态玻璃**宽屏同排**布局：悬浮播放器胶囊与底部 prism `NavigationDock`
/// 并排成一行（胶囊在左、Dock 在右），二者作为整体水平居中。
///
/// **为什么需要它**：宽屏（Pad 横屏 / 手机横屏）下屏幕高度紧张，把 Dock 与
/// 胶囊上下叠放会吃掉整整两段底栏高度，页面可用区被压得很矮。改成同一行后，
/// 底部只占一段，视觉重心也更像 iOS / iPadOS 的底栏。
///
/// **本文件的性质**：纯几何解算，不建任何 widget、不订阅任何 notifier。
/// 三个消费端必须共用这一份算术，否则对不齐：
/// 1. 壳层 `responsive_layout.dart` 的 `_buildGlassDock`（放 Dock）；
/// 2. 宿主 `secondary_mini_player.dart` 的 `_buildHost`（放胶囊）；
/// 3. 形态交棒浮层 `bottom_bar_morph_overlay.dart` 的 `resolveCapsuleBodyRect`
///    （算胶囊端点，push/pop 交棒时与真身逐值对齐）。
///
/// **生效判据**：玻璃开 + **宽 > 高** + 宽 ≥ [kGlassRowMinScreenWidth]。
/// Pad 竖屏（800×1280）与手机竖屏保持既有「胶囊在上、Dock 在下」的堆叠形态
/// （2026-11-27 与用户确认的口径）。
///
/// **prism 私有常量**：Dock 药丸的左右死白 21（`_edgeMargin`）、内边距 4
/// （`_barPadding`）、每项宽度上限 86（`_maxItemExtent`）、满宽档 5 项
/// （`_fullWidthCount`）都是 `prism_ui` 的**私有**常量（navigation_dock.dart:24-31），
/// 这里只能抄值。prism 升级时必须回来核对（`glass_tab_bar.dart` 的角标定位
/// 已有同样先例）。
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../providers/tab_config_provider.dart';
import '../glass/glass_mode.dart';
import 'bottom_chrome_dimens.dart';

/// 胶囊与 Dock 药丸之间的间距（dp）。
const double kGlassRowGap = 12.0;

/// 整组（胶囊 + 间距 + Dock）距离屏幕左右缘的最小留白（dp）。
///
/// 与胶囊既有的左右内缩同源（[BottomChromeDimens.capsuleSideInset]），保证同排与
/// 堆叠两种形态的横向观感一致。
const double kGlassRowSideInset = BottomChromeDimens.capsuleSideInset;

/// Dock 药丸的最小宽度（dp）。
///
/// 低于这个宽度时 prism 的镜片会被挤到 `_minLensWidth`（84）以下、页签文字
/// 被迫缩到 9dp，读不出来。此时改回堆叠形态（Dock 独占整行）。
const double kGlassRowMinDockPillWidth = 280.0;

/// 胶囊的最小宽度（dp）。
///
/// 胶囊内固定有封面（64）+ 两个控制按钮（约 96），再压就只剩一两个字。
const double kGlassRowMinCapsuleWidth = 200.0;

/// 同排形态对屏幕宽度的下限（dp）。
///
/// 更窄的横屏（分屏小窗 / 折叠屏半开）里「胶囊 + Dock」挤不进一行，回落堆叠。
const double kGlassRowMinScreenWidth = 640.0;

/// prism `NavigationDock` 药丸外侧的左右死白（库内 `_edgeMargin`）。
const double kDockEdgeMargin = 21.0;

/// prism `NavigationDock` 药丸内部左右内边距（库内 `_barPadding`）。
const double kDockBarPadding = 4.0;

/// prism `NavigationDock` 每个目的地的宽度上限（库内 `_maxItemExtent`）。
const double kDockMaxItemExtent = 86.0;

/// prism `NavigationDock` 的「满宽档」项数阈值（库内 `_fullWidthCount`）。
///
/// 库内在项数达到该值后把药丸的 `maxWidth` 写成 `double.infinity`（铺满父宽）；
/// 同排**故意不跟随**（理由见 [glassDockNaturalPillWidth]）。这里保留该常量只
/// 用于两处：兜底项数（Provider 取不到时按满宽档估计）与文档对齐。
const int kDockFullWidthCount = 5;

/// 同排形态是否成立。
///
/// [screen] 取 `MediaQuery.sizeOf(context)`：宽 > 高即横屏/宽窗。玻璃在
/// `isDesktopLayout` 里已把桌面外壳排除（`responsive_layout.dart`），因此
/// Windows 宽窗口也会走同排 —— 玻璃模式下它同样是「贴底悬浮 Dock + 胶囊」，
/// 形态与 Pad 一致。
bool glassWideRowActive(Size screen) {
  if (!(kLiquidGlassSupported && kLiquidGlassEnabled.value)) return false;
  if (!screen.width.isFinite || !screen.height.isFinite) return false;
  if (screen.width <= screen.height) return false;
  return screen.width >= kGlassRowMinScreenWidth;
}

/// 同排布局的完整几何（一次性解算，供三个消费端共用）。
class GlassWideRowGeometry {
  const GlassWideRowGeometry({
    required this.active,
    required this.screenWidth,
    required this.screenHeight,
    required this.capsuleWidth,
    required this.clusterLeft,
    required this.dockPillLeft,
    required this.dockPillWidth,
    required this.dockBoxLeft,
    required this.dockBoxWidth,
    required this.bottomMargin,
  });

  /// 不成立时的空几何（调用方一律先判 [active]）。
  static const GlassWideRowGeometry inactive = GlassWideRowGeometry(
    active: false,
    screenWidth: 0,
    screenHeight: 0,
    capsuleWidth: 0,
    clusterLeft: 0,
    dockPillLeft: 0,
    dockPillWidth: 0,
    dockBoxLeft: 0,
    dockBoxWidth: 0,
    bottomMargin: 0,
  );

  /// 本份几何是否真的生效。
  final bool active;

  final double screenWidth;
  final double screenHeight;

  /// 胶囊槽位宽（= 展开态胶囊可见宽）。
  final double capsuleWidth;

  /// 整组（胶囊 + 间距 + Dock 药丸）左缘，已按「整体居中」求得。
  final double clusterLeft;

  /// Dock **药丸**（`FloatingNavigationBar` 本体）的左缘。
  final double dockPillLeft;

  /// Dock 药丸宽。
  final double dockPillWidth;

  /// Dock **根盒**左缘（= 药丸左缘 − 21 死白）；`NavigationDock` 的根盒
  /// 宽 = [dockBoxWidth] 时药丸恰好填满，位置可精确控制。
  final double dockBoxLeft;

  /// Dock 根盒宽（= 药丸宽 + 左右各 21 死白）。
  final double dockBoxWidth;

  /// 两个药丸共用的**底边基线**（距屏幕底，dp）= prism 的
  /// `max(_edgeMargin, padding.bottom)`。胶囊底边与 Dock 药丸底边都落在这条线上。
  final double bottomMargin;

  /// 药丸在屏幕坐标系下的右缘（测试与文档断言用）。
  double get dockPillRight => dockPillLeft + dockPillWidth;

  /// 整组右缘。
  double get clusterRight => dockPillRight;
}

/// prism `NavigationDock` 药丸的自然宽度（dp）。
///
/// 与库内上限同源：`count * _maxItemExtent + _barPadding * 4`
/// （见 navigation_dock.dart:353-366 的 `ConstrainedBox.maxWidth`）。
///
/// **与库内的一处刻意差异**：库内项数 ≥ [_kDockFullWidthCount] 时把 `maxWidth`
/// 写成 `double.infinity`（药丸铺满父宽）。同排形态下父宽就是屏幕，铺满会让
/// Dock 变成一整条 800+dp 的巨物、把「胶囊 + Dock 作为整体居中」压成「Dock
/// 几乎顶满、胶囊贴边」。所以这里**恒按项数给自然宽**，再由 [resolveGlassWideRowGeometry]
/// 钳到可用宽 —— 库内拿到的是紧约束，`Flexible` + `infinity` 会正好填满这个盒，
/// 落点可控。
double glassDockNaturalPillWidth(int dockCount) =>
    dockCount <= 0
    ? 0.0
    : dockCount * kDockMaxItemExtent + kDockBarPadding * 4;

/// 壳层每帧写入的「同排槽位几何」（`glassDockSlotHeight` 的同款做法）。
///
/// **为什么不各自解算**：同一份几何有三个消费端（壳层 Dock、胶囊真身、形态交棒
/// 浮层）。只要其中一端的输入差一点（比如 `TabConfigProvider` 还没装载、某项数
/// 取到兜底值），Dock 的自然宽就不同、整组居中的落点随之偏移，胶囊与 Dock 之间
/// 立刻裂出一条缝。让壳层算一次、其余两端读同一份，是唯一稳的做法 —— 与
/// [glassDockSlotHeight] 完全同构（同帧读到的是上一帧的值，屏幕尺寸 / tab 数
/// 都极少变，一帧延迟不可见；首帧读不到时回落 [GlassWideRowGeometry.inactive]，
/// 由 [resolveGlassCapsuleSlot] 自算，等价于改动前）。
GlassWideRowGeometry glassDockRowSlot = GlassWideRowGeometry.inactive;

/// 取同排几何：优先用壳层**发布的同一份**（见 [glassDockRowSlot]），拿不到
/// （首帧 / 壳层未渲染 / 屏幕已变）才就地解算。
///
/// [dockCount] 只在就地解算时用到；正常路径一律命中发布值，所以「壳层按
/// `widget.destinations.length`、胶囊按 Provider 项数」这种口径差**不会**发生。
GlassWideRowGeometry glassRowFor({
  required Size screen,
  required int dockCount,
  required double safeBottom,
  double maxCapsuleWidth = 0.0,
}) {
  // 玻璃关 / 已转竖屏时，发布值可能是上一形态留下的：先按当前判据否掉，
  // 不能拿旧槽位去摆位。
  if (!glassWideRowActive(screen)) return GlassWideRowGeometry.inactive;
  final GlassWideRowGeometry slot = glassDockRowSlot;
  if (slot.active &&
      slot.capsuleWidth > 0 &&
      slot.screenWidth == screen.width &&
      slot.screenHeight == screen.height) {
    return slot;
  }
  return resolveGlassWideRowGeometry(
    screen: screen,
    dockCount: dockCount,
    safeBottom: safeBottom,
    maxCapsuleWidth: maxCapsuleWidth,
  );
}

/// Pad 限宽到 [BottomChromeDimens.discTrackMaxWidth]（与堆叠形态的 `trackW`
/// 口径同源）；手机（含横屏）不限宽，胶囊吃满余量。**四个消费端必须都用这一个
/// 表达式**，否则「壳层算 Dock 位置」与「胶囊算自己宽度」会各按各的上限，
/// 中间裂出一条缝。
double glassRowCapsuleWidthLimit({required bool padLayout}) =>
    padLayout ? BottomChromeDimens.discTrackMaxWidth : 0.0;

/// 解算同排几何。
///
/// [dockCount]：当前可见 tab 数（决定 Dock 的自然宽）；
/// [safeBottom]：**剥掉宿主预留**的系统底部 inset（与 `_buildGlassDock` 同口径，
///   见该方法里 `rawBottom` 的说明）；
/// [maxCapsuleWidth]：胶囊宽度上限（Pad 取 [BottomChromeDimens.discTrackMaxWidth]，
///   手机取 0 = 不额外限宽）；
/// [capsulePresent]：当前是否真的渲染悬浮胶囊（无歌 / 车机模式时为 false）。
///   为 false 时 Dock 独占整行并**整体居中**，不留一段给胶囊的空白。
///
/// 宽度分配顺序是刻意的：**先满足胶囊**（它内部排布固定、被压会挤字），再把
/// 余量给 Dock（Dock 会自己按项数分配，窄一点只是页签靠得近）。两者都放不下
/// 时返回 [GlassWideRowGeometry.inactive]。
GlassWideRowGeometry resolveGlassWideRowGeometry({
  required Size screen,
  required int dockCount,
  required double safeBottom,
  double maxCapsuleWidth = 0.0,
  bool capsulePresent = true,
}) {
  if (!glassWideRowActive(screen)) return GlassWideRowGeometry.inactive;
  if (dockCount <= 0) return GlassWideRowGeometry.inactive;

  final double bottomMargin = safeBottom > kDockEdgeMargin
      ? safeBottom
      : kDockEdgeMargin;
  final double available = screen.width - kGlassRowSideInset * 2;
  if (available <= 0) return GlassWideRowGeometry.inactive;

  final double natural = glassDockNaturalPillWidth(dockCount);

  if (!capsulePresent) {
    // 无胶囊：Dock 独占一行、按自身自然宽居中（过宽时收到可用宽）。
    double pillWidth = natural;
    if (pillWidth > available) pillWidth = available;
    final double clusterLeft = (screen.width - pillWidth) / 2;
    return GlassWideRowGeometry(
      active: true,
      screenWidth: screen.width,
      screenHeight: screen.height,
      capsuleWidth: 0,
      clusterLeft: clusterLeft,
      dockPillLeft: clusterLeft,
      dockPillWidth: pillWidth,
      dockBoxLeft: clusterLeft - kDockEdgeMargin,
      dockBoxWidth: pillWidth + kDockEdgeMargin * 2,
      bottomMargin: bottomMargin,
    );
  }

  // —— 宽度分配 ——
  // 先给 Dock 它的**自然宽**（页签要读得清，也是它内部 `Flexible` 的上限），
  // 再把余量全给胶囊、最后按上限收口。反过来（胶囊先吃饱）会让 Dock 永远落在
  // 最小宽、胶囊胖到 500+，一行里两个药丸一个臃肿一个局促。
  // 这样 Pad 横屏是「胶囊 400 + Dock 自然宽」、手机横屏是「Dock 自然宽 + 胶囊
  // 吃满余量」，两边都成比例。
  final double pillCeiling =
      available - kGlassRowGap - kGlassRowMinCapsuleWidth;
  if (pillCeiling < kGlassRowMinDockPillWidth) {
    return GlassWideRowGeometry.inactive;
  }
  double pillWidth = natural < kGlassRowMinDockPillWidth
      ? kGlassRowMinDockPillWidth
      : natural;
  if (pillWidth > pillCeiling) pillWidth = pillCeiling;

  double capsuleWidth = available - kGlassRowGap - pillWidth;
  if (maxCapsuleWidth > 0 && capsuleWidth > maxCapsuleWidth) {
    capsuleWidth = maxCapsuleWidth;
  }
  if (capsuleWidth < kGlassRowMinCapsuleWidth) {
    return GlassWideRowGeometry.inactive;
  }

  final double clusterWidth = capsuleWidth + kGlassRowGap + pillWidth;
  // 「整体居中」：两侧留白相等（= (屏宽 − 组宽) / 2）。
  final double clusterLeft = (screen.width - clusterWidth) / 2;
  final double dockPillLeft = clusterLeft + capsuleWidth + kGlassRowGap;

  return GlassWideRowGeometry(
    active: true,
    screenWidth: screen.width,
    screenHeight: screen.height,
    capsuleWidth: capsuleWidth,
    clusterLeft: clusterLeft,
    dockPillLeft: dockPillLeft,
    dockPillWidth: pillWidth,
    dockBoxLeft: dockPillLeft - kDockEdgeMargin,
    dockBoxWidth: pillWidth + kDockEdgeMargin * 2,
    bottomMargin: bottomMargin,
  );
}

/// 宽屏同排几何里的 Dock 项数（= 当前可见 tab 数）。
///
/// **四个消费端必须读同一份**：壳层 `_buildGlassDock`、胶囊宿主、交棒端点。
/// 项数不同 → Dock 的自然宽不同 → 整组居中的落点偏移 → 胶囊与 Dock 之间裂出
/// 一条缝。生产里 `app.dart` 的 destinations 就来自 `visibleTabs`，两边天然一致；
/// 壳层额外传 [fallback]（它自己的 destinations 长度），供单测裸挂 Scaffold、
/// 树上没有 `TabConfigProvider` 时兜底。
/// 一次性读数（`listen: false`）即可：tab 配置变化由上层重建整壳传下来。
int dockCountForGlassRow(BuildContext context, {int? fallback}) {
  final TabConfigProvider? config =
      Provider.of<TabConfigProvider?>(context, listen: false);
  final int count = config?.visibleTabs.length ?? 0;
  if (count > 0) return count;
  if (fallback != null && fallback > 0) return fallback;
  return kDockFullWidthCount;
}

/// 胶囊「同排 → 堆叠」行程的**基础缓动**（不含回弹包络）。
///
/// 缓**入**是刻意的：胶囊先滞后一点、等 Dock 沉下去再追上去。若一上来就冲
/// （ease-out），它会横向压过还在场的 Dock，读起来像两件东西撞在一起。
/// 中段追上、末端收住：`Cubic(0.65, 0, 0.35, 1)` 在 t=0.3 处只走 ≈17%，
/// 而线性是 30%。
double glassCapsuleTravelShape(double t) {
  final double x = t.isFinite ? t.clamp(0.0, 1.0) : 0.0;
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  return const Cubic(0.65, 0, 0.35, 1).transform(x);
}

/// 回弹包络：`sin(π · s^2.2)`，`s` 是**沿当前运动方向**的进度。
///
/// - 两端恒为 0（`E(0) = E(1) = 0`）→ 端点几何精确，交棒端点继续对齐；
/// - 峰值刻意晚到（s ≈ 0.83）→ 过冲发生在行程**末端**（撞到目标后回弹），
///   而不是一起步就甩出去。
///
/// **`s` 必须按运动方向取**：去程（`collapse` 递增）用 `s = collapse`；
/// 返程（`collapse` 递减）必须用 `s = 1 − collapse`。否则同一个峰值会在返程
/// **初期**被越过，读起来是「刚离开二级页就弹一下」而不是「回到位再回弹」
/// （2026-11-28 用户反馈）。
double glassCapsuleBounceEnvelope(double s) {
  final double x = s.isFinite ? s.clamp(0.0, 1.0) : 0.0;
  if (x <= 0.0 || x >= 1.0) return 0.0;
  return math.sin(math.pi * math.pow(x, 2.2).toDouble());
}

/// 胶囊行程的过冲比例（占行程长度的比例）。
const double kGlassCapsuleOvershootFraction = 0.05;

/// 胶囊行程的过冲上限（dp）。
///
/// 行程越长绝对过冲越大，但观感上不该无限放大 —— 超过 24dp 就变成「甩出去」。
const double kGlassCapsuleMaxOvershootDp = 24.0;

/// 同排与堆叠是**同一个连续量**的两个端点，按 Dock 收起进度 `collapse` 插值
/// —— 和二选一相比，push 二级页 / 滚动收起时胶囊不会横向瞬移。
class GlassCapsuleSlot {
  const GlassCapsuleSlot({
    required this.row,
    required this.wide,
    required this.left,
    required this.width,
    required this.bottomOffset,
    required this.discLeftInSlot,
  });

  /// 本槽位是否处于同排形态（**收起进度口径**：`collapse < 1`）。
  ///
  /// 只用于「拖拽 / 停靠位是否失效」这类语义判断；**摆位判据请用 [wide]**。
  final bool row;

  /// 槽位几何是否**完整接管**了可见本体（横屏玻璃且胶囊在场）。
  ///
  /// 为真时 `left / width / bottomOffset` 已把可见几何定死，调用方必须原样
  /// 采用、不再叠自己的内边距；也为真时 [row] 才可能为真。
  ///
  /// **为什么摆位不能用 [row]**：`collapse` 一旦到 1，`row` 翻 false，调用方
  /// 若据此切回全宽就丢掉两侧各 16dp 内缩 —— 末帧硬跳 32dp 的来源。
  final bool wide;

  /// 槽位左缘（屏幕坐标）。
  final double left;

  /// 槽位宽（= 展开态胶囊可见宽）。
  final double width;

  /// 槽位底边距屏幕底的距离（dp）。卡片内**不再**叠加 SafeArea 底部净空。
  final double bottomOffset;

  /// 收起为圆盘时圆盘在槽位内的左缘（0 .. width − 64）。
  final double discLeftInSlot;
}

/// 胶囊卡片自身的底部内边距（dp）。
///
/// 宿主 `SafeArea` 里那句 `Padding(16, 0, 16, 12)` 的 12。它**已经在**卡片
/// 内部把可见本体往上抬了这么远，所以槽位的 `bottomOffset` 只需表示「卡片
/// 容器底边距屏幕底」，可见本体的实际底距 = `bottomOffset +
/// kGlassCapsuleRestGap`。
///
/// 交棒端点（`resolveCapsuleBodyRect`）算的是**可见本体**，故它那边要显式加上
/// 这 12；槽位这边不能重复加。
const double kGlassCapsuleRestGap = 12.0;

/// 求悬浮播放器槽位几何。
///
/// [collapse]：Dock 收起进度（0 = 完整在场 → 同排；1 = 已让位 → 堆叠）；
/// [dockBase]：背包停靠位折算系数（0 = 左、0.5 = 中、1 = 右），避免本文件
///   依赖 `responsive_layout.dart` 的枚举（那边要 import 本文件，反向依赖成环）；
/// [maxTrackWidth]：堆叠端的胶囊宽度上限（0 = 不限，口径同
///   `SecondaryMiniPlayer` 的 `isPadLayout ? discTrackMaxWidth : 0`）；
/// [row]：同排几何。不传时用 [glassRowFor] 取（壳层发布的那一份）；
/// [dockRaise]：Dock 当前实际抬升量（`resolveGlassDockRaise` 的结果，0 = Dock
///   不在场）。堆叠端底距取 `max(dockRaise, safeBottom + kGlassCapsuleRestGap)`：
///   Dock 在场时 raise 主导（槽位高恒大于净空，逐值不变）；Dock 不在场时 raise
///   为 0，落到下限 —— 这正是二级路由上胶囊被 Taskbar 压住的成因，见
///   [kGlassCapsuleRestGap]。
/// [bounce]：是否为横向行程加「缓入 + 末端超出回弹」（见 [glassCapsuleTravelShape]
///   与 [glassCapsuleBounceEnvelope]）。默认 false = 纯线性，既有调用方逐值不变。
/// [ascending]：收起进度此刻是否在**递增**（去程）。只在 [bounce] 下生效，
///   决定回弹包络取 `t` 还是 `1 − t`，从而保证过冲永远发生在行程**末端**。
///
/// 非玻璃 / 非宽屏时 `row` 恒 false，结果与改动前的堆叠公式逐值相等。
GlassCapsuleSlot resolveGlassCapsuleSlot({
  required Size screen,
  required int dockCount,
  required double safeBottom,
  required double collapse,
  required double dockBase,
  required double maxTrackWidth,
  GlassWideRowGeometry? row,
  double? dockRaise,
  bool bounce = false,
  bool ascending = true,
  double discDiameter = BottomChromeDimens.discDiameter,
}) {
  // 同排几何要先算：堆叠端的底距下限取决于「卡片是否自带底部内边距」。
  final GlassWideRowGeometry rowGeo = row ?? glassRowFor(
    screen: screen,
    dockCount: dockCount,
    safeBottom: safeBottom,
    maxCapsuleWidth: maxTrackWidth,
  );

  // —— 堆叠端（既有口径，逐值保留）——
  final double stackedTrack =
      (screen.width - kGlassRowSideInset * 2).clamp(0.0, screen.width);
  final double stackedWidth = (maxTrackWidth > 0 && maxTrackWidth < stackedTrack)
      ? maxTrackWidth
      : stackedTrack;
  final double stackedLeft;
  if (stackedWidth >= screen.width - 1e-6) {
    stackedLeft = 0.0;
  } else {
    // 停靠位决定整条轨道贴哪一侧（真身 Align bottomLeft/Center/Right 的几何）。
    final double slack = screen.width - kGlassRowSideInset * 2 - stackedWidth;
    final double base = dockBase.clamp(0.0, 1.0);
    stackedLeft = kGlassRowSideInset + slack * base;
  }
  final double stackedMaxDx = (stackedWidth - discDiameter).clamp(
    0.0,
    stackedWidth,
  );
  final double stackedDiscDx = stackedMaxDx * dockBase.clamp(0.0, 1.0);
  // 堆叠端的**静止底距下限**：胶囊自身的 `padding.bottom` 在玻璃态被清零
  // （防双抬升，见宿主的说明），系统净空必须由槽位给出，否则胶囊贴屏幕底边
  // 被导航条压住。
  //
  // **两种卡片形态的内边距不同，下限也不同**：
  // - 宽屏玻璃（[GlassCapsuleSlot.wide]）：卡片 `padding` 被清零以精确对齐
  //   Dock，可见本体没有那 12dp，故这里要连 [kGlassCapsuleRestGap] 一起给；
  // - 竖屏玻璃：卡片仍带 `Padding(16, 0, 16, 12)`，12dp 已在卡片内部生效，
  //   这里只给 safeBottom（多给就是双份）。
  final bool wide = rowGeo.active;
  final double stackedFloor = wide
      ? safeBottom + kGlassCapsuleRestGap
      : safeBottom;
  // Dock 在场的抬升量（0 = 不在场）。取 max 而不是直接替换：raise 从槽位高
  // 连续衰减到 0 的过程中，一旦低于下限就停在平台上，视觉上「沉到底就停」，
  // 既不会跳变、也不会沉到净空以下。
  final double raise = (dockRaise != null && dockRaise.isFinite && dockRaise > 0)
      ? dockRaise
      : 0.0;
  final double stackedBottom = raise > stackedFloor ? raise : stackedFloor;

  if (!rowGeo.active) {
    return GlassCapsuleSlot(
      row: false,
      wide: false,
      left: stackedLeft,
      width: stackedWidth,
      bottomOffset: stackedBottom,
      discLeftInSlot: stackedDiscDx,
    );
  }

  final double t = collapse.isFinite ? collapse.clamp(0.0, 1.0) : 0.0;
  // 横向行程的插值进度。默认线性（既有行为，逐值不变）；[bounce] 时换成
  // 「缓入基础曲线 + 末端回弹包络」。
  //
  // `Cubic(0.65, 0, 0.35, 1)` 关于中点对称（f(1−x) = 1−f(x)），故去程/返程
  // 共用同一条曲线即可 —— 返程的滞后感与去程严格镜像，不需要另设反曲线。
  final double travel = bounce ? glassCapsuleTravelShape(t) : t;
  double lerp(double a, double b) => a + (b - a) * travel;

  double left = lerp(rowGeo.clusterLeft, stackedLeft);
  double width = lerp(rowGeo.capsuleWidth, stackedWidth);
  if (bounce) {
    // 回弹量按**行程长度**折算，且有绝对上限（长行程不会甩飞）。
    final double leftDelta = stackedLeft - rowGeo.clusterLeft;
    final double widthDelta = stackedWidth - rowGeo.capsuleWidth;
    final double travelLen = math.max(leftDelta.abs(), widthDelta.abs());
    final double bump = math.min(
      kGlassCapsuleMaxOvershootDp,
      travelLen * kGlassCapsuleOvershootFraction,
    );
    // **包络的进度按运动方向取**，过冲才会发生在「撞到目标之后」：
    // - 去程（[ascending]）：s = t，峰值落在 t ≈ 0.83，即接近堆叠端时越过它；
    // - 返程：s = 1 − t，峰值落在 t ≈ 0.17，即接近同排端时越过它。
    // 若返程仍用 s = t，峰值会在**刚离开二级页**时就到来，读起来是「一起步
    // 就弹一下」而不是「回到位再回弹」（2026-11-28 用户反馈）。
    final double s = ascending ? t : 1.0 - t;
    final double env = glassCapsuleBounceEnvelope(s);
    // 过冲方向 = **行程方向**再往外推一格。返程的行程方向与 [leftDelta] 相反，
    // 故符号要整体取反，否则那一下变成「往回拽」而不是「冲过头」。
    final double dir = ascending ? 1.0 : -1.0;
    // **只给真正有行程的方向加过冲**：横排形态下 Pad 的可见宽两端都是 400dp
    // （同排 400 → 堆叠限宽 400），宽度根本没有行程，硬加就会让宽度自己胀
    // 出去再缩回来 —— 读起来是「胶囊鼓了一下」，不是回弹。
    if (leftDelta.abs() > 0.5) {
      left += dir * (leftDelta > 0 ? 1.0 : -1.0) * bump * env;
    }
    if (widthDelta.abs() > 0.5) {
      width += dir * (widthDelta > 0 ? 1.0 : -1.0) * bump * env;
    }
    // 过冲可能把几何推出屏幕，必须收口（宽度先收，左缘再按宽度收）。
    width = width.clamp(0.0, screen.width);
    left = left.clamp(0.0, math.max(0.0, screen.width - width));
  }

  return GlassCapsuleSlot(
    // [row] 仍按**原始**收起进度判定（过冲后 travel 可能 > 1，不能反过来
    // 改变几何分支）。
    row: t < 1.0,
    wide: true,
    left: left,
    width: width,
    // **竖直方向恒不动**：横排形态下胶囊的底边贴在 Dock 药丸的底边基线上，
    // Dock 沉下去时它原地不动。绝不能按 `t` 插值 —— `stackedBottom` 里含
    // `raise`（= 槽位高 ×(1−collapse)，从 91 衰减到 0），与插值相乘会形成
    // 「先抬到 ~50 再落回」的驼峰，就是用户看到的「向上跳一下」。
    //
    // 恒取 `max(同排基线, 当前系统净空)`：
    // - 同排基线 = `max(21, 计算时的手势条)`，与 Dock 药丸底边齐平；
    // - 再与**当前** safeBottom 取大，保证转屏 / 二级路由（`glassDockRowSlot`
    //   可能是壳层上一次发布的旧值）时仍不被 Taskbar 压住。
    // 两者都与 `collapse` 无关，故整个行程零垂直位移。
    bottomOffset: math.max(rowGeo.bottomMargin, safeBottom),
    discLeftInSlot: lerpLinear(0.0, stackedDiscDx, travel),
  );
}

/// 朴素线性插值（回弹不作用于竖直方向与圆盘横移的基数）。
double lerpLinear(double a, double b, double t) => a + (b - a) * t;
