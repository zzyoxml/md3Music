import 'dart:math' as math;

/// 能量差分（onset）包络的窗口/跳距按**时间**而非固定样本数计算，
/// 使 44.1k / 48k 等不同采样率下的帧率一致（≈43.5 fps，与 infplayer 的
/// 48k/1024 ≈ 46.9fps 同量级）。
const double kOnsetWindowMs = 46.0;
const double kOnsetHopMs = 23.0;

/// onset 包络的帧率（帧/秒）。拍点/BPM 换算都基于它。
double envFrameRate({required int sampleRate}) {
  final hop = (sampleRate * kOnsetHopMs / 1000).round();
  return sampleRate / (hop <= 0 ? 1 : hop);
}

/// 半波整流的能量差分 onset 包络。
///
/// 1. 逐帧（win=[kOnsetWindowMs]）算 RMS 能量；
/// 2. 与前一帧取正向差分（只保留"变响"的部分，即起音）；
/// 3. 一阶 EMA([smoothing]) 平滑，压掉单帧抖动。
///
/// 返回长度 = (pcm.length - win) ~/ hop + 1；样本不足一帧时返回空列表。
List<double> onsetEnvelope(
  List<int> pcm, {
  required int sampleRate,
  double smoothing = 0.8,
}) {
  final win = (sampleRate * kOnsetWindowMs / 1000).round();
  final hop = (sampleRate * kOnsetHopMs / 1000).round();
  if (win <= 0 || hop <= 0 || pcm.length < win) return const <double>[];
  final frames = <double>[];
  var prev = 0.0;
  for (var i = 0; i + win <= pcm.length; i += hop) {
    var sum = 0.0;
    for (var k = 0; k < win; k++) {
      final v = pcm[i + k] / 32768.0;
      sum += v * v;
    }
    final energy = sum / win;
    frames.add(energy > prev ? energy - prev : 0.0);
    prev = energy;
  }
  // 从第 0 帧开始平滑：第 0 帧的差分基准是 prev=0，若跳过它，它会保留未平滑的
  // 原始尖峰（约为后续帧的 1/(1-smoothing) 倍），污染后续按峰值相对阈值的判定。
  var smoothed = 0.0;
  for (var i = 0; i < frames.length; i++) {
    smoothed = smoothed * smoothing + frames[i] * (1 - smoothing);
    frames[i] = smoothed;
  }
  return frames;
}

/// BPM 搜索下限/上限（拍点 lag 区间由它换算）。
const double kMinBpm = 60.0;
const double kMaxBpm = 180.0;

/// 倍频（sub-harmonic）抑制阈值，见 [detectBpm] 中 lag 的选择规则。
const double kSubHarmonicRatio = 0.90;

/// 八度归一的目标区间：低于 70 倍增、高于 180 倍降，
/// 修掉自相关落在倍频/半频上的常见错误（infplayer 只在 60–180 内搜，
/// 仍会有 60 与 120 这类歧义，这里补一道折叠）。
double normalizeBpm(double bpm) {
  if (!bpm.isFinite || bpm <= 0) return 0;
  var v = bpm;
  while (v < 70) {
    v *= 2;
  }
  while (v > 180) {
    v /= 2;
  }
  return v;
}

/// 归一化自相关测 BPM。
///
/// 在 [kMinBpm, kMaxBpm] 对应的 lag 区间内取归一化自相关最大值，
/// 再对峰值做抛物线插值提升分辨率（43fps 下 ±1 帧 ≈ ±5% BPM，
/// 不插值的话 beat-match 的变速量会被这个误差吃掉）。
///
/// [confidence] 即归一化自相关的峰值（0..1），低于
/// [AutomixAnalysis.kUncertainMinConfidence] 视为没测出稳定节拍。
({double bpm, double confidence}) detectBpm(
  List<double> env, {
  required double frameRate,
}) {
  if (env.length < 8 || frameRate <= 0) return (bpm: 0, confidence: 0);
  final minLag = (frameRate * 60.0 / kMaxBpm).floor();
  final maxLag = (frameRate * 60.0 / kMinBpm).ceil();
  final lo = minLag < 1 ? 1 : minLag;
  final hi = maxLag < env.length ? maxLag : env.length - 1;
  if (hi < lo) return (bpm: 0, confidence: 0);

  final scores = List<double>.filled(hi + 2, 0.0);
  var bestLag = lo;
  var bestScore = -1.0;
  for (var lag = lo; lag <= hi; lag++) {
    var dot = 0.0;
    var aa = 0.0;
    var bb = 0.0;
    for (var i = lag; i < env.length; i++) {
      final x = env[i];
      final y = env[i - lag];
      dot += x * y;
      aa += x * x;
      bb += y * y;
    }
    final denom = math.sqrt(aa * bb);
    final score = denom <= 0 ? 0.0 : dot / denom;
    scores[lag] = score;
    if (score > bestScore) {
      bestScore = score;
      bestLag = lag;
    }
  }
  if (!bestScore.isFinite || bestScore <= 0) {
    return (bpm: 0, confidence: 0);
  }

  // 自相关对"周期的整数倍"同样给出高值，而短 lag 端每差一帧对应的 BPM 跨度
  // 更大（43fps 下 lag≈17 时 ±1 帧 ≈ ±9 BPM），真值峰常常比它的 2 倍 lag
  // 峰低一点而被漏掉（实测 150BPM 会判成 74.8）。因此在所有达到全局峰值
  // [kSubHarmonicRatio] 的局部极大值里取**最小**的 lag。
  var pickLag = bestLag;
  var pickScore = bestScore;
  final threshold = bestScore * kSubHarmonicRatio;
  for (var lag = lo; lag <= hi; lag++) {
    final s = scores[lag];
    if (s < threshold) continue;
    if (lag > lo && scores[lag - 1] > s) continue;
    if (lag < hi && scores[lag + 1] > s) continue;
    pickLag = lag;
    pickScore = s;
    break;
  }

  // 抛物线插值：邻近三点拟合峰值的小数偏移
  var lagF = pickLag.toDouble();
  if (pickLag > lo && pickLag < hi) {
    final y0 = scores[pickLag - 1];
    final y1 = scores[pickLag];
    final y2 = scores[pickLag + 1];
    final denom = y0 - 2 * y1 + y2;
    if (denom.abs() > 1e-12) {
      final delta = 0.5 * (y0 - y2) / denom;
      if (delta.isFinite && delta.abs() <= 1.0) lagF = pickLag + delta;
    }
  }
  return (bpm: normalizeBpm(60.0 * frameRate / lagF), confidence: pickScore);
}

