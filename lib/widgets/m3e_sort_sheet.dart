import 'package:dpad/dpad.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:prism_ui/prism_ui.dart' as prism;

import '../core/build_flags.dart';
import '../core/theme/app_dimens.dart';
import 'glass/glass_controls.dart';
import 'glass/glass_dropdown.dart';
import 'glass/glass_sheet.dart';

/// 一个排序选项：值 + 显示文本。
typedef M3ESortOption<T> = ({T value, String label});

/// 顶栏排序触发器：外观是一个图标，点一下 M3E 下拉面板就在图标下方就近展开。
///
/// 交互与原 PopupMenu 一致（但少了一次点击）：
/// - 点未选中的项 → 切换排序项（[onPicked] 的 repeated 为 false）
/// - 再次点当前项 → M3E 单选会把当前项取消选中，回调收到空列表，
///   这里映射为切换升/降序（[onPicked] 的 repeated 为 true）
///
/// ## 为什么要用 [OverflowBox] 撑宽
/// `M3EDropdownMenu` 的面板宽度**硬绑定字段宽度**（内部是
/// `SizedBox(width: 字段渲染宽度)`），而字段本身又是拉起/收起面板的唯一触发器
/// （外点关闭层会主动跳过落在字段范围内的点击，所以「隐藏的 0 尺寸字段 + 旁边放
/// 一个 IconButton」会导致点第二次收不起来）。于是这里让字段的真实渲染宽度 =
/// [panelWidth]（够放条目文字），再用 [OverflowBox] 把它塞回顶栏一个图标位。
/// 多出来的宽度从左侧溢出，悬停时显示高亮，但不可点（[OverflowBox]
/// 只对自身尺寸范围做命中测试），图标（[M3EDropdownFieldStyle.suffixIcon]）
/// 正好落在图标位中心，顶栏排布与原来的 IconButton 完全一致。
class M3ESortButton<T> extends StatefulWidget {
  /// Tooltip 文案，同时用作字段的无障碍标签。
  final String tooltip;

  /// 触发器图标。
  final IconData icon;

  /// 下拉字段及面板宽度，也决定悬停高亮向左延伸的范围。
  ///
  /// 仅非玻璃分支使用：玻璃分支的面板由 prism 锚定菜单按内容宽度自排
  /// （min 160 / max 280），不再绑定字段宽度。
  final double panelWidth;

  /// 排序选项（值 + 显示文本）。
  final List<M3ESortOption<T>> options;

  /// 当前生效的排序项，必须能在 [options] 中找到。
  final T current;

  /// 当前是否正序；null 表示该入口只做筛选、没有方向概念（如 MV 分类），
  /// 此时面板不显示方向切换。
  final bool? ascending;

  /// 选中排序字段回调（再点当前项不动作）。
  final ValueChanged<T> onPicked;

  /// 方向切换回调（点面板底部的「正序 / 倒序」分段控件）；[ascending] 非 null 时必传。
  final ValueChanged<bool>? onDirectionChanged;

  /// 液态玻璃模式下触发器换成正圆玻璃按钮（与相邻 AppIconButton 同一套），
  /// 展开面板换成 prism 锚定玻璃菜单（见 [_buildGlassButton]）。
  /// 默认 false，非顶栏场景（本地音乐页工具栏等）保持原样。
  final bool glass;

  /// TV 下是否使用圆角方形按钮底（与 `TvDetailIconButton` 同规格）：
  /// 歌单详情左栏工具栏里的排序入口需要圆角矩形包裹；默认 false 保持
  /// 播放列表顶栏等既有裸图标按钮外观。
  final bool tvToolbarStyle;

  const M3ESortButton({
    super.key,
    this.tooltip = '排序',
    this.icon = Icons.sort,
    this.panelWidth = 220,
    required this.options,
    required this.current,
    this.ascending,
    required this.onPicked,
    this.onDirectionChanged,
    this.glass = false,
    this.tvToolbarStyle = false,
  });

