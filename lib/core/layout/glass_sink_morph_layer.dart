/// 液态玻璃「上划下沉」的**形变叠加层**（挂在壳层 Stack 最上层，屏幕坐标）。
///
/// 滚动进度 > 0 时接管 prism Dock 的视觉（Dock 本体在 `_buildGlassDock` 里
/// 已隐藏，槽位仍按原节奏在后 40% 收尽 —— 见 `glass_sink_row.dart`）：
///
/// - **左轮廓**：一块 `prism.LiquidGlass` 从 Dock 药丸矩形（21 边距 × 62 高）
///   左锚收缩到左侧圆钮（16 边距 × 56 圆），圆角恒为半高 → 药丸连续变形成
///   正圆；当前页图标随轮廓从 Dock 选中项连续移到圆钮中心（选中色不变）；
/// - **右轮廓**：右圆钮外轮廓单独浮现（不参与左轮廓收缩），右钮所选主页
///   tab（默认「我的」）的图标从对应 Dock 项连续移到右圆钮中心；
/// - **其余页签**：图标与标签在第一段前半段淡出，不参与位移；
/// - **终态交互**：左右圆钮各有透明的可点区域（Semantics + Tooltip 齐备），
///   点按统一回调壳层（跳转 + 还原导航栏，见 `_handleSinkButtonTap`）。
///
/// 所有几何都来自 `glass_sink_row.dart` 的纯函数，与胶囊宿主共用同一组表达式。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/icons/glyph.dart';
import 'package:prism_ui/icons/glyph_icon.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../glass/glass_mode.dart';
import 'glass_sink_row.dart';
import 'glass_wide_row.dart' show kDockBarPadding;

/// Dock 的一个页签（图标 + 文案 + tab id），供形变层绘制连续过渡的图标。
class GlassSinkTab {
  const GlassSinkTab({
    required this.glyph,
    required this.label,
    required this.tabId,
  });

  final Glyph glyph;
  final String label;
  final String tabId;
}

/// 上划下沉形变叠加层（壳层 `AnimatedBuilder` 已逐帧传入进度）。
///
/// 改为 StatefulWidget 只为缓存标签文本度量：形变逐帧重建时若每帧
/// `TextPainter.layout()` 全部页签文字（且标签 40% 后已淡出仍照跑），
/// 会在满帧动画里白吃 CPU；缓存按标签内容 / 字体 / 缩放 / 宽度失效。
class GlassSinkMorphLayer extends StatefulWidget {
  const GlassSinkMorphLayer({
    super.key,
    required this.progress,
    required this.screen,
    required this.safeBottom,
    required this.barHeight,
    required this.tabs,
    required this.selectedIndex,
    required this.onTap,
    required this.style,
    this.rightTabId = kGlassSinkRightTabDefaultId,
  });

  /// 滚动收起进度（0 → 1，来自 `BottomChromeScope.scrollCollapseProgress`）。
  final double progress;

  /// 屏幕尺寸（屏幕坐标基准）。
  final Size screen;

  /// 系统真实底部净空（`glassSystemBottomInset`）。
  final double safeBottom;

  /// `prism.NavigationDock.heightOf(context)`（含字体缩放增量，默认 62）。
  final double barHeight;

  /// 与壳层 `destinations` 同序的页签。
  final List<GlassSinkTab> tabs;

  /// 当前选中页签下标。
  final int selectedIndex;

  /// 右圆钮对应的主页 tab id（不在 [tabs] 内时回退「我的」）。
  final String rightTabId;

  /// 圆钮点按（下标为页签下标；左钮 = 当前页，右钮 = 所选 tab）。
  final void Function(int index) onTap;

  /// Dock 条体玻璃样式（`glassPillStyleOf(context)`，与 prism Dock 同源）。
  final prism.LiquidGlassStyle style;

  @override
  State<GlassSinkMorphLayer> createState() => _GlassSinkMorphLayerState();
}

class _GlassSinkMorphLayerState extends State<GlassSinkMorphLayer> {
  // —— 标签文本度量缓存（标签内容 / 字体 / 文字缩放 / Dock 宽变化才重算）——
  bool _hasLabelMetrics = false;
  String? _labelCacheKey;
  TextStyle? _labelBaseStyle;
  TextScaler? _labelScaler;
  TextDirection? _labelDirection;
  double _labelPillW = -1;
  List<double> _labelWidths = const <double>[];
  double _labelLineHeight = kDockLabelLeading;
  TextStyle _scaledLabelStyle = const TextStyle();

