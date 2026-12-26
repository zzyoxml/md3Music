import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// 封面横滑切歌的最大偏离角（相对水平方向，度）。
///
/// 超过该角度的拖动不再算横滑（归竖向：下拉收起；收起被禁用时由竖向
/// 识别器吞掉，什么都不发生），避免下滑封面时带一点横向分量就误触发切歌。
///
/// 为什么需要显式限制：没有角度判据时，Flutter 手势竞技场里横向识别器只
/// 累计 dx、竖向识别器只累计 dy，谁的主轴先越过 touch slop 谁认领 —— 等价于
/// 以 45°（cosθ = sinθ）为界。收窄到 30° 后还必须让竖向识别器按同一判据
/// 互补认领：竖屏封面页外层还有只看 dx 的 PageView 横滑识别器，若只让横滑
/// 识别器拒绝 30°~45° 的斜下拖拽而不接管竖向，手势会被 PageView 抢走变成
/// 切页签（详见 [CoverSwipeGestureDetector] / [CoverPullGestureDetector]）。
const double kCoverSwipeMaxAngleDegrees = 30.0;

final double _kCoverSwipeMaxSlope =
    math.tan(kCoverSwipeMaxAngleDegrees * math.pi / 180.0);

/// 位移方向是否落在水平方向 ±[kCoverSwipeMaxAngleDegrees] 的范围内。
///
/// 恰好 30° 归横滑；纯竖向（dx 为 0）为 false。调用方需先确认位移已越过
/// touch slop，零位移不在本函数的判据内。
bool isCoverSwipeHorizontalDelta(Offset delta) {
  final double dx = delta.dx.abs();
  final double dy = delta.dy.abs();
  return dy <= dx * _kCoverSwipeMaxSlope;
}

/// 本次拖动的全局起点与最新位置。横 / 竖两个识别器共用同一套判据，
/// 都按「总位移 + 起手角度」判定，而不是各看各的主轴。
class _CoverDragTravel {
  Offset _origin = Offset.zero;
  Offset _current = Offset.zero;

  Offset get delta => _current - _origin;

  void start(Offset position) {
    _origin = position;
    _current = position;
  }

  void moveTo(Offset position) {
    _current = position;
  }
}

/// 封面横滑识别器：总位移越过 touch slop 且起手角度 ≤ 30° 才认领手势。
class CoverHorizontalDragGestureRecognizer
    extends HorizontalDragGestureRecognizer {
  CoverHorizontalDragGestureRecognizer({super.debugOwner});

  final _CoverDragTravel _travel = _CoverDragTravel();

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _travel.start(event.position);
    super.addAllowedPointer(event);
  }

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    _travel.start(event.position);
    super.addAllowedPointerPanZoom(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) {
      _travel.moveTo(event.position);
    } else if (event is PointerPanZoomUpdateEvent) {
      _travel.moveTo(event.position + event.pan);
    }
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    final Offset delta = _travel.delta;
    if (delta.distance <= computeHitSlop(pointerDeviceKind, gestureSettings)) {
      return false;
    }
    return isCoverSwipeHorizontalDelta(delta);
  }

  @override
  String get debugDescription => 'cover horizontal swipe drag';
}

/// 封面竖向识别器（下拉收起）：与 [CoverHorizontalDragGestureRecognizer]
/// 互补 —— 总位移越过 touch slop 且起手角度 > 30° 时认领。
///
/// 用总位移判定（而不是 dy）是为了在 d 刚过 slop 时立即认领：此刻
/// dx = d·cosθ < slop，早于外层 PageView 的 dx > slop，保证 30°~45° 的斜下
/// 拖拽不会漏给 PageView 变成切页签。
class CoverVerticalDragGestureRecognizer extends VerticalDragGestureRecognizer {
  CoverVerticalDragGestureRecognizer({super.debugOwner});

  final _CoverDragTravel _travel = _CoverDragTravel();

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _travel.start(event.position);
    super.addAllowedPointer(event);
  }

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    _travel.start(event.position);
    super.addAllowedPointerPanZoom(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) {
      _travel.moveTo(event.position);
    } else if (event is PointerPanZoomUpdateEvent) {
      _travel.moveTo(event.position + event.pan);
    }
    super.handleEvent(event);
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    final Offset delta = _travel.delta;
    if (delta.distance <= computeHitSlop(pointerDeviceKind, gestureSettings)) {
      return false;
    }
    return !isCoverSwipeHorizontalDelta(delta);
  }

  @override
  String get debugDescription => 'cover vertical drag';
}

