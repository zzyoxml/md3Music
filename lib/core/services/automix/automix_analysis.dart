/// 分析管线版本。v2 = 增加曲尾窗口分析（[tailBpm] 等字段）；
/// v3 = 增加能量曲线 / 淡出点 / 小节相位（P1 打分规划用）；
/// v4 = 增加不确定节拍的邻近窗口二次确认（[headConfirmed] / [tailConfirmed]）。
/// 缓存条目版本低于此值时由 [AutomixAnalyzer] 惰性重算一次。
const int kAutomixAnalysisVersion = 4;

/// AutoMix 的单曲分析结果（来自曲首 [windowMs] 的解码窗口）。
///
/// BPM 是整曲属性，只分析曲首即可；拍点网格由 [firstBeatSec] + 60/bpm 外推，
/// 与 infplayer `bpm.js` 的做法一致（曲速恒定时成立）。
///
/// 曲首不等于曲尾：过渡发生在曲尾，v2 额外解一段曲尾窗口（[tailBpm] /
/// [tailConfidence] / [tailFirstBeatSec]），规划时 outgoing 优先用尾部节拍，
/// 尾部没有稳定节拍（或旧缓存）才回退到曲首字段。
///
/// 这个结果同时是**音量均衡的数据源**（AutoMix 关闭时也照读缓存）：
/// [loudnessDbfs] 决定想给多少增益，[peakDbfs] 决定最多能给多少。
class AutomixAnalysis {
  const AutomixAnalysis({
    required this.key,
    required this.bpm,
    required this.confidence,
    required this.firstBeatSec,
    required this.rhythmDensity,
    required this.loudnessDbfs,
    required this.windowMs,
    required this.analyzedAtMs,
    this.peakDbfs,
    this.tailBpm,
    this.tailConfidence,
    this.tailFirstBeatSec,
    this.tailChecked = false,
    this.headConfirmed = false,
    this.tailConfirmed = false,
    this.loudnessCurve,
    this.tailLoudnessCurve,
    this.tailCurveStartSec,
    this.fadeOutStartSec,
    this.barPhase,
    this.tailBarPhase,
    this.analysisVersion = kAutomixAnalysisVersion,
  });

  /// 缓存键：`songId|urlHash`（见 automix_analyzer.dart 的 buildAutomixKey）。
  final String key;
  final double bpm;
  final double confidence;

  /// 曲首第一个 onset 的秒偏移，拍点网格的起点。
  final double firstBeatSec;

  /// 节奏复杂度 0..1（8 onsets/s 记满），用于自适应淡化时长。
  final double rhythmDensity;

  /// 窗口内 RMS 90 分位换算的 dBFS。
  ///
  /// **注意口径**：这是未加权 RMS 的分位值，**不是** BS.1770 的 LUFS。
  /// 音量均衡沿用它是因为链路里没有更好的测量源；两者通常差 1~3dB，
  /// 且曲首窗口不代表整曲，不要当成严格的 LUFS。
  final double loudnessDbfs;

  /// 窗口内**采样峰值**（dBFS，≤0）。null = 旧缓存没有这个字段。
  ///
  /// 只有拿到它才允许 >0dB 的正增益（音量均衡用它做削波钳位）。
  final double? peakDbfs;

  /// 曲尾窗口的局部节拍（outgoing 用）：BPM、置信度、窗口内第一个
  /// onset 的**整曲绝对秒**。null = 尾部没测出稳定节拍（或旧缓存）→ 回退曲首。
  final double? tailBpm;
  final double? tailConfidence;
  final double? tailFirstBeatSec;

  /// 是否已做过曲尾窗口分析（曲长太短跳过也算已检查）。false = 当时没拿到
  /// 曲长（例如只开音量均衡时）→ 开启 AutoMix 后会重算一次补齐。
  final bool tailChecked;

  /// 曲首/曲尾网格是否可信：高置信度直接算确认，或经邻近窗口二次确认。
  final bool headConfirmed;
  final bool tailConfirmed;

