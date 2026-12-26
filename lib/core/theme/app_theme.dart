import 'dart:io';

import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../providers/theme_provider.dart';
import '../navigation/predictive_back_transition_builder.dart';
import '../services/windows_default_font.dart';
import 'app_dimens.dart';

bool _usesWallpaper(BuildContext context) =>
    context.watch<ThemeProvider?>()?.useBackgroundImage ??
    (Theme.of(context).scaffoldBackgroundColor == Colors.transparent);

/// 壁纸只由 MaterialApp.builder 绘制，转场不再临时叠加局部背景。
/// 与单栏详情路由相同：避让被覆盖的旧页面，返回结束后再显示，防止串影。
Widget _wallpaperSafeTransition(
  BuildContext context,
  PageRoute<dynamic> route,
  Animation<double> secondaryAnimation,
  Widget child,
) {
  final wallpaper = _usesWallpaper(context);
  if (!wallpaper) return child;
  return AnimatedBuilder(
    animation: secondaryAnimation,
    child: child,
    builder: (context, content) => Offstage(
      // 预测性返回仍允许框架预览上一页，不干预系统手势。
      offstage: secondaryAnimation.status != AnimationStatus.dismissed &&
          !route.popGestureInProgress,
      child: content,
    ),
  );
}

class _BgSafeFadeForwardsBuilder extends PageTransitionsBuilder {
  const _BgSafeFadeForwardsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => _wallpaperSafeTransition(
    context, route, secondaryAnimation,
    const FadeForwardsPageTransitionsBuilder().buildTransitions(
      route, context, animation, secondaryAnimation, child,
    ),
  );
}

/// 保留 Android 的预测性返回，普通返回同样共享唯一全局壁纸。
///
/// 只做视觉：预测手势由全局 `BackCoordinator` 统一仲裁并驱动目标路由，
/// 这里不再使用会挂每路由 observer 的 stock `PredictiveBackPageTransitionsBuilder`。
class BgSafePredictiveBackBuilder extends PageTransitionsBuilder {
  const BgSafePredictiveBackBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => _wallpaperSafeTransition(
    context, route, secondaryAnimation,
    const AppPredictiveBackPageTransitionsBuilder().buildTransitions(
      route, context, animation, secondaryAnimation, child,
    ),
  );
}

/// 桌面壁纸模式不走会绘制实色遮罩的 Zoom 转场；非壁纸模式保持原样。
class _BgSafeDesktopBuilder extends PageTransitionsBuilder {
  const _BgSafeDesktopBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (!_usesWallpaper(context)) {
      return const ZoomPageTransitionsBuilder().buildTransitions(
        route, context, animation, secondaryAnimation, child,
      );
    }
    return const _BgSafeFadeForwardsBuilder().buildTransitions(
      route, context, animation, secondaryAnimation, child,
    );
  }
}

class AppTheme {
  AppTheme._();

  /// 8 个预设种子色，取自 Material 3 官方 Theme Builder 的 key tone 40。
  /// 顺序：色环顺序（蓝→紫→青→绿→黄→橙→红→粉）。
  /// 索引 0 是默认色，与 [defaultSeedColor] 保持一致。
  static const List<Color> presetSeedColors = [
    Color(0xFF0061A4), // 蓝（默认）
    Color(0xFF6750A4), // 紫（M3 默认）
    Color(0xFF006A6A), // 青绿
    Color(0xFF386A20), // 绿
    Color(0xFF7E5700), // 黄
    Color(0xFF8C4A00), // 橙
    Color(0xFFB3261E), // 红
    Color(0xFF984061), // 粉
  ];

  /// 默认种子色（蓝色），用于未启用系统主题色且未手动选择时的兜底。
  /// 必须独立定义为 const，不能引用 [presetSeedColors] 的索引（非常量表达式）。
  static const Color defaultSeedColor = Color(0xFF0061A4);

  /// 默认色彩生成算法：`tonalSpot` 与 M3 baseline 逐值一致，
  /// 保证未改设置前观感零变化（MD3E 变体由用户 opt-in）。
  static const DynamicSchemeVariant defaultSchemeVariant =
      DynamicSchemeVariant.tonalSpot;

  /// 设置页「配色风格」可选的档位，顺序即切换器按钮顺序。
  ///
  /// 只暴露观感差异明确、且在本仓动态取色链路上验证过的档位：
  /// - `tonalSpot`：M3 默认（低彩度粉彩，与旧版逐值一致）
  /// - `expressive`：MD3E 表现力变体（互补色相旋转，最具辨识度）
  /// - `vibrant`：高彩度，主色更艳
  /// - `fidelity`：忠于封面/种子色本身，不偏移色相
  /// `monochrome`/`neutral` 会抽掉动态取色的卖点，`content`/`rainbow`/`fruitSalad`
  /// 偏移过大易与封面主色冲突，均不列入可选档。
  static const List<DynamicSchemeVariant> selectableSchemeVariants = [
    DynamicSchemeVariant.tonalSpot,
    DynamicSchemeVariant.expressive,
    DynamicSchemeVariant.vibrant,
    DynamicSchemeVariant.fidelity,
  ];

