import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kupod_musicdisk/core/theme/app_theme.dart';

void main() {
  test('Android 淺色與深色主題都使用預測性返回轉場', () {
    final seed = AppTheme.presetSeedColors.first;
    for (final theme in [
      AppTheme.lightThemeFromSeed(seed),
      AppTheme.darkThemeFromSeed(seed),
    ]) {
      expect(
        theme.pageTransitionsTheme.builders[TargetPlatform.android],
        isA<BgSafePredictiveBackBuilder>(),
      );
    }
  });

  test('勾選框：勾用 onPrimary，停用且未選時不填色', () {
    for (final theme in [
      AppTheme.lightThemeFromSeed(AppTheme.presetSeedColors.first),
      AppTheme.darkThemeFromSeed(AppTheme.presetSeedColors.first),
    ]) {
      final box = theme.checkboxTheme;
      expect(
        box.checkColor!.resolve({WidgetState.selected}),
        theme.colorScheme.onPrimary,
      );
      expect(
        box.fillColor!.resolve({WidgetState.disabled}),
        Colors.transparent,
      );
    }
  });
}
