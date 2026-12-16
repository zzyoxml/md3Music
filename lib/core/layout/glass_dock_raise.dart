/// 液态玻璃模式下的**抬升量**取值规则（壳层 Dock 槽位高 × 未收起比例）。
///
/// **为什么需要它**：玻璃 Shell 的 body 延伸到悬浮 Dock 之下（`Scaffold.extendBody`），
/// 悬浮播放器必须被抬高一整段 Dock 槽位高，否则胶囊会被 Dock 压住（Dock 自身带
/// 左右 21dp 内缩与 8dp 投影空间，见 `responsive_layout.dart` 的 [glassDockSlotHeight]
/// 与 [_buildGlassDock]）。这段抬升本身是**随 Dock 收起的进度连续衰减的量**：
///
/// ```
/// 抬升 = dockSlotHeight × (1 − collapse)，collapse ∈ [0, 1]
/// ```
///
/// **不能写成布尔二选一**（旧实现 `hasBottomChrome ? glassDockSlotHeight : 0`
/// 踩过的两个帧间跳变点）：
/// - **路由转场末端**：底栏槽位在收起进度到达 1 的那一帧整帧移除，胶囊从抬升位
///   瞬跳回 0 —— 用户看到"先向上悬停、再向下跳落"；
/// - **滚动跟手收起**：松手吸附到位的瞬间同样整段下落。
///
/// 取连续量后，胶囊始终贴在 Dock 槽位顶边上方，Dock 沉出屏幕它就同速沉下去，
/// 路由转场 / 滚动跟手 / 松手吸附三种来源统一平滑。
library;

import 'package:flutter/widgets.dart';

import '../glass/glass_mode.dart';
import 'bottom_chrome_dimens.dart';
import 'bottom_chrome_scope.dart';
import 'glass_wide_row.dart';
import 'responsive_layout.dart';

/// 系统真实底部净空（dp）—— **稳定读数**，不随底栏显隐 / 宿主预留而变。
///
/// 只取 `viewPadding.bottom`，理由：
/// - `padding.bottom` 会被两件事改写，都不是"系统净空"：
///   ① `Scaffold(bottomNavigationBar: …)` 在底栏**在场**时把 body 的
///   `padding.bottom` 整段移除（变 0）；底栏一移除又整段补回；
///   ② 宿主 `SecondaryMiniPlayerHost` 会为胶囊预留再注入 `+76`。
/// - `viewPadding.bottom` 是系统 inset 本体，`SafeArea` / `Scaffold` /
///   `MediaQuery.removePadding` 都不会动它 —— 唯一稳定的读数。
///
/// **旧写法 `padding > viewPadding ? viewPadding : padding` 的坑**
/// （2026-11-28 报障）：底栏在场时它读到 **0**，于是胶囊的静止下限也是 0。
/// 竖屏上划收起底栏时胶囊一路沉到屏幕底边、被底部导航栏压住；槽位移除那一帧
/// `padding.bottom` 突然补回真实净空，下限从 0 跳到 48dp —— 胶囊瞬移。
///
/// 与旧写法**只在 `padding < viewPadding` 时不同**（即上面那个"padding 被移除"
/// 的情形，正是要修的）：`padding > viewPadding`（被预留撑大）取 viewPadding、
/// `padding == viewPadding` 两者相等，其余分支逐值不变。Windows 上
/// `viewPadding` 为 0（旧写法同样取到 0），回落 21dp 由调用方的 `max(21, …)` 负责。
double glassSystemBottomInset(MediaQueryData mq) {
  final double vp = mq.viewPadding.bottom;
  return vp.isFinite && vp > 0 ? vp : 0.0;
}

/// 非玻璃悬浮胶囊专用的**平滑底部净空**（dp）。
///
/// 背景：壳层为省帧（`ResponsiveScaffold._bottomInsetProgress`）把 body 的
/// `MediaQuery.padding.bottom` 在滚动跟手期间做成**阶跃**——跟手恒 0、collapse
/// 到 1 才补回系统 inset。非玻璃胶囊卡片的 `SafeArea` 读的正是这个值，于是
/// 上划收起时胶囊一路沉到屏幕底边、被导航栏压住，末帧 inset 突然补回 →
/// 瞬移（2026-11-28 报障，关闭液态玻璃后仍复现）。
///
/// 修法：`max(ambient, systemInset × collapse)` —— 两条路径**各取所需**：
/// - **路由转场**：壳层本来就按 `collapse` 逐帧补 inset（ambient =
///   `viewPadding × collapse`），与理想值相等 → 取 max 后逐值不变，零回归；
/// - **滚动跟手**：ambient 被壳层刻意钉在 0（直到 collapse=1 才跳变），
///   理想值 `viewPadding × collapse` 更大 → 取它，末帧不再瞬移；
/// - **应用级宿主**（ambient 恒 = viewPadding）：理想值 ≤ ambient → 逐值不变。
///
/// 端点也逐值守恒：`collapse=0` → ambient，`collapse=1` → 完整 systemInset。
/// 非有限输入一律按 0 处理，不把 NaN 传进几何。
double resolveSmoothBottomInset({
  required double ambientPadding,
  required double systemInset,
  required double collapse,
}) {
  final double vp = systemInset.isFinite && systemInset > 0 ? systemInset : 0.0;
  final double ambient =
      ambientPadding.isFinite && ambientPadding > 0 ? ambientPadding : 0.0;
  final double t = collapse.isFinite ? collapse.clamp(0.0, 1.0) : 0.0;
  final double ideal = vp * t;
  return ambient > ideal ? ambient : ideal;
}