/// 封面横滑手势层：等价于只挂 `onHorizontalDrag*` 的 [GestureDetector]，
/// 但识别器换成带 30° 角度判据的 [CoverHorizontalDragGestureRecognizer]。
///
/// 注意：单独使用本组件且竞技场里没有其他识别器时，pointerDown 会立刻
/// 认领手势，角度判据不起作用；生产里封面外层总有 [CoverPullGestureDetector]
/// 的点击 / 竖向识别器或 PageView 参与竞技场，测试角度时也需带竞争识别器。
class CoverSwipeGestureDetector extends StatelessWidget {
  const CoverSwipeGestureDetector({
    super.key,
    this.onStart,
    this.onUpdate,
    this.onEnd,
    this.onCancel,
    required this.child,
  });

  final GestureDragStartCallback? onStart;
  final GestureDragUpdateCallback? onUpdate;
  final GestureDragEndCallback? onEnd;
  final GestureDragCancelCallback? onCancel;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final DeviceGestureSettings? gestureSettings =
        MediaQuery.maybeGestureSettingsOf(context);
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        CoverHorizontalDragGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<
              CoverHorizontalDragGestureRecognizer
            >(
              () => CoverHorizontalDragGestureRecognizer(debugOwner: this),
              (CoverHorizontalDragGestureRecognizer instance) {
                instance
                  ..onStart = onStart
                  ..onUpdate = onUpdate
                  ..onEnd = onEnd
                  ..onCancel = onCancel
                  ..dragStartBehavior = DragStartBehavior.start
                  ..gestureSettings = gestureSettings;
              },
            ),
      },
      semantics: _CoverSwipeSemanticsDelegate(
        onStart: onStart,
        onUpdate: onUpdate,
        onEnd: onEnd,
      ),
      child: child,
    );
  }
}

/// 封面区域的「点击 + 下拉收起」手势层：等价于挂 `onTap` + `onVerticalDrag*`
/// 的 [GestureDetector]，但竖向识别器换成带 30° 角度判据的
/// [CoverVerticalDragGestureRecognizer]。
///
/// 即使四个竖向回调全为 null（`_coverPullToCollapseEnabled == false` 的
/// dock / 车机模式），也注册一个 no-op 竖向识别器作 sink：>30° 的斜下拖拽
/// 被它吞掉，不会漏给外层 PageView 误切页签（下拉收起本身仍不可用）。
class CoverPullGestureDetector extends StatelessWidget {
  const CoverPullGestureDetector({
    super.key,
    this.onTap,
    this.onVerticalDragStart,
    this.onVerticalDragUpdate,
    this.onVerticalDragEnd,
    this.onVerticalDragCancel,
    required this.child,
  });

  final GestureTapCallback? onTap;
  final GestureDragStartCallback? onVerticalDragStart;
  final GestureDragUpdateCallback? onVerticalDragUpdate;
  final GestureDragEndCallback? onVerticalDragEnd;
  final GestureDragCancelCallback? onVerticalDragCancel;
  final Widget child;

  static void _noopDragStart(DragStartDetails _) {}

  @override
  Widget build(BuildContext context) {
    final DeviceGestureSettings? gestureSettings =
        MediaQuery.maybeGestureSettingsOf(context);
    final bool hasVerticalDrag =
        onVerticalDragStart != null ||
        onVerticalDragUpdate != null ||
        onVerticalDragEnd != null ||
        onVerticalDragCancel != null;
    final gestures = <Type, GestureRecognizerFactory>{};
    if (onTap != null) {
      gestures[TapGestureRecognizer] =
          GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            () => TapGestureRecognizer(debugOwner: this),
            (TapGestureRecognizer instance) {
              instance
                ..onTap = onTap
                ..gestureSettings = gestureSettings;
            },
          );
    }
    gestures[CoverVerticalDragGestureRecognizer] =
        GestureRecognizerFactoryWithHandlers<CoverVerticalDragGestureRecognizer>(
          () => CoverVerticalDragGestureRecognizer(debugOwner: this),
          (CoverVerticalDragGestureRecognizer instance) {
            instance
              ..onStart = onVerticalDragStart ?? _noopDragStart
              ..onUpdate = onVerticalDragUpdate
              ..onEnd = onVerticalDragEnd
              ..onCancel = onVerticalDragCancel
              ..dragStartBehavior = DragStartBehavior.start
              ..gestureSettings = gestureSettings;
          },
        );
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: gestures,
      semantics: _CoverPullSemanticsDelegate(
        onTap: onTap,
        onVerticalDragStart: hasVerticalDrag ? onVerticalDragStart : null,
        onVerticalDragUpdate: hasVerticalDrag ? onVerticalDragUpdate : null,
        onVerticalDragEnd: hasVerticalDrag ? onVerticalDragEnd : null,
      ),
      child: child,
    );
  }
}

