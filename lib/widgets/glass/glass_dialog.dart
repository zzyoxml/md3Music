import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../core/glass/glass_mode.dart';
import '../../core/glass/glass_style.dart';
import 'glass_controls.dart';

/// 二次确认弹窗的玻璃适配层：玻璃开走 prism 液态玻璃对话框，
/// 玻璃关逐像素沿用原 Material `AlertDialog`。
///
/// 判定条件与 [glass_controls] 同源：每次调用重算，设置页翻转开关后
/// 下一次点击即生效（已打开的弹窗不重建，与既有玻璃件口径一致）。
bool _glassOn() => kLiquidGlassSupported && kLiquidGlassEnabled.value;

/// 弹「标题 + 说明 + 取消/确认」的二次确认弹窗，返回用户的选择。
///
/// - 玻璃开：prism `AlertDialog`（玻璃面板折射下层页面、iOS 26 弹性入场、
///   玻璃遮罩）；末位动作按库规范恒为主色填充，[destructive] 时转红。
/// - 玻璃关：Material `AlertDialog`，按钮按 [filled] × [destructive] 还原
///   各调用点改造前的样式。
///
/// [content] 是已拼好的整段文案（计数、名称等插值由调用方负责）。
Future<bool?> showGlassConfirmDialog({
  required BuildContext context,
  required String title,
  required String content,
  String cancelText = '取消',
  String confirmText = '确定',
  bool destructive = false,
  bool filled = true,
  bool dismissible = true,
}) {
  if (!_glassOn()) {
    return _showMaterialConfirm(
      context: context,
      title: title,
      content: content,
      cancelText: cancelText,
      confirmText: confirmText,
      destructive: destructive,
      filled: filled,
      dismissible: dismissible,
    );
  }
  return _showPrismConfirm(
    context: context,
    title: title,
    content: content,
    cancelText: cancelText,
    confirmText: confirmText,
    destructive: destructive,
    dismissible: dismissible,
  );
}

/// 通用按钮式玻璃对话框：玻璃开走 prism 玻璃对话框，玻璃关逐像素沿用
/// Material `AlertDialog`。
///
/// 供「标题 + 说明 + 多个动作」的确认窗复用（如一起听「脱离房间播放 /
/// 申请点歌 / 取消」三选一）。判定时机与 [showGlassConfirmDialog] 一致：
/// 每次调用重算，开关翻转后下一次弹出即生效。
///
/// [actions] 按顺序声明，末位为默认动作（prism 自动填充为实心主色）；
/// 玻璃关时末位为 [FilledButton]，其余为 [TextButton]。点某动作回传其
/// `value`；点遮罩 / 返回键（[dismissible] 时）回传 null，由调用方归一。
Future<T?> showGlassAlert<T>({
  required BuildContext context,
  required String title,
  required Widget child,
  required List<({String label, T value})> actions,
  bool destructive = false,
  bool dismissible = true,
}) {
  if (!_glassOn()) {
    return showDialog<T>(
      context: context,
      barrierDismissible: dismissible,
      builder: (dialogContext) {
        final colorScheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          backgroundColor: colorScheme.surface,
          surfaceTintColor: colorScheme.surfaceTint,
          title: Text(title, style: TextStyle(color: colorScheme.onSurface)),
          content: child,
          actions: [
            for (final action in actions.asMap().entries)
              if (action.key == actions.length - 1)
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, action.value.value),
                  style: destructive
                      ? FilledButton.styleFrom(backgroundColor: colorScheme.error)
                      : null,
                  child: Text(action.value.label),
                )
              else
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, action.value.value),
                  child: Text(action.value.label),
                ),
          ],
        );
      },
    );
  }
  final navigator = Navigator.of(context, rootNavigator: true);
  final colorScheme = prismColorSchemeFrom(context);
  final textTheme = Theme.of(context).textTheme;
  return navigator.push<T>(
    _GlassAlertRoute<T>(
      barrierColor: colorScheme.alertScrim,
      barrierDismissible: dismissible,
      colorScheme: colorScheme,
      body: (dialogContext) => prism.Theme(
        data: prism.ThemeData(
          colorScheme: colorScheme,
          fontFamily: textTheme.bodyMedium?.fontFamily,
          fontFamilyFallback: textTheme.bodyMedium?.fontFamilyFallback,
        ),
        child: prism.AlertDialog(
          title: title,
          destructive: destructive,
          actions: [
            for (final action in actions)
              Builder(
                builder: (ctx) => prism.TextButton(
                  onPressed: () => Navigator.of(ctx).pop(action.value),
                  child: Text(action.label),
                ),
              ),
          ],
          child: child,
        ),
      ),
    ),
  );
}

