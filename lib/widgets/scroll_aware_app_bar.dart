import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../core/glass/glass_mode.dart';
import '../core/layout/bottom_chrome_frost.dart';
import '../core/layout/page_title_alignment.dart';
import '../providers/theme_provider.dart';
import 'glass/glass_chrome.dart';
import 'glass/glass_controls.dart';
import 'glass/glass_top_mask.dart';
import 'glass/top_bar_frost.dart';

// 手写顶栏的页面（曲谱 / 一起听 / MV / 房间）只需 import 本文件，就能同时拿到
// 外壳与那两层零件，不必为一个枚举 + 一个包装层多引一行。
export 'glass/glass_chrome.dart'
    show GlassAppBarChrome, GlassChromeAppBar, GlassChromeFade;

const double _kTitleTrailingGap = 8.0;

/// 玻璃模式下顶栏是否浮在内容之上（`Scaffold.extendBodyBehindAppBar`）。
///
/// 只有内容能滚到栏下，栏底的透明度渐变遮罩才有东西可透出；关闭玻璃时恒为
/// false，保持原有「内容从顶栏下方开始」的布局。
///
/// 定义在本文件而不是遮罩文件里：所有用到 [ScrollAwareAppBar] 的页面本就要
/// 导入本文件，调用方不必为一个布尔量多引一个 import。
bool glassAppBarFloats() =>
    kLiquidGlassSupported && kLiquidGlassEnabled.value;

/// 毛玻璃形态下顶栏是否浮在内容之上（与底栏共用同一个毛玻璃开关）。
///
/// 成立条件：`kBottomChromeBlurEnabled` 生效且页面处于 [BottomChromeFrostScope]
/// （作用域有两层：`MaterialApp.builder` 在 Navigator 之上挂的全局层，push 出来
/// 的二级页也生效；紧凑布局主壳内还有一层 `active=frost` 的覆盖层，沉浸 /
/// 横屏 rail 等形态以它为准。液态玻璃 / 悬浮播放器 / 桌面外壳 / TV 不生效）。
/// 只表示**顶栏毛玻璃形态**；玻璃专属视觉（正圆玻璃返回键、玻璃遮罩、玻璃按钮）
/// 仍只认 [glassAppBarFloats]。建立 InheritedWidget 依赖：开关切换时调用方随之
/// 重建，`extendBodyBehindAppBar` / 顶部内衬不会停在旧值。
bool frostAppBarFloats(BuildContext context) =>
    BottomChromeFrostScope.of(context);

/// 顶栏是否浮在内容之上（`Scaffold.extendBodyBehindAppBar` 与顶部内衬判据）：
/// 液态玻璃或毛玻璃形态二者其一。
///
/// 页面判断 `extendBodyBehindAppBar`、内容顶部 padding、`AppBar` 透明背景时用
/// 本函数；判断玻璃专属视觉继续用 [glassAppBarFloats]。
bool appBarFloats(BuildContext context) =>
    glassAppBarFloats() || frostAppBarFloats(context);

/// 玻璃 / 毛玻璃模式下滚动内容需要让出的**顶部**高度（都未开启时为 0）。
///
/// 页面在**自己的 Scaffold 之上**构建滚动视图（slivers 用的是页面 context），
/// 这时 `MediaQuery.padding.top` 只有状态栏高度，拿不到本页 AppBar 的工具栏
/// 高度；顶栏总高 = 状态栏（`viewPadding.top`）+ 工具栏，显式相加才不会少算
/// 那 56dp（少算的表现就是首屏内容顶进顶栏下面）。
///
/// [bottomBarHeight]：`AppBar.bottom` 里那段控件的高度（页签条 / 切换条）。
/// 不传时按「顶栏只有工具栏」算；带 bottom 的页面必须传实际高度，否则首屏
/// 内容会压在切换条下面（玻璃态 bottom 的高度与非玻璃态不同，见
/// `GlassSegmentBar` / `GlassTabBar.glassHeight`）。
double glassTopContentInset(BuildContext context, {double bottomBarHeight = 0}) {
  if (!appBarFloats(context)) return 0;
  final MediaQueryData mq = MediaQuery.of(context);
  final double toolbarHeight = kToolbarHeight +
      (bottomBarHeight > 0 ? bottomBarHeight : 0);
  // 两种调用位置都要拿到整条顶栏高度：
  // - Scaffold 之上的页面 context：padding.top 只有状态栏高度，
  //   靠 viewPadding.top + 工具栏（+ bottom）得到栏底；
  // - Scaffold body 之内（ListView 的 padding、Selector.builder 等）：
  //   Scaffold 已 removePadding(removeTop: true) 把 padding / viewPadding.top
  //   清掉，但 extendBodyBehindAppBar 又经 _BodyBuilder 把完整 AppBar 高度写进
  //   padding.top（此时 viewPadding.top 为 0，不能只靠 viewPadding）。
  // 取两者较大值，避免 body 内调用少算状态栏高度、首行被顶栏遮住。
  return math.max(mq.padding.top, mq.viewPadding.top + toolbarHeight);
}

