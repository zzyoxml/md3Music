import 'package:dpad/dpad.dart';

import 'package:flutter/foundation.dart' show Float64List, ValueListenable;
import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';

import '../build_flags.dart';
import '../platform_capabilities.dart';
import 'bottom_chrome_dimens.dart';
import 'bottom_chrome_frost.dart';
import 'bottom_chrome_scope.dart';
import 'bottom_chrome_sink.dart';
import '../glass/glass_mode.dart';
import '../glass/glass_style.dart';
import '../glass/glass_tab_glyphs.dart';
import '../navigation/predictive_back_style.dart';
import '../theme/ios_motion.dart';
import '../theme/motion_constants.dart';
import 'glass_dock_raise.dart';
import 'glass_sink_morph_layer.dart';
import 'glass_sink_row.dart';
import 'glass_wide_row.dart';
import 'tv_nav_focus_bridge.dart';

import '../utils/app_haptics.dart';
import '../../providers/device_provider.dart';
import '../../providers/tab_config_provider.dart';
import '../../providers/theme_provider.dart';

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
/// （同 `_CapsuleBounce` 的弹簧、`SecondaryMiniPlayer._morph` 的弹簧），
/// 因此用 AnimationController 合规；而展开播放页时跟着手指走的那部分挂在既有
/// `playerExpansion` 帧源上（见 `BottomChromeSink`），不新增 Ticker / Timer。
///
/// **2026-11-28 由 260ms 放宽到 500ms**（用户反馈「动画太快」）。横屏玻璃形态下
/// 胶囊要走一段很长的横向行程（Pad 横屏可达 650dp+），500ms 内跑完读起来是
/// 「啪一下到位」，缓入与回弹都没有呼吸空间。
///
/// **连带影响**：交棒飞行窗口按它校准（`resolveMorphFlightDuration` =
/// 转场 + 本时长 + 2 帧容差），本常量变长后窗口自动顺延，不需要另改 —— 但
/// **绝不能只改窗口不改这里**，否则真身在窗口关闭时还没落定、交棒会跳。
const Duration kBottomChromeToggleDuration = Duration(milliseconds: 500);

/// prism `NavigationDock` 外层预留的投影空间（dp）。
///
/// Dock 的根盒子高度 = `8 + NavigationDock.heightOf + max(21, 手势条)`：
/// 顶上 8dp 是给它柔和投影留的位（库内私有 `_shadowRoom`，未导出）。
/// 玻璃底栏的槽位高度必须按这个完整高度给，否则 `BottomChromeSlot` 的硬裁
/// 会切掉底部 8dp、把「底边距 = max(21, 手势条)」压成 13dp。
const double _kDockShadowRoom = 8.0;

/// 滚动收起的触发阈值（dp）：单段拖动累计上滑超过它，才起收起动画。
///
/// 收起程度**不再与滑动进度绑定**：阈值之内底栏纹丝不动，过阈值后整体走一段
/// 缓动动画（iOS tab bar 的收起口径）。与旧的 1:1 跟手相比，慢滑时底栏不再
/// 「粘着手指」半悬着。阈值取小（32dp，约 iOS 手势滞回 10pt 的三倍），一划即过。
const double kScrollCollapseTriggerDistance = 32.0;

/// 展开阈值（dp）：已收起时单段向下拖动超过它才起展开动画。与收起阈值构成
/// 滞回，避免在阈值附近来回抖动。
const double kScrollExpandTriggerDistance = 24.0;

/// 甩动判据（dp/s）：松手瞬间的纵向滚动速度超过它即视为「甩」，按方向直接触发
/// 收起 / 展开（动量投影）。没有这一条，轻甩一下内容已滚出很远、底栏仍停在原地。
/// 速度在滚动位移空间度量（> 0 = 内容上行），估算见 `_dragReleaseVelocity`。
const double kScrollFlingMinVelocity = 600.0;

/// 松手速度的回看窗口（ms）：取最新采样回看这段时间内最早的一笔做差分。
const double kScrollFlingLookbackMs = 100;

/// 滚动收起动画的时长（**非玻璃档**；玻璃档走 [IosMotion.smooth] 弹簧，无固定
/// 时长）。取 180ms（比 500ms 的转场收起短）：收起的位移只有槽位高这一段，
/// 再用转场那档时长会读成「手都松了底栏还在慢慢爬」。曲线复用底栏组的
/// `chromeSinkEasing` / `chromeRiseEasing`，收展语汇与转场一致。
const Duration kScrollCollapseSettleDuration = Duration(milliseconds: 180);

/// 所有窗口形态按局部可用宽度求值，独立于桌面布局开关。
bool usesNavigationRail(double width) => width >= compactBreakpoint;
bool usesTwoPane(double width) => width >= twoPaneBreakpoint;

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

/// 横屏 rail 槽位 + 分隔线**当前可见**的左缘保留宽（随滑出/滑入动画逐帧收缩，
/// 静止在场 = [navigationRailReservedWidth]，完全收起 = 0）。
///
/// 与 [navigationRailReservedWidth] 同一条「布局外回填」通道：由 `_buildRailLayout`
/// 的逐帧 builder 写入（只写字段、不触发 setState，AGENTS §10）。消费者是形态
/// 交棒浮层的胶囊端点解析 —— 横屏 push 交棒时 rail 要等路由转场收敛才起 500ms
/// 滑出动画，而浮层的可见形变前置在窗口开头 500ms 内走完（K1）；胶囊端点的左缘
/// 保留若按结算快照冻结成 0，形变会在 rail 仍在场时就把胶囊推到全宽（左缘盖住
/// rail，真机横屏报障的「点击瞬间与落定后侧边边距不一致」）。逐帧读本值，胶囊
/// 端点即与 rail 槽位同帧同步收敛。竖屏 / rail 未布局时恒 0（初值即 0，rail
/// builder 首帧写入后与在场事实一致）。
double navigationRailVisibleInset = 0.0;

/// 横屏 rail 布局下供双栏断点判定使用的稳定内容宽。
///
/// 侧栏收起/展开会改变内容区实时宽度，但双栏是否成立必须按「侧栏在场时」的
/// 稳定宽度判断；否则详情独占触发侧栏避让后，变宽的内容区会把布局反推回双栏，
/// 紧接着侧栏展开又把内容压回单栏，在阈值带内形成往复抽搐。实际排版几何仍由
/// 内容区自己的实时约束决定。
class TwoPaneBreakpointScope extends InheritedWidget {
  const TwoPaneBreakpointScope({
    super.key,
    required this.stableContentWidth,
    required super.child,
  });

  /// 横屏 rail 布局下为稳定内容宽；compact / 玻璃 / 无 rail 时为 null。
  final double? stableContentWidth;

  static double? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TwoPaneBreakpointScope>()
          ?.stableContentWidth;

  @override
  bool updateShouldNotify(TwoPaneBreakpointScope oldWidget) {
    final stable = stableContentWidth;
    final oldStable = oldWidget.stableContentWidth;
    if (stable == null || oldStable == null) return stable != oldStable;
    return (stable - oldStable).abs() > 0.01;
  }
}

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

/// 播放器形态总开关（SecondaryMiniPlayerHost 渲染悬浮条还是底部常驻条）。
///
/// 默认关闭（底部常驻形态）。开启后**主页与二级页面**均使用悬浮播放条；关闭后
/// 统一改用底部常驻播放条（主页由 shell 承载，二级页面由宿主补上同一条）。
///
/// 与 [kDesktopModeEnabled] 同为"外壳/播放栏形态"开关，放同一处便于查找。
/// 宿主用 [ValueListenableBuilder] 直接订阅即可即时生效，无需整棵子树重建。
final ValueNotifier<bool> kSecondaryPlayerEnabled = ValueNotifier<bool>(false);

/// Android 预测性返回手势（predictive back）总开关判定源。
///
/// 启动为 false，由 `lib/app.dart` 的 _AppViewState 冷启动载入持久化值、
/// 设置页开关运行时写入同一 notifier；主题在 _AppView 里读取该值切换
/// pageTransitionsTheme 的 Android builder。
/// 与 [kDesktopModeEnabled] / [kSecondaryPlayerEnabled] 同放一处便于查找。
final ValueNotifier<bool> kPredictiveBackEnabled = ValueNotifier<bool>(false);

/// 预测性返回手势跟手动画风格判定源。
///
/// 与 [kPredictiveBackEnabled] 同生命周期：冷启动由 `lib/app.dart` 载入持久化值，
/// 设置页运行时写回；主题据此构建 Android 预测性返回转场 builder。
final ValueNotifier<PredictiveBackAnimationStyle> kPredictiveBackAnimationStyle =
    ValueNotifier<PredictiveBackAnimationStyle>(
      PredictiveBackAnimationStyle.classic,
    );

/// 歌单封面连贯过渡（列表卡片封面 → 歌单详情页头封面的共享元素飞行）总开关。
///
/// 默认开启；启动时由 `lib/app.dart` 载入持久化值，设置页开关运行时写入同一 notifier，
/// `PlaylistCoverHero` 直接读 `.value` 判定（关闭时既不登记来源也不起飞）。
/// 与 [kPredictiveBackEnabled] 同放一处便于查找。
final ValueNotifier<bool> kPlaylistCoverTransitionEnabled =
    ValueNotifier<bool>(true);