/// 求当前悬浮播放器底部 UI 应避让的高度（dp）。
///
/// 供被悬浮胶囊（及其下方的玻璃 Dock）压住的页面底部元素 / 玻璃弹层使用：
/// - 玻璃关、TV / 桌面、悬浮播放器总开关关 → 0，逐像素回落现状；
/// - 玻璃开且有悬浮胶囊时，返回 [resolveGlassDockRaise] 的连续抬升量；
///   [includeCapsule] 为 true 时再叠加胶囊自身高度
///   [BottomChromeDimens.discReservedBottom]。
///
/// **[includeCapsule] 的前提是胶囊真的悬在消费方之上**：壳层宿主把胶囊悬在
/// 内层导航器之上，页面列表类消费方与推在内层导航器的弹层天然满足；推在
/// 根导航器上的弹层（播放页等根路由页）会盖住胶囊，胶囊项必须归零 ——
/// 判定见 `glass_sheet.dart` 的 `capsuleOverSheet`（弹层导航器身份 +
/// 胶囊可见条件），调用方先判再传，勿无条件传 true。
///
/// [context] 必须是**能看到 BottomChromeScope 的调用方页面 context**（壳层
/// 内部）。弹层 route 的 context 不在该 scope 内、读到的 collapse 恒为 1
/// （→ 抬升归零），务必在 `_showGlassSheet` 这类调用点取值后传进去。
double floatingPlayerBottomAvoidance(
  BuildContext context, {
  bool includeCapsule = false,
}) {
  if (!(kLiquidGlassSupported && kLiquidGlassEnabled.value)) return 0.0;
  // 悬浮条总开关关闭（或 TV/桌面）时没有胶囊，不需要避让。
  if (!kSecondaryPlayerEnabled.value) return 0.0;
  // 宽屏同排（玻璃 + 宽 > 高）：胶囊与 Dock 并排坐在同一段槽位里，页面只需要
  // 按 `MediaQuery.padding.bottom`（= Dock 槽位高）避让**一次**。再叠一份抬升
  // 或胶囊高就是双份空白（列表底部露出一整条空带）。
  if (glassWideRowActive(MediaQuery.sizeOf(context))) return 0.0;
  // 快照读数（getElementFor… 不建依赖）：本函数既会在 build 里调用，也会在
  // 弹层 onTap 这类事件回调里调用；后者用 dependOn… 会在 debug 下触发断言。
  final BottomChromeState chrome = BottomChromeScope.collapseStateOf(context);
  final double collapse = chrome.animation?.value ??
      (chrome.hasBottomChrome ? 0.0 : 1.0);
  final double raise = resolveGlassDockRaise(
    glassShell: true,
    chromeCollapse: collapse,
    dockSlotHeight: glassDockSlotHeight,
  );
  return includeCapsule
      ? raise + BottomChromeDimens.discReservedBottom
      : raise;
}

/// 求当前应施加给悬浮元素的**玻璃 Dock 抬升量**（dp）。
///
/// [glassShell]：当前是否处于玻璃 Shell（`kLiquidGlassSupported &&
/// kLiquidGlassEnabled.value`）；非玻璃（含 TV、桌面布局等一切不渲染 Dock 的
/// 路径）恒返回 0。
///
/// [chromeCollapse]：底栏收起进度（消费方从 [BottomChromeScope] 读：快照
/// `chromeCollapseOf` 或逐帧订阅源 `collapseProgress`，两者是同一份进度的
/// 两种交付方式）。0 = Dock 完整在场，1 = 已完全让位。
///
/// [dockSlotHeight]：壳层 Dock 完整槽位高（`glassDockSlotHeight`，由
/// `_buildGlassDock` 在 Dock 挂载时写入）。
/// **注意 0 的含义**：抬升 0 不表示"贴屏幕底边"，只表示"Dock 没有把胶囊顶上去"。
/// 胶囊在静止态仍需离底一段（系统的 Taskbar / 手势条）。二级路由没有
/// `BottomChromeScope`、兜底就是 0，故「静止底距下限」由调用方另给
/// （`glass_wide_row.dart` 的 `kGlassCapsuleRestGap` + 系统净空）—— 本函数只
/// 负责"被 Dock 顶起来多少"，不负责"至少要离底多远"。
double resolveGlassDockRaise({
  required bool glassShell,
  required double chromeCollapse,
  required double dockSlotHeight,
}) {
  if (!glassShell) return 0.0;
  // Dock 已完全让位（槽位移除后 dockSlotHeight 可能仍是历史值）：不必再抬。
  final double t =
      chromeCollapse.isFinite ? chromeCollapse.clamp(0.0, 1.0) : 0.0;
  if (t >= 1.0) return 0.0;
  if (!dockSlotHeight.isFinite || dockSlotHeight <= 0) return 0.0;
  return dockSlotHeight * (1.0 - t);
}