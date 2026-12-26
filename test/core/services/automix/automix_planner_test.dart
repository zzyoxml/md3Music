import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/automix/automix_analysis.dart';
import 'package:md3music/core/services/automix/automix_planner.dart';

AutomixAnalysis _a({
  double bpm = 120,
  double conf = 0.8,
  double first = 0.0,
  double dens = 0.5,
  double loud = -12,
  double? tailBpm,
  double? tailConf,
  double? tailFirst,
  List<double>? loudnessCurve,
  List<double>? tailLoudnessCurve,
  double? tailCurveStartSec,
  double? fadeOutStartSec,
  int? barPhase,
  int? tailBarPhase,
}) => AutomixAnalysis(
      key: 'k', bpm: bpm, confidence: conf, firstBeatSec: first,
      rhythmDensity: dens, loudnessDbfs: loud, windowMs: 25000, analyzedAtMs: 1,
      tailBpm: tailBpm, tailConfidence: tailConf, tailFirstBeatSec: tailFirst,
      loudnessCurve: loudnessCurve,
      tailLoudnessCurve: tailLoudnessCurve,
      tailCurveStartSec: tailCurveStartSec,
      fadeOutStartSec: fadeOutStartSec,
      barPhase: barPhase,
      tailBarPhase: tailBarPhase,
    );

const userFade = Duration(seconds: 8);

