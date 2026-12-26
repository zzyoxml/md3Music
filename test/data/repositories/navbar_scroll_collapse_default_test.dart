import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/data/repositories/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const key = SettingsRepository.navBarScrollCollapsePreferenceKey;

  Future<bool> read(Map<String, Object> stored) {
    SharedPreferences.setMockInitialValues(stored);
    return SettingsRepository().getNavBarScrollCollapseEnabled();
  }

  test('「滚动时收起导航栏」預設開啟，手動關過則保留', () async {
    expect(await read({}), isTrue);
    expect(await read({key: false}), isFalse);
  });

  test('液態玻璃下預設讓給「播放条下沉」，手動開過則保留', () async {
    const glass = 'settings_liquid_glass_enabled';
    expect(await read({glass: true}), isFalse);
    expect(await read({glass: true, key: true}), isTrue);
  });
}
