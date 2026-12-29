import 'package:material_ui/material_ui.dart';

import '../../core/theme/ios_motion.dart';
import '../../core/theme/motion_constants.dart';

/// 顶部玻璃 UI 的显隐策略。
///
/// 为什么存在：很多页面停在最顶部时，顶栏背后**没有内容**（首屏内容一开始就在
/// 栏下）。此时那条 alpha 遮罩只是在页面底色上再刷一层页面底色，顶栏按钮的
/// 正圆玻璃底背后也只有纯色 —— 都是白给的一层，还压掉了首屏留白。玻璃的语义
/// 是「内容从背后透出」，没有内容时就该让位。
enum GlassAppBarChrome {
  /// 默认：停在列表最顶部时隐去（遮罩与顶栏按钮的玻璃底），离开顶部后淡入，
  /// 滚回顶部再淡出。图标 / 标题始终可见可点，淡的只是玻璃那一层。
  auto,

  /// 恒显示。给「没有纵向滚动」或「顶部本来就有大图 / 写真」的页面用：
  /// 前者永远收不到滚动通知（auto 会让遮罩永不出现），后者遮罩本身就是压在
  /// 照片上的可读性衬底，不该跟着滚动出现。
  always,
}

/// 离开顶部多远才淡入（dp）。
///
/// 取 8 而不是 1：`extentBefore` 在极小幅回弹 / 惯性抖动下会在 0 附近跳，
/// 与 [kGlassChromeHideOffset] 之间留出回滞区间，遮罩才不会在顶部闪烁。
const double kGlassChromeShowOffset = 8;

/// 回到离顶部多近才淡出（dp）。
///
/// 必须严格小于 [kGlassChromeShowOffset]，否则回滞区间为空、顶部会抖。
const double kGlassChromeHideOffset = 1;

/// 淡入 / 淡出时长。
///
/// 比底栏收展（500ms，650dp 级位移）短得多：这里只是透明度，200ms 读作
/// 「跟手浮现」而不拖沓。
const Duration kGlassChromeFadeDuration = Duration(milliseconds: 200);

/// 回滞判定：给定当前显隐态与离顶距离，返回下一态（true = 应显示）。
///
/// 抽成纯函数是为了单测能直接钉住 1.0 / 1.1 / 7.9 / 8.0 四个边界，不必造
/// 滚动环境。隐藏态要走到 [kGlassChromeShowOffset] 才显示，显示态要回到
/// [kGlassChromeHideOffset] 以内才隐藏 —— 中间是回滞带，两端都不会抖。
bool resolveGlassChromeVisible({
  required bool visible,
  required double extentBefore,
}) {
  if (!extentBefore.isFinite) return visible;
  return visible
      ? extentBefore > kGlassChromeHideOffset
      : extentBefore >= kGlassChromeShowOffset;
}

/// 把顶部玻璃 UI 的显隐动画下发给子树。
///
/// 读取方（`GlassTopMask`、`AppIconButton` 的玻璃底）拿不到本 Scope 时必须
/// 回落「恒显示」：不在玻璃顶栏里的玻璃按钮（排序弹层、播放页、body 内工具栏）
/// 与手写 AppBar 的遮罩不该因为这套显隐被淡掉。
class GlassChromeScope extends InheritedWidget {
  const GlassChromeScope({
    super.key,
    required this.presence,
    required super.child,
  });

  /// 0 = 完全隐去，1 = 完全显示。
  final Animation<double> presence;

  /// 子树所在的顶部玻璃 UI 显隐动画；不在玻璃顶栏内时为 null。
  ///
  /// 用 `dependOnInheritedWidgetOfExactType` 建立依赖，但 Scope 实例在 Host
  /// 整个生命周期内是同一份 —— 动画推进只走 [Animation] 监听（渲染层
  /// `markNeedsPaint`），不会让顶栏每帧重建。
  static Animation<double>? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassChromeScope>()?.presence;

  @override
  bool updateShouldNotify(GlassChromeScope oldWidget) =>
      presence != oldWidget.presence;
}