  /// 曲首窗口的短时能量曲线（dBFS，0.5s 步长，从 0s 起）。
  final List<double>? loudnessCurve;

  /// 曲尾窗口的能量曲线（dBFS，0.5s 步长，绝对起点见 [tailCurveStartSec]）。
  final List<double>? tailLoudnessCurve;
  final double? tailCurveStartSec;

  /// 曲尾窗口估计的淡出开始时间（整曲绝对秒）；null = 没测出明显淡出。
  final double? fadeOutStartSec;

  /// 4/4 小节相位（0..3，相对于 [firstBeatSec] 网格）；null = 没有可辨重音。
  final int? barPhase;

  /// 曲尾窗口的小节相位（相对于 [tailFirstBeatSec] 网格）。
  final int? tailBarPhase;

  /// 分析管线版本；旧缓存缺 `v` 键按 1 处理，会触发一次惰性重算。
  final int analysisVersion;

  final int windowMs;
  final int analyzedAtMs;

  /// 高置信度：无需二次确认，直接可用于对拍。
  static const double kReliableConfidence = 0.55;

  /// 不确定节拍区间的下限：低于此值直接判为不可用；介于
  /// [kUncertainMinConfidence] 与 [kReliableConfidence] 之间必须有二次确认。
  static const double kUncertainMinConfidence = 0.25;

  bool get usable =>
      bpm > 0 &&
      bpm.isFinite &&
      firstBeatSec.isFinite &&
      (confidence >= kReliableConfidence ||
          (confidence >= kUncertainMinConfidence && headConfirmed));

  /// 曲尾字段是否可用（有稳定的尾部 BPM / 置信度 / 首拍）。
  bool get tailUsable =>
      tailBpm != null &&
      tailBpm! > 0 &&
      tailBpm!.isFinite &&
      tailConfidence != null &&
      tailFirstBeatSec != null &&
      tailFirstBeatSec!.isFinite &&
      (tailConfidence! >= kReliableConfidence ||
          (tailConfidence! >= kUncertainMinConfidence && tailConfirmed));

  /// 过渡点（曲尾）应使用的节拍：尾部可用用尾部，否则回退曲首。
  double get endingBpm => tailUsable ? tailBpm! : bpm;
  double get endingFirstBeatSec =>
      tailUsable ? tailFirstBeatSec! : firstBeatSec;

  /// outgoing 是否有可用的节拍信息（尾部或曲首任一可用即可）。
  bool get endingUsable => tailUsable || usable;

  AutomixAnalysis copyWith({
    double? bpm,
    double? confidence,
    double? peakDbfs,
    bool? headConfirmed,
    bool? tailConfirmed,
  }) =>
      AutomixAnalysis(
        key: key,
        bpm: bpm ?? this.bpm,
        confidence: confidence ?? this.confidence,
        firstBeatSec: firstBeatSec,
        rhythmDensity: rhythmDensity,
        loudnessDbfs: loudnessDbfs,
        windowMs: windowMs,
        analyzedAtMs: analyzedAtMs,
        peakDbfs: peakDbfs ?? this.peakDbfs,
        tailBpm: tailBpm,
        tailConfidence: tailConfidence,
        tailFirstBeatSec: tailFirstBeatSec,
        tailChecked: tailChecked,
        headConfirmed: headConfirmed ?? this.headConfirmed,
        tailConfirmed: tailConfirmed ?? this.tailConfirmed,
        loudnessCurve: loudnessCurve,
        tailLoudnessCurve: tailLoudnessCurve,
        tailCurveStartSec: tailCurveStartSec,
        fadeOutStartSec: fadeOutStartSec,
        barPhase: barPhase,
        tailBarPhase: tailBarPhase,
        analysisVersion: analysisVersion,
      );

