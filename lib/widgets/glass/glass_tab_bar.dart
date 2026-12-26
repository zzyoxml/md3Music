import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/glass/glass_style.dart';
import '../../core/glass/glass_tab_glyphs.dart';
import 'glass_dock_crop.dart';

/// 页面内页签的液态玻璃适配层：非玻璃逐像素回落原 Material `TabBar`，
/// 玻璃开换成 prism `NavigationDock`（与搜索页结果切换行、底部 Dock 同款）。
///
/// 判定口径与 glass_controls 同源，组件内部订阅 [kLiquidGlassEnabled]，
/// 调用方不必各自包 [ListenableBuilder]。TV / 桌面由 [kLiquidGlassSupported]
/// 排除，仍走原 TabBar，TV 焦点语义不变。
///
/// **不绑定 controller 类型**：仓库里混用 `material_ui` 与 `flutter/material`
/// 两套 `TabController`，故这里不接收 controller，改由调用方给出
/// [selectedIndex] + [indexAnimation] + [indexOf] + [onSelect]，并由
/// [materialBuilder] 自建原始 TabBar。若使用 `DefaultTabController`，
/// 这些都可省略（组件自动解析 controller，含订阅它的动画）。
class GlassTabBar extends StatefulWidget implements PreferredSizeWidget {
  const GlassTabBar({
    super.key,
    required this.labels,
    required this.materialBuilder,
    this.selectedIndex,
    this.onSelect,
    this.badges = const {},
    this.indexAnimation,
    this.indexOf,
  });

  /// 页签文案；玻璃态用它取 [glassGlyphForLabel] 图标。
  final List<String> labels;

  /// 非玻璃态的原 TabBar 构造器（参数原样写入闭包）。
  final Widget Function() materialBuilder;

  /// 当前选中下标；为空时取 [DefaultTabController.of]。
  ///
  /// 只是调用方在 build 那一刻的快照：页面左右横滑时变的是 controller，
  /// 父页不重建就永远是旧值，所以玻璃态真正驱动 Dock 的是
  /// [indexAnimation] + [indexOf]，这里仅作初始值与兜底。
  final int? selectedIndex;

  /// 点击回传；为空时驱动 [DefaultTabController]。
  final ValueChanged<int>? onSelect;

  /// 页签角标：`下标 → 文案`（如曲目数、文件夹数）。玻璃态画在图标右下角。
  ///
  /// 非玻璃态不渲染 —— Material `TabBar` 无对应位置，且原页面在列表里
  /// 自带计数行，视觉已足够。
  final Map<int, String> badges;

  /// 页签控制器的连续下标，通常传 `TabController.animation`。
  ///
  /// `TabBarView` 横滑时逐帧把页面偏移写进这个动画值，组件订阅它即可在
  /// **不依赖父页重建**的情况下跟到新页签（ip_detail / favorites 等页
  /// 的 controller 监听并不 setState，只靠 [selectedIndex] 会一直停在旧值）。
  final Animation<double>? indexAnimation;

  /// 点按触发的 `animateTo` 行程中的实际下标。
  ///
  /// 与 animation 配合用来区分「点按」和「横滑」：点按时下标先行跳到目标，
  /// 横滑时下标要等松手落定才更新。通常传 `() => controller.index`。
  final int Function()? indexOf;

  /// 玻璃态页签条的真实渲染高度。build 里的外层 SizedBox 必须用同一个值，
  /// 否则 AppBar 按 [preferredSize] 分配 bottom 槽位、实际 child 更高，多出的
  /// 高度会挤压上方 toolbar —— 返回键被从正圆压成横向扁椭圆（真机 44×22）。
  /// 取 `NavigationDock.heightOf`(默认字缩放 = 62) + 8 投影位 = 70。
  static const double glassHeight = 70;

  bool get _glassOn =>
      kLiquidGlassSupported && kLiquidGlassEnabled.value && !kTvBuild;

  @override
  Size get preferredSize =>
      Size.fromHeight(_glassOn ? glassHeight : kTextTabBarHeight);

  @override
  State<GlassTabBar> createState() => _GlassTabBarState();
}

class _GlassTabBarState extends State<GlassTabBar> {
  /// 订阅中的动画；[DefaultTabController] 场景由组件自己解析出来。
  Animation<double>? _animation;

  /// [DefaultTabController] 解析结果，用于取动画、下标与点击驱动。
  TabController? _controller;

  /// 最近一次「动画值 == 下标」确认落定的下标，用来区分点按与横滑。
  int _settled = 0;

  /// 上次喂给 Dock 的下标：只在跨页签时重绘，横滑的逐帧跳变不建树。
  int _shown = 0;

  bool _rebuildQueued = false;

  bool get _glass =>
      kLiquidGlassSupported && kLiquidGlassEnabled.value && !kTvBuild;