// 语义委托：RawGestureDetector 默认委托按「精确识别器类型」查表
// （recognizers[HorizontalDragGestureRecognizer]），自定义子类查不到会让
// 原来 GestureDetector 暴露给读屏的拖动动作消失。这里按 Flutter 默认委托
// 的口径补齐横 / 竖向拖动语义动作与点击动作。

Offset _centerOf(RenderBox box) =>
    Offset(box.size.width / 2, box.size.height / 2);

class _CoverSwipeSemanticsDelegate extends SemanticsGestureDelegate {
  const _CoverSwipeSemanticsDelegate({
    this.onStart,
    this.onUpdate,
    this.onEnd,
  });

  final GestureDragStartCallback? onStart;
  final GestureDragUpdateCallback? onUpdate;
  final GestureDragEndCallback? onEnd;

  @override
  void assignSemantics(RenderSemanticsGestureHandler renderObject) {
    if (onStart == null && onUpdate == null && onEnd == null) return;
    renderObject.onHorizontalDragUpdate = (DragUpdateDetails details) {
      final Offset localCenter = _centerOf(renderObject);
      final Matrix4 transform = renderObject.getTransformTo(null);
      final Offset globalCenter = MatrixUtils.transformPoint(
        transform,
        localCenter,
      );
      final Offset newLocalOffset = localCenter + details.delta;
      final Offset newGlobalOffset = MatrixUtils.transformPoint(
        transform,
        newLocalOffset,
      );
      onStart?.call(
        DragStartDetails(
          localPosition: localCenter,
          globalPosition: globalCenter,
        ),
      );
      onUpdate?.call(details);
      onEnd?.call(
        DragEndDetails(
          primaryVelocity: 0.0,
          localPosition: newLocalOffset,
          globalPosition: newGlobalOffset,
        ),
      );
    };
  }
}

class _CoverPullSemanticsDelegate extends SemanticsGestureDelegate {
  const _CoverPullSemanticsDelegate({
    this.onTap,
    this.onVerticalDragStart,
    this.onVerticalDragUpdate,
    this.onVerticalDragEnd,
  });

  final GestureTapCallback? onTap;
  final GestureDragStartCallback? onVerticalDragStart;
  final GestureDragUpdateCallback? onVerticalDragUpdate;
  final GestureDragEndCallback? onVerticalDragEnd;

  @override
  void assignSemantics(RenderSemanticsGestureHandler renderObject) {
    renderObject.onTap = onTap;
    if (onVerticalDragStart == null &&
        onVerticalDragUpdate == null &&
        onVerticalDragEnd == null) {
      return;
    }
    renderObject.onVerticalDragUpdate = (DragUpdateDetails details) {
      final Offset localCenter = _centerOf(renderObject);
      final Matrix4 transform = renderObject.getTransformTo(null);
      final Offset globalCenter = MatrixUtils.transformPoint(
        transform,
        localCenter,
      );
      final Offset newLocalOffset = localCenter + details.delta;
      final Offset newGlobalOffset = MatrixUtils.transformPoint(
        transform,
        newLocalOffset,
      );
      onVerticalDragStart?.call(
        DragStartDetails(
          localPosition: localCenter,
          globalPosition: globalCenter,
        ),
      );
      onVerticalDragUpdate?.call(details);
      onVerticalDragEnd?.call(
        DragEndDetails(
          primaryVelocity: 0.0,
          localPosition: newLocalOffset,
          globalPosition: newGlobalOffset,
        ),
      );
    };
  }
}