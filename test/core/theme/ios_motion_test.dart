import 'package:flutter/animation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/theme/ios_motion.dart';

void main() {
  group('IosMotion.spring 参数换算（WWDC23 官方公式）', () {
    test('duration 0.5 / bounce 0 → stiffness (2π÷0.5)²、damping 4π÷0.5、mass 1', () {
      final s = IosMotion.spring();
      expect(s.mass, 1.0);
      expect(s.stiffness, closeTo(157.9137, 1e-3));
      expect(s.damping, closeTo(25.1327, 1e-3));
    });

    test('bounce 只减小阻尼：damping = 4π÷duration × (1 − bounce)', () {
      final base = IosMotion.spring();
      final bouncy = IosMotion.spring(bounce: 0.15);
      expect(bouncy.stiffness, base.stiffness);
      expect(bouncy.damping, closeTo(base.damping * 0.85, 1e-9));
    });

    test('预设与官方取值一致：smooth 无弹跳、snappy 弹跳 0.15', () {
      expect(IosMotion.smooth.stiffness, IosMotion.spring().stiffness);
      expect(IosMotion.smooth.damping, IosMotion.spring().damping);
      expect(IosMotion.snappy.damping, closeTo(21.3628, 1e-3));
    });
  });

  group('弹簧行为', () {
    double peak(SpringDescription spring) {
      final sim = SpringSimulation(spring, 0, 1, 0);
      double max = 0;
      // 采样到 2s：0.5s 感知时长的弹簧此时已落定。
      for (double t = 0; t <= 2; t += 1 / 600) {
        final x = sim.x(t);
        if (x > max) max = x;
      }
      return max;
    }

    test('smooth 为临界阻尼：全程不过冲', () {
      expect(peak(IosMotion.smooth), lessThanOrEqualTo(1.0));
    });

    test('snappy 只带很小过冲（阻尼比 0.85 → exp(−πζ/√(1−ζ²)) ≈ 0.63%）', () {
      final p = peak(IosMotion.snappy);
      expect(p, greaterThan(1.0));
      expect(p, closeTo(1.00629, 1e-4));
    });
  });

  group('IosMotion.curve', () {
    test('端点精确落在 0 / 1', () {
      final curve = IosMotion.curve(IosMotion.smooth, seconds: 0.5);
      expect(curve.transform(0), 0.0);
      expect(curve.transform(1), closeTo(1.0, 1e-12));
    });

    test('smooth 曲线单调不减，且中点已走过大半行程', () {
      final curve = IosMotion.curve(IosMotion.smooth, seconds: 0.5);
      double prev = -1;
      for (double t = 0; t <= 1; t += 0.01) {
        final v = curve.transform(t);
        expect(v, greaterThanOrEqualTo(prev - 1e-9));
        prev = v;
      }
      expect(curve.transform(0.5), greaterThan(0.8));
    });
  });

  group('iosGlassGatedCurve（玻璃档门控）', () {
    tearDown(() => kLiquidGlassEnabled.value = false);

    test('玻璃关：逐值回落原曲线', () {
      kLiquidGlassEnabled.value = false;
      const material = Cubic(0.2, 0.0, 0.0, 1.0);
      final gated = iosGlassGatedCurve(material);
      for (final t in [0.0, 0.13, 0.5, 0.77, 1.0]) {
        expect(gated.transform(t), material.transform(t));
      }
    });

    test('玻璃开：走 iOS smooth 弹簧（seconds 与动画时长一致）', () {
      kLiquidGlassEnabled.value = true;
      final gated = iosGlassGatedCurve(Curves.easeIn, seconds: 0.2);
      final ios = IosMotion.curve(IosMotion.smooth, seconds: 0.2);
      for (final t in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        expect(gated.transform(t), closeTo(ios.transform(t), 1e-12));
      }
      // 与 material 明显不同（确实是换了曲线，不是原样返回）。
      expect(gated.transform(0.3), greaterThan(Curves.easeIn.transform(0.3)));
    });

    test('snappy 可指定（带手势动量的收尾）且端点仍精确', () {
      kLiquidGlassEnabled.value = true;
      final gated = iosGlassGatedCurve(
        Curves.easeOutCubic,
        spring: IosMotion.snappy,
        seconds: 0.22,
      );
      expect(gated.transform(0), 0.0);
      expect(gated.transform(1), closeTo(1.0, 1e-6));
      final ios = IosMotion.curve(IosMotion.snappy, seconds: 0.22);
      expect(gated.transform(0.4), closeTo(ios.transform(0.4), 1e-12));
    });

    test('运行时翻转开关即时生效（不重建曲线对象）', () {
      const material = Curves.easeOut;
      final gated = iosGlassGatedCurve(material);
      kLiquidGlassEnabled.value = false;
      final off = gated.transform(0.3);
      kLiquidGlassEnabled.value = true;
      final on = gated.transform(0.3);
      expect(off, material.transform(0.3));
      expect(on, isNot(closeTo(off, 1e-6)));
    });
  });
}
