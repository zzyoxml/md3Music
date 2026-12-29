import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/automix/automix_phase_lock.dart';

Duration _ms(int ms) => Duration(milliseconds: ms);

void main() {
  group('AutomixPhaseLock', () {
    test('最近 3 次误差中位数 + 死区：小误差不修正，单次离群不触发', () {
      final lock = AutomixPhaseLock();
      lock.update(errorSec: 0.01, at: _ms(0));
      lock.update(errorSec: 0.01, at: _ms(300));
      expect(lock.correction, 0.0, reason: '样本不足 3 次不急于修正');
      lock.update(errorSec: 0.01, at: _ms(600));
      expect(lock.correction, 0.0);
      expect(lock.rateAt(nominalRate: 1.0, progress: 0.3, at: _ms(600)),
          closeTo(1.0, 1e-9));
      expect(lock.lastErrorSec, closeTo(0.01, 1e-9));

      final outlier = AutomixPhaseLock();
      outlier.update(errorSec: 0.08, at: _ms(0));
      outlier.update(errorSec: 0.95, at: _ms(300));
      outlier.update(errorSec: 0.08, at: _ms(600));
      // 中位数 = 0.08（离群 0.95 被剔除），仍按正误差减速而不是直接放弃
      expect(outlier.correction, closeTo(-0.02, 1e-9));
      expect(
        outlier.rateAt(nominalRate: 1.0, progress: 0.3, at: _ms(600)),
        closeTo(0.98, 1e-9),
      );
    });

    test('正误差减速、负误差加速，且不超过基准速率 ±2%', () {
      final slow = AutomixPhaseLock();
      for (var i = 0; i < 3; i++) {
        slow.update(errorSec: 0.06, at: _ms(i * 300));
      }
      expect(slow.correction, closeTo(-0.02, 1e-9));
      for (final nominal in [0.95, 1.0, 1.05]) {
        final got = slow.rateAt(
          nominalRate: nominal,
          progress: 0.4,
          at: _ms(600),
        );
        expect(got, closeTo(nominal * 0.98, 1e-9));
        expect(got, greaterThanOrEqualTo(nominal * 0.98 - 1e-9));
      }

      final fast = AutomixPhaseLock();
      for (var i = 0; i < 3; i++) {
        fast.update(errorSec: -0.06, at: _ms(i * 300));
      }
      expect(fast.correction, closeTo(0.02, 1e-9));
      expect(
        fast.rateAt(nominalRate: 1.0, progress: 0.4, at: _ms(600)),
        closeTo(1.02, 1e-9),
      );
    });

    test('采样间隔不足 300ms 的更新被忽略', () {
      final lock = AutomixPhaseLock();
      lock.update(errorSec: 0.06, at: _ms(0));
      lock.update(errorSec: 0.06, at: _ms(100));
      lock.update(errorSec: 0.06, at: _ms(200));
      expect(lock.correction, 0.0, reason: '三次都落在 300ms 窗口内，只算一次');
    });

    test('误差未改善连续 3 次后退出并回退基准速率', () {
      final lock = AutomixPhaseLock();
      for (var i = 0; i < 3; i++) {
        lock.update(errorSec: 0.06, at: _ms(i * 300));
      }
      expect(lock.trusted, isTrue);
      expect(lock.correction, closeTo(-0.02, 1e-9));

      for (var i = 3; i < 6; i++) {
        lock.update(errorSec: 0.06, at: _ms(i * 300));
      }
      expect(lock.trusted, isFalse);
      expect(lock.correction, 0.0);
      expect(
        lock.rateAt(nominalRate: 1.0, progress: 0.4, at: _ms(1800)),
        closeTo(1.0, 1e-9),
      );
    });

    test('误差持续改善时不累计失配，复位后恢复可信', () {
      final lock = AutomixPhaseLock();
      final errors = [0.09, 0.07, 0.05, 0.04, 0.03];
      for (var i = 0; i < errors.length; i++) {
        lock.update(errorSec: errors[i], at: _ms(i * 300));
      }
      expect(lock.trusted, isTrue);
      expect(lock.correction, closeTo(-0.02, 1e-9));

      lock.reset();
      expect(lock.trusted, isTrue);
      expect(lock.correction, 0.0);
      expect(lock.lastErrorSec, 0.0);
      expect(lock.rateAt(nominalRate: 1.0, progress: 0.3, at: _ms(9999)),
          closeTo(1.0, 1e-9));
    });

    test('过渡尾部与脉冲过期后不再施加修正', () {
      final lock = AutomixPhaseLock();
      for (var i = 0; i < 3; i++) {
        lock.update(errorSec: 0.06, at: _ms(i * 300));
      }
      expect(
        lock.rateAt(nominalRate: 1.0, progress: 0.89, at: _ms(600)),
        closeTo(0.98, 1e-9),
      );
      expect(
        lock.rateAt(nominalRate: 1.0, progress: 0.9, at: _ms(600)),
        closeTo(1.0, 1e-9),
        reason: '尾部保收束，必须回名义速率',
      );
      expect(
        lock.rateAt(nominalRate: 1.0, progress: 0.5, at: _ms(1100)),
        closeTo(1.0, 1e-9),
        reason: '450ms 修正脉冲过期后回名义速率',
      );
    });
  });
}