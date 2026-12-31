import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';

import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/glass/glass_style.dart';
import '../../core/platform_capabilities.dart';
import '../../core/services/folder_picker_service.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/theme/motion_constants.dart';
import '../../core/layout/bottom_chrome_scope.dart';
import '../../core/layout/glass_dock_raise.dart';
import '../../core/layout/page_title_alignment.dart';
import '../../core/layout/page_layout.dart';
import '../../core/layout/responsive_layout.dart';
import '../../core/layout/tv_fab_focus_bridge.dart';
import '../../core/remote/tv_sheet_focus.dart';
import '../../core/utils/app_text_context_menu.dart';
import '../../core/utils/app_toast.dart';
import '../../providers/library_provider.dart';
import '../../providers/local_favorites_provider.dart';
import '../../widgets/tv_folder_picker_sheet.dart';
import '../player/full_player_route.dart';
import 'albums_page.dart';
import 'artists_page.dart';
import 'folders_page.dart';
import 'folders_toolbar.dart';
import 'songs_page.dart';
import 'songs_toolbar.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_fab_menu.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/glass/glass_tab_bar.dart';
import '../../widgets/glass_floating_header.dart';
import '../../widgets/m3e_floating_toolbar.dart';
import '../../widgets/scroll_aware_app_bar.dart';

