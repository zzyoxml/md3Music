// 「猜你想找」关联卡片：矩形独立卡片，挂在相关设置项底部。
//
// 为什么不用 ListTile：索引生成器 _tileTypes 收录 ListTile 系，卡片里的关联项
// 若用 tile 会以「分类›子页」为归属重复入库（搜「辉光强度」出现两条）。
// 这里用 Row + InkWell + Text，不进索引。
import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/build_flags.dart';
import '../../core/theme/app_dimens.dart';
import 'settings_related.dart';

class SettingsRelatedCard extends StatelessWidget {
  const SettingsRelatedCard({
    super.key,
    required this.rows,
    required this.colorScheme,
    required this.onTap,
  });

  /// 每条：(显示标题, 说明, 目标三元组)
  final List<({String label, String reason, SettingsTarget target})> rows;

  final ColorScheme colorScheme;
  final ValueChanged<SettingsTarget> onTap;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final visible = rows.take(4).toList(); // 单卡最多 4 行

    return Container(
      margin: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        // P2-1：「猜你想找」是被关联出来的「小提示」，强调图标与描边交给
        // tertiary（成对角色里的 tertiary 前景；底色保持 surfaceContainerLow，
        // 不把 tertiary 铺成大面积背景）。
        border: Border.all(
          color: colorScheme.tertiary.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.md,
              AppSpacing.xs,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.lightbulb_outlined,
                  size: 16,
                  color: colorScheme.tertiary,
                ),
                const Gap(AppSpacing.xs),
                Text(
                  '猜你想找',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.tertiary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          for (final row in visible) _buildRow(row, theme),
        ],
      ),
    );
  }

  Widget _buildRow(
    ({String label, String reason, SettingsTarget target}) row,
    ThemeData theme,
  ) {
    final content = InkWell(
      onTap: () => onTap(row.target),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                row.label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const Gap(AppSpacing.xs),
            Flexible(
              child: Text(
                row.reason,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Gap(AppSpacing.xs),
            Icon(
              Icons.chevron_right,
              size: 18,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
    return kTvBuild ? DpadFocusable(onSelect: () => onTap(row.target), child: content) : content;
  }
}
