// 低内存设备（总 RAM < 2GB 档位）默认开启「降低封面画质为 400x400」：
// 未落盘时取低内存默认值；用户显式选择优先；重置设置后回到低内存默认值。
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/services/artwork_quality_gate.dart';
import 'package:md3music/core/services/device_memory_info.dart';
import 'package:md3music/data/repositories/settings_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    debugSetLowMemoryDeviceForTest(false);
    artwork400OnlyEnabled.value = false;
  });

  test('低内存设备未落盘时默认开启，并同步内存镜像', () async {
    SharedPreferences.setMockInitialValues({});
    debugSetLowMemoryDeviceForTest(true);

    expect(
      await SettingsRepository().getReduceArtworkQualityTo400Enabled(),
      isTrue,
    );
    expect(artwork400OnlyEnabled.value, isTrue);
  });

  test('低内存设备显式关闭后以持久化值为准', () async {
    SharedPreferences.setMockInitialValues({});
    debugSetLowMemoryDeviceForTest(true);
    final repo = SettingsRepository();

    await repo.setReduceArtworkQualityTo400Enabled(false);

    expect(await repo.getReduceArtworkQualityTo400Enabled(), isFalse);
    expect(artwork400OnlyEnabled.value, isFalse);
  });

  test('非低内存设备仍默认关闭', () async {
    SharedPreferences.setMockInitialValues({});
    debugSetLowMemoryDeviceForTest(false);

    expect(
      await SettingsRepository().getReduceArtworkQualityTo400Enabled(),
      isFalse,
    );
    expect(artwork400OnlyEnabled.value, isFalse);
  });

  test('重置设置后恢复低内存默认开启', () async {
    SharedPreferences.setMockInitialValues({
      'settings_reduce_artwork_quality_400': false,
    });
    FlutterSecureStorage.setMockInitialValues({});
    debugSetLowMemoryDeviceForTest(true);
    final repo = SettingsRepository();
    expect(await repo.getReduceArtworkQualityTo400Enabled(), isFalse);

    await repo.resetAllSettingsToDefaults();

    expect(await repo.getReduceArtworkQualityTo400Enabled(), isTrue);
    expect(artwork400OnlyEnabled.value, isTrue);
  });
}
