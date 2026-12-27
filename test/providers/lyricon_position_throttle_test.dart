import 'package:flutter_test/flutter_test.dart';

import 'package:kupod_musicdisk/providers/player_provider.dart';

/// Lyricon 周期位置推送的墙钟节流门限（P1-1）。
///
/// 原生 setPosition 已改为喂 Auto PlaybackState，SDK 在两次更新间按
/// elapsedRealtime 插值；~200ms 的 positionStream 逐拍转发纯属冗余 IPC，
/// 这里锁住 1s 门限，防止后续被改回 200ms 或误降到 2s+。
void main() {
  final t0 = DateTime(2026, 12, 19, 12, 0, 0);

  group('shouldPushLyriconPosition', () {
    test('首次（无上次推送时间戳）放行', () {
      expect(shouldPushLyriconPosition(t0, null), isTrue);
    });

    test('未满 1s 拦截（200ms 位置流被节流）', () {
      expect(
        shouldPushLyriconPosition(t0.add(const Duration(milliseconds: 200)), t0),
        isFalse,
      );
      expect(
        shouldPushLyriconPosition(t0.add(const Duration(milliseconds: 999)), t0),
        isFalse,
      );
    });

    test('满 1s 放行', () {
      expect(
        shouldPushLyriconPosition(t0.add(const Duration(seconds: 1)), t0),
        isTrue,
      );
      expect(
        shouldPushLyriconPosition(t0.add(const Duration(seconds: 5)), t0),
        isTrue,
      );
    });

    test('墙钟回拨时放行，避免系统校时后长时间不推送', () {
      expect(
        shouldPushLyriconPosition(
          t0.subtract(const Duration(seconds: 30)),
          t0,
        ),
        isTrue,
      );
    });
  });
}
