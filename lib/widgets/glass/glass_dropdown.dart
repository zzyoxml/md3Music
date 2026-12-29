import 'dart:async';

import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../core/glass/glass_mode.dart';
import '../../core/glass/glass_style.dart';
import '../../core/navigation/back_intent.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/theme/ios_motion.dart';

/// 液态玻璃下拉：字段是 prism 玻璃胶囊，展开是 prism 锚定玻璃菜单。
///
/// ## 为什么不能直接复用 [M3EDropdownMenu]
/// M3E 的面板是库内 `OverlayPortal` 私有实现（`m3e_dropdown_menu.dart` 的
/// `_buildOverlay` / `_buildDropdownPanel`）：外框恒是
/// `Material(elevation: 3, color: surfaceContainer)`，`containerRadius` 只改
/// 圆角、改不了材质，也没有任何 builder 注入点。所以玻璃态只能**自建一层**
/// 字段 + 面板，非玻璃态原样保留 M3E（判定见 [glassDropdownOn]）。
///
/// ## 面板为什么用 prism 的锚定菜单
/// prism 的 [prism.AnchoredPopupRoute] 已经把「从锚点长出玻璃、形变扩散、
/// 按压可滑动换行、外点/Esc 关闭、超出屏高自动上翻」这一整套做完了，
/// 视觉语汇与仓内其它玻璃件（顶栏按钮、底部弹层、弹窗）同源。自己拼
/// `LiquidGlass` + `CustomSingleChildLayout` 只会重写一遍且丢掉这些行为。
///
/// ## 关闭动画为什么是「回缩淡出」而非「飞回控件」
/// `AnchoredPopupRoute` 的「飞回控件」形态需要 `sourceImage`（对锚点控件截
/// 图后在面板里重绘）。下拉字段本身是半透明玻璃，截图重绘会把它当不透明面
/// 片塞进面板，反而更假；故不传 `sourceImage`，走库内 `_shrinkDuration`
/// 的缩放淡出分支（见 popup.dart 的 `reverseTransitionDuration`）。
///
/// ## 为什么过渡层要单独套一层 prism 主题
/// 「从字段长出玻璃」这段形变（platter）的配色由库内 `_buildPopup` 用
/// **route 自己的 context** 现算：`LiquidGlassStyle.regular(colorScheme)` →
/// `menu(colorScheme)`（popup.dart:335-370）。该 context 位于本组件 builder
/// 里的 `prism.Theme` **之外**，取不到主题时会回落库的默认**浅色**配色 ——
/// 深色模式下 platter 于是变成浅色档的奶白玻璃（`0x8AFDFDFD` + 正对比度），
/// 直到落定后卡片（在 `prism.Theme` 内）才变深，展开过程一闪发白。
/// 只在 `buildPage` 里包 `prism.Theme` 挡不住这一层（`buildPage` 产物是
/// `buildTransitions` 的 child，形变由外层绘制），所以必须把主题包在
/// `buildTransitions` 传给父类的那一层。库的 0.1.3 与 master 该段代码与此处
/// 完全一致，升级不解决，也不存在玻璃样式注入口。
bool glassDropdownOn() => kLiquidGlassSupported && kLiquidGlassEnabled.value;

/// 弹层过渡层主题的定位 key：供回归用例断言形状层取到的明暗档，
/// 不参与布局与绘制。
@visibleForTesting
const Key glassPopupRouteThemeKey = ValueKey<String>('glass-popup-route-theme');