  @override
  void initState() {
    super.initState();
    _settled = widget.selectedIndex ?? 0;
    _shown = _settled;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller = DefaultTabController.maybeOf(context);
    assert(
      widget.indexAnimation == null ||
          widget.indexOf != null ||
          _controller != null,
      '传了 indexAnimation 时须一并传 indexOf，'
      '否则点按切页的行程会被动画中途的下标抢走',
    );
    _attach(widget.indexAnimation ?? _controller?.animation);
  }

  @override
  void didUpdateWidget(covariant GlassTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.indexAnimation != widget.indexAnimation) {
      _attach(widget.indexAnimation ?? _controller?.animation);
    }
  }

  @override
  void dispose() {
    _animation?.removeListener(_handleIndexTick);
    super.dispose();
  }

  void _attach(Animation<double>? next) {
    if (_animation != next) {
      _animation?.removeListener(_handleIndexTick);
      _animation = next;
      _animation?.addListener(_handleIndexTick);
    }
    _syncAnchor();
  }

  int _clampIndex(int index) {
    final int last = widget.labels.length - 1;
    if (last < 0) return 0;
    return index.clamp(0, last);
  }

  /// 控制器当下的整数下标：点按时它在动画结束后才会再变，横滑时松手才变。
  int get _liveIndex {
    final int Function()? indexOf = widget.indexOf;
    if (indexOf != null) return _clampIndex(indexOf());
    final TabController? controller = _controller;
    if (controller != null) return _clampIndex(controller.index);
    final Animation<double>? animation = _animation;
    if (animation != null) return _clampIndex(animation.value.round());
    return _clampIndex(widget.selectedIndex ?? 0);
  }

  /// 「动画值已落到某个页签上」时把锚点跟上；点按/横滑行程中不动。
  void _syncAnchor() {
    final Animation<double>? animation = _animation;
    if (animation == null) {
      _settled = _liveIndex;
      return;
    }
    if (_clampIndex(animation.value.round()) == _liveIndex) {
      _settled = _liveIndex;
    }
  }

  /// Dock 的驱动下标。
  ///
  /// 1. 动画值正好落在某页（含横滑松手落定、点按走完）→ 就是它；
  /// 2. 下标已先跳到别处（点按 `animateTo`，Dock 按压时也自己送出去了）
  ///    → 用下标，免得指示器被动画中途的旧值拉回上一页；
  /// 3. 其余是横滑拖动中 → 取动画值取整，跨过半页即跟到相邻页签。
  int get _displayIndex {
    final Animation<double>? animation = _animation;
    final int live = _liveIndex;
    if (animation == null) return live;
    final int animated = _clampIndex(animation.value.round());
    if (animated == live) return live;
    if (live != _settled) return live;
    return animated;
  }

  void _handleIndexTick() {
    if (!_glass) return; // 非玻璃态由 Material TabBar 自己画，不必重绘
    _syncAnchor();
    final int index = _displayIndex;
    if (index == _shown) return;
    _shown = index;
    _scheduleRebuild();
  }

  void _scheduleRebuild() {
    if (!mounted) return;
    // 横滑偏移是在滚动通知里写进动画的，可能正落在 build / layout 阶段，
    // 那时 markNeedsBuild 会直接抛错，退到帧末再重建；其余阶段当场重建，
    // 免得指示器比页面慢一帧。
    final SchedulerPhase phase = SchedulerBinding.instance.schedulerPhase;
    if (phase != SchedulerPhase.persistentCallbacks &&
        phase != SchedulerPhase.midFrameMicrotasks) {
      setState(() {});
      return;
    }
    if (_rebuildQueued) return;
    _rebuildQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rebuildQueued = false;
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      // 自定义档拖动参数时只让本页签条重建，玻璃样式即时跟随（见 glass-pages.md）。
      listenable: Listenable.merge([kLiquidGlassEnabled, kGlassStyleOverrides]),
      builder: (context, _) {
        if (!_glass) return widget.materialBuilder();
        final int index = _displayIndex;
        void select(int next) {
          widget.onSelect?.call(next);
          if (widget.onSelect == null) _controller?.animateTo(next);
        }

        // 与搜索页切换行同款裁剪：Dock 自带底部手势条净空，作为页头要裁掉，
        // 否则多出一段死白。但可见窗不能严丝合缝等于槽位高 —— 按下页签时
        // prism 会以面板中心等比放大、拖动时还有镜片投影，严丝合缝会把胶囊
        // 下沿平切。故交给 [GlassDockCrop]：布局占位仍是 glassHeight
        // （preferredSize 不变、不挤压 toolbar），只向下多放按压余量。
        final double shown = GlassTabBar.glassHeight;
        final double natural = prism.NavigationDock.insetOf(context) + 8;
        return LayoutBuilder(
          builder: (context, constraints) {
            final double width = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : MediaQuery.sizeOf(context).width;
            final Widget dock = prismThemed(
              context,
              prism.NavigationDock(
                destinations: [
                  for (final label in widget.labels)
                    prism.NavigationDockDestination(
                      glyph: glassGlyphForLabel(label),
                      label: label,
                    ),
                ],
                selectedIndex: index,
                onSelected: select,
                style: glassPillStyleOf(context),
              ),
            );
            return GlassDockCrop(
              slotHeight: shown,
              naturalHeight: natural,
              width: width,
              child: SizedBox(
                width: width,
                height: natural,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned.fill(child: dock),
                    if (widget.badges.isNotEmpty)
                      ..._buildBadges(context, width),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 角标定位：把徽章中心钉在**图标右下角偏内一点**，使其一半压在图标上、
  /// 右缘与下缘微微探出 —— 既不离开图标本体，又不完全缩进图标里。
  ///
  /// 水平几何跟着 prism `_dockLayout` 同源推导，而不是拿 `barWidth / count`
  /// 近似：后者算出的 pitch 与真实图标间距两端发散（360dp / 5 项时算出 62、
  /// 实际 56.5），越靠右的页签飘得越远，单位数角标几乎完全脱离图标。
  ///
  /// **项数 < 5 时药丸不铺满整宽**：prism 给 `ConstrainedBox` 的
  /// `destinations.length * _maxItemExtent + _barPadding * 4`（2 项 = 188），
  /// 再在外层 `Row(mainAxisAlignment: center)` 里居中。若仍按「屏宽铺满」算，
  /// 2 个页签的页面角标会整体左移（真机反馈「数字的位置不对」）。这里按同一条
  /// 规则先求出药丸宽与左缘，再叠加到图标中心上。
  ///
  /// 徽章宽度随位数变化（'8' 比 '128' 窄），直接给 Positioned.left 会让锚点
  /// 跟着位数左右漂；故用定宽盒子把徽章 `Center` 住，盒子中心即稳定锚点。
  List<Widget> _buildBadges(BuildContext context, double width) {
    const double dockEdge = 21; // prism _edgeMargin
    const double dockPad = 4; // prism _barPadding
    const double minLensWidth = 84; // prism _minLensWidth
    const double maxItemExtent = 86; // prism _maxItemExtent
    const int fullWidthCount = 5; // prism _fullWidthCount
    const double badgeBox = 36.0; // 定宽锚点盒
    const double badgeCenterY = 41.5; // 徽章中心相对 Stack 顶（图标底上方 3dp）
    final int count = widget.labels.length;
    if (count == 0) return const [];

    // 药丸可用跨度 = 屏宽 − 左右死白；项数 < 5 时还被 ConstrainedBox 收紧到
    // 「项数 × 每项上限 + 内边距」，并在这段跨度里居中。
    final double barSpan = width - dockEdge * 2;
    final double barWidth = count >= fullWidthCount
        ? barSpan
        : math.min(barSpan, count * maxItemExtent + dockPad * 4);
    final double barLeft = dockEdge + (barSpan - barWidth) / 2;

    // 药丸内部：`_dockLayout(barWidth − 2×barPadding, count)`；图标中心 =
    // 药丸左缘 + barPadding + inset + pitch × (i + 0.5)。
    final double span = barWidth - dockPad * 2;
    final double rawPitch = (span - dockPad * 2) / count;
    final double pitch;
    final double inset;
    if (count <= 1) {
      pitch = span - dockPad * 2;
      inset = dockPad;
    } else if (rawPitch + dockPad * 2 >= minLensWidth) {
      pitch = rawPitch;
      inset = dockPad;
    } else {
      final double lens = math.min(minLensWidth, span);
      pitch = (span - lens) / (count - 1);
      inset = (lens - pitch) / 2;
    }
    final double firstCenter = barLeft + dockPad + inset + pitch / 2;
    final ColorScheme cs = Theme.of(context).colorScheme;
    return [
      for (final entry in widget.badges.entries)
        if (entry.key >= 0 && entry.key < count)
          Positioned(
            // 图标中心右移 10dp（图标半宽 14）→ 徽章中心落在图标右缘内侧 4dp。
            left: firstCenter + pitch * entry.key + 10 - badgeBox / 2,
            top: badgeCenterY - badgeBox / 2,
            child: IgnorePointer(
              child: SizedBox(
                width: badgeBox,
                height: badgeBox,
                child: Center(
                  child: _TabBadge(
                    text: entry.value,
                    background: cs.primary,
                    foreground: cs.onPrimary,
                  ),
                ),
              ),
            ),
          ),
    ];
  }
}

/// 页签角标：主色实心小胶囊，读作「图标右下角的计数」。
class _TabBadge extends StatelessWidget {
  const _TabBadge({
    required this.text,
    required this.background,
    required this.foreground,
  });

  final String text;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      constraints: const BoxConstraints(minWidth: 16),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: foreground,
          fontSize: 10,
          height: 1.3,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
