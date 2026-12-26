import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('提醒开关默认开启', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await SettingsRepository().getUpdateReminderEnabled(), isTrue);
  });

  test('提醒开关写入后可读回', () async {
    SharedPreferences.setMockInitialValues({});
    final repo = SettingsRepository();
    await repo.setUpdateReminderEnabled(false);
    expect(await repo.getUpdateReminderEnabled(), isFalse);
  });

  test('旧版应用图标默认关闭', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await SettingsRepository().getLegacyAppIconEnabled(), isFalse);
  });

  test('旧版应用图标开关写入后可读回', () async {
    SharedPreferences.setMockInitialValues({});
    final repo = SettingsRepository();
    await repo.setLegacyAppIconEnabled(true);
    expect(await repo.getLegacyAppIconEnabled(), isTrue);
  });

  test('图标模式写入后可读回（同键存 String 不能再被当 bool 强转）', () async {
    SharedPreferences.setMockInitialValues({});
    final repo = SettingsRepository();
    for (final mode in ['legacy', 'minimal_red_note', 'modern']) {
      await repo.setAppIconMode(mode);
      expect(await repo.getAppIconMode(), mode);
    }
  });

  test('图标模式兼容旧的布尔值 true', () async {
    SharedPreferences.setMockInitialValues({
      'settings_legacy_app_icon_enabled': true,
    });
    expect(await SettingsRepository().getAppIconMode(), 'legacy');
  });

  test('图标模式兼容旧的布尔值 false', () async {
    SharedPreferences.setMockInitialValues({
      'settings_legacy_app_icon_enabled': false,
    });
    expect(await SettingsRepository().getAppIconMode(), 'modern');
  });

  test('上次检查时间为空时返回 0', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await SettingsRepository().getUpdateLastCheckMs(), 0);
  });

  test('上次检查时间写入后可读回', () async {
    SharedPreferences.setMockInitialValues({});
    final repo = SettingsRepository();
    await repo.setUpdateLastCheckMs(1735660800000);
    expect(await repo.getUpdateLastCheckMs(), 1735660800000);
  });

  test('已提醒版本为空时返回空串', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await SettingsRepository().getUpdateLastNotifiedVersion(), '');
  });

  test('已提醒版本写入后可读回', () async {
    SharedPreferences.setMockInitialValues({});
    final repo = SettingsRepository();
    await repo.setUpdateLastNotifiedVersion('5.6.5');
    expect(await repo.getUpdateLastNotifiedVersion(), '5.6.5');
  });
}
