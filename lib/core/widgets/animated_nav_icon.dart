import 'package:flutter/widgets.dart';
// m3e_core 亦导出形变用的 Cubic 类，与 flutter 的 Cubic 缓动同名；本文件只用 M3EMotion。
import 'package:m3e_core/m3e_core.dart' hide Cubic;

/// 导航图标选中入场动效类型（参考 Mornye `nav_destination_icons.dart` 的
/// `BouncingIcon` / `SlidingIcon` / `SpinIcon`）。
enum NavIconMotion {
  /// 从 0.1 弹簧放大到 1（`expressiveSpatialFast`，过冲 ~9.5%）。
  bounce,

  /// 淡入（`expressiveEffectsFast`）+ 从下方 0.5 个图标高度滑入
  /// （`expressiveSpatialFast`）。
  slide,

  /// 从 0 旋转半圈到 0.5 turns（`expressiveSpatialFast`）。
  spin,
}

/// 导航图标：未选中显示 [outlinedIcon]；进入选中（或选中态挂载）时切到
/// [filledIcon] 并按 [motion] 播一次入场动效，让 tab 切换更有手感。
///
/// 弹簧取 m3e_core 官方预设，不手调参数：
/// - 位移动画（缩放 / 滑动 / 旋转）：`M3EMotion.expressiveSpatialFast`
///   （stiffness 800 / 阻尼比 0.6，带过冲）；
/// - 透明度：`M3EMotion.expressiveEffectsFast`（stiffness 3800 / 阻尼比 1.0，
///   临界阻尼无过冲）。
///
/// 只在「进入选中」那一刻播一次：竖屏 `NavigationBar` 里组件常驻，由
/// `didUpdateWidget` 检测 `selected` false→true；横屏 `NavigationRail` /
/// `DesktopShell` / TV 的 `selectedIcon` 只在选中时才挂载，由首帧
/// `didChangeDependencies` 启动。系统「移除动画」下不播弹簧，直接显示最终态
/// 的 [filledIcon]。
class AnimatedNavIcon extends StatefulWidget {
  const AnimatedNavIcon({
    super.key,
    required this.selected,
    required this.outlinedIcon,
    required this.filledIcon,
    this.motion = NavIconMotion.bounce,
  });

  /// 是否处于选中态。
  final bool selected;

  /// 未选中态图标（通常为描边款）。
  final IconData outlinedIcon;

  /// 选中态图标（通常为填充款）。
  final IconData filledIcon;

  /// 选中入场动效类型。
  final NavIconMotion motion;

  @override
  State<AnimatedNavIcon> createState() => _AnimatedNavIconState();
}

class _AnimatedNavIconState extends State<AnimatedNavIcon>
    with SingleTickerProviderStateMixin {
  /// 空间弹簧曲线（bounce / slide / spin 共用，0 → 1 含过冲）。
  static final _SpringCurve _spatialCurve = _SpringCurve(
    M3EMotion.expressiveSpatialFast.toMotion().createSimulation(
          start: 0,
          end: 1,
        ),
  );

  /// 透明度弹簧曲线（slide 的淡入用，临界阻尼无过冲）。
  static final _SpringCurve _effectsCurve = _SpringCurve(
    M3EMotion.expressiveEffectsFast.toMotion().createSimulation(
          start: 0,
          end: 1,
        ),
  );

  /// 总时长 = 两条弹簧收敛时间取大者；两条曲线各自按收敛时长切分 [Interval]，
  /// 保证先收敛的那条不再被拉长（同 Mornye `_SelectedIconState` 的拼法）。
  late final AnimationController _controller;
  late final CurvedAnimation _spatial;
  late final CurvedAnimation _effects;
  bool _reduceMotion = false;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    final Duration spatialDur = _spatialCurve.duration;
    final Duration effectsDur = _effectsCurve.duration;
    final Duration total = spatialDur > effectsDur ? spatialDur : effectsDur;
    _controller = AnimationController(vsync: this, duration: total);
    _spatial = CurvedAnimation(
      parent: _controller,
      curve: Interval(
        0.0,
        spatialDur.inMicroseconds / total.inMicroseconds,
        curve: _spatialCurve,
      ),
    );
    _effects = CurvedAnimation(
      parent: _controller,
      curve: Interval(
        0.0,
        effectsDur.inMicroseconds / total.inMicroseconds,
        curve: _effectsCurve,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    _reduceMotion = reduceMotion;
    if (!_initialized) {
      // 首次挂载：选中态挂载（rail / 桌面侧栏 / TV 的 selectedIcon 只在选中时
      // 出现）直接播入场弹簧；未选中不播。
      _initialized = true;
      if (widget.selected) _play();
    } else if (reduceMotion && _controller.isAnimating) {
      _controller.value = 1.0;
    }
  }

  @override
  void didUpdateWidget(covariant AnimatedNavIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected == oldWidget.selected) return;
    if (widget.selected) {
      _play();
    } else {
      _controller.value = 0.0;
    }
  }

  void _play() {
    if (_reduceMotion) {
      _controller.value = 1.0;
    } else {
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _spatial.dispose();
    _effects.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.selected) return Icon(widget.outlinedIcon);
    final Widget child = Icon(widget.filledIcon);
    switch (widget.motion) {
      case NavIconMotion.bounce:
        return ScaleTransition(
          scale: _spatial.drive(Tween<double>(begin: 0.1, end: 1.0)),
          child: child,
        );
      case NavIconMotion.slide:
        return FadeTransition(
          opacity: _effects,
          child: SlideTransition(
            position: _spatial.drive(
              Tween<Offset>(
                begin: const Offset(0, 0.5),
                end: Offset.zero,
              ),
            ),
            child: child,
          ),
        );
      case NavIconMotion.spin:
        return RotationTransition(
          turns: _spatial.drive(Tween<double>(begin: 0.0, end: 0.5)),
          child: child,
        );
    }
  }
}

/// 把弹簧仿真包装成 [Curve]（同 Mornye `app_motion.dart` 的 `SpringCurve`）：
/// 0→1 走一遍 `simulation.x`，时长取弹簧收敛所需时间，供 `CurvedAnimation`
/// 等固定时长动画使用。
class _SpringCurve extends Curve {
  _SpringCurve(this._simulation) : duration = _settleTime(_simulation);

  final Simulation _simulation;
  final Duration duration;

  /// 收敛判据与 Mornye 同口径：距终点 <0.002 且速度 <0.02 连续 50ms 即视为
  /// 收敛（1ms 步进，20s 上限；两档弹簧实际 <0.6s 收敛）。
  static Duration _settleTime(Simulation simulation) {
    const double step = 1 / 1000;
    double settledSince = 0.0;
    for (double t = 0.0; t < 20; t += step) {
      final bool settled = (simulation.x(t) - 1).abs() < 0.002 &&
          simulation.dx(t).abs() < 0.02;
      if (!settled) {
        settledSince = t + step;
      } else if (t - settledSince >= 0.05) {
        break;
      }
    }
    return Duration(microseconds: (settledSince * 1e6).round());
  }

  @override
  double transformInternal(double t) =>
      _simulation.x(t * duration.inMicroseconds / Duration.microsecondsPerSecond);
}