  Map<String, dynamic> toJson() => {
        'key': key,
        'bpm': bpm,
        'confidence': confidence,
        'firstBeatSec': firstBeatSec,
        'rhythmDensity': rhythmDensity,
        'loudnessDbfs': loudnessDbfs,
        'windowMs': windowMs,
        'analyzedAtMs': analyzedAtMs,
        // 旧缓存没有这个键：读取端按 null 兼容（不允许正增益）。
        if (peakDbfs != null) 'peakDbfs': peakDbfs,
        if (tailBpm != null) 'tailBpm': tailBpm,
        if (tailConfidence != null) 'tailConfidence': tailConfidence,
        if (tailFirstBeatSec != null) 'tailFirstBeatSec': tailFirstBeatSec,
        if (tailChecked) 'tailChecked': true,
        'headConfirmed': headConfirmed,
        'tailConfirmed': tailConfirmed,
        if (loudnessCurve != null) 'loudnessCurve': loudnessCurve,
        if (tailLoudnessCurve != null) 'tailLoudnessCurve': tailLoudnessCurve,
        if (tailCurveStartSec != null) 'tailCurveStartSec': tailCurveStartSec,
        if (fadeOutStartSec != null) 'fadeOutStartSec': fadeOutStartSec,
        if (barPhase != null) 'barPhase': barPhase,
        if (tailBarPhase != null) 'tailBarPhase': tailBarPhase,
        'v': analysisVersion,
      };

  static List<double>? _parseCurve(Object? raw) {
    if (raw is! List) return null;
    final out = <double>[];
    for (final v in raw) {
      if (v is! num || !v.isFinite) return null;
      out.add(v.toDouble());
    }
    return out.length >= 4 ? out : null;
  }

  static AutomixAnalysis? fromJson(Map<String, dynamic>? json) {
    if (json == null) return null;
    double? d(Object? v) => v is num ? v.toDouble() : null;
    int? i(Object? v) => v is num ? v.toInt() : null;
    // 小节相位只认 0..3，越界当没有（防手改缓存/未来版本字段错位）
    int? phase(Object? v) {
      final x = i(v);
      return x != null && x >= 0 && x <= 3 ? x : null;
    }
    final bpm = d(json['bpm']);
    final conf = d(json['confidence']);
    final first = d(json['firstBeatSec']);
    final dens = d(json['rhythmDensity']);
    final loud = d(json['loudnessDbfs']);
    final win = i(json['windowMs']);
    final at = i(json['analyzedAtMs']);
    final key = json['key'];
    if (bpm == null || conf == null || first == null || dens == null ||
        loud == null || win == null || at == null || key is! String) {
      return null;
    }
    // peakDbfs / tail* 是后加字段：旧缓存没有就保持 null（不判为损坏）。
    final peak = d(json['peakDbfs']);
    final tailBpm = d(json['tailBpm']);
    final tailConf = d(json['tailConfidence']);
    final tailFirst = d(json['tailFirstBeatSec']);
    final tailChecked = json['tailChecked'] == true;
    final headConfirmed = json['headConfirmed'] == true;
    final tailConfirmed = json['tailConfirmed'] == true;
    final version = i(json['v']) ?? 1;
    return AutomixAnalysis(
      key: key, bpm: bpm, confidence: conf, firstBeatSec: first,
      rhythmDensity: dens, loudnessDbfs: loud, windowMs: win, analyzedAtMs: at,
      peakDbfs: peak,
      tailBpm: tailBpm,
      tailConfidence: tailConf,
      tailFirstBeatSec: tailFirst,
      tailChecked: tailChecked,
      headConfirmed: headConfirmed,
      tailConfirmed: tailConfirmed,
      loudnessCurve: _parseCurve(json['loudnessCurve']),
      tailLoudnessCurve: _parseCurve(json['tailLoudnessCurve']),
      tailCurveStartSec: d(json['tailCurveStartSec']),
      fadeOutStartSec: d(json['fadeOutStartSec']),
      barPhase: phase(json['barPhase']),
      tailBarPhase: phase(json['tailBarPhase']),
      analysisVersion: version,
    );
  }
}
