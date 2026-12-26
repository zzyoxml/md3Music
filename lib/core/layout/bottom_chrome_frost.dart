/// 底部 chrome 毛玻璃（底部导航栏 + 常驻 MiniPlayer 背景模糊）的开关与共用部件。
///
/// 默认关闭（[kBottomChromeBlurEnabled]）。开启后只在**紧凑布局**（底部
/// NavigationBar 形态，且非液态玻璃 / 非常驻悬浮播放器 / 非桌面外壳 / 非 TV）下：
/// - `ResponsiveScaffold` 把 Scaffold 的 `extendBody` 置真，页面内容延伸到整条
///   底栏下方；
/// - 底部导航栏与常驻 MiniPlayer 合并进 `Scaffold.bottomNavigationBar` 的同一条
///   [BottomChromeFrostBar]（`ClipRect > BackdropFilter > 半透明着色 > 内容`），
///   滚动内容从栏下穿过时被真实高斯模糊；
/// - Scaffold 的 `_BodyBuilder` 把合并栏的实测高度经 `MediaQuery.padding.bottom`
///   传给页面，列表底部留白自动避开整条栏（与液态玻璃 `extendBody` 同一机制）；
/// - 页面与底栏都包在 [BottomChromeFrostScope] 内：MiniPlayer 据此让出自己的
///   不透明底色、交给整条栏共享的模糊底；页面底部留白 helper
///   （`glassBottomContentInset`）据此消费 Scaffold 注入的栏高 padding；
/// - 同一开关也驱动**顶栏毛玻璃**：`app.dart` 的 `MaterialApp.builder` 在
///   Navigator 之上挂一层全局 Scope（push 出来的二级页也生效），紧凑布局内
///   再挂一层 `active=frost` 的 Scope 覆盖（沉浸 / 横屏 rail / 液态玻璃等
///   形态以它为准）；页面顶栏据此走浮层 + 模糊背景（见 `TopBarFrostLayer` /
///   `appBarFloats`）。
///
/// 不生效的形态（液态玻璃 / 悬浮播放器 / 桌面外壳 / TV / 横屏 rail 布局）保持原有
/// 布局与配色不变（`app.dart` 的 `_MainLayoutState` 只在 [bottomChromeBlurActive]
/// 成立时把常驻条交给 `ResponsiveScaffold.bottomChromeLeading`，rail 布局回落
/// 上下排列）。
library;

import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart'
    hide RoundedPolygon, CornerRounding;
import 'package:provider/provider.dart';

import '../../providers/theme_provider.dart';
import '../build_flags.dart';
import '../glass/glass_mode.dart';
import 'responsive_layout.dart';

/// 底部导航栏与常驻 MiniPlayer 的毛玻璃模糊开关（默认关闭）。
final ValueNotifier<bool> kBottomChromeBlurEnabled = ValueNotifier<bool>(false);

/// 毛玻璃模糊当前是否生效（全局口径，不含布局宽度）。
///
/// 只服务「常驻底栏」形态：液态玻璃（自带悬浮 Dock + 悬浮播放器）、悬浮播放器
/// 形态（底部没有常驻条）、桌面外壳与 TV 都有各自既定的底栏语言，不叠加这层
/// 毛玻璃。横屏 rail 布局由 `ResponsiveScaffold` 自行回落（没有底部导航栏）。
bool get bottomChromeBlurActive =>
    kBottomChromeBlurEnabled.value &&
    !kTvBuild &&
    !kDesktopModeEnabled.value &&
    !kSecondaryPlayerEnabled.value &&
    !(kLiquidGlassSupported && kLiquidGlassEnabled.value);

/// 毛玻璃底栏的高斯模糊半径（逻辑像素）。
const double kBottomChromeBlurSigma = 20.0;

/// 毛玻璃底栏的着色：半透明表面色，叠在 [BackdropFilter] 的模糊结果之上。
///
/// 壁纸模式（[useBackgroundImage]）下栏原本就是低透明度透壁纸的观感，这里比
/// 普通模式略透一些，让模糊后的壁纸仍能透出；普通模式取 0.72（与 Mornye 底栏
/// 同档），保证文字图标在模糊内容上的可读性。
Color resolveBottomChromeFrostTint(
  ColorScheme cs, {
  bool useBackgroundImage = false,
}) => cs.surface.withValues(alpha: useBackgroundImage ? 0.5 : 0.72);

/// 标记「当前子树处于毛玻璃底栏 / 顶栏形态」。
///
/// 两层提供：`MaterialApp.builder` 在 Navigator 之上挂全局层（`active =
/// bottomChromeBlurActive`，push 出来的二级页也能拿到）；[ResponsiveScaffold]
/// 的紧凑布局在其内再包一层 `active=frost`（覆盖沉浸 / 横屏 rail 等形态）。
/// 两层都常驻、用 [active] 表达当前是否生效：开关切换只翻转字段值、不换包装
/// 类型，Scaffold 与页面子树原地更新（不重挂、不丢路由/滚动状态）。
///
/// 生效时页面与底栏都在作用域内：MiniPlayer 据此让出自身底色；页面底部留白
/// helper（`glassBottomContentInset`）与顶栏 helper（`appBarFloats` /
/// `glassTopContentInset`）据此判断顶栏是否浮在内容之上、是否叠加毛玻璃顶栏。
class BottomChromeFrostScope extends InheritedWidget {
  const BottomChromeFrostScope({
    super.key,
    required this.active,
    required super.child,
  });

  /// 毛玻璃形态当前是否生效（底栏 + 顶栏共用）。
  final bool active;

  /// 当前是否处于毛玻璃形态。建立 InheritedWidget 依赖：开关切换时消费方
  /// （页面底部留白、页面顶栏浮动/内衬、MiniPlayer 底色、顶栏模糊层）随之重建。
  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<BottomChromeFrostScope>()
          ?.active ??
      false;

  @override
  bool updateShouldNotify(BottomChromeFrostScope oldWidget) =>
      active != oldWidget.active;
}

/// 毛玻璃底栏本体：把子内容画在一层高斯模糊 + 半透明着色之上。
///
/// 结构（与 Mornye 底栏同构）：`ClipRect` 把模糊限制在本栏矩形内（不向外洇开）；
/// `BackdropFilter` 模糊其下方已绘制的页面内容；`ColoredBox` 叠半透明表面色；
/// 子内容（MiniPlayer / NavigationBar）自带底色必须透明（见 [BottomChromeFrostScope]）。
/// 内容再包一层 `RepaintBoundary`：滚动只驱动模糊层重绘，不连带重绘栏内文字图标。
class BottomChromeFrostBar extends StatelessWidget {
  const BottomChromeFrostBar({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bool useBackgroundImage = context.select<ThemeProvider, bool>(
      (ThemeProvider p) => p.useBackgroundImage,
    );
    final Color tint = resolveBottomChromeFrostTint(
      Theme.of(context).colorScheme,
      useBackgroundImage: useBackgroundImage,
    );
    return ClipRect(
      child: BackdropFilter(
        // 非 TV 形态（bottomChromeBlurActive 已在 TV 下关闭），无需 tvBlurSigma
        // 钳制；sigma 20 在手机 GPU 上属常规档。
        filter: ImageFilter.blur(
          sigmaX: kBottomChromeBlurSigma,
          sigmaY: kBottomChromeBlurSigma,
        ),
        child: RepaintBoundary(
          child: ColoredBox(
            color: tint,
            child: child,
          ),
        ),
      ),
    );
  }
}