class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final TextEditingController _searchController = TextEditingController();
  late FocusNode _searchFocusNode;
  bool _searchInputEnabled = false;

  /// 内容下滑时搜索框 / 分类区收起为顶栏的搜索图标；回到顶部时恢复。
  bool _headerCollapsed = false;

  /// 曲目页的随机播放 / 定位 / 排序状态：顶栏与列表共享同一份真值。
  final SongsToolbarController _songsToolbar = SongsToolbarController();

  /// 文件夹页的多选状态：同上，顶栏与列表共享同一份真值。
  final FoldersToolbarController _foldersToolbar = FoldersToolbarController();

  /// 当前是否由本页持有「底部 chrome 让位」开关（文件夹多选态让位给 Vibrant
  /// 悬浮工具栏，见 [kPrimaryChromeSuppressed]）。
  bool _holdsChromeSuppression = false;

  /// 收藏页的随机 / 定位 / 排序状态。
  ///
  /// **必须独立一份，不能复用 [_songsToolbar]**：该 controller 的
  /// `onShuffle` / `onLocate` / `hasSongs` 都是**单槽位**，两页共用时后挂载者
  /// 覆盖前者。已实测（把两处都传 `_songsToolbar`）：切到收藏页后顶栏的
  /// [SongsToolbarActions] 一个都不渲染 —— 曲目页回填的 `hasSongs` 被收藏页
  /// 冲掉。排序状态同样会串（曲目页切倒序，收藏页箭头跟着翻），而两页歌曲
  /// 完全不同，排序偏好本就该各自独立。
  final SongsToolbarController _favoritesToolbar = SongsToolbarController();

  /// tv: 竖屏 FAB 与横屏工具栏共用扫描入口焦点节点，旋转后仍可移交焦点。
  final FocusNode _tvFabNode = FocusNode(debugLabel: 'library_scan_fab');

  /// tv: 扫描弹层首项（扫描音乐）的焦点节点。显式持有一份，弹层打开后由
  /// [_tvEnsureSheetFocus] 主动请求焦点——`autofocus` 在 m3e 弹层这种延迟挂载
  /// 的路由里不可靠（2026-10-05 真机实测：焦点落到末行开关上）。
  final FocusNode _tvScanMenuFirstNode =
      FocusNode(debugLabel: 'scan_menu_rescan');

  /// [_tvEnsureSheetFocus] 的自锁标记，保证只请求一次焦点。
  bool _tvScanMenuFocusRequested = false;

  /// tv: 扫描文件夹管理面板「添加扫描文件夹」按钮的焦点节点（首停点/主动作）。
  /// 该面板此前漏接首焦点，TV 上打开后遥控无任何落点（2026-11-12 反馈）。
  final FocusNode _tvScanFolderAddNode =
      FocusNode(debugLabel: 'scan_folder_add');

  /// tv: 排除文件夹管理面板「添加排除文件夹」按钮的焦点节点（同上）。
  final FocusNode _tvExcludedAddNode = FocusNode(debugLabel: 'excluded_add');

  /// tv: 「更多设置」弹层首行开关的焦点节点（首停点）。
  final FocusNode _tvScanSettingsFirstNode =
      FocusNode(debugLabel: 'scan_settings_first');

  /// [_tvEnsureSheetFocus] 的自锁标记，保证「更多设置」弹层只请求一次焦点。
  bool _tvScanSettingsFocusRequested = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 5, vsync: this);
    // 排序项恢复持久化偏好；顶栏按钮随 tab 切换/偏好变化重绘。
    _songsToolbar.load();
    _tabController.addListener(_onTabChangedForToolbar);
    // 文件夹多选态：底栏 / 播放条让位给底部 Vibrant 悬浮工具栏（非 TV）。
    _foldersToolbar.addListener(_syncFoldersChromeSuppressed);
    _searchFocusNode = FocusNode(
      // tv: 搜索框可被 dpad root 兜底选中，但选中后 framework 的文本编辑
      // shortcuts 会把方向键消费成光标移动（dpad 的「光标到边逃逸」被顶掉，
      // 真机遥控器焦点被吸进搜索框后出不去）。这里在事件到达 Shortcuts
      // 之前拦截：上下键直接移出（单行无纵向光标），左右键光标到边才移出，
      // 其余（含 IME 组合中）照常交给输入编辑。
      onKeyEvent: kTvBuild ? _onSearchKeyEvent : null,
    );
    if (kTvBuild) {
      TvFabFocusBridge.instance.register(_tvFabNode);
      // tv: 焦点离开搜索框即收起为图标（见 [_onSearchFocusChanged]）。
      _searchFocusNode.addListener(_onSearchFocusChanged);
    }
    // 监听 FullPlayer 展开状态：展开时取消搜索框焦点，防止返回时自动弹输入法
    playerExpansion.addListener(_onPlayerExpansionChanged);
    // 页面加载后立即取消搜索框焦点，防止输入法自动弹出。
    //
    // 必须**跨两帧**：搜索框挂在 `AppBar.bottom`，而该 bottom 只在
    // `hasMusic || isScanning` 为真时才构建。冷启动/切 tab 的第一帧
    // `LibraryProvider` 还是空的（缓存恢复是异步的，见
    // [LibraryProvider.loadSavedSongs]），此时 TextField 尚未挂上，
    // `_searchFocusNode` 也没有 context，`unfocus()` 是空操作。
    // 第二帧缓存已回填、TextField 刚挂载，框架的焦点链路会按 scope 的
    // `focusedChild` 历史把焦点落回搜索框（真机表现为「点本地音乐自动弹
    // 出搜索框和输入法」），所以第二帧必须再补一次 unfocus。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resetEntrySearchFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _dismissSearchFocus();
      });
      final provider = context.read<LibraryProvider>();
      // 1. 先恢复上次扫描结果（缓存），让用户立即看到歌曲列表
      provider.loadSavedSongs();
      // 2. 加载已配置的扫描目录
      provider.loadScanFolders();
    });
  }

  /// FullPlayer 展开时取消搜索框焦点，避免返回后输入法自动弹出
  void _onPlayerExpansionChanged() {
    if (playerExpansion.value > 0.5) {
      _resetEntrySearchFocus();
    }
  }

  void _resetEntrySearchFocus() {
    if (kTvBuild) {
      _searchFocusNode.unfocus();
      return;
    }
    _dismissSearchFocus();
  }

  /// 功能操作不应保留输入焦点；在新路由记忆旧焦点前同步清除。
  ///
  /// [preservePrimaryFocus] 用于滚动折叠 header：只撤搜索框焦点，不能把正在
  /// 浏览的列表行一起 unfocus 回外层 Scope（否则焦点掉回首行把列表拉回顶部，
  /// 再次展开 header 又滚过阈值折叠，形成上下振荡）。
  void _dismissSearchFocus({bool preservePrimaryFocus = false}) {
    _searchFocusNode.unfocus();
    if (_searchInputEnabled) {
      setState(() => _searchInputEnabled = false);
    }
    if (preservePrimaryFocus) return;
    FocusManager.instance.primaryFocus?.unfocus();
    FocusManager.instance.applyFocusChangesIfNeeded();
  }

  @override
  void dispose() {
    playerExpansion.removeListener(_onPlayerExpansionChanged);
    if (kTvBuild) TvFabFocusBridge.instance.unregister(_tvFabNode);
    _tabController.removeListener(_onTabChangedForToolbar);
    _tabController.dispose();
    _foldersToolbar.removeListener(_syncFoldersChromeSuppressed);
    _releaseChromeSuppression();
    _songsToolbar.dispose();
    _foldersToolbar.dispose();
    _favoritesToolbar.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _tvFabNode.dispose();
    _tvScanMenuFirstNode.dispose();
    _tvScanFolderAddNode.dispose();
    _tvExcludedAddNode.dispose();
    _tvScanSettingsFirstNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    bottom: false,
    // 玻璃开关翻转时整页重建：顶栏分类区高度 [_headerHeight] 与 Dock 形态
    // 都要同帧换过去，否则分类行会被旧的 116/64 高度裁掉。
    child: ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) =>
          LayoutBuilder(builder: _buildPage),
    ),
  );

  Widget _buildPage(BuildContext context, BoxConstraints constraints) {
    final libraryProvider = context.watch<LibraryProvider>();
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final hasMusic = libraryProvider.hasMusic;
    final isScanning = libraryProvider.isScanning;
    // 横屏只压缩有足够局部宽度的页面；分栏中的窄面板仍保留上下排列。
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final compactHeader = constraints.maxWidth >= 600 && isLandscape;
    final sideGutter = (constraints.maxWidth - ContentWidth.resolveWidth(
        context, constraints.maxWidth)) / 2;

    final bool headerVisible = hasMusic || isScanning;
    final bool glass = glassAppBarFloats();
    // 毛玻璃顶栏（与液态玻璃互斥）：沿用同一套「浮顶栏 + 浮层 header」布局。
    final bool floats = glass || frostAppBarFloats(context);
    // 玻璃态列表顶部内衬 = 状态栏 + 工具栏（AppBar 的 bottom 已移除，分类区
    // 改为 body 内可折叠 header）。`extendBodyBehindAppBar` 把 body 顶到
    // 整个 AppBar 之下，补偿只需覆盖状态栏 + 工具栏；分类区高度不再计入 here，
    // 否则折叠后会留下一段空白、展开时又把内容压在可折叠 header 之下。
    final double appBarTotalHeight = glass
        ? MediaQuery.viewPaddingOf(context).top + kToolbarHeight
        : 0;

    final appBarActions = <Widget>[
      // 折叠态的搜索入口：搜索图标与随机/定位/排序/Folders 按钮排在同一行。
      // 非 TV 点击展开搜索框并请求焦点；TV 下复用分类行首的图标，避免重复。
      if (_headerCollapsed &&
          headerVisible &&
          (!kTvBuild || _searchInputEnabled))
        _buildCollapsedSearchIcon(colorScheme),
      // 曲目页的随机播放 / 定位 / 排序上提到顶栏同一行（仅「曲目」页显示，
      // 其余页签没有这些操作）。玻璃开时三枚按钮是正圆玻璃。
      // 桌面端窗口恒为横屏方向，但宽度充足，不随手机横屏一起隐藏。
      if ((!isLandscape || isDesktopPlatform) &&
          hasMusic &&
          _tabController.index == 0)
        SongsToolbarActions(controller: _songsToolbar),
      // 文件夹页的多选 / 全选 / 移除同理上提到顶栏：留在列表上方会被
      // 玻璃浮顶栏盖住且点不动（见 [FoldersToolbarActions] 的说明）。
      if (hasMusic &&
          libraryProvider.folders.isNotEmpty &&
          _tabController.index == 3)
        FoldersToolbarActions(controller: _foldersToolbar),
      // 收藏页的随机/定位/排序同理上提到顶栏（列表上方那一行会被同一个
      // 透明浮顶栏吞掉）。空态（没有收藏 / 搜索无匹配）由 SongsPage
      // 回填 hasSongs，不挂这组按钮。
      if ((!isLandscape || isDesktopPlatform) &&
          hasMusic &&
          _tabController.index == 4 &&
          _favoritesToolbar.hasSongs)
        SongsToolbarActions(controller: _favoritesToolbar),
      if (isLandscape && !hasMusic && !isScanning)
        Padding(
          padding: EdgeInsets.only(right: sideGutter + AppSpacing.lg),
          child: _buildScanToolbarAction(colorScheme),
        ),
    ];
    // TV 主壳已有顶栏 tab 显示页名：去掉大字标题；无必要 actions 时整条顶栏不挂，
    // 有 actions（如文件夹多选）时保留一条 44px 紧凑顶栏。
    final hasTvAppBar = !kTvBuild || appBarActions.isNotEmpty;

    return Scaffold(
      extendBodyBehindAppBar: floats && hasTvAppBar,
      // 五件套走 [glassAppBar]。本页顶栏没有 bottom（分类区已改为 body 内
      // 可折叠 header），遮罩铺满整条栏；原先手写时漏了 scrolledUnderElevation
      // 与 surfaceTintColor —— M3 滚动会持续给栏体叠色，越滚越不透明。
      appBar: !hasTvAppBar
          ? null
          : glassAppBar(
        context,
        leading: kTvBuild ? null : glassBackLeading(context),
        centerTitle: centerPageTitle(context, tabId: 'library'),
        titleSpacing: kTvBuild ? 8 : sideGutter + AppSpacing.lg,
        toolbarHeight: kTvBuild ? 44 : null,
        title: kTvBuild ? const SizedBox.shrink() : _buildPageTitle(textTheme),
        actions: appBarActions,
      ),
      body: Stack(
        children: [
          _buildBody(
            context,
            libraryProvider,
            colorScheme,
            textTheme,
            isScanning: isScanning,
            hasMusic: hasMusic,
            isLandscape: isLandscape,
            compactHeader: compactHeader,
            glass: floats && hasTvAppBar,
            appBarTotalHeight: hasTvAppBar ? appBarTotalHeight : 0,
          ),
          // 文件夹多选态：底部 Vibrant 悬浮工具栏（非 TV；区域固定、不随内容
          // 滚动，宽屏按 480 居中）。顶栏那排多选动作同时收起（见
          // [FoldersToolbarActions]）。
          if (!kTvBuild) _buildFoldersSelectionToolbar(context),
        ],
      ),
      floatingActionButton: isLandscape
          ? null
          : Padding(
              padding: EdgeInsets.only(right: sideGutter),
              child: _buildScanFAB(context, colorScheme),
            ),
    );
  }

  /// 文件夹多选态的底部 Vibrant 悬浮工具栏：`已选 N 项` + 全选 / 移除所选
  /// （error 语义）+ 主操作「退出」。期间底栏与播放条经
  /// [kPrimaryChromeSuppressed] 让位，位置取手势条净空 + 12dp。
  Widget _buildFoldersSelectionToolbar(BuildContext context) {
    return Positioned(
      left: AppSpacing.lg,
      right: AppSpacing.lg,
      bottom: MediaQuery.viewPaddingOf(context).bottom + AppSpacing.md,
      child: ListenableBuilder(
        listenable: _foldersToolbar,
        builder: (BuildContext context, Widget? _) {
          final FoldersToolbarController t = _foldersToolbar;
          if (!t.selecting || _tabController.index != 3) {
            return const SizedBox.shrink();
          }
          final bool all = t.allSelected;
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: M3EFloatingToolbar(
                label: '已选 ${t.selectedCount} 项',
                primaryLabel: '退出',
                primaryIcon: Icons.close,
                primaryTooltip: '退出多选',
                primaryKey: const ValueKey('folders-selection-exit'),
                onPrimary: t.removing ? null : t.clearSelection,
                actions: <M3EFloatingToolbarAction>[
                  M3EFloatingToolbarAction(
                    icon: all ? Icons.deselect : Icons.select_all,
                    tooltip: all ? '取消全选' : '全选',
                    widgetKey: const ValueKey('folders-selection-select-all'),
                    onPressed: t.removing ? null : t.toggleSelectAll,
                  ),
                  M3EFloatingToolbarAction(
                    icon: Icons.delete_outline,
                    tooltip: '移除所选文件夹索引',
                    destructive: true,
                    widgetKey: const ValueKey('folders-selection-remove'),
                    onPressed: t.canRemove ? t.onRemoveSelected : null,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// 原 AppBar.bottom 的内容（搜索框 + 分类行）下沉为 body 内可折叠 header。
  ///
  /// 玻璃态把 header 做成**浮层**（[GlassFloatingHeader]）：列表视口铺到 y=0、
  /// 内容从搜索胶囊与页签背后滚过，玻璃才有东西可透。此前 header 在 `Column`
  /// 里占位，列表只能从它下方才开始，顶栏与页签背后永远是空白页面底 ——
  /// 真机反馈「页签底下无法透过内容」即此（与云盘页 / 设置页同一条教训）。
  /// 非玻璃态仍是原来的「垫内衬 + 占位 header + Expanded 列表」，逐像素不变。
  Widget _buildBody(
    BuildContext context,
    LibraryProvider libraryProvider,
    ColorScheme colorScheme,
    TextTheme textTheme, {
    required bool isScanning,
    required bool hasMusic,
    required bool isLandscape,
    required bool compactHeader,
    required bool glass,
    required double appBarTotalHeight,
  }) {
    return NotificationListener<ScrollNotification>(
      onNotification: _onHeaderScrollNotification,
      child: ContentWidth(
        key: const ValueKey('library_content'),
        child: glass
            ? GlassFloatingHeader(
                // 内衬必须在**页面 context**（Scaffold 之上）求值：body 内读
                // `viewPadding.top` 会被 Scaffold 清成 0，少一整个状态栏高度。
                topInset: glassTopContentInset(context),
                header: _buildFloatingHeader(
                  libraryProvider,
                  colorScheme,
                  textTheme,
                  isScanning: isScanning,
                  hasMusic: hasMusic,
                  isLandscape: isLandscape,
                  compactHeader: compactHeader,
                ),
                child: _buildBodyContent(
                  libraryProvider,
                  colorScheme,
                  isScanning: isScanning,
                  hasMusic: hasMusic,
                ),
              )
            : Column(
                children: [
                  // 非玻璃态 body 已在 AppBar 之下，这里高度为 0（保留占位以
                  // 与改造前逐像素一致）。
                  SizedBox(
                    height: glass ? appBarTotalHeight : 0,
                    width: double.infinity,
                  ),
                  _buildFloatingHeader(
                    libraryProvider,
                    colorScheme,
                    textTheme,
                    isScanning: isScanning,
                    hasMusic: hasMusic,
                    isLandscape: isLandscape,
                    compactHeader: compactHeader,
                  ),
                  Expanded(
                    child: _buildBodyContent(
                      libraryProvider,
                      colorScheme,
                      isScanning: isScanning,
                      hasMusic: hasMusic,
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  /// 可折叠 header（搜索胶囊 + 分类行 + 扫描/错误提示条）。
  ///
  /// 两态共用同一棵树：玻璃态由 [GlassFloatingHeader] 实测其高度后注入让位，
  /// 非玻璃态在 `Column` 里占位。
  Widget _buildFloatingHeader(
    LibraryProvider libraryProvider,
    ColorScheme colorScheme,
    TextTheme textTheme, {
    required bool isScanning,
    required bool hasMusic,
    required bool isLandscape,
    required bool compactHeader,
  }) {
    // 空库时标题栏已有唯一扫描入口，宽屏 Row 与窄横屏 Column 都不再重复。
    final showCategoryScan = isLandscape && hasMusic;
    // 库头部折叠走交互弹簧（P2-3）：kSpatialDefault（380 / 0.8）450ms。
    // 系统减弱动态效果时直接落终态。
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 可折叠 header：展开态 = 原 AppBar.bottom 内容（含外层 ContentWidth /
        // Padding），折叠态 = 高度归 0 的占位；用 AnimatedSize 做可中断过渡。
        AnimatedSize(
          duration: reduceMotion
              ? Duration.zero
              : M3ExpressiveMotion.kSpatialDefaultDuration,
          curve: M3ExpressiveMotion.kSpatialDefaultCurve,
          clipBehavior: Clip.hardEdge,
          alignment: Alignment.topCenter,
          child: _headerCollapsed
              ? const SizedBox(width: double.infinity)
              : ContentWidth(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      AppSpacing.lg,
                      compactHeader ? AppSpacing.sm : AppSpacing.md,
                      AppSpacing.lg,
                      compactHeader ? AppSpacing.sm : 0,
                    ),
                    child: compactHeader
                        ? Row(
                            children: [
                              Expanded(
                                flex: 2,
                                child: _buildSearchField(
                                  libraryProvider,
                                  colorScheme,
                                ),
                              ),
                              const Gap(AppSpacing.lg),
                              Expanded(
                                flex: 3,
                                child: _buildCategoryRow(
                                  textTheme,
                                  colorScheme,
                                  showScan: showCategoryScan,
                                ),
                              ),
                            ],
                          )
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // tv: 收起态搜索图标已在分类行首，这里不再占行，
                              // header 高度同步由 116 收到 64。
                              if (!_tvSearchCollapsed) ...[
                                _buildSearchField(
                                  libraryProvider,
                                  colorScheme,
                                ),
                                const Gap(AppSpacing.sm),
                              ],
                              _buildCategoryRow(
                                textTheme,
                                colorScheme,
                                showScan: showCategoryScan,
                                centered: !isLandscape,
                              ),
                            ],
                          ),
                  ),
                ),
        ),
        if (isScanning && hasMusic) ...[
          const M3ELinearWavyProgressIndicator(),
          Padding(
            // 横幅横向对齐页面内容基线（lg）；原来 all(sm) 让它比标题、
            // TabBar、卡片整体左缩进 8dp，是这一页最显眼的内边距不齐。
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.sm,
            ),
            child: Text(
              '正在扫描本地音乐...',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
            ),
          ),
        ],
        if (libraryProvider.error != null)
          Padding(
            // 错误态：从「一行红字」升级为带图标与容器的提示条。
            // 只换视觉，不新增重试按钮（重试入口仍由 FAB / 菜单提供），
            // 避免在视觉改版里引入新的交互路径。
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.sm,
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: colorScheme.errorContainer,
                borderRadius: AppRadius.mdAll,
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.error_outline,
                    size: AppCapsule.cellIcon,
                    color: colorScheme.onErrorContainer,
                  ),
                  const Gap(AppSpacing.sm),
                  Expanded(
                    child: Text(
                      '扫描失败：${libraryProvider.error}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: colorScheme.onErrorContainer,
                          ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// 列表区（五页签 / 扫描中 / 空库）。
  ///
  /// 顶部让位从 `MediaQuery.padding.top` 读：玻璃态是 [GlassFloatingHeader]
  /// 注入的「内衬 + 实测 header 高」，非玻璃态为 0。**必须显式读**——五个
  /// 子页的滚动视图都自带 padding（底部要叠系统净空与胶囊避让），`ScrollView`
  /// 一旦收到非 null padding 就不再消费 MediaQuery 的自动补白。
  Widget _buildBodyContent(
    LibraryProvider libraryProvider,
    ColorScheme colorScheme, {
    required bool isScanning,
    required bool hasMusic,
  }) {
    if (isScanning && !hasMusic) return _buildScanningState(colorScheme);
    if (!hasMusic) return _buildEmptyState(colorScheme);
    return Builder(
      builder: (inner) {
        final double topInset = MediaQuery.paddingOf(inner).top;
        return TabBarView(
          controller: _tabController,
          // 一级横滑切底部 tab 优先，子分类改点顶部导航按钮选择。
          physics: const NeverScrollableScrollPhysics(),
          children: [
            SongsPage(
              songs: libraryProvider.songs,
              toolbar: _songsToolbar,
              // 顶栏已承载随机/定位/排序，列表不再重复一行。
              showHeaderActions: false,
              topInset: topInset,
            ),
            AlbumsPage(albums: libraryProvider.albums, topInset: topInset),
            ArtistsPage(artists: libraryProvider.artists, topInset: topInset),
            FoldersPage(
              folders: libraryProvider.folders,
              toolbar: _foldersToolbar,
              // 顶栏已承载计数 / 多选 / 全选 / 移除，列表不再重复一行
              // （留在列表上方会被玻璃浮顶栏吞掉点击）。
              showHeaderActions: false,
              topInset: topInset,
            ),
            _LocalFavoritesTab(
              toolbar: _favoritesToolbar,
              topInset: topInset,
            ),
          ],
        );
      },
    );
  }

  /// 页标题：文件夹页进入多选时显示「已选 N 个」（沿用移动前那一行的文案，
  /// 短串不会被窄屏省略掉、也不挤掉右侧 actions）。
  Widget _buildPageTitle(TextTheme textTheme) {
    final style = textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600);
    if (_tabController.index == 3) {
      return ListenableBuilder(
        listenable: _foldersToolbar,
        builder: (context, _) => Text(
          _foldersToolbar.selecting
              ? '已选 ${_foldersToolbar.selectedCount} 个'
              : '本地音乐',
          style: style,
        ),
      );
    }
    return Text('本地音乐', style: style);
  }

  /// tv: 收起态只画搜索图标——搜索框一旦进入焦点路径，遥控器路过（焦点落到
  /// TextField）就会立刻弹输入法，用户并没打算搜索。故 TV 下必须先按 OK
  /// 展开成输入框，键盘才出现。
  bool get _tvSearchCollapsed => kTvBuild && !_searchInputEnabled;

  /// tv: 展开搜索输入框并移入焦点（触发输入法）。已展开时只把焦点要回来。
  void _expandTvSearch() {
    // 折叠态下搜索框不在树上，点顶栏图标必须先让 header 展开。
    if (_headerCollapsed) setState(() => _headerCollapsed = false);
    if (_searchInputEnabled) {
      _searchFocusNode.requestFocus();
      return;
    }
    setState(() => _searchInputEnabled = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchInputEnabled) _searchFocusNode.requestFocus();
    });
  }

  /// 页签切换时重建顶栏：曲目页才显示随机/定位/排序三枚按钮。
  void _onTabChangedForToolbar() {
    if (!mounted) return;
    setState(() {});
    // 切离「文件夹」页签时把底栏让位放开（多选态只在文件夹页签内成立）。
    _syncFoldersChromeSuppressed();
  }

  /// 文件夹多选态 ↔ 底部 chrome 让位：仅非 TV、处于多选且停在「文件夹」页签
  /// （index 3）时置位；退出 / 切页签 / 列表清空自动退出时复位。
  void _syncFoldersChromeSuppressed() {
    final bool want =
        !kTvBuild && _foldersToolbar.selecting && _tabController.index == 3;
    if (want == _holdsChromeSuppression) return;
    _holdsChromeSuppression = want;
    kPrimaryChromeSuppressed.value = want;
  }

  void _releaseChromeSuppression() {
    if (!_holdsChromeSuppression) return;
    _holdsChromeSuppression = false;
    kPrimaryChromeSuppressed.value = false;
  }

  /// tv: 焦点离开搜索框即收起为图标，避免展开态常驻后遥控再次路过又弹键盘。
  void _onSearchFocusChanged() {
    if (!mounted) return;
    final bool focused = _searchFocusNode.hasFocus;
    if (focused == _searchInputEnabled) return;
    setState(() => _searchInputEnabled = focused);
  }

  void _activateSearchFocus() {
    if (kTvBuild) {
      _expandTvSearch();
      return;
    }
    // 折叠态点顶栏搜索图标：先让 header 展开，搜索框才会重新出现在树上。
    if (_headerCollapsed) setState(() => _headerCollapsed = false);
    if (_searchInputEnabled) return;
    setState(() => _searchInputEnabled = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchInputEnabled) _searchFocusNode.requestFocus();
    });
  }

  /// 滚动折叠/展开的滞回判定：只认纵向滚动（过滤 TabBarView 横滑），
  /// 且仅在目标值变化时 setState —— 禁止每帧重建。返回 false 让通知继续冒泡。
  bool _onHeaderScrollNotification(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    final double pixels = notification.metrics.pixels;
    if (!_headerCollapsed && pixels > 120) {
      // 折叠前先撤掉输入焦点，避免输入法悬空、失焦回调与折叠态打架；
      // 但保留列表浏览焦点，避免焦点被撤回 Scope 后跳回首行引发振荡。
      _dismissSearchFocus(preservePrimaryFocus: true);
      setState(() => _headerCollapsed = true);
    } else if (_headerCollapsed && pixels < 20) {
      setState(() => _headerCollapsed = false);
    }
    return false;
  }

  /// tv: 搜索框焦点逃逸——见 initState 里 onKeyEvent 的注释。
  ///
  /// 单行搜索框没有纵向光标移动，上下键直接把焦点移出；左右键保留光标
  /// 编辑语义，光标到文本边缘才移出。IME 组合中不拦截（输入法接管按键）。
  KeyEventResult _onSearchKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final value = _searchController.value;
    if (value.composing.isValid) {
      return KeyEventResult.ignored; // IME 接管一切按键
    }
    final key = event.logicalKey;
    final selection = value.selection;
    // dpad root 的编程式移动：输入框持焦时直接移焦点（绕过光标编辑门槛）
    final controller = node.context == null
        ? null
        : Dpad.maybeOf(node.context!);
    if (controller == null) {
      return KeyEventResult.ignored;
    }
    switch (key) {
      case LogicalKeyboardKey.arrowUp:
        controller.moveUp();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        controller.moveDown();
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowLeft:
        if (selection.isValid &&
            selection.isCollapsed &&
            selection.baseOffset <= 0) {
          controller.moveLeft();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      case LogicalKeyboardKey.arrowRight:
        if (selection.isValid &&
            selection.isCollapsed &&
            selection.baseOffset >= value.text.length) {
          controller.moveRight();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      default:
        return KeyEventResult.ignored;
    }
  }

  /// tv: 搜索入口图标（收起态）。遥控器点选/按 OK 才展开输入框，
  /// 焦点路过图标不会触发输入法（口径同 [TvShell] 的搜索按钮）。
  Widget _buildTvSearchIcon(ColorScheme cs) {
    return SizedBox(
      height: 48,
      width: 48,
      child: DpadFocusable(
        debugLabel: 'library_search_icon',
        tapToSelect: false,
        onSelect: _expandTvSearch,
        child: IconButton(
          visualDensity: const VisualDensity(horizontal: -3, vertical: -2),
          constraints: const BoxConstraints.tightFor(width: 48, height: 48),
          icon: const Icon(Icons.search, size: 22),
          tooltip: '搜索本地音乐',
          onPressed: _expandTvSearch,
        ),
      ),
    );
  }

  /// 折叠态顶栏搜索图标：与随机/定位/排序/Folders 同排。点击统一走
  /// [_activateSearchFocus] —— 它会展开 header、重建搜索框并请求焦点；
  /// TV 分支交给 [_expandTvSearch]（同样先展开 header）。
  Widget _buildCollapsedSearchIcon(ColorScheme cs) {
    // 走 [AppIconButton] 而不是原生 IconButton：玻璃模式下它会换成正圆玻璃
    // + 按压缩放，与同一行里的随机/定位/排序按钮同一套外观。此前这里漏了，
    // 玻璃态顶栏里只有这枚搜索图标是裸图标（真机反馈「搜索按钮没做适配」）。
    return AppIconButton(
      visualDensity: const VisualDensity(horizontal: -3, vertical: -2),
      constraints: const BoxConstraints.tightFor(width: 48, height: 48),
      icon: Icon(Icons.search, size: 22, color: cs.onSurface),
      tooltip: '搜索本地音乐',
      onPressed: _activateSearchFocus,
    );
  }

  Widget _buildSearchField(LibraryProvider library, ColorScheme cs) {
    final field = SizedBox(
    height: 48,
    child: TextField(
      controller: _searchController,
      focusNode: _searchFocusNode,
      contextMenuBuilder: buildAppTextContextMenu,
      onTapOutside: (_) => _dismissSearchFocus(),
      onTap: _activateSearchFocus,
      decoration: InputDecoration(
        hintText: '搜索本地音乐',
        prefixIcon: const Icon(Icons.search, size: 20),
        suffixIcon: _searchController.text.isNotEmpty
            ? IconButton(
                icon: const Icon(Icons.clear, size: 20),
                onPressed: () {
                  _searchController.clear();
                  library.clearSearch();
                },
              )
            : null,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        border: OutlineInputBorder(
          borderRadius: AppRadius.xlAll,
          borderSide: BorderSide.none,
        ),
        filled: true,
        // 玻璃模式填充改透明：外层 LiquidGlass 成为可视层
        // （与搜索页 _buildSearchField 同口径）。
        fillColor:
            (kLiquidGlassSupported && kLiquidGlassEnabled.value)
            ? Colors.transparent
            : cs.surfaceContainerLow,
      ),
      onChanged: (value) {
        library.setSearchQuery(value);
        setState(() {});
      },
    ),
    );
    final Widget body = kTvBuild
        ? field
        : Focus(descendantsAreFocusable: _searchInputEnabled, child: field);
    if (!(kLiquidGlassSupported && kLiquidGlassEnabled.value)) return body;
    return prismThemed(
      context,
      prism.LiquidGlass(
        style: glassPillStyleOf(context),
        child: Padding(
          // 胶囊比输入框大一圈：给按压形变留空间（同搜索页）。
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: body,
        ),
      ),
    );
  }

  Widget _buildCategoryRow(TextTheme textTheme, ColorScheme colorScheme,
      {required bool showScan, bool centered = false}) => Row(
    children: [
      // tv: 搜索图标并入分类行首，不再单独占一整行（收起态避免多出一段空白）。
      if (_tvSearchCollapsed) ...[
        _buildTvSearchIcon(colorScheme),
        const Gap(AppSpacing.sm),
      ],
      Expanded(child: _buildCategoryTabs(textTheme, centered: centered)),
      if (showScan) ...[
        const Gap(AppSpacing.sm),
        _buildScanToolbarAction(colorScheme),
      ],
    ],
  );

  Widget _buildCategoryTabs(TextTheme textTheme, {bool centered = false}) =>
      GlassTabBar(
        labels: const ['曲目', '专辑', '艺术家', '文件夹', '收藏'],
        selectedIndex: _tabController.index,
        // 横滑时父页不一定重绘，指示器交给组件自己跟 controller 走。
        indexAnimation: _tabController.animation,
        indexOf: () => _tabController.index,
        onSelect: (index) => _tabController.animateTo(index),
        // 角标：曲目 / 专辑 / 艺术家 / 文件夹 / 收藏的计数落在页签 icon 右下角。
        // 收藏口径与 _LocalFavoritesTab 一致：未过滤的本地歌曲 × 本地收藏 id。
        badges: () {
          final library = context.watch<LibraryProvider>();
          final favoriteIds = context.watch<LocalFavoritesProvider>().favoriteIds;
          return <int, String>{
            0: '${library.songs.length}',
            1: '${library.albums.length}',
            2: '${library.artists.length}',
            3: '${library.folders.length}',
            4: '${library.allSongs.where((s) => favoriteIds.contains(s.id)).length}',
          };
        }(),
        materialBuilder: () => TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: '曲目'),
            Tab(text: '专辑'),
            Tab(text: '艺术家'),
            Tab(text: '文件夹'),
            Tab(text: '收藏'),
          ],
          isScrollable: true,
          tabAlignment: centered ? TabAlignment.center : TabAlignment.start,
          labelStyle: textTheme.titleSmall,
          unselectedLabelStyle: textTheme.titleSmall,
          dividerColor: Colors.transparent,
        ),
      );

  /// 横屏扫描入口放在分类行右侧；空库时留在标题栏，与竖屏 FAB 共用菜单和焦点保护。
  Widget _buildScanToolbarAction(ColorScheme colorScheme) => _tvSheetRow(
    () => _showScanMenu(context),
    ExcludeFocus(
      child: M3EFilledButton.tonal(
        key: const ValueKey('library_scan_toolbar'),
        tooltip: '扫描本地音乐',
        onPressed: () => _showScanMenu(context),
        decoration: M3EButtonDecoration(
          fixedSize: const Size(48, 48),
          padding: EdgeInsets.zero,
          borderRadius: AppRadius.lg,
          backgroundColor: WidgetStatePropertyAll(colorScheme.primaryContainer),
          foregroundColor: WidgetStatePropertyAll(colorScheme.onPrimaryContainer),
        ),
        child: const Icon(Icons.add),
      ),
    ),
    debugLabel: 'library_scan_toolbar',
    focusNode: _tvFabNode,
  );

  Widget _buildScanFAB(BuildContext context, ColorScheme colorScheme) {
    // 宿主将浮动播放栏占位注入 MediaQuery；FAB 默认位置只参考系统 viewPadding。
    // 将这部分占位补到 FAB 上，保持在播放栏上方并保留间距。
    final mediaQuery = MediaQuery.of(context);
    final playerInset =
        (mediaQuery.padding.bottom - mediaQuery.viewPadding.bottom).clamp(
          0.0,
          double.infinity,
        );
    // 液态玻璃：悬浮胶囊被抬高一整段 Dock 槽位高，按钮避让同量叠加，
    // 否则胶囊压住加号（与悬浮播放器同一份连续抬升口径，含收起过渡）。
    final glassRaise = resolveGlassDockRaise(
      glassShell: kLiquidGlassSupported && kLiquidGlassEnabled.value,
      chromeCollapse: BottomChromeScope.chromeCollapseOf(context),
      dockSlotHeight: glassDockSlotHeight,
    );
    // tv: TV 分支仍用单 FAB + 扫描弹层：弹层行有完整的 DpadFocusable 焦点
    // 接线，而 FAB 菜单项挂在 Overlay 里无法按 TV 焦点约定接线（菜单非路由，
    // 遥控语义残缺）。非 TV 才换成 FAB 菜单。
    if (kTvBuild) {
      return Padding(
        padding: EdgeInsets.only(bottom: playerInset + 12 + glassRaise),
        child: _tvSheetRow(
          () => _showScanMenu(context),
          debugLabel: 'library_scan_fab',
          focusNode: _tvFabNode,
          // tv: M3EFab 不带焦点节点，包成 DpadFocusable 才能被遥控选中
          // （点击仍走 FAB 自身的 onPressed —— 内层手势优先）。
          ExcludeFocus(
            child: GlassFab(
              onPressed: () => _showScanMenu(context),
              icon: const Icon(Icons.add),
              tooltip: '扫描本地音乐',
            ),
          ),
        ),
      );
    }
    // 竖屏加号按玻璃开关分流（用户口径）：玻璃开沿用原来的玻璃圆钮 + 玻璃
    // 底部弹层（弹层与玻璃面一套语汇）；玻璃关换成 M3E 风格 FAB 菜单
    // （m3e_core 的 M3EFabMenu，经 GlassFabMenu 适配层传 tooltip / 项模型）。
    // 非 TV：M3EButton 内核会自建 FocusNode 并用 FocusRing 画 primary 色
    // 焦点描边（外观与 TV 焦点环一致），键盘方向键/Tab 遍历到就会显示，
    // 触屏点击不持焦；玻璃分支是自绘手势、没有焦点环，同样整树禁聚焦。
    // 非 TV 没有遥控导航语义，整树禁聚焦消除该视觉；
    // 与 TV 下 DpadFocusable.excludeChildFocus 同语义，重复包裹无害。
    final Widget scanEntry = (kLiquidGlassSupported && kLiquidGlassEnabled.value)
        ? GlassFab(
            onPressed: () => _showScanMenu(context),
            icon: const Icon(Icons.add),
            tooltip: '扫描本地音乐',
          )
        : GlassFabMenu(
            tooltip: '扫描本地音乐',
            icon: const Icon(Icons.add),
            closeIcon: const Icon(Icons.close),
            onOpenChanged: (open) {
              if (open) _dismissSearchFocus();
            },
            items: [
              GlassFabMenuItem(
                icon: const Icon(Icons.refresh),
                label: '扫描音乐',
                onPressed: () =>
                    context.read<LibraryProvider>().loadLocalMusic(),
              ),
              GlassFabMenuItem(
                icon: const Icon(Icons.create_new_folder_outlined),
                label: '添加扫描文件夹',
                // 菜单不是路由：回调直接开管理面板，不能 Navigator.pop。
                onPressed: () => _showScanFolderManagement(context),
              ),
              GlassFabMenuItem(
                icon: const Icon(Icons.folder_off_outlined),
                label: '排除文件夹',
                onPressed: () => _showExcludedFolderManagement(context),
              ),
              GlassFabMenuItem(
                icon: const Icon(Icons.tune),
                label: '更多设置',
                onPressed: () => _showScanSettingsSheet(context),
              ),
            ],
          );
    return Padding(
      padding: EdgeInsets.only(bottom: playerInset + 12 + glassRaise),
      child: ExcludeFocus(child: scanEntry),
    );
  }

  /// tv: 弹层内的行/开关包成 [DpadFocusable] 单停点。
  ///
  /// 这些行原本只有 `onTap`、不带焦点节点，遥控下弹层打开后整片没有落点
  /// （2026-10-04：本地音乐加号点开后无任何焦点）。触屏路径原样返回，零变化。
  ///
  /// [autofocus] 不可靠（2026-10-05 真机实测）：Flutter 的 `Focus.autofocus` 走
  /// `FocusScopeNode.autofocus(node)`，只在 scope **首次**执行 `_doRequestFocus`
  /// 时消费一次；m3e 弹层是复用/延迟挂载的路由，实测首项拿不到焦点，焦点反而
  /// 落到评分更高的末行开关上（用户反馈「要按两次才有焦点」）。故本方法改为
  /// 记录**弹层内是否已有节点持焦**，由 [_tvEnsureSheetFocus] 在打开后显式补一次
  /// `requestFocus`。
  Widget _tvSheetRow(
    VoidCallback? action,
    Widget child, {
    bool autofocus = false,
    String? debugLabel,
    FocusNode? focusNode,
    ValueChanged<bool>? onFocusChange,
  }) {
    if (!kTvBuild) return child;
    return DpadFocusable(
      autofocus: autofocus,
      debugLabel: debugLabel,
      focusNode: focusNode,
      onSelect: action,
      enabled: action != null,
      onFocusChange: onFocusChange,
      child: child,
    );
  }

  /// tv: 弹层挂载后显式把焦点交给 [target]（**只尝试一次**）。
  ///
  /// 挂在弹层内容根节点的 post-frame 回调里：此时所有行都已布局、各自的
  /// 渲染矩形可用，`requestFocus` 才能被 dpad 与 [TvFocusHighlight] 正常识别。
  ///
  /// 判「弹层内是否已有人持焦」必须**按子树归属**判断，不能只看
  /// `primaryFocus.hasFocus`：弹层打开瞬间，焦点从页面移交到弹层路由是
  /// **异步**的，此刻 `primaryFocus` 仍是页面里的节点（如扫描 FAB）且
  /// `hasFocus == true`，直接按 hasRun 之外的「有人持焦就放弃」会把首项焦点
  /// 整个吞掉——这正是 2026-10-05 真机看到的「焦点落在末行开关上」。
  ///
  /// [hasRun] 读、[markRun] 写，两者配对实现自锁——本方法在 build 里被调用，
  /// 每帧都会走到，但只允许真正请求一次，否则会反复 `requestFocus` 打断
  /// 用户后续的正常移动。
  void _tvEnsureSheetFocus(
    FocusNode? target,
    BuildContext sheetContext, {
    required bool Function() hasRun,
    required void Function() markRun,
  }) {
    if (!kTvBuild || target == null || hasRun()) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (hasRun()) return;
      markRun();
      if (!target.canRequestFocus) return;
      if (target.context == null || !target.context!.mounted) return;
      if (_tvFocusInsideSheet(sheetContext)) return;
      target.requestFocus();
    });
  }

  /// 焦点是否落在 [sheetContext] 这棵子树里（用于「弹层内是否已有人持焦」）。
  bool _tvFocusInsideSheet(BuildContext sheetContext) {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    final target = sheetContext as Element;
    var found = false;
    ctx.visitAncestorElements((el) {
      if (identical(el, target)) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  void _showScanMenu(BuildContext context) {
    _dismissSearchFocus();
    _tvScanMenuFocusRequested = false;
    final provider = context.read<LibraryProvider>();
    showGlassM3EModalSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return Consumer<LibraryProvider>(
          builder: (ctx, library, _) {
            // 每个动作只写一份：触屏走 ListTile 的 onTap、TV 走
            // DpadFocusable 的 onSelect，两条路径共用同一份实现，
            // 免得改了一边忘了另一边。
            void rescan() {
              Navigator.pop(ctx);
              provider.loadLocalMusic();
            }

            // 原addScanFolder 回调已并入 [_showScanFolderManagement]（那里才有列表上下文，
            // 添加后能就地看到结果），此处不再需要。

            void manageScanFolders() {
              Navigator.pop(ctx);
              _showScanFolderManagement(context);
            }

            void manageExcluded() {
              Navigator.pop(ctx);
              _showExcludedFolderManagement(context);
            }

            // 弹层底部避让已由 glass_sheet.dart 的系统层统一处理，这里不再
            // 重复抬高（否则与系统层叠加出一段空白）。

            return SafeArea(
              child: Builder(
                builder: (sheetCtx) {
                  // tv: 首项焦点在弹层挂载后再显式请求（autofocus 不可靠，
                  // 见 [_tvEnsureSheetFocus] 说明）。build 里每帧都调，靠
                  // _tvScanMenuFocusRequested 自锁，只真正请求一次。
                  _tvEnsureSheetFocus(
                    _tvScanMenuFirstNode,
                    sheetCtx,
                    hasRun: () => _tvScanMenuFocusRequested,
                    markRun: () => _tvScanMenuFocusRequested = true,
                  );
                  return SingleChildScrollView(
                    child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                  Padding(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    child: Text(
                      '扫描本地音乐',
                      style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  // tv: 首项持有显式焦点节点，由 [_tvEnsureSheetFocus] 在弹层
                  // 挂载后主动请求（`autofocus` 在 m3e 弹层里不可靠）
                  _tvSheetRow(
                    rescan,
                    debugLabel: 'scan_menu_rescan',
                    ListTile(
                      leading: const Icon(Icons.refresh),
                      title: const Text('扫描音乐'),
                      subtitle: Text(library.scanOnlySelectedFolders
                          ? '只扫描已添加的文件夹及其子目录'
                          : '扫描默认目录和已添加的文件夹'),
                      onTap: rescan,
                    ),
                    focusNode: _tvScanMenuFirstNode,
                  ),
                  // 打开扫描文件夹管理面板（列出已添加项 + 移除）。
                  // 此前直接调文件夹选择器，加完就看不到有哪些、也没法移除，
                  // 用户以为没持久化（实际已存盘，见 LocalMusicRepository.saveFolders）。
                  _tvSheetRow(
                    manageScanFolders,
                    debugLabel: 'scan_menu_add_folder',
                    ListTile(
                      leading: const Icon(Icons.create_new_folder_outlined),
                      title: const Text('添加扫描文件夹'),
                      subtitle: Text(
                          '管理要扫描的文件夹'
                          '${provider.scanFolders.isEmpty ? '' : '（已添加 ${provider.scanFolders.length} 个）'}'),
                      onTap: manageScanFolders,
                    ),
                  ),
                  _tvSheetRow(
                    manageExcluded,
                    debugLabel: 'scan_menu_excluded',
                    ListTile(
                      leading: const Icon(Icons.folder_off_outlined),
                      title: const Text('排除文件夹'),
                      subtitle: Text(
                          '已排除 ${provider.excludedFolders.length} 个文件夹'),
                      onTap: manageExcluded,
                    ),
                  ),
                  // tv: 开关行同样要单停点；OK 键翻转取值
                  ..._buildScanSwitchRows(library),
                  const Gap(AppSpacing.sm),
                    ],
                    ),
                  );
                },
              ),
            );
          },
        );
      },
    );
  }

  /// 「更多设置」弹层：FAB 菜单拆出的两个开关（只扫描指定文件夹 /
  /// 过滤短音频）。竖屏菜单点击进入；横屏全量弹层已含这两行，不重复入口。
  void _showScanSettingsSheet(BuildContext context) {
    _dismissSearchFocus();
    _tvScanSettingsFocusRequested = false;
    showGlassM3EModalSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return Consumer<LibraryProvider>(
          builder: (ctx, library, _) {
            return SafeArea(
              child: Builder(
                builder: (sheetCtx) {
                  // tv: 首项焦点在弹层挂载后再显式请求（autofocus 不可靠，
                  // 见 [_tvEnsureSheetFocus] 说明）。
                  _tvEnsureSheetFocus(
                    _tvScanSettingsFirstNode,
                    sheetCtx,
                    hasRun: () => _tvScanSettingsFocusRequested,
                    markRun: () => _tvScanSettingsFocusRequested = true,
                  );
                  return SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(AppSpacing.lg),
                          child: Text(
                            '扫描设置',
                            style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        ..._buildScanSwitchRows(library),
                        const Gap(AppSpacing.sm),
                      ],
                    ),
                  );
                },
              ),
            );
          },
        );
      },
    );
  }

  /// 两个扫描开关行：横屏全量弹层与「更多设置」弹层共用，避免两份逻辑漂移。
  List<Widget> _buildScanSwitchRows(LibraryProvider library) => [
        _tvSheetRow(
          () => library.setScanOnlySelectedFolders(
              !library.scanOnlySelectedFolders),
          debugLabel: 'scan_switch_only_selected',
          AppSwitchTile(
            title: const Text('只扫描指定文件夹'),
            subtitle: const Text('跳过系统媒体库和默认目录，仅扫描已添加的文件夹'),
            value: library.scanOnlySelectedFolders,
            onChanged: library.setScanOnlySelectedFolders,
          ),
        ),
        _tvSheetRow(
          () => library.setFilterShortAudio(!library.filterShortAudio),
          debugLabel: 'scan_switch_filter_short',
          AppSwitchTile(
            title: const Text('过滤不超过 60 秒的音频'),
            subtitle: const Text(
                '默认关闭，开启后本地音乐列表只显示时长大于 60 秒的音频'),
            value: library.filterShortAudio,
            onChanged: library.setFilterShortAudio,
          ),
        ),
      ];

  /// 从路径取目录名。
  ///
  /// Windows 上路径是 `C:\Users\...\Music`，只按 `/` 切分拿到的会是整条路径
  /// （弹窗里显示成一长串）。这里同时兼容两种分隔符。
  static String _folderDisplayName(String path) {
    if (FolderPickerService.isTreeUri(path)) {
      return FolderPickerService.displayName(path);
    }
    final parts = path
        .split(RegExp(r'[/\\]'))
        .where((p) => p.isNotEmpty)
        .toList();
    return parts.isEmpty ? path : parts.last;
  }

  /// 扫描文件夹管理：列出已添加的扫描目录并支持移除。
  ///
  /// 此前「添加扫描文件夹」只有添加入口、没有列表，添加后既看不到加了哪些、
  /// 也无法移除 —— 用户以为"没持久化"（其实 `_scanFolders` 已存盘）。
  /// 这里与 [_showExcludedFolderManagement] 对称，补上可见性与可管理性。
  void _showScanFolderManagement(BuildContext context) {
    _dismissSearchFocus();
    final provider = context.read<LibraryProvider>();
    showGlassM3EModalSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final scanFolders = provider.scanFolders;

            Future<void> addFolder() async {
              _dismissSearchFocus();
              // 先试系统 SAF 选择器，打不开（PICKER_UNAVAILABLE，TV 常见）才
              // 兜底内置目录选择弹层——见 [pickFolderTv]。
              final tvPath = await pickFolderTv(context, title: '选择扫描文件夹');
              if (tvPath == null) return; // 用户取消
              final success = await provider.addScanFolder(path: tvPath);
              if (success && ctx.mounted) {
                setModalState(() {});
                if (context.mounted) {
                  showToast('已添加扫描文件夹，点击扫描音乐生效', long: true);
                }
              }
            }

            // tv: 首焦点交给「添加扫描文件夹」（主动作）。此前面板漏接
            // 首焦点，TV 上打开后遥控无任何落点；与 [_showScanMenu] 同一
            // 修法，改用公共组件 [TvSheetFocus]。
            return TvSheetFocus(
              targetNode: _tvScanFolderAddNode,
              child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '扫描文件夹',
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        // tv: 关闭按钮也要能被选中（否则弹层只有列表行可达）
                        _tvSheetRow(
                          () => Navigator.pop(ctx),
                          debugLabel: 'scan_folder_close',
                          IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.pop(ctx),
                          ),
                        ),
                      ],
                    ),
                    const Gap(AppSpacing.xs),
                    Text(
                      provider.scanOnlySelectedFolders
                          ? '仅扫描下方文件夹及其子目录，重启后依然生效'
                          : '已添加的文件夹会与默认目录一起扫描，重启后依然生效',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const Gap(AppSpacing.md),
                    if (scanFolders.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
                        child: Center(child: Text('暂无添加的扫描文件夹')),
                      )
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: MediaQuery.of(ctx).size.height * 0.35,
                        ),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: scanFolders.length,
                          itemBuilder: (context, index) {
                            final folder = scanFolders[index];
                            void remove() {
                              provider.removeScanFolder(folder);
                              setModalState(() {});
                            }

                            // tv: 整行单停点，OK=移除该文件夹
                            return _tvSheetRow(
                              remove,
                              debugLabel: 'scan_folder_remove_row',
                              ListTile(
                                leading: const Icon(Icons.folder_outlined),
                                title: Text(
                                  _folderDisplayName(folder),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  folder,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: IconButton(
                                  icon: const Icon(Icons.remove_circle_outline),
                                  onPressed: remove,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    const Gap(AppSpacing.md),
                    SizedBox(
                      width: double.infinity,
                      child: _tvSheetRow(
                        addFolder,
                        FilledButton.tonalIcon(
                          icon: const Icon(Icons.create_new_folder_outlined),
                          label: const Text('添加扫描文件夹'),
                          onPressed: addFolder,
                        ),
                        debugLabel: 'scan_folder_add',
                        focusNode: _tvScanFolderAddNode,
                      ),
                    ),
                  ],
                ),
              ),
              ),
            );
          },
        );
      },
    );
  }

  void _showExcludedFolderManagement(BuildContext context) {
    _dismissSearchFocus();
    final provider = context.read<LibraryProvider>();
    showGlassM3EModalSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final excludedFolders = provider.excludedFolders;

            Future<void> addExcluded() async {
              _dismissSearchFocus();
              // 同扫描文件夹：先系统 SAF，打不开才兜底内置弹层。
              final tvPath = await pickFolderTv(
                context,
                title: '选择要排除的文件夹',
              );
              if (tvPath == null) return; // 用户取消
              final success =
                  await provider.addExcludedFolder(path: tvPath);
              if (success) {
                setModalState(() {});
                if (context.mounted) {
                  showToast('已添加排除文件夹，重新扫描后生效', long: true);
                }
              }
            }

            // tv: 首焦点交给「添加排除文件夹」（主动作），同扫描文件夹面板。
            return TvSheetFocus(
              targetNode: _tvExcludedAddNode,
              child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '排除文件夹',
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        // tv: 关闭按钮也要能被选中（否则弹层只有列表行可达）
                        _tvSheetRow(
                          () => Navigator.pop(ctx),
                          debugLabel: 'excluded_close',
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('关闭'),
                          ),
                        ),
                      ],
                    ),
                    const Gap(AppSpacing.xs),
                    Text(
                      '排除的文件夹及其子目录不会被扫描',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const Gap(AppSpacing.md),
                    if (excludedFolders.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
                        child: Center(child: Text('暂无排除文件夹')),
                      )
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: MediaQuery.of(ctx).size.height * 0.35,
                        ),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: excludedFolders.length,
                          itemBuilder: (context, index) {
                            final folder = excludedFolders[index];
                            final name = _folderDisplayName(folder);
                            void remove() {
                              provider.removeExcludedFolder(folder);
                              setModalState(() {});
                            }

                            // tv: 整行单停点，OK=移除该文件夹
                            return _tvSheetRow(
                              remove,
                              debugLabel: 'excluded_remove_row',
                              ListTile(
                                leading: const Icon(Icons.folder_off_outlined),
                                title: Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  folder,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: IconButton(
                                  icon: const Icon(Icons.remove_circle_outline),
                                  onPressed: remove,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    const Gap(AppSpacing.sm),
                    // 添加排除文件夹按钮
                    SizedBox(
                      width: double.infinity,
                      child: _tvSheetRow(
                        addExcluded,
                        debugLabel: 'excluded_add',
                        FilledButton.tonalIcon(
                          onPressed: addExcluded,
                          icon: const Icon(Icons.add),
                          label: const Text('添加排除文件夹'),
                        ),
                      ),
                    ),
                    const Gap(AppSpacing.sm),
                  ],
                ),
              ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildScanningState(ColorScheme colorScheme) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const M3ELoadingIndicator(),
          const Gap(AppSpacing.lg),
          Text(
            '正在扫描本地音乐...',
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(ColorScheme colorScheme) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.library_music_outlined,
            size: 64,
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
          ),
          const Gap(AppSpacing.lg),
          Text(
            '还没有本地音乐',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const Gap(AppSpacing.sm),
          Text(
            '点击扫描按钮添加本地音乐',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
          const Gap(AppSpacing.xl),
          FilledButton.tonal(
            onPressed: () {
              _dismissSearchFocus();
              context.read<LibraryProvider>().loadLocalMusic();
            },
            child: const Text('扫描音乐'),
          ),
        ],
      ),
    );
  }
}