/// 把 prism 主题补到**过渡层**的锚定弹层。
///
/// 只覆盖 `buildTransitions` 的入口上下文，动画、玻璃、阴影全部仍由
/// [prism.AnchoredPopupRoute] 自己绘制（不改库、不重写形变）。
class _GlassAnchoredPopupRoute<T> extends prism.AnchoredPopupRoute<T>
    implements PredictiveBackDisabled {
  _GlassAnchoredPopupRoute({
    required this.themeData,
    required super.builder,
    required super.anchorOf,
    required super.barrierLabel,
    super.placement,
    super.elevated,
    super.sourceColor,
  });

  /// 开菜单时在**调用方**上下文推导一次并缓存。
  ///
  /// 不在 build 里现算的理由有二：调用方上下文在 route 里拿不到；且
  /// `prism.ThemeData` 未实现 `==`，每次重建都会让整棵弹层子树重挂。
  final prism.ThemeData themeData;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // 弹层恒为标准档：把质量档钉在 standard，形变层（`_buildPopup` 的
    // `coarse` 读数）走标准路径。菜单面用的库内 regular/menu 预设本就不含
    // haze/dispersion，各档渲染一致，无需再换样式。
    // 宿主捕获档位仍在 app 级 Scope 上，嵌套这层改变不了它（见
    // glass_style.dart 的 GlassPopupStandardScope 注释），但库内这个
    // widget 级读数只认最近的 Scope。
    return prism.LiquidGlassScope(
      enabled: true,
      quality: prism.LiquidGlassQuality.standard,
      child: prism.Theme(
        key: glassPopupRouteThemeKey,
        data: themeData,
        // Builder 让父类拿到位于 prism.Theme 之下的 context —— 正是
        // `_buildPopup` 取配色算 platter 玻璃的那一处。
        child: Builder(
          builder: (ctx) =>
              super.buildTransitions(ctx, animation, secondaryAnimation, child),
        ),
      ),
    );
  }
}

/// 菜单尾部附加条目构造器。
///
/// [refresh] 让菜单内容立即重建（面板是独立路由，父级重建不会顺带刷新它）。
/// 每次重建必须返回**新构造**的 [prism.PopupMenuItem]：prism 用
/// `_toggled` 集合（按对象同一性）记录 `keepsOpen` 行的勾选翻转，
/// 复用旧实例会让勾选停在点按之前的状态。
typedef GlassDropdownFooterBuilder =
    List<prism.PopupMenuItem> Function(
      BuildContext context,
      VoidCallback refresh,
    );

/// 自定义触发器外观；[open] 由调用方接到触发手势上。
typedef GlassDropdownFieldBuilder =
    Widget Function(BuildContext context, VoidCallback open);

/// 玻璃下拉本体：默认画玻璃胶囊字段，也可由 [fieldBuilder] 完全自定义
/// （顶栏排序按钮把触发器做成正圆玻璃图标钮）。
class GlassDropdownMenu<T> extends StatefulWidget {
  /// 条目。语义与 [M3EDropdownMenu] 一致：[M3EDropdownItem.selected] 即当前值。
  final List<M3EDropdownItem<T>> items;

  /// 选中回调，**只回传被点中的那一条**（不做 M3E 的「空列表 = 取消选中」
  /// 语义转换，那层契约由 [TvDropdownMenu] 承担）。
  final ValueChanged<M3EDropdownItem<T>>? onPicked;

  /// 字段样式。玻璃态只取文案、内距、边距与前景色；背景/边框由玻璃取代。
  final M3EDropdownFieldStyle fieldStyle;

  /// 是否可用。false 时不推路由，字段按 alpha 灰显。
  ///
  /// 刻意**不套** [Opacity]：`OpacityLayer(alpha < 255)` 会被 prism 判为离屏
  /// 场景，玻璃采样不到正确背景、整颗变灰块（同 `glass_controls.dart`
  /// 里 `GlassCircleButton` 的既有结论）。
  final bool enabled;

  /// 自定义触发器外观；null 走默认玻璃胶囊。
  final GlassDropdownFieldBuilder? fieldBuilder;

  /// 菜单尾部附加条目（如排序按钮的「正序 / 倒序」分区）。
  final GlassDropdownFooterBuilder? footerItemsBuilder;

