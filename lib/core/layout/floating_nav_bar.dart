import 'dart:async';
import 'dart:math' as math;

import 'package:m3e_core/m3e_core.dart'
    show M3EFloatingToolbarDefaults, M3EMotion;
import 'package:material_ui/material_ui.dart';

/// 懸浮底欄的高度。橫排由膠囊加上四周等距的內距決定；直排（全部顯示文字）要放
/// 下圖示與文字，用 M3E floating toolbar 的標準容器高。
double floatingNavHeight(NavigationDestinationLabelBehavior? behavior) =>
    (behavior ?? NavigationDestinationLabelBehavior.alwaysShow) ==
        NavigationDestinationLabelBehavior.alwaysShow
    ? M3EFloatingToolbarDefaults.containerSize
    : _kPillHeight + _kInset * 2;

/// 懸浮底欄與系統手勢條的間距；和懸浮播放器相同。
const double kFloatingNavBottomGap = 12;

/// 懸浮底欄佔用的高度（不含系統手勢條）。
double floatingNavExtent(NavigationDestinationLabelBehavior? behavior) =>
    floatingNavHeight(behavior) + kFloatingNavBottomGap;

/// 底欄陰影向外暈開的範圍；滑出畫面時要一併帶走。
const double kFloatingNavShadowExtent = 8;

/// 膠囊到容器邊緣的距離，四周相同：容器與膠囊都是全圓角，內距一致兩者才同心。
/// 膠囊尺寸照 M3E 導航項不動，由容器去配合。
const double _kInset = 8;

/// 直排（全部顯示文字）的內距，同樣四周相同；膠囊要包住圖示和文字，所以比橫排窄。
const double _kVerticalInset = 4;

const double _kGap = M3EFloatingToolbarDefaults.itemSpacing;
const double _kTarget = 48;

/// 橫排時 M3E 導航項的指示器高。
const double _kPillHeight = 40;

/// 直排時膠囊整塊包住圖示和文字（同 One UI 的懸浮底欄，不是 M3E 只包圖示的指示器）。
const double _kVerticalPillHeight =
    M3EFloatingToolbarDefaults.containerSize - _kVerticalInset * 2;
const double _kIcon = 24;

/// 選中項只有圖示時的膠囊寬（M3E 導航項的指示器寬）。
const double _kPillWidth = 56;
const double _kLabelledMaxWidth = 72;

/// 各項的寬度：未選中的共用寬度，以及每一項選中時的寬度、放不放得下文字。
///
/// 每一項用自己的文字量寬，不隨目前選中哪一項而變，切換時新舊兩項才能各自
/// 平滑過渡。容器依內容收緊，最寬到「可用寬度 − 左右各 16dp」；項目太多時先
/// 縮窄未選中項。
@visibleForTesting
({double item, List<({double width, bool showLabel})> selected})
floatingNavItemWidths({
  required double available,
  required List<double> labelWidths,
  required NavigationDestinationLabelBehavior behavior,
}) {
  final int count = labelWidths.length;
  final bool vertical =
      behavior == NavigationDestinationLabelBehavior.alwaysShow;
  final double room =
      available -
      M3EFloatingToolbarDefaults.screenOffset * 2 -
      (vertical ? _kVerticalInset : _kInset) * 2 -
      _kGap * (count - 1);
  final double even = room / count;
  if (vertical) {
    final double width = math.min(even, _kLabelledMaxWidth);
    return (
      item: width,
      selected: [for (final _ in labelWidths) (width: width, showLabel: true)],
    );
  }
  double item = _kTarget;
  double iconOnly = _kTarget;
  if (count > 1) {
    iconOnly = (room - _kTarget * (count - 1)).clamp(_kTarget, _kPillWidth);
    item = math.min(_kTarget, (room - iconOnly) / (count - 1));
  }
  // 圖示 + 4dp + 文字，左右各 16dp；放不下時內距可縮到 12dp。
  double content(double label) => _kIcon + 4 + label;
  bool fits(double label, double item) =>
      room - item * (count - 1) >= content(label) + 24;
  final bool labelled =
      behavior == NavigationDestinationLabelBehavior.onlyShowSelected &&
      count > 1;
  if (labelled &&
      labelWidths.any((label) => !fits(label, item) && fits(label, 40))) {
    item = math.min(item, 40);
  }
  return (
    item: item,
    selected: [
      for (final label in labelWidths)
        labelled && fits(label, item)
            ? (
                width: math.min(room - item * (count - 1), content(label) + 32),
                showLabel: true,
              )
            : (width: iconOnly, showLabel: false),
    ],
  );
}