  @override
  Widget build(BuildContext context) {
    if (widget.progress <= 0.0 ||
        widget.tabs.isEmpty ||
        !widget.screen.width.isFinite ||
        !widget.screen.height.isFinite) {
      return const SizedBox.shrink();
    }
    // 与 `_buildGlassDock` 同一条包装：prism 主题驱动标签字体与玻璃预设。
    return prismThemed(
      context,
      Builder(builder: _buildLayer),
    );
  }

  void _ensureLabelMetrics({
    required BuildContext context,
    required double pillW,
  }) {
    final List<GlassSinkTab> tabs = widget.tabs;
    final int n = tabs.length;
    final StringBuffer keyBuf = StringBuffer()..write(n);
    for (final GlassSinkTab tab in tabs) {
      keyBuf
        ..write('\u0001')
        ..write(tab.label);
    }
    final String cacheKey = keyBuf.toString();
    final TextStyle labelStyle = prism.AppTextStyle.custom(
      context,
      size: kDockLabelSize,
      leading: kDockLabelLeading,
      weight: FontWeight.w500,
    );
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final TextDirection direction = Directionality.of(context);
    if (_hasLabelMetrics &&
        _labelCacheKey == cacheKey &&
        _labelPillW == pillW &&
        _labelBaseStyle == labelStyle &&
        _labelScaler == scaler &&
        _labelDirection == direction) {
      return;
    }

    final List<double> widths = <double>[];
    double lineHeight = kDockLabelLeading;
    for (final GlassSinkTab tab in tabs) {
      final TextPainter painter = TextPainter(
        text: TextSpan(text: tab.label, style: labelStyle),
        textScaler: scaler,
        textDirection: direction,
        maxLines: 1,
      )..layout();
      widths.add(painter.width);
      if (painter.height > lineHeight) lineHeight = painter.height;
      painter.dispose();
    }
    final double widest = widths.fold(0.0, math.max);
    final double pitch = resolveGlassSinkDockItemPitch(
      pillWidth: pillW,
      count: n,
    );
    final double room = math.max(0.0, pitch - kDockLabelInset * 2);
    final double labelScale = widest <= room || widest <= 0
        ? 1.0
        : math.max(room / widest, kDockMinLabelScale);
    _labelCacheKey = cacheKey;
    _labelBaseStyle = labelStyle;
    _labelScaler = scaler;
    _labelDirection = direction;
    _labelPillW = pillW;
    _labelWidths = widths;
    _labelLineHeight = lineHeight;
    _scaledLabelStyle = labelStyle.copyWith(
      fontSize: kDockLabelSize * labelScale,
    );
    _hasLabelMetrics = true;
  }

