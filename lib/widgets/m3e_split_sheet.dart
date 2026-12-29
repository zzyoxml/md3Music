import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import '../core/build_flags.dart';
import '../core/glass/glass_mode.dart';
import '../core/theme/app_dimens.dart';
import 'glass/glass_controls.dart';

/// 让 [M3ESplitButton] 的尾段展开**弹簧锚定菜单**（m3e 默认的
/// `SplitButtonMenuStyle.popup`）。
///
/// ## 为什么是 popup 而不是底部弹层
/// 库的 `bottomSheet` 分支内部直调 `showModalBottomSheet`：外框恒为普通
/// Material 面板（**没有注入点**换 prism 玻璃）、不做悬浮播放胶囊的底部避让，
/// 而且在顶栏这种位置会盖住整屏、与「点一下尾段选个动作」的轻量语义不匹配。
/// popup 从尾段就地展开，是 split button 的原生形态，也与仓内
/// `M3ESortButton` 玻璃菜单的观感同类。
///
/// ## 两条库限制（改之前先读）
/// 1. **不是玻璃**：popup 面板由库内 `_split_button_popup.dart` 自绘，配色只能
///    通过 [M3ESplitButtonPopupDecoration] 指定，接不进 prism。玻璃态下若要
///    完全玻璃化的菜单，按 `M3ESortButton` 的先例自建触发钮 + prism 锚定菜单。
/// 2. **菜单项不画选中勾选**：`M3ESplitButton.selectedValue` 只影响高亮底色
///    （[M3ESplitButtonPopupDecoration.selectedColor]），不画勾。
///
/// TV 构建下库的 popup 走键盘焦点作用域（`callerFocusNode`），条目本身仍是
/// `InkWell`，不画 `TvFocusHighlight`。[SplitPlayAllEntry] 因此在 TV 下整体
/// 退回图标钮，不依赖本工厂。
///
/// 配色与圆角对齐全局菜单语汇：面板取 `surfaceContainerHigh`（与 M3 菜单容器
/// 同档）、[AppRadius.md] 圆角、`elevation 3` 与 `popupMenuTheme` 同量级。
M3ESplitButtonDecoration splitMenuDecoration(
  BuildContext context, {
  Widget? title,
}) {
  final cs = Theme.of(context).colorScheme;
  return M3ESplitButtonDecoration(
    // popup 是库的默认分支，显式写出便于日后翻查。
    menuStyle: SplitButtonMenuStyle.popup,
    // 主段与尾段同色：分体钮在顶栏/操作行里是一整颗，靠间隙与圆角分隔，
    // 不靠色差（与 m3e 的 split 规范一致）。
    backgroundColor: WidgetStatePropertyAll<Color>(cs.secondaryContainer),
    foregroundColor: WidgetStatePropertyAll<Color>(cs.onSecondaryContainer),
    trailingBackgroundColor: cs.secondaryContainer,
    trailingForegroundColor: cs.onSecondaryContainer,
    menuBackgroundColor: cs.surfaceContainerHigh,
    menuForegroundColor: cs.onSurface,
    popupDecoration: M3ESplitButtonPopupDecoration(
      backgroundColor: cs.surfaceContainerHigh,
      borderRadius: AppRadius.mdAll,
      elevation: 3,
      // 尾段是一个窄箭头，菜单从它正下方略偏出，不与按钮贴死。
      offset: const Offset(0, 6),
      // 单条动作文案（如「随机播放」）用 160 足够，避免面板横向过宽。
      minWidth: 160,
      maxWidth: 240,
    ),
  );
}

/// 菜单里的一个动作项：图标 + 文案，与仓内其它菜单条目的行规格一致。
///
/// 必须拼成 [Row] 再交给 [M3ESplitButtonItem.child]：库对 `IconData` 类型的
/// child 有专门分支，会把图标**和它的 `toString()`** 一起画出来
/// （`IconData(U+0E5C7)`），直接传图标会多出一串乱码。
Widget splitMenuAction({
  required BuildContext context,
  required IconData icon,
  required String label,
}) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 20, color: Theme.of(context).colorScheme.onSurface),
      Gap(AppSpacing.md),
      Text(label),
    ],
  );
}

/// 顶栏播放入口里的一个附加动作（尾段菜单项）。
class SplitEntryAction {
  const SplitEntryAction({
    required this.value,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  /// [M3ESplitButtonItem.value]。
  final String value;

  /// 菜单项与图标钮共用同一枚图标。
  final IconData icon;

  /// 文案（玻璃/TV 模态下并入 tooltip）。
  final String label;

  final VoidCallback onTap;
}

/// 顶栏里的「播放全部 + 附加动作」入口：按三种模态各走各的形态。
///
/// 顶栏是个特殊位置，不能无脑塞 [M3ESplitButton]：
/// - **玻璃开**：顶栏按钮是 prism 正圆玻璃（[AppIconButton]），塞一颗 Material
///   实心分体钮会当场破坏玻璃语汇；
/// - **TV**：库的菜单条目不画 `TvFocusHighlight`，遥控下焦点框可能不可见。
///
/// 这两种模态**退回一排正圆图标钮**（播放全部 + 每个动作各一枚），动作一个
/// 不少；普通模态才换成 split + 弹簧锚定菜单（[splitMenuDecoration]），此时
/// 「播放全部」仍是主段单击直达（零额外点击），追加的动作收在尾段菜单里。
class SplitPlayAllEntry extends StatelessWidget {
  const SplitPlayAllEntry({
    super.key,
    required this.onPlayAll,
    this.actions = const [],
    this.label = '播放全部',
  });

  /// 主段：从第一首起播当前列表。
  final VoidCallback onPlayAll;

  /// 尾段菜单里的附加动作；为空时退化成单颗播放钮。
  final List<SplitEntryAction> actions;

  /// 主段文案（玻璃/TV 模态下只作 tooltip）。
  final String label;

  @override
  Widget build(BuildContext context) {
    if (kTvBuild || (kLiquidGlassSupported && kLiquidGlassEnabled.value)) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIconButton(
            icon: const Icon(Icons.play_arrow),
            tooltip: label,
            onPressed: onPlayAll,
          ),
          for (final action in actions)
            AppIconButton(
              icon: Icon(action.icon),
              tooltip: action.label,
              onPressed: action.onTap,
            ),
        ],
      );
    }

    if (actions.isEmpty) {
      return AppIconButton(
        icon: const Icon(Icons.play_arrow),
        tooltip: label,
        onPressed: onPlayAll,
      );
    }

    return M3ESplitButton<String>(
      // 主段只留图标，不写「播放全部」文字：顶栏里文字会把分体钮撑得过宽，
      // 与旁边的正圆图标钮不成比例。label 仍传给 leadingTooltip（悬停/读屏
      // 有完整描述），不丢无障碍信息。
      //
      // 库的 `_LeadingContent` 在 label 为 null 时走「纯图标块」分支
      // （split_button.dart:1282），宽度收成一个图标位。
      leadingIcon: Icons.play_arrow,
      size: M3EButtonSize.sm,
      leadingTooltip: label,
      decoration: splitMenuDecoration(context),
      items: [
        for (final action in actions)
          M3ESplitButtonItem(
            value: action.value,
            child: splitMenuAction(
              context: context,
              icon: action.icon,
              label: action.label,
            ),
          ),
      ],
      onPressed: onPlayAll,
      onSelected: (value) {
        for (final action in actions) {
          if (action.value == value) {
            action.onTap();
            return;
          }
        }
      },
    );
  }
}
