import 'package:flutter/widgets.dart';

import '../core/layout/bottom_chrome_frost.dart';
import 'measure_size.dart';
import 'scroll_aware_app_bar.dart';

/// 玻璃态「浮层头部」的通用容器：把一块头部（搜索框 / 筛选栏 / 切换条）
/// 浮在可滚动内容之上，内容从它背后滚过，玻璃才有东西可透。
///
/// ## 为什么需要它
///
/// 玻璃页面的头部若在 `Column` 里**占位**，列表只能从它下方开始，头部玻璃
/// 背后永远是空白页面底 —— 读起来就是一块实色（真机反馈「底下无法透出内容」）。
/// 正确做法是浮层：列表铺满整个 body，头部 `Positioned` 叠在上面，列表再用
/// `padding.top` 让出头部真实高度。
///
/// 这套结构此前在设置页 / 云盘页 / 听歌统计 / 曲谱 / 一起听各写了一遍，且
/// 后三处把头部高度**写死**成常量（`56` / `60` / `AppSpacing.xxxl`）。写死值
/// 一旦与真实渲染不符，就会出现「首行被压住」或「空出一大段」——本组件改为
/// `MeasureSize` 实测，调用方不必再猜。
///
/// ## 用法
///
/// ```dart
/// GlassFloatingHeader(
///   header: _buildSearchField(),   // 浮层内容（通常是玻璃胶囊）
///   child: ListView(...),          // 被浮层盖住的滚动内容
/// )
/// ```
///
/// 头部高度变化（横幅出现/隐藏、搜索框换行）会自动重算让位，调用方无需关心。
///
/// ## 约定
///
/// - **玻璃关闭时原样返回 `child`**：调用方自己决定非玻璃态是否仍要占位
///   （多数页面沿用原来的 `Column(头部, 列表)`）。
/// - 浮层容器**不画底色**：画了就等于把玻璃背后的内容糊住。头部自己负责
///   视觉（玻璃胶囊 / 卡片）。
/// - 顶部内衬默认 `glassTopContentInset(context)`（状态栏 + 工具栏，**不含**
///   遮罩 overhang）：overhang 那段是遮罩的渐隐尾巴，玻璃压上去只是略微发暗，
///   留出来反而让顶栏与头部之间空一截（2026-12-01 实测 2× 空 52dp、1× 空
///   32dp，均被反馈「间距太大」）。
/// - 底部系统净空由 `GlassFloatingHeader` 一并补上（显式 padding 会关掉
///   `ScrollView` 对 MediaQuery 的自动补白）。若 `child` 不是滚动视图，或
///   底部另有固定栏，传 `bottomInset: null` 自行处理。
class GlassFloatingHeader extends StatefulWidget {
  const GlassFloatingHeader({
    super.key,
    required this.header,
    required this.child,
    required this.topInset,
    this.bottomInset,
  });

  /// 浮层内容（搜索框 / 筛选栏 / 切换条）。通常已自带玻璃材质。
  final Widget header;

  /// 被浮层盖住的内容，一般是 `ListView` / `CustomScrollView`。
  final Widget child;

  /// 浮层头部顶边距页面顶部的距离。
  ///
  /// **必填**，且必须由调用方在**页面自身的 context（Scaffold 之上）**算好传进来：
  /// `Scaffold` 会给 body 注入 `removeTopPadding: appBar != null` 的 MediaQuery，
  /// 本组件在 body 内读 `viewPadding.top` 会拿到 **0**，内衬就少一整个状态栏
  /// 高度（实测 56 而非 80，头部顶进顶栏）。
  ///
  /// 无 `AppBar.bottom` 的页面传 `glassTopContentInset(context)`；有 bottom
  /// （页签条 / 切换条）时传
  /// `glassTopContentInset(context, bottomBarHeight: ...)`。
  final double topInset;

  /// 底部额外内衬；null 表示用 `MediaQuery.paddingOf(context).bottom`。
  final double? bottomInset;

  @override
  State<GlassFloatingHeader> createState() => _GlassFloatingHeaderState();
}

class _GlassFloatingHeaderState extends State<GlassFloatingHeader> {
  /// 头部内容（不含顶端内衬）的实测高度。
  ///
  /// **只量内容**：列表的让位是「内衬 + 头部高度」两段相加，把内衬也量进去
  /// 会翻倍（真机表现：中部一大片空白）。
  final ValueNotifier<double> _headerHeight = ValueNotifier<double>(0);

  @override
  void dispose() {
    _headerHeight.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 玻璃 / 毛玻璃顶栏关闭时不做浮层：调用方保留自己的占位结构。
    // `appBarFloats(context)` 同时识别液态玻璃与毛玻璃顶栏形态（且建立
    // InheritedWidget 依赖：毛玻璃开关切换时本组件随之重建）。
    if (!appBarFloats(context)) return widget.child;

    final double top = widget.topInset;
    // 毛玻璃形态（与液态玻璃互斥）：浮层头部不能只把搜索框 / 按钮裸浮在
    // 内容上——整块头部铺一条全宽模糊托底栏（与顶栏同一套 tint + sigma），
    // 视觉上与顶栏连成一块毛玻璃面。托底只垫在背后（Positioned.fill），
    // 不改变头部原本的宽松约束，免得把分段按钮 / 输入框撑宽或改变对齐。
    final bool frost = !glassAppBarFloats() && frostAppBarFloats(context);
    final Widget measured = MeasureSize(
      onChanged: (size) {
        if (_headerHeight.value != size.height) {
          _headerHeight.value = size.height;
        }
      },
      child: widget.header,
    );
    final Widget headerArea = frost
        ? SizedBox(
            width: double.infinity,
            child: Stack(
              children: [
                const Positioned.fill(
                  child: BottomChromeFrostBar(child: SizedBox.shrink()),
                ),
                measured,
              ],
            ),
          )
        : measured;
    return ValueListenableBuilder<double>(
      valueListenable: _headerHeight,
      builder: (context, headerHeight, _) {
        final double reserveTop = top + headerHeight;
        final double reserveBottom =
            widget.bottomInset ?? MediaQuery.paddingOf(context).bottom;
        // 让位值必须进 **MediaQuery.padding**，不能在外层套 `Padding`：
        // `ListView` 会把 MediaQuery 的 padding 消费成自己的 `padding.top`，
        // 视口仍从 y=0 铺满（内容才能滚到浮层背后被玻璃采样）；在外层套
        // `Padding` 会把整个视口往下推，背后又是一片空白（实测 124dp）。
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: MediaQuery.of(context).padding.copyWith(
              top: reserveTop,
              bottom: reserveBottom,
            ),
          ),
          child: Stack(
            children: [
              Positioned.fill(child: widget.child),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(height: top),
                    headerArea,
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