/// 玻璃模式下内容顶部应留出的**完整**高度：顶栏总高 + 2 × [kGlassTopOverhang]。
///
/// [glassTopContentInset] 只到栏底，而 alpha 遮罩会越过栏底再渐隐
/// [kGlassTopOverhang]；首行若只留到栏底，会被压在半透明渐隐区里（内容透出
/// 变暗）。这里留两倍 overhang，给渐隐区之外再加一段呼吸，首行不会被压暗。
double glassTopContentInsetWithMask(
  BuildContext context, {
  double bottomBarHeight = 0,
}) =>
    glassTopContentInset(context, bottomBarHeight: bottomBarHeight) +
    (glassAppBarFloats() ? kGlassTopOverhang * 2 : 0);

/// 滚动内容需要让出的**底部**高度（玻璃与毛玻璃底栏形态之外返回 [min]）。
///
/// 玻璃模式 / 毛玻璃底栏形态下 body 都延伸到悬浮底栏之下（`Scaffold.extendBody`），
/// 这段 padding 已包含底栏槽位与悬浮播放器预留；`ListView` 会自动消费，自绘滚动
/// 视图需要显式补白。毛玻璃形态经 [BottomChromeFrostScope] 识别：此时
/// `MediaQuery.padding.bottom` 由 Scaffold `_BodyBuilder` 注入为「导航栏 + 常驻
/// MiniPlayer」合并栏的实测高度，列表末项据此滚出整条模糊栏之上。
double glassBottomContentInset(BuildContext context, {double min = 0}) {
  if (!glassAppBarFloats() && !BottomChromeFrostScope.of(context)) return min;
  final double bottom = MediaQuery.paddingOf(context).bottom;
  return bottom > min ? bottom : min;
}

/// 玻璃模式下的返回按钮；非玻璃 / 无路可退返回 null（交回 AppBar 默认行为）。
///
/// Material 的自动 leading 是一枚裸 `BackButton`，不参与玻璃改造；
/// 所有使用本 AppBar 的二级页面通过它统一换成正圆玻璃按钮。
Widget? glassBackLeading(BuildContext context) {
  if (!glassAppBarFloats()) return null;
  final NavigatorState? nav = Navigator.maybeOf(context);
  if (nav == null || !nav.canPop()) return null;
  return const AppBackButton();
}

