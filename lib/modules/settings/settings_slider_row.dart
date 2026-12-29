// 设置页滑块行：标题 + 滑块占满整行 + 定宽数值回显。
//
// 为什么不用 ListTile.trailing 放数值：trailing 自适应宽度，数值从 `5%` 变成
// `100%` 时会把 subtitle 里的滑块挤窄，拖动中滑轨右端跟着左移，无法精细调节
// （改造前 settings_page.dart 有 11 处这样写）。
//
// 索引生成器安全前提：本类是项目内 widget，_followWidgetClass 会跟进 build。
// 因此数值与标题都只作为 Text 展示，不含 ListTile，不会产生索引条目。
import 'package:dpad/dpad.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import '../../core/a11y/semantic_slider.dart';
import '../../core/build_flags.dart';
import '../../core/remote/remote_slider.dart';
import '../../core/theme/app_dimens.dart';

/// 定宽数值槽：按该设置项最长可能取值选宽度，见各调用点注释。
const double kSliderValueSlotPercent = 48;
const double kSliderValueSlotMs = 56;
const double kSliderValueSlotSeconds = 48;
const double kSliderValueSlotDecimal = 44;
const double kSliderValueSlotLufs = 64;
const double kSliderValueSlotDp = 56;

class SettingsSliderRow extends StatelessWidget {
  const SettingsSliderRow({
    super.key,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.label,
    required this.slotWidth,
    this.subtitle,
    this.divisions,
    this.icon,
    this.onChanged,
    this.onChangeEnd,
    this.enabled = true,
  });

  final String title;
  final double value;
  final double min;
  final double max;

  /// 已格式化好的显示值，如 '100%' / '+200ms'
  final String label;

  /// 数值槽定宽，见文件顶部常量
  final double slotWidth;

  final String? subtitle;
  final int? divisions;
  final IconData? icon;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final slider = kTvBuild
        ? RemoteSlider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            label: label,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          )
        // a11y: `M3ESlider`（m3e_core 1.1.6）自身**零 Semantics** —— 标准构建下
        // 整条滑轨对 TalkBack 是不存在的：既读不出是什么、也读不出当前值，
        // 更没有任何增减动作（讨论区 #278「设置里的滑动条没法调整」的根因）。
        // 这里在**非 TV 分支**补语义；TV 分支的 RemoteSlider 内部是原生
        // Slider，自带完整滑块语义，**不能再包**——重复的 slider 语义会撞成
        // 两个节点。包装逻辑见 core/a11y/semantic_slider.dart。
        : SemanticSlider(
            label: title,
            valueText: label,
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            enabled: enabled,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
            child: M3ESlider(
              decoration: const M3ESliderDecoration(
                haptic: M3EHapticFeedback.medium,
              ),
              value: value,
              min: min,
              max: max,
              divisions: divisions,
              label: label,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          );
    final row = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, color: colorScheme.primary, size: 20),
                const Gap(AppSpacing.sm),
              ],
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              SizedBox(
                width: slotWidth,
                child: Text(
                  label,
                  textAlign: TextAlign.end,
                  overflow: TextOverflow.visible,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          if (subtitle != null) ...[
            const Gap(AppSpacing.xs),
            Text(
              subtitle!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const Gap(AppSpacing.xs),
          AbsorbPointer(absorbing: !enabled, child: slider),
        ],
      ),
    );
    return kTvBuild ? DpadFocusable(child: row) : row;
  }
}
