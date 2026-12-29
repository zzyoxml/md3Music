import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/layout/bottom_chrome_frost.dart';
import '../../providers/theme_provider.dart';

/// 毛玻璃顶栏的背景层（与底栏共用 `kBottomChromeBlurEnabled` 开关与模糊参数）。
///
/// 用法：在毛玻璃顶栏形态下挂到 `AppBar.flexibleSpace` / `SliverAppBar.flexibleSpace`，
/// 并把栏体本身设为透明背景 / `elevation: 0` / `scrolledUnderElevation: 0` /
/// `surfaceTintColor: Colors.transparent`（与液态玻璃顶栏同一套五件套口径，见
/// `glassAppBar` / `ScrollAwareAppBar`）。
///
/// 视觉与底栏同源：`ClipRect > BackdropFilter(高斯模糊) > 半透明表面色`
/// （tint 复用 [resolveBottomChromeFrostTint]，随壁纸开关取 0.72 / 0.5）。
///
/// **常显，不复用液态玻璃的自动显隐**：毛玻璃栏是实打实的半透明衬底，若也按
/// 「停在顶部 / 列表刷新」淡出，就会直接变成透明栏（真机反馈：下拉筛选后顶栏
/// 直接透明、搜索框和按钮浮在内容上）。这里只要处于毛玻璃形态就整条常驻。
///
/// **不能用 `Opacity` / `FadeTransition` 包 `BackdropFilter`**：它们会插入
/// saveLayer 把 backdrop 隔离掉，模糊会失效（只剩着色变淡）。
class TopBarFrostLayer extends StatelessWidget {
  const TopBarFrostLayer({super.key});

  @override
  Widget build(BuildContext context) {
    final bool useBackgroundImage = _readUseBackgroundImage(context);
    final Color tint = resolveBottomChromeFrostTint(
      Theme.of(context).colorScheme,
      useBackgroundImage: useBackgroundImage,
    );
    // **必须显式铺满**：`AppBar.flexibleSpace` 拿到的可能是松约束（Align / Stack
    // 只给上限不给紧高），而 `ColoredBox` 没有 child 时在松约束下会缩成 0×0，
    // 整层模糊与着色都不可见——真机表现就是「顶栏直接变透明，没有毛玻璃」。
    return SizedBox.expand(
      child: IgnorePointer(
        child: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(
              sigmaX: kBottomChromeBlurSigma,
              sigmaY: kBottomChromeBlurSigma,
            ),
            child: RepaintBoundary(
              child: ColoredBox(color: tint),
            ),
          ),
        ),
      ),
    );
  }

  /// 壁纸开关；隔离单测可能没挂 ThemeProvider，容错退回普通模式（与
  /// `GlassTopMask` 同一处理）。
  bool _readUseBackgroundImage(BuildContext context) {
    try {
      return context.watch<ThemeProvider>().useBackgroundImage;
    } on ProviderNotFoundException {
      return false;
    }
  }
}