/// 玻璃模式下的「五件套」AppBar：把每页逐字重复的四行样板收成一处。
///
/// 玻璃态需要同时满足四件事，缺一条都会让玻璃失真：
/// 1. `backgroundColor: transparent` —— 否则栏体是不透明色，背后内容透不出来；
/// 2. `scrolledUnderElevation: 0` —— M3 滚动时会给栏体加 elevation 着色，
///    越滚越不透明；
/// 3. `surfaceTintColor: transparent` —— 同上，tint 会在栏体上叠一层色；
/// 4. `flexibleSpace: GlassTopMask()` —— 栏底 alpha 渐变，内容从渐隐区透出。
///
/// 关闭玻璃时四项全部回落为 `null`，逐像素等于改造前。
///
/// [maskHeight] 决定遮罩覆盖范围，**不是随便填的**：
/// - 顶栏只有工具栏 → 不传（null），遮罩铺满整条 AppBar；
/// - 顶栏有 `bottom`（页签条 / 切换条）→ 传 `状态栏 + kToolbarHeight`，
///   只盖住上半区；给 null 会把切换条一起糊住，切换条就透不出下方内容
///   （真机反馈「页签底下透不过内容」即此）。可直接用
///   [glassAppBarMaskHeight] 求值。
///
/// [chrome] 决定「停在列表最顶部时是否隐去遮罩与顶栏按钮的玻璃底」：
/// 默认 [GlassAppBarChrome.auto]（没有内容可透时让位，开始滚动后淡入）；
/// 无纵向滚动、或顶部本来就有大图的页面传 [GlassAppBarChrome.always]。
/// 显隐只作用于绘制，`preferredSize` 与列表内衬全程不变。
PreferredSizeWidget glassAppBar(
  BuildContext context, {
  required Widget title,
  Widget? leading,
  List<Widget>? actions,
  PreferredSizeWidget? bottom,
  double? maskHeight,
  bool? centerTitle,
  double? titleSpacing,
  double? toolbarHeight,
  GlassAppBarChrome chrome = GlassAppBarChrome.auto,
}) {
  final bool glass = glassAppBarFloats();
  // 毛玻璃形态（与液态玻璃互斥）：同一套五件套的透明栏体，但把背景层换成
  // 毛玻璃（TopBarFrostLayer）。毛玻璃覆盖整条顶栏（含 bottom 的页签条 /
  // 切换条）—— 顶栏是一整块模糊面，不像玻璃遮罩那样只糊上半区。
  final bool frost = !glass && frostAppBarFloats(context);
  final bool floats = glass || frost;
  final AppBar appBar = AppBar(
    leading: leading,
    title: title,
    actions: actions,
    bottom: bottom,
    toolbarHeight: toolbarHeight,
    centerTitle: centerTitle,
    // 与页边距对齐的页面会传自定义 titleSpacing（如本地音乐页的分类行缩进）。
    titleSpacing: titleSpacing,
    // elevation 与 scrolledUnderElevation 都归零：玻璃 / 毛玻璃态不能有投影边。
    elevation: floats ? 0 : null,
    scrolledUnderElevation: floats ? 0 : null,
    backgroundColor: floats ? Colors.transparent : null,
    surfaceTintColor: floats ? Colors.transparent : null,
    flexibleSpace: glass
        ? GlassChromeFade(child: GlassTopMask(height: maskHeight))
        : frost
        ? const TopBarFrostLayer()
        : null,
  );
  // 只有液态玻璃且 auto 才挂显隐驱动器（停在顶部时遮罩淡出）。毛玻璃栏是
  // 常驻衬底，直接返回内层 AppBar：不挂驱动器，模糊层不会随滚动 / 列表刷新
  // 淡出成透明；非浮层形态逐像素与改造前一致。
  if (!glass || chrome == GlassAppBarChrome.always) return appBar;
  return GlassChromeAppBar(appBar: appBar, chrome: chrome);
}

/// 带 `bottom`（页签条 / 切换条）的顶栏，遮罩只该覆盖到这里。
///
/// = 状态栏 + 工具栏。把它传给 [glassAppBar] 的 `maskHeight`，切换条才不会
/// 被遮罩糊住。
double glassAppBarMaskHeight(BuildContext context) =>
    MediaQuery.viewPaddingOf(context).top + kToolbarHeight;

/// 通用滚动感知 AppBar。
///
/// 顶栏背景色从透明渐变到 surface：
/// - 滚动 offset 0 → [fadeRange]（默认 80px）范围背景从透明 → surface
/// - 标题 opacity 同步从 0 → 1（避免初始就有标题文字时遮挡内容）
/// - actions 始终可见
///
/// 用法：
/// ```dart
/// final _scrollController = ScrollController();
/// Scaffold(
///   appBar: ScrollAwareAppBar(
///     title: '我的收藏',
///     scrollController: _scrollController,
///     actions: [...],
///   ),
///   body: ListView(
///     controller: _scrollController,
///     children: [...],
///   ),
/// )
/// ```
///
/// **原理**：通过传入的 [ScrollController] 监听滚动 offset，调用方需要
/// 把同一个 controller 传给 ListView / CustomScrollView。
class ScrollAwareAppBar extends StatefulWidget implements PreferredSizeWidget {
  final String title;
  final List<Widget>? actions;
  final ScrollController? scrollController;
  final double fadeRange;
  final Widget? leading;

