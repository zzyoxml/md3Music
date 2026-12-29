import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/volume_normalization_service.dart';

void main() {
  group('loudnessFromMeasuredDbfs（AutoMix 实测响度 → 音量均衡数据源）', () {
    test('正常实测值原样返回', () {
      expect(
        VolumeNormalizationService.loudnessFromMeasuredDbfs(-8.7),
        closeTo(-8.7, 1e-9),
      );
      expect(
        VolumeNormalizationService.loudnessFromMeasuredDbfs(-22.4),
        closeTo(-22.4, 1e-9),
      );
    });

    test('null / NaN / 无穷返回 null（不能把垃圾值喂给 calcGainDb）', () {
      expect(VolumeNormalizationService.loudnessFromMeasuredDbfs(null), isNull);
      expect(
        VolumeNormalizationService.loudnessFromMeasuredDbfs(double.nan),
        isNull,
      );
      expect(
        VolumeNormalizationService.loudnessFromMeasuredDbfs(double.infinity),
        isNull,
      );
    });

    test('落在 calcGainDb 合法区间外（<= -70 或 >= 0）一律丢弃', () {
      expect(VolumeNormalizationService.loudnessFromMeasuredDbfs(-70), isNull);
      expect(VolumeNormalizationService.loudnessFromMeasuredDbfs(-120), isNull);
      expect(VolumeNormalizationService.loudnessFromMeasuredDbfs(0), isNull);
      expect(VolumeNormalizationService.loudnessFromMeasuredDbfs(3), isNull);
    });

    test('实测 -8.7dBFS 接进 calcGainDb：-14 参考下产生约 -5.3dB 衰减', () {
      final lufs = VolumeNormalizationService.loudnessFromMeasuredDbfs(-8.7)!;
      final gain = VolumeNormalizationService.calcGainDb(lufs: lufs);
      expect(gain, closeTo(-5.3, 0.05));
    });

    test('实测 -22.4dBFS 低于参考但**没有 peak**：不放大（0dB）', () {
      // 用户拍板的默认策略：无峰值不提升。没有 peak 就没有削波上界。
      final lufs = VolumeNormalizationService.loudnessFromMeasuredDbfs(-22.4)!;
      final gain = VolumeNormalizationService.calcGainDb(lufs: lufs);
      expect(gain, 0.0);
    });

    test('实测 -22.4dBFS + 有 peak（-3dBFS）：放大到刚好不越过峰值上限', () {
      final lufs = VolumeNormalizationService.loudnessFromMeasuredDbfs(-22.4)!;
      final gain = VolumeNormalizationService.calcGainDb(
        lufs: lufs,
        peakDb: -3.0,
      );
      // 想给 +8.4dB，但峰值 -3dBFS 只允许 +2.5dB（ceiling -0.5）。
      expect(gain, closeTo(2.5, 0.05));
    });

    test('peak 余量充足时按参考响度放满，不越过 +9.54dB 上限', () {
      final lufs = VolumeNormalizationService.loudnessFromMeasuredDbfs(-40.0)!;
      final gain = VolumeNormalizationService.calcGainDb(
        lufs: lufs,
        peakDb: -0.5,
      );
      // 想给 +26dB → 峰值只允许 0dB → 再被 maxGain(+9.54dB) 之上仍取最小
      expect(gain, closeTo(0.0, 0.05));
      final gain2 = VolumeNormalizationService.calcGainDb(
        lufs: lufs,
        peakDb: -30.0,
      );
      expect(gain2, closeTo(9.5424, 0.01));
    });

    test('peak 非法值（超范围）视为数据损坏：整条旁路', () {
      expect(
        VolumeNormalizationService.calcGainDb(lufs: -22.4, peakDb: 60),
        0.0,
      );
    });

    test('回归：相邻响度差 13.7dB（-22.4 → -8.7）在**有 peak** 时被补偿收敛', () {
      // 这两个值来自真机 AutoMix 缓存（53ED688E / E7971FFE），
      // 是用户报「切歌时音量突然变大」的直接来源。
      // 安静歌的 peak 必须留出足够余量才允许放大；响亮歌只衰减不涉及 peak。
      const quietDbfs = -22.4;
      const loudDbfs = -8.7;
      final quietGain = VolumeNormalizationService.calcGainDb(
        lufs: VolumeNormalizationService.loudnessFromMeasuredDbfs(quietDbfs)!,
        peakDb: -12.0,
      );
      final loudGain = VolumeNormalizationService.calcGainDb(
        lufs: VolumeNormalizationService.loudnessFromMeasuredDbfs(loudDbfs)!,
        peakDb: -1.0,
      );
      final quietEffective = quietDbfs + quietGain;
      final loudEffective = loudDbfs + loudGain;
      expect(quietEffective, closeTo(-14.0, 0.05));
      expect(loudEffective, closeTo(-14.0, 0.05));
      expect((quietEffective - loudEffective).abs(), lessThan(0.1));
    });

    test('回归：同一对歌曲在**无 peak** 时只剩衰减，安静歌不被抬高', () {
      const quietDbfs = -22.4;
      const loudDbfs = -8.7;
      final quietGain = VolumeNormalizationService.calcGainDb(
        lufs: VolumeNormalizationService.loudnessFromMeasuredDbfs(quietDbfs)!,
      );
      final loudGain = VolumeNormalizationService.calcGainDb(
        lufs: VolumeNormalizationService.loudnessFromMeasuredDbfs(loudDbfs)!,
      );
      expect(quietGain, 0.0);
      expect(loudGain, closeTo(-5.3, 0.05));
    });
  });
}