  @override
  State<M3ESortButton<T>> createState() => _M3ESortButtonState<T>();
}

class _M3ESortButtonState<T> extends State<M3ESortButton<T>> {
  /// 在顶栏里实际占位的尺寸：与 IconButton 的 48×48 一致，前后图标不位移。
  static const double _slot = 48;

  late final M3EDropdownController<T> _controller;

  /// 玻璃菜单里「当前方向」的本地真值，null 表示还没被用户改过。
  ///
  /// 为什么玻璃分支要自己存一份：菜单是独立路由（`AnchoredPopupRoute`），
  /// 父级 `setState` 重建的是**字段**那棵树，已推入的路由内容不会跟着重建。
  /// 若勾选直接读 `widget.ascending`，点「倒序」后菜单里仍会按旧值画，
  /// 出现「正序/倒序同时勾选」。所以点按后先写本地真值、再让菜单自身
  /// `setState` 重建一次。
  ///
  /// 非 null 时优先于 [M3ESortButton.ascending]；父级把方向改回来时
  /// `didUpdateWidget` 会清空它，避免本地值长期盖住外部真值。
  bool? _glassAscending;

  /// 当前生效的方向：本地真值优先，否则跟随 widget。
  bool get _effectiveAscending => _glassAscending ?? widget.ascending ?? true;

  @override
  void initState() {
    super.initState();
    _controller = M3EDropdownController<T>();
  }