/// 本地音乐收藏 tab：从 `LocalFavoritesProvider` 读取 id 集合，再从
/// `LibraryProvider.allSongs` 中按 id 匹配出完整 Song，传入 `SongsPage`
/// 复用其随机播放 / 排序 / 定位当前播放等交互。
class _LocalFavoritesTab extends StatelessWidget {
  const _LocalFavoritesTab({this.topInset = 0, this.toolbar});

  /// 列表顶部内衬：玻璃态传入顶栏总高，内容滚到栏下时可被页签玻璃采样。
  final double topInset;

  /// 随机 / 定位 / 排序状态；由本页注入，顶栏与本列表共享同一份真值。
  final SongsToolbarController? toolbar;

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryProvider>();
    final localFavorites = context.watch<LocalFavoritesProvider>();
    final favoriteIds = localFavorites.favoriteIds;

    // 收藏的歌曲列表：未过滤的本地歌曲 × 收藏 id 集合
    final allFavorites = library.allSongs
        .where((s) => favoriteIds.contains(s.id))
        .toList();

    // 跟随 LibraryProvider 搜索框过滤
    final query = library.searchQuery.trim().toLowerCase();
    final filtered = query.isEmpty
        ? allFavorites
        : allFavorites
              .where(
                (s) =>
                    s.title.toLowerCase().contains(query) ||
                    s.artist.toLowerCase().contains(query) ||
                    s.album.toLowerCase().contains(query),
              )
              .toList();

    if (allFavorites.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.favorite_border,
              size: 64,
              color: Theme.of(
                context,
              ).colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const Gap(AppSpacing.lg),
            Text(
              '还没有本地收藏',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const Gap(AppSpacing.sm),
            Text(
              '在曲目列表中点击心形图标即可收藏',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(
                  context,
                ).colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            ),
          ],
        ),
      );
    }

    if (filtered.isEmpty) {
      return Center(
        child: Text(
          '没有匹配的收藏',
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }

    return SongsPage(
      songs: filtered,
      toolbar: toolbar,
      // 顶栏已承载随机 / 定位 / 排序，列表不再重复一行（留在列表上方会被
      // 玻璃浮顶栏吞掉点击，与文件夹页签同一个根因）。
      showHeaderActions: false,
      topInset: topInset,
    );
  }
}
