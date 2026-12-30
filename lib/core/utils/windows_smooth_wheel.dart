import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Windows 便携版鼠标滚轮平滑滚动作用域。
///
/// 框架默认 `ScrollPosition.pointerScroll` 对每一格滚轮直接 `forcePixels` 瞬跳，
/// 视觉上是一顿一顿的。本组件仅在 Windows 上包在应用外层：
/// - 通过一个排在命中路径最前的轻量 RenderBox 先向 [PointerSignalResolver] 注册，
///   抢占内层 `Scrollable` 的瞬跳回调（先到先得），不改动任何页面的 ScrollView/Controller；
/// - 对普通滚动位置按放大后的鼠标滚轮增量累加目标偏移，用 `animateTo` 平滑衔接连续滚轮；
/// - 在列表边界（如顶部下拉刷新）、自定义翻页组件（PageView / 歌词 / 封面流等）
///   不抢占滚轮，让原有处理逻辑照常工作；非 Windows 平台原样返回 `child`。
class WindowsSmoothWheelScope extends StatefulWidget {
  const WindowsSmoothWheelScope({
    super.key,
    required this.child,
    @visibleForTesting bool? enabled,
  }) : _enabledOverride = enabled;

  final Widget child;
  final bool? _enabledOverride;

  @override
  State<WindowsSmoothWheelScope> createState() =>
      _WindowsSmoothWheelScopeState();
}

class _WindowsSmoothWheelScopeState extends State<WindowsSmoothWheelScope> {
  static const Duration _duration = Duration(milliseconds: 200);
  static const Curve _curve = Curves.easeOutCubic;

  // Windows 单格滚轮原始 delta 偏小（约 53px），1:1 移动显得距离过短；
  // 只对物理鼠标滚轮放大步长，触控板滚动事件保持原增量。
  static const double _mouseWheelDistanceFactor = 2.75;

  ScrollPosition? _activePosition;
  double _targetOffset = 0;

  bool get _enabled =>
      widget._enabledOverride ?? (!kIsWeb && Platform.isWindows);

  void _clearSession() {
    final pos = _activePosition;
    if (pos != null) {
      pos.isScrollingNotifier.removeListener(_onActiveScrollingChanged);
    }
    _activePosition = null;
  }

  void _onActiveScrollingChanged() {
    final pos = _activePosition;
    if (pos != null && !pos.isScrollingNotifier.value) {
      _clearSession();
    }
  }

  void _stopSession() {
    final pos = _activePosition;
    _clearSession();
    if (pos != null && pos.hasPixels) {
      // 公开接口停住当前动画且保持在原像素，避免依赖子类 goIdle。
      pos.jumpTo(pos.pixels);
    }
  }

  static bool _isPagePhysics(ScrollPhysics physics) {
    ScrollPhysics? p = physics;
    while (p != null) {
      if (p is PageScrollPhysics) return true;
      p = p.parent;
    }
    return false;
  }

  /// 命中路径下从内到外的候选 ScrollPosition（与框架 resolver 的内外层优先级一致）。
  List<ScrollPosition> _positionsUnder(Offset globalPosition, int viewId) {
    final result = HitTestResult();
    GestureBinding.instance.hitTestInView(result, globalPosition, viewId);
    final positions = <ScrollPosition>[];
    final seen = <ScrollPosition>{};
    for (final entry in result.path) {
      final target = entry.target;
      if (target is! RenderObject) continue;
      RenderObject? cur = target;
      while (cur != null) {
        if (cur is RenderViewportBase) {
          final offset = cur.offset;
          if (offset is ScrollPosition && seen.add(offset)) {
            positions.add(offset);
          }
        }
        cur = cur.parent;
      }
    }
    return positions;
  }

