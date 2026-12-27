import 'package:dpad/dpad.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
// prism 的公开 barrel（prism_ui.dart）不导出 Glyph 体系，图标 widget 只能从
// icons/glyph_icon.dart 取（与 glass_tab_glyphs.dart 的 Glyph 同理）。
import 'package:prism_ui/icons/glyph_icon.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';

import '../build_flags.dart';
import '../platform_capabilities.dart';
import 'bottom_chrome_dimens.dart';
import 'bottom_chrome_scope.dart';
import 'bottom_chrome_sink.dart';
import 'covered_navigation.dart';
import 'floating_nav_bar.dart';
import '../glass/glass_mode.dart';
import '../glass/glass_style.dart';
import '../glass/glass_tab_glyphs.dart';
import '../theme/motion_constants.dart';
import 'glass_dock_raise.dart';
import 'glass_sink_row.dart';
import 'glass_wide_row.dart';
import 'tv_nav_focus_bridge.dart';

import '../utils/app_haptics.dart';
import '../../providers/device_provider.dart';
import '../../providers/tab_config_provider.dart';
import '../../providers/theme_provider.dart';
import '../../widgets/glass/glass_controls.dart';

enum ScreenType { compact, medium, expanded }

/// 断点值 600dp。[getScreenType] 量的是**可用宽度**（横屏手机也会越过它），
/// [isPadLayout] 量的是**最短边**（只有真正的大屏设备才越过）。
const double compactBreakpoint = 600;
const double expandedBreakpoint = 840;
const double twoPaneBreakpoint = 1000;

/// 底栏（竖屏 NavigationBar）收起 / 展开时长。
///
/// 与「二级页面 push/pop」转场同时开始（路由变化经 post-frame 上报、比转场
/// 晚不到一帧）。
///
/// 这是一次性**转场**动画，与 AGENTS §10 约束的"常驻循环动效"不是一类
/// （同 `_CapsuleBounce` 的回弹、`SecondaryMiniPlayer._morph` 的弹簧），
/// 因此用 AnimationController 合规；而展开播放页时跟着手指走的那部分挂在既有
/// `playerExpansion` 帧源上（见 `BottomChromeSink`），不新增 Ticker / Timer。
///
/// **2026-11-28 由 260ms 放宽到 500ms**（用户反馈「动画太快」）。横屏玻璃形态下
/// 胶囊要走一段很长的横向行程（Pad 横屏可达 650dp+），260ms 内跑完读起来是
/// 「啪一下到位」，缓入与回弹都没有呼吸空间。
const Duration kBottomChromeToggleDuration = Duration(milliseconds: 500);

/// prism `NavigationDock` 外层预留的投影空间（dp）。
///
/// Dock 的根盒子高度 = `8 + NavigationDock.heightOf + max(21, 手势条)`：
/// 顶上 8dp 是给它柔和投影留的位（库内私有 `_shadowRoom`，未导出）。
/// 玻璃底栏的槽位高度必须按这个完整高度给，否则 `BottomChromeSlot` 的硬裁
/// 会切掉底部 8dp、把「底边距 = max(21, 手势条)」压成 13dp。
const double _kDockShadowRoom = 8.0;

/// 滚动跟手收起的**松手吸附**时长。
///
/// 只有「手指松开 → 落到最近端点」这一段走这条动画；拖动期间由手指 1:1 推进，
/// 不经过任何时长。取 180ms（比 260ms 的转场收起短）：吸附的位移通常只剩几十 dp，
/// 再用转场那档时长会读成「手都松了底栏还在慢慢爬」。曲线仍复用底栏组的
/// `chromeSinkEasing` / `chromeRiseEasing`，收展语汇与转场一致。
const Duration kScrollCollapseSettleDuration = Duration(milliseconds: 180);

/// 所有窗口形态按局部可用宽度求值，独立于桌面布局开关。
bool usesNavigationRail(double width) => width >= compactBreakpoint;
bool usesTwoPane(double width) => width >= twoPaneBreakpoint;

/// 手機直向是否用懸浮底欄的版面。
///
/// 「二級頁隱藏底欄」開啟時底欄放在一級頁裡、由二級頁直接蓋住；關閉時底欄浮在
/// 所有頁面上方（[RootNavigation.kept]）。液態玻璃的 Dock 沒有後一種。
///
/// 平板與橫向仍走外層 Scaffold：那裡是側欄或雙欄，二級頁不會蓋滿整個畫面。
bool usesCoveredNavigation(BuildContext context) {
  if (kTvBuild) return false;
  if (!kHideNavBarOnSecondaryPages.value &&
      kLiquidGlassSupported &&
      kLiquidGlassEnabled.value) {
    return false;
  }
  final size = MediaQuery.sizeOf(context);
  return size.height > size.width &&
      !usesNavigationRail(size.width) &&
      !isDesktopLayout(context) &&
      !isPadLayout(context);
}

/// 横屏 NavigationRail 在「仅图标」模式下的槽位宽。
///
/// 原先固定 96dp，手机横屏上留白过多；56dp 为设置增量 0 时的手机默认宽，
/// 可容纳 40dp 选中胶囊与 24dp 图标，并比最初的 48dp 多 8dp 呼吸空间。
const double kNavigationRailIconOnlyWidth = 56.0;

/// 横屏 NavigationRail 显示文字时的槽位宽（保留原尺寸，避免标签挤压/溢出）。
const double kNavigationRailLabeledWidth = 96.0;

/// 横屏 rail 选中胶囊宽（仅 rail 使用；底部 NavigationBar 仍为 64dp）。
const double kNavigationRailIndicatorWidth = 40.0;

/// 横屏 NavigationRail 槽位宽的默认档（首次布局回填前的占位）。
const double kNavigationRailDefaultWidth = kNavigationRailLabeledWidth;

/// 横屏 rail 与内容区之间的分隔线占位宽（`VerticalDivider(thickness: 1,
/// width: 1)`，见 `_buildRailLayout`）。
const double kNavigationRailDividerWidth = 1.0;

/// 横屏 rail 布局下内容区左缘的保留宽度（rail 槽位 + 分隔线，实测值）。
///
/// rail 本体挂在 `ResponsiveScaffold` 子树内，形变浮层挂在 Navigator 之上（树外），
/// 宽度没法经 InheritedWidget 传递 —— 由 [_MeasureWidth] 实测回填（`onWidth`
/// 回调里与本 State 的 `_railWidth` 一并写入），布局外的端点解析消费方读这份
/// 全局值。未布局前回落到默认档（[kNavigationRailDefaultWidth] + 分隔线）。
double navigationRailReservedWidth =
    kNavigationRailDefaultWidth + kNavigationRailDividerWidth;

/// 液态玻璃悬浮 Dock 的槽位高度（dp），由 [_buildGlassDock] 逐次构建写入。
///
/// 悬浮播放器挂在 body 内，量不到 Scaffold 底栏槽位的真实几何（body 的
/// `MediaQuery.padding.bottom` 在底栏收起动画里会跟着变，且 Dock 高度还含
/// 21dp 边距与 8dp 投影空间）。由 Dock 自己写入、播放器直接读，两边同一份数值，
/// 胶囊才能稳定停在 Dock 上方而不是压在它身上。
double glassDockSlotHeight = 0.0;

ScreenType getScreenType(double width) {
  if (width < compactBreakpoint) return ScreenType.compact;
  if (width < expandedBreakpoint) return ScreenType.medium;
  return ScreenType.expanded;
}

/// 当前是否使用 Pad（大屏）布局：分栏播放器、网格列数偏好、居中大弹窗等。
///
/// [DeviceType.auto] 按**有效视口**最短边判定，而不是设备物理 dp：
/// 「显示大小」（[DisplayScaleScope]）调大后可用逻辑区随之变小，原生同样会跌出
/// sw600dp 资源桶、切回手机布局。两边一致才不会出现"Pad 分栏挤在手机大小的
/// 视口里"。用户在设置里手动选了手机/平板时直接服从该选择。
bool isPadLayout(BuildContext context) {
  switch (context.read<DeviceProvider>().deviceType) {
    case DeviceType.auto:
      return MediaQuery.sizeOf(context).shortestSide >= compactBreakpoint;
    case DeviceType.phone:
      return false;
    case DeviceType.pad:
      return true;
  }
}

/// 是否启用手机专属的窄横屏 rail。
///
/// [isPad] 由 [isPadLayout] 按有效视口和用户覆盖设置计算；车机单独排除，
/// 因为车机可能复用手机的设备类型设置，却仍属于大屏/面板布局。
bool shouldUseCompactPhoneRail({
  required bool isAndroid,
  required bool isTv,
  required bool isLandscape,
  required bool isPad,
  required DeviceType deviceType,
  required bool carModeActive,
}) {
  final phoneLayout = switch (deviceType) {
    DeviceType.phone => true,
    DeviceType.pad => false,
    DeviceType.auto => !isPad,
  };
  return isAndroid &&
      !isTv &&
      isLandscape &&
      phoneLayout &&
      !carModeActive;
}

/// 桌面外壳（侧栏 + 顶部工具栏）总开关。
///
/// 由设置页「桌面布局」开关驱动、启动时从 `SettingsRepository.getDesktopModeEnabled`
/// 载入。**默认 false**：无论横竖屏都走常规响应式布局（[ResponsiveScaffold]）；
/// 用户手动开启后，无论横屏还是竖屏都强制使用桌面外壳。
///
/// 用全局 [ValueNotifier] 而非 Provider：因 [isDesktopLayout] 也会在返回键回调等
/// 非 build 上下文里被调用（`context.watch` 会抛异常），值型订阅更安全；顶层
/// `_MainLayout` 监听它触发整棵子树重建（与 `kCoverFlowImmersive` 同模式）。
final ValueNotifier<bool> kDesktopModeEnabled = ValueNotifier<bool>(false);

/// 内容双栏（master-detail）开关；关闭不影响侧栏导航。历史名
/// [kWindowsTwoPaneEnabled] 保留：开关现已三端通用（设置页「启用双栏布局」），
/// 非 Windows 由 main.dart 播种默认 true（宽屏双栏行为不回退），Windows 默认关。
final ValueNotifier<bool> kWindowsTwoPaneEnabled = ValueNotifier<bool>(false);

/// 悬浮播放器的进度指示开关（沿胶囊内缘包边一圈；收起成圆盘时即为其外圈进度环）。
///
/// 默认开启，宿主订阅后即时生效。
final ValueNotifier<bool> kSecondaryPlayerProgressEnabled =
    ValueNotifier<bool>(true);

/// 悬浮播放器整体透明度（0.2~1.0，默认完全不透明）。
final ValueNotifier<double> kSecondaryPlayerOpacity = ValueNotifier<double>(1.0);

/// 二级页面（及以后）是否收起底部导航栏（**默认 true = 隐藏**）。
///
/// 「二级页面」的认定只看**导航层级**：判据在 `responsive_shell.dart` 的
/// `_scheduleDepthReport`（中央栈是否有 push 出来的**页面**路由——`PopupRoute`
/// 弹层不算——∨ 双栏 tab 退化成单栏时详情面板是否独占整宽），由
/// `onSecondaryRouteChanged` 上报给主布局；**标题对齐不参与定级**。关闭后底栏浮在
/// 所有页面上方，播放条悬浮在它上方。
///
/// 只管竖屏底栏：横屏侧边 NavigationRail 在二级页面同样收起（同一个二级判定），
/// 但不受本开关影响。顶层 `_MainLayout` 监听它触发重建。
final ValueNotifier<bool> kHideNavBarOnSecondaryPages =
    ValueNotifier<bool>(true);

/// 主界面纵向滚动时是否让**底部导航栏跟手收起**（**默认开启**；液态玻璃下默认关闭）。
///
/// 开启后的行为：手指向上滑（内容向上滚、`scrollDelta > 0`）时底栏按位移距离
/// **线性**收起，手指向下滑时按同一比例展开；松手/惯性结束时吸附到最近端点
/// （<50% 复位、≥50% 收起、停在列表顶端恒复位）。**1:1 跟手是本开关的核心**
/// —— 拖动期间直接按 `位移 / 底栏槽位高` 推进进度，不做阈值触发、不插缓动，
/// 否则手指与底栏会脱节（详见 [ResponsiveScaffold] 的 `_applyScrollDelta`）。
///
/// 只管**竖屏底部 NavigationBar**：横屏侧边 NavigationRail、桌面外壳、TV 顶栏
/// 都不在本机制内（监听器只挂在 compact 分支的 body 上）。
///
/// 与 [kHideNavBarOnSecondaryPages] 那套**转场**收起相互独立：两者逐帧取较大值
/// 作为底栏的实际收起进度（见 [_ChromeCollapseProgress]），进二级页时转场收起
/// 优先、返回时滚动收起已复位，两条链路不会互相抵消。
final ValueNotifier<bool> kNavBarScrollCollapseEnabled =
    ValueNotifier<bool>(true);

