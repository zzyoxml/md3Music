// 低内存设备判定（总物理内存 < 2GB 档位）：阈值口径与测试注入/复位。
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/services/device_memory_info.dart';

void main() {
  tearDown(() => debugSetLowMemoryDeviceForTest(false));

  test('isLowMemoryTotalRamBytes 覆盖 1GB/1.5GB 档且不误伤 2GB 档', () {
    // 投影仪实测 MemTotal ≈ 824 MB。
    expect(isLowMemoryTotalRamBytes(843512 * 1024), isTrue);
    // 1.5GB 机型内核上报通常 ~1.3~1.4 GiB。
    expect(isLowMemoryTotalRamBytes(1400 * 1024 * 1024), isTrue);
    expect(isLowMemoryTotalRamBytes(kLowMemoryRamThresholdBytes - 1), isTrue);
    expect(isLowMemoryTotalRamBytes(kLowMemoryRamThresholdBytes), isFalse);
    // 2GB 机型内核上报通常 ~1.7~1.8 GiB，不应判成低内存。
    expect(isLowMemoryTotalRamBytes(1850 * 1024 * 1024), isFalse);
    expect(isLowMemoryTotalRamBytes(null), isFalse);
    expect(isLowMemoryTotalRamBytes(0), isFalse);
  });

  test('debugSetLowMemoryDeviceForTest 可注入并复位全局判定', () {
    expect(isLowMemoryDevice, isFalse);
    debugSetLowMemoryDeviceForTest(true);
    expect(isLowMemoryDevice, isTrue);
    debugSetLowMemoryDeviceForTest(false);
    expect(isLowMemoryDevice, isFalse);
  });
}
