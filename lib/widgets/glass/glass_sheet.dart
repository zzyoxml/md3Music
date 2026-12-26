import 'dart:math' as math;

import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';

import '../../core/glass/glass_mode.dart';
import '../../core/glass/glass_style.dart';
import '../../core/layout/glass_dock_raise.dart';
import '../../core/layout/ime_collapse.dart';
import '../../core/navigation/predictive_back_sheet.dart';
import '../../main.dart' show appNavigatorKey;
import '../../modules/coverflow/coverflow_page.dart'
    show kCoverFlowImmersiveActive;
import '../../providers/car_mode_provider.dart';
import '../../providers/player_provider.dart';

/// 底部弹层的液态玻璃适配层：玻璃开走 prism 玻璃面板，玻璃关逐参数
/// 回落原 `showModalBottomSheet` / `showM3EModalBottomSheet`。
///
/// 判定口径与 [glass_controls] / [glass_dialog] 同源：每次调用重算，
/// 设置页翻转开关后下一次点击即生效（已打开的弹层不重建，口径一致）。
///
/// 两套原生 API 的 builder 都是 `WidgetBuilder`，差别只在默认值
/// （M3E 的 `isScrollControlled` 默认 true，原生为 false）与额外参数
/// （M3E 多 `style` / `motion`），故提供两个入口，关分支逐参数原样转发，
/// 避免替换时误改默认行为。
bool _glassOn() => kLiquidGlassSupported && kLiquidGlassEnabled.value;

/// 原生 `showModalBottomSheet` 的玻璃替换入口。
Future<T?> showGlassModalSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  String? barrierLabel,
  double? elevation,
  ShapeBorder? shape,
  Clip? clipBehavior,
  BoxConstraints? constraints,
  Color? barrierColor,
  bool isScrollControlled = false,
  double scrollControlDisabledMaxHeightRatio = 9.0 / 16.0,
  bool useRootNavigator = false,
  bool isDismissible = true,
  bool enableDrag = true,
  bool? showDragHandle,
  bool useSafeArea = true,
  RouteSettings? routeSettings,
  AnimationController? transitionAnimationController,
  Offset? anchorPoint,
  AnimationStyle? sheetAnimationStyle,
}) {
  if (!_glassOn()) {
    return showPredictiveModalBottomSheet<T>(
      context: context,
      builder: builder,
      backgroundColor: backgroundColor,
      barrierLabel: barrierLabel,
      elevation: elevation,
      shape: shape,
      clipBehavior: clipBehavior,
      constraints: constraints,
      barrierColor: barrierColor,
      isScrollControlled: isScrollControlled,
      scrollControlDisabledMaxHeightRatio: scrollControlDisabledMaxHeightRatio,
      useRootNavigator: useRootNavigator,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      showDragHandle: showDragHandle,
      useSafeArea: useSafeArea,
      routeSettings: routeSettings,
      transitionAnimationController: transitionAnimationController,
      anchorPoint: anchorPoint,
      sheetAnimationStyle: sheetAnimationStyle,
    );
  }
  return _showGlassSheet<T>(
    context: context,
    builder: builder,
    backgroundColor: backgroundColor,
    barrierLabel: barrierLabel,
    isDismissible: isDismissible,
    useRootNavigator: useRootNavigator,
    showDragHandle: showDragHandle,
    useSafeArea: useSafeArea,
    routeSettings: routeSettings,
  );
}

