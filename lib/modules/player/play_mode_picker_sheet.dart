import 'package:material_ui/material_ui.dart';

import '../../core/utils/app_haptics.dart';
import '../../providers/player_provider.dart';
import '../../widgets/glass/glass_sheet.dart';

/// 播放模式长按快速选择面板（纯参数 + 回调，方便单测不起 PlayerProvider）。
///
/// 五档顺序与 [PlayerProvider.cyclePlayMode] 的点按循环顺序一致：
/// 不循环 → 列表循环 → 单曲循环 → 随机播放 → 心动模式。
Future<void> showPlayModePickerSheet({
  required BuildContext context,
  required PlayerPlayMode currentMode,
  required ValueChanged<PlayerPlayMode> onSelected,
}) {
  const options = <({PlayerPlayMode mode, String label, IconData icon})>[
    (mode: PlayerPlayMode.off, label: '不循环', icon: Icons.repeat_outlined),
    (mode: PlayerPlayMode.all, label: '列表循环', icon: Icons.repeat),
    (mode: PlayerPlayMode.one, label: '单曲循环', icon: Icons.repeat_one),
    (mode: PlayerPlayMode.shuffle, label: '随机播放', icon: Icons.shuffle),
    (mode: PlayerPlayMode.heartbeat, label: '心动模式', icon: Icons.favorite),
  ];

  return showGlassM3EModalSheet<void>(
    context: context,
    backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
    builder: (sheetContext) {
      final cs = Theme.of(sheetContext).colorScheme;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  '播放模式',
                  style: Theme.of(sheetContext).textTheme.titleMedium,
                ),
              ),
              const SizedBox(height: 8),
              for (final option in options)
                ListTile(
                  selected: option.mode == currentMode,
                  leading: Icon(
                    option.icon,
                    color: option.mode == currentMode
                        ? cs.primary
                        : cs.onSurfaceVariant,
                  ),
                  title: Text(option.label),
                  trailing: option.mode == currentMode
                      ? Icon(Icons.check_rounded, color: cs.primary)
                      : null,
                  onTap: () {
                    AppHaptics.tick(HapticCategory.transport);
                    Navigator.of(sheetContext).pop();
                    onSelected(option.mode);
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}