/// 播放条是否在主界面纵向滚动时**下沉到屏幕底部**（**默认 true = 开启**）。
///
/// **只在液态玻璃下生效**（`kLiquidGlassSupported && kLiquidGlassEnabled`）：
/// 非玻璃形态的底部常驻条不参与本开关，行为与改动前一致。
///
/// 开启后：手指向上滑时玻璃 Dock 跟手收起，悬浮胶囊随之一路沉到屏幕底部
/// （胶囊槽位 `bottomOffset = max(dockRaise, safeBottom)`，`dockRaise` 随收起
/// 进度连续衰减到 0），两端补出「当前页 / 我的」两颗圆钮；向下滑 / 回顶时整体
/// 回升还原。
///
/// **与 [kNavBarScrollCollapseEnabled] 的关系**：两者任一为真都会启用底栏的
/// 滚动跟手收起（见 [ResponsiveScaffold] 的 `scrollCollapseEnabled` 入参），
/// 设置页与冷启动播种保证两者不会同时为真。**但胶囊是否跟随下沉不再取决于本
/// 开关**：玻璃态下胶囊跟随的是 Dock 的实际收起进度（谁触发的都一样），否则
/// 用旧开关触发收起时 Dock 沉走了、胶囊却停在原位，底部空出一大块
/// （2026-12-11 报障）。
final ValueNotifier<bool> kMiniPlayerScrollSinkEnabled =
    ValueNotifier<bool>(true);

/// 把「路由转场收起」与「滚动跟手收起」合成一条逐帧收起进度：**逐帧取较大值**。
///
/// 两位写入者互不覆盖 —— 任一方向在位就按它的进度渲染底栏，于是
/// 「二级页收起」与「上滑收起」可以同时成立而不会有一方把另一方顶回去。
/// 状态语义在这里没有消费方（消费方只读 [value]，按 spring-anchor 用法），
/// 故 [status] 恒报 [AnimationStatus.forward]，与
/// `Animation.fromValueListenable` 的同一取舍。
class _ChromeCollapseProgress extends Animation<double> {
  _ChromeCollapseProgress(this._route, this._scroll)
      : _merged = Listenable.merge(<Listenable>[_route, _scroll]);

  /// 路由转场收起（已套 `chromeSinkEasing` / `chromeRiseEasing`）。
  final ValueListenable<double> _route;

  /// 滚动跟手收起（**线性**，不加缓动：跟手期间进度必须与手指位移同比例）。
  ///
  /// 类型是 [ValueListenable] 而不是 [Animation]：这一位由
  /// [ScrollUpdateNotification] 直接写入（见 `_applyScrollDelta`），没有
  /// 状态机也不需要 `status`。
  final ValueListenable<double> _scroll;

  final Listenable _merged;

  @override
  void addListener(VoidCallback listener) => _merged.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      _merged.removeListener(listener);

  @override
  void addStatusListener(AnimationStatusListener listener) {
    // 恒定状态，无需回调。
  }

  @override
  void removeStatusListener(AnimationStatusListener listener) {
    // 恒定状态，无需回调。
  }

  @override
  AnimationStatus get status => AnimationStatus.forward;

  @override
  double get value =>
      _scroll.value > _route.value ? _scroll.value : _route.value;
}

/// 底欄收起進度：平時套曲線；由二級頁覆蓋時改為原值，才能逐幀跟著手指。
class _RouteHideProgress extends Animation<double>
    with AnimationWithParentMixin<double> {
  _RouteHideProgress(this.parent, this._curved, this._covered);

  @override
  final Animation<double> parent;
  final Animation<double> _curved;
  final bool Function() _covered;

  @override
  double get value => _covered() ? parent.value : _curved.value;
}

/// 悬浮播放器折叠态（圆盘）的停靠位。
enum SecondaryPlayerDockSide {
  left,
  center,
  right;

  /// 从持久化原始字符串解析；非法/为空返回 null（调用方回退默认值）。
  static SecondaryPlayerDockSide? tryParse(String? raw) {
    if (raw == null) return null;
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return null;
  }
}

/// 悬浮播放器折叠态圆盘的水平停靠位。
///
/// 拖拽松手吸附后写入并持久化；未持久化过时由启动装载按设备形态给默认值
/// （手机 [SecondaryPlayerDockSide.center]、Pad [SecondaryPlayerDockSide.right]）。
/// 全局通知器而非实例状态：每个页面的悬浮播放器各有独立 State，
/// 停靠位必须跨页面一致。
final ValueNotifier<SecondaryPlayerDockSide> kSecondaryPlayerDock =
    ValueNotifier<SecondaryPlayerDockSide>(SecondaryPlayerDockSide.center);

/// 是否使用「桌面音乐软件式」外壳（侧栏 + 顶部工具栏 + 中央内容 + 全宽底部
/// 播放栏）。
///
/// 全项目桌面化分支的**唯一判定源**。现由用户设置 [kDesktopModeEnabled] 决定，
/// 不再自动按方向/尺寸切换：
/// - 关闭（默认）→ 恒返回 false，无论横竖屏都用 [ResponsiveScaffold]
///   （竖屏底部导航栏、横屏侧边 [NavigationRail]）；
/// - 开启 → 恒返回 true，无论横竖屏都用桌面外壳。
///
/// 保留 [context] 形参仅为兼容既有调用点签名。
///
/// 液态玻璃模式优先于桌面外壳：玻璃底栏是底部悬浮 Dock，桌面外壳（侧栏）与
/// 悬浮播放器宿主都按「非桌面」分支走，否则平板上开了桌面布局会既没有 Dock、
/// 也没有悬浮播放器。
bool isDesktopLayout(BuildContext context) =>
    kDesktopModeEnabled.value &&
    !(kLiquidGlassSupported && kLiquidGlassEnabled.value);

/// 按容器**局部宽度**推导网格列数（计划 4.7 宽屏密度）。
///
/// 分栏 / 双栏会改变可用宽度，列数必须按面板内 [LayoutBuilder] 的局部宽度
/// 测量，而非全局 [MediaQuery]——否则窄详情/主列面板会塞进过多列。按每列
/// 目标宽度 [targetExtent] 均分，结果夹在 [min, max]。
int gridColumnsForWidth(
  double width, {
  double targetExtent = 200,
  int min = 2,
  int max = 6,
}) {
  if (width <= 0 || targetExtent <= 0) return min;
  final n = (width / targetExtent).floor();
  return n.clamp(min, max);
}

class ResponsiveLayout extends StatelessWidget {
  final WidgetBuilder compact;
  final WidgetBuilder? medium;
  final WidgetBuilder? expanded;

  const ResponsiveLayout({
    super.key,
    required this.compact,
    this.medium,
    this.expanded,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final screenType = getScreenType(constraints.maxWidth);
        switch (screenType) {
          case ScreenType.compact:
            return compact(context);
          case ScreenType.medium:
            return (medium ?? compact)(context);
          case ScreenType.expanded:
            return (expanded ?? medium ?? compact)(context);
        }
      },
    );
  }
}

class ResponsiveScaffold extends StatefulWidget {
  final List<NavigationDestination> destinations;
  final List<NavigationRailDestination> railDestinations;
  final List<NavigationDrawerDestination> drawerDestinations;
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final Widget body;
  final Widget? compactBody;
  final Widget? mediumBody;
  final Widget? expandedBody;
  final PreferredSizeWidget? appBar;
  final Widget? floatingActionButton;

  /// 为 true 时收起**竖屏底部 NavigationBar**（二级页面 / 封面流横屏沉浸）。
  ///
  /// 页面层级的认定见 `responsive_shell.dart` 的 `_scheduleDepthReport`（只看路由
  /// 深度与详情面板独占，不看标题对齐；口径同 [kHideNavBarOnSecondaryPages] 的说明），
  /// 用户侧开关见 [kHideNavBarOnSecondaryPages]（只作用于本参数，不影响横屏侧栏）。
  final bool hideNavigation;

  /// 为 true 时收起**横屏侧边 NavigationRail**（及分隔线）。
  ///
  /// null = 跟随 [hideNavigation]。主布局显式传"路由栈是否离开栈底"，让横屏
  /// 侧栏不受「二级页面隐藏菜单底栏」开关影响。
  final bool? hideRailNavigation;

  /// 主界面纵向滚动时是否让底部 NavigationBar **跟手收起**（默认 false）。
  ///
  /// 由主布局按全局开关 [kNavBarScrollCollapseEnabled] 传入；紧凑竖屏分支专用，
  /// 横屏 rail / TV 构建不参与（见 [_ResponsiveScaffoldState._scrollCollapseActive]）。
  final bool scrollCollapseEnabled;

  /// 横屏车机侧边面板专用：rail/compact 的形态判定改用整屏宽度而非本容器宽度。
  ///
  /// 侧边面板会把主界面压窄；若压到 600dp 以下，横屏本该用的 NavigationRail
  /// 会突然切成带底部 NavigationBar 的 compact 布局。页面仍按整屏高度布局，
  /// 底部一段就钻进底栏槽位被遮住。置 true 时保持横屏 rail 形态，底栏不再出现。
  /// 非车机路径恒 false，判定口径与改动前逐像素一致。
  final bool useFullWidthForBreakpoint;

  /// 横屏车机侧边面板专用：rail 布局也要消费底部系统栏（平板 Taskbar）安全区。
  ///
  /// 常规横屏由底部 MiniPlayer 承担底部留白；车机模式下 MiniPlayer 隐藏，
  /// 而 rail 分支原本 `SafeArea(bottom: false)`，列表底部就会钻到系统 Taskbar
  /// 下面。置 true 时按 `viewPadding.bottom` 留出完整净空（含 edge-to-edge
  /// 下不计入 padding 的那部分）；非车机路径恒 false，布局零变化。
  final bool reserveBottomInRail;

  /// 仅手机横屏启用窄 rail（默认 56dp + 40dp 胶囊）。
  ///
  /// 默认 false：Windows、Pad、车机/大屏与 TV 继续使用原 96dp rail 和 64dp
  /// 胶囊。调用方负责结合平台、设备类型与车机状态判定，布局层不自行按宽度
  /// 猜测，避免把大屏窗口误判成手机。
  final bool compactPhoneRail;

  /// 在当前平台默认 rail 宽度上的增量（dp），0 = 默认。
  final double railWidthAdjustment;

  /// 测试注入用；null 时按真实平台选择 Android / 便携版范围。
  final bool? railWidthAdjustmentIsAndroid;

  /// 玻璃**宽屏同排**形态下，当前是否真的渲染悬浮胶囊（有歌 + 非车机）。
  ///
  /// 只影响 `_buildGlassDock` 的横向布点：有胶囊时 Dock 让出左侧一段、整组居中
  /// （见 `glass_wide_row.dart`）；没胶囊时 Dock 独占一行、按自身自然宽居中，
  /// 不留下半行空白。竖屏 / 非玻璃恒不参与。
  final bool glassWideRowCapsulePresent;

  /// 二級頁覆蓋進度。有值且版面適用（見 [usesCoveredNavigation]）時，底欄交給
  /// 一級頁自己擺放（[RootNavigationScope]），不再掛在本 Scaffold 上。
  final ValueListenable<double>? secondaryCover;

  const ResponsiveScaffold({
    super.key,
    required this.destinations,
    required this.railDestinations,
    required this.drawerDestinations,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.body,
    this.compactBody,
    this.mediumBody,
    this.expandedBody,
    this.appBar,
    this.floatingActionButton,
    this.hideNavigation = false,
    this.hideRailNavigation,
    this.scrollCollapseEnabled = false,
    this.useFullWidthForBreakpoint = false,
    this.reserveBottomInRail = false,
    this.compactPhoneRail = false,
    this.railWidthAdjustment = 0,
    this.railWidthAdjustmentIsAndroid,
    this.glassWideRowCapsulePresent = false,
    this.secondaryCover,
  });

  @override
  State<ResponsiveScaffold> createState() => _ResponsiveScaffoldState();
}

