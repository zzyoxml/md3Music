import 'package:material_ui/material_ui.dart';

import '../core/theme/motion_constants.dart';

/// 收藏爱心的按压 / 状态弹簧：每次 [popTick] 变化播放一次 1.0 → 1.32 → 1.0
/// 的 pop（总计 390ms）。
///
/// 曲线与播放键按压缩圆角共用 [M3ExpressiveMotion.kPressPopCurve]（空间弹簧
/// [M3ExpressiveMotion.kSpatialDefault]，390ms 行程）：
/// - 上升段 0%–45%：1.0 → 1.32；
/// - 回落段 45%–100%：1.32 → 1.0（弹簧轻微过冲后收束，终点精确 1.0）。
///
/// 只在用户点按收藏时弹：由调用方在 onTap 里自增 [popTick]，不监听收藏状态
/// 本身（避免切歌时收藏态从 true→false 误触发一次 pop）。`disableAnimations`
/// 时不播放纯装饰的缩放。
class M3EHeartPop extends StatefulWidget {
  const M3EHeartPop({
    super.key,
    required this.icon,
    required this.color,
    required this.popTick,
    this.size = 24,
  });

  final IconData icon;
  final Color color;

  /// 点按计数：与旧值不同即播放一次 pop。
  final int popTick;

  final double size;

  /// 峰值缩放（与设计说明的 1.32× 一致）。
  static const double peakScale = 1.32;

  @override
  State<M3EHeartPop> createState() => _M3EHeartPopState();
}

class _M3EHeartPopState extends State<M3EHeartPop>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: M3ExpressiveMotion.kPressPopDuration,
    );
    _scale = TweenSequence<double>(<TweenSequenceItem<double>>[
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 1.0,
          end: M3EHeartPop.peakScale,
        ).chain(CurveTween(curve: M3ExpressiveMotion.kPressPopCurve)),
        weight: 45,
      ),
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: M3EHeartPop.peakScale,
          end: 1.0,
        ).chain(CurveTween(curve: M3ExpressiveMotion.kPressPopCurve)),
        weight: 55,
      ),
    ]).animate(_controller);
  }

  @override
  void didUpdateWidget(covariant M3EHeartPop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.popTick == oldWidget.popTick) return;
    // 减弱动态效果：直接不播放缩放（终态 scale 恒 1.0）。
    if (MediaQuery.maybeOf(context)?.disableAnimations ?? false) return;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ScaleTransition(
        scale: _scale,
        child: Icon(widget.icon, size: widget.size, color: widget.color),
      ),
    );
  }
}