/// 「封面连贯过渡」与「预测性返回手势」互斥的裁决（**封面连贯过渡优先**）。
///
/// 为什么要互斥：真机实测两者同开时，pop 期间预测性返回会在飞行途中改写被弹出路由
/// 的动画/尺寸，而框架 Hero 给飞行封面的盒子是按**起飞那一刻**的 `navigatorSize`
/// 冻结换算的（`heroes.dart:1033`），中途变的尺寸只能整体拉伸封面 —— 表现为退场
/// 「抽搐一下」。这与输入法 `adjustResize` 压缩窗口是同一类「转场途中尺寸变了」，
/// 在 shuttle 内部纠正会把一帧错误尺寸暴露成跳变（试过并回退），所以从源头避免并发。
///
/// 用法：设置页两个开关的 `onChanged` 与 `lib/app.dart` 冷启动载入都过一遍这里，
/// 保证 notifier、本地 state、持久化三处口径一致。
({bool coverTransition, bool predictiveBack}) resolveCoverBackExclusivity({
  required bool coverTransition,
  required bool predictiveBack,
}) =>
    (
      coverTransition: coverTransition,
      predictiveBack: coverTransition ? false : predictiveBack,
    );

/// 悬浮播放器的进度指示开关（沿胶囊内缘包边一圈；收起成圆盘时即为其外圈进度环）。
///
/// 默认开启，但只在 [kSecondaryPlayerEnabled] 开启后才有意义（常驻条自带进度）。
/// 与悬浮条形态开关放同一处，宿主订阅后即时生效。
final ValueNotifier<bool> kSecondaryPlayerProgressEnabled =
    ValueNotifier<bool>(true);

/// 悬浮播放器整体透明度（0.2~1.0，默认完全不透明）。
final ValueNotifier<double> kSecondaryPlayerOpacity = ValueNotifier<double>(1.0);

/// 一级页面（每 tab 的内层 Navigator 首路由 / 栈底主布局内的 tab 页）是否也用悬浮底栏。
///
/// 分级形态配置：[kSecondaryPlayerEnabled] 是总开关，本开关只决定**一级页面**
/// 这一级用哪种底栏——
/// - true（默认）：一级页面也用悬浮条，shell 的全宽常驻 [MiniPlayer] 隐藏；
/// - false：一级页面退回底部常驻条（**贴在底部导航栏上方**），二级页面（含 tab
///   内层 push 出来的搜索页 / 每日推荐详情，以及平板双栏的详情面板）仍用悬浮条。
///   退回的那条常驻条挂在**每个 tab 根内容的底部**（`SecondaryMiniPlayerHost`
///   同文件的 `PrimaryPagePersistentBar`）：双栏 tab 只占左栏宽度，其余 tab 全宽。
///   挂在根内容里而不是壳层 Column 底部，是因为壳层看不见内层 push —— 从「发现」
///   打开搜索页时会出现「常驻条 + 二级页悬浮条」同屏两条。
///
/// 判据分两条，**不要混用**（同一页面可能一条算一级、一条算二级）：
/// - **播放条形态**（本开关的作用对象）：`page_title_alignment.dart` 的
///   `isPrimaryNavPage`（标题左对齐 + 停在栈底），双栏详情面板与内层 push 出来的
///   路由都归为二级。
/// - **导航层级**（底部导航栏显隐）：判据在 `responsive_shell.dart` 的
///   `_scheduleDepthReport`（中央栈是否有 push 出来的页面路由 ∨ 双栏详情面板是否
///   独占整宽），经 `onSecondaryRouteChanged` 上报为 `app.dart` 的
///   `_secondaryPageOnTop`，**不看标题对齐**；开关见 [kHideNavBarOnSecondaryPages]。
final ValueNotifier<bool> kSecondaryPlayerOnPrimaryPages =
    ValueNotifier<bool>(true);

/// 底栏「形态交叉过渡」进度：0 = 常驻条外观/位置，1 = 悬浮胶囊外观/位置。
///
/// 一级常驻条（`MiniPlayer`）↔ 二级悬浮胶囊（`SecondaryMiniPlayer`）只是同一根
/// 底栏的两种形态，但两者分属**不同路由子树**：悬浮形态开启时壳层常驻条根本不挂载
/// （`app.dart` 的 `_buildBody` 在 `kSecondaryPlayerEnabled` 为真时早退），一级页面
/// 那条由 `PrimaryPagePersistentBar` 挂在 tab 内容底部、且会被 push 出来的页面整块
/// 盖住（`secondary_mini_player.dart` 该类的说明自述）。因此"就地 morph"没有共同
/// 载体 —— 由挂在 Navigator 之上的 `BottomBarMorphOverlay` 独占这一段过渡，两端
/// 真身在过渡窗口内各自让位（让位判据见各 bar 的 `kBottomBarFormProgress` 读取）。
///
/// 由 `_MainLayoutState` 的一条**一次性 500ms** 控制器写入（时长/曲线与底栏收展
/// 同源，见 [kBottomChromeToggleDuration]）；静止时停在端点、零帧成本，不新增任何
/// 常驻 Ticker / repeat（AGENTS §10）。
final ValueNotifier<double> kBottomBarFormProgress = ValueNotifier<double>(0.0);

/// 底栏形态**交棒飞行窗口**是否开启（`app.dart` 的 `_MainLayoutState` 写入）。
///
/// 与 [kBottomBarFormProgress]（动画进度）互补：进度在端点（0 / 1）无法区分
/// 「静止」与「飞行刚起跑」，而交棒必须让**源真身与目的真身**在正确的那一帧各自
/// 就位 —— 否则目的形态真身会抢闸画出（切换瞬间跳一下）。窗口用独立布尔：起跑与
/// 「让位基准」同帧置 true、动画收敛/吸附置 false。`p` 保持端点值、由动画自身推进。
final ValueNotifier<bool> kBarFormFlightActive = ValueNotifier<bool>(false);

/// 交棒窗口内**哪一端真身是源形态**（true = 常驻条端为源）。
///
/// 窗口内两端真身**都保持挂载**（不改挂载条件 —— 卸载会重建封面 State），可见性
/// 由它分流：**源端 onstage**（浮层天然盖在 Navigator 之上、把它盖住，故无需 offstage，
/// `保挂载` 成立）、**目的端 offstage**（避免「浮层 + 目的真身」同屏双条）。收敛当帧
/// 本值随窗口一起失效。
final ValueNotifier<bool> kBarFormResidentIsSource = ValueNotifier<bool>(true);

/// 底栏目标形态：0 = 常驻条，1 = 悬浮胶囊（**纯函数**，便于单测）。
///
/// **为什么是这三个输入**（依据 `secondary_mini_player.dart:205-212` 的形态分支）：
/// - [floatingEnabled]（`kSecondaryPlayerEnabled`）：总开关关闭时，一级与二级页面
///   都退回底部常驻条（`_buildBottomBarFallback`），恒为 0；
/// - [onPrimaryPages]（`kSecondaryPlayerOnPrimaryPages`）：开关开启时**一级页面**
///   也用悬浮胶囊，故一级页面不再落在常驻条上；
/// - [pageIsPrimaryNav]：当前页面是「一级导航页」（标题左对齐，判据同
///   `page_title_alignment.dart` 的 `isPrimaryNavTab`：`tab.pinnedTitle` 且未被 push）。
///
/// 三条合起来即 `_buildHost` 的分支：只有「**一级导航页** 且 一级页面退回常驻条」
/// 这一组才由常驻条承载；其余（二级页面、标题居中的 tab 页）一律悬浮胶囊。
double resolveBottomBarFormTarget({
  required bool floatingEnabled,
  required bool onPrimaryPages,
  required bool pageIsPrimaryNav,
}) {
  if (!floatingEnabled) return 0.0;
  if (!onPrimaryPages && pageIsPrimaryNav) return 0.0;
  return 1.0;
}

/// 底栏形态交棒的触发源（决定飞行窗口时机与是否真的交棒，会诊 D3 的幻影翻转
/// 排除；`_MainLayoutState._syncBarFormTarget` 消费，回归测试复刻同一枚举）。
enum BarFormFlipCause {
  /// 真实页面路由事件（push/pop/remove/replace）：窗口覆盖整段路由转场 +
  /// 随后的底栏收起/恢复（时长见 `resolveMorphFlightDuration`）。
  navigation,

  /// 两个形态开关的用户切换（沿用原 500ms 窗口）。
  settingsToggle,

  /// 用户在主导航栏切换 tab（沿用原 500ms 窗口）。
  tabSwitch,

  /// 其余一切重建顺带的目标重算（冷启动播种 / tab 配置装载 / 转屏 /
  /// 二级态推迟上报……）：一律**吸附端点**、不播交棒 —— 用户没有做出任何让
  /// 那根条换形态的动作，播动画就是幻影翻转。
  ambient,
}

