import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 低内存设备判定阈值：低于 2GB 档位。
///
/// Android `ActivityManager.MemoryInfo.totalMem` 是内核 `MemTotal`（已扣内核/硬件保留）：
/// 2GB 机型通常上报 1.7~1.8 GiB，1.5GB 及以下机型上报 ≤ ~1.4 GiB。取 1.5 GiB 为界，
/// 覆盖 1GB / 1.5GB 档位且不把 2GB 机型误判为低内存。
const int kLowMemoryRamThresholdBytes = 1536 * 1024 * 1024;

bool _isLowMemoryDevice = false;

/// 当前设备是否低内存设备（总 RAM 低于 2GB 档位）。
///
/// `initDeviceMemoryInfo()` 完成前、非 Android 平台及原生通道不可用时恒为 false。
bool get isLowMemoryDevice => _isLowMemoryDevice;

/// 纯判定函数：`totalMemBytes` 为 null / 0（取不到）时按非低内存处理。
bool isLowMemoryTotalRamBytes(int? totalMemBytes) {
  if (totalMemBytes == null || totalMemBytes <= 0) return false;
  return totalMemBytes < kLowMemoryRamThresholdBytes;
}

/// 启动时读取一次原生总内存并缓存结果；任何失败回退为非低内存，不阻塞启动。
Future<void> initDeviceMemoryInfo() async {
  if (kIsWeb || !Platform.isAndroid) return;
  try {
    const channel = MethodChannel('com.md3music.md3music/device_memory');
    final info = await channel.invokeMapMethod<String, dynamic>('getMemoryInfo');
    final totalMemBytes = (info?['totalMemBytes'] as num?)?.toInt();
    _isLowMemoryDevice = isLowMemoryTotalRamBytes(totalMemBytes);
    if (kDebugMode) {
      debugPrint(
        '[DeviceMemory] totalMemBytes=$totalMemBytes '
        'isLowMemory=$_isLowMemoryDevice',
      );
    }
  } catch (_) {
    // 原生通道不可用（旧引擎 / 测试环境）时保持非低内存。
  }
}

@visibleForTesting
void debugSetLowMemoryDeviceForTest(bool value) {
  _isLowMemoryDevice = value;
}