class _ResponsiveScaffoldState extends State<ResponsiveScaffold>
    // TickerProviderStateMixin：State 持两个动画控制器（_chromeHide + _railHide），
    // SingleTicker 会抛 "multiple tickers were created"。
    with TickerProviderStateMixin {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 底栏收起进度：0 = 完整在场，1 = 已让位。
  ///
  /// 同源驱动四处：槽位高度与底栏下沉（`BottomChromeSlot`）、body 底部安全区
  /// 补偿（[_withAnimatedBottomInset]）、上报给播放条的净空口径
  /// （`BottomChromeScope.bottomChromeCollapse`）。
  late final AnimationController _chromeHide;

  /// 收起走 `chromeSinkEasing`（轻推起步、软着陆），展开走 `chromeRiseEasing`
  /// （平滑 ease-out、软着陆）—— 沉底利落、回升柔和，与常驻 MiniPlayer 的
  /// 收展走同一套运动语汇（见 `M3ExpressiveMotion` 底栏组注释）。
  late final Animation<double> _chromeHideCurve;

  /// 系统「减弱动态效果」：转场直接落端点、不播动画。
  ///
  /// 在 [didChangeDependencies] 里缓存（那里建立 MediaQuery 依赖合规），
  /// [didUpdateWidget] 用这份缓存值决定播动画还是直接落端点。
  bool _reduceMotion = false;

  /// 滚动跟手收起进度：0 = 完整在场，1 = 完全收起。
  ///
  /// **与 [_chromeHide] 严格区分**：[_chromeHide] 是「进出二级页面」这类**转场**
  /// 的 260ms 曲线动画；本进度是**跟手**量 —— 拖动期间直接由手指位移推进（线性、
  /// 无缓动），松手后走一段吸附动画落到 0/1。两者由 [_ChromeCollapseProgress]
  /// 逐帧取较大值合成实际收起进度，互不覆盖。
  ///
  /// 用 [ValueNotifier] 而不是第二个 [AnimationController]：
  /// - 拖动期间由 [ScrollUpdateNotification] 写入，**不经 AnimationController
  ///   的 tick**——跟手值由手指事件驱动，天然与 vsync 同步，不需要额外 Ticker；
  /// - 吸附动画（松手后）用 [_scrollSettle] 这一个复用控制器跑。
  ///
  /// **默认 0**：不滚动时底栏完整在场。
  final ValueNotifier<double> _scrollCollapse = ValueNotifier<double>(0.0);

  /// 松手 / 惯性结束后的吸附动画控制器（**单个复用**，不每次新建）。
  ///
  /// 只在 [_settleScrollCollapse] 里 forward，收敛即停（不常驻），符合
  /// AGENTS §10「驱动能停」。手指重新接管时由 [_cancelScrollSettle] 停住 ——
  /// 只 stop 不 dispose，下一段位移从停下的进度续接。
  late final AnimationController _scrollSettle;

  /// 当前吸附的补间（起点 = 手指松开时的进度，终点 = 0 或 1）。
  ///
  /// 在 [_settleScrollCollapse] 里重建；监听器只读它，因此跟手期间不参与。
  Animation<double>? _settleAnimation;

  /// 当前滚动轴上的可用槽位高度（dp），跟手换算的分母。
  ///
  /// = 底栏完整高度 + 系统手势条净空，与 [BottomChromeSlot.slotHeight] 同源。
  /// 由 [_buildCompactLayout] 每帧回填（只写字段、不 setState）——
  /// 文字档位切换 / 转屏后高度变化，下一次拖动自然按新值换算。
  double _scrollSlotHeight = 0.0;

  /// 本段拖动是否处于「跟手收起」的有效期（手指按下后首帧置 true，
  /// [ScrollEndNotification] 后置 false）。
  ///
  /// 用来挡住**非用户拖动**引起的滚动量（程序化 animateTo、列表首次布局的
  /// 尺寸修正、下拉刷新的回弹）：只有真手指拖动才应该推动底栏。
  bool _scrollDragActive = false;

  /// 滚动跟手是否生效（compact 分支 + 开关打开 + 非 TV + **竖屏**）。
  ///
  /// 三处消费（监听器挂载、[_applyScrollDelta] 早退、吸附目标解算）必须
  /// **同一判据**，故收口成 getter，不要在调用点各写一份条件。
  ///
  /// **只认竖屏**：横屏下底栏是贴底的一行（玻璃同排形态里它还与悬浮播放器
  /// 并排），页面上下滚动的语义完全变了 —— 滚动收起是「竖屏内容优先」的产物，
  /// 横屏照做只会让底栏无缘无故消失。用户实测反馈（2026-11-27）：开关打开时
  /// 横屏也必须保持底栏常驻。判据取 [MediaQuery.orientationOf]
  /// （`width > height` 即 landscape），与玻璃同排的判据同源。
  ///
  /// **底栏已被转场收起时不参与**（`hideNavigation`，即二级页面 / 沉浸态）：
  /// 那时坞位本来就没了，再叠一层滚动收起只会让胶囊被推到底、还冒出下沉行的
  /// 补位圆钮（用户 2026-12-11：二级页面不需要播放条下沉为胶囊）。进度会被
  /// [didChangeDependencies] / [didUpdateWidget] 的复位分支清回 0。
  bool get _scrollCollapseActive =>
      widget.scrollCollapseEnabled &&
      !widget.hideNavigation &&
      !kTvBuild &&
      MediaQuery.orientationOf(context) != Orientation.landscape;

  /// 横屏侧栏的滑出动画控制器/曲线（与竖屏底栏同规格、独立驱动，理由见
  /// initState 注释）。
  late final AnimationController _railHide;
  late final Animation<double> _railHideCurve;

  /// NavigationRail 的实测宽度（滑出槽位按它收缩）。由 [_MeasureWidth] 在
  /// 首次布局时回填，初始/兜底值见 [kNavigationRailDefaultWidth]；切换标签
  /// 模式时按是否仅图标重置基准。实测不触发 setState——槽位宽度在
  /// AnimatedBuilder builder 内逐帧重读字段，量到新值自动生效。
  double _railWidth = kNavigationRailDefaultWidth;

  /// 当前标签模式下、未加用户增量的 rail 实测宽。null 表示等待首次测量；
  /// 用户调整宽度时复用它，保证「0 = 平台默认」不是写死的近似值。
  double? _railBaseWidth;
  NavigationRailLabelType? _railLabelType;
  bool? _railNarrowPhone;
  double _railWidthAdjustment = 0;

  /// tv: 导航项焦点节点池，两个变体各一份（icon / selectedIcon），
  /// 在本 State 生命周期结束时统一 dispose。理由见 [_tvWrapNavIcon]。
  final Map<int, FocusNode> _navNodes = {};
  final Map<int, FocusNode> _navSelectedNodes = {};

  /// tv: 竖屏 NavigationBar 整项焦点节点池（每项 1 个）。
  ///
  /// 竖屏项是 icon + label 的整棵 [NavigationDestination]，随选中态稳定存在，
  /// 没有 selectedIcon 变体，故不像 [_tvWrapNavIcon] 那样分双池。
  /// 理由与释放同 [_navNodes]。
  final Map<int, FocusNode> _navItemNodes = {};

  /// 缓存的底栏 widget（**跨帧复用同一实例**）。
  ///
  /// 为什么必须缓存：[_buildCompactLayout] 由 `AnimatedBuilder(_collapse)` 逐帧
  /// 调用，若每帧现造一个 `NavigationBar`，则它内部的主题查表、Material、
  /// 5 个 destination 的 `_NavigationDestinationBuilder` / `InkWell` / 指示器
  /// 动画全部逐帧重建 —— 实测（极简 body、排除页面成本）**增量 9.12ms/帧**，
  /// 与「跟手要满帧」直接冲突。
  ///
  /// 缓存键 = 底栏内容真正依赖的输入（选中项 / 高度档位 / destinations 列表）。
  /// 三者不变时返回**同一个 Widget 实例**，`Element.updateChild` 走
  /// `child.widget == newWidget` 短路，整棵底栏子树不重建；变化时（切 tab、
  /// 设置页改标签档位、tab 配置变更）照常重建，胶囊回弹 / 选中态动画不受影响。
  ///
  /// 隐藏 [kTvBuild]：TV 的导航项每次 build 都要向 [TvNavFocusBridge] 重新登记
  /// 焦点节点（见 [_tvWrapNavItem]），缓存会跳过登记。TV 本就不参与滚动跟手，
  /// 这里直接不缓存，行为与改动前逐字节一致。
  Widget? _cachedNavBar;
  int? _cachedNavSelectedIndex;
  double? _cachedNavBarHeight;
  List<NavigationDestination>? _cachedNavDestinations;

  /// 实际呈现在屏幕上的底栏收起进度（转场收起 ∨ 滚动跟手收起，逐帧取大）。
  ///
  /// 两个 [AnimatedBuilder]（build 与 [_buildCompactLayout]）读它而不是直接读
  /// [_chromeHideCurve]，于是滚动跟手也能驱动同一套「槽位收缩 + 底栏下沉」。
  late final _ChromeCollapseProgress _collapse;

  @override
  void dispose() {
    kSecondaryRouteChanges.removeListener(_onSecondaryRouteChange);
    _scrollSettle.removeListener(_onScrollSettleTick);
    _scrollSettle.dispose();
    _scrollCollapse.dispose();
    _listenedCover?.removeListener(_onCover);
    _chromeHide.dispose();
    _railHide.dispose();
    for (final node in _navNodes.values) {
      node.dispose();
    }
    for (final node in _navSelectedNodes.values) {
      node.dispose();
    }
    for (final node in _navItemNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// 每个 tab 胶囊回弹动画的 key（竖屏 NavigationBar 用 icon，横屏
  /// NavigationRail 的 icon / selectedIcon 各占一个 key 槽位）。
  late List<GlobalKey<_CapsuleBounceState>> _bounceKeys;
  late List<GlobalKey<_CapsuleBounceState>> _selectedBounceKeys;

  /// tv: TV 首屏 autofocus 锚点只允许生效一次。
  ///
  /// 横屏 NavigationRail 的 icon / selectedIcon 是两个不同 GlobalKey 的
  /// `_CapsuleBounce`，选中态切换时二者整棵重挂载；若首项 DpadFocusable 的
  /// autofocus 常驻，tab 0 被切走再切回时新挂载的锚点会把焦点从别处抢回来。
  /// 首帧结束翻位（只被后续 build 读取，无需 setState），此后锚点不再请求
  /// 焦点。竖屏 NavigationBar 的 icon 元素跨选中态稳定存在、本就只挂载一次，
  /// 门控仅为两条路径行为一致。
  bool _tvNavAutofocusDone = false;

  @override
  void initState() {
    super.initState();
    // 首个 build 前就把进度定到端点：应用直接启动在二级页面时不播动画。
    _chromeHide = AnimationController(
      vsync: this,
      duration: kBottomChromeToggleDuration,
      value: widget.hideNavigation ? 1.0 : 0.0,
    );
    _chromeHideCurve = _RouteHideProgress(
      _chromeHide,
      CurvedAnimation(
        parent: _chromeHide,
        curve: M3ExpressiveMotion.chromeSinkEasing,
        reverseCurve: M3ExpressiveMotion.chromeRiseEasing,
      ),
      () => _covered,
    );
    // 横屏侧栏的滑出动画：与竖屏底栏同规格（同时长/同曲线），但**独立驱动**
    // ——rail 的显隐目标（hideRailNavigation ?? hideNavigation）允许与底栏
    // （hideNavigation）分叉（「二级页面隐藏菜单底栏」开关只作用于底栏），
    // 复用 _chromeHideCurve 会在分叉场景拿错进度。
    _railHide = AnimationController(
      vsync: this,
      duration: kBottomChromeToggleDuration,
      value: (widget.hideRailNavigation ?? widget.hideNavigation) ? 1.0 : 0.0,
    );
    _railHideCurve = CurvedAnimation(
      parent: _railHide,
      curve: M3ExpressiveMotion.chromeSinkEasing,
      reverseCurve: M3ExpressiveMotion.chromeRiseEasing,
    );
    // 吸附动画：复用同一个控制器（每个 tick 只写 [_scrollCollapse]）。
    // 初始值 0 = 底栏完整在场。
    _scrollSettle = AnimationController(
      vsync: this,
      duration: kScrollCollapseSettleDuration,
      value: 0.0,
    )..addListener(_onScrollSettleTick);
    // 合并进度：转场收起与滚动跟手收起逐帧取大（见 [_ChromeCollapseProgress]）。
    _collapse = _ChromeCollapseProgress(_chromeHideCurve, _scrollCollapse);
    _bounceKeys = _initBounceKeys(widget.railDestinations.length);
    _selectedBounceKeys = _initBounceKeys(widget.railDestinations.length);
    kSecondaryRouteChanges.addListener(_onSecondaryRouteChange);
    // tv: 首帧结束即关闭 TV 首屏 autofocus 锚点——autofocus 在首帧焦点结算
    // 时已生效（dpad 的 Dpad.restoreFocus 明确让位给 autofocus 项），后续
    // 重建读到 true 不再抢焦点。仅 TV 构建需要。
    if (kTvBuild) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _tvNavAutofocusDone = true;
      });
    }
  }

  /// 底欄目前放在一級頁裡（見 [ResponsiveScaffold.secondaryCover]）。
  bool _covered = false;

  /// 底欄改為浮在所有頁面上方，二級頁也看得到。
  bool _kept = false;
  ValueListenable<double>? _listenedCover;
  final GlobalKey _navBarKey = GlobalKey();
  RootNavigation? _rootNavigation;
  Object? _rootNavigationSignature;
  late final Animation<double> _scrollOnly = _ChromeCollapseProgress(
    kAlwaysDismissedAnimation,
    _scrollCollapse,
  );

  /// 播放器縮成圓形的進度：滑動收起與二級頁覆蓋取較大者。
  Animation<double>? _coverShrink;
  Animation<double>? get _playerShrink => _kept ? _scrollOnly : _coverShrink;

  /// 手機直向改用 M3E 懸浮底欄；液態玻璃有自己的 Dock，TV 有自己的頂欄。
  bool get _floatingNav =>
      !kTvBuild &&
      widget.secondaryCover != null &&
      !(kLiquidGlassSupported && kLiquidGlassEnabled.value);

  void _expandFromScroll() => _settleScrollCollapse(forceTarget: 0);

  void _onCover() {
    if (_covered && !_kept) _chromeHide.value = _listenedCover!.value;
  }

  /// 換頁時把滑走的底欄帶回來：新頁面不一定能滑動，不還原就找不回底欄。
  void _onSecondaryRouteChange() {
    if (_kept && _scrollCollapse.value > 0) _expandFromScroll();
  }

  void _syncCovered() {
    final cover = widget.secondaryCover;
    if (!identical(cover, _listenedCover)) {
      _listenedCover?.removeListener(_onCover);
      cover?.addListener(_onCover);
      _listenedCover = cover;
      _coverShrink = cover == null
          ? null
          : _ChromeCollapseProgress(cover, _scrollCollapse);
    }
    final next = cover != null && usesCoveredNavigation(context);
    final kept = next && !kHideNavBarOnSecondaryPages.value;
    if (next == _covered && kept == _kept) return;
    _covered = next;
    _kept = kept;
    _chromeHide.value = kept
        ? 0.0
        : next
        ? cover.value
        : (widget.hideNavigation ? 1.0 : 0.0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _syncCovered();
    // 转屏进横屏 / 开关关闭：竖屏那位的跟手收起失去载体（compact 分支不再构建、
    // 监听器不再挂载），进度若不归零，转回竖屏时底栏会带着「上次滚动的收起态」
    // 凭空消失。MediaQuery 变化会走到这里（[_reduceMotion] 已依赖它），是转屏
    // 唯一稳定的复位时机 —— 不能放在 build 里（写 notifier 会触达监听方）。
    if (!_scrollCollapseActive) {
      if (_scrollCollapse.value != 0.0) {
        _cancelScrollSettle();
        _settleAnimation = null;
        _scrollCollapse.value = 0.0;
        _scrollDragActive = false;
      }
    }
  }

  @override
  void didUpdateWidget(covariant ResponsiveScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncCovered();
    // 开关关闭 / 切到 TV：滚动那一位失去写入者，必须当场复位，否则底栏会停在
    // 收起位置（合并进度取较大值，[_chromeHide] 归零也救不回来）。
    if (!_scrollCollapseActive && _scrollCollapse.value != 0.0) {
      _cancelScrollSettle();
      _settleAnimation = null;
      _scrollCollapse.value = 0.0;
      _scrollDragActive = false;
    }
    // 进二级页面（hideNavigation 翻 true）：转场收起接管，底栏本来就会收到 1.0。
    // 此时若不清掉滚动那一位，它会在「滚着进二级页、再返回一级页」时带着旧值
    // 复活 —— 合并取大，底栏回到一级页仍然是收起的。返回方向同理（hideNavigation
    // 翻 false 时滚动位必须是干净的 0）。
    if (widget.hideNavigation != oldWidget.hideNavigation) {
      if (_scrollCollapse.value != 0.0) {
        _cancelScrollSettle();
        _settleAnimation = null;
        _scrollCollapse.value = 0.0;
        _scrollDragActive = false;
      }
    }
    if (widget.selectedIndex != oldWidget.selectedIndex &&
        _scrollCollapse.value > 0) {
      _expandFromScroll();
    }
    final count = widget.railDestinations.length;
    if (_bounceKeys.length != count) {
      _bounceKeys = _initBounceKeys(count);
      _selectedBounceKeys = _initBounceKeys(count);
    }
    if (!_covered && widget.hideNavigation != oldWidget.hideNavigation) {
      if (_reduceMotion) {
        _chromeHide.value = widget.hideNavigation ? 1.0 : 0.0;
      } else if (widget.hideNavigation) {
        _chromeHide.forward();
      } else {
        _chromeHide.reverse();
      }
    }
    // 横屏侧栏滑出：跟 rail 自己的显隐目标（可能与底栏分叉，见 initState 注释）。
    final bool hideRail = widget.hideRailNavigation ?? widget.hideNavigation;
    final bool oldHideRail =
        oldWidget.hideRailNavigation ?? oldWidget.hideNavigation;
    if (hideRail != oldHideRail) {
      if (_reduceMotion || kTvBuild) {
        _railHide.value = hideRail ? 1.0 : 0.0;
      } else if (hideRail) {
        _railHide.forward();
      } else {
        _railHide.reverse();
      }
    }
  }

  List<GlobalKey<_CapsuleBounceState>> _initBounceKeys(int count) {
    return List.generate(count, (_) => GlobalKey<_CapsuleBounceState>());
  }

  /// 滚动跟手：把这一笔滚动位移换算成底栏收起进度的增量。
  ///
  /// **1:1 跟手**是本机制的核心 —— 进度增量 = 位移 / 槽位高。手指向上滑 x dp，
  /// 底栏就收起 x / slotHeight（0~1）；向下滑则同比例展开。因此底栏顶缘与手指
  /// 的相对位置在拖动全程不变，读起来是「底栏被手指推着走」而不是「滑够阈值
  /// 就自动弹走」。**不要**在这里插缓动曲线或改成阈值触发：那会让手指与底栏
  /// 脱节（[M3ExpressiveMotion.chromeSinkEasing] 用于 260ms 转场，与跟手不是
  /// 一类，见 [_ChromeCollapseProgress] 的合并说明）。
  ///
  /// 方向约定（与 SecondaryMiniPlayerHost 的滚动收起同一口径）：
  /// - [delta] > 0 = 内容向上滚（手指上滑、浏览更靠后的内容）→ **收起**；
  /// - [delta] < 0 = 内容向下滚（手指下滑、往回翻）→ **展开**。
  ///
  /// 两处「不跟手」的边界：
  /// 1. **到顶恒展开**：pixels <= minScrollExtent 时直接把进度推向 0。用户已经
  ///    滚到头还继续下滑时，跟手会把差额全吞掉，底栏留在半空；到顶展开符合
  ///    「回到最新内容就该看见底栏」的预期；
  /// 2. **到底不额外处理**：到底继续上滑只是 OverscrollNotification（不进这里），
  ///    进度停在按下时的位置即可，硬把底栏推没会与回弹动画抢手感。
  void _applyScrollDelta(ScrollUpdateNotification n) {
    if (!_scrollCollapseActive) return;
    // 只认用户拖动产生的位移：程序化滚动（列表补批后的尺寸修正、animateTo、
    // 下拉刷新回弹）不该推动底栏。_scrollDragActive 只在
    // ScrollStartNotification.dragDetails 非空时置位（见 [_onScrollNotification]）。
    if (!_scrollDragActive) return;
    if (n.metrics.axis != Axis.vertical) return;
    final double delta = n.scrollDelta ?? 0.0;
    if (!delta.isFinite || delta == 0.0) return;
    final double slot = _scrollSlotHeight;
    // 槽位高还没回填（首帧前）或退化时不换算：除以 0 会得到 inf。
    if (!slot.isFinite || slot <= 0.0) return;

    // 跟手中：手指重新接管，未跑完的吸附立即让位（否则两股力互相拉扯）。
    _cancelScrollSettle();

    final double current = _scrollCollapse.value;
    // 到顶：无论方向，直接往展开推（见方法注释第 1 条）。
    if (n.metrics.pixels <= n.metrics.minScrollExtent) {
      _scrollCollapse.value = 0.0;
      return;
    }
    final double next = (current + delta / slot).clamp(0.0, 1.0);
    if (next == current) return;
    _scrollCollapse.value = next;
  }

  /// 滚动开始 / 更新的通知入口（只认纵向滚动，嵌套横向滚动不吃）。
  bool _onScrollNotification(ScrollNotification n) {
    if (!_scrollCollapseActive) return false;
    if (n.metrics.axis != Axis.vertical) return false;
    // 不能按 [ScrollNotification.depth] == 0 过滤：depth 统计的是冒泡路线经过的
    // **Viewport** 个数，而 TabBarView/PageView 这类横分页器本身就是一个 Viewport，
    // 夹在「tab 内纵向列表 → 壳层监听」中间，会把页面的纵向滚动通知一律抬成
    // depth=1。按 depth 过滤会让我的收藏 / 本地音乐 / 搜索等一切以 TabBarView 为
    // 主体的主界面永远收不起底栏（2026-11-20 用户实测反馈）。
    //
    // 分页器**自身**的翻页通知 metrics.axis 恒为横向，在上面的 axis 判定处已被拦下；
    // 卡片内嵌的横向轮播同理。所以这里只管纵向：页面主体纵向滚动跟手收起，
    // 嵌套纵向列表同样计入浏览位移（位移方向仍由 [_applyScrollDelta] 的到顶/
    // clamp 语义兜底，不会反向推动底栏）。
    if (n is ScrollStartNotification) {
      // dragDetails 非空 = 手指拖动起手；空 = 程序化滚动/惯性延续，不重置状态。
      if (n.dragDetails != null) _scrollDragActive = true;
      return false;
    }
    if (n is ScrollUpdateNotification) {
      _applyScrollDelta(n);
      return false;
    }
    if (n is ScrollEndNotification) {
      // 手指已离开：收尾吸附到最近端点（见 [_settleScrollCollapse]）。
      // 只有真的拖动过才需要吸附，静止态不启动任何动画。
      if (_scrollDragActive) {
        _scrollDragActive = false;
        _settleScrollCollapse();
      }
      return false;
    }
    return false;
  }

  /// 取消未跑完的吸附动画（手指接管时调用）。
  ///
  /// 只 `stop()` 不 dispose：吸附由复用的同一个控制器驱动（见 [_scrollSettle]），
  /// 停在当下值后由下一笔位移直接续接，避免每次起手都新建/销毁 Ticker。
  void _cancelScrollSettle() {
    if (_scrollSettle.isAnimating) _scrollSettle.stop();
  }

  /// 吸附动画逐帧回调：把补间值写进 [_scrollCollapse]。
  ///
  /// 用常驻监听 + 可替换的 [_settleAnimation]（而不是每次吸附 add/remove
  /// 闭包）：监听器只有一个，跟手期间 [_settleAnimation] 为 null 时立刻返回，
  /// 零分配、无泄漏。
  void _onScrollSettleTick() {
    final Animation<double>? animation = _settleAnimation;
    if (animation == null) return;
    final double v = animation.value;
    if (v.isFinite) _scrollCollapse.value = v.clamp(0.0, 1.0);
  }

  /// 松手后把进度吸附到最近端点：>=50% 收起，<50% 复位。
  ///
  /// **50% 是唯一判据**，不看甩动速度：本机制的收起量已经由手指 1:1 给足，
  /// 引入速度预测会在「滑一点就松手」时把底栏甩走，与跟手直觉冲突。
  /// 「减弱动态效果」下直接落端点，不播吸附。
  ///
  /// [forceTarget] 非空时改用它（调用方已定好去向），其余完全同一条通道 ——
  /// 下沉行左圆钮的「还原导航栏」就走这里（见 [_handleSinkButtonTap]），
  /// 于是 Dock 回场 / 胶囊上抬 / 内收放开 / 圆钮淡出都是**滚动那一位**逐帧倒放，
  /// 读起来就是上划的倒放而不是硬切。
  void _settleScrollCollapse({double? forceTarget}) {
    if (!_scrollCollapseActive) return;
    final double current = _scrollCollapse.value;
    final double target = forceTarget ?? (current >= 0.5 ? 1.0 : 0.0);
    if (current == target) return;
    if (_reduceMotion) {
      _scrollCollapse.value = target;
      return;
    }
    _cancelScrollSettle();
    // 起点取手指松开时的实际进度（不是 0）：吸附只是把剩下的那一段走完。
    // 收起方向用沉底曲线、展开方向用回升曲线，与 260ms 转场同一套语汇。
    _settleAnimation = Tween<double>(begin: current, end: target).animate(
      CurvedAnimation(
        parent: _scrollSettle,
        curve: target >= 1.0
            ? M3ExpressiveMotion.chromeSinkEasing
            : M3ExpressiveMotion.chromeRiseEasing,
      ),
    );
    _scrollSettle.value = 0.0;
    _scrollSettle.forward();
  }

  /// 点击 destination 完成后的统一入口：先触发该 tab 胶囊自驱动的水平
  /// 超出回弹（点击已选中项时），再转发原生选择回调（不改变原有切换行为；
  /// 切换选中项时胶囊由 _CapsuleBounce 的 didUpdateWidget 自动播放）。
  /// 选择类震动（EFFECT_TICK）：竖屏 NavigationBar / 横屏 NavigationRail 共用。
  void _handleDestinationSelected(int index) {
    AppHaptics.tick(HapticCategory.navigation);
    _bounceKeys[index].currentState?.playBounce();
    _selectedBounceKeys[index].currentState?.playBounce();
    widget.onDestinationSelected(index);
  }

  /// tv: 主导航（竖屏 NavigationBar / 横屏 NavigationRail）的 DpadRegion。
  ///
  /// memoryKey 让导航焦点位跨重建记忆（DpadEnterBehavior.restore：从内容区
  /// 回到导航时回到上次的项）。正常构建不包，触屏路径零变化
  /// （kTvBuild=false 整段树摇剔除）。
  Widget _tvWrapNavRegion(Widget child) {
    if (!kTvBuild) return child;
    return DpadRegion(
      memoryKey: 'tv/main-nav',
      debugLabel: 'main-nav',
      child: child,
    );
  }

  /// tv: 导航项图标的 TV 焦点包装（**逐项**）。
  ///
  /// 2026-10-04 实测修正：原先只包装**首项**作 autofocus 锚点，其余项依赖
  /// Material 原生 InkResponse 焦点（Rail 的项是 `_IndicatorInkWell`，无独立
  /// 焦点节点）。改为**每一项都包** DpadFocusable：上下键在项间稳定移动、
  /// OK 经 onSelect 走 [_handleDestinationSelected]（与触点同一套震动/胶囊
  /// 回弹/切换逻辑）。
  ///
  /// 包装粒度说明：竖屏 NavigationBar 的 [NavigationDestination] 是 widget，可整项
  /// 包装（见调用处）；NavigationRail 的 [NavigationRailDestination] **不是 widget**
  /// （是描述类，由 NavigationRail 内部转换），只能包它的 icon/selectedIcon。
  /// [DpadFocusable] 默认 excludeChildFocus=true，内层 InkResponse 不再产生第二个
  /// 停点。正常构建原样返回，触屏路径零变化。
  ///
  /// [autofocus] 仍只给首项、且受一次性门控 [_tvNavAutofocusDone] 约束：Rail 的
  /// icon/selectedIcon 跨选中态会整棵重挂载，autofocus 常驻会把焦点从别处抢回来。
  ///
  /// 每项的焦点节点登记到 [TvNavFocusBridge]，供内容区在焦点到达 scope 边缘时
  /// 显式移交（见该类的说明——dpad 不跨 FocusScope 收集候选）。
  Widget _tvWrapNavIcon(int index, Widget icon) {
    if (!kTvBuild) return icon;
    // 每个导航项持有**两个稳定节点**（icon 变体 / selectedIcon 变体各一），
    // 由 State 缓存、随本 State 生命周期 dispose——不能每次 build 新建（导航会
    // 随 setState 频繁重建，持续泄漏），也不能两个变体复用同一个（NavigationRail
    // 的 icon 与 selectedIcon 是两棵互斥子树，Flutter 的焦点节点只允许一个挂载
    // 点，复用会让两个 DpadFocusable 争抢并使 OK 键链路失效——2026-10-04 实测：
    // 焦点能移到导航栏但按 OK 不切 tab）。
    //
    // 每次构建把该节点登记到 [TvNavFocusBridge]：两个变体中当前真正挂载的那个
    // 会在本轮 build 里最后执行，登记结果即为可移交的活节点。
    final isSelected = widget.selectedIndex == index;
    final node = isSelected
        ? _navSelectedNodes.putIfAbsent(
            index,
            () => FocusNode(debugLabel: 'tv/nav-sel-$index'))
        : _navNodes.putIfAbsent(
            index,
            () => FocusNode(debugLabel: 'tv/nav-$index'));
    TvNavFocusBridge.instance.register(index, node);
    return DpadFocusable(
      focusNode: node,
      autofocus: index == 0 && !_tvNavAutofocusDone,
      onSelect: () => _handleDestinationSelected(index),
      child: icon,
    );
  }

  /// tv: 竖屏 NavigationBar 导航项的焦点包装（整项 = icon + label）。
  ///
  /// [NavigationDestination] 本身是 widget，故可整项包住：焦点框与选中胶囊一致，
  /// 比只圈图标的小方块更易辨识。逐项包装的理由同 [_tvWrapNavIcon]。
  Widget _tvWrapNavItem({
    required int index,
    required Widget child,
  }) {
    if (!kTvBuild) return child;
    // 节点复用禁忌同 [_tvWrapNavIcon]：本层由 AnimatedBuilder(_collapse)
    // 逐帧重建，每次 build 新建 FocusNode 会逐帧泄漏且节点身份每帧变化
    // （收起动画期间焦点丢失）。竖屏整项只有一个变体，按项池化进
    // [_navItemNodes]，随本 State dispose 统一释放。
    // 每次构建把该节点登记到 [TvNavFocusBridge]，供内容区边缘移交。
    final node = _navItemNodes.putIfAbsent(
      index,
      () => FocusNode(debugLabel: 'tv/nav-$index'),
    );
    TvNavFocusBridge.instance.register(index, node);
    return DpadFocusable(
      focusNode: node,
      autofocus: index == 0 && !_tvNavAutofocusDone,
      onSelect: () => _handleDestinationSelected(index),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 底栏收起进度是**逐帧**量：槽位高度、底栏下沉、播放条净空口径、body 底部
    // 安全区补偿四处都读它，因此整层按帧重建。`widget.body` / `compactBody` 是
    // 跨帧不变的实例，页面子树不会跟着重建。
    //
    // 液态玻璃开关一并作为动画源：切换时本层立即重建，底栏形态（Material
    // NavigationBar ↔ prism Dock）与横屏 rail 判定同帧换过去。
    return AnimatedBuilder(
      // 逐帧源是合并进度 [_collapse]（转场 ∨ 滚动跟手）；玻璃开关一并作为重建
      // 触发：切换时本层立即重建，底栏形态（Material NavigationBar ↔ prism
      // Dock）与横屏 rail 判定同帧换过去。
      animation: Listenable.merge([_collapse, kLiquidGlassEnabled]),
      builder: (BuildContext context, Widget? _) {
        // 玻璃模式只用于底部悬浮底栏：开启时不切横屏 rail（Dock 是底部形态）。
        final bool glass = kLiquidGlassSupported && kLiquidGlassEnabled.value;
        final double collapse = _collapse.value;
        return LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            // 车机侧边面板下主界面被压窄，但横屏形态不应因此退化成底部导航栏。
            // 只有该开关打开时才换用整屏宽度判形态，其余路径仍按局部可用宽度。
            final double breakpointWidth =
                widget.useFullWidthForBreakpoint
                    ? MediaQuery.sizeOf(context).width
                    : constraints.maxWidth;
            final bool rail = !glass && usesNavigationRail(breakpointWidth);
            // 先建布局（Dock 分支会回填 [glassDockSlotHeight]），再算圆钮几何。
            final Widget layout = rail
                ? _buildRailLayout(getScreenType(breakpointWidth))
                : _buildCompactLayout();
            final List<Widget>? sinkButtons = _buildGlassSinkButtons();
            return BottomChromeScope(
              // 坞位存在性：收起动画期间底栏仍在槽位里（collapse < 1），
              // 播放条据此把净空口径线性过渡（见 BottomChromeScope 的说明）。
              hasBottomChrome: !rail && collapse < 1.0,
              bottomChromeCollapse: collapse,
              // 逐帧进度源：同一份收起动画本体（含滚动跟手那位写入者），供消费方
              // **订阅**（而不是对本 InheritedWidget 建立依赖）—— 后者会让整棵
              // 消费子树逐帧重建。
              collapseProgress: _collapse,
              // 只含**滚动跟手**那一位的独立出口：胶囊左右内收 / 只留播放键 /
              // 补位圆钮都只许由用户上划驱动，进二级页的转场不得触发
              // （见 glass_sink_row.dart）。
              //
              // 胶囊的**竖直**抬升不读这一位，读合并进度：它跟随的是「Dock 到底
              // 收起了多少」，不管收起是路由转场还是滚动触发的（见
              // `SecondaryMiniPlayerHost._dockRaiseOf`）。
              scrollCollapseProgress: _scrollCollapse,
              // 方向：只服务「胶囊水平回弹包络」（见 glass_wide_row.dart）。
              // 横屏玻璃形态下本进度只由路由转场驱动（滚动收起在横屏下关掉、
              // 见 `_scrollCollapseActive`），故方向与底栏显隐目标同源：
              //   `hideNavigation` 变 true = 底栏要躲开 = 进度递增（去程）；
              //   变 false = 底栏要回来 = 进度递减（返程）。
              // 用 `_chromeHide.status` 不行：动画停在端点时它是 dismissed /
              // completed，与「此刻往哪走」无关。
              collapseAscending: widget.hideNavigation,
              // 圆钮挂在 Scaffold **之上**（Stack 的兄弟节点）：Dock 沉出屏幕后
              // 底栏槽位整段移除，圆钮只能走这条不受槽位影响的层。
              // **只有玻璃态才包这层 Stack**：非玻璃没有圆钮，子树与改动前逐字节
              // 相同（玻璃态恒包、类型不随滚动翻转，body 不会被换型重建）。
              child: glass
                  ? Stack(
                      fit: StackFit.loose,
                      children: <Widget>[layout, ...?sinkButtons],
                    )
                  : layout,
            );
          },
        );
      },
    );
  }

  Widget _buildCompactLayout() {
    // labelBehavior 由主题设置控制（NavigationBarThemeData.labelBehavior，
    // 跟随设置页「底部导航栏文字」三档切换）。
    final labelBehavior = Theme.of(context).navigationBarTheme.labelBehavior;
    // 底栏槽位总高 = 显式 height + NavigationBar 内部 SafeArea 自己补的底部
    // padding（见 flutter/material/navigation_bar.dart 的 build：Material →
    // SafeArea → SizedBox(height: effectiveHeight)）。`Scaffold` 给
    // bottomNavigationBar 的 MediaQuery 是 `removeBottomPadding: false`，
    // 所以这里读到的就是它实际会补的那一段。
    final bool floatingNav = _floatingNav;
    final double barHeight = floatingNav
        ? floatingNavExtent(labelBehavior)
        : labelBehavior == NavigationDestinationLabelBehavior.alwaysHide
        ? BottomChromeDimens.navBarIconOnlyHeight
        : BottomChromeDimens.navBarWithLabelHeight;
    final double slotHeight = barHeight +
        (_covered
            // 鍵盤彈出時 padding 會歸零，槽位仍要含手勢條才接得上原高度。
            ? MediaQuery.viewPaddingOf(context).bottom
            : MediaQuery.paddingOf(context).bottom);
    // 跟手换算的分母：只允许写字段，不 setState（本方法本就逐帧重建，
    // 槽位高在此处即刻可用）。
    _scrollSlotHeight = slotHeight;
    // 液态玻璃模式：底部换成 prism 悬浮 Dock（槽位高度/内容见 [_buildGlassDock]）。
    final bool glass = kLiquidGlassSupported && kLiquidGlassEnabled.value;
    final double collapse = _collapse.value;
    // 隐藏判定不能只看进度：恢复方向（reverse）起步的那一帧进度仍是 1.0，
    // 只看进度会让底栏在"第一帧就该重新进树"时仍被判为已隐藏、退化成硬切。
    // 转场收起时必须「目标态 + 进度」双条件（每一帧 hideNavigation 仍是旧值/新值
    // 交替，只靠进度会在两端抖动）；滚动收起没有「目标态」这个额外输入，进度到 1
    // 就是该移除槽位的唯一信号 —— 两种来源分别判定后取或。
    //
    // 槽位一旦移除，底栏就不再是 Scaffold 的 bottomNavigationBar，body 底部安全区
    // 交回 Scaffold 自行补（见 _withAnimatedBottomInset 的说明），不会露白边。
    final bool chromeHidden = (collapse >= 1.0 && widget.hideNavigation) ||
        _scrollCollapse.value >= 1.0;
    return Scaffold(
      key: _scaffoldKey,
      appBar: widget.appBar,
      // 液态玻璃：body 延伸到悬浮 Dock 下方，Dock 的半透明玻璃才有内容可折射
      // （否则 Dock 坐在独立槽位里，背后只有页面底色，看起来"透不过去"）。
      // Scaffold 在 extendBody 时会给 body 补 `padding.bottom = 底栏槽位高度`，
      // 列表/滚动区自动避开 Dock，不会真的被挡。
      extendBody: glass && !_covered,
      // body 底部安全区补偿：底栏还在槽位里时 Scaffold 会把 body 的底部 padding
      // **整段移除**（`removeBottomPadding: bottomNavigationBar != null`），于是
      // 底栏收起过程中 body 底部 inset 一直是 0，直到槽位被移除那一帧才突然补回
      // 真实值 —— 那又是一处滞后跳变。这里按收起进度把该 inset 线性补回去；
      // 两端同样保持包装（见 _withAnimatedBottomInset：换 body 槽位的类型会重建
      // 整棵 body，常驻播放条的封面就会闪）。
      // 滚动跟手监听：只包在这一层（不包 Scaffold 之外），因此只收 compact 竖屏
      // 页面内容的纵向滚动通知。关闭开关时整段树摇剔除，触屏路径零变化。
      //
      // body 实例跨帧稳定（`widget.compactBody ?? widget.body`），逐帧新建的只有
      // NotificationListener / MediaQuery 这两层轻包装，页面子树不重建。
      body: RootNavigationScope(
        navigation: _covered
            ? _buildRootNavigation(slotHeight)
            : null,
        child: NotificationListener<ScrollNotification>(
        onNotification: widget.scrollCollapseEnabled
            ? _onScrollNotification
            : null,
        // 补偿进度用 [_bottomInsetProgress] 而不是 collapse：滚动跟手期间
        // 不逐帧改 padding.bottom（否则每帧整页重建，实测 +13.56ms/帧）。
        child: _withAnimatedBottomInset(
          context,
          widget.compactBody ?? widget.body,
          _covered ? 1.0 : _bottomInsetProgress(collapse),
        ),
        ),
      ),
      floatingActionButton: widget.floatingActionButton,
      bottomNavigationBar: chromeHidden || _covered
          ? null
          // 液态玻璃：prism 悬浮 Dock（自带左右 21dp 边距与底部安全区）。
          : glass
          ? _buildGlassDock(collapse)
          // 底栏必须在**有歌/无歌、任何主题**下都与今天逐像素一致：本分支只把
          // 原有 NavigationBar 包进"收起槽位 + 面板下沉"两层，内部一行未改。
          : BottomChromeSlot(
              collapse: collapse,
              slotHeight: slotHeight,
              child: BottomChromeSink(
                slotHeight: slotHeight,
                progress: PlayerPanelSignal.expansion,
                keepGap: floatingNav,
                // tv: 主导航分区（memoryKey 'tv/main-nav'，边缘 leave）。正常构建
                // 原样返回 NavigationBar。
                child: floatingNav
                    ? _buildFloatingNavBar()
                    : _tvWrapNavRegion(_buildCachedNavBar(barHeight)),
              ),
            ),
    );
  }

  /// 液态玻璃悬浮底栏（prism `NavigationDock`）。
  ///
  /// 槽位高度 = [prism.NavigationDock.insetOf]（62 + 文字缩放增量 + 底部边距
  /// `max(21, 手势条)`）**再加 Dock 自带的 8dp 投影空间**（见 [_kDockShadowRoom]）。
  /// 底部安全区只由 Dock 按 MediaQuery 补一次：`BottomChromeSlot` 不再叠加
  /// SafeArea，外层也不包，避免重复扣净空。
  ///
  /// TV 已被 [kLiquidGlassSupported] 排除，故这里不接 TV 焦点包装。
  Widget _buildGlassDock(double collapse) {
    // 宿主 SecondaryMiniPlayerHost 为了给悬浮胶囊预留内容空间，会在整棵子树
    // （含本 Scaffold）注入 `padding.bottom + 76`（见 _buildHost 的 Positioned.fill
    // 与 _kReservedBottom）。prism.NavigationDock.insetOf / heightOf 读到的正是
    // 这个被撑大的 padding.bottom，于是槽位高被算成 62 + max(21,76) + 8 ≈ 146dp，
    // 而真正该对齐的 Dock 可见条顶只有 62 + 21 + 8 ≈ 91dp——多出的 55dp 把胶囊
    // 顶到屏幕中下部，下方露出大块空白（Windows / Android pad 尤甚，手机系统
    // padding 本就小、不叠加预留时表现正常）。
    // 因此这里统一用「未叠加宿主预留」的系统底部 inset 计算 Dock 槽位：
    // 只读 viewPadding.bottom（[glassSystemBottomInset]），剥掉宿主注入的 76dp
    // 预留。它与旧写法 `padding > viewPadding ? viewPadding : padding` 在
    // 「padding 被预留撑大」的常规路径逐值相同（本壳层位于宿主预留之下，
    // padding = viewPadding + 76，旧写法同样取 viewPadding）；差别只在
    // padding 被 Scaffold 移除的转场帧，那里 viewPadding 才是稳定的系统净空。
    // 手机路径结果不变；Windows（viewPadding≈0）回落到 21dp，胶囊贴回 Dock 顶。
    final mq = MediaQuery.of(context);
    final double rawBottom = glassSystemBottomInset(mq);
    final double barHeight = prism.NavigationDock.heightOf(context);
    final double bottomMargin = rawBottom > 21.0 ? rawBottom : 21.0;
    final double slotHeight = barHeight + bottomMargin + _kDockShadowRoom;
    // 供悬浮播放器把胶囊抬到 Dock 之上（见 glassDockSlotHeight 说明）。
    glassDockSlotHeight = slotHeight;
    final List<String> tabIds = _dockTabIds();
    // Dock 本体要读到同一份「剥掉宿主预留」的 padding：它自己的 _bottomMarginOf
    // 也读 mediaQuery.padding.bottom，不覆盖的话实际盒高仍是 62+76，会被槽位
    // 的 Clip.hardEdge 裁掉一大截。这里只给 Dock 局部覆盖 padding.bottom，
    // 不触碰 viewPadding（保留系统手势条真实净空，键盘 / 旋转仍正确）。
    final MediaQueryData dockData = mq.copyWith(
      padding: mq.padding.copyWith(bottom: rawBottom),
    );
    // —— 宽屏同排：Dock 让出左侧一段给悬浮胶囊（见 glass_wide_row.dart）——
    // 几何与胶囊真身共用同一份解算，两方必须逐值对齐：
    // 胶囊左缘 = clusterLeft、Dock 药丸左缘 = clusterLeft + capsuleWidth + gap。
    // prism 的 `NavigationDock` 根盒恒为全宽、内部先加左右各 21dp 死白再居中放
    // 药丸，故这里把根盒收成「药丸宽 + 左右各 21dp」并整体右移，药丸即精确落在
    // 目标位置（缩窄后内部 `Flexible` 的可用宽正好等于药丸宽）。
    // 非同排（竖屏 / 无胶囊）时 `row.active` 为 false，传 null 走原路径零变化。
    final GlassWideRowGeometry row = resolveGlassWideRowGeometry(
      screen: mq.size,
      // 项数取**本壳层真正渲染的** destinations：这才是 Dock 自身的宽度来源。
      // 其余两端不自己数，一律读下面发布的 [glassDockRowSlot]（见该变量的说明），
      // 所以这里不必也不该去问 Provider —— 单测里 Shell 的 destinations 与
      // Provider 的可见 tab 数并不总是相等，问错一方就会让 Dock 与实际几何错位。
      dockCount: widget.destinations.length,
      safeBottom: rawBottom,
      // 胶囊宽度上限必须与胶囊真身同一个表达式，否则两端各按各的
      // 上限算宽度，中间会裂出一条缝。
      maxCapsuleWidth: glassRowCapsuleWidthLimit(
        padLayout: isPadLayout(context),
      ),
      capsulePresent: widget.glassWideRowCapsulePresent,
    );
    // 把这一份几何发布给胶囊真身：两端读同一份，位置才不会差出一条缝（见 glassDockRowSlot 的说明）。
    glassDockRowSlot = row;
    // 自定义档拖动参数时只让 Dock 局部重建，玻璃样式即时跟随；几何发布
    // （glassDockRowSlot / glassDockSlotHeight）在 builder 之外，不受影响。
    final Widget dock = ValueListenableBuilder<GlassStyleOverrides>(
      valueListenable: kGlassStyleOverrides,
      builder: (context, _, _) => prismThemed(
        context,
        prism.NavigationDock(
          destinations: [
            for (int i = 0; i < widget.destinations.length; i++)
              prism.NavigationDockDestination(
                // 拿不到 tab id 时（单测直接 pump 本组件）回落兜底图标。
                glyph: glassGlyphForTab(
                  i < tabIds.length ? tabIds[i] : 'default',
                ),
                label: widget.destinations[i].label,
              ),
          ],
          selectedIndex: widget.selectedIndex,
          onSelected: _handleDestinationSelected,
          style: glassPillStyleOf(context),
        ),
      ),
    );
    final Widget positionedDock = row.active
        ? Padding(
            // 只给**右缘**一个紧约束：`dockBoxLeft` 可能因极窄屏略为负（留白已
            // 被侧内缩兜住），用 clamp 防止负 padding 断言。
            padding: EdgeInsets.only(
              left: row.dockBoxLeft.clamp(0.0, mq.size.width),
              right: (mq.size.width - row.dockBoxLeft - row.dockBoxWidth).clamp(
                0.0,
                mq.size.width,
              ),
            ),
            child: dock,
          )
        : dock;
    return BottomChromeSlot(
      collapse: collapse,
      slotHeight: slotHeight,
      child: BottomChromeSink(
        slotHeight: slotHeight,
        // **同排形态下 Dock 不参与面板下沉**：胶囊与 Dock 并排一行时，拖动胶囊
        // 展开播放页把 Dock 一起往下推，读起来是「右边那块先跳下去一段、再跟着
        // 手指滑」——右侧并不是被拖动的对象，不该有任何位移
        // （用户实测反馈 2026-11-27）。故同排时传 null（= 不接下沉），堆叠形态
        // 仍由 `PlayerPanelSignal.expansion` 驱动，逐帧行为不变。
        progress: row.active ? null : PlayerPanelSignal.expansion,
        keepGap: true,
        // 只给 Dock 局部套 prism 主题：包住整页会改掉全站 Material 图标颜色。
        // 内层 MediaQuery 把 padding.bottom 剥回系统真实值，Dock 与槽位同口径。
        child: MediaQuery(data: dockData, child: positionedDock),
      ),
    );
  }

  /// 上划下沉终态补位的两颗圆钮（左 = 当前页，右 = 「我的」）。
  ///
  /// 只在「液态玻璃 + 滚动进度 > 0」时出现；**只由滚动那一位驱动**，进二级页的
  /// 路由转场不会让它们冒出来（见 `glass_sink_row.dart` 的硬约束 1）。
  ///
  /// **左钮 = 还原导航栏**：点击把滚动收起进度平滑送回 0（见
  /// [_handleSinkButtonTap]），效果与上划那一下的倒放等价；右钮只切到「我的」。
  ///
  /// 几何与胶囊宿主读同一个表达式：胶囊可见本体底边 = `max(Dock 抬升, 系统净空)`
  /// + 卡片自带的 12dp 底内边距，圆钮在其上垂直居中；左右外缘取
  /// [BottomChromeDimens.capsuleSideInset]，胶囊则按
  /// [resolveGlassSinkCapsuleInset] 内收到两钮之间。
  ///
  /// 返回 null = 本帧不渲染（不玻璃 / 开关关 / 还没滚 / 透明度仍为 0）。
  List<Widget>? _buildGlassSinkButtons() {
    if (!(kLiquidGlassSupported && kLiquidGlassEnabled.value)) return null;
    // **不看 [kMiniPlayerScrollSinkEnabled]**：滚动收起一旦真的发生（无论由本开关
    // 还是旧的「滚动时收起导航栏」触发），Dock 就沉走了，两端必须补位 —— 否则
    // 屏幕底部只剩一条没有导航入口的胶囊。开关只决定「玻璃下是否启用滚动收起」。
    final double opacity = resolveGlassSinkButtonOpacity(_scrollCollapse.value) *
        (_covered ? 1 - _chromeHide.value : 1);
    if (opacity <= 0.0) return null;
    final MediaQueryData mq = MediaQuery.of(context);
    final double raise = resolveGlassDockRaise(
      glassShell: true,
      chromeCollapse: _collapse.value,
      dockSlotHeight: glassDockSlotHeight,
    );
    final double safeBottom = glassSystemBottomInset(mq);
    final double bottom = resolveGlassSinkButtonBottom(
      capsuleBottom:
          (raise > safeBottom ? raise : safeBottom) + kGlassCapsuleRestGap,
    );
    final List<String> tabIds = _dockTabIds();
    final int selected = widget.selectedIndex;
    final ColorScheme cs = Theme.of(context).colorScheme;

    Widget button({
      required String tabId,
      required String tooltip,
      required bool isCurrent,
      required int index,
      required bool alignLeft,
    }) {
      final Widget fab = GlassFab(
        tooltip: tooltip,
        onPressed: () => _handleSinkButtonTap(index, restoreChrome: alignLeft),
        icon: GlyphIcon(
          glassGlyphForTab(tabId),
          size: 24,
          // 当前页用选中态（加粗 + 主色），与 Dock 里被选中的那一项同一读法；
          // 「我的」恒为未选中的描边态。
          fill: isCurrent ? 1.0 : 0.0,
          color: isCurrent ? cs.primary : cs.onSurfaceVariant,
        ),
      );
      return Positioned(
        left: alignLeft ? BottomChromeDimens.capsuleSideInset : null,
        right: alignLeft ? null : BottomChromeDimens.capsuleSideInset,
        bottom: bottom,
        child: IgnorePointer(
          // 透明度没过半时不让它抢点击（此时 Dock 还在场）。
          ignoring: opacity < 0.5,
          child: prism.LiquidGlassFade(
            // 玻璃面板必须走 prism 自己的淡出层：普通 Opacity 会把它判为离屏、
            // 采不到正确背景（见 secondary_mini_player.dart 的同类说明）。
            opacity: AlwaysStoppedAnimation<double>(opacity),
            child: fab,
          ),
        ),
      );
    }

    return <Widget>[
      button(
        tabId: selected >= 0 && selected < tabIds.length
            ? tabIds[selected]
            : 'default',
        // 左钮的动作已不是「切到当前页」（本来就停在当前页），而是把导航栏还原，
        // 语义标签按动作给（图标仍表明它是当前页）。
        tooltip: '还原导航栏',
        isCurrent: true,
        index: selected,
        alignLeft: true,
      ),
      // 「我的」tab 恒不可移除（见 TabConfigProvider），取不到只可能发生在
      // 单测裸挂 Scaffold（没有 Provider）的场景，此时宁可不画。
      if (tabIds.contains('user'))
        button(
          tabId: 'user',
          tooltip: '我的',
          isCurrent: false,
          index: tabIds.indexOf('user'),
          alignLeft: false,
        ),
    ];
  }

  /// 下沉行圆钮的点击入口：转发选择；左钮额外把导航栏**还原**。
  ///
  /// [restoreChrome] 为真（左 = 当前页）时，先把滚动收起进度平滑送回 0
  /// （[_settleScrollCollapse] 的 `forceTarget: 0`）：Dock 回场、胶囊上抬回
  /// Dock 上方、左右内收放开、圆钮淡出，走的是与上划**同一条逐帧通道**的倒放，
  /// 所以「点一下左钮」读起来就是「把上划那一下倒回去」。
  ///
  /// 不走 [_handleDestinationSelected] —— 那条路要触发 Material 底栏的
  /// `_CapsuleBounce`（玻璃态下没有那条底栏，key 池按 railDestinations 建，
  /// 长度对不上会越界）。
  void _handleSinkButtonTap(int index, {required bool restoreChrome}) {
    if (index < 0 || index >= widget.destinations.length) return;
    AppHaptics.tick(HapticCategory.navigation);
    if (restoreChrome) _settleScrollCollapse(forceTarget: 0.0);
    widget.onDestinationSelected(index);
  }

  /// 当前可见 tab 的 id 列表（与 `widget.destinations` 同序）。
  ///
  /// 壳层只收到 `NavigationDestination`（只有 icon/label），tab id 从
  /// [TabConfigProvider] 取：`app.dart` 的两份列表同源于同一份 `visibleTabs`，
  /// 顺序与长度天然一致。取不到 Provider（单测直接 pump 本组件）或长度对不上
  /// 时返回空表，调用方回落兜底图标。
  List<String> _dockTabIds() {
    // listen: false：tab 配置变化由上层 `_MainLayout` 重建整壳传下来，
    // 这里只做一次性读数，不需要额外建立依赖。
    final TabConfigProvider? config =
        Provider.of<TabConfigProvider?>(context, listen: false);
    final List<TabItem>? tabs = config?.visibleTabs;
    if (tabs == null || tabs.length != widget.destinations.length) {
      return const <String>[];
    }
    return [for (final TabItem tab in tabs) tab.id];
  }

  /// 交給一級頁擺放的底欄。鍵盤彈出時頁面底部已上移到鍵盤頂，底欄要留在鍵盤
  /// 後面，所以按鍵盤高度縮掉槽位。
  RootNavigation _buildRootNavigation(double slotHeight) {
    final double keyboard = MediaQuery.viewInsetsOf(context).bottom;
    double collapseFor(double slot) {
      final visible = slot * (1 - _scrollCollapse.value) - keyboard;
      return slot <= 0 ? 1.0 : 1.0 - (visible / slot).clamp(0.0, 1.0);
    }

    if (_floatingNav) {
      // 滑動時底欄只是位移出畫面，佔用高度不變，頁面不會跟著逐幀重排。
      final visible = (slotHeight - keyboard).clamp(0.0, slotHeight);
      final Object signature = (
        slotHeight,
        keyboard,
        _playerShrink,
        widget.selectedIndex,
        widget.destinations,
      );
      final last = _rootNavigation;
      if (last != null && signature == _rootNavigationSignature) return last;
      _rootNavigationSignature = signature;
      return _rootNavigation = RootNavigation(
        navBar: SizedBox(
          height: visible,
          child: OverflowBox(
            alignment: Alignment.topCenter,
            minHeight: slotHeight,
            maxHeight: slotHeight,
            child: BottomChromeSink(
              slotHeight: slotHeight,
              progress: PlayerPanelSignal.expansion,
              keepGap: true,
              child: SlideTransition(
                position: _scrollOnly.drive(
                  // 多滑一段，陰影也完全離開畫面。
                  Tween<Offset>(
                    begin: Offset.zero,
                    end: Offset(0, 1 + kFloatingNavShadowExtent / slotHeight),
                  ),
                ),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: _buildFloatingNavBar(),
                ),
              ),
            ),
          ),
        ),
        navBarKey: _navBarKey,
        visibleHeight: visible,
        slotHeight: slotHeight,
        keyboard: keyboard,
        systemInset: MediaQuery.viewPaddingOf(context).bottom,
        scrollCollapse: kAlwaysDismissedAnimation,
        kept: _kept,
        cover: _kept ? kAlwaysDismissedAnimation : _listenedCover!,
        playerShrink: _playerShrink!,
        hidden: _scrollOnly,
        onExpand: _expandFromScroll,
      );
    }
    // Dock 的槽位高由它自己量出來並寫進 [glassDockSlotHeight]。
    _buildGlassDock(0);
    final double slot = glassDockSlotHeight;
    final Widget bar = _buildGlassDock(collapseFor(slot));
    final visibleHeight = slot * (1 - collapseFor(slot));
    // 覆蓋進度逐幀重建本層，但一級頁拿到的底欄沒變；沿用同一份避免整頁重建。
    final Object signature = (
      slot,
      visibleHeight,
      keyboard,
      _scrollCollapse.value >= 1.0,
      widget.selectedIndex,
      widget.destinations,
    );
    final last = _rootNavigation;
    if (last != null && signature == _rootNavigationSignature) return last;
    _rootNavigationSignature = signature;
    return _rootNavigation = RootNavigation(
      navBar: bar,
      navBarKey: _navBarKey,
      visibleHeight: visibleHeight,
      slotHeight: slot,
      keyboard: keyboard,
      systemInset: MediaQuery.viewPaddingOf(context).bottom,
      scrollCollapse: _scrollOnly,
      cover: _listenedCover!,
      playerShrink: _listenedCover!,
      onExpand: _expandFromScroll,
    );
  }

  Widget _buildFloatingNavBar() => FloatingNavBar(
    destinations: widget.destinations,
    selectedIndex: widget.selectedIndex,
    onSelected: _handleDestinationSelected,
  );

  /// 取（必要时新建）底栏实例 —— 见 [_cachedNavBar] 的说明。
  ///
  /// 缓存命中条件必须覆盖 `NavigationBar` 真正读取的每一项输入，否则会留下
  /// 「切了 tab 但底栏没变」这类陈旧 UI。逐项：
  /// - [selectedIndex]：选中态 / 指示器位置；
  /// - [barHeight]：标签档位（alwaysHide=48 / 其余=64）决定的高度；
  /// - [widget.destinations]：用户重排 / 显隐 tab 会换掉整张列表；
  /// - 每个 _CapsuleBounce 的 [GlobalKey] 与 `selected` 都在上面的列表里，
  ///   随 destinations 和 selectedIndex 一起被覆盖。
  ///
  /// TV 构建不缓存：导航项每帧都要向 [TvNavFocusBridge] 重新登记焦点节点
  /// （见 [_tvWrapNavItem]），跳过登记会让方向键移交失效。
  Widget _buildCachedNavBar(double barHeight) {
    final bool cacheable =
        !kTvBuild && (widget.scrollCollapseEnabled || _covered);
    if (cacheable &&
        _cachedNavBar != null &&
        _cachedNavSelectedIndex == widget.selectedIndex &&
        _cachedNavBarHeight == barHeight &&
        identical(_cachedNavDestinations, widget.destinations)) {
      return _cachedNavBar!;
    }
    final Widget built = NavigationBar(
      // 仅图标（alwaysHide）时紧凑显示（48，触控下限）；
      // 显示文字（始终显示/仅当前页）时用 64 紧凑高度，
      // 比默认 80 更矮但仍能容纳 icon + label。
      height: barHeight,
      selectedIndex: widget.selectedIndex,
      onDestinationSelected: _handleDestinationSelected,
      // 每个 tab 的图标外包自定义胶囊（选中时显示，点击/切换后
      // 胶囊水平超出回弹，图标不动）
      destinations: [
        for (int i = 0; i < widget.destinations.length; i++)
          _tvWrapNavItem(
            index: i,
            child: NavigationDestination(
              // 正常构建原样返回 _CapsuleBounce。
              icon: _CapsuleBounce(
                key: _bounceKeys[i],
                selected: widget.selectedIndex == i,
                child: widget.destinations[i].icon,
              ),
              label: widget.destinations[i].label,
            ),
          ),
      ],
    );
    if (cacheable) {
      _cachedNavBar = built;
      _cachedNavSelectedIndex = widget.selectedIndex;
      _cachedNavBarHeight = barHeight;
      _cachedNavDestinations = widget.destinations;
    }
    return built;
  }

  /// 把 body 的底部安全区 inset 按底栏收起进度补回去（见调用点说明）。
  ///
  /// **两端也必须包**：body 槽位上挂的 widget 类型一旦在转场两端变化
  /// （裸 body ↔ `MediaQuery(child: body)`），`Element.updateChild` 的 canUpdate
  /// 判据不成立，整棵 body 会被卸载重建 —— 常驻播放条就挂在 body 里，它的封面
  /// 会随 State 一起销毁、从零重新解析，真机表现为「底栏收起/恢复时封面闪一下」。
  /// 包装本身不改变数值：collapse=0 时补的是 0（底栏在场，Scaffold 已移除这段
  /// inset），chromeHidden 时补的是完整 inset（Scaffold 不再移除），两端都连续。
  Widget _withAnimatedBottomInset(
    BuildContext context,
    Widget body,
    double progress,
  ) {
    final mq = MediaQuery.of(context);
    final double inset = mq.padding.bottom;
    // 无手势条净空时没有可补的量；这一判据不随转场变化，所以不会造成两端换型。
    if (!inset.isFinite || inset <= 0) return body;
    final double t = progress.isFinite ? progress.clamp(0.0, 1.0) : 0.0;
    return MediaQuery(
      data: mq.copyWith(
        padding: mq.padding.copyWith(bottom: inset * t),
      ),
      child: body,
    );
  }

  /// 底部安全区补偿该走的进度 —— **不是**底栏收起进度本身。
  ///
  /// 为什么要单独一个量（性能，实测量级很大）：
  /// [MediaQuery] 是 `InheritedModel`，注入的 `padding.bottom` 每帧变一次，
  /// 所有在 build 里读 `MediaQuery.paddingOf` 的页面就会被通知重建一次。真实
  /// 页面几乎都这么写（发现页 / 音乐库 / 我的 / 榜单…共 22 处），于是一次滚动
  /// 手势的每一帧都在重建整页 —— 实测 20 帧滚动：开启 17.88ms/帧、关闭
  /// 4.32ms/帧，**增量 13.56ms/帧**，几乎占满 60fps 的 16.7ms 预算。这正是
  /// 「跟手时不跟手」的来源。
  ///
  /// 而这个补偿本质上是个**阶跃**：底栏在槽位里时 Scaffold 已把 body 的
  /// `padding.bottom` 整段移除（应为 0），槽位移除后应由 Scaffold 自己补回
  /// 真实值。260ms 的渐变只是为了不让这个阶跃被看见。所以：
  ///
  /// - **路由转场**（进出二级页）：沿用 [_chromeHideCurve] 逐帧渐变 —— 一次性、
  ///   260ms，且此刻页面本就随路由转场在动，重建不可避免；
  /// - **滚动跟手**：只在「彻底收起」那一刻阶跃到 1，过程中恒 0。因为列表的
  ///   底部 padding 只影响**滚动余量**，不影响当前视口内任何内容的位置 ——
  ///   用户正在滚动时那一格跳变在视觉上不可见，却能省下每帧整页重建。
  double _bottomInsetProgress(double collapse) {
    // 滚动侧已彻底收起：等价于槽位被移除，安全区必须交回 body。
    if (_scrollCollapse.value >= 1.0) return 1.0;
    // 其余情况只认路由转场那一位（滚动跟手期间恒 0，不逐帧改 MediaQuery）。
    return _chromeHideCurve.value;
  }

  Widget _buildRailLayout(ScreenType screenType) {
    // 车机模式下 MiniPlayer 隐藏，rail 分支原本又不吃底部安全区；平板 Taskbar
    // 是 EXTRA_NAVIGATION_BAR，edge-to-edge 下可能只落在 viewPadding 里。
    // SafeArea 消费 padding，差额用 Padding 补齐，一次留满 viewPadding.bottom。
    final mq = MediaQuery.of(context);
    final double bottomExtra = widget.reserveBottomInRail
        ? (mq.viewPadding.bottom - mq.padding.bottom)
            .clamp(0.0, 1.0e4)
            .toDouble()
        : 0.0;

    // 横屏侧栏文字跟随设置页「底部导航栏文字」三档
    //（NavigationBarThemeData.labelBehavior，与竖屏 NavigationBar 同源），
    // 映射到原生 NavigationRail 的 labelType。
    // null（主题未显式设置）按始终显示处理，与竖屏分支的默认行为一致。
    final labelBehavior =
        Theme.of(context).navigationBarTheme.labelBehavior ??
        NavigationDestinationLabelBehavior.alwaysShow;
    final labelType = switch (labelBehavior) {
      NavigationDestinationLabelBehavior.alwaysShow =>
        NavigationRailLabelType.all,
      NavigationDestinationLabelBehavior.onlyShowSelected =>
        NavigationRailLabelType.selected,
      NavigationDestinationLabelBehavior.alwaysHide => NavigationRailLabelType.none,
    };
    final narrowPhoneRail =
        widget.compactPhoneRail &&
        labelType == NavigationRailLabelType.none;
    final adjustment = ThemeProvider.normalizeRailWidthAdjustment(
      widget.railWidthAdjustment,
      isAndroid: widget.railWidthAdjustmentIsAndroid ?? isAndroidPlatform,
    );
    final baseChanged =
        _railLabelType != labelType || _railNarrowPhone != narrowPhoneRail;
    if (baseChanged) {
      _railLabelType = labelType;
      _railNarrowPhone = narrowPhoneRail;
      _railBaseWidth = null;
    }
    if (baseChanged || _railWidthAdjustment != adjustment) {
      // 以 +0 时实测到的平台默认宽为基准；首帧尚未测量时先用常量占位。
      final base = _railBaseWidth ??
          (narrowPhoneRail
              ? kNavigationRailIconOnlyWidth
              : kNavigationRailDefaultWidth);
      final minUsableWidth = labelType == NavigationRailLabelType.none
          ? kNavigationRailIndicatorWidth
          : kNavigationRailLabeledWidth;
      _railWidth = (base + adjustment).clamp(minUsableWidth, 400.0);
    }
    _railWidthAdjustment = adjustment;
    // 手机窄栏或用户调整宽度时显式约束；+0 的其他平台仍传 null，沿用原主题。
    final widthAdjusted = adjustment != 0;
    final double? railMinWidth = narrowPhoneRail || widthAdjusted
        ? _railWidth
        : null;
    navigationRailReservedWidth = _railWidth + kNavigationRailDividerWidth;
    final railIndicatorWidth = narrowPhoneRail
        ? kNavigationRailIndicatorWidth
        : BottomChromeDimens.navCapsuleWidth;
    final railTheme = NavigationRailTheme.of(context);
    final railBackgroundColor =
        railTheme.backgroundColor ??
        Theme.of(context).navigationRailTheme.backgroundColor ??
        Theme.of(context).colorScheme.surface;
    final leftCutoutInset = mq.padding.left;
    return Scaffold(
      key: _scaffoldKey,
      appBar: widget.appBar,
      // 横屏左右安全区：侧栏与内容避开异形屏/圆角屏的左右 cutout（刘海横置）。
      // 只保护左右，上下留给页面自身的 AppBar / body 处理。
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 左侧挖孔安全区原本直接露出壁纸；自定义背景下，半透明 rail 与这条
          // 未覆盖区域会形成明显色差。只在 SafeArea 下方补同色背景，不改避让
          // 宽度，也不参与 rail 滑出/播放器端点的几何计算。
          if (leftCutoutInset > 0)
            Positioned(
              key: const ValueKey('rail_cutout_background'),
              left: 0,
              top: 0,
              bottom: 0,
              width: leftCutoutInset,
              child: ColoredBox(color: railBackgroundColor),
            ),
          SafeArea(
            top: false,
            bottom: widget.reserveBottomInRail,
            child: Padding(
              padding: EdgeInsets.only(bottom: bottomExtra),
              child: Row(
                children: [
            // 横屏侧栏滑出：原来是 Visibility(maintainState) 硬切（Offstage 瞬间
            // 消失/出现，morph 转场时非常突兀）。现改为与竖屏底栏同一套逐帧动画
            // 语言——槽位宽度按收起进度收缩（SizedBox），rail 本体保持固有宽、
            // 在槽位内**右缘对齐**（Align centerRight），左缘超出部分被 ClipRect
            // 裁掉——视觉即「rail 向屏幕左外侧滑出」，内容区随槽位收缩平滑扩展。
            //
            // 约束安全：整条链全部有界（Row 高度来自 Scaffold body；rail 收
            // SizedBox(width: 恒定) 的 tight 宽约束，与原 Row loose 下按固有宽
            // 布局等价）。不能用 OverflowBox(maxHeight: infinity) / UnconstrainedBox
            // 放开约束——rail 内部的 flex Column 会在无界方向崩（真机/测试复现）。
            //
            // rail **恒挂载**：Visibility 只在滑出完成后切 Offstage 省绘制
            // （maintainState 语义不变，body 不会因换型卸载重建）。TV 构建不接
            // 动画（_railHide 在 didUpdateWidget 里瞬时落端点），行为等价硬切。
            AnimatedBuilder(
              animation: _railHideCurve,
              builder: (context, _) {
                final hideRail =
                    widget.hideRailNavigation ?? widget.hideNavigation;
                final double c = kTvBuild
                    ? (hideRail ? 1.0 : 0.0)
                    : _railHideCurve.value.clamp(0.0, 1.0);
                return Visibility(
                  // 滑出完成才 Offstage（收起方向 + 进度到 1，与竖屏底栏同口径）；
                  // 反向恢复的起步帧进度仍是 1.0，hideRail 已翻 false → 立即回树。
                  visible: !(hideRail && c >= 1.0),
                  maintainState: true,
                  child: ClipRect(
                    child: SizedBox(
                      width: _railWidth * (1 - c).clamp(0.0, 1.0),
                      // OverflowBox 的两个关键：
                      // - 宽度 tight 钉在 [_railWidth]：rail 不随槽位收缩被压扁
                      //   （否则 _MeasureWidth 会把收缩后的宽度回填进基准，形成
                      //   「越收越窄、回不到满宽」的反馈环）；
                      // - 高度经 LayoutBuilder 传**父级有界约束**（直接给 infinity
                      //   会让 rail 内部的 flex Column 在无界高度崩，测试复现）。
                      child: LayoutBuilder(
                        builder: (context, outer) => OverflowBox(
                          alignment: Alignment.centerRight,
                          minWidth: _railWidth,
                          maxWidth: _railWidth,
                          minHeight: outer.minHeight,
                          maxHeight: outer.maxHeight,
                          child: _MeasureWidth(
                            onWidth: (w) {
                              if (w.isFinite && w > 0) {
                                if (_railWidthAdjustment == 0) {
                                  _railBaseWidth = w;
                                }
                                _railWidth = w;
                                // 同步布局外消费方（形变浮层的胶囊端点解析）：
                                // rail 实际占用 = 槽位 + 分隔线。
                                navigationRailReservedWidth =
                                    w + kNavigationRailDividerWidth;
                              }
                            },
                            // tv: 主导航分区（memoryKey 'tv/main-nav'，与竖屏
                            // NavigationBar 同一条路径共用；二者按宽度互斥，不会
                            // 同屏双 Region）。正常构建原样返回 NavigationRail。
                            child: _tvWrapNavRegion(
                              NavigationRail(
                                minWidth: railMinWidth,
                                selectedIndex: widget.selectedIndex,
                                onDestinationSelected: _handleDestinationSelected,
                                // 每个 tab 的图标外包自定义胶囊（icon 与 selectedIcon
                                // 各占一个 key 槽位，同一时刻只有其一在树中；选中时
                                // 显示胶囊，点击/切换后胶囊水平超出回弹，图标不动）
                                destinations: [
                                  for (int i = 0; i < widget.railDestinations.length; i++)
                                    NavigationRailDestination(
                                      // tv: 逐项包 DpadFocusable（首项兼作 autofocus
                                      // 锚点，一次性门控防重挂载抢焦点）。
                                      // NavigationRailDestination 不是 widget，只能包
                                      // icon/selectedIcon。正常构建原样返回 _CapsuleBounce。
                                      icon: _tvWrapNavIcon(
                                        i,
                                        _CapsuleBounce(
                                          key: _bounceKeys[i],
                                          selected: widget.selectedIndex == i,
                                          indicatorWidth: railIndicatorWidth,
                                          child: widget.railDestinations[i].icon,
                                        ),
                                      ),
                                      selectedIcon: _tvWrapNavIcon(
                                        i,
                                        _CapsuleBounce(
                                          key: _selectedBounceKeys[i],
                                          selected: widget.selectedIndex == i,
                                          indicatorWidth: railIndicatorWidth,
                                          child: widget.railDestinations[i].selectedIcon,
                                        ),
                                      ),
                                      label: widget.railDestinations[i].label,
                                    ),
                                ],
                                leading: widget.floatingActionButton,
                                labelType: labelType,
                                // 原生胶囊已由 theme 关闭（indicatorColor transparent），
                                // 胶囊统一由 _CapsuleBounce 绘制
                                indicatorColor: Colors.transparent,
                                // 图标组垂直居中排列（groupAlignment 0 = 居中，-1 = 顶部）。
                                // tab 过多时 NavigationRail 内部自动滚动。宽度/间距均为
                                // 原生固定规格。
                                groupAlignment: 0.0,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            // 分隔线与侧栏同节奏：槽位宽度随收起进度归零 + 淡出（1px 线滑出无意义）。
            AnimatedBuilder(
              animation: _railHideCurve,
              builder: (context, _) {
                final hideRail =
                    widget.hideRailNavigation ?? widget.hideNavigation;
                final double c = kTvBuild
                    ? (hideRail ? 1.0 : 0.0)
                    : _railHideCurve.value.clamp(0.0, 1.0);
                return Visibility(
                  visible: !(hideRail && c >= 1.0),
                  maintainState: true,
                  child: ClipRect(
                    child: SizedBox(
                      width: (1 - c).clamp(0.0, 1.0),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Opacity(
                          opacity: 1 - c,
                          // 只让这里避开状态栏，页面内容仍延伸到其背后。
                          child: SafeArea(
                            left: false,
                            right: false,
                            bottom: false,
                            child: VerticalDivider(
                              thickness: 1,
                              width: 1,
                              color:
                                  Theme.of(context).colorScheme.outlineVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            Expanded(child: screenType == ScreenType.expanded
                ? widget.expandedBody ?? widget.mediumBody ?? widget.body
                : widget.mediumBody ?? widget.body),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 量取 child 布局宽度并回调（rail 滑出槽位用）：在 performLayout 末尾读
/// size，**只回填字段、不触发 setState**——消费方（槽位宽度）在逐帧动画的
/// builder 里重读字段，量到新值自然生效。
class _MeasureWidth extends SingleChildRenderObjectWidget {
  const _MeasureWidth({required this.onWidth, super.child});

  final ValueChanged<double> onWidth;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureWidth(onWidth);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMeasureWidth renderObject,
  ) {
    renderObject.onWidth = onWidth;
  }
}

class _RenderMeasureWidth extends RenderProxyBox {
  _RenderMeasureWidth(this.onWidth);

  ValueChanged<double> onWidth;

  @override
  void performLayout() {
    super.performLayout();
    if (child != null && size.width.isFinite && size.width > 0) {
      onWidth(size.width);
    }
  }
}

/// 选中指示器胶囊（外观与 M3 原生胶囊一致：secondaryContainer 实心
/// StadiumBorder）+ 点击/切换后胶囊自驱动的水平方向超出回弹。
///
/// - 选中且未启用背景图时显示胶囊（背景图模式下隐藏，与原生覆写一致）；
/// - 胶囊回弹动画仅作用于胶囊本身（Transform.scaleX 包裹胶囊背景），
///   图标保持不动；
/// - 动画由 **m3e_core 官方预设弹簧**（[M3EMotion.standardPopup]：stiffness 1000 /
///   damping 0.6，见下方 `_bounceMotion`，非手调参数）驱动：
///   快速拉伸超出（1 → 1.2，过冲）后弹回
///   （1.2 → 1，过冲振荡收敛），自驱动播完；
/// - 不包任何手势/监听，避免与 NavigationBar / NavigationRail 自身的点击
///   竞争；动画由父级（_handleDestinationSelected 点击）或本组件
///   didUpdateWidget（selected false→true 切换）触发。
class _CapsuleBounce extends StatefulWidget {
  const _CapsuleBounce({
    super.key,
    required this.selected,
    required this.child,
    this.indicatorWidth = BottomChromeDimens.navCapsuleWidth,
  });

  final bool selected;
  final Widget child;

  /// 底部导航栏为 64dp；窄横屏 rail 由调用方传 40dp。
  final double indicatorWidth;

  @override
  State<_CapsuleBounce> createState() => _CapsuleBounceState();
}

class _CapsuleBounceState extends State<_CapsuleBounce>
    with SingleTickerProviderStateMixin {
  /// 回弹段 spring：**m3e_core 官方 MD3E 预设**（收口到
  /// [M3ExpressiveMotion.kFeedbackSpring] = `M3EMotion.standardPopup`：
  /// stiffness 1000 / damping 0.6，专为弹出类小部件设计的 bouncy 回弹），
  /// 过冲 ~9.5%，收敛干净，无需手调参数。
  static final _bounceMotion = M3ExpressiveMotion.kFeedbackSpring.toMotion();

  /// 拉伸段固定时长（spring 无固定时长，拉伸用短 animateTo 保证节奏可控）。
  static const Duration _stretchDuration = Duration(milliseconds: 80);

  /// 动画控制器 value 直接表示胶囊水平缩放（1.0 静止）。
  /// 值域覆盖 spring 的运动范围（拉伸过冲到 ~1.25、回弹过冲到 ~0.95）；
  /// 注意 AnimationController 默认值域 [0,1] 会把超出值 clamp 掉，必须显式放宽。
  late final AnimationController _controller;

  /// 系统「移除动画」：在 `didChangeDependencies` 缓存（该值经 dependencies 传播），
  /// 驱动动画前判一次，不在每帧读 MediaQuery。与父级 [ResponsiveScaffold] 的
  /// `_reduceMotion` 同一口径。
  bool _reduceMotion = false;

  /// playBounce 竞态守卫（自增序号）：见 [playBounce]。归属 State 实例，
  /// int 字段无需 dispose 释放。
  int _playGeneration = 0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      lowerBound: 0.8,
      upperBound: 1.4,
    );
    _controller.value = 1.0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
  }

  @override
  void didUpdateWidget(covariant _CapsuleBounce oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 从未选中 → 选中（tab 切换）：胶囊出现时自动播放一次回弹
    if (!oldWidget.selected && widget.selected) {
      playBounce();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 播放一次完整脉冲：固定短时长快速拉伸超出（1→1.2，80ms），
  /// 完成后 spring 回弹（1.2→1.0，m3e_core 官方预设过冲收敛）。
  void playBounce() {
    // 每次 play 递增序号，链尾回调只认最新一次（见下方竞态说明）。
    final int generation = ++_playGeneration;
    _controller.stop();
    if (_reduceMotion) {
      // 系统「移除动画」：跳过整段 bounce，直接落终态（静止缩放 1.0），
      // 不产生中间帧回调，也不启动 stretch/spring。
      // 已在终态时连这一次赋值都不做（`value=` 无条件 notifyListeners，
      // 会让静止的胶囊白产一帧，§10.4.2）。
      if (_controller.value != 1.0) _controller.value = 1.0;
      return;
    }
    _controller
        .animateTo(1.2, duration: _stretchDuration, curve: Curves.easeOutCubic)
        .then((_) {
      // 拉伸完成后 spring 弹回（过冲振荡收敛）
      //
      // 竞态：`stop()` 会让上一次 `animateTo` 的 Future **立即完成**，其 `.then`
      // 随即执行并用 spring 覆盖第二次点击刚设的拉伸值 → 快速连点 tab 时动画
      // 互相打断。故校验自己仍是最新一次 play 才继续驱动，旧的直接放弃
      // （快速连点仍由最新那次重新起弹，语义不变）。
      if (mounted && generation == _playGeneration) {
        _controller.animateWith(
          _bounceMotion.createSimulation(start: 1.2, end: 1.0),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 背景图模式下隐藏胶囊（与原生覆写行为一致）
    final useBackgroundImage =
        context.watch<ThemeProvider>().useBackgroundImage;
    final showCapsule = widget.selected && !useBackgroundImage;

    // 底部导航栏胶囊为 64×32；仅图标横屏 rail 使用更窄的 40×32。
    return SizedBox(
      width: widget.indicatorWidth,
      height: 32,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 胶囊背景：点击后水平超出回弹（scaleX spring 动画仅作用于此层）
          AnimatedBuilder(
            animation: _controller,
            builder: (context, child) => Transform.scale(
              scaleX: _controller.value,
              alignment: Alignment.center,
              child: Container(
                width: widget.indicatorWidth,
                height: 32,
                decoration: showCapsule
                    ? ShapeDecoration(
                        color: colorScheme.secondaryContainer,
                        shape: const StadiumBorder(),
                      )
                    : null,
              ),
            ),
          ),
          // 图标：保持不动
          widget.child,
        ],
      ),
    );
  }
}

