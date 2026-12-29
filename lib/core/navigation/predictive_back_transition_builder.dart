import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'predictive_back_style.dart';

/// 本地纯视觉预测转场 builder。
///
/// 与 `material_ui` 的 `PredictiveBackPageTransitionsBuilder` 的关键区别：
/// **不注册任何 `WidgetsBindingObserver`**。预测手势由全局 `BackCoordinator`
/// 驱动目标路由的 `animation`，这里只按 `route.popGestureInProgress` 与
/// 动画进度渲染跟手视觉，避免多栈场景下每条路由各自 claim。
///
/// 普通 push/pop（未处于预测手势）仍复用框架 `FadeForwardsPageTransitionsBuilder`，
/// 保持与改造前一致的页面转场观感。
class AppPredictiveBackPageTransitionsBuilder extends PageTransitionsBuilder {
  const AppPredictiveBackPageTransitionsBuilder({
    this.style = PredictiveBackAnimationStyle.classic,
  });

  final PredictiveBackAnimationStyle style;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (!route.popGestureInProgress) {
      return const FadeForwardsPageTransitionsBuilder().buildTransitions(
        route,
        context,
        animation,
        secondaryAnimation,
        child,
      );
    }
    return PredictiveBackProgressBuilder(
      animation: animation,
      commitExitFraction: 0.25,
      child: RepaintBoundary(child: child),
      frameBuilder: (context, progress, commitExit, content) =>
          buildAppPredictiveBackVisual(
            context: context,
            style: style,
            progress: progress,
            commitExit: commitExit,
            child: content,
          ),
    );
  }
}

/// 带提交退出进度的预测转场构建器。
///
/// [commitExit] 仅在提交退场阶段从 0→1：页面应按与普通返回相同的节奏快速
/// 淡出，不再只依赖整体 [progress] 的末段淡出，避免松手后页面残留在画面上。
typedef PredictiveBackFrameBuilder = Widget Function(
  BuildContext context,
  double progress,
  double commitExit,
  Widget child,
);

/// 按所选风格把预测手势进度（0=原位，1=完全退出）渲染成页面视觉。
///
/// 所有风格在末段收敛到透明，保证提交退场时不会在路由被移除的瞬间突兀消失；
/// 取消手势时进度原路返回，透明度也会平滑恢复。
Widget buildAppPredictiveBackVisual({
  required BuildContext context,
  required PredictiveBackAnimationStyle style,
  required double progress,
  double commitExit = 0.0,
  required Widget child,
}) {
  final p = progress.clamp(0.0, 1.0);
  final exit = commitExit.clamp(0.0, 1.0);
  if (p <= 0.001 && exit <= 0.001) return child;
  final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
  final sign = direction == TextDirection.ltr ? 1.0 : -1.0;
  // 末段快速淡出，补完提交退场最后一段。
  final endFade = Curves.easeInCubic.transform(
    ((p - 0.82) / 0.18).clamp(0.0, 1.0),
  );
  final endOpacity = 1.0 - endFade;

  double dx = 0;
  double scale = 1.0;
  double opacity = 1.0;
  double flipAngle = 0.0;

  switch (style) {
    case PredictiveBackAnimationStyle.classic:
      dx = sign * 0.06 * p;
      scale = 1.0 - 0.08 * p;
      opacity = 1.0 - 0.12 * p;
    case PredictiveBackAnimationStyle.slide:
      dx = sign * 0.30 * p;
      scale = 1.0 - 0.02 * p;
      opacity = 1.0 - 0.08 * p;
    case PredictiveBackAnimationStyle.zoom:
      scale = 1.0 - 0.16 * p;
      opacity = 1.0 - 0.32 * p;
    case PredictiveBackAnimationStyle.flip:
      dx = sign * 0.08 * p;
      scale = 1.0 - 0.015 * p;
      opacity = 1.0 - 0.15 * p;
      flipAngle = -sign * 0.42 * p;
  }

  Widget visual = child;
  if (style == PredictiveBackAnimationStyle.flip) {
    visual = Transform(
      alignment: direction == TextDirection.ltr
          ? Alignment.centerLeft
          : Alignment.centerRight,
      transform: Matrix4.identity()
        ..setEntry(3, 2, 0.0012)
        ..rotateY(flipAngle),
      child: visual,
    );
  }
  if (dx != 0) {
    visual = FractionalTranslation(
      translation: Offset(dx, 0),
      child: visual,
    );
  }
  if (scale != 1.0) {
    visual = Transform.scale(scale: scale, child: visual);
  }
  final totalOpacity = (opacity * endOpacity * (1.0 - exit)).clamp(0.0, 1.0);
  if (totalOpacity < 0.999) {
    visual = Opacity(opacity: totalOpacity, child: visual);
  }
  return visual;
}

