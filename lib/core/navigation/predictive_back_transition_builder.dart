import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show SwipeEdge;
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../providers/theme_provider.dart';
import '../layout/ui_density.dart';
import '../widgets/app_background.dart';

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
  const AppPredictiveBackPageTransitionsBuilder();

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
      commitExitFraction: 0.5,
      child: RepaintBoundary(child: child),
      frameBuilder: (context, progress, commitExit, content) =>
          buildAppPredictiveBackVisual(
            context: context,
            progress: progress,
            commitExit: commitExit,
            child: content,
          ),
    );
  }
}

/// 带提交退出进度的预测转场构建器。
///
/// commitExit 仅在提交退场阶段从 0→1，此时 progress 停在松手时的值。
typedef PredictiveBackFrameBuilder = Widget Function(
  BuildContext context,
  double progress,
  double commitExit,
  Widget child,
);

/// 目前手勢從哪一側滑入，以及手指相對起點的垂直位移（邏輯像素）。
typedef PredictiveBackPointer = ({SwipeEdge edge, double dy});

/// 由 `BackCoordinator` 寫入；手勢結束後保留最後的值，讓退場從原處接續。
final ValueNotifier<PredictiveBackPointer> kPredictiveBackPointer =
    ValueNotifier((edge: SwipeEdge.left, dy: 0.0));

// 以下數值與 Flutter `PredictiveBackPageTransitionsBuilder` 一致。
const double _kMinScale = 0.90;
const double _kDivisionFactor = 20.0;
const double _kMargin = 8.0;
const double _kExitShiftFactor = 0.1;
const double _kFallbackCornerRadius = 32.0;

/// 把預測手勢渲染成 Android 標準的返回視覺：縮小、朝滑動方向輕移、
/// 跟隨手指上下微移，並套上螢幕圓角。
///
/// [progress] 是手勢進度（0=原位，1=拖到底）；提交後停在鬆手時的值，
/// 由 [commitExit]（0→1）接手淡出、滑出並恢復大小。
///
/// App 內頁面都在同一個 Activity，系統無法代為繪製，只能由這裡處理；
/// 「返回桌面」則由系統繪製，見 `SystemBackScope`。
Widget buildAppPredictiveBackVisual({
  required BuildContext context,
  required double progress,
  double commitExit = 0.0,
  required Widget child,
}) {
  final pane = _PaneRef();
  child = _WallpaperBacked(pane: pane, child: child);
  final p = progress.clamp(0.0, 1.0);
  final exit = Curves.easeInOutCubicEmphasized.transform(
    commitExit.clamp(0.0, 1.0),
  );
  if (p <= 0.001 && exit <= 0.001) return _PaneMarker(pane: pane, child: child);

  final size = MediaQuery.sizeOf(context);
  final pointer = kPredictiveBackPointer.value;
  double maxShift(double extent) =>
      (extent / _kDivisionFactor - _kMargin).clamp(0.0, double.infinity);
  final dx =
      (pointer.edge == SwipeEdge.right ? -1 : 1) * maxShift(size.width) * p;
  // 接近原位時收斂到 0，取消回彈才不會在最後一幀跳動。
  final dy =
      Curves.easeOut.transform(
        (pointer.dy.abs() / size.height).clamp(0.0, 1.0),
      ) *
      pointer.dy.sign *
      maxShift(size.height) *
      (p * 4).clamp(0.0, 1.0);
  final shrink = p * (1.0 - exit);

  final Widget visual = Transform.scale(
    scale: 1.0 - (1.0 - _kMinScale) * shrink,
    child: Transform.translate(
      offset: Offset.lerp(
        Offset(dx, dy),
        Offset(size.height * _kExitShiftFactor, 0),
        exit,
      )!,
      child: ClipRRect(
        borderRadius:
            MediaQuery.maybeDisplayCornerRadiiOf(context) ??
            BorderRadius.circular(_kFallbackCornerRadius * shrink),
        child: child,
      ),
    ),
  );
  return _PaneMarker(
    pane: pane,
    child: exit > 0.001
        ? Opacity(opacity: 1.0 - exit, child: visual)
        : visual,
  );
}

