import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter/widgets.dart';

import 'back_intent.dart';
import 'back_target_registry.dart';
import 'predictive_back_transition_builder.dart';

typedef BackIntentResolver = BackIntent Function();

/// 全局唯一的预测性返回手势观察者。
///
/// Flutter 内置的 `PredictiveBackPageTransitionsBuilder` 会给每条 `PageRoute`
/// 各挂一个 `WidgetsBindingObserver`，在多 Navigator（根栈/tab 栈/双栏详情/
/// 根弹层）下会同时 claim 多个路由。这里收敛为单个观察者：先向解析器问
/// “这次返回的真实目标”，只驱动解析器给出的唯一路由；解析不出可预览路由
/// 就返回 false，由框架回退普通 `popRoute`（既有 `_dispatchBack` 总线）。
class BackCoordinator with WidgetsBindingObserver {
  BackCoordinator({
    BackIntentResolver? resolver,
    bool Function()? isEnabled,
    TargetPlatform? platformOverride,
    BackTargetRegistry? registry,
  })  : _resolver = resolver,
        _isEnabled = isEnabled,
        _platformOverride = platformOverride,
        registry = registry ?? BackTargetRegistry();

  final bool Function()? _isEnabled;
  final TargetPlatform? _platformOverride;
  final BackTargetRegistry registry;

  BackIntentResolver? _resolver;
  _ActiveBackGesture? _active;
  bool _attached = false;
  double _startTouchY = 0;

  /// 当前是否已接管一次预测手势（测试与诊断用）。
  bool get hasActiveGesture => _active != null;

  /// 当前被驱动的目标路由（测试用）。
  Route<dynamic>? get activeRoute => _active?.route;

  /// 当前被驱动的页面内状态目标（测试用）。
  StateBackPredictable? get activeStateTarget => _active?.stateTarget;

  void setResolver(BackIntentResolver resolver) {
    _resolver = resolver;
  }

  void clearResolver(BackIntentResolver resolver) {
    if (identical(_resolver, resolver)) _resolver = null;
  }

  void attach() {
    if (_attached) return;
    WidgetsBinding.instance.addObserver(this);
    _attached = true;
  }

  void detach() {
    if (!_attached) return;
    WidgetsBinding.instance.removeObserver(this);
    _attached = false;
  }

  void dispose() {
    _abandonActive();
    detach();
  }

  bool get _runtimeEnabled {
    if (kIsWeb) return false;
    final platform = _platformOverride ?? defaultTargetPlatform;
    if (platform != TargetPlatform.android) return false;
    return _isEnabled?.call() ?? true;
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent event) {
    // 物理返回键/遥控器返回不走预测预览。
    if (event.isButtonEvent || !_runtimeEnabled) return false;
    // 连续起手：先清理上一次未收尾的手势，避免残留目标控制器。
    _abandonActive();
    _startTouchY = event.touchOffset?.dy ?? 0;
    kPredictiveBackPointer.value = (edge: event.swipeEdge, dy: 0);
    final resolver = _resolver;
    if (resolver == null) return false;

    final BackIntent intent;
    try {
      intent = resolver();
    } catch (error, stack) {
      debugPrint('[PredictiveBack] 解析返回目标失败：$error\n$stack');
      return false;
    }
    if (intent is StatePredictiveBackIntent) {
      final target = intent.target;
      if (!target.canPredictStateBack) return false;
      try {
        target.handleStartStateBackGesture(
          progress: event.progress.clamp(0.0, 1.0),
        );
      } catch (error, stack) {
        debugPrint('[PredictiveBack] 启动状态返回手势失败：$error\n$stack');
        return false;
      }
      _active = _ActiveBackGesture.state(stateTarget: target);
      return true;
    }
    if (intent is! PopRouteIntent) return false;

    final route = intent.route;
    if (route is PredictiveBackDisabled) return false;
    if (!route.isCurrent) return false;
    if (!route.popGestureEnabled) return false;
    if (route.animation?.isCompleted != true) return false;

    try {
      // PredictiveBackEvent.progress 是 0→1 的“手势进度”，路由动画值是 1→0。
      route.handleStartBackGesture(progress: 1 - event.progress);
    } catch (error, stack) {
      debugPrint('[PredictiveBack] 启动手势失败：$error\n$stack');
      _stopNavigatorGesture(intent.navigator);
      return false;
    }
    _active = _ActiveBackGesture.route(
      route: route,
      navigator: intent.navigator,
    );
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent event) {
    final active = _active;
    if (active == null) return;
    if (!_runtimeEnabled) {
      _abandonActive();
      return;
    }
    kPredictiveBackPointer.value = (
      edge: event.swipeEdge,
      dy: (event.touchOffset?.dy ?? _startTouchY) - _startTouchY,
    );
    final stateTarget = active.stateTarget;
    if (stateTarget != null) {
      if (!stateTarget.canPredictStateBack) {
        _abandonActive();
        return;
      }
      try {
        stateTarget.handleUpdateStateBackGestureProgress(
          progress: event.progress.clamp(0.0, 1.0),
        );
      } catch (error, stack) {
        debugPrint('[PredictiveBack] 更新状态返回手势失败：$error\n$stack');
        _abandonActive();
      }
      return;
    }
    final route = active.route!;
    if (!route.isCurrent || !route.isActive) {
      // 手势中途被别的导航推走/替换：忽略后续更新并清理，避免卡住
      // userGestureInProgress 或继续改一条已不在栈顶的路由。
      _abandonActive();
      return;
    }
    try {
      route.handleUpdateBackGestureProgress(progress: 1 - event.progress);
    } catch (error, stack) {
      debugPrint('[PredictiveBack] 更新手势失败：$error\n$stack');
      _abandonActive();
    }
  }