Future<bool?> _showMaterialConfirm({
  required BuildContext context,
  required String title,
  required String content,
  required String cancelText,
  required String confirmText,
  required bool destructive,
  required bool filled,
  required bool dismissible,
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: dismissible,
    builder: (dialogContext) {
      final colorScheme = Theme.of(dialogContext).colorScheme;
      return AlertDialog(
        // 显式给出与 M3 默认一致的颜色：改造前后逐像素相同。
        backgroundColor: colorScheme.surface,
        surfaceTintColor: colorScheme.surfaceTint,
        title: Text(
          title,
          style: TextStyle(color: colorScheme.onSurface),
        ),
        content: Text(
          content,
          style: TextStyle(color: colorScheme.onSurfaceVariant),
        ),
        actions: [
          AppTextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              cancelText,
              style: TextStyle(color: colorScheme.onSurfaceVariant),
            ),
          ),
          if (filled)
            // 破坏性 + 填充：保留原有的 error 背景（如删除歌单/专辑）。
            destructive
                ? FilledButton(
                    onPressed: () => Navigator.pop(dialogContext, true),
                    style: FilledButton.styleFrom(
                      backgroundColor: colorScheme.error,
                    ),
                    child: Text(confirmText),
                  )
                : AppFilledButton(
                    onPressed: () => Navigator.pop(dialogContext, true),
                    child: Text(confirmText),
                  )
          else
            AppTextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(
                confirmText,
                style: destructive
                    ? TextStyle(color: colorScheme.error)
                    : null,
              ),
            ),
        ],
      );
    },
  );
}

Future<bool?> _showPrismConfirm({
  required BuildContext context,
  required String title,
  required String content,
  required String cancelText,
  required String confirmText,
  required bool destructive,
  required bool dismissible,
}) {
  // 弹窗必须落在根导航器上（与 `showDialog` 默认口径一致）：内层 tab
  // Navigator 上推的弹窗会被页面切换带走。
  final navigator = Navigator.of(context, rootNavigator: true);
  final colorScheme = prismColorSchemeFrom(context);
  final textTheme = Theme.of(context).textTheme;
  return navigator.push<bool>(
    _GlassAlertRoute<bool>(
      // 遮罩必须用**当前主题**的 alertScrim：prism 自带的
      // `showFloatingDialog` 用传入 context 取色，而该 context 不在
      // prism 主题内，会回落到库的默认浅色配色 —— 深色模式下遮罩只有
      // 0.2 透明度，几乎压不住背景，玻璃弹窗会「浮」在页面上。
      barrierColor: colorScheme.alertScrim,
      barrierDismissible: dismissible,
      // SurfaceLevel 必须按**当前主题**算：route 的 context 不在 prism.Theme
      // 内（真正的 prism.Theme 在 body builder 里），从那里取会回落到库的默认
      // 浅色配色 —— floatingOf 恒返回 card，深色模式应为 block。
      colorScheme: colorScheme,
      body: (dialogContext) => prism.Theme(
        // prism 组件自带排版（AppTextStyle），字体必须转发应用当前字体，
        // 否则玻璃态弹窗字体会退回系统默认，与其余 UI 不一致。
        data: prism.ThemeData(
          colorScheme: colorScheme,
          fontFamily: textTheme.bodyMedium?.fontFamily,
          fontFamilyFallback: textTheme.bodyMedium?.fontFamilyFallback,
        ),
        child: prism.AlertDialog(
          title: title,
          destructive: destructive,
          // 动作必须是 prism 按钮：库在 `AlertActions` 里包一层 ButtonTheme，
          // Material 按钮不认这套主题，会退回默认配色。
          // 用 Builder 取弹窗自身的 context 关闭，避免误 pop 其它路由。
          actions: [
            Builder(
              builder: (ctx) => prism.TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(cancelText),
              ),
            ),
            Builder(
              builder: (ctx) => prism.TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(confirmText),
              ),
            ),
          ],
          child: Text(content),
        ),
      ),
    ),
  );
}

/// 与 prism `showFloatingDialog` 同构的弹窗路由，但主题与遮罩由调用方给定。
///
/// 动效完全复用库的 [prism.AlertMotionRouteMixin]（iOS 26 弹性入场、
/// 遮罩随弹簧淡入淡出、玻璃 fade），不另写一套。
class _GlassAlertRoute<T> extends PopupRoute<T>
    with prism.AlertMotionRouteMixin<T> {
  _GlassAlertRoute({
    required this.barrierColor,
    required this.barrierDismissible,
    required this.colorScheme,
    required this.body,
  });

  @override
  final Color barrierColor;

  @override
  final bool barrierDismissible;

  /// 当前 Material 主题推导出的 prism 配色，供 SurfaceLevel 按亮度分档。
  final prism.ColorScheme colorScheme;

  final WidgetBuilder body;

  @override
  String? get barrierLabel => barrierDismissible ? '关闭' : null;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      // 弹层玻璃恒为标准档（见 GlassPopupStandardScope）。AlertDialog 的
      // 玻璃面用库内 alert 预设、本就不含 haze/dispersion，这层覆盖的是
      // child 内容里可能出现的应用侧玻璃件（glassPillStyleOf 调用点）。
      child: GlassPopupStandardScope(
        child: SafeArea(
          // 层级与库内一致：弹窗浮在页面之上。
          child: prism.SurfaceScope(
            level: prism.SurfaceLevel.floatingOf(colorScheme),
            child: Builder(builder: body),
          ),
        ),
      ),
    );
  }
}
