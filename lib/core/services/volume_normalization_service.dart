import 'dart:math' as math;

/// 音量均衡（响度归一化 / ReplayGain 思路）。
///
/// 算法复刻 EchoMusic `shared/loudness.ts`：按歌曲响度（LUFS）把音量归一到一个参考
/// 响度，让不同歌之间的响度保持一致。增益基于「参考响度 - 歌曲响度」，并用歌曲峰值
/// 防削波钳位，最终把 dB 换算成线性增益交给播放器。
///
/// 关键：增益可 >1（放大安静歌），ExoPlayer / MediaPlayer 的音量上限是 1 做不到，
/// 因此由各平台的原生 PCM 出口按逐轨线性增益放大：
/// - Android：`NormalizationGainAudioSink`（AudioSink 装饰器，逐播放器一份）
/// - Windows：`just_audio_windows` 的 AudioGraph 输入节点 OutgoingGain
/// 两侧语义一致：dB → 10^(dB/20)，钳位 [-40, +9.54]dB，末端软限幅。
class VolumeNormalizationService {
  VolumeNormalizationService._();

  static const double defaultReferenceLufs = -14;

  /// 峰值上限（dBTP），与 EchoMusic `NORMALIZATION_PEAK_CEILING_DB` 一致。
  static const double peakCeilingDb = -0.5;

  static const double _minReferenceLufs = -20;
  static const double _maxReferenceLufs = -8;
  static const double _minTrackLufs = -70;
  static const double _maxTrackLufs = 0;
  static const double _minTrackPeakDb = -120;
  static const double _maxTrackPeakDb = 24;
  static const double _minGainDb = -40;
  // 与 EchoMusic MAX_NORMALIZATION_GAIN_DB = 20 * log10(3) 一致（线性 3× ≈ +9.54 dB）。
  static final double _maxGainDb = 20 * (math.log(3.0) / math.log(10.0));

  /// 计算归一增益（dB）。
  ///
  /// [lufs] 歌曲集总响度（LUFS），[peakDb] 采样峰值（dBFS，可为 null），
  /// [referenceLufs] 参考响度（默认 -14）。无有效响度数据时返回 0（旁路）。
  ///
  /// **无峰值不放大**：只有拿到 peak 才允许 >0 dB 的正增益。没有 peak 就没有
  /// 任何削波上界，把安静歌硬抬起来会直接削顶（真机上表现为失真/发闷）。
  /// 这条规则是用户拍板的默认策略：宁可安静歌不被抬高，也不要削波。
  static double calcGainDb({
    double? lufs,
    double? peakDb,
    double referenceLufs = defaultReferenceLufs,
  }) {
    if (lufs == null || !lufs.isFinite) return 0;
    if (lufs <= _minTrackLufs || lufs >= _maxTrackLufs) return 0;
    if (peakDb != null &&
        (!peakDb.isFinite || peakDb < _minTrackPeakDb || peakDb > _maxTrackPeakDb)) {
      return 0;
    }
    final ref = referenceLufs.clamp(_minReferenceLufs, _maxReferenceLufs);
    var gainDb = ref - lufs;
    if (peakDb != null && peakDb.isFinite) {
      // 防削波：增益不能把峰值推到超过 peakCeilingDb。
      gainDb = math.min(gainDb, peakCeilingDb - peakDb);
    } else if (gainDb > 0) {
      // 峰值未知：只允许衰减，不允许放大。
      gainDb = 0;
    }
    return gainDb.clamp(_minGainDb, _maxGainDb);
  }

  /// 把 AutoMix 自测的响度（dBFS）折算成音量均衡可直接使用的响度值。
  ///
  /// **为什么需要这条通路**：真机上酷狗 `/song/url` 不返回 `volume` 字段
  /// （`KugouPlayUrl.volumeLufs` 恒为 null），现有「音量均衡」拿不到任何数据、
  /// 形同虚设 —— 于是相邻曲目的原始响度差会原样透出，实测可达 **13.7 dB**
  /// （约 4.8 倍音量），表现为「切歌时音量突然变大」。
  /// AutoMix 会为每首歌解码 25s 音频并实测出 `loudnessDbfs`，正好补这个缺口。
  ///
  /// **口径说明（重要）**：两者并不等价，属于工程近似：
  /// - `loudnessDbfs`：未加权 RMS 的 90 分位，无门限；
  /// - LUFS：K-weighting 频率加权 + 门限，通常比未加权 RMS 低 1~3 dB。
  /// 对「消除切歌响度跳变」这一用途，2~3 dB 的口径误差可接受
  /// （被补偿的原始差已达 13.7 dB 量级）。
  ///
  /// 落在 [calcGainDb] 合法区间外的值一律丢弃 —— 垃圾数据不能把音量算飞。
  static double? loudnessFromMeasuredDbfs(double? measuredDbfs) {
    if (measuredDbfs == null || !measuredDbfs.isFinite) return null;
    if (measuredDbfs <= _minTrackLufs || measuredDbfs >= _maxTrackLufs) {
      return null;
    }
    return measuredDbfs;
  }

  /// 将 dB 增益换算为线性增益。
  static double dbToLinear(double db) => math.pow(10, db / 20).toDouble();
}