/// 把 `route.animation` 的原始值换算成连续的预测手势进度（0=原位，1=完全退出）。
///
/// 需要单独维护状态的原因：框架 `TransitionRoute.handleCommitBackGesture`
/// 在 `navigator.pop()` 之后会 `reverse(from: upperBound)`，把 controller.value
/// 瞬间重置为 1.0；若直接按 `1 - animation.value` 渲染，提交首帧会从当前跟手
/// 位移跳回原位再重播退场。这里在状态转 `reverse` 的瞬间记住已拖到的进度，
/// 提交阶段从该进度连续补完到 1.0；取消回弹仍按 `1 - animation.value` 回原位。
class PredictiveBackProgressBuilder extends StatefulWidget {
  const PredictiveBackProgressBuilder({
    super.key,
    required this.animation,
    this.builder,
    this.frameBuilder,
    this.commitExitFraction = 0.25,
    required this.child,
  }) : assert(builder != null || frameBuilder != null);

  final Animation<double> animation;
  final Widget Function(
    BuildContext context,
    double progress,
    Widget child,
  )? builder;

  /// 可选：带提交退出进度的构建器（用于让提交阶段按普通返回的速度快速淡出）。
  final PredictiveBackFrameBuilder? frameBuilder;

  /// 提交退场在反向动画前多少比例内完成；与 FadeForwards 普通返回的
  /// 淡出区间（前 25%）对齐，避免松手后页面残留在画面上。
  final double commitExitFraction;

  final Widget child;

  @override
  State<PredictiveBackProgressBuilder> createState() =>
      _PredictiveBackProgressBuilderState();
}

class _PredictiveBackProgressBuilderState
    extends State<PredictiveBackProgressBuilder> {
  late Animation<double> _animation;
  double _lastDragProgress = 0;
  double? _commitStartProgress;

  /// 是否已进入“提交退场”（dismiss keyframe reverse）。不能只看
  /// `animation.status == reverse`：框架提交时先 `reverse()` 再
  /// `reverse(from: 1.0)`，中间会瞬时经过 completed/forward，若按 status
  /// 清空会把刚刚记下的跟手进度丢掉。
  bool _committing = false;

  @override
  void initState() {
    super.initState();
    _attach(widget.animation);
  }

  @override
  void didUpdateWidget(covariant PredictiveBackProgressBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.animation, oldWidget.animation)) {
      _detach(_animation);
      _attach(widget.animation);
    }
  }

  @override
  void dispose() {
    _detach(_animation);
    super.dispose();
  }

  void _attach(Animation<double> animation) {
    _animation = animation;
    _lastDragProgress = (1.0 - animation.value).clamp(0.0, 1.0);
    _commitStartProgress = null;
    _committing = false;
    animation.addListener(_onTick);
    animation.addStatusListener(_onStatus);
  }

  void _detach(Animation<double> animation) {
    animation.removeListener(_onTick);
    animation.removeStatusListener(_onStatus);
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.reverse) {
      if (!_committing) {
        _committing = true;
        _commitStartProgress = _lastDragProgress;
      }
      return;
    }
    if (_committing && status == AnimationStatus.forward) {
      // 真正的新一次起手/取消回弹才退出提交态；提交中 value 被重置为 1.0
      // 时瞬时出现的 completed 不清理 _commitStartProgress。
      _committing = false;
      _commitStartProgress = null;
      _lastDragProgress = (1.0 - _animation.value).clamp(0.0, 1.0);
    }
  }

  void _onTick() {
    final status = _animation.status;
    final raw = (1.0 - _animation.value).clamp(0.0, 1.0);
    if (status == AnimationStatus.reverse) {
      if (!_committing) {
        _committing = true;
        _commitStartProgress = _lastDragProgress;
      }
      return;
    }
    if (_committing) return;
    _lastDragProgress = raw;
  }

  double get _progress {
    final raw = (1.0 - _animation.value).clamp(0.0, 1.0);
    if (_committing) {
      final start = _commitStartProgress;
      if (start != null) {
        return (start + (1.0 - start) * raw).clamp(0.0, 1.0);
      }
    }
    return raw;
  }

  ({double progress, double commitExit}) get _frame {
    final raw = (1.0 - _animation.value).clamp(0.0, 1.0);
    if (!_committing) {
      return (progress: raw, commitExit: 0.0);
    }
    final start = _commitStartProgress ?? _lastDragProgress;
    final fraction = widget.commitExitFraction <= 0
        ? 1.0
        : widget.commitExitFraction;
    final exit = (raw / fraction).clamp(0.0, 1.0);
    return (
      progress: (start + (1.0 - start) * exit).clamp(0.0, 1.0),
      commitExit: exit,
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      child: widget.child,
      builder: (context, child) {
        final frameBuilder = widget.frameBuilder;
        if (frameBuilder != null) {
          final frame = _frame;
          return frameBuilder(
            context,
            frame.progress,
            frame.commitExit,
            child!,
          );
        }
        return widget.builder!(context, _progress, child!);
      },
    );
  }
}