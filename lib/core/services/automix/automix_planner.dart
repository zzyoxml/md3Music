import 'dart:math' as math;

import 'automix_analysis.dart';
import 'automix_dsp.dart' show kAutomixCurveStepSec;

/// 变速倍率的可信区间（±6%）。超出就说明两首不是一个节拍体系，
/// 硬拉会让下一首明显变调/变慢，此时改为不变速的长淡化。
const double kAutomixMinRate = 0.94;
const double kAutomixMaxRate = 1.06;

/// 倍率与 1.0 的差小于此值时不动速度（避免无意义的 time-stretch 开销）。
const double kAutomixRateEpsilon = 0.005;

/// 淡化时长下限/上限（与 SettingsRepository 的 crossfade 区间保持一致）。
const int kAutomixMinFadeSeconds = 2;
const int kAutomixMaxFadeSeconds = 12;

/// 拍点吸附的最大搜索半径（半拍）。超过就说明附近没有可用拍点，不吸附。
const double kBeatSnapMaxRatio = 0.5;

/// 起淡迟到时仍值得压缩的最小过渡时长；再短就不值得做 AutoMix（放弃参数走回退）。
const int kAutomixLateMinFadeSeconds = 3;

/// 迟到压缩时给曲尾留的余量（避免过渡刚好跨过曲尾）。
const int kAutomixLateMarginMs = 250;

/// —— 速率包络（P0-2）——
///
/// 过渡进度 p∈[0,1] 的 smoothstep 缓动（AM++ `AutoMixEnvelope.smooth` 同款）：
/// 慢起 → 中段快 → 慢收，避免速率阶跃。
double automixSmooth(double p) {
  final x = p.clamp(0.0, 1.0);
  return x * x * (3 - 2 * x);
}

/// 速率包络：p=0 为 [startRate]，p=1 为 [endRate]，中间按 smoothstep 插值。
double automixRateAt(
  double p, {
  required double startRate,
  required double endRate,
}) =>
    startRate + (endRate - startRate) * automixSmooth(p);

/// 到进度 [p] 为止消耗的**媒体时长（秒）**，即 [automixRateAt] 对 p 的积分。
///
/// 公式与 AM++ `AutoMixEnvelope.content` 一致；start=end=1 时恒等于 duration*p。
double automixContent(
  double durationSec,
  double p, {
  required double startRate,
  required double endRate,
}) {
  final x = p.clamp(0.0, 1.0);
  return durationSec *
      (startRate * x + (endRate - startRate) * x * x * x * (1 - x / 2));
}

