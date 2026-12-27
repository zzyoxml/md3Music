import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Decimal (SI) unit constants for offline cache limits and display.
const int kDecimalKB = 1000;
const int kDecimalMB = 1000 * 1000;
const int kDecimalGB = 1000 * 1000 * 1000;

/// Default finalized data cache limit: 2 GB (SI decimal).
const int kDefaultOfflineDataLimitBytes = 2 * kDecimalGB;

/// Retention period for non-finalized song cache (audio, artwork, lyric).
const Duration kTempSongCacheRetention = Duration(days: 7);

/// 過期後再等這麼久仍沒遇到「充電且閒置」，就放寬為充電中即清除。
const Duration kTempSongCacheOverdue = Duration(days: 7);

/// 待算響度等這麼久仍沒遇到「充電且閒置」，就放寬為充電中即計算。
const Duration kLoudnessOverdue = Duration(days: 1);

/// Legacy constant kept for compatibility.
/// Hard ceiling for the non-finalized temporary song cache: 4 GB (SI decimal).
const int kMaxTempSongCacheBytes = 4 * kDecimalGB;

/// Fallback device total storage when platform lookup is unavailable: 64 GB.
const int kFallbackDeviceTotalBytes = 64 * kDecimalGB;

/// Audio quality ranking (lowest -> highest) aligned with
/// `settings_page.dart` and `kugou_api_client.dart`.
int offlineAudioQualityRank(String quality) {
  switch (normalizeOfflineQuality(quality)) {
    case '128':
      return 1;
    case '320':
      return 2;
    case 'flac':
      return 3;
    case 'high':
      return 4;
    case 'viper_tape':
      return 5;
    default:
      return 0;
  }
}

/// Normalizes legacy quality aliases before ranking or display.
String normalizeOfflineQuality(String quality) {
  final value = quality.trim().toLowerCase();
  switch (value) {
    case 'hq':
      return '320';
    case 'sq':
      return 'flac';
    case 'hires':
      return 'high';
    default:
      return value;
  }
}

/// Human-readable label for a quality code.
String offlineQualityLabel(String quality) {
  switch (normalizeOfflineQuality(quality)) {
    case '128':
      return '標準 128';
    case '320':
      return '高品 320';
    case 'flac':
      return '無損 FLAC';
    case 'high':
      return 'Hi-Res';
    case 'viper_tape':
      return '蝰蛇母帶';
    default:
      return quality.toUpperCase();
  }
}

/// Computes the non-finalized temporary song cache limit:
/// - Unlimited data limit (`0`) -> capped at `4 GB`.
/// - Finite data limit `L` -> `min(4 GB, L ~/ 4)`.
int effectiveTempSongCacheLimitBytes(int dataLimitBytes) {
  if (dataLimitBytes <= 0) return kMaxTempSongCacheBytes;
  return math.min(kMaxTempSongCacheBytes, dataLimitBytes ~/ 4);
}

/// Builds discrete decimal slider stops:
/// - `100 MB` .. `900 MB` in `100 MB` steps
/// - `1 GB` .. `floor(deviceTotalBytes / 4 / 1 GB) GB` in `1 GB` steps
/// - Final stop `0` representing unlimited
List<int> buildOfflineCacheLimitStops(int deviceTotalBytes) {
  final quarterBytes = deviceTotalBytes > 0
      ? deviceTotalBytes ~/ 4
      : kFallbackDeviceTotalBytes ~/ 4;
  final maxBytes = math.max(100 * kDecimalMB, quarterBytes);
  final stops = <int>[];

  // 100 MB .. 900 MB in 100 MB steps (capped if device 1/4 < 900 MB).
  for (var mb = 100; mb <= 900; mb += 100) {
    final bytes = mb * kDecimalMB;
    if (bytes > maxBytes) break;
    stops.add(bytes);
  }

  // 1 GB .. floor(maxBytes / 1 GB) in 1 GB steps.
  final maxGb = maxBytes ~/ kDecimalGB;
  for (var gb = 1; gb <= maxGb; gb++) {
    stops.add(gb * kDecimalGB);
  }

  // Final stop represents unlimited.
  stops.add(0);
  return stops;
}

/// Formats a byte count using SI decimal units (B, KB, MB, GB).
///
/// Values that round up to 1000 carry into the next unit (`1 GB`, never
/// `1000 MB`), and trailing zeros are dropped.
String formatDecimalBytes(int bytes) {
  if (bytes <= 0) return '0 MB';
  if (bytes < kDecimalKB) return '$bytes B';
  final kb = _roundedUnitValue(bytes / kDecimalKB, 1);
  if (kb < 1000) return '${_trimZeros(kb, 1)} KB';
  final rawMb = bytes / kDecimalMB;
  final mbDigits = rawMb >= 100 ? 0 : 1;
  final mb = _roundedUnitValue(rawMb, mbDigits);
  if (mb < 1000) return '${_trimZeros(mb, mbDigits)} MB';
  final rawGb = bytes / kDecimalGB;
  final gbDigits = rawGb >= 10 ? 1 : 2;
  return '${_trimZeros(rawGb, gbDigits)} GB';
}

double _roundedUnitValue(double value, int digits) =>
    double.parse(value.toStringAsFixed(digits));

String _trimZeros(double value, int digits) {
  final text = value.toStringAsFixed(digits);
  return digits == 0 ? text : text.replaceFirst(RegExp(r'\.?0+$'), '');
}

/// Formats a cache limit stop (`0` means unlimited).
String formatOfflineCacheLimit(int limitBytes) {
  if (limitBytes <= 0) return '無上限';
  return formatDecimalBytes(limitBytes);
}

/// Finds the closest slider stop index for a persisted byte limit.
int nearestOfflineCacheStopIndex(List<int> stops, int limitBytes) {
  if (stops.isEmpty) return 0;
  if (limitBytes <= 0) return stops.length - 1;
  var bestIndex = 0;
  var bestDistance = (stops[0] - limitBytes).abs();
  for (var i = 1; i < stops.length - 1; i++) {
    final distance = (stops[i] - limitBytes).abs();
    if (distance < bestDistance) {
      bestDistance = distance;
      bestIndex = i;
    }
  }
  return bestIndex;
}

/// Queries total device storage capacity without adding external pub packages.
class DeviceStorageInfo {
  DeviceStorageInfo._();

  static const MethodChannel _channel = MethodChannel(
    'com.kupod.musicdisk/storage',
  );

  static Future<int> getTotalBytes() async {
    if (kIsWeb) return kFallbackDeviceTotalBytes;
    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final total = await _channel.invokeMethod<int>('getTotalBytes');
        if (total != null && total > 0) return total;
      } catch (e) {
        debugPrint('[DeviceStorageInfo] channel failed: $e');
      }
    }
    return kFallbackDeviceTotalBytes;
  }

  static Future<bool> isCharging() async {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return false;
    try {
      final charging = await _channel.invokeMethod<bool>('isCharging');
      return charging ?? false;
    } catch (e) {
      debugPrint('[DeviceStorageInfo] isCharging failed: $e');
      return false;
    }
  }
}
