import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/automix/automix_dsp.dart';

/// 合成 click track：每 [periodSamples] 个样本放一个 200 样本的衰减脉冲。
Int16List clickTrack({
  required int sampleRate,
  required double bpm,
  required double seconds,
}) {
  final n = (sampleRate * seconds).round();
  final out = Int16List(n);
  final period = (sampleRate * 60.0 / bpm).round();
  const clickLen = 200;
  for (var t = 0; t + clickLen < n; t += period) {
    for (var k = 0; k < clickLen; k++) {
      final env = math.exp(-k / 40.0);
      out[t + k] = (30000 * env * (k % 2 == 0 ? 1 : -1)).round();
    }
  }
  return out;
}

void main() {
  group('onsetEnvelope', () {
    test('静音输入的包络全为 0', () {
      final env = onsetEnvelope(Int16List(48000), sampleRate: 48000);
      expect(env, isNotEmpty);
      expect(env.every((v) => v == 0), isTrue);
    });

    test('窗口太短（不足 1 帧）返回空列表，不抛异常', () {
      expect(onsetEnvelope(Int16List(10), sampleRate: 48000), isEmpty);
    });

    test('120BPM click track：包络峰值数量 ≈ 拍数（±2）', () {
      const sr = 48000;
      final pcm = clickTrack(sampleRate: sr, bpm: 120, seconds: 20);
      final env = onsetEnvelope(pcm, sampleRate: sr);
      final frameRate = envFrameRate(sampleRate: sr);
      var peaks = 0;
      var maxV = 0.0;
      for (final v in env) {
        if (v > maxV) maxV = v;
      }
      for (var i = 1; i < env.length - 1; i++) {
        if (env[i] > env[i - 1] && env[i] >= env[i + 1] && env[i] > maxV * 0.3) {
          peaks++;
        }
      }
      // 20s @120BPM = 40 拍
      expect(peaks, greaterThan(36));
      expect(peaks, lessThan(44));
      expect(frameRate, closeTo(43.48, 0.5));
    });
  });

  group('detectBpm', () {
    test('120BPM click track 测出 ≈120（±4）且置信度高', () {
      const sr = 48000;
      final env = onsetEnvelope(
        clickTrack(sampleRate: sr, bpm: 120, seconds: 20),
        sampleRate: sr,
      );
      final r = detectBpm(env, frameRate: envFrameRate(sampleRate: sr));
      expect(r.bpm, closeTo(120, 4));
      expect(r.confidence, greaterThan(0.5));
    });

    test('90BPM 与 150BPM 也落在各自真值附近', () {
      const sr = 48000;
      for (final bpm in [90.0, 150.0]) {
        final env = onsetEnvelope(
          clickTrack(sampleRate: sr, bpm: bpm, seconds: 20),
          sampleRate: sr,
        );
        final r = detectBpm(env, frameRate: envFrameRate(sampleRate: sr));
        expect(r.bpm, closeTo(bpm, 6), reason: 'bpm=$bpm');
      }
    });

    test('静音/过短输入返回 0 且置信度 0（不能返回 NaN）', () {
      final r = detectBpm(const <double>[], frameRate: 43.0);
      expect(r.bpm, 0);
      expect(r.confidence, 0);
      final flat = detectBpm(List<double>.filled(50, 0.0), frameRate: 43.0);
      expect(flat.bpm, 0);
    });
  });

  group('normalizeBpm', () {
    test('过低倍增、过高倍降，落到 [70,180]', () {
      expect(normalizeBpm(60), closeTo(120, 1e-9));
      expect(normalizeBpm(200), closeTo(100, 1e-9));
      expect(normalizeBpm(124), closeTo(124, 1e-9));
    });

    test('非法值返回 0', () {
      expect(normalizeBpm(0), 0);
      expect(normalizeBpm(-5), 0);
      expect(normalizeBpm(double.nan), 0);
    });
  });

  group('firstOnsetSec', () {
    test('click track 的首拍位置接近 0（±1 帧）', () {
      const sr = 48000;
      final env = onsetEnvelope(
        clickTrack(sampleRate: sr, bpm: 120, seconds: 20),
        sampleRate: sr,
      );
      final t = firstOnsetSec(env, envFrameRate(sampleRate: sr));
      expect(t, lessThan(0.1));
    });

    test('全零包络返回 0', () {
      expect(firstOnsetSec(List<double>.filled(100, 0.0), 43.0), 0);
    });
  });

  group('buildBeatGrid', () {
    test('从首拍起按拍长外推，不越过 untilSec', () {
      final grid = buildBeatGrid(
        firstBeatSec: 0.5, bpm: 120, untilSec: 3.0,
      );
      expect(grid.first, closeTo(0.5, 1e-9));
      expect(grid.length, 6); // 0.5,1.0,...,3.0
      expect(grid.last, closeTo(3.0, 1e-9));
    });

    test('BPM 非法或区间为空返回空列表', () {
      expect(buildBeatGrid(firstBeatSec: 0, bpm: 0, untilSec: 10), isEmpty);
      expect(buildBeatGrid(firstBeatSec: 5, bpm: 120, untilSec: 1), isEmpty);
    });
  });

  group('rhythmDensity', () {
    test('8 onsets/s 记满 1.0，2 onsets/s 得 0.25，钳在 [0,1]', () {
      expect(rhythmDensity(80, 10.0), closeTo(1.0, 1e-9));
      expect(rhythmDensity(20, 10.0), closeTo(0.25, 1e-9));
      expect(rhythmDensity(500, 10.0), 1.0);
      expect(rhythmDensity(1, 10.0), closeTo(0.0125, 1e-9));
    });

    test('时长非正返回 0（不能除零）', () {
      expect(rhythmDensity(10, 0), 0);
    });
  });

  group('loudnessDbfs', () {
    test('满幅正弦 ≈ -3 dBFS', () {
      final pcm = Int16List(48000);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = (32767 * math.sin(2 * math.pi * 440 * i / 48000)).round();
      }
      expect(loudnessDbfs(pcm), closeTo(-3.01, 0.3));
    });

    test('静音返回 -120（钳位下限），不是 NaN', () {
      expect(loudnessDbfs(Int16List(48000)), closeTo(-120, 1e-9));
    });
  });

  group('peakDbfsOf（音量均衡正增益的削波上界）', () {
    test('满幅正弦峰值 ≈ 0 dBFS（32767/32768）', () {
      final pcm = Int16List(48000);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = (32767 * math.sin(2 * math.pi * 440 * i / 48000)).round();
      }
      expect(peakDbfsOf(pcm), closeTo(-0.0003, 0.01));
    });

    test('半幅信号峰值 ≈ -6 dBFS（与响度不同口径：峰值看最大值，不是 RMS）', () {
      final pcm = Int16List(48000);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = (16384 * math.sin(2 * math.pi * 440 * i / 48000)).round();
      }
      expect(peakDbfsOf(pcm), closeTo(-6.02, 0.05));
      // 同一段的 RMS 分位值更低（正弦 RMS = 幅度/√2 → 再多 3dB）
      expect(loudnessDbfs(pcm), lessThan(peakDbfsOf(pcm) - 2.5));
    });

    test('静音 / 空数据返回 -120，不产生 -inf', () {
      expect(peakDbfsOf(Int16List(2048)), closeTo(-120, 1e-9));
      expect(peakDbfsOf(const <int>[]), closeTo(-120, 1e-9));
    });

    test('取绝对值：负半轴满幅同样算 0 dBFS', () {
      final pcm = Int16List.fromList(const <int>[-32768, 0, 0, 0]);
      expect(peakDbfsOf(pcm), closeTo(0, 0.001));
    });
  });

  group('loudnessCurve（P1 能量曲线）', () {
    test('4s 半幅正弦 → 8 格（0.5s 步长），每格 ≈ -9dBFS', () {
      final pcm = Int16List(48000 * 4);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = (16384 * math.sin(2 * math.pi * 440 * i / 48000)).round();
      }
      final curve = loudnessCurve(pcm, sampleRate: 48000);
      expect(curve.length, 8);
      for (final v in curve) {
        expect(v, closeTo(-9.03, 0.3));
      }
    });

    test('静音段 → -120（不用 -inf，可直接进 JSON）', () {
      final curve = loudnessCurve(Int16List(48000 * 2), sampleRate: 48000);
      expect(curve.length, 4);
      expect(curve.every((v) => v == -120), isTrue);
    });

    test('空 PCM / 非法采样率返回空列表', () {
      expect(loudnessCurve(const <int>[], sampleRate: 48000), isEmpty);
      expect(loudnessCurve(Int16List(100), sampleRate: 0), isEmpty);
    });
  });

  group('fadeOutStartSec（曲尾淡出点）', () {
    test('末尾持续下降：找到回落超过 4dB 的起点', () {
      // 起点 10s，0.5s/格：前 9 格 -10dB，从第 9 格起下降
      const curve = <double>[
        -10, -10, -10, -10, -10, -10, -10, -10, -12, -16, -22, -30,
      ];
      final got = fadeOutStartSec(curve, startSec: 10);
      expect(got, closeTo(10 + 9 * 0.5, 1e-9));
    });

    test('能量平坦（没有淡出）→ null', () {
      final flat = List<double>.filled(12, -10);
      expect(fadeOutStartSec(flat, startSec: 0), isNull);
    });

    test('只有最后一格掉下去（不算淡出）→ null', () {
      const curve = <double>[-10, -10, -10, -10, -10, -10, -10, -30];
      expect(fadeOutStartSec(curve, startSec: 0), isNull);
    });

    test('曲线太短 → null', () {
      expect(fadeOutStartSec(const <double>[-10, -20, -30], startSec: 0), isNull);
    });
  });

  group('estimateBarPhase（4/4 小节相位近似）', () {
    Int16List accentedTrack({required int accentPhase}) {
      const sr = 48000;
      const n = sr * 16;
      final out = Int16List(n);
      final period = (sr * 60.0 / 120).round();
      var beat = 0;
      for (var t = 0; t + 200 < n; t += period, beat++) {
        // 第 0 拍用中等力度保证 firstOnsetSec 锚定在第 0 拍（>0.3×max），
        // 重音拍更强、其余拍弱 → 相位均值的最大者就是 accentPhase。
        final amp = beat % 4 == accentPhase
            ? 30000
            : (beat % 4 == 0 ? 18000 : 6000);
        for (var k = 0; k < 200; k++) {
          final env = math.exp(-k / 40.0);
          out[t + k] = (amp * env * (k % 2 == 0 ? 1 : -1)).round();
        }
      }
      return out;
    }

    test('每 4 拍一个重音 → 能测出对应相位', () {
      const sr = 48000;
      final pcm = accentedTrack(accentPhase: 2);
      final env = onsetEnvelope(pcm, sampleRate: sr);
      final fr = envFrameRate(sampleRate: sr);
      final first = firstOnsetSec(env, fr);
      expect(
        estimateBarPhase(env, frameRate: fr, firstBeatSec: first, bpm: 120),
        2,
      );
    });

    test('所有拍重音相同 → 认为没有小节重音，返回 null', () {
      const sr = 48000;
      final pcm = clickTrack(sampleRate: sr, bpm: 120, seconds: 16);
      final env = onsetEnvelope(pcm, sampleRate: sr);
      final fr = envFrameRate(sampleRate: sr);
      final first = firstOnsetSec(env, fr);
      expect(
        estimateBarPhase(env, frameRate: fr, firstBeatSec: first, bpm: 120),
        isNull,
      );
    });

    test('参数非法 / 拍数太少 → null', () {
      expect(estimateBarPhase(const <double>[], frameRate: 43.5, firstBeatSec: 0, bpm: 120), isNull);
      expect(estimateBarPhase(const <double>[1, 1, 1], frameRate: 43.5, firstBeatSec: 0, bpm: 120), isNull);
      expect(estimateBarPhase(const <double>[1, 1, 1, 1, 1, 1], frameRate: 43.5, firstBeatSec: 0, bpm: 0), isNull);
    });
  });
}
