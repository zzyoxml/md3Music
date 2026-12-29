import 'dart:math' as math;

import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:prism_ui/prism_ui.dart' as prism;

import '../core/glass/glass_mode.dart';
import '../core/glass/glass_style.dart';
import '../core/theme/app_dimens.dart';
import '../core/theme/app_typography.dart';
import '../core/theme/ios_motion.dart';
import '../core/theme/motion_constants.dart';
import 'glass/glass_controls.dart';

/// 液态玻璃档判定（与 glass_controls 同口径：每次重建重算，开关翻转后调用方会重建）。
bool _glassOn() => kLiquidGlassSupported && kLiquidGlassEnabled.value;

/// MD3E Vibrant 悬浮工具栏的单项动作模型（玻璃 / 非玻璃两套外观共用）。
class M3EFloatingToolbarAction {
  const M3EFloatingToolbarAction({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.destructive = false,
    this.anchorKey,
    this.widgetKey,
  });

  /// 图标（Material 图标码点）。
  final IconData icon;

  /// 无障碍名称 + 长按提示（图标按钮必须带名字，见 AGENTS 无障碍硬要求）。
  final String tooltip;

  /// null = 禁用（禁用态只淡图标，不套 Opacity）。
  final VoidCallback? onPressed;

  /// 破坏性操作：图标取 error 语义色。
  final bool destructive;

  /// 菜单 / 悬浮窗定位用锚点 key（如发现页「添加」）。
  final Key? anchorKey;

  /// 测试 / 定位用 key（沿用旧按钮的 ValueKey，方便既有用例迁移）。
  final Key? widgetKey;
}

/// MD3E Vibrant 悬浮工具栏：编辑态 / 多选态的底部上下文动作条。
///
/// 两种外观共用同一套调用参数，由 `_glassOn()` 内部分流：
/// - 非玻璃：`M3EHorizontalFloatingToolbar`（m3e_core）—— `primaryContainer`
///   实底 + `onPrimaryContainer` 前景，主操作是 `primary` 实心胶囊按钮；
/// - 液态玻璃：`prism.LiquidGlass` 全圆角胶囊 + 玻璃正圆图标钮
///   （[GlassCircleButton]）+ 唯一实色锚点 `prism.FilledButton`；不给玻璃面
///   套任何 `Opacity`（会被判为离屏、采不到背景）。
///
/// 定位由调用方负责（底部槽位、左右 16、最大宽 480 居中）；本组件只画本体与
/// 进场位移（位移 / 缩放都是 Transform，对玻璃背景采样无影响）。
class M3EFloatingToolbar extends StatelessWidget {
  const M3EFloatingToolbar({
    super.key,
    this.semanticLabel,
    this.label,
    this.primaryLabel,
    this.primaryIcon = Icons.check,
    this.primaryTooltip,
    this.primaryKey,
    this.onPrimary,
    this.actions = const <M3EFloatingToolbarAction>[],
  });

  /// 整条工具栏的播报文案（如「编辑模式」/「已选 2 项」）；null 时退回 [label]。
  /// 整条工具栏是 `Semantics(container: true, liveRegion: true)`：模式 / 计数
  /// 变化时读屏会播报这句（行内可见文案由 ExcludeSemantics 去重）。
  final String? semanticLabel;

  /// 行首状态文案（如「已选 2 项」）；null 不显示。
  final String? label;

  /// 主操作文案（如「完成」/「退出」）；非 null 才渲染主按钮。
  final String? primaryLabel;

  final IconData primaryIcon;

  /// 主按钮长按提示；缺省取 [primaryLabel]。
  final String? primaryTooltip;

  /// 主按钮测试 / 定位 key。
  final Key? primaryKey;

  /// 主操作回调；null = 禁用（只淡图标 / 主按钮禁用态）。
  final VoidCallback? onPrimary;

  final List<M3EFloatingToolbarAction> actions;

  @override
  Widget build(BuildContext context) {
    final Widget body = _glassOn() ? _buildGlass(context) : _buildM3E(context);
    final String? announce = semanticLabel ?? label;
    final Widget semantic = Semantics(
      container: true,
      liveRegion: true,
      label: announce,
      child: body,
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      // 减弱动态效果：直接落终态。
      return semantic;
    }
    // 进场：位移 + 缩放入位（纯 Transform）；玻璃档走 iOS snappy 弹簧，非玻璃
    // 回落 MD3E 面板收敛曲线 —— 时长与底部 Dock 收起的 500ms 互为镜像。
    final Curve curve = iosGlassGatedCurve(
      M3ExpressiveMotion.panelSettleEasing,
      spring: IosMotion.snappy,
      seconds: 0.5,
    );
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 500),
      curve: curve,
      builder: (BuildContext context, double t, Widget? child) {
        return Transform.translate(
          offset: Offset(0, (1 - t) * 24),
          child: Transform.scale(
            scale: 0.94 + 0.06 * t,
            alignment: Alignment.bottomCenter,
            child: child,
          ),
        );
      },
      child: semantic,
    );
  }

  // ---- 非玻璃：M3E Vibrant（primaryContainer 实底） ----

  /// 行首状态文案的可用宽度：按屏幕 / 浮栏最大宽扣除动作与主按钮的固定占位，
