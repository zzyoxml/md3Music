import 'package:flutter/widgets.dart';

import 'back_intent.dart';

/// 只读记录一条 Navigator 栈上的路由顺序，供返回目标解析器取“栈顶路由”。
///
/// 为什么不直接读 [NavigatorState]：框架没有公开的路由列表，只有
/// `canPop()` / `maybePop()`；预测性返回必须先拿到具体路由实例才能判断
/// `popGestureEnabled` 并由协调器驱动它。观察者只维护顺序，不改变导航行为。
class RouteStackObserver extends NavigatorObserver {
  final List<Route<dynamic>> _routes = <Route<dynamic>>[];

  /// 当前栈顶（最后一个在场路由）。
  Route<dynamic>? get topRoute => _routes.isEmpty ? null : _routes.last;

  /// 当前在场路由（自底向顶，只读快照）。
  List<Route<dynamic>> get routes => List<Route<dynamic>>.unmodifiable(_routes);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.add(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (newRoute == null) {
      if (index >= 0) _routes.removeAt(index);
      return;
    }
    if (index >= 0) {
      _routes[index] = newRoute;
    } else {
      _routes.add(newRoute);
    }
  }
}

/// 协调器持有的归属台账：根 Navigator 的实时栈快照。
///
/// 内层壳层（响应式/桌面/详情）的栈顶由各自 [RouteStackObserver] 提供，经
/// `_MainLayout` 注册的解析器统一汇总；这里只保留根栈，避免把业务布局知识
/// 塞进协调器。
/// 页面自带双栏（[TwoPanePage]）的详情栈只读句柄。
class DetailStackTarget {
  const DetailStackTarget({required this.navigator, required this.topRoute});

  final NavigatorState? Function() navigator;
  final Route<dynamic>? Function() topRoute;
}

class BackTargetRegistry {
  final RouteStackObserver rootObserver = RouteStackObserver();

  /// 以 [Route] 实例为 key 的页面级双栏详情栈（注册顺序/销毁不影响他页）。
  final Map<Route<dynamic>, DetailStackTarget> _paneDetails =
      Map<Route<dynamic>, DetailStackTarget>.identity();

  /// 以所在 [Route] 为 key 的页面内状态预测返回目标（如设置页二/三级导航）。
  final Map<Route<dynamic>, StateBackPredictable> _stateBackTargets =
      Map<Route<dynamic>, StateBackPredictable>.identity();

  Route<dynamic>? get rootTopRoute => rootObserver.topRoute;

  List<Route<dynamic>> get rootRoutes => rootObserver.routes;

  void registerPaneDetail(Route<dynamic> route, DetailStackTarget target) {
    _paneDetails[route] = target;
  }

  void unregisterPaneDetail(Route<dynamic> route, DetailStackTarget target) {
    if (identical(_paneDetails[route], target)) _paneDetails.remove(route);
  }

  DetailStackTarget? paneDetailFor(Route<dynamic>? route) =>
      route == null ? null : _paneDetails[route];

  void registerStateBack(Route<dynamic> route, StateBackPredictable target) {
    _stateBackTargets[route] = target;
  }

  void unregisterStateBack(Route<dynamic> route, StateBackPredictable target) {
    if (identical(_stateBackTargets[route], target)) {
      _stateBackTargets.remove(route);
    }
  }

  StateBackPredictable? stateBackFor(Route<dynamic>? route) =>
      route == null ? null : _stateBackTargets[route];
}

/// `BackTargetRegistry` 挂在根 `Navigator` 上时使用的观察者。
NavigatorObserver rootBackStackObserver(BackTargetRegistry registry) =>
    registry.rootObserver;

/// 仅用于测试/调试：把一条栈快照格式化为可读文本。
String describeBackIntent(BackIntent intent) {
  return switch (intent) {
    PopRouteIntent(:final route) =>
      'PopRouteIntent(${route.settings.name ?? route.runtimeType})',
    StatePredictiveBackIntent(:final target) =>
      'StatePredictiveBackIntent(${target.runtimeType})',
    StateBackIntent(:final reason) => 'StateBackIntent($reason)',
    ExitIntent(:final canExit) => 'ExitIntent(canExit: $canExit)',
    NoneIntent() => 'NoneIntent',
  };
}