  /// 把持久化的枚举下标归一为合法档位。
  ///
  /// 下标来自 SharedPreferences，可能在版本回退后越界或指向已移除的档位，
  /// 一律回落到 [defaultSchemeVariant]，避免 `values[index]` 抛 RangeError。
  static DynamicSchemeVariant schemeVariantFromIndex(int? index) {
    if (index == null ||
        index < 0 ||
        index >= DynamicSchemeVariant.values.length) {
      return defaultSchemeVariant;
    }
    return DynamicSchemeVariant.values[index];
  }

  // CJK 字体回退链 - 按平台优先级排序:
  // 1) Web 浏览器(Windows + Edge) 优先用系统自带的 "Microsoft YaHei" (无需下载)
  // 2) macOS / iOS: PingFang SC
  // 3) Linux: WenQuanYi Micro Hei
  // 4) 通用 sans-serif（Android 上解析为系统默认字体，含系统 CJK 支持）
  // 注意：不把任何打包字体放入全局回退链——否则「系统默认」模式下 CJK 也会
  // 回退到打包字体，导致与字体选项显示不一致（用户反馈过此问题）。
  // （内置 SimHei 已移除；自定义字体由「自定义字体」模式按需 FontLoader 注册。）
  static const List<String> _cjkFontFallback = [
    'Microsoft YaHei',
    'Microsoft YaHei UI',
    'PingFang SC',
    'Hiragino Sans GB',
    'WenQuanYi Micro Hei',
    'Source Han Sans CN',
    'Source Han Sans SC',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'sans-serif',
  ];