  bool _claimWheel(ScrollPosition pos, double delta) {
    if (!pos.hasPixels || _isPagePhysics(pos.physics)) return false;
    if (!pos.physics.shouldAcceptUserOffset(pos)) return false;
    final base = _activePosition == pos ? _targetOffset : pos.pixels;
    final target = (base + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    return target != base;
  }

  void _applyWheel(ScrollPosition pos, double delta) {
    if (!pos.hasPixels || !mounted) return;
    final base = _activePosition == pos ? _targetOffset : pos.pixels;
    final target = (base + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if (target == base && _activePosition == pos) return;
    if (_activePosition != pos) {
      _clearSession();
      _activePosition = pos;
      pos.isScrollingNotifier.addListener(_onActiveScrollingChanged);
    }
    _targetOffset = target;
    pos
        .animateTo(target, duration: _duration, curve: _curve)
        .ignore();
  }

  void _onPointerSignal(PointerSignalEvent event, HitTestEntry entry) {
    if (!_enabled) return;
    if (event is PointerScrollInertiaCancelEvent) {
      _stopSession();
      return;
    }
    if (event is! PointerScrollEvent) return;

    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    final flipAxes = pressed.contains(LogicalKeyboardKey.shiftLeft) ||
        pressed.contains(LogicalKeyboardKey.shiftRight);

    // DrivenScrollActivity 期间 viewport 处于 IgnorePointer，二次 hit-test 会漏掉
    // 内层 viewport；会话进行中优先沿用当前滚动位置，保证连续滚轮稳定累加。
    final candidates = <ScrollPosition>[];
    final active = _activePosition;
    if (active != null) {
      candidates.add(active);
    }
    for (final pos in _positionsUnder(event.position, event.viewId)) {
      if (!candidates.contains(pos)) candidates.add(pos);
    }

    for (final pos in candidates) {
      if (!pos.hasPixels) continue;
      final scrollAxis = pos.axis;
      final effectiveAxis = flipAxes ? flipAxis(scrollAxis) : scrollAxis;
      final factor = event.kind == PointerDeviceKind.mouse
          ? _mouseWheelDistanceFactor
          : 1.0;
      final rawDelta = (effectiveAxis == Axis.horizontal
          ? event.scrollDelta.dx
          : event.scrollDelta.dy) * factor;
      final delta =
          axisDirectionIsReversed(pos.axisDirection) ? -rawDelta : rawDelta;
      if (delta == 0.0) continue;
      if (!_claimWheel(pos, delta)) continue;

      event.respond(allowPlatformDefault: false);
      // 本组件 entry 位于命中路径最前，优先于内层 Scrollable 注册进 resolver，
      // 使内层 pointerScroll 的瞬跳回调不再触发。
      GestureBinding.instance.pointerSignalResolver.register(
        event,
        (_) => _applyWheel(pos, delta),
      );
      return;
    }
  }

  @override
  void dispose() {
    _clearSession();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled) return widget.child;
    return _WheelPriorityBox(
      onPointerSignal: _onPointerSignal,
      onPointerDown: (_) => _clearSession(),
      child: widget.child,
    );
  }
}

/// 将自身 entry 放在命中路径最前（子级保持原相对顺序），并直接转交指针事件。
class _WheelPriorityBox extends SingleChildRenderObjectWidget {
  const _WheelPriorityBox({
    required this.onPointerSignal,
    required this.onPointerDown,
    required super.child,
  });

  final void Function(PointerSignalEvent event, HitTestEntry entry)
      onPointerSignal;
  final ValueChanged<PointerDownEvent> onPointerDown;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderWheelPriorityBox(
      onPointerSignal: onPointerSignal,
      onPointerDown: onPointerDown,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderWheelPriorityBox renderObject,
  ) {
    renderObject.onPointerSignal = onPointerSignal;
    renderObject.onPointerDown = onPointerDown;
  }
}

class _RenderWheelPriorityBox extends RenderProxyBox {
  _RenderWheelPriorityBox({
    required this.onPointerSignal,
    required this.onPointerDown,
  });

  void Function(PointerSignalEvent event, HitTestEntry entry) onPointerSignal;
  ValueChanged<PointerDownEvent> onPointerDown;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    // 先把自己加入路径首位，使滚轮信号能先于内层 Scrollable 在 resolver 登记。
    result.add(BoxHitTestEntry(this, position));
    hitTestChildren(result, position: position);
    return true;
  }

  @override
  void handleEvent(PointerEvent event, covariant HitTestEntry entry) {
    if (event is PointerScrollEvent ||
        event is PointerScrollInertiaCancelEvent) {
      onPointerSignal(event as PointerSignalEvent, entry);
    } else if (event is PointerDownEvent) {
      onPointerDown(event);
    }
  }
}
