import 'package:flutter/widgets.dart';

/// 一次返回手势解析出的“真实目标”。
///
/// 解析器只描述目标，不执行任何业务动作；执行仍由既有 `_dispatchBack` /
/// 壳层 `maybePop` 负责，预测性返回则由 [BackCoordinator] 驱动唯一目标路由。
sealed class BackIntent {
  const BackIntent();
}

/// 目标是一条可被预测手势驱动的路由。
///
/// 只有在解析器已确认该路由位于当前生效 Navigator 栈顶且未被
/// `PopScope(canPop: false)` 拦截时才会产出该意图。
class PopRouteIntent extends BackIntent {
  const PopRouteIntent({required this.route, required this.navigator});

  final TransitionRoute<dynamic> route;
  final NavigatorState navigator;
}

/// 目标由路由内部状态消费（编辑态、Zen、设置二/三级、退回沉浸、回首页等），
/// 没有可直接驱动的背后路由；预测手势必须回退普通返回路径。
class StateBackIntent extends BackIntent {
  const StateBackIntent(this.reason);

  final String reason;

  @override
  String toString() => 'StateBackIntent($reason)';
}

/// 目标由页面内状态机自己消费，但该状态机愿意直接跟随预测手势预览。
///
/// 与 [PopRouteIntent] 不同，它不驱动 Navigator 路由栈，而是由页面（如设置页
/// 二/三级内联导航）在自身内部渲染当前层与退回目标的跟手过渡，并在提交时
/// 自行切换状态。进度口径统一为：0 = 原位/未开始，1 = 完全回到目标状态。
abstract interface class StateBackPredictable {
  /// 当前是否有可预测的状态返回目标（例如设置页是否停在二/三级）。
  bool get canPredictStateBack;

  void handleStartStateBackGesture({double progress = 0.0});

  void handleUpdateStateBackGestureProgress({required double progress});

  void handleCancelStateBackGesture();

  void handleCommitStateBackGesture();
}

/// 目标是一个可被预测手势驱动的页面内状态返回。
class StatePredictiveBackIntent extends BackIntent {
  const StatePredictiveBackIntent({required this.target});

  final StateBackPredictable target;

  @override
  String toString() => 'StatePredictiveBackIntent(${target.runtimeType})';
}

/// 已到根级，普通返回走既有双击退出 / 桌面到此停止语义。
class ExitIntent extends BackIntent {
  const ExitIntent({required this.canExit});

  /// true = 系统返回允许走双击退出；false = 桌面键鼠到根即停。
  final bool canExit;

  @override
  String toString() => 'ExitIntent(canExit: $canExit)';
}

/// 当前没有可消费的返回目标。
class NoneIntent extends BackIntent {
  const NoneIntent();
}

/// 路由显式声明“不接预测预览，保留普通返回”。
///
/// 用于动画由自有时间线/弹簧驱动、直接写 `controller.value` 无法得到正确
/// 跟手观感的路由（如锚定菜单、波转场）；协调器见到该标记直接回退普通返回。
abstract interface class PredictiveBackDisabled {}

/// 把“栈顶路由”转换成意图：可预览返回路由，否则停在该栈顶返回状态意图。
///
/// 关键不变量：栈顶拦截优先、绝不穿透——不可预览时不得继续往下层栈找路由。
BackIntent intentForTopRoute(Route<dynamic>? route, NavigatorState? navigator) {
  if (route == null || navigator == null) {
    return const StateBackIntent('empty-stack');
  }
  if (route is PredictiveBackDisabled) {
    return const StateBackIntent('predictive-disabled');
  }
  if (route is! TransitionRoute<dynamic>) {
    return const StateBackIntent('non-transition-route');
  }
  if (!route.isCurrent || !route.popGestureEnabled) {
    return const StateBackIntent('route-blocked');
  }
  // 路由自己繪製跟手過渡（底部彈窗：縮小而非沿 animation 下滑）。
  if (route is StateBackPredictable) {
    return StatePredictiveBackIntent(target: route as StateBackPredictable);
  }
  return PopRouteIntent(route: route, navigator: navigator);
}