// 合成现代流行混音经过 44.1kHz / 1024 Hann 窗 / 45ms 跳步的原生特征管线，
// 验证真实 MusicOnsetDetector 的鼓点对齐率、检测延迟和无声段稳定性。
// 这是 DSP 特征管线与检测器的集成契约，与 detector 纯状态单元测试互补。
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/services/music_onset_detector.dart';

void main() {
  test('现代流行混音的鼓点对齐、延迟和无声段保持稳定', () {
    const sr = 44100;
    const durSec = 30.0;
    final n = (sr * durSec).toInt();
    final mix = Float64List(n);
    final rng = math.Random(7);

    final kicks = <double>[];

    // ── 合成 ──────────────────────────────────────────────
    // 底鼓：每拍（0.5s），110→50Hz 扫频 + 指数衰减
    for (var t = 0.0; t < durSec; t += 0.5) {
      kicks.add(t);
      final start = (t * sr).toInt();
      final len = (0.25 * sr).toInt();
      var phase = 0.0;
      for (var i = 0; i < len && start + i < n; i++) {
        final tt = i / sr;
        final f = 50.0 + 60.0 * math.exp(-tt / 0.035);
        phase += 2 * math.pi * f / sr;
        final env = math.exp(-tt / 0.09);
        mix[start + i] += 0.9 * env * math.sin(phase);
      }
    }
    // 军鼓：2/4 拍（+0.25s 偏移），带通噪声感 + 200Hz 鼓身
    for (var t = 0.25; t < durSec; t += 0.5) {
      final start = (t * sr).toInt();
      final len = (0.18 * sr).toInt();
      for (var i = 0; i < len && start + i < n; i++) {
        final tt = i / sr;
        final env = math.exp(-tt / 0.045);
        mix[start + i] +=
            0.30 * env * (rng.nextDouble() * 2 - 1) +
            0.15 * env * math.sin(2 * math.pi * 200 * tt);
      }
    }
    // 贝斯：八分音符（0.25s 网格，与军鼓同拍混叠）—— 低频带的实际主角
    const bassScale = [55.0, 55.0, 82.41, 55.0, 73.42, 55.0, 82.41, 98.0];
    var noteIdx = 0;
    for (var t = 0.0; t < durSec; t += 0.25) {
      final f = bassScale[noteIdx++ % bassScale.length];
      final start = (t * sr).toInt();
      final len = (0.24 * sr).toInt();
      for (var i = 0; i < len && start + i < n; i++) {
        final tt = i / sr;
        final atk = math.min(1.0, tt / 0.015);
        final rel = math.min(1.0, (0.24 - tt) / 0.04);
        final env = atk * rel;
        mix[start + i] += 0.5 *
            env *
            (math.sin(2 * math.pi * f * tt) +
                0.3 * math.sin(2 * math.pi * 2 * f * tt));
      }
    }
    // 人声：乐句式（3s 开 / 1.5s 关），220Hz 基频 + 泛音 + 颤音
    for (var t = 0.5; t < durSec; t += 4.5) {
      final end = math.min(durSec, t + 3.0);
      for (var i = (t * sr).toInt(); i < end * sr && i < n; i++) {
        final tt = i / sr;
        final syll = 0.55 + 0.45 * math.sin(2 * math.pi * (tt % 0.3) / 0.3);
        final f0 = 220.0 + 3.0 * math.sin(2 * math.pi * 5 * tt);
        mix[i] += syll *
            (0.12 * math.sin(2 * math.pi * f0 * tt) +
                0.06 * math.sin(2 * math.pi * 2 * f0 * tt) +
                0.03 * math.sin(2 * math.pi * 3 * f0 * tt));
      }
    }
    // 踩镲：每八分音符反拍，高频噪声短促
    for (var t = 0.125; t < durSec; t += 0.25) {
      final start = (t * sr).toInt();
      final len = (0.06 * sr).toInt();
      for (var i = 0; i < len && start + i < n; i++) {
        final tt = i / sr;
        mix[start + i] += 0.06 * math.exp(-tt / 0.02) * (rng.nextDouble() * 2 - 1);
      }
    }
    // 无声段（24s~26s）：只有底噪，模拟歌曲间隙 —— 全功能必须零触发
    for (var i = (24.0 * sr).toInt(); i < (26.0 * sr).toInt() && i < n; i++) {
      mix[i] = 0;
    }
    // 底噪
    for (var i = 0; i < n; i++) {
      mix[i] += 0.003 * (rng.nextDouble() * 2 - 1);
    }

    // ── 特征提取（复刻 SpectrumFft.magnitudesFrom + SpectrumFeatures 频带均值）──
    const fftSize = 1024;
    final hann = Float64List(fftSize);
    for (var i = 0; i < fftSize; i++) {
      hann[i] = 0.5 * (1 - math.cos(2 * math.pi * i / (fftSize - 1)));
    }
    // magIndex(30Hz)=0, magIndex(300Hz)=6 → low = mean(mags[0..6))，FFT bin 1..6
    const lowBins = [1, 2, 3, 4, 5, 6];
    // magIndex(3000)=68, magIndex(8000)=184 → high = mean(mags[68..184))，bin 69..184
    final highBins = List<int>.generate(116, (i) => 69 + i);

    double goertzelMag(Float64List frame, int bin) {
      final coeff = 2 * math.cos(2 * math.pi * bin / fftSize);
      var s1 = 0.0, s2 = 0.0;
      for (var i = 0; i < fftSize; i++) {
        final s = frame[i] + coeff * s1 - s2;
        s2 = s1;
        s1 = s;
      }
      return math.sqrt(s1 * s1 + s2 * s2 - coeff * s1 * s2);
    }

    final frame = Float64List(fftSize);
    const hopMs = 45;
    final hop = (sr * hopMs / 1000).round();
    final kickDet = MusicOnsetDetector();
    final snareDet = MusicOnsetDetector(
      sensitivity: 0.8,
      cooldown: const Duration(milliseconds: 160),
      noiseGate: 0.008,
    );
    final kickTriggers = <double>[];
    final snareTriggers = <double>[];

    for (var start = 0; start + fftSize <= n; start += hop) {
      for (var i = 0; i < fftSize; i++) {
        frame[i] = mix[start + i] * hann[i];
      }
      var lowSum = 0.0;
      for (final b in lowBins) {
        lowSum += goertzelMag(frame, b);
      }
      final low = lowSum / lowBins.length;
      var highSum = 0.0;
      for (final b in highBins) {
        highSum += goertzelMag(frame, b);
      }
      final high = highSum / highBins.length;

      final tMs = (start / sr * 1000).round();
      final t = Duration(milliseconds: tMs);
      if (kickDet.process(low, t)) kickTriggers.add(tMs.toDouble());
      if (snareDet.process(high, t)) snareTriggers.add(tMs.toDouble());
    }

    var kickAligned = 0;
    for (final t in kickTriggers) {
      if (_nearest(kicks, t).$2 <= 90) kickAligned++;
    }

    expect(kickTriggers, isNotEmpty, reason: '混合信号必须产生有效鼓点触发');

    final silentHits = [...kickTriggers, ...snareTriggers]
        .where((t) => t >= 24000 && t < 26000)
        .toList();
    expect(silentHits, isEmpty, reason: '无声段（仅底噪）不得有任何触发：$silentHits');

    final alignedRatio = kickAligned / kickTriggers.length;
    expect(alignedRatio, greaterThanOrEqualTo(0.75),
        reason: 'kick 对齐率 ${(alignedRatio * 100).toStringAsFixed(1)}% 低于 75% 门限');

    final deltas = [for (final t in kickTriggers) _nearest(kicks, t).$2]..sort();
    final medianDelta = deltas[deltas.length ~/ 2];
    expect(medianDelta, lessThanOrEqualTo(70),
        reason: 'kick 检测延迟中位数 ${medianDelta.toStringAsFixed(0)}ms 超过 70ms');
  });
}

/// (最近事件时刻, 距离 ms)
(double, double) _nearest(List<double> events, double tMs) {
  var best = 1e9;
  var bestT = 0.0;
  for (final e in events) {
    final d = (e * 1000 - tMs).abs();
    if (d < best) {
      best = d;
      bestT = e;
    }
  }
  return (bestT, best);
}