/// `showM3EModalBottomSheet` 的玻璃替换入口。
///
/// 关分支逐参数转发原函数（含 `style` / `motion`），保证 M3E 的弹性容器、
/// 拖拽把手与既定动效逐像素不变。玻璃分支忽略仅作用于 M3E 容器的
/// `style` / `motion` / `elevation` / `sheetAnimationStyle`。
Future<T?> showGlassM3EModalSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  String? barrierLabel,
  double? elevation,
  ShapeBorder? shape,
  Clip? clipBehavior,
  BoxConstraints? constraints,
  Color? barrierColor,
  bool isScrollControlled = true,
  double scrollControlDisabledMaxHeightRatio = 9.0 / 16.0,
  bool useRootNavigator = false,
  bool isDismissible = true,
  bool enableDrag = true,
  bool? showDragHandle,
  bool useSafeArea = true,
  RouteSettings? routeSettings,
  AnimationController? transitionAnimationController,
  Offset? anchorPoint,
  AnimationStyle? sheetAnimationStyle,
  M3EBottomSheetStyle? style,
  M3EMotion? motion,
}) {
  if (!_glassOn()) {
    // 與 m3e_core 的 showM3EModalBottomSheet 相同：透明的 modal 裡放
    // M3EBottomSheet。該函式不開放路由，故在此展開以接上預測返回。
    return showPredictiveModalBottomSheet<T>(
      context: context,
      builder: (sheetContext) => _wrapM3ESheet(
        builder(sheetContext),
        backgroundColor: backgroundColor,
        elevation: elevation,
        showDragHandle: showDragHandle,
        style: style,
        motion: motion,
      ),
      backgroundColor: Colors.transparent,
      barrierLabel: barrierLabel,
      elevation: elevation,
      shape: shape,
      clipBehavior: clipBehavior,
      constraints: constraints,
      barrierColor: barrierColor,
      isScrollControlled: isScrollControlled,
      scrollControlDisabledMaxHeightRatio: scrollControlDisabledMaxHeightRatio,
      useRootNavigator: useRootNavigator,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      showDragHandle: false, // 由 M3EBottomSheet 自己畫，外層再畫會重複。
      useSafeArea: useSafeArea,
      routeSettings: routeSettings,
      transitionAnimationController: transitionAnimationController,
      anchorPoint: anchorPoint,
      sheetAnimationStyle: sheetAnimationStyle,
    );
  }
  return _showGlassSheet<T>(
    context: context,
    builder: builder,
    backgroundColor: backgroundColor,
    barrierLabel: barrierLabel,
    isDismissible: isDismissible,
    useRootNavigator: useRootNavigator,
    showDragHandle: showDragHandle,
    useSafeArea: useSafeArea,
    routeSettings: routeSettings,
  );
}

/// 對齊 m3e_core 1.1.6 `showM3EModalBottomSheet` 的內容包裝。
Widget _wrapM3ESheet(
  Widget child, {
  Color? backgroundColor,
  double? elevation,
  bool? showDragHandle,
  M3EBottomSheetStyle? style,
  M3EMotion? motion,
}) {
  M3EBottomSheetStyle? merged(M3EBottomSheetStyle? base) => base?.copyWith(
    backgroundColor: backgroundColor,
    elevation: elevation,
    motion: motion,
  );
  if (child is M3EBottomSheet) {
    if (style == null && backgroundColor == null && elevation == null) {
      return child;
    }
    return M3EBottomSheet(
      key: child.key,
      style: merged(child.style ?? style),
      showDragHandle: child.showDragHandle,
      dragHandle: child.dragHandle,
      title: child.title,
      actions: child.actions,
      padding: child.padding,
      backgroundColor: backgroundColor ?? child.backgroundColor,
      animateEntrance: child.animateEntrance,
      child: child.child,
    );
  }
  return M3EBottomSheet(
    style: merged(style),
    showDragHandle: showDragHandle ?? false,
    backgroundColor: backgroundColor,
    child: child,
  );
}

