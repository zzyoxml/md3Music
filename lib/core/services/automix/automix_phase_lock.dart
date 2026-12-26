/// AutoMix 过渡期相位锁：按两路真实位置误差做受限的小幅 incoming 速率修正。
///
/// 只修正 incoming 一侧（outgoing 仍按原速率包络走）：正误差表示 incoming
/// 走得太快 → 减速；负误差表示 incoming 落后 → 加速。误差输出由调用方用
/// outgoing 进度反算「期望 incoming 已消耗时长」后与真实消耗相减得到。
///
/// 修正必须克制：死区 ±20ms、相对基准速率 ±2%、单次脉冲 450ms，
/// 采样间隔 ≥300ms 且取最近 3 次误差中位数；连续 3 次修正没有让误差变小
/// 就退出（[trusted] = false），回退开环速率包络。
class AutomixPhaseLock {
  AutomixPhaseLock({
    this.sampleInterval = const Duration(milliseconds: 300),
    this.deadbandSec = 0.020,
    this.maxCorrectionRatio = 0.02,
    this.abortErrorSec = 0.4,
    this.pulseDuration = const Duration(milliseconds: 450),
    this.tailProgress = 0.9,
  });

  /// 两次有效采样之间的最小间隔。
  final Duration sampleInterval;

  /// 误差死区：|error| ≤ 此值时不修正，避免来回拉扯。
  final double deadbandSec;

  /// 相对基准速率的修正上限（±2%）。
  final double maxCorrectionRatio;

  /// 单次误差超过此值不强行追（可能是位置读数异常/严重卡顿）。
  final double abortErrorSec;

  /// 单次修正脉冲保持时长（100~600ms 区间内）。
  final Duration pulseDuration;

  /// 过渡尾部（进度 ≥ 此值）停止修正，保证收尾严格回到用户倍速。
  final double tailProgress;

  final List<double> _errors = <double>[];
  Duration? _lastSampleAt;
  Duration? _correctionUntil;
  double _correction = 0;
  bool _trusted = true;
  bool _hadCorrection = false;
  double _lastAbsError = 0;
  int _badUpdates = 0;

  /// 连续失配后退出修正；退出后 [rateAt] 恒返回基准速率。
  bool get trusted => _trusted;

  /// 最近一次纳入中位数计算的误差（秒）。
  double get lastErrorSec => _errors.isEmpty ? 0 : _errors.last;

  /// 当前生效的相对修正（-0.02..0.02）；无修正时为 0。
  double get correction => _correction;

  /// 送入一次误差采样（秒）。未到采样间隔的调用会被忽略。
  void update({required double errorSec, required Duration at}) {
    if (!_trusted || !errorSec.isFinite) return;
    final lastAt = _lastSampleAt;
    if (lastAt != null && at - lastAt < sampleInterval) return;
    _lastSampleAt = at;
    _errors.add(errorSec);
    if (_errors.length > 3) _errors.removeAt(0);
    if (_errors.length < 3) return;
    final sorted = [..._errors]..sort();
    final median = sorted[1];
    final absError = median.abs();

    // 误差可观测、但已进入死区：收敛完成，撤掉修正并复位失配计数。
    if (absError <= deadbandSec) {
      _clearCorrection();
      _hadCorrection = false;
      _badUpdates = 0;
      _lastAbsError = absError;
      return;
    }

    // 修正过一次后看误差有没有真的变小；连续 3 次没改善就退出。
    if (_hadCorrection) {
      if (absError >= _lastAbsError - 0.002) {
        _badUpdates++;
        if (_badUpdates >= 3) {
          _trusted = false;
          _clearCorrection();
          return;
        }
      } else {
        _badUpdates = 0;
      }
    }
    _lastAbsError = absError;

    if (absError > abortErrorSec) {
      // 单次大误差不强行追；持续如此也按失配累计。
      _clearCorrection();
      _hadCorrection = false;
      _badUpdates++;
      if (_badUpdates >= 3) _trusted = false;
      return;
    }

    _correction = -median.sign * maxCorrectionRatio;
    _correctionUntil = at + pulseDuration;
    _hadCorrection = true;
  }

  /// 给出叠加相位修正后的 incoming 速率。
  ///
  /// [progress] 为当前过渡进度；到达 [tailProgress] 或修正脉冲过期后
  /// 直接返回 [nominalRate]。修正结果限制在基准速率 ±2% 且整体夹在 0.90..1.10。
  double rateAt({
    required double nominalRate,
    required double progress,
    required Duration at,
  }) {
    if (!_trusted || progress >= tailProgress) return nominalRate;
    final until = _correctionUntil;
    if (until == null || at >= until || _correction == 0) return nominalRate;
    final bounded = _correction.clamp(-maxCorrectionRatio, maxCorrectionRatio);
    return (nominalRate * (1 + bounded)).clamp(0.90, 1.10).toDouble();
  }

  void reset() {
    _errors.clear();
    _lastSampleAt = null;
    _correctionUntil = null;
    _correction = 0;
    _trusted = true;
    _hadCorrection = false;
    _lastAbsError = 0;
    _badUpdates = 0;
  }

  void _clearCorrection() {
    _correction = 0;
    _correctionUntil = null;
  }
}