  /// 默认字段的圆角。与 [M3EDropdownMenu.containerRadius] 同档，
  /// 默认取 [AppRadius.dropdownPanel]（20 = 条目外角 12 + 列表内边距 8）。
  final double fieldRadius;

  /// 字段是否也走玻璃。默认 true（字段与面板同为玻璃）。
  ///
  /// 设 false 时字段逐像素沿用 M3E 外观（实色 `surfaceContainer` + 边框 +
  /// `fieldStyle` 全参数），**只有展开的面板是玻璃**。用于「按钮保持原风格、
  /// 展开项换新样式」的场合（full player 评论页范围筛选）。
  ///
  /// 为什么不在调用方直接拼「M3E 字段 + 玻璃面板」：M3E 面板是库内私有实现、
  /// 无法注入玻璃，字段与面板必须成对替换；所以要「字段不变」只能由本组件
  /// 自己把 M3E 的字段外观复刻过来。
  final bool glassField;

  const GlassDropdownMenu({
    super.key,
    required this.items,
    this.onPicked,
    this.fieldStyle = const M3EDropdownFieldStyle(),
    this.enabled = true,
    this.fieldBuilder,
    this.footerItemsBuilder,
    this.fieldRadius = AppRadius.dropdownPanel,
    this.glassField = true,
  });

  @override
  State<GlassDropdownMenu<T>> createState() => _GlassDropdownMenuState<T>();
}

class _GlassDropdownMenuState<T> extends State<GlassDropdownMenu<T>> {
  /// 字段（或自定义触发器）的定位锚点，菜单据此决定从哪儿长出来。
  final GlobalKey _anchorKey = GlobalKey();

  /// 面板是否正开着：只用于箭头翻转，不影响路由生命周期。
  bool _open = false;

  M3EDropdownItem<T>? get _current {
    for (final item in widget.items) {
      if (item.selected) return item;
    }
    return null;
  }

  /// 锚点矩形，坐标系与 `_PopupLayoutDelegate` 一致（navigator 坐标）。
  ///
  /// 写法和 prism `PopupAnchor._sourceRect` 同源：`localToGlobal` 以 navigator
  /// 的 RenderBox 为祖先，否则多一层路由/弹层时会整体偏移。
  Rect? _anchorRect() {
    final box = _anchorKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final navigatorBox =
        Navigator.maybeOf(context)?.context.findRenderObject() as RenderBox?;
    final origin = box.localToGlobal(Offset.zero, ancestor: navigatorBox);
    return origin & box.size;
  }

  void _openMenu() {
    if (!widget.enabled || widget.items.isEmpty || _open) return;

    // 主题 / 字体 / 层级配色一律在**调用方 context** 取：route 的 context 不在
    // prism.Theme 内，就地取会回落库的默认浅色配色（同 glass_dialog /
    // glass_sheet 的既有教训）。
    final themeData = prismThemeDataFrom(context);
    final colorScheme = themeData.colorScheme;
    final navigator = Navigator.of(context);

    final route = _GlassAnchoredPopupRoute<void>(
      // 过渡层（platter 形变）的配色来源，见类文档。
      themeData: themeData,
      // 无遮罩：下拉是「就近展开」的轻弹层，压暗背景会显得比 M3E 面板更重。
      barrierLabel: '关闭',
      // belowPoint = 字段正下方展开；下方空间不足时库内自动上翻
      // （_PopupLayoutDelegate._yBelowPoint）。
      placement: prism.PopupPlacement.belowPoint,
      anchorOf: _anchorRect,
      elevated: prism.ElevatedSurfaceTheme.isIn(context),
      // 字段是玻璃本身：起始填充必须透明，否则面板长出来时会先带一块实色。
      sourceColor: Colors.transparent,
      // 主题由 `_GlassAnchoredPopupRoute.buildTransitions` 统一提供（它包在
      // 形变层之外，卡片与 platter 共用同一份配色）。这里只补层级配色：
      // route 自身 `buildPage` 的 `SurfaceLevel.floatingOf` 仍取自
      // prism.Theme 之外，深色模式会误判成 card。
      builder: (routeContext) => prism.SurfaceScope(
        level: prism.SurfaceLevel.floatingOf(colorScheme),
        child: StatefulBuilder(
          builder: (menuContext, setMenuState) {
            // footer 条目（如排序方向的两行）由调用方在**菜单自己的** context
            // 与 setState 下构造：菜单是独立路由，调用方父级的 setState 不会
            // 重建这里，必须靠 `refresh` 显式触发，否则勾选会停在旧值上。
            //
            // 每次 builder 执行都重新调用 footerItemsBuilder，所以它返回的
            // 必须是**新实例**（见该 typedef 的说明）。
            final footer = widget.footerItemsBuilder?.call(
              menuContext,
              () {
                if (menuContext.mounted) setMenuState(() {});
              },
            );
            return prism.PopupMenu(
              items: [..._menuItems(), ...?footer],
            );
          },
        ),
      ),
    );

    setState(() => _open = true);
    unawaited(
      navigator.push<void>(route).whenComplete(() {
        if (mounted) setState(() => _open = false);
      }),
    );
  }

