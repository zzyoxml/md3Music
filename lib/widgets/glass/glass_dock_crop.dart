import 'package:material_ui/material_ui.dart';

/// prism Dock 作为**页头**（页签条 / 切换行）时的裁剪窗。
///
/// **为什么需要它**：Dock 的自然高度含「底部系统手势条净空」（见
/// `NavigationDock.insetOf`），当页头时那片净空是行下面的死白，必须裁掉，
/// 所以外层布局只占 [slotHeight]。但可见窗若严格等于 [slotHeight]，有两样
/// 东西会被平切：
/// - **按压放大**：按下页签时 prism 以面板中心等比放大
///   （`ElasticPress.growthOf`，62dp 侧面上下各外扩约 7.75dp）；
/// - **镜片投影**：浮起的镜片带 `_lensShadows`（`blurRadius: 5 / offset: (0,8)`），
///   库内 `_paintShadows` 按 `offset + spread + blurRadius × 2` 算外延
///   = 8 + 0 + 10 = **18dp**，叠加放大外扩后向下约 **26dp**。
///
/// 本组件把**布局占位**与**可见绘制窗**拆开：
/// - 布局仍只占 [slotHeight]（`preferredSize` / Sliver extent 不变，不会挤压
///   上方工具栏）；
/// - 可见窗上下各放余量（[topRoom] / [bottomRoom]），让镜片投影与放大的
///   胶囊完整画出；
/// - 顶部对齐保持不变（Dock 顶仍贴布局槽位顶），因此静态时 Dock 本体位置
///   与改动前一致。
class GlassDockCrop extends StatelessWidget {
  const GlassDockCrop({
    super.key,
    required this.slotHeight,
    required this.naturalHeight,
    required this.width,
    required this.child,
    this.topRoom = 12,
    this.bottomRoom = 28,
  });

  /// 布局占位高（= `NavigationDock.heightOf` + 投影位，通常 70）。
  final double slotHeight;

  /// Dock 的自然高度（= `NavigationDock.insetOf` + 投影位，含手势条净空）。
  final double naturalHeight;

  /// 宽度（Dock 根 `SizedBox` 声明全宽，页头槽位只有视口宽，需显式钳制）。
  final double width;

  /// 向上额外放出的可见余量：按压放大是中心对称的，胶囊顶会略微上探。
  /// 默认 12 ≈ 7.75 外扩 + 容差。
  final double topRoom;

  /// 向下额外放出的可见余量。
  ///
  /// 浮起镜片的 `_lensShadows` 外延 = `offset 8 + blur 5×2` = 18dp，
  /// 叠加按压外扩 7.75dp 约 26dp；取 28 留 2dp 容差。
  final double bottomRoom;

  /// 已按 [naturalHeight] 布局好的 Dock 子树。
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 可见窗 = 上余量 + 槽位 + 下余量；窗口在槽位之上整体上移 topRoom。
    final double visible = topRoom + slotHeight + bottomRoom;
    return SizedBox(
      // 布局占位：**必须**保持 slotHeight，否则 AppBar 按 preferredSize
      // 分配槽位、实际更高会挤压上方 toolbar（返回键被压成扁椭圆）。
      width: width,
      height: slotHeight,
      child: OverflowBox(
        alignment: Alignment.topCenter,
        minHeight: 0,
        maxHeight: double.infinity,
        child: Transform.translate(
          // 窗口上移 topRoom：窗口顶越到槽位顶之上，多出的正好是顶部余量，
          // Dock 本体经下面 Stack 的 topPadding 仍落回槽位顶，位置不变。
          offset: Offset(0, -topRoom),
          child: SizedBox(
            width: width,
            height: visible,
            // Stack 自己按窗口边界裁剪：既裁掉底部多余的手势条净空，
            // 也保证投影不会画到窗口之外（窗口已按投影延伸放大）。
            child: Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                Positioned(
                  top: topRoom,
                  left: 0,
                  right: 0,
                  height: naturalHeight,
                  child: child,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