  /// 紧跟在标题右边的一枚组件（如发现页的问候胶囊），跟着标题左对齐。
  ///
  /// 宽度由它自己的内容决定，上限是标题区剩下的宽度——[AppBar] 的标题区不含
  /// actions 那一段，中间还留着 [NavigationToolbar.kMiddleSpacing]，所以它再长
  /// 也碰不到第一枚图标按钮。
  final Widget? titleTrailing;

  /// 为 true 时背景不做滚动透明度渐变：未启用自定义背景时恒为不透明
  /// surface；启用自定义背景时完全透明（与主题 appBarTheme 一致），
  /// 让顶部与页面主体的壁纸透出透明度上下一致（参照「我的收藏」页）。
  ///
  /// 用于有全局背景图/滚动时内容透出会导致标题文字与背景重叠变色的页面
  /// （如发现页顶部）。
  final bool opaque;

  /// 页面在底部导航栏中的 tab id（取值见 [kAllAvailableTabs]），用于按
  /// [centerPageTitle] 判定标题对齐：tab 可直达的一级页面左对齐，二级页面居中。
  ///
  /// 从来不作为 tab 出现的页面（各类详情页/列表页）不传，标题自动居中。
  final String? tabId;

  /// 标题**左对齐**（一级固定页）时的 `AppBar.titleSpacing`（计划 ⑦）。
  ///
  /// 默认 [AppBar] 左对齐 titleSpacing 是 [NavigationToolbar.kMiddleSpacing]（16dp），
  /// 常比页面 body 内容的左内边距（网格 12、SongListItem ~10）更宽，视觉上标题比
  /// 内容更靠右。传入页面内容的实际左内边距即可对齐（内容齐边则传 0）。
  /// 居中（二级页面）时忽略此值、用 [AppBar] 默认。null 表示保持 [AppBar] 默认。
  final double? titleSpacing;

  /// 顶部玻璃 UI 的显隐策略（见 `glass/glass_chrome.dart`）。
  ///
  /// 默认 [GlassAppBarChrome.auto]：停在列表顶部时隐去遮罩与顶栏按钮的玻璃底，
  /// 开始滚动后淡入。无纵向滚动（永远收不到滚动通知）或顶部本来就有大图的
  /// 页面传 [GlassAppBarChrome.always]，否则遮罩会永远不出现。
  final GlassAppBarChrome chrome;

