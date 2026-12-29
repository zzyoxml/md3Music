import 'dart:ui' show SemanticsRole;

import 'package:material_ui/material_ui.dart';

import '../../core/utils/app_haptics.dart';
import '../../providers/player_provider.dart';
import '../../widgets/glass/glass_sheet.dart';

const _playModeOptions = <({PlayerPlayMode mode, String label, IconData icon})>[
  (mode: PlayerPlayMode.off, label: '不循环', icon: Icons.repeat_outlined),
  (mode: PlayerPlayMode.all, label: '列表循环', icon: Icons.repeat),
  (mode: PlayerPlayMode.one, label: '单曲循环', icon: Icons.repeat_one),
  (mode: PlayerPlayMode.shuffle, label: '随机播放', icon: Icons.shuffle),
  (mode: PlayerPlayMode.heartbeat, label: '心动模式', icon: Icons.favorite),
];

/// 全屏播放页播放模式按钮的图标菜单。
///
/// 菜单只占一列图标，锚定在全屏页按钮正上方；语义标签仅供辅助功能，
/// 不绘制文字。底座上下文与按钮上下文分开，确保定位到按钮而不是整行。
Future<void> showPlayModeIconMenu({
  required BuildContext context,
  required BuildContext anchorContext,
  required PlayerPlayMode currentMode,
  required Color triggerIconColor,
  required ValueChanged<PlayerPlayMode> onSelected,
}) async {
  final anchorBox = anchorContext.findRenderObject() as RenderBox?;
  final overlay = Overlay.of(context, rootOverlay: true);
  final overlayBox = overlay.context.findRenderObject() as RenderBox?;
  if (anchorBox == null ||
      overlayBox == null ||
      !anchorBox.attached ||
      !overlayBox.attached ||
      !anchorBox.hasSize) {
    return;
  }

  const menuWidth = 56.0;
  const menuHeight = 256.0;
  const menuGap = 10.0;
  const screenGap = 8.0;
  final anchorTopLeft = overlayBox.globalToLocal(
    anchorBox.localToGlobal(Offset.zero),
  );
  final anchorCenterX = anchorTopLeft.dx + anchorBox.size.width / 2;
  final maxTop = overlayBox.size.height - menuHeight - screenGap;
  final maxLeft = overlayBox.size.width - menuWidth - screenGap;
  final top = maxTop < screenGap
      ? screenGap
      : (anchorTopLeft.dy - menuGap - menuHeight)
            .clamp(screenGap, maxTop)
            .toDouble();
  final left = maxLeft < screenGap
      ? screenGap
      : (anchorCenterX - menuWidth / 2).clamp(screenGap, maxLeft).toDouble();

  final theme = Theme.of(context);
  final popupTheme = PopupMenuTheme.of(context);
  final items = <PopupMenuItem<PlayerPlayMode>>[
    for (final (index, option) in _playModeOptions.indexed)
      PopupMenuItem<PlayerPlayMode>(
        value: option.mode,
        height: 48,
        padding: EdgeInsets.zero,
        child: Container(
          height: 48,
          alignment: Alignment.center,
          decoration: option.mode == currentMode
              ? BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                )
              : null,
          child: _PlayModeIcon(
            icon: option.icon,
            semanticLabel: option.label,
            // 顶部第一项保持清晰；下方四项沿用触发按钮的原有透明度。
            opacity: index == 0 ? 1 : triggerIconColor.a,
            color: index == 0
                ? triggerIconColor.withValues(alpha: 1)
                : option.mode == currentMode
                ? theme.colorScheme.primary.withValues(alpha: 1)
                : theme.colorScheme.onSurfaceVariant.withValues(alpha: 1),
          ),
        ),
      ),
  ];
  final navigator = Navigator.of(context, rootNavigator: true);
  final selected = await navigator.push<PlayerPlayMode>(
    _PlayModeIconMenuRoute<PlayerPlayMode>(
      left: left,
      bottom: overlayBox.size.height - top - menuHeight,
      width: menuWidth,
      height: menuHeight,
      items: items,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierLabel: MaterialLocalizations.of(context).menuDismissLabel,
      semanticLabel: MaterialLocalizations.of(context).popupMenuLabel,
      color:
          popupTheme.color ??
          (theme.useMaterial3
              ? theme.colorScheme.surfaceContainer
              : theme.canvasColor),
      elevation: popupTheme.elevation ?? (theme.useMaterial3 ? 3 : 8),
      shadowColor: popupTheme.shadowColor ?? theme.colorScheme.shadow,
      surfaceTintColor: popupTheme.surfaceTintColor ?? Colors.transparent,
      shape:
          popupTheme.shape ??
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(theme.useMaterial3 ? 4 : 8),
          ),
    ),
  );
  if (selected != null) {
    onSelected(selected);
  }
}

