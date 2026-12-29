import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/glass/appearance_tier.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/layout/bottom_chrome_frost.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_haptics.dart';
import '../../data/repositories/settings_repository.dart';

/// 「外观 › 主题与质感」的「界面质感」三档选择器：经典 / 模糊 / 液态玻璃。
///
/// 取代原来的「液态玻璃 UI（Beta）」与「底栏、顶栏与迷你播放器模糊」两个开关；
/// 状态由这两个旧键推导（见 [resolveAppearanceTier]），三段等宽铺满整行。
class AppearanceTierSelector extends StatelessWidget {
  const AppearanceTierSelector({super.key, required this.repository});

  final SettingsRepository repository;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        kLiquidGlassEnabled,
        kBottomChromeBlurEnabled,
      ]),
      builder: (context, _) {
        final current = resolveAppearanceTier(
          liquidGlassEnabled: kLiquidGlassEnabled.value,
          chromeBlurEnabled: kBottomChromeBlurEnabled.value,
        );
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: LayoutBuilder(
            builder: (context, constraints) {
              const spacing = AppSpacing.xs;
              final segmentWidth = constraints.hasBoundedWidth
                  ? ((constraints.maxWidth - spacing * 2) / 3).floorToDouble()
                  : null;
              return M3EToggleButtonGroup(
                spacing: spacing,
                neighborSquish: false,
                actions: [
                  for (final option in AppearanceTier.values)
                    M3EToggleButtonGroupAction(
                      label: Text(
                        option.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        softWrap: false,
                      ),
                      width: segmentWidth,
                    ),
                ],
                selectedIndex: current.index,
                onSelectedIndexChanged: (index) async {
                  if (index == null) return;
                  final next = AppearanceTier.values[index];
                  if (next == current) return;
                  AppHaptics.lightImpact(HapticCategory.control);
                  await applyAppearanceTier(next, repository);
                },
              );
            },
          ),
        );
      },
    );
  }
}