import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/audio_service_io.dart';

void main() {
  group('crossfadeGains', () {
    test('端点：起点全是旧歌，终点全是新歌', () {
      final start = crossfadeGains(0);
      expect(start.outGain, closeTo(1.0, 1e-9));
      expect(start.inGain, closeTo(0.0, 1e-9));

      final end = crossfadeGains(1);
      expect(end.outGain, closeTo(0.0, 1e-9));
      expect(end.inGain, closeTo(1.0, 1e-9));
    });

    test('中点两路等增益 ≈0.707（等功率，不是线性的 0.5）', () {
      final mid = crossfadeGains(0.5);
      expect(mid.outGain, closeTo(0.70710678, 1e-6));
      expect(mid.inGain, closeTo(0.70710678, 1e-6));
    });

    test('全程功率恒定：outGain² + inGain² == 1', () {
      for (var i = 0; i <= 20; i++) {
        final g = crossfadeGains(i / 20);
        expect(g.outGain * g.outGain + g.inGain * g.inGain, closeTo(1.0, 1e-9));
      }
    });

    test('越界的 t 被截断，不产生负增益或过冲', () {
      expect(crossfadeGains(-1).outGain, closeTo(1.0, 1e-9));
      expect(crossfadeGains(-1).inGain, closeTo(0.0, 1e-9));
      expect(crossfadeGains(2).outGain, closeTo(0.0, 1e-9));
      expect(crossfadeGains(2).inGain, closeTo(1.0, 1e-9));
    });

    test('交叉点两首响度相当——「当前歌曲」在此刻换歌才不违和', () {
      final g = crossfadeGains(kCrossfadeCrossoverProgress);
      expect(g.inGain, closeTo(g.outGain, 1e-9));
    });

    test('交叉点之前旧歌更响，之后新歌更响', () {
      final before = crossfadeGains(kCrossfadeCrossoverProgress - 0.2);
      expect(before.outGain, greaterThan(before.inGain));
      final after = crossfadeGains(kCrossfadeCrossoverProgress + 0.2);
      expect(after.inGain, greaterThan(after.outGain));
    });
  });

  group('crossfadeDeckVolumes', () {
    test('响歌淡入（新歌衰减 0.5、旧歌 1.0）：新歌全程不超过目标且不回冲 1.0', () {
      for (var i = 0; i <= 20; i++) {
        final t = i / 20;
        final v = crossfadeDeckVolumes(
          t: t,
          userVolume: 1.0,
          outgoingAtten: 1.0,
          incomingAtten: 0.5,
        );
        final gains = crossfadeGains(t);
        expect(v.outVolume, closeTo(gains.outGain, 1e-9));
        expect(v.inVolume, closeTo(gains.inGain * 0.5, 1e-9));
        expect(v.inVolume, lessThanOrEqualTo(0.5 + 1e-9));
      }
      final end = crossfadeDeckVolumes(
        t: 1.0,
        userVolume: 1.0,
        outgoingAtten: 1.0,
        incomingAtten: 0.5,
      );
      expect(end.inVolume, closeTo(0.5, 1e-9),
          reason: '过渡收尾必须与均衡后的目标音量完全一致');
    });

    test('两路各用各的衰减：旧歌 0.5、新歌 1.0 不串台', () {
      final mid = crossfadeDeckVolumes(
        t: 0.5,
        userVolume: 0.8,
        outgoingAtten: 0.5,
        incomingAtten: 1.0,
        duckFactor: 0.5,
      );
      const halfPower = 0.7071067811865476;
      expect(mid.outVolume, closeTo(0.8 * 0.5 * 0.5 * halfPower, 1e-9));
      expect(mid.inVolume, closeTo(0.8 * 1.0 * 0.5 * halfPower, 1e-9));
    });

    test('端点与等功率增益对齐：t=0 仅旧歌、t=1 仅新歌', () {
      final start = crossfadeDeckVolumes(
        t: 0,
        userVolume: 1.0,
        outgoingAtten: 0.5,
        incomingAtten: 0.8,
      );
      final end = crossfadeDeckVolumes(
        t: 1,
        userVolume: 1.0,
        outgoingAtten: 0.5,
        incomingAtten: 0.8,
      );
      expect(start.outVolume, closeTo(0.5, 1e-9));
      expect(start.inVolume, closeTo(0.0, 1e-9));
      expect(end.outVolume, closeTo(0.0, 1e-9));
      expect(end.inVolume, closeTo(0.8, 1e-9));
    });
  });

  group('decideCrossfadePhase', () {
    const fade = Duration(seconds: 6);
    const songLength = Duration(minutes: 4);

    CrossfadePhase phaseAt(
      Duration position, {
      Duration? duration = songLength,
      Duration crossfadeDuration = fade,
      bool enabled = true,
      bool prepared = false,
      bool fading = false,
    }) =>
        decideCrossfadePhase(
          position: position,
          duration: duration,
          crossfadeDuration: crossfadeDuration,
          enabled: enabled,
          prepared: prepared,
          fading: fading,
        );

    test('远离结尾时什么都不做', () {
      expect(phaseAt(Duration.zero), CrossfadePhase.idle);
      expect(phaseAt(const Duration(minutes: 2)), CrossfadePhase.idle);
    });

    test('进入"淡化时长 + 预加载提前量"窗口后开始预加载', () {
      // 剩余 16s = fade(6s) + lead(10s) 的边界
      expect(
        phaseAt(songLength - (fade + kCrossfadePrepareLead)),
        CrossfadePhase.prepare,
      );
      expect(
        phaseAt(songLength - (fade + const Duration(seconds: 10))),
        CrossfadePhase.prepare,
      );
      // 剩余再多 1s，还没进窗口
      expect(
        phaseAt(songLength -
            (fade + kCrossfadePrepareLead + const Duration(seconds: 1))),
        CrossfadePhase.idle,
      );
    });

    test('已预加载完成时，窗口内不重复预加载', () {
      expect(
        phaseAt(songLength - const Duration(seconds: 8), prepared: true),
        CrossfadePhase.idle,
      );
    });

    test('剩余时间进入淡化时长且已预加载 → 开始淡化', () {
      expect(
        phaseAt(songLength - fade, prepared: true),
        CrossfadePhase.start,
      );
      expect(
        phaseAt(songLength - const Duration(seconds: 2), prepared: true),
        CrossfadePhase.start,
      );
    });

    test('到点了但预加载没完成 → 补一次预加载，不直接起播', () {
      expect(phaseAt(songLength - fade), CrossfadePhase.prepare);
    });

    test('淡化已在进行中 → 不再触发', () {
      expect(
        phaseAt(songLength - const Duration(seconds: 2),
            prepared: true, fading: true),
        CrossfadePhase.idle,
      );
    });

    test('前置条件不满足（enabled=false）→ 全程 idle', () {
      expect(
        phaseAt(songLength - const Duration(seconds: 2),
            prepared: true, enabled: false),
        CrossfadePhase.idle,
      );
    });

    test('时长未知 / 为零 → idle（无法判断结尾在哪）', () {
      expect(phaseAt(const Duration(seconds: 1), duration: null),
          CrossfadePhase.idle);
      expect(phaseAt(Duration.zero, duration: Duration.zero),
          CrossfadePhase.idle);
    });

    test('淡化时长为零 → idle', () {
      expect(
        phaseAt(songLength - const Duration(seconds: 1),
            crossfadeDuration: Duration.zero),
        CrossfadePhase.idle,
      );
    });

    test('曲子太短（< 2×淡化 + 余量）→ 不叠加', () {
      // 6s 淡化需要至少 6*2+2 = 14s
      const short = Duration(seconds: 13);
      expect(phaseAt(const Duration(seconds: 8), duration: short),
          CrossfadePhase.idle);
      // 刚好够长
      const justEnough = Duration(seconds: 14);
      expect(
        phaseAt(justEnough - fade, duration: justEnough, prepared: true),
        CrossfadePhase.start,
      );
    });

    test('已越过结尾（兜底路径）→ idle，交给原有 completed 流程', () {
      expect(
        phaseAt(songLength, prepared: true),
        CrossfadePhase.idle,
      );
      expect(
        phaseAt(songLength + const Duration(seconds: 1), prepared: true),
        CrossfadePhase.idle,
      );
    });
  });
}