/// 按顶部玻璃 UI 的显隐动画淡入淡出 [child]；不在玻璃顶栏内时原样返回。
///
/// 只用于**会隐去的那几层**（遮罩、按钮的玻璃面），不要包整条 `AppBar`：
/// 图标 / 标题必须常显可点，只有玻璃那一层随滚动浮现。
class GlassChromeFade extends StatelessWidget {
  const GlassChromeFade({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Animation<double>? presence = GlassChromeScope.maybeOf(context);
    if (presence == null) return child;
    return FadeTransition(opacity: presence, child: child);
  }
}

/// 顶部玻璃 UI 的显隐驱动器：订阅纵向滚动，把「是否离开顶部」映射成 0↔1
/// 的动画，并通过 [GlassChromeScope] 提供给顶栏子树。
///
/// **信号源是 `ScrollNotificationObserver` 而不是调用方传 `ScrollController`**：
/// `Scaffold` 已在 appBar 与 body 之上提供该 observer（Material `AppBar` 的
/// `scrolledUnder` 就是这么拿的），所以所有页面零改动就能覆盖 `ListView` /
/// `CustomScrollView` / `NestedScrollView` 内层列表 / 程序化滚动。
///
/// **不逐帧 setState**：滚动只改动画值；[build] 只在 Host 自身重建时跑一次，
/// 透明度由 `FadeTransition` / `prism.LiquidGlassFade` 这类叶子直接消费动画。
class GlassChromeHost extends StatefulWidget {
  const GlassChromeHost({
    super.key,
    required this.chrome,
    required this.enabled,
    required this.child,
  });

  final GlassAppBarChrome chrome;

  /// 是否处于玻璃态（= `glassAppBarFloats()`）。关闭时恒为显示、不订阅滚动。
  final bool enabled;

  /// 顶栏本体（`AppBar` 等）。它内部的遮罩 / 按钮自行读 [GlassChromeScope]。
  final Widget child;

  @override
  State<GlassChromeHost> createState() => _GlassChromeHostState();
}

class _GlassChromeHostState extends State<GlassChromeHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _presence;
  ScrollNotificationObserverState? _observer;

  /// 逻辑态：false = 停在顶部（隐去）。
  bool _visible = false;

  /// 上次同步的模式，避免 `didChangeDependencies`（键盘 / 主题变化都会触发）
  /// 把正在跑的淡入淡出打断。
  bool? _appliedAuto;

  /// 「减弱动态效果」的快照：在依赖期读一次，滚动回调里直接用。
  ///
  /// 滚动回调发生在 build/layout 之外的任意时刻，那时再调
  /// `MediaQuery.disableAnimationsOf` 等于在非 build 阶段注册依赖 —— 不可靠。
  bool _reduceMotion = false;