void main() {
  group('planAutomix 入场首拍对齐（P0-1）', () {
    test('beatmatch：incomingStart 取 incoming 首拍', () {
      final p = planAutomix(
        outgoing: _a(bpm: 120),
        incoming: _a(bpm: 120, first: 0.35),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
        incomingDuration: const Duration(seconds: 180),
      );
      expect(p.strategy, AutomixStrategy.beatmatch);
      expect(p.incomingStart, const Duration(milliseconds: 350));
    });

    test('首拍超过 min(12s, 10% 曲长) → gradualBlend 且不跳过前奏', () {
      final byLength = planAutomix(
        outgoing: _a(bpm: 120),
        incoming: _a(bpm: 120, first: 3.5),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
        incomingDuration: const Duration(seconds: 30),
      );
      // 30s 的 10% = 3s < 3.5s
      expect(byLength.strategy, AutomixStrategy.gradualBlend);
      expect(byLength.incomingStart, Duration.zero);
      expect(byLength.incomingRate, 1.0);
      expect(byLength.outgoingRateEnd, 1.0);
      expect(byLength.downgradeReason, 'longIntro');

      final byDefaultCap = planAutomix(
        outgoing: _a(bpm: 120),
        incoming: _a(bpm: 120, first: 12.5),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(byDefaultCap.strategy, AutomixStrategy.gradualBlend);
      expect(byDefaultCap.incomingStart, Duration.zero);
    });

    test('gradualBlend / fallback 恒从 0s 入场', () {
      final blend = planAutomix(
        outgoing: _a(bpm: 120),
        incoming: _a(bpm: 200, first: 0.4),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(blend.strategy, AutomixStrategy.gradualBlend);
      expect(blend.incomingStart, Duration.zero);

      final fallback = planAutomix(
        outgoing: _a(bpm: 120),
        incoming: _a(conf: 0.1, first: 0.4),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(fallback.strategy, AutomixStrategy.fallback);
      expect(fallback.incomingStart, Duration.zero);
    });

    test('迟到压缩保留 incomingStart / 分数 / 降级原因', () {
      const plan = AutomixPlan(
        strategy: AutomixStrategy.beatmatch,
        fadeDuration: Duration(seconds: 8),
        fadeStartPosition: Duration(seconds: 192),
        incomingRate: 1.02,
        outgoingRateEnd: 1 / 1.02,
        incomingStart: Duration(milliseconds: 420),
        score: 0.8,
        candidateCount: 4,
        downgradeReason: null,
      );
      final fitted = shrinkAutomixPlanToRemaining(
        plan,
        position: const Duration(seconds: 194),
        remaining: const Duration(seconds: 6),
      );
      expect(fitted, isNotNull);
      expect(fitted!.fadeStartPosition, const Duration(seconds: 194));
      expect(fitted.fadeDuration, lessThan(plan.fadeDuration));
      expect(fitted.incomingStart, const Duration(milliseconds: 420));
      expect(fitted.incomingRate, 1.02);
      expect(fitted.outgoingRateEnd, 1 / 1.02);
      expect(fitted.score, 0.8);
      expect(fitted.candidateCount, 4);

      expect(
        shrinkAutomixPlanToRemaining(
          plan,
          position: const Duration(seconds: 198),
          remaining: const Duration(seconds: 2),
        ),
        isNull,
      );
    });
  });

  group('planAutomix 回退', () {
    test('任一侧分析缺失 → fallback，时长 = 用户设置', () {
      final p = planAutomix(
        outgoing: _a(), incoming: null,
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.fallback);
      expect(p.fadeDuration, userFade);
      expect(p.fadeStartPosition, const Duration(seconds: 192));
      expect(p.incomingRate, 1.0);
    });

    test('置信度不足 → fallback', () {
      final p = planAutomix(
        outgoing: _a(conf: 0.1), incoming: _a(),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.fallback);
    });

    test('duration 未知 → fallback，且起点 = 当前位置（立即起淡，不产生未来/负起点）', () {
      final p = planAutomix(
        outgoing: _a(), incoming: _a(),
        position: const Duration(seconds: 100),
        duration: null,
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.fallback);
      expect(p.fadeStartPosition, const Duration(seconds: 100));
    });
  });

  group('planAutomix 变速倍率', () {
    test('124 → 120 BPM：倍率 = 124/120，未超 ±6% 钳位', () {
      final p = planAutomix(
        outgoing: _a(bpm: 124), incoming: _a(bpm: 120),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.incomingRate, closeTo(124 / 120, 1e-9));
      expect(p.strategy, AutomixStrategy.beatmatch);
    });

    test('120 → 127 BPM：倍率 0.945 仍在钳位区间内，保持 beatmatch', () {
      final p = planAutomix(
        outgoing: _a(bpm: 120), incoming: _a(bpm: 127),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.incomingRate, closeTo(120 / 127, 1e-9));
      expect(p.incomingRate, greaterThanOrEqualTo(kAutomixMinRate));
      expect(p.strategy, AutomixStrategy.beatmatch);
    });

    test('120 → 200 BPM：超出 ±6% → 降级 gradualBlend 且不变速（半吊子变速最难听）', () {
      final p = planAutomix(
        outgoing: _a(bpm: 120), incoming: _a(bpm: 200),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.gradualBlend);
      expect(p.incomingRate, 1.0);
    });

    test('BPM 几乎相同（差 <0.5%）不做变速', () {
      final p = planAutomix(
        outgoing: _a(bpm: 120), incoming: _a(bpm: 120.3),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.incomingRate, 1.0);
    });

    test('BPM 几乎相同仍判为 beatmatch：不变速但拍点对齐有效', () {
      // 回归：真机实测 119.8 → 120.4（差 0.5%）被误判为 gradualBlend，
      // 因为判据写成了「需要变速」而不是「在同一节拍体系内」。
      final p = planAutomix(
        outgoing: _a(bpm: 119.8), incoming: _a(bpm: 120.4),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.beatmatch);
      expect(p.incomingRate, 1.0, reason: '差 0.5% 不值得变速');
    });
  });

  group('planAutomix 自适应时长', () {
    test('高节奏密度（0.8）缩短到 0.5×', () {
      final p = planAutomix(
        outgoing: _a(dens: 0.8), incoming: _a(dens: 0.8),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.fadeDuration, const Duration(seconds: 4));
    });

    test('低节奏密度（0.2）不打折，且不越过用户设置（只缩短不延长）', () {
      final p = planAutomix(
        outgoing: _a(dens: 0.2), incoming: _a(dens: 0.2),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.fadeDuration, userFade);
    });

    test('绝不延长用户设置：无论密度多低，淡化都不超过 userFade', () {
      // 回归：曾把低密度延长到 1.15×，导致起淡点被 decideCrossfadePhase 卡住，
      // 斜坡在曲尾被截断（音量停在半路突然切歌）。
      for (final dens in [0.0, 0.1, 0.2, 0.34]) {
        final p = planAutomix(
          outgoing: _a(dens: dens), incoming: _a(dens: dens),
          position: const Duration(seconds: 100),
          duration: const Duration(seconds: 200),
          userFade: userFade,
        );
        expect(
          p.fadeDuration,
          lessThanOrEqualTo(userFade),
          reason: 'density=$dens',
        );
      }
    });

    test('时长钳在 [2s, 12s] 且不超过曲长的 1/3', () {
      final short = planAutomix(
        outgoing: _a(dens: 0.2), incoming: _a(),
        position: const Duration(seconds: 5),
        duration: const Duration(seconds: 30),
        userFade: const Duration(seconds: 12),
      );
      expect(short.fadeDuration, lessThanOrEqualTo(const Duration(seconds: 10)));
    });
  });

  group('planAutomix 拍点吸附', () {
    test('起淡点吸附到最近的拍点，偏移不超过半拍', () {
      final p = planAutomix(
        outgoing: _a(bpm: 120, first: 0.0), incoming: _a(),
        position: const Duration(seconds: 180),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      // 理想起点 192s；120BPM 拍长 0.5s，192 本身就在拍点上
      expect(p.fadeStartPosition, const Duration(seconds: 192));
    });

    test('吸附后的起点不会早于当前位置（否则立刻起淡）', () {
      final p = planAutomix(
        outgoing: _a(bpm: 120, first: 0.25), incoming: _a(),
        position: const Duration(seconds: 191),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.fadeStartPosition, greaterThanOrEqualTo(const Duration(seconds: 191)));
    });

    test('吸附失败（拍点全在将来/过去）时退回理想起点', () {
      final p = planAutomix(
        outgoing: _a(bpm: 120, first: 0.3), incoming: _a(),
        position: const Duration(seconds: 191),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(
        p.fadeStartPosition.inMicroseconds,
        inInclusiveRange(
          const Duration(seconds: 191).inMicroseconds,
          const Duration(seconds: 194).inMicroseconds,
        ),
      );
    });
  });

  group('planAutomix 双路速率包络（P0-2）', () {
    test('124 → 120：out 1→120/124、in 124/120→1（互为倒数）', () {
      final p = planAutomix(
        outgoing: _a(bpm: 124), incoming: _a(bpm: 120),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.beatmatch);
      expect(p.incomingRate, closeTo(124 / 120, 1e-9));
      expect(p.outgoingRateEnd, closeTo(120 / 124, 1e-9));
      expect(p.hasRateEnvelope, isTrue);
    });

    test('过渡全程两路瞬时 BPM 严格相等，终点 in 回到原生速度', () {
      const outBpm = 124.0;
      const inBpm = 120.0;
      final p = planAutomix(
        outgoing: _a(bpm: outBpm), incoming: _a(bpm: inBpm),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      for (var i = 0; i <= 20; i++) {
        final x = i / 20;
        final outNow = outBpm *
            automixRateAt(x, startRate: 1.0, endRate: p.outgoingRateEnd);
        final inNow = inBpm *
            automixRateAt(x, startRate: p.incomingRate, endRate: 1.0);
        expect(outNow, closeTo(inNow, 1e-9), reason: 'p=$x');
      }
      expect(
        automixRateAt(1.0, startRate: p.incomingRate, endRate: 1.0),
        closeTo(1.0, 1e-9),
      );
    });

    test('倍频折叠：120 → 60 BPM 仍算同一节拍体系（不变速）', () {
      final p = planAutomix(
        outgoing: _a(bpm: 120), incoming: _a(bpm: 60),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.beatmatch);
      expect(p.incomingRate, closeTo(1.0, 1e-9));
      expect(p.outgoingRateEnd, closeTo(1.0, 1e-9));
      expect(p.hasRateEnvelope, isFalse);
    });

    test('foldBpmTo 取最近倍频', () {
      expect(foldBpmTo(60, 120), closeTo(120, 1e-9));
      expect(foldBpmTo(240, 120), closeTo(120, 1e-9));
      expect(foldBpmTo(124, 120), closeTo(124, 1e-9));
    });

    test('gradualBlend 时两路都是 1.0', () {
      final p = planAutomix(
        outgoing: _a(bpm: 120), incoming: _a(bpm: 200),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.gradualBlend);
      expect(p.incomingRate, 1.0);
      expect(p.outgoingRateEnd, 1.0);
    });
  });

  group('planAutomix 尾部节拍优先（P0-1）', () {
    test('outgoing 用曲尾 BPM / 首拍：曲首 100、曲尾 128 对 128 判 beatmatch', () {
      final p = planAutomix(
        outgoing: _a(
          bpm: 100,
          tailBpm: 128,
          tailConf: 0.8,
          // 曲尾 25s 窗口首个 onset 的整曲绝对秒
          tailFirst: 190.0,
        ),
        incoming: _a(bpm: 128),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.beatmatch);
      expect(p.incomingRate, closeTo(1.0, 1e-9));
      // 吸附用尾部网格（190 + k*60/128）：192s 最近拍点 = 191.875s
      expect(
        p.fadeStartPosition.inMilliseconds,
        closeTo(191875, 2),
      );
    });

    test('曲首不可用但尾部可用：仍能对拍，不直接 fallback', () {
      final p = planAutomix(
        outgoing: _a(
          bpm: 100, conf: 0.1,
          tailBpm: 120, tailConf: 0.8, tailFirst: 180.0,
        ),
        incoming: _a(bpm: 120),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.beatmatch);
    });

    test('尾部可用不代表穿透 fallback 判据：incoming 不可用仍 fallback', () {
      final p = planAutomix(
        outgoing: _a(tailBpm: 120, tailConf: 0.8, tailFirst: 180.0),
        incoming: _a(conf: 0.1),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(p.strategy, AutomixStrategy.fallback);
    });
  });

  group('速率包络纯函数', () {
    test('content 是 rate 的积分：start=end=1 时等于 duration*p', () {
      for (final x in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        expect(
          automixContent(8.0, x, startRate: 1.0, endRate: 1.0),
          closeTo(8.0 * x, 1e-9),
        );
      }
      // 数值积分校验（避免解析式写错）：∫0^1 rate(p) dp = content(1)/duration
      const start = 1.0;
      const end = 0.968;
      const n = 2000;
      var sum = 0.0;
      for (var i = 0; i < n; i++) {
        final p = (i + 0.5) / n;
        sum += automixRateAt(p, startRate: start, endRate: end) / n;
      }
      expect(
        automixContent(1.0, 1.0, startRate: start, endRate: end),
        closeTo(sum, 1e-4),
      );
    });

    test('progressFromElapsed 与 content 互逆（含变速），端点正确', () {
      const start = 1.033;
      const end = 1.0;
      for (final target in [0.0, 0.1, 0.33, 0.5, 0.8, 1.0]) {
        final elapsed = automixContent(8.0, target, startRate: start, endRate: end);
        final got = automixProgressFromElapsed(
          elapsedSec: elapsed,
          durationSec: 8.0,
          startRate: start,
          endRate: end,
        );
        expect(got, closeTo(target, 2e-3), reason: 'target=$target');
      }
      expect(
        automixProgressFromElapsed(
          elapsedSec: -1, durationSec: 8, startRate: start, endRate: end,
        ),
        0.0,
      );
      expect(
        automixProgressFromElapsed(
          elapsedSec: 999, durationSec: 8, startRate: start, endRate: end,
        ),
        1.0,
      );
    });

    test('automixSmooth / automixRateAt 端点与中点', () {
      expect(automixSmooth(-1), 0.0);
      expect(automixSmooth(0), 0.0);
      expect(automixSmooth(0.5), 0.5);
      expect(automixSmooth(1), 1.0);
      expect(automixSmooth(2), 1.0);
      expect(
        automixRateAt(0, startRate: 1.0, endRate: 0.9),
        closeTo(1.0, 1e-9),
      );
      expect(
        automixRateAt(1, startRate: 1.0, endRate: 0.9),
        closeTo(0.9, 1e-9),
      );
      expect(
        automixRateAt(0.5, startRate: 1.0, endRate: 0.9),
        closeTo(0.95, 1e-9),
      );
    });
  });

  group('迟到压缩 fitAutomixFadeToRemaining（P0-4）', () {
    test('剩余时间充足：保持计划时长', () {
      final got = fitAutomixFadeToRemaining(
        remaining: const Duration(seconds: 10),
        plannedFade: const Duration(seconds: 8),
        outgoingRateEnd: 1.0,
      );
      expect(got, const Duration(seconds: 8));
    });

    test('剩余时间紧张：压缩到 content 消耗不超过 remaining - margin', () {
      final got = fitAutomixFadeToRemaining(
        remaining: const Duration(seconds: 4),
        plannedFade: const Duration(seconds: 8),
        outgoingRateEnd: 1.0,
      );
      expect(got, isNotNull);
      // usable = 3.75s，rate 1.0 时 content = duration → 3.75s
      expect(got!.inMilliseconds, closeTo(3750, 2));
      final consumed = automixContent(
        got.inMicroseconds / 1e6, 1.0,
        startRate: 1.0, endRate: 1.0,
      );
      expect(consumed, lessThanOrEqualTo(3.75 + 1e-6));
    });

    test('outgoing 有变速时按 content 系数折减', () {
      const outEnd = 0.96; // k = (1+0.96)/2 = 0.98
      final got = fitAutomixFadeToRemaining(
        remaining: const Duration(seconds: 4),
        plannedFade: const Duration(seconds: 8),
        outgoingRateEnd: outEnd,
      );
      expect(got, isNotNull);
      expect(got!.inMilliseconds, closeTo((3750 / 0.98).round(), 2));
      final consumed = automixContent(
        got.inMicroseconds / 1e6, 1.0,
        startRate: 1.0, endRate: outEnd,
      );
      expect(consumed, lessThanOrEqualTo(3.75 + 1e-6));
    });

    test('剩余不足 3s：返回 null（放弃 AutoMix 参数）', () {
      expect(
        fitAutomixFadeToRemaining(
          remaining: const Duration(seconds: 2),
          plannedFade: const Duration(seconds: 8),
          outgoingRateEnd: 1.0,
        ),
        isNull,
      );
      expect(
        fitAutomixFadeToRemaining(
          remaining: Duration.zero,
          plannedFade: const Duration(seconds: 8),
          outgoingRateEnd: 1.0,
        ),
        isNull,
      );
    });
  });

  group('三频段 EQ 包络（P1-2）', () {
    test('端点：out 起始平坦；in 起始低频预压 -12dB、收尾全回 0', () {
      final out0 = automixOutgoingEqAt(0);
      expect(out0.low, closeTo(0, 1e-9));
      expect(out0.mid, closeTo(0, 1e-9));
      expect(out0.high, closeTo(0, 1e-9));

      final in0 = automixIncomingEqAt(0);
      expect(in0.low, closeTo(-12, 1e-9));
      expect(in0.mid, closeTo(-2.5, 1e-9));
      expect(in0.high, closeTo(-1.0, 1e-9));

      final out1 = automixOutgoingEqAt(1);
      expect(out1.low, closeTo(-12, 1e-9));
      expect(out1.mid, closeTo(-3.5, 1e-9));
      expect(out1.high, closeTo(-1.5, 1e-9));

      final in1 = automixIncomingEqAt(1);
      expect(in1.low, closeTo(0, 1e-9));
      expect(in1.mid, closeTo(0, 1e-9));
      expect(in1.high, closeTo(0, 1e-9));
    });

    test('低频交接互补：out.low + in.low 恒为 -12dB；全程只衰减不放大', () {
      for (var i = 0; i <= 20; i++) {
        final p = i / 20.0;
        final o = automixOutgoingEqAt(p);
        final inEq = automixIncomingEqAt(p);
        expect(o.low + inEq.low, closeTo(-12, 1e-9), reason: 'p=$p');
        for (final v in [o.low, o.mid, o.high, inEq.low, inEq.mid, inEq.high]) {
          expect(v, lessThanOrEqualTo(1e-9), reason: 'p=$p 不应出现正增益');
        }
      }
    });
  });

  group('多候选打分规划（P1-1）', () {
    test('小节相位对齐：宁愿早 1 拍也要落在小节线（tailBarPhase）', () {
      // 120BPM / 首拍 0.1s → 拍点 …191.1(k=382, 相位2)、191.6(k=383, 相位3)
      // 理想 192s：无小节信息时选最近的 191.6；tailBarPhase=2 时选 191.1。
      final withoutBar = planAutomix(
        outgoing: _a(
          bpm: 120, first: 0.1,
          tailBpm: 120, tailConf: 0.8, tailFirst: 0.1, tailBarPhase: null,
        ),
        incoming: _a(),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(
        withoutBar.fadeStartPosition.inMilliseconds,
        closeTo(191600, 2),
      );

      final withBar = planAutomix(
        outgoing: _a(
          bpm: 120, first: 0.1,
          tailBpm: 120, tailConf: 0.8, tailFirst: 0.1, tailBarPhase: 2,
        ),
        incoming: _a(),
        position: const Duration(seconds: 100),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(withBar.fadeStartPosition.inMilliseconds, closeTo(191100, 2));
      expect(withBar.candidateCount, greaterThan(1));
      expect(withBar.score, greaterThan(0));
    });

    test('能量曲线连续性：有曲线时改选更连续的拍点，无曲线时选最近拍点', () {
      // 时长 200.25s、fade 8s → ideal=192.25；候选 192.0（最近）与 191.5
      // 曲尾曲线 180..199.5：整数秒 -60dB / 半秒 -20dB；曲首曲线恒 -20dB。
      // 191.5 的 7 个采样点全落在 -20dB（与 incoming 同电平），
      // 192.0 全落在 -60dB（电平失配 + 能量连续性差）→ 打分选 191.5。
      final tailCurve = <double>[
        for (var i = 0; i < 40; i++) i.isEven ? -60.0 : -20.0,
      ];
      final duration = const Duration(milliseconds: 200250);
      final noCurves = planAutomix(
        outgoing: _a(),
        incoming: _a(),
        position: const Duration(seconds: 100),
        duration: duration,
        userFade: userFade,
      );
      expect(noCurves.fadeStartPosition.inMilliseconds, closeTo(192000, 2));

      final withCurves = planAutomix(
        outgoing: _a(
          tailBpm: 120, tailConf: 0.8, tailFirst: 0.0,
          tailLoudnessCurve: tailCurve,
          tailCurveStartSec: 180.0,
        ),
        incoming: _a(loudnessCurve: List<double>.filled(40, -20.0)),
        position: const Duration(seconds: 100),
        duration: duration,
        userFade: userFade,
      );
      expect(withCurves.fadeStartPosition.inMilliseconds, closeTo(191500, 2));
      expect(withCurves.score, greaterThan(0));
      expect(withCurves.candidateCount, greaterThan(1));
    });

    test('所有候选都晚于当前位置 / 超出媒体预算时退回理想起点', () {
      // position 已到 192s（ideal=192）：候选被过滤掉（>= position 且 <= ideal 的
      // 拍点 192 仍可用 → 选 192）；position 到 192.4 后无候选 → 退回 ideal。
      final late = planAutomix(
        outgoing: _a(),
        incoming: _a(),
        position: const Duration(milliseconds: 192400),
        duration: const Duration(seconds: 200),
        userFade: userFade,
      );
      expect(late.fadeStartPosition, const Duration(seconds: 192));
      expect(late.candidateCount, 0);
    });
  });
}
