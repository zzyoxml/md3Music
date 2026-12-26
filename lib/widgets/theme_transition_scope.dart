import 'package:material_ui/material_ui.dart';

import '../core/theme/app_theme_builder.dart';

/// 外层主题的原始数据，以及它正在过渡到的明暗。
///
/// - 原始数据未经本地化排版处理；`Theme.of` 返回的是处理后的副本，两者的文字样式
///   不能互相插值，因此要转交给 [AnimatedTheme] 时必须用这一份；
/// - 过渡期间 `Theme.of(context).brightness` 到一半才翻转，需要与主题**同时**
///   开始变化的内容得读 [AnimatedTheme] 的目标值。
({ThemeData data, Brightness target}) ambientThemeOf(BuildContext context) {
  // 建立依赖：外层主题变化时调用方会重建
  ThemeData data = Theme.of(context);
  Brightness target = data.brightness;
  bool foundTheme = false;
  context.visitAncestorElements((element) {
    final Widget widget = element.widget;
    if (!foundTheme) {
      if (widget is Theme) {
        foundTheme = true;
        data = widget.data;
      }
      return true;
    }
    // 紧挨着 Theme 的外层若是 AnimatedTheme，它持有的就是目标主题
    if (widget is AnimatedTheme) target = widget.data.brightness;
    return false;
  });
  return (data: data, target: target);
}

/// 播放页内主题过渡的统一口径：目标明暗、当前进度与封面种子色。
class ThemeTransitionScope extends InheritedWidget {
  const ThemeTransitionScope({
    super.key,
    required this.target,
    required this.darkness,
    required this.seed,
    required super.child,
  });

  /// 过渡的目标明暗（过渡一开始就是新值）。
  final Brightness target;

  /// 当前深色程度：0 = 浅色，1 = 深色，过渡期间连续变化。
  final double darkness;

  /// 封面取色主题的种子色；null = 沿用全局主题色。
  final Color? seed;

  static ThemeTransitionScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ThemeTransitionScope>();

  /// 当前深色程度；不在播放页内时由主题明暗直接决定。
  static double darknessOf(BuildContext context) =>
      maybeOf(context)?.darkness ??
      (Theme.of(context).brightness == Brightness.dark ? 1 : 0);

  @override
  bool updateShouldNotify(ThemeTransitionScope oldWidget) =>
      oldWidget.target != target ||
      oldWidget.darkness != darkness ||
      oldWidget.seed != seed;
}

/// AM 播放页及其共用组件的前景色：深底白字；浅色流光背景上为黑字，切换时连续过渡。
///
/// 不在 [ThemeTransitionScope] 内（独立弹层等）时恒为白色。
Color amForegroundOf(BuildContext context) => Color.lerp(
  Colors.black,
  Colors.white,
  ThemeTransitionScope.maybeOf(context)?.darkness ?? 1,
)!;

/// 按 [target] 驱动 [ThemeTransitionScope.darkness]，时长与曲线同全局主题。
class ThemeTransitionHost extends StatelessWidget {
  const ThemeTransitionHost({
    super.key,
    required this.target,
    required this.seed,
    required this.child,
  });

  final Brightness target;
  final Color? seed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: target == Brightness.dark ? 1 : 0),
      duration: kAppThemeAnimationDuration,
      curve: kAppThemeAnimationCurve,
      child: child,
      builder: (context, darkness, child) => ThemeTransitionScope(
        target: target,
        darkness: darkness,
        seed: seed,
        child: child!,
      ),
    );
  }
}
