import 'package:flutter/animation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:md3music/core/theme/motion_constants.dart';

void main() {
  group('M3ExpressiveMotion 交互弹簧命名出口（P2-3）', () {
    test('命名出口与 m3e_core 官方预设是同一对象（不替换存量取值）', () {
      expect(
        M3ExpressiveMotion.kSpatialFast,
        same(M3EMotion.expressiveSpatialFast),
      );
      expect(
        M3ExpressiveMotion.kSpatialDefault,
        same(M3EMotion.expressiveSpatialDefault),
      );
      expect(
        M3ExpressiveMotion.kEffectsDefault,
        same(M3EMotion.expressiveEffectsDefault),
      );
    });

    test('隐式动画弹簧曲线端点严格落 0 / 1', () {
      for (final Curve curve in <Curve>[
        M3ExpressiveMotion.kSpatialFastCurve,
        M3ExpressiveMotion.kSpatialDefaultCurve,
        M3ExpressiveMotion.kEffectsDefaultCurve,
      ]) {
        expect(curve.transform(0), 0);
        expect(curve.transform(1), closeTo(1, 1e-9));
      }
    });

    test('kSpatialFast 有可感知过冲，kEffectsDefault 临界阻尼不过冲', () {
      double peakOf(Curve curve) {
        double peak = 0;
        for (int i = 0; i <= 100; i++) {
          final double v = curve.transform(i / 100);
          if (v > peak) peak = v;
        }
        return peak;
      }

      expect(
        peakOf(M3ExpressiveMotion.kSpatialFastCurve),
        greaterThan(1.01),
      );
      expect(
        peakOf(M3ExpressiveMotion.kEffectsDefaultCurve),
        lessThanOrEqualTo(1.0001),
      );
    });
  });
}