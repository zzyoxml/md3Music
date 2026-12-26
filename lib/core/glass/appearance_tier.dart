import '../../data/repositories/settings_repository.dart';
import '../layout/bottom_chrome_frost.dart';
import 'glass_mode.dart';

/// 外观「界面质感」三档：经典 / 模糊 / 液态玻璃。
enum AppearanceTier {
  classic('经典'),
  blur('模糊'),
  liquidGlass('液态玻璃');

  const AppearanceTier(this.label);

  final String label;
}

/// 由现有两个开关值推导当前档位（不新增存储键、不做数据迁移）。
AppearanceTier resolveAppearanceTier({
  required bool liquidGlassEnabled,
  required bool chromeBlurEnabled,
}) {
  if (liquidGlassEnabled) return AppearanceTier.liquidGlass;
  return chromeBlurEnabled ? AppearanceTier.blur : AppearanceTier.classic;
}

/// 切换外观档位：沿用原有两键持久化，并同步全局通知器（下游消费方零改动）。
///
/// 档位映射：经典 = 关玻璃 + 关模糊；模糊 = 关玻璃 + 开模糊；
/// 液态玻璃 = 开玻璃 + 开模糊。
Future<void> applyAppearanceTier(
  AppearanceTier tier,
  SettingsRepository repo,
) async {
  final bool wantGlass = tier == AppearanceTier.liquidGlass;
  final bool wantBlur = tier != AppearanceTier.classic;
  if (kLiquidGlassEnabled.value != wantGlass) {
    await applyLiquidGlassEnabled(wantGlass, repo);
  }
  kBottomChromeBlurEnabled.value = wantBlur;
  await repo.setBottomChromeBlurEnabled(wantBlur);
}