  @override
  void didUpdateWidget(covariant M3ESortButton<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 外部真值变了（父级 setState / 播放器侧回调）→ 丢掉本地覆盖，
    // 否则玻璃菜单的勾选会与其它入口（TV 弹层、非玻璃面板）不一致。
    if (widget.ascending != oldWidget.ascending) {
      _glassAscending = null;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 选择变化回调。
  ///
  /// 上游只在挂载（或换 controller）时登记该回调一次，所以这里必须读
  /// `widget.xxx` 取实时值，不能捕获 build 时的局部变量。
  void _handleSelectionChanged(List<M3EDropdownItem<T>> selected) {
    if (selected.isEmpty) {
      // 再点当前项：单选下当前项被取消选中 → 空列表。方向已改由面板
      // 底部的分段控件切换，这里只重建一次把高亮回灌到当前项。
      setState(() {});
      return;
    }
    final value = selected.first.value;
    if (value == widget.current) {
      // 回调值与组件声明的当前值一致：这是上游 setItems 的回灌
      // （父级每次重建都会经 didUpdateWidget → setItems 触发一次），
      // 不是用户操作，必须忽略。
      return;
    }
    widget.onPicked(value);
  }

  /// 图标取色：与相邻 IconButton 的规则保持一致。
  ///
  /// IconButton 的规则是「环境 IconTheme 有非默认色就用它（顶栏里就是 AppBar
  /// 注入的 foregroundColor），否则回落到 onSurfaceVariant」；裸 Icon 直接用
  /// 环境色，在非顶栏场景（如本地音乐页的工具栏）会比相邻 IconButton 偏黑。
  Color _iconColor(BuildContext context) {
    final theme = Theme.of(context);
    final ambient = IconTheme.of(context).color;
    final isDefaultAmbient = ambient == null ||
        ambient ==
            (theme.brightness == Brightness.dark
                ? Colors.white
                : Colors.black87);
    return isDefaultAmbient ? theme.colorScheme.onSurfaceVariant : ambient;
  }

  /// tv: 遥控下的排序选择弹层，替代触屏用的 [M3EDropdownMenu]。
  ///
  /// 为什么 TV 不能沿用下拉（2026-10-04：歌单页焦点被右上角排序下拉"捕获"，
  /// 其它功能全部选不中）：
  /// 1. 字段是 `Focus(onKeyEvent: …)`，把 ↑/↓/Enter/Space **全部** 判为
  ///    handled（m3e_core `m3e_dropdown_menu.dart:390`）—— 焦点一旦落到排序
  ///    按钮上，方向键就被吞掉，只能靠左右键逃出去；
  /// 2. 面板条目是 `GestureDetector` + `onTap`，不带焦点节点，就算把面板
  ///    拉开了遥控也选不中任何一项。
  ///
  /// 故 TV 构建换成底部弹层，每行一个 [DpadFocusable]：OK 选排序项；
  /// 方向切换用与触屏面板同款的「正序 / 倒序」分段控件。
  Future<void> _openTvSortPicker() async {
    await showGlassM3EModalSheet<void>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        // 弹层底是 material_ui 的 Material，下面的行是 flutter/material 的
        // ListTile：同名不同型的 Material 匹配不上，必须自带一层（AGENTS §4.13），
        // 否则 TV 上打开排序弹层会顶出「此处内容加载出错」。
        return Material(
          type: MaterialType.transparency,
          child: SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    widget.tooltip,
                    style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                for (var i = 0; i < widget.options.length; i++)
                  DpadFocusable(
                    // 弹层首项自动聚焦：一打开就看得见焦点在哪
                    autofocus: i == 0,
                    debugLabel: 'sort_option_$i',
                    onSelect: () {
                      Navigator.pop(ctx);
                      widget.onPicked(widget.options[i].value);
                    },
                    child: ListTile(
                      title: Text(widget.options[i].label),
                      trailing: widget.options[i].value == widget.current
                          ? Icon(Icons.check, color: cs.primary)
                          : null,
                    ),
                  ),
                if (widget.ascending != null) ...[
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    child: _SortDirectionToggle(
                      ascending: widget.ascending!,
                      onChanged: widget.onDirectionChanged!,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // tv: 触屏的下拉在遥控下会吞掉方向键（见 [_openTvSortPicker] 的说明），
    // 这里换成同外观的图标按钮 + 可聚焦弹层。
    if (kTvBuild) {
      if (widget.tvToolbarStyle) {
        final cs = Theme.of(context).colorScheme;
        return DpadFocusable(
          debugLabel: 'sort_button',
          semanticLabel: widget.tooltip,
          onSelect: _openTvSortPicker,
          builder: (context, state, child) => AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: state.focused ? cs.primary : Colors.transparent,
                width: 2,
              ),
            ),
            child: Icon(widget.icon, size: 20, color: _iconColor(context)),
          ),
          child: const SizedBox.shrink(),
        );
      }
      return DpadFocusable(
        debugLabel: 'sort_button',
        onSelect: _openTvSortPicker,
        child: SizedBox(
          width: _slot,
          height: _slot,
          child: Icon(widget.icon, size: 24, color: _iconColor(context)),
        ),
      );
    }
    // 玻璃分支：字段换成与相邻顶栏按钮同款的正圆玻璃 AppIconButton（由
    // [GlassDropdownMenu] 的 fieldBuilder 提供、点击即开菜单），面板换成
    // prism 锚定玻璃菜单。**不再**复用 M3EDropdownMenu：它的面板是库内
    // OverlayPortal 私有实现、外框恒为实色 Material，无法注入玻璃。
    if (widget.glass) {
      return GlassDropdownMenu<T>(
        items: [
          for (final option in widget.options)
            M3EDropdownItem<T>(
              label: option.label,
              value: option.value,
              selected: option.value == widget.current,
            ),
        ],
        // 契约与 M3E 分支一致：再点当前项不动作（M3E 那边是回传空列表，
        // 由 _handleSelectionChanged 早退；这里在源头判掉）。
        onPicked: (picked) {
          if (picked.value == widget.current) return;
          widget.onPicked(picked.value);
        },
        footerItemsBuilder: widget.ascending == null
            ? null
            : (context, refresh) => _buildGlassDirectionItems(
                  ascending: _effectiveAscending,
                  onChanged: (ascending) {
                    // 先写本地真值，**再**让菜单自身重建：菜单是独立路由，
                    // 父级 setState 不重建它（否则勾选停在旧值上，
                    // 出现「正序/倒序同时勾选」，见 _glassAscending 注释）。
                    setState(() => _glassAscending = ascending);
                    refresh();
                    widget.onDirectionChanged!(ascending);
                  },
                ),
        // 视觉触发器：正圆玻璃图标钮。AppIconButton 自带按压形变与 Tooltip，
        // 这里只把点击接到 open 上，不再另包手势（见 GlassDropdownMenu.build）。
        fieldBuilder: (context, open) => AppIconButton(
          onPressed: open,
          icon: Icon(widget.icon, color: _iconColor(context)),
          tooltip: widget.tooltip,
        ),
      );
    }

    // 非玻璃（触屏）：逐像素沿用原实现 —— M3EDropdownMenu 用透明字段做锚点，
    // 面板宽度 / 展开收起 / 外点关闭都由它负责；图标由 suffixIcon 提供。
    final dropdown = M3EDropdownMenu<T>(
      controller: _controller,
      items: [
        for (final option in widget.options)
          M3EDropdownItem<T>(
            label: option.label,
            value: option.value,
            selected: option.value == widget.current,
          ),
      ],
      singleSelect: true,
      showChipAnimation: false,
      // 外层 20 = 条目外角 12 + 列表内边距 8，同心圆（默认 28 过大）
      containerRadius: AppRadius.dropdownPanel,
      // 面板底部独立分组：「正序 | 倒序」分段控件，与上方字段条目区分
      dropdownStyle: M3EDropdownStyle(
        footer: widget.ascending == null
            ? null
            : _SortDirectionFooter(
                ascending: widget.ascending!,
                onChanged: widget.onDirectionChanged!,
              ),
      ),
      onSelectionChanged: _handleSelectionChanged,
      // 字段里不显示任何文字，外观只由 suffixIcon 提供
      selectedItemBuilder: (_) => const SizedBox.shrink(),
      fieldStyle: M3EDropdownFieldStyle(
        hintText: widget.tooltip,
        backgroundColor: Colors.transparent,
        // 使用黑色低透明度高亮；组件内部按交互状态重新设置 alpha。
        foregroundColor: Colors.transparent,
        border: BorderSide.none,
        focusedBorder: BorderSide.none,
        // 字段比图标位宽，键盘聚焦时的高亮环同样不需要
        focusRingWidth: 0,
        showArrow: false,
        // 用 suffixIcon 而非 prefixIcon：字段比图标位宽，
        // 只有右端对齐时图标才会落在图标位正中心
        suffixIcon: Icon(
          widget.icon,
          size: 24,
          color: _iconColor(context),
        ),
        // 排序图标不该随面板开合旋转
        animateSuffixIcon: false,
        // 12 内边距 + 24 图标 = 48，与图标位等高，图标垂直居中
        padding: const EdgeInsets.all(12),
      ),
    );

    return Tooltip(
      message: widget.tooltip,
      child: SizedBox(
        width: _slot,
        height: _slot,
        child: OverflowBox(
          // 只放开宽度，字段与下拉面板共用宽度。
          minWidth: widget.panelWidth,
          maxWidth: widget.panelWidth,
          minHeight: _slot,
          maxHeight: _slot,
          // 字段与图标位右对齐：图标留在图标位内，多出的宽度从左侧溢出
          alignment: Alignment.centerRight,
          child: dropdown,
        ),
      ),
    );
  }
}

/// 玻璃菜单里「正序 / 倒序」的条目：独立分区 + 两行，勾选表示当前方向。
///
/// 为什么不用原来的分段控件（[_SortDirectionToggle]）：那是 M3E 面板 footer 里
/// 的一个自绘容器，塞进 prism 菜单后要么放弃 prism 的行按压/滚动/勾选语汇，
/// 要么自己再拼一层玻璃卡片 —— 后者等于重写 [prism.PopupMenu]。改成两行
/// `keepsOpen` 条目后行为等价（点方向**不关菜单**，见 prism `_toggle`）。
///
/// ## 互斥为什么必须靠「每次重建新实例」
/// prism 的勾选是**异或**算出来的：
/// ```dart
/// bool _isChecked(item) => (item.checked ?? false) != _toggled.contains(item);
/// ```
/// `keepsOpen` 行点一次就会被加进 `_toggled`（按对象同一性）。
/// 若复用同一个 [prism.PopupMenuItem] 实例，点「倒序」会把它从
/// `checked: false` 翻成 true，而未被点的「正序」仍是 `checked: true` ——
/// **两项同时显示为勾选**，单选语义被破坏。
///
/// 因此本函数每次调用都**构造新实例**：新实例永远不在 `_toggled` 里，
/// `_isChecked` 退化为直接等于 `checked`，互斥由「恰好一个 true」保证。
/// 配合 [GlassDropdownFooterBuilder] 传入的 `refresh`：点按后先用新方向值
/// 重建菜单，勾选才会立刻回正（菜单是独立路由，父级 setState 不重建它）。
List<prism.PopupMenuItem> _buildGlassDirectionItems({
  required bool ascending,
  required ValueChanged<bool> onChanged,
}) {
  return [
    prism.PopupMenuItem(
      label: '正序',
      checked: ascending,
      // section 挂在**分区首行**上：prism 在该行前画分隔线 + 分区标题
      // （popup.dart `_buildContent` 的 `items[index].section` 分支）。
      section: const prism.PopupMenuSection(title: '排序方向'),
      // keepsOpen：点完不关菜单，与原来分段控件「面板保持打开」一致。
      keepsOpen: true,
      onPressed: () {
        // 已经是当前方向就不下发：避免父级无意义重建，也避免把
        // prism 的 `_toggled` 用在一个不会改变数据的点按上。
        if (ascending) return;
        onChanged(true);
      },
    ),
    prism.PopupMenuItem(
      label: '倒序',
      checked: !ascending,
      keepsOpen: true,
      onPressed: () {
        if (!ascending) return;
        onChanged(false);
      },
    ),
  ];
}

/// 下拉面板底部的方向切换区：细分隔线 + 「正序 | 倒序」分段控件，
/// 与上方字段条目列表分组区分；点选只切方向，面板保持打开。
class _SortDirectionFooter extends StatelessWidget {
  final bool ascending;
  final ValueChanged<bool> onChanged;

  const _SortDirectionFooter({required this.ascending, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.5)),
          const SizedBox(height: 8),
          _SortDirectionToggle(ascending: ascending, onChanged: onChanged),
        ],
      ),
    );
  }
}

/// 「正序 | 倒序」分段控件：带方向箭头图标，触屏面板与 TV 弹层共用。
class _SortDirectionToggle extends StatelessWidget {
  final bool ascending;
  final ValueChanged<bool> onChanged;

  const _SortDirectionToggle({required this.ascending, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return M3EToggleButtonGroup(
            actions: const [
              M3EToggleButtonGroupAction(
                icon: Icon(Icons.arrow_upward_rounded),
                label: Text('正序'),
              ),
              M3EToggleButtonGroupAction(
                icon: Icon(Icons.arrow_downward_rounded),
                label: Text('倒序'),
              ),
            ],
            size: M3EButtonSize.xs,
            density: M3EButtonGroupDensity.compact,
            style: M3EButtonStyle.outlined,
            selectedIndex: ascending ? 0 : 1,
            onSelectedIndexChanged: (index) {
              if (index == null) return;
              onChanged(index == 0);
            },
          );
  }
}