/// 二级页面（及以后）是否收起底部导航栏（**默认 true = 隐藏**）。
///
/// 「二级页面」的认定只看**导航层级**：判据在 `responsive_shell.dart` 的
/// `_scheduleDepthReport`（中央栈是否有 push 出来的**页面**路由——`PopupRoute`
/// 弹层不算——∨ 双栏 tab 退化成单栏时详情面板是否独占整宽），由
/// `onSecondaryRouteChanged` 上报给主布局；**标题对齐不参与定级**，它只决定播放条
/// 形态（见 [kSecondaryPlayerOnPrimaryPages] 的判据说明）。关闭后这些页面保留底部
/// NavigationBar，播放条仍是悬浮形态（相当于悬浮在导航栏上方）。
///
/// 只管竖屏底栏：横屏侧边 NavigationRail 在二级页面同样收起（同一个二级判定），
/// 但不受本开关影响。顶层 `_MainLayout` 监听它触发重建。
final ValueNotifier<bool> kHideNavBarOnSecondaryPages =
    ValueNotifier<bool>(true);

/// 主界面纵向滚动时是否让**底部导航栏跟手收起**（**默认 false = 关闭**）。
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
    ValueNotifier<bool>(false);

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

/// 液态玻璃上划收起态右侧圆钮对应的主页 tab id（默认「我的」）。
///
/// 主布局的形变层订阅该值；设置页从 [SettingsRepository] 读入并写回，
/// 所选 tab 被隐藏时由形变层解析函数回退到「我的」。
final ValueNotifier<String> kGlassSinkRightTabId = ValueNotifier<String>('user');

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

/// 当前 tab 的中央栈顶停着「不保留播放栏」的二级路由页（二级路由形态的设置页，
/// 经 `lib/app.dart` `_pageForTabAsRoute` 的 `ResidentBarSuppressor` 包装）。
///
/// 置位期间隐藏 `_MainLayout` 底部常驻 MiniPlayer：这类页面按设计是纯界面
/// （「设置页不挂播放栏」）。原先推根 Navigator 时整页盖住常驻条、天然无播放栏；
/// 改推 tab 中央栈后常驻条在壳层之外盖不住，需要这个信号主动隐藏。
/// 消费方必须与「当前 tab 停在二级页面」合取（`_MainLayout._secondaryPageOnTop`，
/// 与 `kCoverFlowImmersive` 的消费方式同构）：该页被 IndexedStack 切到别的 tab
/// 后 notifier 不会复位（路由仍挂载），只有合取才能保证其它 tab 照常显示常驻条。
/// 只在常驻条形态（[kSecondaryPlayerEnabled] 关）下有消费方。
final ValueNotifier<bool> kSuppressResidentMiniPlayer =
    ValueNotifier<bool>(false);

/// 一级页面临时模式（发现页编辑态 / 本地音乐文件夹多选）让底部 chrome 让位。
///
/// 置位期间：
/// - `_MainLayout` 把它并进 `ResponsiveScaffold.hideNavigation`：紧凑布局的
///   底部 Dock / 导航栏按既有 500ms 通道收起（不动 `hideRailNavigation`，
///   侧栏布局不受影响）；
/// - 常驻 MiniPlayer 与悬浮胶囊一并隐藏（`SecondaryMiniPlayerHost` 跳过胶囊 +
///   清底部预留），避免与页面底部的 Vibrant 悬浮工具栏重叠。
///
/// 只由持有者（Vibrant 悬浮工具栏的调用点）置位 / 复位，同一时刻只应有一个
/// 持有者；页面 dispose 时必须复位，避免把底栏永久藏掉。
final ValueNotifier<bool> kPrimaryChromeSuppressed = ValueNotifier<bool>(false);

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

  /// 毛玻璃底栏（底部导航栏 + 常驻 MiniPlayer 合成一条模糊栏）的常驻条子树。
  ///
  /// 仅当 [bottomChromeBlurActive] 成立且处于常驻条形态时由 `app.dart` 传入；
  /// 非 null 即表示走毛玻璃底栏：
  /// - 紧凑布局：本子树移入 `Scaffold.bottomNavigationBar` 顶部与导航栏合并，
  ///   `extendBody: true`，页面内容从栏下穿过并被真实模糊（见
  ///   `bottom_chrome_frost.dart`）；调用方传入的 `body` 此时只剩页面本体。
  /// - 横屏 rail 布局（宽屏命中 rail，没有底部导航栏）：回落为「页面 + 本子树」
  ///   上下排列，与未开启毛玻璃时结构一致，不启用模糊。
  ///
  /// null = 走原有布局，逐像素不变。
  final Widget? bottomChromeLeading;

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
    this.bottomChromeLeading,
  });

  @override
  State<ResponsiveScaffold> createState() => _ResponsiveScaffoldState();
}

