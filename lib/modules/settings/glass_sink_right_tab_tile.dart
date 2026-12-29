import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart'
    hide RoundedPolygon, CornerRounding;
import 'package:provider/provider.dart';

import '../../core/glass/glass_mode.dart';
import '../../core/layout/glass_sink_row.dart';
import '../../core/layout/responsive_layout.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_haptics.dart';
import '../../data/repositories/settings_repository.dart';
import '../../providers/tab_config_provider.dart';
import '../../widgets/tv_dropdown_menu.dart';

/// 液态玻璃收起态右侧圆钮对应的主页 tab 下拉设置。
///
/// 只列当前显示在主页底部导航栏的 tab；所选 tab 被隐藏时显示并回退
/// 「我的」（保留原持久化值，重新显示后自动恢复）。非液态玻璃档下禁用。
class GlassSinkRightTabTile extends StatefulWidget {
  const GlassSinkRightTabTile({super.key});

  @override
  State<GlassSinkRightTabTile> createState() => _GlassSinkRightTabTileState();
}

class _GlassSinkRightTabTileState extends State<GlassSinkRightTabTile> {
  void _selectTab(String tabId) {
    if (tabId == kGlassSinkRightTabId.value) return;
    AppHaptics.lightImpact(HapticCategory.control);
    kGlassSinkRightTabId.value = tabId;
    // ignore: discarded_futures
    SettingsRepository().setGlassSinkRightTabId(tabId);
  }

  @override
  Widget build(BuildContext context) {
    final List<TabItem> visibleTabs =
        context.watch<TabConfigProvider>().visibleTabs;
    final List<String> tabIds = [
      for (final TabItem tab in visibleTabs) tab.id,
    ];
    return ValueListenableBuilder<bool>(
      valueListenable: kLiquidGlassEnabled,
      builder: (BuildContext context, bool enabled, _) =>
          ValueListenableBuilder<String>(
            valueListenable: kGlassSinkRightTabId,
            builder: (BuildContext context, String configuredId, _) {
              final int selectedIndex = resolveGlassSinkRightTabIndex(
                tabIds,
                configuredId,
              );
              final String effectiveId = selectedIndex >= 0
                  ? tabIds[selectedIndex]
                  : '';
              // search: 收起时右侧按钮 收起 导航栏 圆钮 迷你播放器 miniplayer 播放条 右侧按钮 主页 tab liquid glass sink right button
              return ListTile(
                title: const Text('收起时右侧按钮'),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!enabled)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                        child: Text(
                          '仅液态玻璃下生效',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ),
                    TvDropdownMenu<String>(
                      items: [
                        for (final TabItem tab in visibleTabs)
                          M3EDropdownItem(
                            label: tab.label,
                            value: tab.id,
                            selected: tab.id == effectiveId,
                          ),
                      ],
                      singleSelect: true,
                      showChipAnimation: false,
                      enabled: enabled,
                      fieldStyle: M3EDropdownFieldStyle(
                        hintText: '选择主页 Tab',
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md,
                          vertical: AppSpacing.sm,
                        ),
                        selectedTextStyle: Theme.of(
                          context,
                        ).textTheme.bodyMedium,
                      ),
                      onSelectionChanged: (selected) {
                        // 单选下再次点击已选中项会被取消选中：强制重建恢复原值
                        if (selected.isEmpty) {
                          setState(() {});
                          return;
                        }
                        _selectTab(selected.first.value);
                      },
                    ),
                  ],
                ),
              );
            },
          ),
    );
  }
}