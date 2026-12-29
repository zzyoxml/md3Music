import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import '../core/theme/app_dimens.dart';
import '../core/utils/app_haptics.dart';

/// 发现页区块标题右侧的「播放全部 / 进入全部」入口。
///
/// 形态：m3e_core 的 [M3ESplitButton]——主段「播放全部」，尾段点一下**直接**
/// 进入全部页（无二次点击）。
///
/// 尾段直连的实现说明：
/// `M3ESplitButton` 源码里尾段 onTap 硬编码为 `_openMenu`
/// （split_button.dart:769），没有任何可注入的点击回调，配置层面无法改成
/// 「直接跳转」。因此这里在 split button 之上叠一层**透明的右侧点击区**
/// （Stack + Positioned.fill 右半），用命中优先级拦截尾段的点击并直达目标页。
/// 好处是保留原生 split 的视觉与主段行为，且不需要用户点两次。
class SectionSplitEntry extends StatefulWidget {
  const SectionSplitEntry({
    super.key,
    required this.onPlayAll,
    required this.onOpenAll,
    this.playAllLabel = '播放全部',
    this.openAllLabel = '查看全部',
  });

  /// 左半：从第一首开始播放该区块的全部内容。
  final VoidCallback onPlayAll;

  /// 右半：进入原 `›` 指向的详情页（单击直达）。
  final VoidCallback onOpenAll;

  final String playAllLabel;
  final String openAllLabel;

  @override
  State<SectionSplitEntry> createState() => _SectionSplitEntryState();
}

class _SectionSplitEntryState extends State<SectionSplitEntry> {
  /// 尾段（右侧）在整颗按钮里的宽度占比。
  ///
  /// `M3ESplitButton` 的尾段宽度由 token 固定（约一个图标 + 内边距，xs 档
  /// 约 40dp），不是等分。这里按「固定窄尾段」覆盖：从右侧量出该宽度，
  /// 叠一层同宽点击区，其余仍归主段。
  static const double _trailingWidth = 44.0;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Stack(
      children: [
        M3ESplitButton<_SectionEntryAction>(
          label: widget.playAllLabel,
          leadingIcon: Icons.play_arrow,
          size: M3EButtonSize.xs,
          shape: M3EButtonShape.round,
          trailingAlignment:
              M3ESplitButtonTrailingAlignment.geometricCenter,
          trailingTooltip: widget.openAllLabel,
          items: [
            M3ESplitButtonItem(
              value: _SectionEntryAction.openAll,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.chevron_right, size: 20),
                  const SizedBox(width: AppSpacing.sm),
                  Text(widget.openAllLabel),
                ],
              ),
            ),
          ],
          onPressed: () {
            AppHaptics.click(HapticCategory.listItem);
            widget.onPlayAll();
          },
          onSelected: (action) {
            AppHaptics.click(HapticCategory.listItem);
            if (action == _SectionEntryAction.openAll) widget.onOpenAll();
          },
          decoration: M3ESplitButtonDecoration(
            backgroundColor: WidgetStatePropertyAll<Color>(
              cs.secondaryContainer,
            ),
            foregroundColor: WidgetStatePropertyAll<Color>(
              cs.onSecondaryContainer,
            ),
            trailingBackgroundColor: cs.secondaryContainer,
            trailingForegroundColor: cs.onSecondaryContainer,
          ),
        ),
        // 尾部透明点击区：单击直达详情页，不弹菜单。
        //
        // 只叠一层透明命中区，**不接管图标**：原生尾段的 chevron 保持原样
        // 显示（上一版自绘「向右箭头」时把原生尾段压成 0 宽，导致主段文字
        // 扩到右边缘、和自绘箭头重叠，已回退）。
        Positioned(
          top: 0,
          bottom: 0,
          right: 0,
          width: _trailingWidth,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                AppHaptics.click(HapticCategory.listItem);
                widget.onOpenAll();
              },
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ],
    );
  }
}

ColorScheme colorSchemeOf(BuildContext context) => Theme.of(context).colorScheme;

/// 区块入口的两个动作。
enum _SectionEntryAction { openAll }
