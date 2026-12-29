import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('预测性返回开启时自定义背景实际停用，关闭后恢复原偏好', () async {
    SharedPreferences.setMockInitialValues({});
    final provider = ThemeProvider();
    await provider.backgroundSettingsReady;

    await provider.setUseBackgroundImage(true);
    expect(provider.useBackgroundImagePreference, isTrue);
    expect(provider.useBackgroundImage, isTrue);

    provider.setBackgroundImageSuppressedByPredictiveBack(true);
    expect(provider.backgroundImageSuppressedByPredictiveBack, isTrue);
    expect(provider.useBackgroundImagePreference, isTrue);
    expect(provider.useBackgroundImage, isFalse, reason: '有效开关必须立即关闭');
    expect(provider.isBackgroundImageEffective, isFalse);
    expect(provider.useTextShadowEffective, isFalse);

    provider.setBackgroundImageSuppressedByPredictiveBack(false);
    expect(provider.useBackgroundImage, isTrue, reason: '关闭预测性返回后恢复偏好');
  });
}