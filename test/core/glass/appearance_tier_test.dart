import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/appearance_tier.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/layout/bottom_chrome_frost.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/data/repositories/settings_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    kLiquidGlassEnabled.value = false;
    kBottomChromeBlurEnabled.value = false;
    kSecondaryPlayerEnabled.value = false;
    kSecondaryPlayerOnPrimaryPages.value = true;
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kBottomChromeBlurEnabled.value = false;
    kSecondaryPlayerEnabled.value = false;
    kSecondaryPlayerOnPrimaryPages.value = true;
  });

  test('三档由旧两键推导：经典 / 模糊 / 液态玻璃', () {
    expect(
      resolveAppearanceTier(
        liquidGlassEnabled: false,
        chromeBlurEnabled: false,
      ),
      AppearanceTier.classic,
    );
    expect(
      resolveAppearanceTier(
        liquidGlassEnabled: false,
        chromeBlurEnabled: true,
      ),
      AppearanceTier.blur,
    );
    expect(
      resolveAppearanceTier(
        liquidGlassEnabled: true,
        chromeBlurEnabled: false,
      ),
      AppearanceTier.liquidGlass,
    );
    expect(
      resolveAppearanceTier(
        liquidGlassEnabled: true,
        chromeBlurEnabled: true,
      ),
      AppearanceTier.liquidGlass,
    );
  });

  test('切到模糊：只开底栏模糊，玻璃保持关闭', () async {
    final repo = SettingsRepository();
    await applyAppearanceTier(AppearanceTier.blur, repo);

    expect(kLiquidGlassEnabled.value, isFalse);
    expect(kBottomChromeBlurEnabled.value, isTrue);
    expect(await repo.getLiquidGlassEnabled(), isFalse);
    expect(await repo.getBottomChromeBlurEnabled(), isTrue);
    expect(kSecondaryPlayerEnabled.value, isFalse);
  });

  test('模糊 → 液态玻璃：两个旧键都置真并强制运行时悬浮播放器', () async {
    final repo = SettingsRepository();
    await applyAppearanceTier(AppearanceTier.blur, repo);
    await applyAppearanceTier(AppearanceTier.liquidGlass, repo);

    expect(kLiquidGlassEnabled.value, isTrue);
    expect(kBottomChromeBlurEnabled.value, isTrue);
    expect(await repo.getLiquidGlassEnabled(), isTrue);
    expect(await repo.getBottomChromeBlurEnabled(), isTrue);
    expect(kSecondaryPlayerEnabled.value, isTrue);
    expect(kSecondaryPlayerOnPrimaryPages.value, isTrue);
  });

  test('液态玻璃 → 经典：关玻璃关模糊并恢复用户原悬浮播放器偏好', () async {
    final repo = SettingsRepository();
    await repo.setSecondaryPlayerEnabled(true);
    await repo.setSecondaryPlayerOnPrimary(false);
    await applyAppearanceTier(AppearanceTier.liquidGlass, repo);
    expect(kSecondaryPlayerEnabled.value, isTrue);
    expect(kSecondaryPlayerOnPrimaryPages.value, isTrue);

    await applyAppearanceTier(AppearanceTier.classic, repo);
    expect(kLiquidGlassEnabled.value, isFalse);
    expect(kBottomChromeBlurEnabled.value, isFalse);
    expect(await repo.getLiquidGlassEnabled(), isFalse);
    expect(await repo.getBottomChromeBlurEnabled(), isFalse);
    expect(kSecondaryPlayerEnabled.value, isTrue);
    expect(kSecondaryPlayerOnPrimaryPages.value, isFalse);
  });
}