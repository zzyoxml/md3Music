import 'package:flutter/widgets.dart';

/// tv: 非当前栈顶路由的子树焦点排除守卫。
///
/// 根因（2026-12-31 真机 logcat 实锤，LaunchPad 推入刷刷后焦点框漂在旧页格子上）：
/// Flutter `ModalRoute` 对非栈顶路由只做 `focusScopeNode.skipTraversal = true`
/// （只跳过 scope 自身），而 `focusScopeNode.canRequestFocus` 仍为 true；
/// `FocusNode.traversalDescendants` 只检查子节点自己的 `!skipTraversal &&
/// canRequestFocus`，故被 `Offstage` 压在栈底的旧页面里所有子节点仍可遍历。
/// dpad 的候选收集直接遍历 `scope.traversalDescendants`、不检查 `Offstage`，
/// 导致二级页按方向键选中底层看不见的卡片，或把焦点落进底层节点。
///
/// 本守卫为栈内每个 `ModalRoute` 同步其焦点 scope 的
/// `descendantsAreFocusable = isCurrent && !offstage`：
/// 非当前路由子树所有节点 `canRequestFocus` 自动变 false，既退出
/// `traversalDescendants`，也不能被 `requestFocus` 显式抢焦；恢复栈顶时自动还原。
///
/// 只挂在 `if (kTvBuild)` 的 Navigator `observers` 上；observer 自身不写死
/// `kTvBuild`，便于在默认测试套件中直接验证生产行为。
class TvRouteFocusGuardObserver extends NavigatorObserver {
  final Set<ModalRoute<dynamic>> _routes = <ModalRoute<dynamic>>{};
  final Set<ModalRoute<dynamic>> _listening = <ModalRoute<dynamic>>{};
  bool _syncScheduled = false;

  void _watch(Route<dynamic>? route) {
    if (route is! ModalRoute<dynamic> || !_listening.add(route)) return;
    _routes.add(route);
    void onStatus(AnimationStatus _) => _scheduleSync();
    route.animation?.addStatusListener(onStatus);
    _scheduleSync();
  }

  void _scheduleSync() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      _sync();
    });
  }

  void _sync() {
    for (final route in List<ModalRoute<dynamic>>.of(_routes)) {
      final ctx = route.subtreeContext;
      if (ctx == null || !ctx.mounted) {
        // 已从树上摘除/销毁：只清引用，不再操作节点或已销毁的动画控制器。
        _routes.remove(route);
        _listening.remove(route);
        continue;
      }
      final scope = FocusScope.of(ctx);
      final active = route.isCurrent && !route.offstage;
      if (scope.descendantsAreFocusable != active) {
        scope.descendantsAreFocusable = active;
      }
    }
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    _watch(route);
    _scheduleSync();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    _scheduleSync();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didRemove(route, previousRoute);
    _routes.remove(route);
    _listening.remove(route);
    _scheduleSync();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    if (oldRoute != null) {
      _routes.remove(oldRoute);
      _listening.remove(oldRoute);
    }
    _watch(newRoute);
    _scheduleSync();
  }

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    super.didChangeTop(topRoute, previousTopRoute);
    _watch(topRoute);
    _scheduleSync();
  }
}