Future<T?> _showGlassSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  String? barrierLabel,
  required bool isDismissible,
  required bool useRootNavigator,
  bool? showDragHandle,
  required bool useSafeArea,
  RouteSettings? routeSettings,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final colorScheme = prismColorSchemeFrom(context);
  final textTheme = Theme.of(context).textTheme;
  // 底部避让只在「悬浮胶囊确实悬在弹层之上」时才让出胶囊高度。
  //
  // 胶囊由壳层宿主（app.dart `_MainLayout` 的 SecondaryMiniPlayerHost Stack）
  // 悬在**内层导航器**之上：推在内层导航器的弹层盖不住它，必须避让。而推在
  // **根导航器**上的弹层（播放页、'/playlist' 等根路由页、useRootNavigator:
  // true）会连壳层一起盖住，胶囊根本不在场 —— 胶囊项必须归零
  // （2026-11-29 报障「播放页等无胶囊页面弹层底部仍多让出一段空带」的根因，
  // 旧实现无条件叠加胶囊高度 76dp）。
  //
  // 胶囊本体只在「有歌 / 非车机 / 非沉浸」时渲染（条件与宿主渲染同源，见
  // secondary_mini_player.dart `_buildHost`），不可见时同样归零。避让在推
  // 路由那一刻算一次，快照读取（listen: false）不建依赖。
  //
  // Dock 抬升项仍由 floatingPlayerBottomAvoidance 按收起进度自算：根导航器
  // 弹层读不到 BottomChromeScope、collapse 恒 1 → 抬升本就是 0。
  final bool capsuleOverSheet =
      !identical(navigator.context, appNavigatorKey.currentContext) &&
      !kCoverFlowImmersiveActive.value &&
      Provider.of<PlayerProvider>(context, listen: false).currentSong != null &&
      !Provider.of<CarModeProvider>(context, listen: false).enabled;
  final double bottomAvoidance =
      floatingPlayerBottomAvoidance(context, includeCapsule: capsuleOverSheet);
  return navigator.push<T>(
    _GlassSheetRoute<T>(
      settings: routeSettings,
      bottomAvoidance: bottomAvoidance,
      // 主题/字体/遮罩色必须在调用方 context 取：route 的 context 不在
      // prism.Theme 内，直接取会回落库的浅色默认（同 glass_dialog.dart）。
      colorScheme: colorScheme,
      fontFamily: textTheme.bodyMedium?.fontFamily,
      fontFamilyFallback: textTheme.bodyMedium?.fontFamilyFallback,
      barrierColor: colorScheme.modalScrim,
      barrierLabel: barrierLabel ?? '关闭',
      barrierDismissible: isDismissible,
      backgroundColor: backgroundColor,
      showDragHandle: showDragHandle ?? true,
      useSafeArea: useSafeArea,
      builder: builder,
    ),
  );
}

