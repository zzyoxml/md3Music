import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../build_flags.dart';
import '../layout/responsive_layout.dart' show isDesktopLayout;
import 'back_intent.dart';

/// 底部彈窗的預測返回：跟手時以底部中央為軸縮小，提交後才照常往下收起。
///
/// 數值取自 Material Components Android 的 `MaterialBottomContainerBackHelper`：
/// 寬度最多縮 48dp、進度曲線 (0.1, 0.1, 0, 1)、取消 100ms 回位。
/// 原生另外把高度縮減限制在 24dp；這裡改為等比縮放，避免內容變形。
///
/// 縮放不寫進 `route.animation`（那是彈窗的升降位置），所以由路由自己實作
/// [StateBackPredictable]，手勢仍由 `BackCoordinator` 統一仲裁。
mixin PredictiveBackSheetRoute<T> on PopupRoute<T>
    implements StateBackPredictable {
  static const double _maxShrinkWidth = 48;

  /// Material 3 底部彈窗的預設最大寬度。
  static const double _maxSheetWidth = 640;
  static const Curve _progressCurve = Cubic(0.1, 0.1, 0, 1);

  AnimationController? _shrink;
  bool _predicting = false;

  /// 手勢進行中；彈窗內部拖曳應讓位。
  bool get isPredictingBack => _predicting;

  @override
  void install() {
    super.install();
    _shrink = AnimationController(
      vsync: navigator!,
      duration: const Duration(milliseconds: 100),
    );
  }

  @override
  void dispose() {
    _shrink?.dispose();
    _shrink = null;
    super.dispose();
  }

  @override
  bool get canPredictStateBack => isCurrent && popGestureEnabled;

  @override
  void handleStartStateBackGesture({double progress = 0.0}) {
    _predicting = true;
    _shrink?.value = _progressCurve.transform(progress.clamp(0.0, 1.0));
  }

  @override
  void handleUpdateStateBackGestureProgress({required double progress}) {
    _shrink?.value = _progressCurve.transform(progress.clamp(0.0, 1.0));
  }

  @override
  void handleCancelStateBackGesture() {
    _predicting = false;
    _shrink?.animateBack(0, curve: Curves.fastOutSlowIn);
  }

  @override
  void handleCommitStateBackGesture() {
    _predicting = false;
    // 維持縮小後的大小，由彈窗自己的退場動畫往下收起。
    if (isCurrent) navigator?.pop();
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final width = math.min(MediaQuery.sizeOf(context).width, _maxSheetWidth);
    return ScaleTransition(
      alignment: Alignment.bottomCenter,
      scale: Tween<double>(
        begin: 1,
        end: width <= _maxShrinkWidth ? 1 : 1 - _maxShrinkWidth / width,
      ).animate(_shrink!),
      child: super.buildTransitions(
        context,
        animation,
        secondaryAnimation,
        child,
      ),
    );
  }
}

class _PredictiveModalBottomSheetRoute<T> extends ModalBottomSheetRoute<T>
    with PredictiveBackSheetRoute<T> {
  _PredictiveModalBottomSheetRoute({
    required super.builder,
    required super.isScrollControlled,
    super.capturedThemes,
    super.barrierLabel,
    super.barrierOnTapHint,
    super.backgroundColor,
    super.elevation,
    super.shape,
    super.clipBehavior,
    super.constraints,
    super.modalBarrierColor,
    super.isDismissible,
    super.enableDrag,
    super.showDragHandle,
    super.scrollControlDisabledMaxHeightRatio,
    super.settings,
    super.transitionAnimationController,
    super.anchorPoint,
    super.useSafeArea,
    super.sheetAnimationStyle,
  });
}

/// 底部彈窗要放進哪個 Navigator。
///
/// 手機／平板的迷你播放器與底欄疊在分頁的內層 Navigator 之上，彈窗放在內層會被
/// 它們蓋住，所以一律放到根 Navigator。桌面與 TV 沒有懸浮播放器，維持在最近的
/// Navigator（桌面彈窗留在面板內，TV 的焦點校正也只認得分頁內的節點）。
NavigatorState sheetNavigatorOf(
  BuildContext context, {
  bool useRootNavigator = false,
}) => Navigator.of(
  context,
  rootNavigator: useRootNavigator || !(kTvBuild || isDesktopLayout(context)),
);

/// 與 [showModalBottomSheet] 相同，另支援預測返回；Navigator 見 [sheetNavigatorOf]。
Future<T?> showPredictiveModalBottomSheet<T>({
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
  bool useSafeArea = false,
  RouteSettings? routeSettings,
  AnimationController? transitionAnimationController,
  Offset? anchorPoint,
  AnimationStyle? sheetAnimationStyle,
}) {
  final navigator = sheetNavigatorOf(
    context,
    useRootNavigator: useRootNavigator,
  );
  final localizations = MaterialLocalizations.of(context);
  final theme = Theme.of(context);
  return navigator.push(
    _PredictiveModalBottomSheetRoute<T>(
      builder: builder,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      isScrollControlled: isScrollControlled,
      scrollControlDisabledMaxHeightRatio: scrollControlDisabledMaxHeightRatio,
      barrierLabel: barrierLabel ?? localizations.scrimLabel,
      barrierOnTapHint: localizations.scrimOnTapHint(
        localizations.bottomSheetLabel,
      ),
      backgroundColor: backgroundColor,
      elevation: elevation,
      shape: shape,
      clipBehavior: clipBehavior,
      constraints: constraints,
      isDismissible: isDismissible,
      modalBarrierColor:
          barrierColor ??
          theme.bottomSheetTheme.modalBarrierColor ??
          theme.colorScheme.scrim.withValues(alpha: 0.32),
      enableDrag: enableDrag,
      showDragHandle: showDragHandle,
      settings: routeSettings,
      transitionAnimationController: transitionAnimationController,
      anchorPoint: anchorPoint,
      useSafeArea: useSafeArea,
      sheetAnimationStyle: sheetAnimationStyle,
    ),
  );
}