/// M3E 懸浮底欄。
///
/// M3E 沒有「懸浮導航列」這個元件；容器照 floating toolbar 的規格（
/// 全圓角、4dp 項目間距、依內容收緊），項目照導航項的規格；按壓波紋一律與
/// 選中膠囊同形：
/// - 只顯示目前頁文字：圖示與文字橫排在同一個膠囊裡，與容器四周等距；
/// - 不顯示文字：只有圖示，同樣四周等距；
/// - 全部顯示文字：直排，膠囊整塊包住圖示和文字，也是四周等距。
///
/// 滑動時整條滑出畫面，由外層負責位移。
class FloatingNavBar extends StatelessWidget {
  const FloatingNavBar({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<NavigationDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final behavior =
        theme.navigationBarTheme.labelBehavior ??
        NavigationDestinationLabelBehavior.alwaysShow;
    final style = theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12);
    final int count = destinations.length;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: SizedBox(
        height: floatingNavHeight(behavior),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final painter = TextPainter(
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 1,
            );
            final widths = floatingNavItemWidths(
              available: constraints.maxWidth,
              labelWidths: [
                for (final destination in destinations)
                  (painter
                        ..text = TextSpan(text: destination.label, style: style)
                        ..layout())
                      .width
                      .ceilToDouble(),
              ],
              behavior: behavior,
            );
            painter.dispose();
            final bool vertical =
                behavior == NavigationDestinationLabelBehavior.alwaysShow;
            return Center(
              child: Material(
                color: theme.colorScheme.surfaceContainer,
                surfaceTintColor: Colors.transparent,
                elevation: M3EFloatingToolbarDefaults.expandedElevation,
                shape: M3EFloatingToolbarDefaults.containerShape,
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: vertical ? _kVerticalInset : _kInset,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (int i = 0; i < count; i++) ...[
                        if (i > 0) const SizedBox(width: _kGap),
                        _NavItem(
                          destination: destinations[i],
                          selected: i == selectedIndex,
                          vertical: vertical,
                          showLabel: widths.selected[i].showLabel,
                          width: widths.item,
                          selectedWidth: widths.selected[i].width,
                          labelStyle: style,
                          onTap: () => onSelected(i),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.destination,
    required this.selected,
    required this.vertical,
    required this.showLabel,
    required this.width,
    required this.selectedWidth,
    required this.labelStyle,
    required this.onTap,
  });

  final NavigationDestination destination;
  final bool selected;
  final bool vertical;
  final bool showLabel;
  final double width;
  final double selectedWidth;
  final TextStyle labelStyle;
  final VoidCallback onTap;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem>
    with SingleTickerProviderStateMixin {
  static final _motion = M3EMotion.standardSpatialFast.toMotion();

  late final AnimationController _t = AnimationController.unbounded(
    vsync: this,
    value: widget.selected ? 1 : 0,
  );

  @override
  void didUpdateWidget(_NavItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected == widget.selected) return;
    final double target = widget.selected ? 1 : 0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _t.value = target;
      return;
    }
    _t
        .animateWith(
          _motion.createSimulation(
            start: _t.value,
            end: target,
            velocity: _t.velocity,
          ),
        )
        .then((_) {
          if (mounted) _t.value = widget.selected ? 1 : 0;
        });
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final Widget body = AnimatedBuilder(
      animation: _t,
      child: widget.destination.icon,
      builder: (context, icon) => widget.vertical
          ? _buildVertical(cs, icon!)
          : _buildHorizontal(cs, icon!),
    );
    return Semantics(
      container: true,
      button: true,
      selected: widget.selected,
      label: widget.destination.label,
      onTap: widget.onTap,
      child: ExcludeSemantics(
        // 長按顯示名稱；有文字時不必再提示。
        child: widget.vertical
            ? body
            : _NavLabelTip(
                label: widget.destination.label,
                enabled: !(widget.selected && widget.showLabel),
                child: body,
              ),
      ),
    );
  }

  Widget _buildHorizontal(ColorScheme cs, Widget icon) {
    final double t = _t.value.clamp(0.0, 1.0);
    // 寬度不夾在 0–1，保留彈簧的回彈；兩側同時變化，整條寬度大致不動。
    final double width = math.max(
      24,
      widget.width + (widget.selectedWidth - widget.width) * _t.value,
    );
    final Color color = Color.lerp(
      cs.onSurfaceVariant,
      cs.onSecondaryContainer,
      t,
    )!;
    return _tappable(
      width: width,
      child: Stack(
        alignment: Alignment.center,
        children: [
          _Pill(
            width: width,
            height: _kPillHeight,
            color: cs.secondaryContainer.withValues(
              alpha: cs.secondaryContainer.a * t,
            ),
            child: ClipRect(
              child: OverflowBox(
                minWidth: 0,
                maxWidth: double.infinity,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconTheme.merge(
                      data: IconThemeData(color: color, size: _kIcon),
                      child: icon,
                    ),
                    if (widget.showLabel && t > 0)
                      ClipRect(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          widthFactor: t,
                          child: Opacity(
                            opacity: t,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: Text(
                                widget.destination.label,
                                maxLines: 1,
                                softWrap: false,
                                style: widget.labelStyle.copyWith(color: color),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          _ink(width, _kPillHeight),
        ],
      ),
    );
  }

  Widget _buildVertical(ColorScheme cs, Widget icon) {
    final double t = _t.value.clamp(0.0, 1.0);
    final Color color = Color.lerp(
      cs.onSurfaceVariant,
      cs.onSecondaryContainer,
      t,
    )!;
    // 從中央放大；上限 1，回彈時也不會碰到容器邊緣。
    final double scale = 0.8 + 0.2 * t;
    return _tappable(
      width: widget.width,
      child: Stack(
        alignment: Alignment.center,
        children: [
          _Pill(
            width: widget.width * scale,
            height: _kVerticalPillHeight * scale,
            color: cs.secondaryContainer.withValues(
              alpha: cs.secondaryContainer.a * t,
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconTheme.merge(
                data: IconThemeData(color: color, size: _kIcon),
                child: icon,
              ),
              const SizedBox(height: 2),
              // 膠囊下緣是弧形，文字要比膠囊窄；放不下時縮小，不截斷。高度固定，
              // 各項的圖示才會在同一條線上。
              SizedBox(
                width: widget.width * 0.82,
                height:
                    MediaQuery.textScalerOf(
                      context,
                    ).scale(widget.labelStyle.fontSize ?? 12) *
                    1.2,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    widget.destination.label,
                    maxLines: 1,
                    softWrap: false,
                    style: widget.labelStyle.copyWith(
                      height: 1.2,
                      color: color,
                    ),
                  ),
                ),
              ),
            ],
          ),
          _ink(widget.width, _kVerticalPillHeight),
        ],
      ),
    );
  }

  /// 觸控範圍是整條底欄高；波紋由 [_ink] 另外畫在膠囊上。
  Widget _tappable({required double width, required Widget child}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: SizedBox(width: width, height: double.infinity, child: child),
    );
  }

  /// 和膠囊同形的波紋。
  Widget _ink(double width, double height) => SizedBox(
    width: width,
    height: height,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(customBorder: const StadiumBorder(), onTap: widget.onTap),
    ),
  );
}

class _Pill extends StatelessWidget {
  const _Pill({
    required this.width,
    required this.height,
    required this.color,
    this.child,
  });

  final double width;
  final double height;
  final Color color;
  final Widget? child;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: DecoratedBox(
      decoration: ShapeDecoration(color: color, shape: const StadiumBorder()),
      child: child,
    ),
  );
}

/// 長按底欄項目時浮出的名稱。
///
/// 底欄在分頁的內層 Navigator 裡，迷你播放器疊在整個內層之上；[Tooltip] 只能畫在
/// 最近的 Overlay，會被播放器蓋住，所以自己畫到根 Overlay。
class _NavLabelTip extends StatefulWidget {
  const _NavLabelTip({
    required this.label,
    required this.enabled,
    required this.child,
  });

  final String label;

  /// 名稱已經顯示在底欄上時不必再提示。
  final bool enabled;
  final Widget child;

  @override
  State<_NavLabelTip> createState() => _NavLabelTipState();
}

class _NavLabelTipState extends State<_NavLabelTip>
    with SingleTickerProviderStateMixin {
  final OverlayPortalController _portal = OverlayPortalController();
  late final AnimationController _fade;
  late final CurvedAnimation _opacity;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _fade = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 150),
      reverseDuration: const Duration(milliseconds: 100),
    )..addStatusListener(_onFadeStatus);
    _opacity = CurvedAnimation(
      parent: _fade,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
  }

  void _show() {
    _hideTimer?.cancel();
    _portal.show();
    if (MediaQuery.disableAnimationsOf(context)) {
      _fade.value = 1;
    } else {
      _fade.forward();
    }
  }

  void _hide() {
    _hideTimer?.cancel();
    if (!_portal.isShowing) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _fade.value = 0;
    } else {
      _fade.reverse();
    }
  }

  /// 淡出播完才真正移除。
  void _onFadeStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _portal.isShowing) {
      _portal.hide();
    }
  }

  void _hideLater() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 1500), _hide);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _opacity.dispose();
    _fade.dispose();
    super.dispose();
  }

  void _onLongPress() {
    Feedback.forLongPress(context);
    _show();
  }

  @override
  Widget build(BuildContext context) {
    final bool enabled = widget.enabled;
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayLocation: OverlayChildLocation.rootOverlay,
      overlayChildBuilder: _buildTip,
      child: MouseRegion(
        onEnter: enabled ? (_) => _show() : null,
        onExit: (_) => _hide(),
        child: GestureDetector(
          onLongPress: enabled ? _onLongPress : null,
          onLongPressUp: enabled ? _hideLater : null,
          child: widget.child,
        ),
      ),
    );
  }

  Widget _buildTip(BuildContext context, OverlayChildLayoutInfo info) {
    if (!widget.enabled) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final Rect target = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    return IgnorePointer(
      child: CustomSingleChildLayout(
        delegate: _NavLabelTipLayout(target.topCenter),
        child: FadeTransition(
          opacity: _opacity,
          child: Material(
            color: cs.surfaceContainerHighest,
            surfaceTintColor: Colors.transparent,
            elevation: M3EFloatingToolbarDefaults.expandedElevation,
            shape: const StadiumBorder(),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(
                widget.label,
                maxLines: 1,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: cs.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 置中放在 [anchor] 上方，左右至少離螢幕邊緣 8dp。
class _NavLabelTipLayout extends SingleChildLayoutDelegate {
  const _NavLabelTipLayout(this.anchor);

  final Offset anchor;

  static const double _margin = 8;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(
        const EdgeInsets.symmetric(horizontal: _margin),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    (anchor.dx - childSize.width / 2).clamp(
      _margin,
      math.max(_margin, size.width - childSize.width - _margin),
    ),
    anchor.dy - childSize.height - _margin,
  );

  @override
  bool shouldRelayout(_NavLabelTipLayout oldDelegate) =>
      oldDelegate.anchor != anchor;
}
