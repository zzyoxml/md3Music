import 'dart:math' as math;

import 'package:flutter/animation.dart';
import 'package:flutter/physics.dart';
import 'package:prism_ui/prism_ui.dart' show SpringCurve;

import '../glass/glass_mode.dart';

/// iOS 风格动效取值 —— 液态玻璃档专用，非玻璃档继续走 [M3ExpressiveMotion]。
///
/// 来源（Apple 官方）：
/// - WWDC23《Animate with springs》：iOS 17 起弹簧是默认动画；参数换算
///   `mass = 1`、`stiffness = (2π ÷ duration)²`、
///   `damping = 2 · (1 − bounce) · (2π ÷ duration)`；「不确定就用 bounce 0」，
///   0.15 略有弹性，不要超过 0.4。
/// - WWDC18《Designing Fluid Interfaces》：点按触发的形变用 100% 阻尼，带手势
///   动量的收尾才给一点过冲。
/// - HIG · Motion：动画要能被人打断（"Let people cancel motion"）。
///
/// 两个预设与 SwiftUI 同名官方预设取值一致：
/// - [smooth]：`duration 0.5` / `bounce 0` —— 通用默认，无过冲；
/// - [snappy]：`duration 0.5` / `bounce 0.15` —— 手势收尾、从控件长出的弹层。
///
/// **只新增成员，不改 [M3ExpressiveMotion] 的既有取值**（见其文件头硬约束）。
/// 「减弱动态效果」不在本文件处理：各调用点沿用既有的直接落终态口径。
class IosMotion {
  IosMotion._();

  /// 把 iOS 的「感知时长 + 弹跳」换算成 Flutter 弹簧（WWDC23 官方公式）。
  ///
  /// [duration] 为秒；[bounce] 取 0 ~ 0.4。
  static SpringDescription spring({double duration = 0.5, double bounce = 0}) {
    final double w = 2 * math.pi / duration;
    return SpringDescription(
      mass: 1,
      stiffness: w * w,
      damping: 2 * (1 - bounce) * w,
    );
  }

  /// 无过冲的通用弹簧：收起 / 展开、淡入淡出、跟手松手后的吸附。
  static final SpringDescription smooth = spring();

  /// 带一点弹性的弹簧：从控件长出的弹层、拖拽落位与把手吸附。
  static final SpringDescription snappy = spring(bounce: 0.15);

  /// 给只收 [Curve] 的场合（`CurvedAnimation` / 隐式动画）用：把 [spring] 在
  /// [seconds] 内的行程包成曲线，末端精确落在 1。[seconds] 应等于动画时长。
  static Curve curve(SpringDescription spring, {double seconds = 0.5}) =>
      SpringCurve(spring, seconds: seconds);
}

/// 玻璃档门控曲线：液态玻璃档走 iOS 弹簧（[spring]，默认 [IosMotion.smooth]，
/// [seconds] 必须等于动画时长），否则**逐值回落** [material]。
///
/// 每次求值都读 [kLiquidGlassEnabled]：运行时切换开关（外观档设置）即时生效，
/// 不需要重建动画控制器；曲线按 `(spring, seconds)` 缓存，逐帧零分配。
Curve iosGlassGatedCurve(
  Curve material, {
  SpringDescription? spring,
  double seconds = 0.5,
}) =>
    _GlassGatedCurve(material, spring ?? IosMotion.smooth, seconds);

class _GlassGatedCurve extends Curve {
  const _GlassGatedCurve(this.material, this.spring, this.seconds);

  final Curve material;
  final SpringDescription spring;
  final double seconds;

  @override
  double transformInternal(double t) {
    if (!(kLiquidGlassSupported && kLiquidGlassEnabled.value)) {
      return material.transformInternal(t);
    }
    return _iosCurveOf(spring, seconds).transformInternal(t);
  }
}

/// 门控曲线的 iOS 侧缓存：`SpringCurve` 每次构造都会新建一个仿真，不能逐帧建。
final Map<(SpringDescription, double), Curve> _iosCurveCache =
    <(SpringDescription, double), Curve>{};

Curve _iosCurveOf(SpringDescription spring, double seconds) =>
    _iosCurveCache.putIfAbsent(
      (spring, seconds),
      () => SpringCurve(spring, seconds: seconds),
    );