  /// 是否走自动显隐：玻璃开 + [GlassAppBarChrome.auto] + **找到了滚动观察者**。
  ///
  /// 最后一条是必需的：没有 observer（脱离 `Scaffold` 的裸 AppBar、或测试里
  /// 直接挂 AppBar）就永远收不到滚动通知，此时必须回落「恒显示」，否则遮罩会
  /// 一动不动地停在全透明，看起来就是「玻璃坏了一半」。
  bool get _auto =>
      widget.enabled &&
      widget.chrome == GlassAppBarChrome.auto &&
      _observer != null;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: kGlassChromeFadeDuration,
      reverseDuration: kGlassChromeFadeDuration,
      value: 0,
    );
    // 与底栏收展同一套角色化曲线：浮现柔和、隐去利落（见 motion_constants）。
    // 玻璃档走 iOS smooth 弹簧（200ms 与时长一致）；非玻璃逐值不变。
    _presence = CurvedAnimation(
      parent: _controller,
      curve: iosGlassGatedCurve(
        M3ExpressiveMotion.chromeRiseEasing,
        seconds: 0.2,
      ),
      reverseCurve: iosGlassGatedCurve(
        M3ExpressiveMotion.chromeSinkEasing,
        seconds: 0.2,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _sync();
  }

  @override
  void didUpdateWidget(covariant GlassChromeHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    _observer?.removeListener(_handleScroll);
    _observer = null;
    _presence.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _sync() {
    final ScrollNotificationObserverState? next = widget.enabled
        ? ScrollNotificationObserver.maybeOf(context)
        : null;
    if (!identical(next, _observer)) {
      _observer?.removeListener(_handleScroll);
      _observer = next;
      _observer?.addListener(_handleScroll);
    }
    final bool auto = _auto;
    if (_appliedAuto == auto) return;
    _appliedAuto = auto;
    if (auto) {
      // 刚进入 auto（含玻璃开关在滚动中途翻转）：按「停在顶部」起步，等下一条
      // 滚动通知再纠正。宁可晚一帧淡入，也不要在页面打开时先闪一下遮罩。
      _visible = false;
      _controller.value = 0;
      return;
    }
    // 恒显示（关玻璃 / always / 找不到 observer）：钉到端点。
    _visible = true;
    _controller.value = 1;
  }

  void _handleScroll(ScrollNotification notification) {
    if (!mounted || !_auto) return;
    // observer 会把 ScrollMetricsNotification 转成 ScrollUpdateNotification
    // （首帧尺寸变化也走这里），所以只认这一种即可。
    if (notification is! ScrollUpdateNotification) return;
    final ScrollMetrics metrics = notification.metrics;
    if (metrics.axis != Axis.vertical) return;
    // 反向滚动视图的「顶部」在 extentAfter 一侧（与 AppBar 的 scrolledUnder
    // 同一口径）。不能按 depth 过滤：TabBarView 会把内层列表的通知抬成
    // depth=1（见 responsive_layout.dart 的同一条教训）。
    final double fromTop = metrics.axisDirection == AxisDirection.up
        ? metrics.extentAfter
        : metrics.extentBefore;
    final bool visible = resolveGlassChromeVisible(
      visible: _visible,
      extentBefore: fromTop,
    );
    if (visible == _visible) return;
    _visible = visible;
    final double target = visible ? 1 : 0;
    if (_reduceMotion) {
      _controller.value = target;
      return;
    }
    _controller.animateTo(target);
  }

  @override
  Widget build(BuildContext context) {
    return GlassChromeScope(presence: _presence, child: widget.child);
  }
}

/// 给**手写**顶栏用的外壳：把 [GlassChromeHost] 挂到一条现成的顶栏外层。
///
/// 手写页（曲谱 / 一起听 / MV / 房间）五件套是自己写的，用不上 [glassAppBar] 工厂，
/// 但显隐机制完全一样 —— 本类就是那两个入口的共同底座，也是它们之间唯一需要
/// 保持一致的接线点。
///
/// [appBar] 取 `PreferredSizeWidget` 而不是 `AppBar`：仓里 `AppBar` 有两个来源
/// （`package:material_ui` 与 `package:flutter/material`，本文件模板是前者），
/// 用接口类型才能同时接住，调用方也不必为了传参换 import。
///
/// **`preferredSize` 直接转发内层顶栏**，不自己相加 `kToolbarHeight`：
/// `AppBar` 已经把 `bottom` 的高度与 `AppBarTheme.toolbarHeight` 算进去了，外层再
/// 相加就会重复；而 `Scaffold` 只读这个值分配槽位，算错就是首屏内容整体位移。
class GlassChromeAppBar extends StatelessWidget implements PreferredSizeWidget {
  const GlassChromeAppBar({
    super.key,
    required this.appBar,
    this.chrome = GlassAppBarChrome.auto,
    this.enabled = true,
  });

  /// 调用方原样的顶栏。**透明栏体 / 关 elevation / 关 tint / 挂遮罩**这四件
  /// 仍由调用方自己保证（手写页各自的分支条件不同，外壳不去猜）。
  final PreferredSizeWidget appBar;

  /// 显隐策略，语义同 [GlassAppBarChrome]。
  final GlassAppBarChrome chrome;

  /// 是否处于玻璃态。为 false 时**原样返回** [appBar]：不挂驱动器、不产生任何
  /// 额外层级，逐像素等于改造前。
  final bool enabled;

  @override
  Size get preferredSize => appBar.preferredSize;

  @override
  Widget build(BuildContext context) {
    if (!enabled || chrome == GlassAppBarChrome.always) return appBar;
    return GlassChromeHost(chrome: chrome, enabled: true, child: appBar);
  }
}
