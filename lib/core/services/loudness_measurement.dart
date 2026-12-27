import 'package:flutter/services.dart';

/// 整首歌解碼後算出的響度（BS.1770 整曲 LUFS）與取樣峰值。
typedef MeasuredLoudness = ({double lufs, double? peakDb});

const MethodChannel _channel = MethodChannel(
  'com.kupod.musicdisk/automix_analysis',
);

/// 解碼整個本機檔案計算響度（Android 與 Windows）；無法解碼或全程靜音時回傳 null。
Future<MeasuredLoudness?> measureFileLoudness(String path) async {
  final result = await _channel.invokeMapMethod<String, dynamic>(
    'measureLoudness',
    {'path': path},
  );
  final lufs = (result?['lufs'] as num?)?.toDouble();
  if (lufs == null) return null;
  return (lufs: lufs, peakDb: (result?['peakDb'] as num?)?.toDouble());
}
