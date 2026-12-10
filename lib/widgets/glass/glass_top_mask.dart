import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../providers/theme_provider.dart';

/// 液态玻璃顶栏的透明度渐变遮罩（与参考 FlClash / prism `FloatingHeader` 同款）。
///
/// 直接复用 prism 的 [prism.FloatingHeader]：以页面底色（`surface`）为基色，
/// 从顶部约 90% 不透明度向下按 `easeInOut` 渐隐；[overhang] 让渐变越过栏底再
/// 多画一段，避免出现一条可见的硬边。`fadeStart` 取状态栏高度占比，使状态栏
/// 区域保持不透明、标题行开始逐渐透出下方内容。
///
/// 遮罩越过栏底继续渐隐的高度（dp）。
///
/// 玻璃顶栏下内容顶部留白应把它加进 `glassTopContentInset`，这样首行才从
/// 遮罩完全透明处开始，不会压在半透明渐隐区里。
const double kGlassTopOverhang = 20;

/// 只应在玻璃模式下挂到 `AppBar.flexibleSpace`；关闭玻璃时上层不渲染本组件。
class GlassTopMask extends StatelessWidget {
  const GlassTopMask({super.key, this.overhang = kGlassTopOverhang, this.height});

  /// 越过栏底继续渐隐的高度（dp）。
  final double overhang;

  /// 遮罩自身高度；null 表示铺满宿主（`AppBar.flexibleSpace` 的常规用法）。
  ///
  /// 顶栏带 `bottom`（如搜索框 + 页签）时必须显式给「状态栏 + 工具栏」的高度：
  /// `flexibleSpace` 会覆盖整条 AppBar，渐变会连页签区一起糊住，页签就透不出
  /// 下方滚动的列表了（真机反馈「页签底下透不过内容」即此）。
  final double? height;

  @override
  Widget build(BuildContext context) {
    // 顶栏区域高度 = 状态栏 + 工具栏；fadeStart 让渐隐从标题行开始。
    // 用 viewPadding 而非 padding：`AppBar` 会给内部内容 `removeTop`，
    // padding.top 会被清成 0，渐隐就会从栏顶一路开始、状态栏区域也变透明。
    // 壁纸开启时顶栏下的内容与页面主体共用同一张壁纸；这里若仍画 surface
    // 近实心遮罩，顶栏就变成一条与下方壁纸割裂的深色矩形（用户反馈
    // 「颜色分层 / 外围矩形」）。与 ScrollAwareAppBar「启用背景时完全透明」
    // 的既有口径一致：壁纸开启则整个遮罩不画（FloatingHeader 会把 background
    // 强制 withValues(alpha:0.9)，传透明色反而变成近实心黑，故必须从源头跳过），
    // 让壁纸连续透出；无壁纸时保留原遮罩。
    // 容错：独立子树 / 隔离单测可能未挂 ThemeProvider，此时退化为原行为。
    bool useBackgroundImage = false;
    try {
      useBackgroundImage = context.watch<ThemeProvider>().useBackgroundImage;
    } on ProviderNotFoundException {
      // 无 ThemeProvider：保持原遮罩，不影响隔离场景。
    }
    if (useBackgroundImage) return const SizedBox.shrink();

    final double topInset = MediaQuery.viewPaddingOf(context).top;
    final Color background = Theme.of(context).colorScheme.surface;
    final Widget mask = prism.FloatingHeader(
      backgroundColor: background,
      fadeStart: topInset / (topInset + kToolbarHeight),
      overhang: overhang,
      // FloatingHeader 以 child 布局出 Stack 尺寸；这里铺满给定区域，
      // 渐变层本身由它的 Positioned 负责绘制（child 不参与视觉）。
      child: const SizedBox.expand(),
    );
    if (height == null) return mask;
    return Align(
      alignment: Alignment.topCenter,
      child: SizedBox(height: height, width: double.infinity, child: mask),
    );
  }
}