/// 窄屏长计数（如「已选 123 首」）走省略号，不把整条工具栏撑出屏幕。
  double _labelMaxWidth(BuildContext context) {
    final double toolbarMax = math.min(
      MediaQuery.sizeOf(context).width - AppSpacing.lg * 2,
      480,
    );
    final double reserved =
        actions.length * 44.0 +
        (primaryLabel != null ? 104.0 : 0.0) +
        AppSpacing.xl;
    return (toolbarMax - reserved).clamp(48.0, 220.0);
  }

  Widget _buildM3E(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    return M3EHorizontalFloatingToolbar(
      expanded: true,
      decoration: M3EFloatingToolbarDecoration(
        colors: M3EFloatingToolbarColors(
          toolbarContainerColor: cs.primaryContainer,
          toolbarContentColor: cs.onPrimaryContainer,
          fabContainerColor: cs.primary,
          fabContentColor: cs.onPrimary,
        ),
        shape: const StadiumBorder(),
        containerSize: 60,
        contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        expandedShadowElevation: 6,
        collapsedShadowElevation: 6,
      ),
      content: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (label != null)
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: _labelMaxWidth(context)),
              child: Padding(
                padding: const EdgeInsets.only(
                  left: AppSpacing.sm,
                  right: AppSpacing.xs,
                ),
                child: ExcludeSemantics(
                  child: Text(
                    label!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelLarge?.copyWith(
                      color: cs.onPrimaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          for (final M3EFloatingToolbarAction action in actions)
            _M3EToolbarIconButton(
              action: action,
              color: cs.onPrimaryContainer,
              destructiveColor: cs.error,
            ),
          if (primaryLabel != null)
            Padding(
              padding: const EdgeInsets.only(left: AppSpacing.xs),
              child: KeyedSubtree(
                key: primaryKey,
                child: Tooltip(
                  message: primaryTooltip ?? primaryLabel!,
                  child: FilledButton.icon(
                    onPressed: onPrimary,
                    icon: Icon(primaryIcon, size: 18),
                    label: Text(primaryLabel!),
                    style: FilledButton.styleFrom(
                      backgroundColor: cs.primary,
                      foregroundColor: cs.onPrimary,
                      minimumSize: const Size(0, 40),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.lg,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                      // 编辑式落点（P2-2）：主操作文案 labelLarge 叠 wght 700。
                      textStyle: M3ETypeLanding.primaryAction(
                        textTheme.labelLarge,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ---- 液态玻璃：玻璃胶囊 + 唯一实色主操作 ----

  Widget _buildGlass(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    return ValueListenableBuilder<GlassStyleOverrides>(
      // 自定义档拖动参数即时生效；标准 / 极致档下该值被 glassPillStyleOf 忽略。
      valueListenable: kGlassStyleOverrides,
      builder: (context, _, _) {
        return SizedBox(
          height: 60,
          child: prism.LiquidGlass(
            style: glassPillStyleOf(context),
            // 全圆角胶囊：半径取高度一半（走 corners 分支，保留 rim 高光）。
            borderRadius: const BorderRadius.all(Radius.circular(30)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (label != null)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: _labelMaxWidth(context),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.only(
                          left: AppSpacing.sm,
                          right: AppSpacing.xs,
                        ),
                        child: ExcludeSemantics(
                          child: Text(
                            label!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.labelLarge?.copyWith(
                              color: cs.onSurface,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  for (final M3EFloatingToolbarAction action in actions)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: KeyedSubtree(
                        key: action.widgetKey,
                        child: KeyedSubtree(
                          key: action.anchorKey,
                          child: GlassCircleButton(
                            onPressed: action.onPressed,
                            icon: Icon(action.icon),
                            side: kGlassBarIconSide,
                            iconColor: action.destructive
                                ? cs.error
                                : cs.onSurface,
                            iconSize: 22,
                            tooltip: action.tooltip,
                          ),
                        ),
                      ),
                    ),
                  if (primaryLabel != null)
                    Padding(
                      padding: const EdgeInsets.only(left: AppSpacing.xs),
                      child: KeyedSubtree(
                        key: primaryKey,
                        child: Tooltip(
                          message: primaryTooltip ?? primaryLabel!,
                          child: prismThemed(
                            context,
                            prism.FilledButton.icon(
                              onPressed: onPrimary,
                              icon: Icon(primaryIcon),
                              label: Text(primaryLabel!),
                              style: prism.ButtonStyle.from(
                                minimumSize: const Size(0, 40),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                shape: const StadiumBorder(),
                                // prism 自有枚举（与 Material 同名不同型），同值对齐。
                                tapTargetSize: prism.TapTargetSize.shrinkWrap,
                                visualDensity: prism.VisualDensity.compact,
                                // 编辑式落点（P2-2）：主操作文案 labelLarge 叠 wght 700。
                                textStyle: M3ETypeLanding.primaryAction(
                                  textTheme.labelLarge,
                                ).copyWith(color: cs.onPrimary),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 非玻璃档的工具栏图标按钮：沿用 Material `IconButton`（带 tooltip），
/// 禁用时只淡前景色 alpha 0.38。
class _M3EToolbarIconButton extends StatelessWidget {
  const _M3EToolbarIconButton({
    required this.action,
    required this.color,
    required this.destructiveColor,
  });

  final M3EFloatingToolbarAction action;
  final Color color;
  final Color destructiveColor;

  @override
  Widget build(BuildContext context) {
    final Color base = action.destructive ? destructiveColor : color;
    Widget button = IconButton(
      key: action.widgetKey,
      tooltip: action.tooltip,
      onPressed: action.onPressed,
      icon: Icon(action.icon),
      iconSize: 22,
      style: IconButton.styleFrom(
        foregroundColor: base,
        disabledForegroundColor: base.withValues(alpha: 0.38),
        minimumSize: const Size(44, 44),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
    );
    if (action.anchorKey != null) {
      button = KeyedSubtree(key: action.anchorKey, child: button);
    }
    return button;
  }
}