import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SettingsRepository desktop lyric horizontal movement', () {
    test('安卓未保存时默认禁止左右移动', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({});
      expect(
        await SettingsRepository().getDesktopLyricAllowHorizontalMove(),
        isFalse,
      );
    });

    test('Windows 未保存时保留允许左右移动', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({});
      expect(
        await SettingsRepository().getDesktopLyricAllowHorizontalMove(),
        isTrue,
      );
    });

    test('开关关闭后可持久化读回', () async {
      SharedPreferences.setMockInitialValues({});
      final repo = SettingsRepository();
      await repo.setDesktopLyricAllowHorizontalMove(false);
      expect(await repo.getDesktopLyricAllowHorizontalMove(), isFalse);
    });
  });
}