  const ScrollAwareAppBar({
    super.key,
    required this.title,
    this.actions,
    this.scrollController,
    this.fadeRange = 80,
    this.leading,
    this.titleTrailing,
    this.opaque = false,
    this.tabId,
    this.titleSpacing,
    this.chrome = GlassAppBarChrome.auto,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  State<ScrollAwareAppBar> createState() => _ScrollAwareAppBarState();
}

class _ScrollAwareAppBarState extends State<ScrollAwareAppBar> {
  double _scrollOffset = 0;

  /// 上一次 build 是否处于毛玻璃顶栏形态（`_onScroll` 在 build 之外，不能在那里
  /// 调 InheritedWidget 依赖查找；build 时记下，滚动回调里直接读）。
  bool _frostFloats = false;

  void _onScroll() {
    if (!mounted) return;
    // **只有 backgroundColor 真的依赖滚动进度时才重建**。
    //
    // 原先无条件 setState：滚动每帧都会重建整个 AppBar 子树（标题、
    // titleTrailing 里的胶囊、actions、玻璃返回键），但 opaque=true 或
    // 玻璃 / 毛玻璃模式下 backgroundColor 根本不依赖 t —— 每帧重建纯属浪费，
    // 是「发现页上下滑动卡」的主要来源。
    //
    // 只有在「非 opaque 且非玻璃且非毛玻璃」这条分支里，
    // backgroundColor = surface.withValues(alpha: t) 才随滚动变化，
    // 此时才需要 setState。发现页是 opaque=true，滚动时完全跳过 setState；
    // 毛玻璃形态的顶栏背景由常驻 TopBarFrostLayer 绘制，同样不随 t 变，跳过。
    final needsScrollTint =
        !widget.opaque && !glassAppBarFloats() && !_frostFloats;
    if (!needsScrollTint) return;
    final offset = widget.scrollController?.offset ?? 0;
    if ((offset - _scrollOffset).abs() > 0.5) {
      setState(() => _scrollOffset = offset);
    }
  }

  @override
  void initState() {
    super.initState();
    widget.scrollController?.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant ScrollAwareAppBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController?.removeListener(_onScroll);
      widget.scrollController?.addListener(_onScroll);
    }
  }

  @override
  void dispose() {
    widget.scrollController?.removeListener(_onScroll);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final t = (_scrollOffset / widget.fadeRange).clamp(0.0, 1.0);
    final useBackgroundImage =
        context.watch<ThemeProvider>().useBackgroundImage;
    final centerTitle = centerPageTitle(context, tabId: widget.tabId);

    // 背景从透明渐变到 surface：仅插值 alpha（透明度），保持 surface 色相。
    // 不能用 Color.lerp(Colors.transparent, surface, t)：transparent 是
    // alpha=0 的黑色，逐通道插值会让中间态变成半透明灰（顶栏先变暗再变正常）。
    // opaque 语义：未启用背景时恒为不透明 surface（文字区稳定不变色）；
    // 启用背景时完全透明，壁纸透出与页面主体透明度上下一致
    // （此前为 surface alpha 0.2 半透明色带，用户要求改为完全透明）。
    //
    // 液态玻璃模式：栏体完全透明，改由 [GlassTopMask] 画参考同款的
    // 「顶部不透明 → 栏底渐隐」遮罩，内容可从栏下滚过。
    final bool glass = glassAppBarFloats();
    // 毛玻璃顶栏（与液态玻璃互斥，共用底栏的毛玻璃开关）：栏体透明，背景交给
    // 常驻 TopBarFrostLayer（模糊 + 半透明着色）。
    final bool frost = !glass && frostAppBarFloats(context);
    _frostFloats = frost;
    final backgroundColor = (glass || frost)
        ? Colors.transparent
        : widget.opaque
        ? (useBackgroundImage
            ? Colors.transparent
            : colorScheme.surface)
        : colorScheme.surface.withValues(alpha: t);

    final AppBar appBar = AppBar(
      backgroundColor: backgroundColor,
      elevation: 0,
      scrolledUnderElevation: 0, // 关闭 Material 3 自带突变变色
      surfaceTintColor: Colors.transparent, // 关闭 surfaceTint 着色
      foregroundColor: colorScheme.onSurface,
      // 玻璃态的 alpha 遮罩随「是否离开顶部」淡入淡出（见 GlassChromeHost）；
      // 毛玻璃态换成常驻的模糊背景层。
      flexibleSpace: glass
          ? const GlassChromeFade(child: GlassTopMask())
          : frost
          ? const TopBarFrostLayer()
          : null,
      // 玻璃模式用正圆玻璃返回键替代 Material 自动 leading 的裸图标。
      leading: widget.leading ?? glassBackLeading(context),
      // 标题始终显示（用户反馈：初始就应可见，不依赖滚动）
      title: _buildTitle(textTheme),
      actions: widget.actions,
      // 统一对齐规则：底部导航栏可直达的一级页面左对齐，二级页面居中
      centerTitle: centerTitle,
      // 左对齐时标题左内边距对齐页面内容（计划 ⑦）；居中时用 AppBar 默认
      titleSpacing: centerTitle ? null : widget.titleSpacing,
    );
    // 只有液态玻璃且 auto 才挂显隐驱动器（GlassChromeHost）。毛玻璃栏常显，
    // 不挂驱动器，避免列表刷新 / 回顶时模糊层淡出成透明；其余情况逐像素与
    // 改造前一致。
    if (!glass || widget.chrome == GlassAppBarChrome.always) {
      return appBar;
    }
    return GlassChromeHost(
      chrome: widget.chrome,
      enabled: true,
      child: appBar,
    );
  }

  Widget _buildTitle(TextTheme textTheme) {
    final titleText = Text(
      widget.title,
      style: textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
    );
    final trailing = widget.titleTrailing;
    if (trailing == null) return titleText;
    return Row(
      children: [
        titleText,
        const SizedBox(width: _kTitleTrailingGap),
        Flexible(child: trailing),
      ],
    );
  }
}