class _ResponsiveScaffoldState extends State<ResponsiveScaffold>
    // TickerProviderStateMixin：State 持两个动画控制器（_chromeHide + _railHide），
    // SingleTicker 会抛 "multiple tickers were created"。
    with TickerProviderStateMixin {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// 上划下沉形变层的宿主槽：胶囊宿主把它插在「页面内容」与「胶囊」之间，
  /// 让胶囊永远画在收缩中的 Dock 轮廓之上（见 [BottomChromeSinkOverlaySlot]）。
  final BottomChromeSinkOverlaySlot _sinkOverlaySlot =
      BottomChromeSinkOverlaySlot();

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
  /// 的曲线动画；本进度由**滚动触发** —— 单段拖动累计位移超过
  /// [kScrollCollapseTriggerDistance] 后，整体走一段缓动动画落到 0/1
  /// （[_settleScrollCollapse]），不再与手指位移 1:1。两者由
  /// [_ChromeCollapseProgress] 逐帧取较大值合成实际收起进度，互不覆盖。
  ///
  /// 用 [ValueNotifier] 而不是第二个 [AnimationController]：下游（下沉圆钮、
  /// 胶囊内收、Dock 槽位）只读这一个值；动画由 [_scrollSettle] 这一个复用
  /// 控制器驱动，逐帧写回这里。
  ///
  /// **默认 0**：不滚动时底栏完整在场。
  final ValueNotifier<double> _scrollCollapse = ValueNotifier<double>(0.0);

  /// 滚动收起的逻辑目标（0 = 展开，1 = 收起）。阈值触发后进度只朝它动画；
  /// 中途反向（反方向拖过阈值）时改写它并带着当前速度续接。
  double _scrollCollapseTarget = 0.0;

  /// 本段拖动自起手以来的累计位移（dp，正值 = 手指上滑 / 内容向上滚）。
  /// 触发收起 / 展开后清零（见 [_applyScrollDelta]），所以不能拿它做速度采样。
  double _scrollDragTravel = 0.0;

  /// 速度采样的固定环形缓冲（时间 ms / 累计滚动位移 dp），拖动起手清零，
  /// 不逐帧分配。不用框架的 [VelocityTracker]：它按真实时钟判定「指针已停」，
  /// 松手到首个惯性更新之间只要隔过 40ms（掉帧）速度就归零。
  static const int _kDragSampleCount = 8;
  final Float64List _scrollDragStamps = Float64List(_kDragSampleCount);
  final Float64List _scrollDragDists = Float64List(_kDragSampleCount);
  int _scrollDragSamples = 0;

  /// 速度采样的位置轴：自拖动起手累计的滚动位移（dp，正值 = 内容上行），
  /// 全程不清零，否则采样序列会跳变、估出假速度。
  double _scrollDragDistance = 0.0;

  /// 收起 / 展开动画的控制器（**单个复用**，不每次新建）。
  ///
  /// 只在 [_settleScrollCollapse] 里启动，收敛即停（不常驻），符合
  /// AGENTS §10「驱动能停」。玻璃档用弹簧仿真驱动（时长由仿真决定）。
  late final AnimationController _scrollSettle;

  /// 当前动画的取值来源：玻璃档直接是 [_scrollSettle]（弹簧进度），非玻璃档是
  /// 起于当前进度的补间。监听器 [_onScrollSettleTick] 只读它。
  Animation<double>? _settleAnimation;

  /// 本段拖动是否处于「滚动收起」的有效期（手指按下后首帧置 true，
  /// 松手后置 false）。
  ///
  /// 用来挡住**非用户拖动**引起的滚动量（程序化 animateTo、列表首次布局的
  /// 尺寸修正、下拉刷新的回弹）：只有真手指拖动才应该触发底栏收起。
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

  /// 缓存命中条件之一：毛玻璃底栏形态（导航栏底色透明与否随它换，不纳入缓存键
  /// 会在开关切换后拿到不透明的旧实例）。
  bool? _cachedNavFrost;

  /// 实际呈现在屏幕上的底栏收起进度（转场收起 ∨ 滚动跟手收起，逐帧取大）。
  ///
  /// 两个 [AnimatedBuilder]（build 与 [_buildCompactLayout]）读它而不是直接读
  /// [_chromeHideCurve]，于是滚动跟手也能驱动同一套「槽位收缩 + 底栏下沉」。
  late final _ChromeCollapseProgress _collapse;

  @override
  void dispose() {
    _scrollSettle.removeListener(_onScrollSettleTick);
    _scrollSettle.dispose();
    _scrollCollapse.dispose();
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

  /// 每个 tab 胶囊动效的 key（竖屏 NavigationBar 用 icon，横屏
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
    _chromeHideCurve = CurvedAnimation(
      parent: _chromeHide,
      // 玻璃档走 iOS smooth 弹簧（无过冲、500ms 与时长一致）；非玻璃逐值不变。
      curve: iosGlassGatedCurve(M3ExpressiveMotion.chromeSinkEasing),
      reverseCurve: iosGlassGatedCurve(M3ExpressiveMotion.chromeRiseEasing),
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
      // 与底栏同一口径：玻璃档走 iOS smooth 弹簧，非玻璃逐值不变。
      curve: iosGlassGatedCurve(M3ExpressiveMotion.chromeSinkEasing),
      reverseCurve: iosGlassGatedCurve(M3ExpressiveMotion.chromeRiseEasing),
    );
    // 收起 / 展开动画：复用同一个控制器（每个 tick 只写 [_scrollCollapse]）。
    // 初始值 0 = 底栏完整在场。
    _scrollSettle = AnimationController(
      vsync: this,
      duration: kScrollCollapseSettleDuration,
      value: 0.0,
    )
      ..addListener(_onScrollSettleTick)
      ..addStatusListener(_onScrollSettleStatus);
    // 合并进度：转场收起与滚动跟手收起逐帧取大（见 [_ChromeCollapseProgress]）。
    _collapse = _ChromeCollapseProgress(_chromeHideCurve, _scrollCollapse);
    _bounceKeys = _initBounceKeys(widget.railDestinations.length);
    _selectedBounceKeys = _initBounceKeys(widget.railDestinations.length);
    // tv: 首帧结束即关闭 TV 首屏 autofocus 锚点——autofocus 在首帧焦点结算
    // 时已生效（dpad 的 Dpad.restoreFocus 明确让位给 autofocus 项），后续
    // 重建读到 true 不再抢焦点。仅 TV 构建需要。
    if (kTvBuild) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _tvNavAutofocusDone = true;
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    // 转屏进横屏 / 开关关闭：竖屏那位的跟手收起失去载体（compact 分支不再构建、
    // 监听器不再挂载），进度若不归零，转回竖屏时底栏会带着「上次滚动的收起态」
    // 凭空消失。MediaQuery 变化会走到这里（[_reduceMotion] 已依赖它），是转屏
    // 唯一稳定的复位时机 —— 不能放在 build 里（写 notifier 会触达监听方）。
    if (!_scrollCollapseActive) {
      if (_scrollCollapse.value != 0.0) {
        _cancelScrollSettle();
        _settleAnimation = null;
        _scrollCollapse.value = 0.0;
        _scrollCollapseTarget = 0.0;
        _scrollDragActive = false;
      }
    }
  }

  @override
  void didUpdateWidget(covariant ResponsiveScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 开关关闭 / 切到 TV：滚动那一位失去写入者，必须当场复位，否则底栏会停在
    // 收起位置（合并进度取较大值，[_chromeHide] 归零也救不回来）。
    if (!_scrollCollapseActive && _scrollCollapse.value != 0.0) {
      _cancelScrollSettle();
      _settleAnimation = null;
      _scrollCollapse.value = 0.0;
      _scrollCollapseTarget = 0.0;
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
        _scrollCollapseTarget = 0.0;
        _scrollDragActive = false;
      }
    }
    final count = widget.railDestinations.length;
    if (_bounceKeys.length != count) {
      _bounceKeys = _initBounceKeys(count);
      _selectedBounceKeys = _initBounceKeys(count);
    }
    if (widget.hideNavigation != oldWidget.hideNavigation) {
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

  /// 滚动触发：把这一笔滚动位移记入本段拖动的累计行程，过阈值才起动画。
  ///
  /// **阈值触发而非跟手**：收起程度不再与滑动进度绑定。单段拖动自起手累计上滑
  /// ≥ [kScrollCollapseTriggerDistance] 才起收起动画；已收起时累计下滑 ≥
  /// [kScrollExpandTriggerDistance] 才起展开动画。阈值之内底栏纹丝不动，过阈值
  /// 后整体走一段缓动（玻璃档为 [IosMotion.smooth] 弹簧），中途反向可被打断并
  /// 带着当前速度续接（WWDC18：可打断、动量连续）。
  ///
  /// 方向约定（与 SecondaryMiniPlayerHost 的滚动收起同一口径）：
  /// - [delta] > 0 = 内容向上滚（手指上滑、浏览更靠后的内容）→ **收起**；
  /// - [delta] < 0 = 内容向下滚（手指下滑、往回翻）→ **展开**。
  ///
  /// 「到顶恒展开」：pixels <= minScrollExtent 时直接起展开动画。用户已经滚到头
  /// 还继续下滑时，底栏不该留在收起态 —— 回到最新内容就该看见底栏。
  ///
  /// 松手甩动（位移没过阈值、内容却已滚远）在 [_finishScrollDrag] 里按速度补判。
  void _applyScrollDelta(ScrollUpdateNotification n) {
    if (!_scrollCollapseActive) return;
    // 只认用户拖动产生的位移：程序化滚动（列表补批后的尺寸修正、animateTo、
    // 下拉刷新回弹）不该触发底栏。_scrollDragActive 只在
    // ScrollStartNotification.dragDetails 非空时置位（见 [_onScrollNotification]）。
    if (!_scrollDragActive) return;
    if (n.metrics.axis != Axis.vertical) return;
    // 拖动途中出现不带 dragDetails 的更新 = 手指已带着残余速度离开、惯性滚动
    // 接手（滚动量从此改由非拖动活动派发）。这里才是真实的松手时刻。
    if (n.dragDetails == null) {
      _finishScrollDrag();
      return;
    }
    final double delta = n.scrollDelta ?? 0.0;
    if (!delta.isFinite || delta == 0.0) return;
    _scrollDragTravel += delta;
    _scrollDragDistance += delta;
    final Duration? stamp = n.dragDetails?.sourceTimeStamp;
    if (stamp != null) {
      _scrollDragStamps[_scrollDragSamples % _kDragSampleCount] =
          stamp.inMicroseconds / 1000;
      _scrollDragDists[_scrollDragSamples % _kDragSampleCount] =
          _scrollDragDistance;
      _scrollDragSamples++;
    }

    // 到顶：无论方向，往展开走（见方法注释）。
    if (n.metrics.pixels <= n.metrics.minScrollExtent) {
      if (_scrollCollapseTarget != 0.0 || _scrollCollapse.value != 0.0) {
        _settleScrollCollapse(forceTarget: 0.0);
      }
      return;
    }
    if (_scrollCollapseTarget < 1.0 &&
        _scrollDragTravel >= kScrollCollapseTriggerDistance) {
      // 触发后行程清零：同一段拖动里反向时，只需再划过展开阈值即可回弹，
      // 不必先把刚才上滑的那一段「划回去」。
      _scrollDragTravel = 0.0;
      _settleScrollCollapse(forceTarget: 1.0);
    } else if (_scrollCollapseTarget >= 1.0 &&
        _scrollDragTravel <= -kScrollExpandTriggerDistance) {
      _scrollDragTravel = 0.0;
      _settleScrollCollapse(forceTarget: 0.0);
    }
  }

  /// 滚动开始 / 更新 / 结束的通知入口（只认纵向滚动，嵌套横向滚动不吃）。
  bool _onScrollNotification(ScrollNotification n) {
    if (!_scrollCollapseActive) return false;
    if (n.metrics.axis != Axis.vertical) return false;
    // 不能按 [ScrollNotification.depth] == 0 过滤：depth 统计的是冒泡路线经过的
    // **Viewport** 个数，而 TabBarView/PageView 这类横分页器本身就是一个 Viewport，
    // 夹在「tab 内纵向列表 → 壳层监听」中间，会把页面的纵向滚动通知一律抬成
    // depth=1。按 depth 过滤会让我的收藏 / 本地音乐 / 搜索等一切以 TabBarView 为主
    // 体的主界面永远收不起底栏（2026-11-20 用户实测反馈）。
    //
    // 分页器**自身**的翻页通知 metrics.axis 恒为横向，在上面的 axis 判定处已被拦下；
    // 卡片内嵌的横向轮播同理。所以这里只管纵向：页面主体纵向滚动触发收起，
    // 嵌套纵向列表同样计入行程。
    if (n is ScrollStartNotification) {
      // dragDetails 非空 = 手指拖动起手；空 = 程序化滚动/惯性延续，不重置状态。
      if (n.dragDetails != null) {
        _scrollDragActive = true;
        _scrollDragTravel = 0.0;
        _scrollDragDistance = 0.0;
        _scrollDragSamples = 0;
      }
      return false;
    }
    if (n is ScrollUpdateNotification) {
      _applyScrollDelta(n);
      return false;
    }
    if (n is ScrollEndNotification) {
      // 低速松手（不带动量）才会在这里结束拖动；带动量松手已在
      // [_applyScrollDelta] 的首个惯性更新处结束。
      if (_scrollDragActive) _finishScrollDrag();
      return false;
    }
    return false;
  }

  /// 松手瞬间的纵向滚动速度（dp/s，> 0 = 内容上行 = 手指上滑）。
  ///
  /// 取最新采样回看约 100ms 内最早的一笔做差分：帧率高低、按住多久都不影响，
  /// 只反映松手前最后一段的真实快慢。采样不足两点或时间轴退化时返回 0。
  double _dragReleaseVelocity() {
    if (_scrollDragSamples < 2) return 0;
    final int newest = (_scrollDragSamples - 1) % _kDragSampleCount;
    final double tNew = _scrollDragStamps[newest];
    final double dNew = _scrollDragDists[newest];
    // 缓冲里最多留 [_kDragSampleCount] 笔，取其中落在回看窗口内最旧的一笔。
    final int usable = _scrollDragSamples < _kDragSampleCount
        ? _scrollDragSamples
        : _kDragSampleCount;
    int oldest = newest;
    for (int i = 1; i < usable; i++) {
      final int idx = (newest - i + _kDragSampleCount * 2) % _kDragSampleCount;
      final double t = _scrollDragStamps[idx];
      if (tNew - t > kScrollFlingLookbackMs) break;
      oldest = idx;
    }
    final double dt = tNew - _scrollDragStamps[oldest];
    if (!(dt > 0)) return 0;
    return (dNew - _scrollDragDists[oldest]) / dt * 1000;
  }

  /// 手指离开：按松手速度补判一次，然后结束本段拖动。
  ///
  /// **不能等 [ScrollEndNotification] 来读速度**：带残余速度松手时框架会起惯性
  /// 滚动，把 ScrollEnd 推迟到惯性滚完才发、且 `dragDetails` 为空（见
  /// `ScrollEndNotification.dragDetails` 的文档）；而低速松手时
  /// `dragDetails.primaryVelocity` 本来就低于惯性门槛。两条路都读不到「甩动」
  /// 的速度，所以在拖动期自己采样。
  ///
  /// 惯性滚动之后的位移不再计入行程（拖动已结束）。
  void _finishScrollDrag() {
    _scrollDragActive = false;
    if (!_scrollCollapseActive) return;
    final double v = _dragReleaseVelocity();
    if (!v.isFinite || v.abs() < kScrollFlingMinVelocity) return;
    if (v > 0 && _scrollCollapseTarget < 1.0) {
      _settleScrollCollapse(forceTarget: 1.0);
    } else if (v < 0 && _scrollCollapseTarget >= 1.0) {
      _settleScrollCollapse(forceTarget: 0.0);
    }
  }

  /// 停掉在跑的收起 / 展开动画。
  ///
  /// 只 `stop()` 不 dispose：动画由复用的同一个控制器驱动（见 [_scrollSettle]）。
  void _cancelScrollSettle() {
    if (_scrollSettle.isAnimating) _scrollSettle.stop();
  }

  /// 动画逐帧回调：把当前动画值写进 [_scrollCollapse]。
  ///
  /// 用常驻监听 + 可替换的 [_settleAnimation]（而不是每次动画 add/remove
  /// 闭包）：监听器只有一个，[_settleAnimation] 为 null 时立刻返回，零分配。
  void _onScrollSettleTick() {
    final Animation<double>? animation = _settleAnimation;
    if (animation == null) return;
    final double v = animation.value;
    if (v.isFinite) _scrollCollapse.value = v.clamp(0.0, 1.0);
  }

  /// 弹簧仿真在容差内即判定收敛，末值可能停在 0.99x：收敛那一帧钉到目标端点
  /// —— 下游按 `>= 1.0` 判「槽位移除 / 圆钮可点」，差一点就差一截。
  void _onScrollSettleStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed &&
        status != AnimationStatus.dismissed) {
      return;
    }
    if (!identical(_settleAnimation, _scrollSettle)) return;
    final double target = _scrollCollapseTarget;
    if (_scrollCollapse.value != target) _scrollCollapse.value = target;
  }

  /// 把滚动收起进度动画送到目标端点（1 = 收起，0 = 展开）。
  ///
  /// [forceTarget] 非空时同时改写逻辑目标（阈值触发、甩动、下沉行左圆钮的
  /// 「还原导航栏」都走这里），于是 Dock 回场 / 胶囊上抬 / 内收放开 / 圆钮淡出
  /// 都是同一条动画通道的倒放。
  ///
  /// 玻璃档走 [IosMotion.smooth] 弹簧（无过冲，点按 / 阈值触发的形变用 100%
  /// 阻尼，WWDC18）；非玻璃档保持 180ms 三次曲线。中途反向时带着当前速度
  /// 续接，动画不会被硬生生截断。「减弱动态效果」下直接落端点。
  void _settleScrollCollapse({double? forceTarget}) {
    if (!_scrollCollapseActive) return;
    final double target =
        (forceTarget ?? _scrollCollapseTarget).clamp(0.0, 1.0);
    _scrollCollapseTarget = target;
    final double current = _scrollCollapse.value;
    if (current == target && !_scrollSettle.isAnimating) return;
    if (_reduceMotion) {
      _cancelScrollSettle();
      _settleAnimation = null;
      _scrollCollapse.value = target;
      return;
    }
    // 速度必须在 stop 之前读：停住后控制器不再持有仿真，速度读数为 0。
    final double velocity =
        _scrollSettle.isAnimating ? _scrollSettle.velocity : 0.0;
    _cancelScrollSettle();
    if (kLiquidGlassSupported && kLiquidGlassEnabled.value) {
      // 容差与形变弹簧同款（距离 0.006）：约 0.55s 落定，末值由状态监听钉到端点。
      _settleAnimation = _scrollSettle;
      _scrollSettle.animateWith(
        SpringSimulation(
          IosMotion.smooth,
          current,
          target,
          velocity.isFinite ? velocity : 0.0,
          tolerance: M3ExpressiveMotion.kMorphSpringTolerance,
        ),
      );
      return;
    }
    // 收起方向用沉底曲线、展开方向用回升曲线，与转场收展同一套语汇。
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

  /// 点击 destination 完成后的统一入口：先触发该 tab 胶囊的按压脉冲
  /// （点击已选中项时），再转发原生选择回调（不改变原有切换行为；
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
            // 先建布局（Dock 分支会回填 [glassDockSlotHeight]），再算下沉形变层。
            final Widget layout = rail
                ? _buildRailLayout(getScreenType(breakpointWidth))
                : _buildCompactLayout();
            // 下沉形变层只在「玻璃 + 已滚动 + 有页签」时存在：builder 交给子树里
            // 的胶囊宿主挂在胶囊**下面**（参考视频：胶囊浮在收缩中的轮廓之上）。
            // 没有宿主时（单测裸挂 / 非标准壳）才回落到外层 Stack（胶囊之上，
            // 仅兜底；视觉上会被胶囊压住但功能完整）。
            final bool sinkActive =
                glass &&
                _scrollCollapse.value > 0.0 &&
                widget.destinations.isNotEmpty;
            _sinkOverlaySlot.builder = sinkActive ? _buildGlassSinkOverlay : null;
            final Widget? sinkFallback =
                sinkActive && !_sinkOverlaySlot.hasHost
                ? _buildGlassSinkOverlay(context)
                : null;
            final double? twoPaneBreakpointWidth = rail
                ? (constraints.maxWidth -
                        MediaQuery.paddingOf(context).horizontal -
                        navigationRailReservedWidth)
                    .clamp(0.0, double.infinity)
                    .toDouble()
                : null;
            return TwoPaneBreakpointScope(
              stableContentWidth: twoPaneBreakpointWidth,
              child: BottomChromeScope(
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
                // 形变层宿主槽：胶囊宿主（子树里）把它插在页面之上、胶囊之下。
                sinkOverlaySlot: _sinkOverlaySlot,
                // 兜底层只在没有宿主时出现；有宿主时本层为空（胶囊之下由宿主挂）。
                // **只有玻璃态才包这层 Stack**：非玻璃子树与改动前逐字节相同。
                child: glass
                    ? Stack(
                        fit: StackFit.loose,
                        children: <Widget>[layout, ?sinkFallback],
                      )
                    : layout,
              ),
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
    final double barHeight = labelBehavior ==
            NavigationDestinationLabelBehavior.alwaysHide
        ? BottomChromeDimens.navBarIconOnlyHeight
        : BottomChromeDimens.navBarWithLabelHeight;
    final double slotHeight = barHeight + MediaQuery.paddingOf(context).bottom;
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
    // 毛玻璃形态（底栏 + 顶栏共用开关；`app.dart` 仅在毛玻璃生效且常驻条形态
    // 下传入 [ResponsiveScaffold.bottomChromeLeading]）：
    // - 紧凑布局：`extendBody: true`，页面内容延伸到整条底栏之下，滚动内容从
    //   栏下穿过被模糊；Scaffold 的 `_BodyBuilder` 把合并栏实测高度经
    //   `MediaQuery.padding.bottom` 传给 body，页面列表底部留白自动避开整条栏；
    // - 常驻 MiniPlayer（leading）与导航栏放进同一个 `bottomNavigationBar` 的
    //   Column，由 [BottomChromeFrostBar] 统一画「模糊 + 半透明着色」；
    // - 底栏背景改透明（`_buildCachedNavBar` 读同一判据），MiniPlayer 经
    //   [BottomChromeFrostScope] 让出底色；页面顶栏经同一 Scope 走毛玻璃顶栏。
    //
    // 外层 [BottomChromeFrostScope] **常驻**（用 active 表达生效与否），且两条
    // 分支共用同一个 Scaffold 槽位：开关切换时包装类型不变，Scaffold 与页面子树
    // 原地更新，不会重挂 Navigator / 丢滚动与路由状态。
    final Widget? frostLeading = widget.bottomChromeLeading;
    final bool frost = frostLeading != null;
    final Widget content = widget.compactBody ?? widget.body;
    // 只在毛玻璃分支构建（非毛玻璃分支自己构建普通槽位，避免同帧重复建
    // NavigationBar / 丢弃一半实例）。
    Widget buildFrostNavSlot() => BottomChromeSlot(
      collapse: collapse,
      slotHeight: slotHeight,
      child: BottomChromeSink(
        slotHeight: slotHeight,
        progress: PlayerPanelSignal.expansion,
        child: _tvWrapNavRegion(_buildCachedNavBar(barHeight)),
      ),
    );
    return BottomChromeFrostScope(
      active: frost,
      child: Scaffold(
        key: _scaffoldKey,
        appBar: widget.appBar,
        // 液态玻璃 / 毛玻璃：body 延伸到悬浮底栏下方，底栏的半透明背景才有内容
        // 可模糊/折射；Scaffold 在 extendBody 时会把底栏槽位高度（含合并的常驻
        // MiniPlayer）经 MediaQuery.padding.bottom 补给 body，列表自动避开。
        extendBody: glass || frost,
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
        //
        // 毛玻璃形态不套 _withAnimatedBottomInset：它会把 Scaffold 经 `_BodyBuilder`
        // 注入的「合并栏高度 padding」整个覆盖成系统净空阶跃。改用
        // _withFrostBottomInset 只在栏高为 0 时补齐系统净空缺档。
        body: NotificationListener<ScrollNotification>(
          onNotification: widget.scrollCollapseEnabled
              ? _onScrollNotification
              : null,
          child: frost
              ? _withFrostBottomInset(context, content)
              : _withAnimatedBottomInset(
                  context,
                  content,
                  _bottomInsetProgress(collapse),
                ),
        ),
        floatingActionButton: widget.floatingActionButton,
        bottomNavigationBar: frost
            // 始终保持非空包装（即便 leading 与导航栏都不可见、栏高为 0）：
            // `bottomNavigationBar` 在 null ↔ 非空之间切换会改变 body 的 padding
            // 注入方式；系统净空缺档由 _withFrostBottomInset 补齐。
            ? BottomChromeFrostBar(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    frostLeading,
                    if (!chromeHidden) buildFrostNavSlot(),
                  ],
                ),
              )
            : chromeHidden
            ? null
            // 液态玻璃：prism 悬浮 Dock（自带左右 21dp 边距与底部安全区）。
            : glass
            ? _buildGlassDock(collapse, _scrollCollapse.value)
            // 底栏必须在**有歌/无歌、任何主题**下都与今天逐像素一致：本分支只把
            // 原有 NavigationBar 包进"收起槽位 + 面板下沉"两层，内部一行未改。
            : BottomChromeSlot(
                collapse: collapse,
                slotHeight: slotHeight,
                child: BottomChromeSink(
                  slotHeight: slotHeight,
                  progress: PlayerPanelSignal.expansion,
                  // tv: 主导航分区（memoryKey 'tv/main-nav'，边缘 leave）。正常构建
                  // 原样返回 NavigationBar。
                  child: _tvWrapNavRegion(_buildCachedNavBar(barHeight)),
                ),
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
  ///
  /// [collapse] 为转场位与滚动位的合并进度，[scrollT] 为**滚动那一位**的进度：
  /// 竖屏堆叠形态下水珠形变只跟滚动位走（见方法末尾），路由转场仍按合并进度收槽。
  Widget _buildGlassDock(double collapse, double scrollT) {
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
    // 几何与胶囊真身、形态交棒端点共用同一份解算，三方必须逐值对齐：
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
      // 胶囊宽度上限必须与胶囊真身 / 交棒端点同一个表达式，否则三端各按各的
      // 上限算宽度，中间会裂出一条缝。
      maxCapsuleWidth: glassRowCapsuleWidthLimit(
        padLayout: isPadLayout(context),
      ),
      capsulePresent: widget.glassWideRowCapsulePresent,
    );
    // 把这一份几何发布给另外两个消费端（胶囊真身 / 形态交棒浮层）：
    // 三端读同一份，位置才不会差出一条缝（见 glassDockRowSlot 的说明）。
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
    final Widget sunk = BottomChromeSink(
      slotHeight: slotHeight,
      // **同排形态下 Dock 不参与面板下沉**：胶囊与 Dock 并排一行时，拖动胶囊
      // 展开播放页把 Dock 一起往下推，读起来是「右边那块先跳下去一段、再跟着
      // 手指滑」——右侧并不是被拖动的对象，不该有任何位移
      // （用户实测反馈 2026-11-27）。故同排时传 null（= 不接下沉），堆叠形态
      // 仍由 `PlayerPanelSignal.expansion` 驱动，逐帧行为不变。
      progress: row.active ? null : PlayerPanelSignal.expansion,
      // 只给 Dock 局部套 prism 主题：包住整页会改掉全站 Material 图标颜色。
      // 内层 MediaQuery 把 padding.bottom 剥回系统真实值，Dock 与槽位同口径。
      child: MediaQuery(data: dockData, child: positionedDock),
    );
    if (row.active) {
      // 宽屏同排：Dock 与胶囊并排，沿用收起槽位（不走水珠形变）。
      return BottomChromeSlot(collapse: collapse, slotHeight: slotHeight, child: sunk);
    }

    // —— 滚动收起接管（竖屏堆叠形态，只由**滚动**那一位驱动）——
    // [collapse] 是转场位与滚动位的合并进度；转场位单独解出来，路由转场仍按它
    // 整体收槽（进二级页时 Dock 照旧下沉）。
    //
    // 滚动收起时 Dock 的**视觉本体**（轮廓收缩成左圆钮 / 右圆钮浮现 / 图标
    // 连续过渡）由外层 Stack 的 [GlassSinkMorphLayer] 接管：它是屏幕坐标的
    // 独立层，不受底栏槽位裁剪影响，并且与胶囊宿主共用 `glass_sink_row.dart`
    // 的同一组表达式（胶囊先收窄降高、后落入两钮走廊，不会互相遮挡）。
    // 这里只保留空槽位并沿用旧节奏：前 60% 保持满高，后 40% 收尽，到 1 时槽位
    // 移除（`chromeHidden`）、body 取回系统净空。
    final double routeT = collapse > scrollT ? collapse : 0.0;
    final double heightFactor =
        (1.0 - routeT) * resolveGlassDockSlotFactor(scrollT);
    if (scrollT > 0.0) {
      return SizedBox(height: slotHeight * heightFactor);
    }
    // 路由转场（进 / 出二级页面）：与 Material 底栏同一套「槽位连续收缩 +
    // 硬裁下推」——Dock 本体被整条推出屏外，而不是原地停到 collapse 到 1 后
    // 瞬间消失（2026-12-26 用户报障「进入二级页面 navbar 不会下移收起」：
    // 旧的 OverflowBox 底对齐会把 Dock 钉在屏幕底边，槽位收缩时它纹丝不动）。
    // 滚动那一位参与时（scrollT > 0）视觉已由形变层接管，只留空槽位。
    return BottomChromeSlot(
      collapse: routeT,
      slotHeight: slotHeight,
      child: SizedBox(height: slotHeight, child: sunk),
    );
  }

  /// 上划收起形变叠加层（滚动进度 > 0 时接管 Dock 视觉）。
  ///
  /// **只由滚动那一位驱动**：进二级页的路由转场不会让它冒出来（见
  /// `glass_sink_row.dart` 的硬约束 1）。[overlayContext] 是实际挂载位置的
  /// BuildContext（通常是胶囊宿主，或兜底时的壳层）：MediaQuery / Theme 取它，
  /// 几何坐标仍是屏幕坐标（宿主 Stack 与壳层同为全屏）。
  Widget _buildGlassSinkOverlay(BuildContext overlayContext) {
    final double t = _scrollCollapse.value;
    final MediaQueryData mq = MediaQuery.of(overlayContext);
    final List<String> tabIds = _dockTabIds();
    final List<GlassSinkTab> tabs = <GlassSinkTab>[
      for (int i = 0; i < widget.destinations.length; i++)
        GlassSinkTab(
          // 拿不到 tab id 时（单测直接 pump 本组件）回落兜底图标，与
          // `_buildGlassDock` 的 glyph 取值同源。
          glyph: glassGlyphForTab(
            i < tabIds.length ? tabIds[i] : 'default',
          ),
          label: widget.destinations[i].label,
          tabId: i < tabIds.length ? tabIds[i] : '',
        ),
    ];
    final double safeBottom = glassSystemBottomInset(mq);
    final double barHeight = prism.NavigationDock.heightOf(overlayContext);
    final prism.LiquidGlassStyle style = glassPillStyleOf(overlayContext);
    // 形变层逐帧自绘，独立重绘边界避免把整页内容拖进每帧 raster。
    return RepaintBoundary(
      child: ValueListenableBuilder<String>(
        valueListenable: kGlassSinkRightTabId,
        builder: (BuildContext context, String rightTabId, _) =>
            GlassSinkMorphLayer(
              key: const ValueKey<String>('glass-sink-morph-layer'),
              progress: t,
              screen: mq.size,
              safeBottom: safeBottom,
              barHeight: barHeight,
              tabs: tabs,
              selectedIndex: widget.selectedIndex,
              rightTabId: rightTabId,
              onTap: _handleSinkButtonTap,
              style: style,
            ),
      ),
    );
  }

  /// 下沉行圆钮的点击入口：**无论左右钮**都先把导航栏还原，再转发选择。
  ///
  /// 左钮 = 当前页（还原导航栏，语义同旧行为）；右钮 = 设置里选中的主页
  /// tab（默认「我的」）—— 点它既要跳到该 tab，也要让 Dock 回场（否则切到
  /// 新 tab 后页面底部还停在收起行，用户 2026-12-26 报障「右侧按钮点击后
  /// 不仅要跳转还要显示 navbar」）。
  /// 还原走 [_settleScrollCollapse] 的 `forceTarget: 0`，与上划收起同一条
  /// 逐帧通道的倒放：Dock 回场、胶囊升起、左右轮廓各自归位。
  ///
  /// 不走 [_handleDestinationSelected] —— 那条路要触发 Material 底栏的
  /// `_CapsuleBounce`（玻璃态下没有那条底栏，key 池按 railDestinations 建，
  /// 长度对不上会越界）。
  void _handleSinkButtonTap(int index) {
    if (index < 0 || index >= widget.destinations.length) return;
    AppHaptics.tick(HapticCategory.navigation);
    _settleScrollCollapse(forceTarget: 0.0);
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

  /// 取（必要时新建）底栏实例 —— 见 [_cachedNavBar] 的说明。
  ///
  /// 缓存命中条件必须覆盖 `NavigationBar` 真正读取的每一项输入，否则会留下
  /// 「切了 tab 但底栏没变」这类陈旧 UI。逐项：
  /// - [selectedIndex]：选中态 / 指示器位置；
  /// - [barHeight]：标签档位（alwaysHide=44 / 其余=64）决定的高度；
  /// - [widget.destinations]：用户重排 / 显隐 tab 会换掉整张列表；
  /// - 每个 _CapsuleBounce 的 [GlobalKey] 与 `selected` 都在上面的列表里，
  ///   随 destinations 和 selectedIndex 一起被覆盖。
  ///
  /// TV 构建不缓存：导航项每帧都要向 [TvNavFocusBridge] 重新登记焦点节点
  /// （见 [_tvWrapNavItem]），跳过登记会让方向键移交失效。
  Widget _buildCachedNavBar(double barHeight) {
    // 毛玻璃形态由 bottomChromeLeading 非空表达（与 _buildCompactLayout 同一判据）。
    final bool frost = widget.bottomChromeLeading != null;
    final bool cacheable = !kTvBuild && widget.scrollCollapseEnabled;
    if (cacheable &&
        _cachedNavBar != null &&
        _cachedNavSelectedIndex == widget.selectedIndex &&
        _cachedNavBarHeight == barHeight &&
        _cachedNavFrost == frost &&
        identical(_cachedNavDestinations, widget.destinations)) {
      return _cachedNavBar!;
    }
    final Widget built = NavigationBar(
      // 仅图标（alwaysHide）时高度减半紧凑显示（44）；
      // 显示文字（始终显示/仅当前页）时用 64 紧凑高度，
      // 比默认 80 更矮但仍能容纳 icon + label。
      height: barHeight,
      selectedIndex: widget.selectedIndex,
      onDestinationSelected: _handleDestinationSelected,
      // 毛玻璃底栏：导航栏自身底色改透明、去掉 elevation/surfaceTint，把背景交给
      // BottomChromeFrostBar 的「模糊 + 半透明着色」统一绘制；非毛玻璃传 null，
      // 取值路径与改造前逐值一致。
      backgroundColor: frost ? Colors.transparent : null,
      elevation: frost ? 0 : null,
      surfaceTintColor: frost ? Colors.transparent : null,
      // 每个 tab 的图标外包自定义胶囊（选中时弹簧展开显示，点击/切换后
      // 胶囊回弹、图标轻弹）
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
      _cachedNavFrost = frost;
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

  /// 毛玻璃底栏模式下的 body 底部安全区兜底（见 `_buildCompactLayout` 毛玻璃分支）。
  ///
  /// 毛玻璃底栏把导航栏与常驻 MiniPlayer 合进 `bottomNavigationBar`，`extendBody`
  /// 时 Scaffold 的 `_BodyBuilder` 会把合并栏的实测高度写进 body 的
  /// `MediaQuery.padding.bottom` —— 页面列表据此避开整条栏，无需额外处理。唯一
  /// 缺口：栏高恰为 0 时（无歌 + 二级页收起导航栏 / 常驻条被隐藏）Scaffold 给的
  /// `padding.bottom` 是 0，而普通布局此时会把系统手势区净空补回（见
  /// [_withAnimatedBottomInset] 的阶跃）。这里按「栏高与系统净空取大」兜底，键盘
  /// 弹出时让位。
  ///
  /// **恒保持 `Builder > MediaQuery > body` 包装**（即使数值无需修正）：两端换型
  /// 会卸载重建整棵 body（封面闪烁，见 [_withAnimatedBottomInset] 的同一说明）。
  Widget _withFrostBottomInset(BuildContext context, Widget body) {
    final double systemInset = MediaQuery.of(context).padding.bottom;
    // 无手势条净空时没有可补的量；该判据不随转场变化，不会造成两端换型。
    if (!systemInset.isFinite || systemInset <= 0) return body;
    return Builder(
      builder: (BuildContext bodyContext) {
        // 此处的 MediaQuery 是 Scaffold `_BodyBuilder` 注入的那份（padding.bottom
        // = 合并栏高度或 0），viewPadding 仍是系统净空。
        final MediaQueryData mq = MediaQuery.of(bodyContext);
        final double bottom =
            (mq.viewInsets.bottom > 0 || mq.padding.bottom >= systemInset)
            ? mq.padding.bottom
            : systemInset;
        return MediaQuery(
          data: mq.copyWith(
            padding: mq.padding.copyWith(bottom: bottom),
          ),
          child: body,
        );
      },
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
  /// 真实值。500ms 的渐变只是为了不让这个阶跃被看见。所以：
  ///
  /// - **路由转场**（进出二级页）：沿用 [_chromeHideCurve] 逐帧渐变 —— 一次性、
  ///   500ms，且此刻页面本就随路由转场在动，重建不可避免；
  /// - **滚动跟手**：只在「彻底收起」那一刻阶跃到 1，过程中恒 0。因为列表的
  ///   底部 padding 只影响**滚动余量**，不影响当前视口内任何内容的位置 ——
  ///   用户正在滚动时那一格跳变在视觉上不可见，却能省下每帧整页重建。
  double _bottomInsetProgress(double collapse) {
    // 滚动侧已彻底收起：等价于槽位被移除，安全区必须交回 body。
    if (_scrollCollapse.value >= 1.0) return 1.0;
    // 其余情况只认路由转场那一位（滚动跟手期间恒 0，不逐帧改 MediaQuery）。
    return _chromeHideCurve.value;
  }

  double _railHideProgress() {
    final hideRail = widget.hideRailNavigation ?? widget.hideNavigation;
    return kTvBuild
        ? (hideRail ? 1.0 : 0.0)
        : _railHideCurve.value.clamp(0.0, 1.0);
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
    // 横屏左右安全区：侧栏与内容避开异形屏/圆角屏的左右 cutout（刘海横置）。
    // 只保护左右，上下留给页面自身的 AppBar / body 处理。
    final Widget railStage = Stack(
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
                final double c = _railHideProgress();
                // 同帧回填「当前可见的左缘保留宽」（_MeasureWidth 同款只写字段
                // 通道）：滑出全程逐帧收缩，供形态交棒浮层的胶囊端点跟随 rail
                // 滑出进度（见 navigationRailVisibleInset 的说明）。
                navigationRailVisibleInset =
                    navigationRailReservedWidth * (1 - c).clamp(0.0, 1.0);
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
                                // 弹簧展开显示胶囊，点击/切换后胶囊回弹、图标轻弹）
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
                final double c = _railHideProgress();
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
                          child: VerticalDivider(
                            thickness: 1,
                            width: 1,
                            color: Theme.of(context).colorScheme.outlineVariant,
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
    );
    // 毛玻璃开关打开但当前宽度命中 rail（横屏 / 宽窗，没有底部导航栏）：
    // `app.dart` 传进来的 body 只剩页面本体，常驻条回落为「页面 + 常驻条」上下
    // 排列（与未开启毛玻璃时的 `_buildBody` Column 同构）；不启用模糊。
    final Widget? frostLeading = widget.bottomChromeLeading;
    return Scaffold(
      key: _scaffoldKey,
      appBar: widget.appBar,
      body: frostLeading == null
          ? railStage
          : Column(
              children: <Widget>[
                Expanded(child: railStage),
                frostLeading,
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

/// 选中指示器（外观与 M3 原生胶囊一致：secondaryContainer 实心 StadiumBorder）
/// + M3E 风格的弹簧动效（参考 Mornye 的 `M3ESelectionIndicator` /
/// `M3ENavIconScale`，参数取 m3e_core 官方预设，不手调）。
///
/// - 未选中且动画收敛后隐藏胶囊（背景图模式下同样隐藏，与原生覆写一致）；
/// - 切换到选中：胶囊当帧即不透明，宽度从 0.4 弹簧展开到 1.0
///   （[M3EMotion.expressiveSpatialDefault]：stiffness 380 / damping 0.8，
///   轻微过冲），图标同时从 0.9 轻弹回 1.0（[M3EMotion.expressiveSpatialFast]）；
/// - 取消选中：胶囊宽度收窄回 0.4，并按 [M3EMotion.expressiveEffectsFast]
///   （stiffness 3800 / damping 1）快速淡出；
/// - 再次点击已选中项（[playBounce]）：胶囊从 0.62 弹回 1.0
///   （[M3ExpressiveMotion.kFeedbackSpring] 反馈弹簧，过冲 ~9.5%，「已按下」
///   的即时确认），图标同步轻弹；
/// - 不包任何手势/监听，避免与 NavigationBar / NavigationRail 自身的点击
///   竞争；动画由父级（_handleDestinationSelected 点击）或本组件
///   didUpdateWidget（selected false→true 切换）/ 选中态挂载（横屏 rail 的
///   selectedIcon 每次选中都会重挂载）触发；
/// - 系统「移除动画」时跳过全部动画，直接落终态。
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
    with TickerProviderStateMixin {
  /// 选中展开 / 离场收窄共用的空间弹簧：引用 P2-3 命名出口
  /// [M3ExpressiveMotion.kSpatialDefault]（即 m3e_core 预设
  /// [M3EMotion.expressiveSpatialDefault]，stiffness 380 / damping 0.8，
  /// 过冲 ~1.5%）。预设对象与改前逐字节相同，只收口命名。
  static final _scaleMotion = M3ExpressiveMotion.kSpatialDefault.toMotion();

  /// 离场淡出弹簧：[M3EMotion.expressiveEffectsFast]（stiffness 3800 / damping 1）。
  static final _fadeMotion = M3EMotion.expressiveEffectsFast.toMotion();

  /// 选中图标轻弹：引用 P2-3 命名出口 [M3ExpressiveMotion.kSpatialFast]
  /// （即 [M3EMotion.expressiveSpatialFast]，stiffness 800 / damping 0.6）。
  static final _iconPopMotion = M3ExpressiveMotion.kSpatialFast.toMotion();

  /// 重按脉冲：m3e_core 官方预设 [M3ExpressiveMotion.kFeedbackSpring]
  /// （standardPopup：stiffness 1000 / damping 0.6，过冲 ~9.5%，「反馈=轻弹确认」）。
  static final _pressMotion = M3ExpressiveMotion.kFeedbackSpring.toMotion();

  /// 胶囊未选中时的静止宽度比例（同 Mornye `_restScale`）。
  static const double _restScale = 0.4;

  /// 重按脉冲起点：0.62 → 1.0（峰值过冲到 ~1.036，可观测到横向拉伸）。
  static const double _pressFrom = 0.62;

  /// 选中图标轻弹起点：0.9 → 1.0。
  static const double _iconPopFrom = 0.9;

  /// 胶囊宽度比例（scaleX，1.0 静止）。值域覆盖弹簧过冲（峰值 ~1.036）；
  /// 注意 AnimationController 默认值域 [0,1] 会把超出值 clamp 掉，必须显式放宽。
  late final AnimationController _scale;

  /// 胶囊不透明度：选中当帧即 1（不等淡入），离场按 effects 弹簧淡出到 0。
  late final AnimationController _fade;

  /// 图标等比缩放：选中 / 重按时 0.9 → 1.0 轻弹。
  late final AnimationController _iconScale;

  /// 胶囊层合并监听（宽度 + 不透明度同帧驱动）。
  late final Listenable _indicator =
      Listenable.merge(<Listenable>[_scale, _fade]);

  /// 系统「移除动画」：在 `didChangeDependencies` 缓存（该值经 dependencies 传播），
  /// 驱动动画前判一次，不在每帧读 MediaQuery。与父级 [ResponsiveScaffold] 的
  /// `_reduceMotion` 同一口径。
  bool _reduceMotion = false;

  /// 首帧依赖就绪后只初始化一次（选中态挂载的入场弹簧安排在帧后，保证首帧
  /// 即按初始值绘制，不闪一帧满尺寸）。
  bool _mountedOnce = false;

  @override
  void initState() {
    super.initState();
    _scale = AnimationController(
      vsync: this,
      lowerBound: 0.0,
      upperBound: 1.2,
    );
    _fade = AnimationController(vsync: this);
    _iconScale = AnimationController(
      vsync: this,
      lowerBound: 0.8,
      upperBound: 1.2,
    );
    _scale.value = widget.selected ? 1.0 : 0.0;
    _fade.value = widget.selected ? 1.0 : 0.0;
    _iconScale.value = 1.0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_mountedOnce) return;
    _mountedOnce = true;
    if (!widget.selected || _reduceMotion) return;
    // 选中态挂载（横屏 rail 的 selectedIcon 每次选中都会重挂载；竖屏
    // NavigationBar 仅冷启动首帧）：首帧从静止比例开始，帧后弹簧展开。
    _scale.value = _restScale;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.selected) _playSelectIn();
    });
  }

  @override
  void didUpdateWidget(covariant _CapsuleBounce oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected) return;
    if (widget.selected) {
      _playSelectIn();
    } else {
      _playSelectOut();
    }
  }

  @override
  void dispose() {
    _scale.dispose();
    _fade.dispose();
    _iconScale.dispose();
    super.dispose();
  }

  /// 选中展开：胶囊当帧不透明 + 宽度从静止比例弹簧展开，图标轻弹。
  void _playSelectIn() {
    if (_reduceMotion) {
      _setValue(_fade, 1.0);
      _setValue(_scale, 1.0);
      _setValue(_iconScale, 1.0);
      return;
    }
    // 当帧即不透明：tab 切换不等淡入（同 Mornye `M3ESelectionIndicator`）。
    _setValue(_fade, 1.0);
    _scale.stop();
    final double start = _scale.value < _restScale ? _restScale : _scale.value;
    _setValue(_scale, start);
    _scale.animateWith(
      _scaleMotion.createSimulation(start: start, end: 1.0),
    );
    _playIconPop();
  }

  /// 离场：胶囊收窄回静止比例 + 快速淡出，图标复位。
  void _playSelectOut() {
    if (_reduceMotion) {
      _setValue(_scale, 0.0);
      _setValue(_fade, 0.0);
      _setValue(_iconScale, 1.0);
      return;
    }
    _iconScale.stop();
    _setValue(_iconScale, 1.0);
    if (_scale.value <= 0.0) {
      _setValue(_fade, 0.0);
      return;
    }
    _scale.stop();
    _scale.animateWith(
      _scaleMotion.createSimulation(start: _scale.value, end: _restScale),
    );
    _fade.stop();
    _fade.animateWith(
      _fadeMotion.createSimulation(start: _fade.value, end: 0.0),
    );
  }

  /// 图标轻弹：0.9 → 1.0（expressiveSpatialFast，峰值 ~1.01）。
  void _playIconPop() {
    if (_reduceMotion) {
      _setValue(_iconScale, 1.0);
      return;
    }
    _iconScale.stop();
    _setValue(_iconScale, _iconPopFrom);
    _iconScale.animateWith(
      _iconPopMotion.createSimulation(start: _iconPopFrom, end: 1.0),
    );
  }

  /// 点击已选中项：胶囊从 [_pressFrom] 弹回 1.0（反馈弹簧）+ 图标轻弹。
  ///
  /// 未选中时直接忽略：真正的选中切换由父级重建后 didUpdateWidget（或
  /// 选中态挂载）走 [_playSelectIn]；若此处抢跑，会把刚展开的宽度打回
  /// 脉冲起点。
  void playBounce() {
    if (!widget.selected) return;
    if (_reduceMotion) {
      _setValue(_fade, 1.0);
      _setValue(_scale, 1.0);
      _setValue(_iconScale, 1.0);
      return;
    }
    _scale.stop();
    _scale.value = _pressFrom;
    _scale.animateWith(
      _pressMotion.createSimulation(start: _pressFrom, end: 1.0),
    );
    _playIconPop();
  }

  /// 值相等时不赋值 —— `AnimationController.value=` 无条件 notifyListeners，
  /// 静止时白产一帧（渲染性能 §10.4 第 2 条）。
  static void _setValue(AnimationController controller, double value) {
    if (controller.value != value) controller.value = value;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 背景图模式下隐藏胶囊（与原生覆写行为一致）
    final useBackgroundImage =
        context.watch<ThemeProvider>().useBackgroundImage;

    // 底部导航栏胶囊为 64×32；仅图标横屏 rail 使用更窄的 40×32。
    return SizedBox(
      width: widget.indicatorWidth,
      height: 32,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 胶囊背景：弹簧展开 / 收窄淡出（动画仅作用于此层，图标不随之变形）
          if (!useBackgroundImage)
            AnimatedBuilder(
              animation: _indicator,
              builder: (context, child) {
                final double opacity = _fade.value.clamp(0.0, 1.0);
                final double scaleX = _scale.value;
                if (opacity <= 0.0 || scaleX <= 0.0) {
                  return const SizedBox.shrink();
                }
                return Opacity(
                  opacity: opacity,
                  child: Transform.scale(
                    scaleX: scaleX,
                    alignment: Alignment.center,
                    child: child,
                  ),
                );
              },
              child: Container(
                width: widget.indicatorWidth,
                height: 32,
                decoration: ShapeDecoration(
                  color: colorScheme.secondaryContainer,
                  shape: const StadiumBorder(),
                ),
              ),
            ),
          // 图标：选中 / 重按时轻弹
          AnimatedBuilder(
            animation: _iconScale,
            builder: (context, child) => Transform.scale(
              scale: _iconScale.value,
              child: child,
            ),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