/// 首拍（第一个显著 onset）的秒偏移。
///
/// 取包络中第一个"局部极大且超过峰值 [thresholdRatio]"的帧。第 0 帧要单独
/// 参与判定：click track 的首拍就落在第 0 帧，它只有右邻居，若从 i=1 起扫会漏掉
/// 整轨首拍而误报成第二拍（120BPM @48k 实测会返回 0.48s）。
double firstOnsetSec(
  List<double> env,
  double frameRate, {
  double thresholdRatio = 0.3,
}) {
  if (env.length < 2 || frameRate <= 0) return 0;
  var maxV = 0.0;
  for (final v in env) {
    if (v > maxV) maxV = v;
  }
  if (maxV <= 0) return 0;
  final thr = maxV * thresholdRatio;
  if (env[0] >= env[1] && env[0] > thr) return 0;
  for (var i = 1; i < env.length - 1; i++) {
    if (env[i] > env[i - 1] && env[i] >= env[i + 1] && env[i] > thr) {
      return i / frameRate;
    }
  }
  return 0;
}

/// 拍点网格（秒）：从 [firstBeatSec] 起按 60/bpm 外推到 [untilSec]。
///
/// 曲速恒定时成立；曲速变化的曲子拍点会漂，规划层对这种情况走回退（见 Task 9）。
List<double> buildBeatGrid({
  required double firstBeatSec,
  required double bpm,
  required double untilSec,
  int maxPoints = 4096,
}) {
  if (!bpm.isFinite || bpm <= 0) return const <double>[];
  final step = 60.0 / bpm;
  if (!step.isFinite || step <= 0) return const <double>[];
  final grid = <double>[];
  var t = firstBeatSec < 0 ? 0.0 : firstBeatSec;
  while (t <= untilSec && grid.length < maxPoints) {
    grid.add(t);
    t += step;
  }
  return grid;
}

/// 节奏复杂度：8 onsets/秒 记满 1.0（mlaass/automix 的 complexity 简化版）。
double rhythmDensity(int onsetCount, double seconds) {
  if (seconds <= 0) return 0;
  return (onsetCount / seconds / 8.0).clamp(0.0, 1.0);
}

/// 窗口内 RMS 的 [percentile] 分位换算 dBFS（infplayer loudness.js 的简化版：
/// 取分位而非最大值，避免被单个瞬态峰值拉低整轨增益）。
///
/// 归一化除数取 32768.0（不是 32767）：Int16 的负半轴到 -32768，用 32768 才是
/// 满幅正弦 RMS=1/√2 → -3.01 dBFS 的理论值。
double loudnessDbfs(
  List<int> pcm, {
  double percentile = 0.9,
  int step = 2048,
}) {
  if (pcm.isEmpty || step <= 0) return -120;
  final vals = <double>[];
  for (var i = 0; i + step <= pcm.length; i += step) {
    var s = 0.0;
    for (var k = 0; k < step; k++) {
      final v = pcm[i + k] / 32768.0;
      s += v * v;
    }
    vals.add(math.sqrt(s / step));
  }
  if (vals.isEmpty) {
    // 不足一窗：按整段算
    var s = 0.0;
    for (final v in pcm) {
      final x = v / 32768.0;
      s += x * x;
    }
    return _toDb(math.sqrt(s / pcm.length));
  }
  vals.sort();
  final idx = (vals.length * percentile).floor().clamp(0, vals.length - 1);
  return _toDb(vals[idx]);
}

double _toDb(double rms) {
  if (rms <= 0) return -120;
  return (20 * math.log(rms) / math.log(10)).clamp(-120.0, 0.0);
}

