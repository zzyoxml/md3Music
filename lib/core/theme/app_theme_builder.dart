import 'package:material_ui/material_ui.dart';

import '../../providers/theme_provider.dart';
import 'app_theme.dart';

/// 全局主题切换（深浅 / 换色）的时长与曲线；播放页的封面主题与流光背景同步使用。
const Duration kAppThemeAnimationDuration = Duration(milliseconds: 520);
const Curve kAppThemeAnimationCurve = Curves.easeInOut;

/// 按用户的主题设置构建 [ThemeData]；[seed] 非空时只替换种子色。
ThemeData buildAppTheme(
  ThemeProvider themeProvider,
  Brightness brightness, {
  Color? seed,
}) {
  final Color seedColor = seed ?? themeProvider.effectiveSeedColor;
  final ThemeData base = brightness == Brightness.dark
      ? AppTheme.darkThemeFromSeed(
          seedColor,
          useOledBlack: themeProvider.useOledBlack,
          fontFamily: themeProvider.effectiveFontFamily,
          textColor: themeProvider.customTextColor,
          emphasized: themeProvider.emphasizedTypographyEnabled,
          labelBehavior: themeProvider.navLabelBehavior,
          schemeVariant: themeProvider.colorSchemeVariant,
        )
      : AppTheme.lightThemeFromSeed(
          seedColor,
          fontFamily: themeProvider.effectiveFontFamily,
          textColor: themeProvider.customTextColor,
          emphasized: themeProvider.emphasizedTypographyEnabled,
          labelBehavior: themeProvider.navLabelBehavior,
          schemeVariant: themeProvider.colorSchemeVariant,
        );
  return _applyBackgroundOverrides(base, themeProvider);
}

/// 背景图启用时，把主要页面表面（Scaffold/AppBar/导航栏等）改为透明或半透明，
/// 让底层 [AppBackgroundLayer] 的模糊背景图从间隙透出。关闭时原样返回。
///
/// 卡片（CardTheme）等保持不透明，保证内容可读性；导航栏/抽屉/底部弹层
/// 保留高透明度背景以维持层级感。
///
/// 「文字阴影」开关开启时，同时给全局 textTheme / AppBar 标题附加阴影
/// （见 [AppTheme.textShadowsFor]）；因为整个方法在未启用背景图时提前返回，
/// 阴影天然只在背景图模式下生效。
///
/// 背景是实色的组件（对话框 / 菜单 / SnackBar / Tooltip）反过来要显式钉住
/// 不带阴影的文字样式：它们默认从 textTheme 兜底取样式，否则会连阴影一起
/// 继承过去，而壁纸根本透不到它们后面。页面自绘的实色容器用
/// `NoTextShadow` 包一层。
ThemeData _applyBackgroundOverrides(
  ThemeData base,
  ThemeProvider themeProvider,
) {
  if (!themeProvider.useBackgroundImage) return base;
  final cs = base.colorScheme;
  final withTransparentSurfaces = base.copyWith(
    scaffoldBackgroundColor: Colors.transparent,
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
    ),
    // 公开版偏好：背景模式下底部导航栏/侧栏用很低透明度 surface，
    // 让核心的模糊背景图清晰透出（用户要求更透明）；
    // 同时隐藏选中指示器（胶囊/药丸），避免实色胶囊在壁纸上突兀。
    navigationBarTheme: base.navigationBarTheme.copyWith(
      backgroundColor: cs.surface.withValues(alpha: 0.2),
      indicatorColor: Colors.transparent,
    ),
    navigationRailTheme: base.navigationRailTheme.copyWith(
      backgroundColor: cs.surface.withValues(alpha: 0.2),
      indicatorColor: Colors.transparent,
    ),
    drawerTheme: base.drawerTheme.copyWith(
      backgroundColor: cs.surface.withValues(alpha: 0.96),
    ),
    bottomSheetTheme: base.bottomSheetTheme.copyWith(
      backgroundColor: cs.surfaceContainerHigh.withValues(alpha: 0.97),
    ),
  );
  if (!themeProvider.useTextShadowEffective) return withTransparentSurfaces;

  final shadows = AppTheme.textShadowsFor(
    base.brightness,
    blurRadius: themeProvider.textShadowBlur,
  );
  return withTransparentSurfaces.copyWith(
    appBarTheme: withTransparentSurfaces.appBarTheme.copyWith(
      titleTextStyle:
          withTransparentSurfaces.appBarTheme.titleTextStyle?.copyWith(
        shadows: shadows,
      ),
    ),
    textTheme: AppTheme.applyTextShadows(base.textTheme, shadows),
    primaryTextTheme: AppTheme.applyTextShadows(base.primaryTextTheme, shadows),
    // 实色表面：把 Flutter 的 M3 默认值（都从 textTheme 兜底取）在这里钉死，
    // 取的是 base 里还没加阴影的那份文字层级。
    dialogTheme: base.dialogTheme.copyWith(
      titleTextStyle:
          base.dialogTheme.titleTextStyle ?? base.textTheme.headlineSmall,
      contentTextStyle:
          base.dialogTheme.contentTextStyle ?? base.textTheme.bodyMedium,
    ),
    popupMenuTheme: base.popupMenuTheme.copyWith(
      textStyle: base.popupMenuTheme.textStyle ?? base.textTheme.labelLarge,
    ),
    snackBarTheme: base.snackBarTheme.copyWith(
      contentTextStyle: base.snackBarTheme.contentTextStyle ??
          base.textTheme.bodyMedium?.copyWith(color: cs.onInverseSurface),
    ),
    tooltipTheme: base.tooltipTheme.copyWith(
      textStyle: base.tooltipTheme.textStyle ??
          base.textTheme.bodySmall?.copyWith(color: cs.onInverseSurface),
    ),
  );
}