/// 玻璃弹层路由：托盘从底部升起的过渡 + prism 玻璃面板。
///
/// 层级复用 prism 自身 sheet route 的 [prism.ElevatedSurfaceTheme]，
/// 表面用 [prism.LiquidGlass] 按当前档位绘制；内容由调用方 builder
/// 提供，其交互/滚动行为不变。
class _GlassSheetRoute<T> extends PopupRoute<T>
    with PredictiveBackSheetRoute<T> {
  _GlassSheetRoute({
    super.settings,
    required this.colorScheme,
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.barrierColor,
    required this.barrierLabel,
    required this.barrierDismissible,
    required this.backgroundColor,
    required this.showDragHandle,
    required this.useSafeArea,
    required this.bottomAvoidance,
    required this.builder,
  });

  final prism.ColorScheme colorScheme;
  final String? fontFamily;
  final List<String>? fontFamilyFallback;

  @override
  final Color barrierColor;

  @override
  final String barrierLabel;

  @override
  final bool barrierDismissible;

  final Color? backgroundColor;
  final bool showDragHandle;
  final bool useSafeArea;

  /// 调用方 context 就绪的悬浮播放器底部避让量（dp），由 pane 加到底部 padding。
  final double bottomAvoidance;

  final WidgetBuilder builder;

  /// 面板内容高度（由 [_GlassSheetPane] 回填），供拖拽换算。拖拽位移与
  /// 面板视觉位移共用同一个数，保证 1:1 跟手（数值本身略有偏差无所谓）。
  final ValueNotifier<double> contentHeight = ValueNotifier<double>(0);

  /// 是否正在拖拽：拖拽中面板位移走线性 1:1；松手弹回/入场才用
  /// easeOutBack 的过冲做回弹（见 _GlassSheetPane 的曲线分支）。
  /// 用 ValueNotifier 让 pane 能订阅（pane 是独立 StatelessWidget）。
  final ValueNotifier<bool> dragging = ValueNotifier<bool>(false);

  void _dragStart() {
    // 系统预测性返回进行中：禁止面板内部拖拽与协调器争夺同一 controller。
    if (isPredictingBack) return;
    dragging.value = true;
  }

  void _dragUpdate(double delta) {
    if (isPredictingBack) return;
    final controller = this.controller;
    if (controller == null) return;
    // 向下拖（delta 为正）→ value 变小 → 面板下滑。
    final double next =
        controller.value - delta / math.max(contentHeight.value, 1.0);
    controller.value = next.clamp(0.0, 1.0);
  }

  void _dragEnd(double velocity) {
    if (isPredictingBack) {
      dragging.value = false;
      return;
    }
    dragging.value = false;
    final controller = this.controller;
    if (controller == null) return;
    // 甩得够快（px/s）、或已拖过 1/3，就收起；否则弹回原位。
    final bool shouldClose = velocity > 700 || controller.value < 0.67;
    if (shouldClose) {
      // 直接出栈：reverse 过渡会把面板带着滑落下屏（不走 easeOutBack）。
      navigator?.maybePop();
    } else {
      // 线性 animateTo；弹回的过冲由面板的 easeOutBack 分支承担。
      controller.animateTo(1);
    }
  }

  @override
  void handleStartStateBackGesture({double progress = 0.0}) {
    // 预测手势接管时先退出内部拖拽态。
    dragging.value = false;
    super.handleStartStateBackGesture(progress: progress);
  }

  @override
  Duration get transitionDuration => const Duration(milliseconds: 500);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 320);

  // 入场/退出的缓动曲线由面板内部的 `Curves.easeOutBack` /
  // `Curves.easeOut` 承担（见 _GlassSheetPane）。这里不返回 custom
  // simulation：AnimationController 的值域是 [0,1]，弹簧 simulation 的
  // 过冲会被 clamp 掉，反而既没有回弹又拖长了时长。
  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      // 弹层玻璃恒为标准档：极致 / 自定义档只作用于常驻界面（见
      // GlassPopupStandardScope）。挂在最外层，pane 与 builder 内容里的
      // glassPillStyleOf 一并命中。
      child: GlassPopupStandardScope(
        child: prism.ElevatedSurfaceTheme(
          child: prism.Theme(
            data: prism.ThemeData(
              colorScheme: colorScheme,
              fontFamily: fontFamily,
              fontFamilyFallback: fontFamilyFallback,
            ),
            child: Align(
              alignment: Alignment.bottomCenter,
              widthFactor: 1,
              heightFactor: 1,
              child: _GlassSheetPane(
                animation: animation,
                colorScheme: colorScheme,
                backgroundColor: backgroundColor,
                showDragHandle: showDragHandle,
                useSafeArea: useSafeArea,
                bottomAvoidance: bottomAvoidance,
                builder: builder,
                onHeightMeasured: (h) => contentHeight.value = h,
                onDragStart: _dragStart,
                onDragUpdate: _dragUpdate,
                onDragEnd: _dragEnd,
                dragging: dragging,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 玻璃托盘面板：底部大圆角玻璃 + 拖拽把手 + 页面 builder。
///
/// 入场用 [prism.LiquidGlassFade] 承载透明度而非普通 [Opacity]，避免
/// `OpacityLayer` 令玻璃采不到正确背景（同 secondary_mini_player 的修复）。
class _GlassSheetPane extends StatelessWidget {
  const _GlassSheetPane({
    required this.animation,
    required this.colorScheme,
    required this.backgroundColor,
    required this.showDragHandle,
    required this.useSafeArea,
    required this.bottomAvoidance,
    required this.builder,
    required this.onHeightMeasured,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.dragging,
  });

  final Animation<double> animation;
  final prism.ColorScheme colorScheme;
  final Color? backgroundColor;
  final bool showDragHandle;
  final bool useSafeArea;

  /// 悬浮播放器底部避让量（dp），由调用方 context 取好后传入。
  final double bottomAvoidance;

  final WidgetBuilder builder;

  /// 面板实测高度回填给 route，供拖拽换算「1.0 = 一个面板高度」。
  final ValueChanged<double> onHeightMeasured;

  /// 拖动开始。
  final VoidCallback onDragStart;

  /// 拖动增量（向下为正，dp）。
  final ValueChanged<double> onDragUpdate;

  /// 松手速度（dp/s，向下为正）。
  final ValueChanged<double> onDragEnd;

  /// route 的拖拽状态：拖拽中位移走线性 1:1，否则走 easeOutBack 回弹。
  final ValueNotifier<bool> dragging;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    // 面板高度上限：M3E/原生托盘的 isScrollControlled 语义是「允许超过默认
    // 9/16 屏高」，这里统一给到 90% 屏高，内容自身决定实际高度（Column 取
    // min）。builder 内部若用 ListView / Expanded 也有确定的上界，不会无界。
    final double maxHeight = mq.size.height * 0.9;
    final style = glassPillStyleOf(context);
    // 系统手势条净空：min(padding.bottom, viewPadding.bottom)。
    //
    // 路由继承的 padding.bottom 被壳层/宿主动过手脚 —— Scaffold 的 Dock 槽位、
    // 宿主为页面列表注入的胶囊预留（76dp）—— 直接给 SafeArea 吃会与下面的
    // 避让项双份计入（2026-11-29 报障「歌单评论等页面弹层底部仍过高」的根因：
    // 胶囊预留被 SafeArea 与避让各算一次）。
    // viewPadding 是系统 inset 本体、不被任何层改写；min 后键盘弹出时归零
    // （padding.bottom 被 viewInsets 吃掉、宿主预留同步关闸），不会把内容
    // 双重上推。
    final double systemInset = math.min(
      mq.padding.bottom,
      mq.viewPadding.bottom,
    );
    return AnimatedBuilder(
      animation: Listenable.merge([dragging, animation]),
      builder: (context, child) {
        final double v = animation.value;
        // 位移：内部拖拽走 1:1 线性；其余（入场/松手弹回）走 easeOut。
        final double eased = Curves.easeOut.transform(v.clamp(0.0, 1.0));
        final double slide = dragging.value
            ? (1 - v) * 600.0
            : (1 - eased) * 140.0;
        return Transform.translate(
          offset: Offset(0, slide),
          child: prism.LiquidGlassFade(
            opacity: AlwaysStoppedAnimation<double>(eased),
            child: child!,
          ),
        );
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 面板高度只在首帧/尺寸变化时量一次，回填给 route 做拖拽换算。
          onHeightMeasured(constraints.maxHeight);
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: mq.size.width,
              maxHeight: maxHeight,
            ),
            child: SizedBox(
              width: mq.size.width,
              child: prism.LiquidGlass(
                style: style,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(28),
                ),
                // 底部让位两段，都显式计算：系统手势条净空（systemInset，
                // useSafeArea 时计入）+ 悬浮胶囊/Dock 避让（bottomAvoidance，
                // 仅胶囊悬在弹层之上时含胶囊项，见 _showGlassSheet 的
                // capsuleOverSheet）。键盘弹出时胶囊已被 ImeCollapse 收没、
                // systemInset 被 viewInsets 吃掉归零，避免双重上推。
                child: ValueListenableBuilder<bool>(
                  valueListenable: kTextInputFocused,
                  builder: (context, imeVisible, child) => Padding(
                    padding: EdgeInsets.only(
                      bottom: 8 +
                          (useSafeArea ? systemInset : 0.0) +
                          (imeVisible ? 0.0 : bottomAvoidance),
                    ),
                    child: child,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 拖拽区：把手 + 顶部留白整段都能拖（把手指带很窄，
                      // 只认把手会很难拖）。只用 GestureDetector 而非
                      // DraggableScrollableSheet：后者会和内容自身的滚动容器
                      // 争抢手势，且这里的高度本来由内容决定。
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onVerticalDragStart: (_) => onDragStart(),
                        onVerticalDragUpdate: (d) => onDragUpdate(d.delta.dy),
                        onVerticalDragEnd: (d) =>
                            onDragEnd(d.primaryVelocity ?? 0),
                        // 把手画在居中的窄容器里，**不**给外层紧约束：
                        // SizedBox(height: 28, width: ∞) 会把 SheetDragHandle
                        // 的 28dp 宽度撑成整条屏宽（用户反馈「长条贯穿左右」）。
                        // Align 让把手按自身尺寸居中，拖拽命中区仍是整行。
                        child: Align(
                          alignment: Alignment.topCenter,
                          heightFactor: 1,
                          child: SizedBox(
                            height: 28,
                            width: double.infinity,
                            child: Center(
                              child: showDragHandle
                                  ? const prism.SheetDragHandle()
                                  : const SizedBox.shrink(),
                            ),
                          ),
                        ),
                      ),
                      // Flexible 必须有确定上界：由外层 ConstrainedBox 的
                      // maxHeight 提供（这与把 padded 直接当孩子时一致）。
                      Flexible(
                        child: useSafeArea
                            // 底距已由上面的 systemInset + avoidance 显式承担：
                            // 剥掉路由继承的 padding.bottom，SafeArea 不再吃
                            // 宿主注入的胶囊预留（76dp）与 Dock 槽位，否则与
                            // 避让项双份计入；左右挖孔职责保留。
                            ? MediaQuery.removePadding(
                                removeBottom: true,
                                context: context,
                                child: SafeArea(
                                  top: false,
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: Builder(builder: builder),
                                  ),
                                ),
                              )
                            : Material(
                                type: MaterialType.transparency,
                                child: Builder(builder: builder),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
