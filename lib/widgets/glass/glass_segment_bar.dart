import 'package:material_ui/material_ui.dart';

import '../../core/glass/glass_mode.dart';
import 'glass_tab_bar.dart';

/// 切换条是否走玻璃分支：判定口径与 `glassAppBarFloats` / `GlassTabBar` 同源。
///
/// 只在 build 与 [GlassSegmentBar.preferredSize] 里读，切开关那一帧页面会重建
/// （页面订阅 `kLiquidGlassEnabled`），高度与形态同帧换型。
bool get glassSegmentBarOn =>
    kLiquidGlassSupported && kLiquidGlassEnabled.value;

/// `AppBar.bottom` 里的「二选一 / 多选一」切换条，带液态玻璃适配。
///
/// 非玻璃：逐像素沿用既有的 `PreferredSize(48) + Padding(16/8) + M3EToggleButtonGroup`
/// 形态，`materialBuilder` 就是那段控件本身；玻璃：换成 [GlassTabBar]
/// （prism `NavigationDock`，与底部 Dock、黑名单页页签完全同款），高度由
/// 48 变成 [GlassTabBar.glassHeight]（70，含按压投影位）。
///
/// **为什么要这一个封装**：历史 / 排行 / 已购三页的切换条结构一模一样，而玻璃
/// 态的高度变化必须同时反映在 [preferredSize] 和列表顶部内衬（
/// `glassTopContentInset(bottomBarHeight:)`）上；三处各写一遍极易只改一边，
/// 出现「首行压进切换条下面」或「AppBar 按 48 分配槽位、实际 70 把工具栏挤扁」。
///
/// 内部不订阅开关：[GlassTabBar] 自己订阅 [kLiquidGlassEnabled]，而
/// [preferredSize] 由外层页面重建时重算 —— 页面必须自己包
/// `ListenableBuilder(kLiquidGlassEnabled)`（与 charts / ip_detail 同一条教训）。
class GlassSegmentBar extends StatelessWidget implements PreferredSizeWidget {
  const GlassSegmentBar({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onSelect,
    required this.materialBuilder,
    this.badges = const {},
  });

  /// 每个分段的显示文案（玻璃态同时用它取 Dock 图形，见 `glassGlyphForLabel`）。
  ///
  /// 玻璃态**不要把计数拼进文案**（如「单曲 3」）：数字走 [badges] 落在图标
  /// 右下角，与本地音乐页签的计数口径一致（`library_page.dart` 的曲目/专辑/
  /// 艺术家/文件夹/收藏角标）。非玻璃态由 [materialBuilder] 自己决定文案。
  final List<String> labels;

  final int selectedIndex;
  final ValueChanged<int> onSelect;

  /// 非玻璃态的原控件构造器（通常是 `M3EToggleButtonGroup`）。
  final Widget Function() materialBuilder;

  /// 页签角标：`下标 → 数字文案`，玻璃态画在 Dock 图标右下角。
  ///
  /// **只在玻璃态生效**（Material 分段控件没有角标位置）。所以带计数的页面
  /// 在非玻璃态必须保留自己的计数文案/计数行，不能只靠这里。
  final Map<int, String> badges;

  /// 非玻璃态切换条高度（原 `PreferredSize` 的 48，含上下各 8 内边距）。
  static const double materialHeight = 48;

  /// 玻璃态切换条高度：与 [GlassTabBar.preferredSize] 同源，不能各写一个值。
  static const double glassHeight = GlassTabBar.glassHeight;

  /// 当前平台/开关下本组件占用的高度，供页面算列表顶部内衬。
  ///
  /// 与 [preferredSize] 同源：不要在页面里另写 48 / 70。
  static double get height => glassSegmentBarOn ? glassHeight : materialHeight;

  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    if (!glassSegmentBarOn) {
      return PreferredSize(
        preferredSize: const Size.fromHeight(materialHeight),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: materialBuilder(),
        ),
      );
    }
    return GlassTabBar(
      labels: labels,
      selectedIndex: selectedIndex,
      onSelect: onSelect,
      badges: badges,
      materialBuilder: materialBuilder,
    );
  }
}