  static ThemeData get lightTheme {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: defaultSeedColor,
      brightness: Brightness.light,
    );
    return _buildTheme(colorScheme, Brightness.light);
  }

  static ThemeData get darkTheme {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: defaultSeedColor,
      brightness: Brightness.dark,
    );
    return _buildTheme(colorScheme, Brightness.dark);
  }

  /// 根据传入的种子色构建浅色主题。
  ///
  /// 用于「莫奈色」开关启用时，由 ThemeProvider 传入系统提取的主色。
  ///
  /// [fontFamily] 控制全局字体：
  /// - null：使用系统字体优先（让 Flutter 走系统字体链）
  /// - 'UserCustomFont'：使用用户通过 SAF 选择并加载的自定义字体
  ///
  /// [schemeVariant] 是色彩生成算法（MD3E ColorSpec）：默认 [DynamicSchemeVariant.tonalSpot]
  /// 与 M3 baseline 完全一致；`expressive`/`vibrant` 等为 MD3E 的表现力变体，由设置项 opt-in。
  static ThemeData lightThemeFromSeed(
    Color seedColor, {
    String? fontFamily,
    Color? textColor,
    bool emphasized = true,
    NavigationDestinationLabelBehavior labelBehavior =
        NavigationDestinationLabelBehavior.onlyShowSelected,
    DynamicSchemeVariant schemeVariant = defaultSchemeVariant,
  }) {
    var colorScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: Brightness.light,
      dynamicSchemeVariant: schemeVariant,
    );
    if (textColor != null) {
      colorScheme = colorScheme.copyWith(
        onSurface: textColor,
        onSurfaceVariant: Color.lerp(textColor, colorScheme.surface, 0.25)!,
      );
    }
    return _buildTheme(
      colorScheme,
      Brightness.light,
      fontFamily: fontFamily,
      emphasized: emphasized,
      labelBehavior: labelBehavior,
    );
  }

  /// 根据传入的种子色构建深色主题。
  ///
  /// [useOledBlack] 为 true 时启用 OLED 纯黑变体：
  /// 将 [ColorScheme] 的 surface 系列覆盖为 [Colors.black] / 极深灰，
  /// 保留 onSurface 等前景色不变（保证对比度），
  /// surfaceContainerHigh/Highest 用极深灰保留卡片层级感。
  ///
  /// [fontFamily] 控制全局字体，参见 [lightThemeFromSeed]。
  static ThemeData darkThemeFromSeed(
    Color seedColor, {
    bool useOledBlack = false,
    String? fontFamily,
    Color? textColor,
    bool emphasized = true,
    NavigationDestinationLabelBehavior labelBehavior =
        NavigationDestinationLabelBehavior.onlyShowSelected,
    DynamicSchemeVariant schemeVariant = defaultSchemeVariant,
  }) {
    var colorScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: Brightness.dark,
      dynamicSchemeVariant: schemeVariant,
    );
    if (useOledBlack) {
      // 保留动态取色的色相与彩度，只重映射明度，对齐 One UI Focus Block 分层。
      Color oledLayer(Color base, double lightness) =>
          HSLColor.fromColor(base).withLightness(lightness).toColor();

      colorScheme = colorScheme.copyWith(
        // 仅最底层保留纯黑：关闭 OLED 像素、与边框融合
        surface: Colors.black,
        surfaceContainerLowest: Colors.black,
        surfaceContainerLow: oledLayer(colorScheme.surfaceContainerLow, 0.08),
        surfaceContainer: oledLayer(colorScheme.surfaceContainer, 0.10),
        surfaceContainerHigh: oledLayer(colorScheme.surfaceContainerHigh, 0.14),
        surfaceContainerHighest:
            oledLayer(colorScheme.surfaceContainerHighest, 0.18),
        outlineVariant: oledLayer(colorScheme.outlineVariant, 0.24),
        // 色相已直接写入各阶表面，关闭 elevation 自动二次混色
        surfaceTint: Colors.transparent,
      );
    }
    if (textColor != null) {
      colorScheme = colorScheme.copyWith(
        onSurface: textColor,
        onSurfaceVariant: Color.lerp(textColor, colorScheme.surface, 0.25)!,
      );
    }
    return _buildTheme(
      colorScheme,
      Brightness.dark,
      fontFamily: fontFamily,
      emphasized: emphasized,
      labelBehavior: labelBehavior,
      useOledBlack: useOledBlack,
    );
  }

  static ThemeData _buildTheme(
    ColorScheme colorScheme,
    Brightness brightness, {
    String? fontFamily,
    bool emphasized = true,
    NavigationDestinationLabelBehavior labelBehavior =
        NavigationDestinationLabelBehavior.onlyShowSelected,
    bool useOledBlack = false,
  }) {
    final isLight = brightness == Brightness.light;
    final tintColor = useOledBlack ? Colors.transparent : colorScheme.surfaceTint;
    final sheetColor = useOledBlack
        ? colorScheme.surfaceContainerHigh
        : colorScheme.surfaceContainerLow;
    final barrierColor =
        useOledBlack ? Colors.black.withValues(alpha: 0.65) : Colors.black54;

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      brightness: brightness,
      // 壁纸模式共享全局背景，避免转场临时背景交接时闪色。
      // 其余平台（iOS/macOS）保留系统默认 Cupertino 过渡。
      pageTransitionsTheme: PageTransitionsTheme(
        builders: {
          // 非手势时与 FadeForwards 相同；有系统返回手势才跟手。
          TargetPlatform.android: const BgSafePredictiveBackBuilder(),
          TargetPlatform.windows: const _BgSafeDesktopBuilder(),
          TargetPlatform.linux: const _BgSafeDesktopBuilder(),
        },
      ),
      // fontFamily 为 null 时，Flutter 会走系统字体链（Android 上是 Roboto +
      // Noto Sans CJK），符合"优先展示用户手机字体"需求。
      // fontFamilyFallback 兜底链保证系统字体缺字符时仍能命中候选。
      fontFamily: fontFamily,
      fontFamilyFallback: _cjkFontFallback,
      scaffoldBackgroundColor: colorScheme.surface,
      cardTheme: CardThemeData(
        elevation: useOledBlack ? 0 : (isLight ? 1 : 1),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(useOledBlack ? 24 : 16),
        ),
        color: colorScheme.surfaceContainer,
        surfaceTintColor: tintColor,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: colorScheme.surface,
        foregroundColor: colorScheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: useOledBlack ? 0 : (isLight ? 3 : 1),
        surfaceTintColor: tintColor,
        centerTitle: true,
        // 显式设置状态栏样式，避免 ScrollAwareAppBar 透明背景时
        // Flutter 根据 Colors.transparent（luminance=0）误判为深色背景，
        // 导致浅色主题下状态栏图标变白看不清。
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness:
              isLight ? Brightness.dark : Brightness.light,
          statusBarBrightness:
              isLight ? Brightness.light : Brightness.dark,
        ),
        // 显式传 fontFamily，确保 AppBar 标题在切换自定义字体时立即生效
        // （ThemeData.fontFamily 不会自动注入到 *ThemeData 中独立设置的 TextStyle）
        titleTextStyle: _buildTextStyle(
          colorScheme.onSurface,
          22,
          FontWeight.w400,
          fontFamily: fontFamily,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        // 高度不在此配置：responsive_layout 的 NavigationBar 分支按 labelBehavior
        // 显式传 height（44/64，见其 _buildCompactLayout），主题值永远被覆盖。
        backgroundColor: colorScheme.surface,
        // 关闭原生 NavigationIndicator：胶囊由 responsive_layout 的
        // _CapsuleBounce 自定义绘制（外观与原一致），以支持点击后胶囊
        // 水平超出回弹动画；背景图模式下 _CapsuleBounce 隐藏胶囊。
        indicatorColor: Colors.transparent,
        surfaceTintColor: tintColor,
        elevation: 0,
        // 底栏文字行为：由用户设置控制（始终显示 / 仅当前页 / 始终不显示）。
        // NavigationDestination.label 仍需传（API 必填），作为无障碍朗读文本。
        labelBehavior: labelBehavior,
        iconTheme: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return IconThemeData(color: colorScheme.onSecondaryContainer);
          }
          return IconThemeData(color: colorScheme.onSurfaceVariant);
        }),
        // 显式传 fontFamily：NavigationBar 的 labelTextStyle 走 WidgetStateProperty，
        // 不会自动合并 ThemeData.fontFamily，必须显式指定才能让 tab 栏文字跟随自定义字体
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return _buildTextStyle(
              colorScheme.onSecondaryContainer,
              12,
              FontWeight.w600,
              fontFamily: fontFamily,
            );
          }
          return _buildTextStyle(
            colorScheme.onSurfaceVariant,
            12,
            FontWeight.w500,
            fontFamily: fontFamily,
          );
        }),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: colorScheme.surface,
        // 关闭原生 indicator：胶囊由 _CapsuleBounce 自定义绘制（同 navigationBar）
        indicatorColor: Colors.transparent,
        elevation: 0,
        minWidth: 80,
        minExtendedWidth: 256,
        // labelType 不在此配置：responsive_layout 的 NavigationRail 分支按
        // 「底部导航栏文字」三档显式传 labelType（见其 _buildRailLayout），
        // 主题值永远被覆盖。
        selectedIconTheme: IconThemeData(
          color: colorScheme.onSecondaryContainer,
        ),
        unselectedIconTheme: IconThemeData(color: colorScheme.onSurfaceVariant),
        selectedLabelTextStyle: _buildTextStyle(
          colorScheme.onSecondaryContainer,
          12,
          FontWeight.w600,
          fontFamily: fontFamily,
        ),
        unselectedLabelTextStyle: _buildTextStyle(
          colorScheme.onSurfaceVariant,
          12,
          FontWeight.w500,
          fontFamily: fontFamily,
        ),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: colorScheme.surface,
        surfaceTintColor: tintColor,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: sheetColor,
        surfaceTintColor: tintColor,
        modalBarrierColor: barrierColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: colorScheme.primaryContainer,
        foregroundColor: colorScheme.onPrimaryContainer,
        elevation: 3,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colorScheme.surfaceContainerLow,
        selectedColor: colorScheme.secondaryContainer,
        // 显式传 fontFamily：搜索历史/热门搜索 chip 的 label 走这里，
        // 不指定的话不会跟随 ThemeData.fontFamily
        labelStyle: _buildTextStyle(
          colorScheme.onSurface,
          14,
          FontWeight.w500,
          fontFamily: fontFamily,
        ),
        secondaryLabelStyle: _buildTextStyle(
          colorScheme.onSecondaryContainer,
          14,
          FontWeight.w500,
          fontFamily: fontFamily,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        side: BorderSide(color: colorScheme.outlineVariant),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: colorScheme.primary,
        inactiveTrackColor: colorScheme.secondaryContainer,
        thumbColor: colorScheme.primary,
        overlayColor: colorScheme.primary.withValues(alpha: 0.12),
        // 現行 M3 滑桿：粗軌道、豎條滑塊，與 M3ESlider 一致。
        // ignore: deprecated_member_use
        year2023: false,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: colorScheme.primary,
        linearTrackColor: colorScheme.surfaceContainerHighest,
      ),
      listTileTheme: ListTileThemeData(
        iconColor: colorScheme.onSurfaceVariant,
        textColor: colorScheme.onSurface,
        selectedColor: colorScheme.primary,
        selectedTileColor: colorScheme.secondaryContainer,
      ),
      dividerTheme: DividerThemeData(
        color: colorScheme.outlineVariant,
        thickness: useOledBlack ? 0.5 : 1,
      ),
      // ===================== MD3E 组件主题（批次 2）=====================
      //
      // 目的：把散落在各页面的「组件默认外观」收口到主题层，页面不再各自
      // 手写 shape/色，全站一致性由一处保证。**只设 shape / color / textStyle
      // 三类字段，绝不设 minimumSize / padding / constraints / visualDensity**
      // —— 那些是布局尺寸，各页面有紧凑与 TV 10-foot 两套取值，主题一接管就会
      // 顶坏既有布局（尤其 TV）。这条是本区块的硬约束。
      //
      // 形状语汇对齐 MD3E「形状多样性」：按钮走全圆角（StadiumBorder，M3E
      // 按钮即胶囊），图标钮走圆角方（AppRadius.md），弹层/菜单走
      // AppRadius.xl（28），与既有 bottomSheetTheme 的 28 同心。
      //
      // 克制项：封面仍为 6dp 圆角矩形（AppRadius.cover，用户明确偏好），
      // 本区块不碰任何封面相关组件。

      // ── 按钮族（仓内 131 Filled / 140 Text / 20 Outlined / 171 IconButton）──
      // 形状取 StadiumBorder，与 M3E 按钮规范一致；四族共用同一圆角语汇，
      // 避免「胶囊按钮旁边站着直角按钮」。
      filledButtonTheme: const FilledButtonThemeData(
        style: ButtonStyle(shape: WidgetStatePropertyAll(StadiumBorder())),
      ),
      textButtonTheme: const TextButtonThemeData(
        style: ButtonStyle(shape: WidgetStatePropertyAll(StadiumBorder())),
      ),
      outlinedButtonTheme: const OutlinedButtonThemeData(
        style: ButtonStyle(shape: WidgetStatePropertyAll(StadiumBorder())),
      ),
      // 图标钮：正圆（CircleBorder）。不用圆角矩形——顶栏/播放页的图标钮在
      // 观感上要么是胶囊要么是圆，圆角方会读成「没对齐的小方块」。
      // 与按钮族的 StadiumBorder 同属圆润语汇，视觉上互相自洽。
      iconButtonTheme: const IconButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(CircleBorder()),
        ),
      ),

      // ── 弹层族 ──
      // 对话框：28dp 圆角 + surfaceContainerHigh，与 bottomSheet 的 28 同心。
      // 不设 titleTextStyle/contentTextStyle：仓内 dialog 各自带文案样式，
      // 主题强塞会覆盖掉字号偏好（受「显示大小」与自定义字体影响）。
      dialogTheme: DialogThemeData(
        backgroundColor: colorScheme.surfaceContainerHigh,
        surfaceTintColor: tintColor,
        elevation: useOledBlack ? 0 : (isLight ? 3 : 6),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.xl)),
        ),
        // 遮罩统一压暗：弹层在壁纸/玻璃背景上仍要有明确层级。
        barrierColor: barrierColor,
      ),
      // 弹出菜单：与对话框同一 28dp 语汇；条目文字显式带 fontFamily，
      // 否则自定义字体下菜单文字不跟随（与 chipTheme 同一个坑）。
      popupMenuTheme: PopupMenuThemeData(
        color: colorScheme.surfaceContainerHigh,
        surfaceTintColor: tintColor,
        elevation: useOledBlack ? 0 : (isLight ? 3 : 6),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.lg)),
        ),
        textStyle: _buildTextStyle(
          colorScheme.onSurface,
          14,
          FontWeight.w400,
          fontFamily: fontFamily,
        ),
        labelTextStyle: WidgetStatePropertyAll(
          _buildTextStyle(
            colorScheme.onSurfaceVariant,
            12,
            FontWeight.w500,
            fontFamily: fontFamily,
          ),
        ),
      ),

      // ── 选择族 ──
      // Switch：只给轨道/滑块取色，不设 materialTapTargetSize 与 padding
      // （那是尺寸，见区块头硬约束）。
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return colorScheme.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) {
            return colorScheme.onPrimary;
          }
          return colorScheme.outline;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return colorScheme.surfaceContainerHighest;
          }
          if (states.contains(WidgetState.selected)) {
            return colorScheme.primary;
          }
          return colorScheme.surfaceContainerHighest;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.transparent;
          return colorScheme.outline;
        }),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (!states.contains(WidgetState.selected)) {
            return Colors.transparent;
          }
          return states.contains(WidgetState.disabled)
              ? colorScheme.onSurface.withValues(alpha: 0.38)
              : colorScheme.primary;
        }),
        checkColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? colorScheme.surface
              : colorScheme.onPrimary,
        ),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.xs)),
        ),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return colorScheme.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) {
            return colorScheme.primary;
          }
          return colorScheme.onSurfaceVariant;
        }),
      ),
      // 分段按钮：MD3E 的形态是「圆角芯片串」，两端大圆角、中间小圆角由
      // 组件自身处理；这里只给整体形状与取色，不改尺寸。
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: const WidgetStatePropertyAll(StadiumBorder()),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return colorScheme.secondaryContainer;
            }
            return colorScheme.surfaceContainerHighest;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return colorScheme.onSecondaryContainer;
            }
            return colorScheme.onSurfaceVariant;
          }),
        ),
      ),

      // ── 导航族 ──
      // TabBar：指示器改胶囊（MD3E 语汇），文字色与字体显式声明。
      // 只影响未显式传 indicator 的 TabBar —— 播放页标签条与玻璃 TabBar
      // 都自带 indicator，它们不受影响（验收须重点看这两处）。
      tabBarTheme: TabBarThemeData(
        indicatorSize: TabBarIndicatorSize.label,
        indicatorColor: colorScheme.primary,
        dividerColor: colorScheme.outlineVariant,
        labelColor: colorScheme.primary,
        unselectedLabelColor: colorScheme.onSurfaceVariant,
        labelStyle: _buildTextStyle(
          colorScheme.primary,
          14,
          FontWeight.w600,
          fontFamily: fontFamily,
        ),
        unselectedLabelStyle: _buildTextStyle(
          colorScheme.onSurfaceVariant,
          14,
          FontWeight.w500,
          fontFamily: fontFamily,
        ),
      ),

      // ── 搜索族 ──
      // SearchBar：全圆角（M3 SearchBar 规范），填充 surfaceContainerHigh。
      // 不设 padding/constraints —— 搜索页显式传了自己的高度与内衬，
      // 主题若设尺寸会与之打架（search_page.dart 的 _buildSearchField）。
      searchBarTheme: SearchBarThemeData(
        backgroundColor: WidgetStatePropertyAll(
          colorScheme.surfaceContainerHigh,
        ),
        surfaceTintColor: WidgetStatePropertyAll(tintColor),
        elevation: const WidgetStatePropertyAll(0),
        shape: const WidgetStatePropertyAll(StadiumBorder()),
        textStyle: WidgetStatePropertyAll(
          _buildTextStyle(
            colorScheme.onSurface,
            16,
            FontWeight.w400,
            fontFamily: fontFamily,
          ),
        ),
        hintStyle: WidgetStatePropertyAll(
          _buildTextStyle(
            colorScheme.onSurfaceVariant,
            16,
            FontWeight.w400,
            fontFamily: fontFamily,
          ),
        ),
      ),

      // ── 反馈族 ──
      // SnackBar：Windows 端通知宿主（desktop_snack_host.dart）呈现；第三方/系统
      // 路径仍可能弹，配色/圆角对齐主题以免出现「一块反色空条」。
      // 圆角取 lg(16)：顶部横幅比底部 snackbar 面积大，8 偏生硬。
      // 底色取 secondaryContainer 而非 inverseSurface：后者是 M3 反色表面、
      // 色调整体偏中性灰，莫奈色（动态取色 seed）下看不出主色；容器色带 seed
      // 色调，浅/深色主题下文字对比度都由 onSecondaryContainer 保证。
      snackBarTheme: SnackBarThemeData(
        backgroundColor: colorScheme.secondaryContainer,
        contentTextStyle: _buildTextStyle(
          colorScheme.onSecondaryContainer,
          14,
          FontWeight.w400,
          fontFamily: fontFamily,
        ),
        // 底色是 secondaryContainer，inversePrimary 只配 inverseSurface。
        actionTextColor: colorScheme.onSecondaryContainer,
        behavior: SnackBarBehavior.floating,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(AppRadius.lg)),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: colorScheme.inverseSurface,
          borderRadius: AppRadius.smAll,
        ),
        textStyle: _buildTextStyle(
          colorScheme.onInverseSurface,
          12,
          FontWeight.w400,
          fontFamily: fontFamily,
        ),
        waitDuration: const Duration(milliseconds: 500),
      ),
      badgeTheme: BadgeThemeData(
        backgroundColor: colorScheme.error,
        textColor: colorScheme.onError,
        textStyle: _buildTextStyle(
          colorScheme.onError,
          11,
          FontWeight.w600,
          fontFamily: fontFamily,
        ),
      ),

      // ── 低频但补齐即零成本 ──
      expansionTileTheme: ExpansionTileThemeData(
        iconColor: colorScheme.primary,
        collapsedIconColor: colorScheme.onSurfaceVariant,
        textColor: colorScheme.onSurface,
        collapsedTextColor: colorScheme.onSurface,
      ),
      toggleButtonsTheme: ToggleButtonsThemeData(
        color: colorScheme.onSurfaceVariant,
        selectedColor: colorScheme.onSecondaryContainer,
        fillColor: colorScheme.secondaryContainer,
        borderRadius: AppRadius.smAll,
        borderColor: colorScheme.outlineVariant,
        selectedBorderColor: colorScheme.outline,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: colorScheme.primary,
        selectionColor: colorScheme.primary.withValues(alpha: 0.3),
        selectionHandleColor: colorScheme.primary,
      ),
      bottomAppBarTheme: BottomAppBarThemeData(
        color: colorScheme.surfaceContainer,
        surfaceTintColor: tintColor,
        elevation: 0,
      ),
      // 显式把 fontFamily 注入 textTheme：发现页"每日推荐"标题、搜索页"搜索历史"/"热门搜索"标题
      // 都用 Theme.of(context).textTheme.titleLarge/titleMedium，必须显式 apply 才能跟随自定义字体
      textTheme: _buildTextTheme(
        colorScheme,
        fontFamily: fontFamily,
        emphasized: emphasized,
      ),
      primaryTextTheme: _buildTextTheme(
        colorScheme,
        fontFamily: fontFamily,
        emphasized: emphasized,
      ),
      // 全局 M3E 弹层主题：背景跟随 colorScheme（OLED 纯黑等覆盖自动生效），
      // 并把默认 24px 内边距置零，避免各弹层被内缩。
      // 97% 不透明度与公开版 `_applyBackgroundOverrides` 里的 bottomSheetTheme
      // 保持一致（让背景图透出）；若在此处写死为全不透明，弹层会比其它 surface 更实。
      extensions: <ThemeExtension<dynamic>>[
        M3EBottomSheetThemeData(
          style: M3EBottomSheetStyle(
            backgroundColor: sheetColor.withValues(
              alpha: 0.97,
            ),
            borderRadius: 28,
            padding: EdgeInsets.zero,
          ),
        ),
      ],
    );
  }

  /// 文字阴影磅数（阴影模糊半径）的默认值与可调范围：设置页滑块与
  /// [textShadowsFor] 共用，0 表示不模糊（只剩 1dp 偏移的硬阴影）。
  static const double defaultTextShadowBlur = 4.0;
  static const double minTextShadowBlur = 0.0;
  static const double maxTextShadowBlur = 50.0;

  /// 文字阴影：仅在启用自定义背景图片时使用（见 `_applyBackgroundOverrides`）。
  ///
  /// 取与文字色相反的柔和光晕，保证文字在模糊壁纸上仍有足够对比度：
  /// - 浅色主题（深色文字）→ 白色光晕
  /// - 深色主题（浅色文字）→ 黑色投影
  ///
  /// [blurRadius] 是用户在设置里调的「阴影磅数」，范围见
  /// [minTextShadowBlur] / [maxTextShadowBlur]。
  ///
  /// 高斯模糊会把同一份「墨水」摊到越来越大的面积上：只加大 blurRadius 的话，
  /// 单层阴影的峰值不透明度反而随磅数下降，10 磅往上肉眼几乎看不出变化。
  /// 所以磅数越高就同步补偿浓度：不透明度 0.6 → 0.95，并叠加同一层阴影
  /// （n 层叠上去的覆盖率是 1-(1-a)^n），让整个滑块行程都有可见差别。
  /// 默认磅数及以下仍是原来的单层 0.6，观感与绘制开销都不变。
  static List<Shadow> textShadowsFor(
    Brightness brightness, {
    double blurRadius = defaultTextShadowBlur,
  }) {
    final isLight = brightness == Brightness.light;
    final blur = blurRadius.clamp(minTextShadowBlur, maxTextShadowBlur);
    final t =
        ((blur - defaultTextShadowBlur) /
                (maxTextShadowBlur - defaultTextShadowBlur))
            .clamp(0.0, 1.0);
    final shadow = Shadow(
      color: (isLight ? Colors.white : Colors.black).withValues(
        alpha: 0.6 + 0.35 * t,
      ),
      blurRadius: blur,
      offset: const Offset(0, 1),
    );
    return List<Shadow>.filled(1 + (3 * t).round(), shadow);
  }

  /// 给 [base] 的所有文字层级统一附加 [shadows]
  /// （TextTheme.apply 不支持 shadows，只能逐级 copyWith）。
  static TextTheme applyTextShadows(TextTheme base, List<Shadow> shadows) {
    TextStyle? withShadows(TextStyle? style) => style?.copyWith(shadows: shadows);
    return base.copyWith(
      displayLarge: withShadows(base.displayLarge),
      displayMedium: withShadows(base.displayMedium),
      displaySmall: withShadows(base.displaySmall),
      headlineLarge: withShadows(base.headlineLarge),
      headlineMedium: withShadows(base.headlineMedium),
      headlineSmall: withShadows(base.headlineSmall),
      titleLarge: withShadows(base.titleLarge),
      titleMedium: withShadows(base.titleMedium),
      titleSmall: withShadows(base.titleSmall),
      bodyLarge: withShadows(base.bodyLarge),
      bodyMedium: withShadows(base.bodyMedium),
      bodySmall: withShadows(base.bodySmall),
      labelLarge: withShadows(base.labelLarge),
      labelMedium: withShadows(base.labelMedium),
      labelSmall: withShadows(base.labelSmall),
    );
  }

  /// 去掉 [base] 各文字层级上的阴影。
  ///
  /// 文字背景是实色时壁纸被完全盖住，阴影没有可读性收益，只会让文字发虚，
  /// 所以实色表面上的文字一律不带阴影（见 `NoTextShadow`）。
  /// 全局没开阴影时是无操作（空阴影列表与无阴影渲染一致）。
  static TextTheme stripTextShadows(TextTheme base) =>
      applyTextShadows(base, const <Shadow>[]);

  /// 单个 [TextStyle] 版的 [stripTextShadows]。
  static TextStyle? withoutTextShadow(TextStyle? style) =>
      style?.copyWith(shadows: const <Shadow>[]);

  static TextStyle _buildTextStyle(
    Color color,
    double size,
    FontWeight weight, {
    String? fontFamily,
  }) {
    return TextStyle(
      color: color,
      fontSize: size,
      fontWeight: weight,
      // 显式指定 fontFamily：未指定时 Flutter 不会自动从 ThemeData.fontFamily 继承
      // （仅在 DefaultTextStyle 合并路径下继承；*ThemeData 中独立设置的 TextStyle 不走该路径）
      fontFamily: fontFamily,
      letterSpacing: size >= 20 ? 0 : 0.25,
      height: size >= 20 ? 1.3 : 1.4,
    );
  }

  static TextTheme _buildTextTheme(
    ColorScheme colorScheme, {
    String? fontFamily,
    bool emphasized = true,
  }) {
    final base = TextTheme(
      displayLarge: TextStyle(
        fontSize: 57,
        fontWeight: FontWeight.w400,
        height: 1.12,
        letterSpacing: -0.25,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      displayMedium: TextStyle(
        fontSize: 45,
        fontWeight: FontWeight.w400,
        height: 1.16,
        letterSpacing: 0,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      displaySmall: TextStyle(
        fontSize: 36,
        fontWeight: FontWeight.w400,
        height: 1.22,
        letterSpacing: 0,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      headlineLarge: TextStyle(
        fontSize: 32,
        fontWeight: FontWeight.w400,
        height: 1.25,
        letterSpacing: 0,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      headlineMedium: TextStyle(
        fontSize: 28,
        fontWeight: FontWeight.w400,
        height: 1.29,
        letterSpacing: 0,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      headlineSmall: TextStyle(
        fontSize: 24,
        fontWeight: FontWeight.w400,
        height: 1.33,
        letterSpacing: 0,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      titleLarge: TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w600,
        height: 1.27,
        letterSpacing: 0,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      titleMedium: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        height: 1.5,
        letterSpacing: 0.15,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      titleSmall: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        height: 1.43,
        letterSpacing: 0.1,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      bodyLarge: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w400,
        height: 1.5,
        letterSpacing: 0.5,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      bodyMedium: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w400,
        height: 1.43,
        letterSpacing: 0.25,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      bodySmall: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w400,
        height: 1.33,
        letterSpacing: 0.4,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      labelLarge: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w600,
        height: 1.43,
        letterSpacing: 0.1,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      labelMedium: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        height: 1.33,
        letterSpacing: 0.5,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
      labelSmall: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w500,
        height: 1.45,
        letterSpacing: 0.5,
        color: colorScheme.onSurface,
        fontFamily: fontFamily,
      ),
    );
    // M3E 强调排版：统一提升字重并写入 wght/opsz 字轴。
    // rond 固定 0：不引入圆角字轴，避免改变字形。
    final TextTheme result =
        emphasized ? M3ETypography.emphasized(base, rond: 0) : base;
    return _clampTextThemeWeightToBundled(result, fontFamily);
  }

  /// Windows 使用内置字体（单档 Medium 500）时，把 TextTheme 里所有高于 500 的
  /// 字重回落到 500：Skia 对单实例静态字体请求更粗字重时会做假粗体合成
  /// （机械加粗、边缘发糊、小字号尤其明显）。真实字形渲染更清晰。非 Windows /
  /// 内置字体未加载 / 自定义字体不受影响（[WindowsDefaultFont.bundledAwareFontWeight]
  /// 已按平台与加载状态门控）。
  static TextTheme _clampTextThemeWeightToBundled(
      TextTheme theme, String? fontFamily) {
    if (!Platform.isWindows ||
        fontFamily != WindowsDefaultFont.loadedFamily) {
      return theme;
    }
    // 本文件在 _buildTextTheme 中显式构造了全部 15 个档位，钳制时可安全取非空。
    final clamp = (TextStyle s) => s.copyWith(
          fontWeight: WindowsDefaultFont.bundledAwareFontWeight(
              s.fontWeight ?? FontWeight.w400),
        );
    return theme.copyWith(
      displayLarge: clamp(theme.displayLarge!),
      displayMedium: clamp(theme.displayMedium!),
      displaySmall: clamp(theme.displaySmall!),
      headlineLarge: clamp(theme.headlineLarge!),
      headlineMedium: clamp(theme.headlineMedium!),
      headlineSmall: clamp(theme.headlineSmall!),
      titleLarge: clamp(theme.titleLarge!),
      titleMedium: clamp(theme.titleMedium!),
      titleSmall: clamp(theme.titleSmall!),
      bodyLarge: clamp(theme.bodyLarge!),
      bodyMedium: clamp(theme.bodyMedium!),
      bodySmall: clamp(theme.bodySmall!),
      labelLarge: clamp(theme.labelLarge!),
      labelMedium: clamp(theme.labelMedium!),
      labelSmall: clamp(theme.labelSmall!),
    );
  }
}
