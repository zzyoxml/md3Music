import 'package:material_ui/material_ui.dart';

import '../../widgets/apple_lyrics/layout/lyric_preferences.dart';
import '../../widgets/glass/glass_controls.dart';
import 'settings_slider_row.dart';

/// 「按行距渐隐歌词」开关与它的两条滑块（两套播放页共用）。
///
/// 滑块拖动时只更新显示，松手才写入偏好。
class LineDistanceOpacityTiles extends StatefulWidget {
  const LineDistanceOpacityTiles({super.key});

  @override
  State<LineDistanceOpacityTiles> createState() =>
      _LineDistanceOpacityTilesState();
}

class _LineDistanceOpacityTilesState extends State<LineDistanceOpacityTiles> {
  double? _draggingStep;
  double? _draggingFloor;

  static String _percent(double value) => '${(value * 100).round()}%';

  @override
  Widget build(BuildContext context) {
    final prefs = LyricPreferences.instance;
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) {
        final double step = _draggingStep ?? prefs.lineDistanceOpacityStep;
        final double floor = _draggingFloor ?? prefs.lineDistanceOpacityFloor;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // search: 行距 渐隐 渐变 透明度 远近 距离 衰减 下限 淡出
            AppSwitchTile(
              title: const Text('按行距渐隐歌词'),
              subtitle: const Text('离当前行越远越淡，滚动查看歌词时暂停'),
              value: prefs.useLineDistanceOpacity,
              onChanged: prefs.setUseLineDistanceOpacity,
            ),
            if (prefs.useLineDistanceOpacity) ...[
              SettingsSliderRow(
                title: '距离衰减系数',
                subtitle: '每远一行保留的亮度比例，越低越明显（默认 '
                    '${_percent(LyricPreferences.defaultLineDistanceOpacityStep)}'
                    '，100% = 不渐隐）',
                value: step,
                min: LyricPreferences.minLineDistanceOpacityStep,
                max: LyricPreferences.maxLineDistanceOpacityStep,
                label: _percent(step),
                slotWidth: kSliderValueSlotPercent,
                onChanged: (v) => setState(() => _draggingStep = v),
                onChangeEnd: (v) {
                  setState(() => _draggingStep = null);
                  prefs.setLineDistanceOpacityStep(v);
                },
              ),
              SettingsSliderRow(
                title: '远端透明度下限',
                subtitle: '最远的歌词至少保留的亮度比例（默认 '
                    '${_percent(LyricPreferences.defaultLineDistanceOpacityFloor)}）',
                value: floor,
                min: LyricPreferences.minLineDistanceOpacityFloor,
                max: LyricPreferences.maxLineDistanceOpacityFloor,
                label: _percent(floor),
                slotWidth: kSliderValueSlotPercent,
                onChanged: (v) => setState(() => _draggingFloor = v),
                onChangeEnd: (v) {
                  setState(() => _draggingFloor = null);
                  prefs.setLineDistanceOpacityFloor(v);
                },
              ),
            ],
          ],
        );
      },
    );
  }
}
