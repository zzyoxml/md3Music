import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/audio_service_io.dart';

void main() {
  group('中断暂停自动恢复时效（kInterruptionAutoResumeMaxAge）', () {
    test('常量口径：5 分钟', () {
      expect(kInterruptionAutoResumeMaxAge, const Duration(minutes: 5));
    });

    test('无记录（null）→ 未过期（保持既有行为）', () {
      expect(isInterruptionAutoResumeStale(pausedAt: null), isFalse);
    });

    test('暂停后 4 分 59 秒到达的 GAIN → 未过期', () {
      final t0 = DateTime(2026, 12, 21, 2, 0, 0);
      expect(
        isInterruptionAutoResumeStale(
          pausedAt: t0,
          now: t0.add(const Duration(minutes: 4, seconds: 59)),
        ),
        isFalse,
      );
    });

    test('恰好 5 分钟整 → 未过期（边界：超过才算过期）', () {
      final t0 = DateTime(2026, 12, 21, 2, 0, 0);
      expect(
        isInterruptionAutoResumeStale(
          pausedAt: t0,
          now: t0.add(const Duration(minutes: 5)),
        ),
        isFalse,
      );
    });

    test('深睡唤醒后补放的迟到 GAIN（超过 5 分钟）→ 过期', () {
      final t0 = DateTime(2026, 12, 21, 2, 0, 0);
      expect(
        isInterruptionAutoResumeStale(
          pausedAt: t0,
          now: t0.add(const Duration(minutes: 5, seconds: 1)),
        ),
        isTrue,
      );
      expect(
        isInterruptionAutoResumeStale(
          pausedAt: t0,
          now: t0.add(const Duration(hours: 8)),
        ),
        isTrue,
      );
    });

    test('时间回拨（now 早于 pausedAt）→ 未过期', () {
      final t0 = DateTime(2026, 12, 21, 2, 0, 0);
      expect(
        isInterruptionAutoResumeStale(
          pausedAt: t0,
          now: t0.subtract(const Duration(minutes: 1)),
        ),
        isFalse,
      );
    });
  });

  group('通话暂停自动恢复时效（存活心跳）', () {
    test('常量口径：心跳 1 分钟 / 新鲜窗口 3 分钟', () {
      expect(kCallAliveHeartbeatInterval, const Duration(minutes: 1));
      expect(kCallAliveFreshWindow, const Duration(minutes: 3));
      expect(kCallAliveFreshWindow, greaterThan(kCallAliveHeartbeatInterval));
    });

    test('无心跳记录 → 未过期（保守放行）', () {
      expect(isCallAutoResumeStale(lastAliveAt: null), isFalse);
    });

    test('真实长通话：挂断前最后一次心跳仍新鲜 → 未过期（长通话照常续播）', () {
      final hungUpAt = DateTime(2026, 12, 21, 3, 0, 0);
      // 40 分钟通话里心跳每分钟刷新一次；挂断前 30 秒刚刷过一次。
      final lastBeat = hungUpAt.subtract(const Duration(seconds: 30));
      expect(
        isCallAutoResumeStale(lastAliveAt: lastBeat, now: hungUpAt),
        isFalse,
      );
    });

    test('深睡冻结：心跳停在入睡前（超过窗口）→ 唤醒补放的 callEnd 过期', () {
      final sleptAt = DateTime(2026, 12, 21, 2, 0, 0);
      final wokeAt = sleptAt.add(const Duration(hours: 6));
      expect(
        isCallAutoResumeStale(lastAliveAt: sleptAt, now: wokeAt),
        isTrue,
      );
    });

    test('边界：恰好 3 分钟 → 未过期；3 分 1 秒 → 过期', () {
      final t0 = DateTime(2026, 12, 21, 2, 0, 0);
      expect(
        isCallAutoResumeStale(
          lastAliveAt: t0,
          now: t0.add(const Duration(minutes: 3)),
        ),
        isFalse,
      );
      expect(
        isCallAutoResumeStale(
          lastAliveAt: t0,
          now: t0.add(const Duration(minutes: 3, seconds: 1)),
        ),
        isTrue,
      );
    });

    test('时间回拨（now 早于 lastAliveAt）→ 未过期', () {
      final t0 = DateTime(2026, 12, 21, 2, 0, 0);
      expect(
        isCallAutoResumeStale(
          lastAliveAt: t0,
          now: t0.subtract(const Duration(minutes: 1)),
        ),
        isFalse,
      );
    });
  });
}