/// 已消耗媒体时长（秒）→ 进度 p（18 次二分反演，与 AM++ 同款）。
///
/// 速率在变时不能用「elapsed / duration」线性算进度：各步速率不同，
/// 必须按 content 积分反演，否则两路包的推进速度会对不上拍。
double automixProgressFromElapsed({
  required double elapsedSec,
  required double durationSec,
  required double startRate,
  required double endRate,
}) {
  if (durationSec <= 0) return 1.0;
  if (elapsedSec <= 0) return 0.0;
  final total = automixContent(
    durationSec,
    1.0,
    startRate: startRate,
    endRate: endRate,
  );
  if (elapsedSec >= total) return 1.0;
  var lo = 0.0;
  var hi = 1.0;
  for (var i = 0; i < 18; i++) {
    final mid = (lo + hi) / 2;
    if (automixContent(
          durationSec,
          mid,
          startRate: startRate,
          endRate: endRate,
        ) <
        elapsedSec) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return (lo + hi) / 2;
}

/// 把 [bpm] 折叠到与 [target] 最接近的倍频（bpm/2、bpm、bpm*2）。
///
/// 修掉 60 vs 120 这类八度歧义（AM++ `smartPlan` 用同样方式折叠 incoming BPM）。
double foldBpmTo(double bpm, double target) {
  if (!bpm.isFinite || bpm <= 0 || !target.isFinite || target <= 0) return bpm;
  var best = bpm;
  var bestDiff = (bpm - target).abs();
  for (final cand in [bpm / 2, bpm * 2]) {
    final diff = (cand - target).abs();
    if (diff < bestDiff) {
      best = cand;
      bestDiff = diff;
    }
  }
  return best;
}

/// 起淡点晚于计划时，把过渡时长压缩到 outgoing 剩余时长能容纳的最大值。
///
/// outgoing 侧 content 消耗 = duration * (1 + outgoingRateEnd) / 2，
/// 所以可容纳的过渡时长 = (剩余秒 - 余量) / 该系数。
/// 返回 null 表示剩余不足 [kAutomixLateMinFadeSeconds] → 调用方放弃 AutoMix 参数。
Duration? fitAutomixFadeToRemaining({
  required Duration remaining,
  required Duration plannedFade,
  required double outgoingRateEnd,
}) {
  final remainingSec = remaining.inMicroseconds / 1e6;
  final usableSec = remainingSec - kAutomixLateMarginMs / 1000.0;
  if (usableSec <= 0) return null;
  final k = (1.0 + outgoingRateEnd) / 2.0;
  final maxSec = usableSec / (k <= 0 ? 1.0 : k);
  final plannedSec = plannedFade.inMicroseconds / 1e6;
  final sec = plannedSec < maxSec ? plannedSec : maxSec;
  if (sec < kAutomixLateMinFadeSeconds) return null;
  return Duration(microseconds: (sec * 1e6).round());
}

/// 按剩余时长压缩过渡规划；保留入场相位与诊断字段，返回 null 表示放弃 AutoMix 参数。
AutomixPlan? shrinkAutomixPlanToRemaining(
  AutomixPlan plan, {
  required Duration position,
  required Duration remaining,
}) {
  final fitted = fitAutomixFadeToRemaining(
    remaining: remaining,
    plannedFade: plan.fadeDuration,
    outgoingRateEnd: plan.outgoingRateEnd,
  );
  if (fitted == null) return null;
  return AutomixPlan(
    strategy: plan.strategy,
    fadeDuration: fitted,
    fadeStartPosition: position,
    incomingRate: plan.incomingRate,
    outgoingRateEnd: plan.outgoingRateEnd,
    incomingStart: plan.incomingStart,
    score: plan.score,
    candidateCount: plan.candidateCount,
    downgradeReason: plan.downgradeReason,
  );
}

/// —— 三频段 EQ 包络（P1-2，AM++ `AutoMixEnvelope.equalizer` 同款）——
///
/// 低频交接：过渡中段当前曲低频压 12dB、下一首低频从 -12dB 抬回 0；
/// 中高频两侧各做轻微让位，避免两首硬叠。返回值单位 dB（≤0，只衰减不放大）。
double _smoothRange(double from, double to, double value) {
  final t = ((value - from) / (to - from)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

({double low, double mid, double high}) automixOutgoingEqAt(double p) {
  final bass = _smoothRange(0.24, 0.76, p);
  final exit = _smoothRange(0.5, 1.0, p);
  return (low: -12.0 * bass, mid: -3.5 * exit, high: -1.5 * exit);
}

({double low, double mid, double high}) automixIncomingEqAt(double p) {
  final bass = _smoothRange(0.24, 0.76, p);
  final entry = 1.0 - _smoothRange(0.0, 0.48, p);
  return (low: -12.0 * (1.0 - bass), mid: -2.5 * entry, high: -1.0 * entry);
}

/// 能量曲线读取器：dBFS 曲线 → 归一化能量 / dB 插值（AM++ `Signal` 同口径）。
class _EnergyCurve {
  _EnergyCurve(this.db, {required this.startSec, required this.stepSec});

  final List<double> db;
  final double startSec;
  final double stepSec;

  late final List<double> _amp = [
    for (final v in db) math.pow(10.0, v / 20.0).toDouble(),
  ];
  late final double _p90 = _computeP90();

  double _computeP90() {
    final sorted = [..._amp]..sort();
    final idx =
        ((sorted.length - 1) * 0.9).round().clamp(0, sorted.length - 1);
    final v = sorted[idx];
    return v > 0 ? v : 1.0;
  }

  bool get usable => db.length >= 4;

  double _sample(List<double> list, double tSec) {
    final pos = (tSec - startSec) / stepSec;
    if (!pos.isFinite) return list.first;
    final clamped = pos.clamp(0.0, (list.length - 1).toDouble());
    final i = clamped.floor();
    final j = math.min(i + 1, list.length - 1);
    final f = clamped - i;
    return list[i] + (list[j] - list[i]) * f;
  }

  /// 相对曲线 p90 的归一化能量（0..1）。
  double energy(double tSec) => (_sample(_amp, tSec) / _p90).clamp(0.0, 1.0);

  double levelDb(double tSec) => _sample(db, tSec);

  /// t 前后各 0.5s 的能量跳变（0 平滑 .. 1 突变）。
  double jump(double tSec) =>
      (energy(tSec + 0.5) - energy(tSec - 0.5)).abs().clamp(0.0, 1.0);
}

/// 小节对齐惩罚（0 = 正好落在小节起点，1 = 离最近小节线 ≥0.12s）。
double _barPhasePenalty(
  double timeSec,
  double firstBeatSec,
  double beatPeriod,
  int? barPhase,
) {
  if (barPhase == null || !beatPeriod.isFinite || beatPeriod <= 0) return 0.0;
  if (!firstBeatSec.isFinite) return 0.0;
  var delta = (timeSec - firstBeatSec) / beatPeriod - barPhase;
  delta = delta % 4.0;
  if (delta < 0) delta += 4.0;
  if (delta > 2.0) delta -= 4.0;
  final distSec = (delta * beatPeriod).abs();
  return (distSec / 0.12).clamp(0.0, 1.0);
}

/// 在理想起点附近的拍点里按加权打分挑一个（P1-1，权重对齐 AM++ `score`）。
///
/// 与 AM++ 的差异：下一首入口恒为 0（旧计划明确不做跳前奏），因此与入口
/// 有关的项（入口尽早 / 入口小节 / 入口能量）对所有候选是常数，已省略；
/// 边界项用「能量跳变越小越好」（AM++ 的 boundary 方向相反，这里按听感改直）。
({Duration start, double score, int candidates}) _chooseAutomixStart({
  required AutomixAnalysis outgoing,
  required AutomixAnalysis incoming,
  required Duration duration,
  required Duration fade,
  required Duration position,
  required double outgoingRateEnd,
  required double incomingRateStart,
}) {
  final durationSec = duration.inMicroseconds / 1e6;
  final fadeSec = fade.inMicroseconds / 1e6;
  final idealSec = durationSec - fadeSec;
  final outBpm = outgoing.endingBpm;
  final period = 60.0 / outBpm;
  final firstBeat = outgoing.endingFirstBeatSec;
  final latestSec = durationSec - 0.5;
  final minStartSec = math.max(position.inMicroseconds / 1e6, 0.0);
  final outConsumed = automixContent(
    fadeSec,
    1.0,
    startRate: 1.0,
    endRate: outgoingRateEnd,
  );
  final inConsumed = automixContent(
    fadeSec,
    1.0,
    startRate: incomingRateStart,
    endRate: 1.0,
  );

  final candidates = <double>[];
  if (period.isFinite && period > 0.05 && firstBeat.isFinite) {
    // 候选：理想起点往前 max(2×过渡时长, 12s) 内的拍点，且不晚于理想起点
    // （AM++ 的 aCandidates 同口径：晚于理想点会跨到曲尾之后）。
    final windowSec = math.max(2.0 * fadeSec, 12.0);
    final lower = math.max(durationSec * 0.52, idealSec - windowSec);
    final kMax = ((idealSec - firstBeat) / period).floor();
    final kMin = math.max(((lower - firstBeat) / period).ceil(), kMax - 64);
    for (var k = kMin; k <= kMax; k++) {
      final t = firstBeat + k * period;
      if (t < minStartSec - 1e-6) continue;
      if (t > latestSec) continue;
      // 起淡后需要消费的内容不能超出曲尾（理想起点的内容消费恰好到曲尾，
      // 所以这里是「允许等于 duration」，不是提前截断）
      if (t + outConsumed > durationSec + 1e-3) continue;
      candidates.add(t);
    }
  }
  if (candidates.isEmpty) {
    return (
      start: Duration(microseconds: (idealSec * 1e6).round()),
      score: 0.0,
      candidates: 0,
    );
  }

  final outCurveRaw = outgoing.tailLoudnessCurve;
  final outCurveStart = outgoing.tailCurveStartSec;
  final inCurveRaw = incoming.loudnessCurve;
  final outCurve = (outCurveRaw != null &&
          outCurveStart != null &&
          outCurveRaw.length >= 4)
      ? _EnergyCurve(
          outCurveRaw,
          startSec: outCurveStart,
          stepSec: kAutomixCurveStepSec,
        )
      : null;
  final inCurve = (inCurveRaw != null && inCurveRaw.length >= 4)
      ? _EnergyCurve(inCurveRaw, startSec: 0, stepSec: kAutomixCurveStepSec)
      : null;
  final hasCurves =
      outCurve != null && outCurve.usable && inCurve != null && inCurve.usable;
  final outBarPhase =
      outgoing.tailUsable ? outgoing.tailBarPhase : outgoing.barPhase;
  final inRef = hasCurves ? inCurve.energy(inConsumed) : 0.0;

  var bestStart = idealSec;
  var bestScore = double.infinity;
  for (final out in candidates) {
    var score =
        0.25 * ((idealSec - out).abs() / math.max(2.0 * fadeSec, 24.0));
    score += 0.14 * _barPhasePenalty(out, firstBeat, period, outBarPhase);
    final fadeOut = outgoing.fadeOutStartSec;
    if (fadeOut != null && fadeOut.isFinite) {
      score += 0.03 * ((fadeOut - out).abs() / 24.0).clamp(0.0, 1.0);
    }
    if (hasCurves) {
      score += 0.08 * outCurve.jump(out);
      final outRef = outCurve.energy(out);
      for (var i = 1; i <= 7; i++) {
        final p = i / 8.0;
        final outTime = out +
            automixContent(
              fadeSec,
              p,
              startRate: 1.0,
              endRate: outgoingRateEnd,
            );
        final inTime = automixContent(
          fadeSec,
          p,
          startRate: incomingRateStart,
          endRate: 1.0,
        );
        final outGain = math.cos(p * math.pi / 2);
        final inGain = math.sin(p * math.pi / 2);
        final expected = outRef + (inRef - outRef) * p;
        final combined = outCurve.energy(outTime) * outGain +
            inCurve.energy(inTime) * inGain;
        final continuity = (combined - expected).abs().clamp(0.0, 1.0);
        final mismatch =
            ((outCurve.levelDb(outTime) - inCurve.levelDb(inTime)).abs() /
                    24.0)
                .clamp(0.0, 1.0) *
            math.min(outGain, inGain);
        score += (0.22 * continuity + 0.10 * mismatch) / 7.0;
      }
    }
    if (score < bestScore) {
      bestScore = score;
      bestStart = out;
    }
  }
  return (
    start: Duration(microseconds: (bestStart * 1e6).round()),
    score: bestScore.isFinite ? bestScore : 0.0,
    candidates: candidates.length,
  );
}

enum AutomixStrategy {
  /// 节拍对齐 + 保音高变速：两首 BPM 接近，能做 DJ 式对拍。
  beatmatch,

  /// 只做淡化：BPM 差太大或响度差太大，变速/对拍都不合适。
  gradualBlend,

  /// 分析不可用：完全退回现有固定时长淡化。
  fallback,
}

class AutomixPlan {
  const AutomixPlan({
    required this.strategy,
    required this.fadeDuration,
    required this.fadeStartPosition,
    required this.incomingRate,
    this.outgoingRateEnd = 1.0,
    this.incomingStart = Duration.zero,
    this.score = 0.0,
    this.candidateCount = 0,
    this.downgradeReason,
  });

  final AutomixStrategy strategy;
  final Duration fadeDuration;

  /// 当前歌曲的**绝对位置**：到这个点才开始淡化（拍点吸附后的结果）。
  final Duration fadeStartPosition;

  /// 下一首的入场位置：对拍时 seek 到 incoming 的首拍，否则从 0s 开始。
  final Duration incomingStart;

  /// 下一首在过渡**起点**的播放速率（1.0 = 不变速）。兼容旧字段：
  /// 过渡内它会沿包络回归 1.0（见 [outgoingRateEnd] 的说明）。
  final double incomingRate;

  /// 当前曲在过渡**终点**的播放速率（起点恒为 1.0）。
  ///
  /// 与 [incomingRate] 互为倒数：out 1→1/ratio、in ratio→1，让两路瞬时 BPM
  /// 在过渡全程严格相等，结束时下一首回到原生速度（不再整首变速）。
  final double outgoingRateEnd;

  /// 打分规划选出的最优候选得分（仅日志诊断用；fallback / 无候选时为 0）。
  final double score;

  /// 参与打分的拍点候选数（仅日志诊断用）。
  final int candidateCount;

  /// 降级原因（仅日志诊断用；如 `longIntro` / `alignmentFailed`）。
  final String? downgradeReason;

  /// 是否需要在过渡内驱动速率包络（两端都是 1.0 时不需要）。
  bool get hasRateEnvelope =>
      (outgoingRateEnd - 1.0).abs() >= kAutomixRateEpsilon ||
      (incomingRate - 1.0).abs() >= kAutomixRateEpsilon;
}

/// 规划一次 AutoMix 过渡。
///
/// 纯函数、无副作用，便于单测（与 `decideCrossfadePhase` 同风格）。
/// 任何一步拿不到可靠信息就降级，绝不返回会让播放错乱的参数：
/// - 分析缺失/置信度不足 → [AutomixStrategy.fallback]；
/// - BPM 差超出 ±6% → 钳位 + 降级为 [AutomixStrategy.gradualBlend]；
/// - 拍点吸附不到 → 用未吸附的理想起点。
AutomixPlan planAutomix({
  required AutomixAnalysis? outgoing,
  required AutomixAnalysis? incoming,
  required Duration position,
  required Duration? duration,
  required Duration userFade,
  Duration? incomingDuration,
}) {
  final baseFade = userFade;
  if (duration == null || duration <= Duration.zero) {
    // 时长未知：无法定位尾部。起点 = 当前位置，即"立刻按用户时长淡"，
    // 由上层的时间轴判断（decideCrossfadePhase 在 duration 为空时本来就返回 idle）
    // 兜住，这里只保证不产生未来或负的起点。
    return AutomixPlan(
      strategy: AutomixStrategy.fallback,
      fadeDuration: baseFade,
      fadeStartPosition: position,
      incomingRate: 1.0,
    );
  }

  final idealStart = duration - baseFade;
  if (outgoing == null ||
      incoming == null ||
      !outgoing.endingUsable ||
      !incoming.usable) {
    return AutomixPlan(
      strategy: AutomixStrategy.fallback,
      fadeDuration: baseFade,
      fadeStartPosition: idealStart,
      incomingRate: 1.0,
    );
  }

  // —— 1. 变速倍率（双路速率包络）——
  //
  // 「是否算对拍成功」的判据是**两首 BPM 是否落在同一节拍体系内（±6%）**，
  // 而**不是**「是否需要变速」。二者会在一种常见情形下分叉：两首 BPM 几乎相同
  // （差 <0.5%）时不变速，但拍点对齐依然完全有效 —— 早期版本用 `rate != 1.0`
  // 判定，把这种情况误判成 gradualBlend（真机实测：119.8 → 120.4 差 0.5%，
  // 日志显示 gradualBlend rate=1.000，看起来像对拍没生效）。
  //
  // outgoing 用**曲尾**节拍（尾部窗口），incoming 用曲首节拍；incoming BPM
  // 先折叠到最近的倍频（60 vs 120 这类八度歧义）。
  final outBpm = outgoing.endingBpm;
  final inBpm = foldBpmTo(incoming.bpm, outBpm);
  final rawRate = outBpm / inBpm;
  final withinBeatRange =
      rawRate >= kAutomixMinRate && rawRate <= kAutomixMaxRate;
  var ratio = rawRate.clamp(kAutomixMinRate, kAutomixMaxRate);
  // 差得太小就不值得动速度（省掉无意义的 time-stretch），但仍按对拍处理
  if ((ratio - 1.0).abs() < kAutomixRateEpsilon) ratio = 1.0;
  final tempoMatched = withinBeatRange;

  // —— 2. 自适应时长（只缩短，不延长）——
  //
  // 为什么不能延长：`decideCrossfadePhase` 以**用户设置的时长**判定起淡时刻，
  // 而起淡闸门只能把起淡点**往后推**、不能往前拉。若 plan 的淡化比用户时长更长
  // （例如默认 4s 被延长到 5s），相位判定会在 remaining≤4s 才放行，此时斜坡
  // 只剩 4s 可走 —— 淡化在曲尾被截断，音量停在半路突然切歌。
  // 因此用户设置的时长即上限，AutoMix 只在「节奏太密」时缩短，避免糊成一团。
  final density = math.max(outgoing.rhythmDensity, incoming.rhythmDensity);
  final scale = density > 0.65
      ? 0.5
      : density > 0.5
          ? 0.7
          : 1.0;
  var fadeSeconds = (baseFade.inSeconds * scale).round();
  fadeSeconds = fadeSeconds.clamp(kAutomixMinFadeSeconds, kAutomixMaxFadeSeconds).toInt();
  // 硬上限：任何时候不超过用户设置（上面 scale ≤ 1.0 已保证，这里是兜底）
  if (fadeSeconds > baseFade.inSeconds) fadeSeconds = baseFade.inSeconds;
  // 不超过曲长的 1/3，避免短歌被淡化吃掉大半
  final maxByDuration = duration.inSeconds ~/ 3;
  if (maxByDuration >= kAutomixMinFadeSeconds && fadeSeconds > maxByDuration) {
    fadeSeconds = maxByDuration;
  }
  final fade = Duration(seconds: fadeSeconds);

  // —— 3. 策略 ——
  final loudnessGap = (outgoing.loudnessDbfs - incoming.loudnessDbfs).abs();
  var strategy = tempoMatched && loudnessGap <= 6.0
      ? AutomixStrategy.beatmatch
      : AutomixStrategy.gradualBlend;
  var incomingStart = Duration.zero;
  String? downgradeReason;
  if (strategy == AutomixStrategy.beatmatch) {
    // 长前奏保护：为了对拍把下一首切到很靠后的首拍会直接吃掉前奏。
    // 上限取 12s 与下一首 10% 曲长的较小值；超出则不做对拍。
    final maxStartSec = incomingDuration != null &&
            incomingDuration > Duration.zero
        ? math.min(12.0, incomingDuration.inMilliseconds / 1000.0 * 0.1)
        : 12.0;
    final firstBeat = incoming.firstBeatSec;
    if (firstBeat.isFinite && firstBeat > maxStartSec) {
      strategy = AutomixStrategy.gradualBlend;
      downgradeReason = 'longIntro';
    } else if (firstBeat.isFinite && firstBeat > 0) {
      incomingStart = Duration(
        microseconds: (firstBeat * Duration.microsecondsPerSecond).round(),
      );
    }
  }
  final rated = strategy == AutomixStrategy.beatmatch;
  // out 1→1/ratio、in ratio→1（互为倒数）：两路瞬时 BPM 全程相等，
  // 过渡结束时下一首回到原生速度 1.0。
  final incomingRate = rated ? ratio : 1.0;
  final outgoingRateEnd = rated ? 1.0 / ratio : 1.0;

  // —— 4. 起淡点：多候选打分（P1-1）——
  // 在理想起点（曲尾 - 过渡时长）往前的拍点里，按「目标偏离 + 小节对齐 +
  // 淡出点贴合 + 边界/响度连续性」加权挑最优；没有曲线/小节数据时退化为
  // 「离理想起点最近的拍点」。
  final picked = _chooseAutomixStart(
    outgoing: outgoing,
    incoming: incoming,
    duration: duration,
    fade: fade,
    position: position,
    outgoingRateEnd: outgoingRateEnd,
    incomingRateStart: incomingRate,
  );

  return AutomixPlan(
    strategy: strategy,
    fadeDuration: fade,
    fadeStartPosition: picked.start,
    incomingRate: incomingRate,
    outgoingRateEnd: outgoingRateEnd,
    incomingStart: incomingStart,
    score: picked.score,
    candidateCount: picked.candidates,
    downgradeReason: downgradeReason,
  );
}