  @override
  void handleCancelBackGesture() {
    final active = _active;
    _active = null;
    if (active == null) return;
    final stateTarget = active.stateTarget;
    if (stateTarget != null) {
      try {
        stateTarget.handleCancelStateBackGesture();
      } catch (error, stack) {
        debugPrint('[PredictiveBack] 取消状态返回手势失败：$error\n$stack');
      }
      return;
    }
    final route = active.route!;
    if (route.isActive) {
      try {
        route.handleCancelBackGesture();
      } catch (error, stack) {
        debugPrint('[PredictiveBack] 取消手势失败：$error\n$stack');
        _stopNavigatorGesture(active.navigator!);
      }
    } else {
      _stopNavigatorGesture(active.navigator!);
    }
  }

  @override
  void handleCommitBackGesture() {
    final active = _active;
    // 先清空，保证即使提交回调重入也不会二次 pop。
    _active = null;
    if (active == null) return;
    final stateTarget = active.stateTarget;
    if (stateTarget != null) {
      try {
        stateTarget.handleCommitStateBackGesture();
      } catch (error, stack) {
        debugPrint('[PredictiveBack] 提交状态返回手势失败：$error\n$stack');
      }
      return;
    }
    final route = active.route!;
    if (!route.isCurrent || !route.isActive) {
      _abandonGesture(active);
      return;
    }
    try {
      // 只走这一条 pop 路径；不再调用 `_dispatchBack`，避免二次消费。
      route.handleCommitBackGesture();
    } catch (error, stack) {
      debugPrint('[PredictiveBack] 提交手势失败：$error\n$stack');
      _abandonGesture(active);
    }
  }

  void _abandonActive() {
    final active = _active;
    _active = null;
    if (active != null) _abandonGesture(active);
  }

  void _abandonGesture(_ActiveBackGesture active) {
    final stateTarget = active.stateTarget;
    if (stateTarget != null) {
      try {
        stateTarget.handleCancelStateBackGesture();
      } catch (error, stack) {
        debugPrint('[PredictiveBack] 回弹状态返回手势失败：$error\n$stack');
      }
      return;
    }
    final route = active.route!;
    if (route.isActive) {
      // 路由仍在树上但已不是栈顶：回弹动画恢复到 1.0，走它自己的收尾清理。
      try {
        route.handleCancelBackGesture();
      } catch (error, stack) {
        debugPrint('[PredictiveBack] 回弹失败：$error\n$stack');
        _stopNavigatorGesture(active.navigator!);
      }
      return;
    }
    _stopNavigatorGesture(active.navigator!);
  }

  void _stopNavigatorGesture(NavigatorState navigator) {
    if (!navigator.mounted) return;
    if (navigator.userGestureInProgress) {
      navigator.didStopUserGesture();
    }
  }
}

class _ActiveBackGesture {
  const _ActiveBackGesture.route({
    required this.route,
    required this.navigator,
  }) : stateTarget = null;

  const _ActiveBackGesture.state({required this.stateTarget})
    : route = null,
      navigator = null;

  final TransitionRoute<dynamic>? route;
  final NavigatorState? navigator;
  final StateBackPredictable? stateTarget;
}

/// 把协调器实例注入到路由树（`_MainLayout` 用它在运行时注册解析器）。
class BackCoordinatorScope extends InheritedWidget {
  const BackCoordinatorScope({
    super.key,
    required this.coordinator,
    required super.child,
  });

  final BackCoordinator coordinator;

  static BackCoordinator? maybeOf(BuildContext context) {
    return context
        .getInheritedWidgetOfExactType<BackCoordinatorScope>()
        ?.coordinator;
  }

  @override
  bool updateShouldNotify(BackCoordinatorScope oldWidget) =>
      !identical(coordinator, oldWidget.coordinator);
}