  /// 排序条目：当前项带勾，禁用项不可点（prism 侧 `onPressed == null`
  /// 即灰显且无停点，见 popup.dart `_buildRow` 的 `enabled`）。
  List<prism.PopupMenuItem> _menuItems() {
    return [
      for (final item in widget.items)
        prism.PopupMenuItem(
          label: item.label,
          checked: item.selected,
          onPressed: item.disabled
              ? null
              : () => widget.onPicked?.call(item),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final trigger =
        widget.fieldBuilder?.call(context, _openMenu) ??
        _buildDefaultField(context);

    // 谁来接管「点击开菜单」：
    // - 自定义触发器（顶栏图标钮）自带按压与命中 → 不包；
    // - 非玻璃字段内部已有 InkWell（要保留 M3E 的 ink 反馈）→ 不包，
    //   否则外层 GestureDetector 与内层 InkWell 会在手势竞技场里抢同一次点击；
    // - 玻璃字段只是一块 glass 面板，自己不吃点击 → 这里包一层。
    final bool needsTap =
        widget.fieldBuilder == null && widget.glassField;

    return RepaintBoundary(
      key: _anchorKey,
      child: needsTap
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.enabled ? _openMenu : null,
              child: trigger,
            )
          : trigger,
    );
  }

  /// 默认字段：玻璃胶囊或 M3E 原样外观（取决于 [GlassDropdownMenu.glassField]）。
  Widget _buildDefaultField(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tt = theme.textTheme;
    final fd = widget.fieldStyle;
    final current = _current;

    // 前景色口径与 M3E 字段一致：显式 foregroundColor 优先，
    // 其次「有值 onSurface / 无值 onSurfaceVariant」。
    final base = fd.foregroundColor ??
        (current != null ? cs.onSurface : cs.onSurfaceVariant);
    final content = widget.enabled
        ? base
        : base.withValues(alpha: 0.38);
    // 显式 transparent 表示「字段不显示任何文字」（本仓 m3e_sort_sheet 早期
    // 的透明锚点手法）；玻璃态下仍要尊重，避免把文案画出来。
    final textStyle = (current != null
            ? fd.selectedTextStyle ?? tt.bodyMedium
            : fd.hintStyle ?? tt.bodyMedium) ??
        tt.bodyMedium!;
    final label = current?.label ?? fd.hintText ?? '';

    Widget trailing;
    if (fd.suffixIcon != null) {
      trailing = fd.suffixIcon!;
    } else if (fd.showArrow) {
      trailing = AnimatedRotation(
        turns: _open ? 0.5 : 0,
        duration: const Duration(milliseconds: 200),
        // 玻璃档走 iOS smooth 弹簧（200ms 与时长一致）；非玻璃保持线性。
        curve: iosGlassGatedCurve(Curves.linear, seconds: 0.2),
        child: Icon(
          Icons.keyboard_arrow_down_rounded,
          color: content,
          size: 24,
        ),
      );
    } else {
      trailing = const SizedBox.shrink();
    }

    final body = Padding(
      padding: fd.padding,
      child: Row(
        children: [
          if (fd.prefixIcon != null) ...[
            fd.prefixIcon!,
            const SizedBox(width: AppSpacing.sm),
          ],
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textStyle.copyWith(color: content),
            ),
          ),
          if (fd.suffixIcon != null || fd.showArrow) ...[
            const SizedBox(width: AppSpacing.sm),
            trailing,
          ],
        ],
      ),
    );