  Widget _buildLayer(BuildContext context) {
    final double progress = widget.progress;
    final Size screen = widget.screen;
    final double safeBottom = widget.safeBottom;
    final double barHeight = widget.barHeight;
    final List<GlassSinkTab> tabs = widget.tabs;
    final int selectedIndex = widget.selectedIndex;
    final void Function(int) onTap = widget.onTap;
    final prism.LiquidGlassStyle style = widget.style;
    final ColorScheme cs = Theme.of(context).colorScheme;
    final int n = tabs.length;
    final double pillW = resolveGlassSinkDockPillWidth(
      screenWidth: screen.width,
      count: n,
    );
    if (pillW <= 0) return const SizedBox.shrink();
    final Rect dockPill = resolveGlassSinkDockPillRect(
      screen: screen,
      safeBottom: safeBottom,
      barHeight: barHeight,
      count: n,
    );
    final double rowBottomY = resolveGlassSinkRowBottomY(
      screenHeight: screen.height,
      safeBottom: safeBottom,
    );
    final double m = resolveGlassSinkDockMorph(progress);
    final Rect morphRect = resolveGlassSinkMorphRect(
      dockPill: dockPill,
      rowBottomY: rowBottomY,
      t: progress,
    );
    final Rect leftRect = resolveGlassSinkLeftRect(rowBottomY: rowBottomY);
    final Rect rightRect = resolveGlassSinkRightRect(
      screenWidth: screen.width,
      rowBottomY: rowBottomY,
    );
    final double rightOpacity = resolveGlassSinkRightButtonOpacity(progress);
    final double iconSize = resolveGlassSinkIconSize(progress);
    final double secondaryOpacity = resolveGlassSinkSecondaryFade(progress);
    final double labelOpacity = resolveGlassSinkLabelOpacity(progress);
    final int leftIndex = selectedIndex.clamp(0, n - 1);
    final int rightIndex = resolveGlassSinkRightTabIndex(
      <String>[for (final GlassSinkTab tab in tabs) tab.tabId],
      widget.rightTabId,
    );
    final bool tappable = m >= kGlassSinkTapMorphThreshold;

    // —— 复刻 prism `_FloatingNavigationBar` 的标签排版（用于 t≈0 无缝衔接）——
    // 标签 40% 进度后就完全淡出：此时不再碰 TextPainter（缓存里已有的度量
    // 仍用来保持图标列纵向位置不跳）；可见阶段逐帧复用缓存，不重复 layout。
    final bool showLabels = labelOpacity > 0.001;
    if (showLabels || !_hasLabelMetrics) {
      _ensureLabelMetrics(context: context, pillW: pillW);
    }
    final double lineHeight = _labelLineHeight;

    final List<double> centersX = resolveGlassSinkDockItemCentersX(
      pillWidth: pillW,
      count: n,
    );
    final double innerTop = dockPill.top + kDockBarPadding;
    final double innerH = math.max(0.0, dockPill.height - kDockBarPadding * 2);
    final double columnH = kDockIconSize + kDockIconLabelGap + lineHeight;
    final double columnTop = innerTop + (innerH - columnH) / 2;
    final double iconCenterY = columnTop + kDockIconSize / 2;
    final double labelTop = columnTop + kDockIconSize + kDockIconLabelGap;

    Offset dockCenterOf(int i) => Offset(dockPill.left + centersX[i], iconCenterY);
    Offset flyingCenterOf(int i, Offset target) {
      return resolveGlassSinkIconCenter(
        dockCenter: dockCenterOf(i),
        targetCenter: target,
        t: progress,
      );
    }

    // 标签横向跟当前页/右钮所选页走；两侧恰好是同一 tab 时以当前页（左钮）为准。
    Offset labelCenterOf(int i) {
      if (i == leftIndex) return flyingCenterOf(i, leftRect.center);
      if (i == rightIndex) return flyingCenterOf(i, rightRect.center);
      return dockCenterOf(i);
    }

    final Offset leftIconCenter = flyingCenterOf(leftIndex, leftRect.center);
    final Offset? rightIconCenter = rightIndex >= 0
        ? flyingCenterOf(rightIndex, rightRect.center)
        : null;

    final List<Widget> children = <Widget>[];

    // 1) 左轮廓：药丸 → 左圆钮（同色玻璃，圆角恒为半高）。
    children.add(
      Positioned.fromRect(
        key: const ValueKey<String>('glass-sink-morph-pill'),
        rect: morphRect,
        child: IgnorePointer(
          child: prism.LiquidGlass(
            style: style,
            borderRadius: BorderRadius.circular(morphRect.height / 2),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );

    // 2) 右圆钮外轮廓：单独浮现（淡入），不参与左轮廓的收缩。
    if (rightIndex >= 0 && rightOpacity > 0.001) {
      children.add(
        Positioned.fromRect(
          key: const ValueKey<String>('glass-sink-right-bubble'),
          rect: rightRect,
          child: IgnorePointer(
            child: prism.LiquidGlassFade(
              opacity: AlwaysStoppedAnimation<double>(
                rightOpacity.clamp(0.0, 1.0),
              ),
              child: prism.LiquidGlass(
                style: style,
                borderRadius: BorderRadius.circular(kGlassSinkButtonSize / 2),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
    }

    // 3) 标签：随第一段前半段淡出；横向跟着各自图标走，竖向保持 Dock 原位。
    if (showLabels) {
      for (int i = 0; i < n; i++) {
        final Offset c = labelCenterOf(i);
        final double w = _labelWidths[i];
        final Color color =
            i == leftIndex ? cs.primary : cs.onSurfaceVariant;
        children.add(
          Positioned(
            key: ValueKey<String>('glass-sink-label-$i'),
            left: c.dx - w / 2,
            top: labelTop,
            width: w,
            height: lineHeight,
            child: IgnorePointer(
              child: Opacity(
                opacity: labelOpacity.clamp(0.0, 1.0),
                child: Center(
                  child: Text(
                    tabs[i].label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: _scaledLabelStyle.copyWith(color: color),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }

    // 4) 其余页签图标：原地淡出（不位移）。用颜色 alpha 代替 Opacity
    //    包装，避免每枚图标各生一层离屏合成层（GlyphIcon 直接按 alpha 绘制）。
    if (secondaryOpacity > 0.001) {
      final Color fadeColor = cs.onSurfaceVariant.withValues(
        alpha: cs.onSurfaceVariant.a * secondaryOpacity.clamp(0.0, 1.0),
      );
      for (int i = 0; i < n; i++) {
        if (i == leftIndex || i == rightIndex) continue;
        final Offset c = dockCenterOf(i);
        children.add(
          Positioned(
            key: ValueKey<String>('glass-sink-fade-icon-$i'),
            left: c.dx - kDockIconSize / 2,
            top: c.dy - kDockIconSize / 2,
            width: kDockIconSize,
            height: kDockIconSize,
            child: IgnorePointer(
              child: GlyphIcon(
                tabs[i].glyph,
                size: kDockIconSize,
                fill: 1,
                color: fadeColor,
              ),
            ),
          ),
        );
      }
    }

    Widget iconAt(
      int i, {
      required Offset center,
      required double size,
      required Color color,
      Key? key,
    }) {
      return Positioned(
        key: key,
        left: center.dx - size / 2,
        top: center.dy - size / 2,
        width: size,
        height: size,
        child: IgnorePointer(
          child: GlyphIcon(
            tabs[i].glyph,
            size: size,
            fill: 1,
            color: color,
          ),
        ),
      );
    }

    // 5) 右圆钮图标（右钮所选 tab，未选中色）：该 tab 在 Dock 的项中心 →
    //    右圆钮中心。先画右图标再画当前页图标：当前页与右钮所选为同一 tab
    //    时，回程里两枚图标会从同一个 Dock 项分叉、汇到各自圆钮，选中色那枚
    //    压在未选中色之上。
    if (rightIconCenter != null &&
        (rightIndex != leftIndex || rightOpacity > 0.001)) {
      children.add(
        iconAt(
          rightIndex,
          key: const ValueKey<String>('glass-sink-right-icon'),
          center: rightIconCenter,
          size: iconSize,
          color: cs.onSurfaceVariant,
        ),
      );
    }
    // 6) 当前页图标（选中态，主色）：Dock 选中项 → 左圆钮中心。
    children.add(
      iconAt(
        leftIndex,
        key: const ValueKey<String>('glass-sink-left-icon'),
        center: leftIconCenter,
        size: iconSize,
        color: cs.primary,
      ),
    );

    // 7) 终态可点区域（Dock 形变过半后接管点击；Dock 此时已让位）。
    if (tappable) {
      children.add(
        _GlassSinkHitTarget(
          key: const ValueKey<String>('glass-sink-left-button'),
          rect: leftRect,
          label: '还原导航栏',
          onTap: () => onTap(leftIndex),
        ),
      );
      if (rightIndex >= 0) {
        children.add(
          _GlassSinkHitTarget(
            key: const ValueKey<String>('glass-sink-right-button'),
            rect: rightRect,
            label: tabs[rightIndex].label,
            onTap: () => onTap(rightIndex),
          ),
        );
      }
    }

    return SizedBox(
      width: screen.width,
      height: screen.height,
      child: Stack(clipBehavior: Clip.none, children: children),
    );
  }
}

/// 圆钮的可点区域：透明命中盒 + TalkBack 语义（container + button + label +
/// onTap）+ Tooltip，遵循仓库无障碍四条硬要求。
class _GlassSinkHitTarget extends StatelessWidget {
  const _GlassSinkHitTarget({
    super.key,
    required this.rect,
    required this.label,
    required this.onTap,
  });

  final Rect rect;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Positioned.fromRect(
      rect: rect,
      child: Tooltip(
        message: label,
        child: Semantics(
          container: true,
          button: true,
          label: label,
          onTap: onTap,
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}