/// 窗口内**采样峰值**（dBFS，≤0）。
///
/// 与 [loudnessDbfs] 配对使用：响度决定「想给多少增益」，峰值决定「最多能给多少」。
/// 没有峰值就只能保守地不放大（否则安静歌抬起来会削波），所以音量均衡的正增益
/// 完全依赖这一项。
///
/// 口径：逐样本绝对值最大，**不是** true peak（未做插值上采样）。跨采样峰值可能
/// 比采样峰值高 0.5~1.5dB，因此调用方还要留 `peakCeilingDb`（-0.5dB）的余量。
double peakDbfsOf(List<int> pcm) {
  if (pcm.isEmpty) return -120;
  var peak = 0;
  for (final v in pcm) {
    final a = v.abs();
    if (a > peak) peak = a;
  }
  if (peak <= 0) return -120;
  return _toDb(peak / 32768.0);
}

/// 能量曲线步长（秒）——与 AM++ 云端 loudnessCurve 的 0.5s 网格一致。
const double kAutomixCurveStepSec = 0.5;

/// 把 PCM 切成 [stepSec] 一段的短时 RMS 曲线（dBFS，≤0）。
///
/// 不是整段单值：规划器用它比较两首在过渡 7 个采样点的能量连续性。
/// 曲线数值保留 2 位小数以控制缓存 JSON 体积。
List<double> loudnessCurve(
  List<int> pcm, {
  required int sampleRate,
  double stepSec = kAutomixCurveStepSec,
}) {
  final step = (sampleRate * stepSec).round();
  if (pcm.isEmpty || step <= 0) return const <double>[];
  final values = <double>[];
  for (var i = 0; i + step <= pcm.length; i += step) {
    var sum = 0.0;
    for (var k = 0; k < step; k++) {
      final v = pcm[i + k] / 32768.0;
      sum += v * v;
    }
    final db = _toDb(math.sqrt(sum / step));
    values.add(double.parse(db.toStringAsFixed(2)));
  }
  return values;
}

/// 从能量曲线估计「淡出开始时间」（整曲绝对秒）；判断不出返回 null。
///
/// 口径：以曲线的 p90 为峰值参考；末尾两格平均比峰值低至少 [dropDb] 才算
/// 有淡出，再从末尾往前找到最后一个仍高于阈值的位置，其后一格即淡出起点。
double? fadeOutStartSec(
  List<double> curve, {
  required double startSec,
  double stepSec = kAutomixCurveStepSec,
  double dropDb = 4.0,
}) {
  if (curve.length < 6) return null;
  final sorted = [...curve]..sort();
  final peak = sorted[((sorted.length - 1) * 0.9).round()];
  final tailLevel = (curve[curve.length - 1] + curve[curve.length - 2]) / 2;
  if (tailLevel > peak - dropDb) return null;
  final threshold = peak - dropDb;
  var i = curve.length - 1;
  while (i >= 0 && curve[i] < threshold) {
    i--;
  }
  if (i < 0) return null;
  final next = i + 1;
  // 只有末尾一格处于低位不算淡出（可能只是最后一拍收尾）
  if (next >= curve.length - 1) return null;
  return startSec + next * stepSec;
}

/// 估计 4/4 拍的小节相位（downbeat 落在 beat 网格的哪个相位，0..3）。
///
/// 做法：对拍点时刻采样 onset 包络的重音强度，按 `k % 4` 分组求均值，
/// 取均值最大的相位；最强相位不比次强高出 15% 时认为没有可辨的小节重音，
/// 返回 null（规划器就不做小节对齐加权）。只是本地近似，不是可靠乐理分析。
int? estimateBarPhase(
  List<double> env, {
  required double frameRate,
  required double firstBeatSec,
  required double bpm,
}) {
  if (env.isEmpty || frameRate <= 0 || !bpm.isFinite || bpm <= 0) return null;
  final periodFrames = frameRate * 60.0 / bpm;
  if (!periodFrames.isFinite || periodFrames < 2) return null;
  final firstFrame = firstBeatSec * frameRate;
  if (firstFrame >= env.length) return null;
  final sums = List<double>.filled(4, 0.0);
  final counts = List<int>.filled(4, 0);
  var k = 0;
  while (k < 64) {
    final frame = (firstFrame + k * periodFrames).round();
    if (frame < 0 || frame >= env.length) break;
    var v = env[frame];
    if (frame > 0 && env[frame - 1] > v) v = env[frame - 1];
    if (frame + 1 < env.length && env[frame + 1] > v) v = env[frame + 1];
    sums[k % 4] += v;
    counts[k % 4] += 1;
    k++;
  }
  if (k < 8) return null;
  final means = [
    for (var i = 0; i < 4; i++) counts[i] == 0 ? 0.0 : sums[i] / counts[i],
  ];
  var best = 0;
  for (var i = 1; i < 4; i++) {
    if (means[i] > means[best]) best = i;
  }
  final bestV = means[best];
  if (bestV <= 0) return null;
  var second = 0.0;
  for (var i = 0; i < 4; i++) {
    if (i != best && means[i] > second) second = means[i];
  }
  if (bestV < second * 1.15) return null;
  return best;
}