/// 图标菜单路由。
///
/// 不通过 [showMenu] 的 `initialValue` 标选中项：框架会为它再包一层矩形
/// [ColoredBox]，在圆角自绘背景四角露出方形色块。这里仅由条目的圆角
/// 背景表示选中，并把整列菜单的显现顺序改成从底部向上。
class _PlayModeIconMenuRoute<T> extends PopupRoute<T> {
  _PlayModeIconMenuRoute({
    required this.left,
    required this.bottom,
    required this.width,
    required this.height,
    required this.items,
    required this.capturedThemes,
    required this.barrierLabel,
    required this.semanticLabel,
    required this.color,
    required this.elevation,
    required this.shadowColor,
    required this.surfaceTintColor,
    required this.shape,
  });

  final double left;
  final double bottom;
  final double width;
  final double height;
  final List<Widget> items;
  final CapturedThemes capturedThemes;
  final String semanticLabel;
  final Color color;
  final double elevation;
  final Color shadowColor;
  final Color surfaceTintColor;
  final ShapeBorder shape;

  @override
  final String barrierLabel;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 300);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return capturedThemes.wrap(
      Stack(
        children: [
          Positioned(
            left: left,
            bottom: bottom,
            width: width,
            child: _PlayModeIconMenuBody(
              animation: animation,
              items: items,
              width: width,
              height: height,
              semanticLabel: semanticLabel,
              color: color,
              elevation: elevation,
              shadowColor: shadowColor,
              surfaceTintColor: surfaceTintColor,
              shape: shape,
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayModeIconMenuBody extends StatelessWidget {
  const _PlayModeIconMenuBody({
    required this.animation,
    required this.items,
    required this.width,
    required this.height,
    required this.semanticLabel,
    required this.color,
    required this.elevation,
    required this.shadowColor,
    required this.surfaceTintColor,
    required this.shape,
  });

  final Animation<double> animation;
  final List<Widget> items;
  final double width;
  final double height;
  final String semanticLabel;
  final Color color;
  final double elevation;
  final Color shadowColor;
  final Color surfaceTintColor;
  final ShapeBorder shape;

  @override
  Widget build(BuildContext context) {
    // 与框架默认弹出菜单相同的 300ms 节奏和交错淡化长度，只把方向倒过来：
    // 最底部一项先出现，顶部最后出现；高度也以底边为锚点向上展开。
    final unit = 1 / (items.length + 1.5);
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final value = animation.value;
        final children = <Widget>[];
        for (var index = 0; index < items.length; index++) {
          final start = (items.length - index) * unit;
          final end = (start + 1.5 * unit).clamp(0.0, 1.0);
          children.add(
            FadeTransition(
              key: ValueKey('play-mode-menu-item-$index'),
              opacity: animation.drive(CurveTween(curve: Interval(start, end))),
              child: items[index],
            ),
          );
        }
        return Opacity(
          opacity: const Interval(0, 1 / 3).transform(value),
          child: Material(
            key: const ValueKey('play-mode-icon-menu-surface'),
            type: MaterialType.card,
            color: color,
            elevation: elevation,
            shadowColor: shadowColor,
            surfaceTintColor: surfaceTintColor,
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: Align(
              alignment: Alignment.bottomCenter,
              heightFactor: Interval(0, unit * items.length).transform(value),
              child: SizedBox(
                width: width,
                height: height,
                child: Semantics(
                  role: SemanticsRole.menu,
                  scopesRoute: true,
                  namesRoute: true,
                  explicitChildNodes: true,
                  label: semanticLabel,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: children,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PlayModeIcon extends StatelessWidget {
  const _PlayModeIcon({
    required this.icon,
    required this.semanticLabel,
    required this.opacity,
    required this.color,
  });

  final IconData icon;
  final String semanticLabel;
  final double opacity;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: opacity,
      child: Icon(icon, size: 24, semanticLabel: semanticLabel, color: color),
    );
  }
}

/// 播放模式长按快速选择面板（纯参数 + 回调，方便单测不起 PlayerProvider）。
///
/// 五档顺序与 [PlayerProvider.cyclePlayMode] 的点按循环顺序一致：
/// 不循环 → 列表循环 → 单曲循环 → 随机播放 → 心动模式。
Future<void> showPlayModePickerSheet({
  required BuildContext context,
  required PlayerPlayMode currentMode,
  required ValueChanged<PlayerPlayMode> onSelected,
}) {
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
              for (final option in _playModeOptions)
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