/// 自訂壁紙開啟時頁面是透明的，手勢期間上一頁會直接透出來。
///
/// 這裡讓移動中的頁面自帶一份不透明壁紙，並與全域壁紙逐像素對齊：雙欄面板
/// 只佔部分螢幕，也必須按整屏鋪再裁切，否則起手與收尾會跳一次。
class _WallpaperBacked extends StatelessWidget {
  const _WallpaperBacked({required this.pane, required this.child});

  final _PaneRef pane;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final wallpaper =
        context.watch<ThemeProvider?>()?.useBackgroundImage ?? false;
    if (!wallpaper) return child;

    final anchor = DisplayScaleReference.anchorOf(context);
    const Widget background = AppBackground();
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: anchor is RenderBox && anchor.hasSize
              ? _ScreenAligned(
                  pane: pane,
                  anchor: anchor,
                  screenSize: anchor.size,
                  child: background,
                )
              : background,
        ),
        child,
      ],
    );
  }
}

/// 指向頁面未經手勢變換的外框，供內層背景量測原位。
class _PaneRef {
  RenderBox? box;
}

class _PaneMarker extends SingleChildRenderObjectWidget {
  const _PaneMarker({required this.pane, required super.child});

  final _PaneRef pane;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      pane.box = RenderProxyBox();

  @override
  void updateRenderObject(BuildContext context, RenderProxyBox renderObject) =>
      pane.box = renderObject;
}

/// 以整屏尺寸排版 child，再按頁面原位反向偏移，使它與全域壁紙重合。
class _ScreenAligned extends SingleChildRenderObjectWidget {
  const _ScreenAligned({
    required this.pane,
    required this.anchor,
    required this.screenSize,
    required super.child,
  });

  final _PaneRef pane;
  final RenderBox anchor;
  final Size screenSize;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderScreenAligned(pane, anchor, screenSize);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderScreenAligned renderObject,
  ) => renderObject.update(pane, anchor, screenSize);
}

class _RenderScreenAligned extends RenderShiftedBox {
  _RenderScreenAligned(this._pane, this._anchor, this._screenSize)
    : super(null);

  _PaneRef _pane;
  RenderBox _anchor;
  Size _screenSize;

  void update(_PaneRef pane, RenderBox anchor, Size screenSize) {
    _pane = pane;
    _anchor = anchor;
    if (_screenSize != screenSize) {
      _screenSize = screenSize;
      markNeedsLayout();
    }
    markNeedsPaint();
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    child?.layout(BoxConstraints.tight(_screenSize));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    // 只有繪製時外框的位置才確定。
    final pane = _pane.box;
    if (pane != null && pane.attached && _anchor.attached) {
      (child.parentData! as BoxParentData).offset = -MatrixUtils.transformPoint(
        pane.getTransformTo(_anchor),
        Offset.zero,
      );
    }
    super.paint(context, offset);
  }
}

/// 把 `route.animation` 的原始值换算成连续的预测手势进度（0=原位，1=完全退出）。
///
/// 需要单独维护状态的原因：框架 `TransitionRoute.handleCommitBackGesture`
/// 在 `navigator.pop()` 之后会 `reverse(from: upperBound)`，把 controller.value
/// 瞬间重置为 1.0；若直接按 `1 - animation.value` 渲染，提交首帧会从当前跟手
/// 位移跳回原位再重播退场。这里在状态转 `reverse` 的瞬间记住已拖到的进度，
/// 提交阶段停在该进度，由 commitExit 从 0 走到 1；取消回弹仍按 `1 - animation.value` 回原位。
class PredictiveBackProgressBuilder extends StatefulWidget {
  const PredictiveBackProgressBuilder({
    super.key,
    required this.animation,
    required this.frameBuilder,
    this.commitExitFraction = 0.5,
    required this.child,
  });

  final Animation<double> animation;
  final PredictiveBackFrameBuilder frameBuilder;

  /// 提交退场在反向动画前多少比例内完成；与 Flutter 內建預測返回一致（前 50%）。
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
    return (progress: start, commitExit: exit);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_animation, kPredictiveBackPointer]),
      child: widget.child,
      builder: (context, child) {
        final frame = _frame;
        return widget.frameBuilder(
          context,
          frame.progress,
          frame.commitExit,
          child!,
        );
      },
    );
  }
}