    if (!widget.glassField) {
      return Padding(padding: fd.margin, child: _buildOpaqueField(body, fd));
    }

    return Padding(
      padding: fd.margin,
      child: ValueListenableBuilder<GlassStyleOverrides>(
        // 自定义档拖动参数即时生效；标准 / 极致档下该值被 glassPillStyleOf 忽略。
        valueListenable: kGlassStyleOverrides,
        builder: (context, _, _) {
          // 圆角优先级与 M3E 字段一致：fieldStyle.borderRadius 显式指定时优先，
          // 否则用 containerRadius 同档值（开关切换时圆角不跳变）。
          final radius = fd.borderRadius ??
              BorderRadius.circular(widget.fieldRadius);
          return prismThemed(
            context,
            prism.LiquidGlass(
              style: glassPillStyleOf(context),
              borderRadius: radius,
              child: body,
            ),
          );
        },
      ),
    );
  }

  /// 非玻璃字段：逐像素复刻 M3E `_buildField` 的外观。
  ///
  /// 对照 m3e_core-1.1.5 `m3e_dropdown_menu.dart:952-1048`：`Material`（颜色
  /// =`fieldStyle.backgroundColor ?? surfaceContainer`、圆角=显式 borderRadius
  /// 或 containerRadius、边框=`focusedBorder`（展开）/`border`（收起），
  /// `Clip.antiAlias`）包一层 `InkWell`，按压 / 悬停叠加前景色低透明度高亮，
  /// 内层是同样的 `padding` + 内容行。
  ///
  /// 只复刻**视觉**，不复刻 M3E 的焦点/键盘接线：字段的点击已由外层
  /// [GestureDetector] 接管（点击即开本组件的玻璃菜单），字段自身不需要
  /// 再挂 `onTap`，否则会与 M3E 面板的开合逻辑打架。
  Widget _buildOpaqueField(Widget body, M3EDropdownFieldStyle fd) {
    final cs = Theme.of(context).colorScheme;
    final bg = fd.backgroundColor ?? cs.surfaceContainer;
    // 边框与 M3E 一致：展开时用 focusedBorder，收起时用 border；禁用态不画。
    final border = (widget.enabled
            ? (_open ? (fd.focusedBorder ?? fd.border) : fd.border)
            : null) ??
        BorderSide.none;
    // 圆角优先级同 M3E `_buildEffectiveFieldRadius`：显式 borderRadius 优先，
    // 否则用 containerRadius 同档值（= widget.fieldRadius）。
    final radius =
        fd.borderRadius ?? BorderRadius.circular(widget.fieldRadius);
    final fg = fd.foregroundColor ?? cs.onSurface;

    return Material(
      color: bg,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: radius, side: border),
      child: InkWell(
        splashFactory: fd.splashFactory ?? NoSplash.splashFactory,
        splashColor: fd.splashColor,
        highlightColor: fd.highlightColor,
        overlayColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) {
            return fg.withValues(alpha: 0.10);
          }
          if (states.contains(WidgetState.hovered)) {
            return fg.withValues(alpha: 0.05);
          }
          return Colors.transparent;
        }),
        onTap: widget.enabled ? _openMenu : null,
        child: body,
      ),
    );
  }
}
