import '../../core/layout/page_layout.dart';
import '../../core/layout/responsive_layout.dart';
import '../../core/theme/app_dimens.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import '../../widgets/md3_pull_to_refresh.dart';
import 'package:provider/provider.dart';

import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/utils/app_toast.dart';
import '../../data/models/song.dart';
import '../../data/repositories/history_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/listen_stats_provider.dart';
import '../../providers/player_provider.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/app_empty_state.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_dialog.dart';
import '../../widgets/glass/glass_segment_bar.dart';
import '../../widgets/m3e_floating_toolbar.dart';
import '../../widgets/m3e_split_sheet.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import '../../widgets/song_list_item.dart';
import '../player/secondary_mini_player.dart';

/// 播放历史页：双数据源 Tab。
///
/// - **云端历史**（默认）：云端播放历史（跨设备同步，由 PlayHistorySyncService
///   在播放在线歌曲时写入），支持 bp 游标翻页；读取数据源由右上角按钮在
///   酷狗概念版（`/youth/playhistory/get`，默认）与酷狗音乐（`/user/history`）
///   之间快速切换，与上传通道相互独立；
/// - **本地歌曲**：本机 HistoryRepository 中「无云端身份」的本地文件歌曲
///   播放记录（在线歌曲的记录已统一走云端，这里不再重复展示）。
///
/// 宿主注入的筛选/扩展钩子仅作用于本地 Tab（云端列表是只读的服务端记录）。
class PlayHistoryPage extends StatefulWidget {
  /// 可选扩展：对本地显示列表应用变换（默认关闭，由宿主注入，用于筛选等）。
  /// [pageKey] 为页面标识（'history'），供扩展状态按页隔离。
  static List<Song> Function(String pageKey, List<Song> songs)? songFilterHook;
  /// 可选扩展：筛选状态变更的监听信号（默认关闭，由宿主注入，
  /// 用于筛选按钮切换后触发本页重建）。
  static Listenable? songFilterListenable;
  /// 可选扩展：顶栏额外操作按钮（默认关闭，由宿主注入；仅本地 Tab 显示）。
  static List<Widget> Function(BuildContext context)? extraAppBarActionsBuilder;

  const PlayHistoryPage({super.key});

  @override
  State<PlayHistoryPage> createState() => _PlayHistoryPageState();
}

class _PlayHistoryPageState extends State<PlayHistoryPage> {
  /// 数据源：0 = 云端历史（默认），1 = 本地歌曲。
  int _source = 0;

  // ---- 本地列表（HistoryRepository，仅本地歌曲）----
  List<Song> _localSongs = [];
  Map<String, int> _localPlayCounts = const {};
  bool _localLoading = true;

  /// 多选编辑模式（仅本地 Tab；与播放列表页/歌单页同一套心智模型）：
  /// 进入后顶栏变为「✕ / 已选 N 首 / 全选 / 删除」，歌曲项显示圆形复选框。
  bool _editMode = false;
  final Set<String> _selectedIds = {};

  /// 是否由本页持有「底部 chrome 让位」开关（见 [kPrimaryChromeSuppressed]）。
  bool _holdsChromeSuppression = false;

  /// 多选编辑态 ↔ 底部 chrome 让位：非 TV 且本地 Tab 处于编辑模式时隐藏
  /// 二级迷你播放器并释放底部预留，把底部让给 Vibrant 悬浮工具栏。
  void _syncEditChromeSuppressed() {
    final bool want = !kTvBuild && _editMode && _source == 1;
    if (want == _holdsChromeSuppression) return;
    _holdsChromeSuppression = want;
    kPrimaryChromeSuppressed.value = want;
  }

  void _releaseChromeSuppression() {
    if (!_holdsChromeSuppression) return;
    _holdsChromeSuppression = false;
    kPrimaryChromeSuppressed.value = false;
  }

  @override
  void dispose() {
    // 页面卸载必须放开底部 chrome 让位，避免后续页面的播放器被全局开关藏掉。
    _releaseChromeSuppression();
    super.dispose();
  }

  List<Song> get _displayLocalSongs {
    final filter = PlayHistoryPage.songFilterHook;
    if (filter == null) return _localSongs;
    return filter('history', _localSongs);
  }

  @override
  void initState() {
    super.initState();
    _loadLocalHistory();
    // 云端历史首拉（未登录时 provider 内部仍会请求失败，页面有未登录空态兜底）。
    // postFrame 延迟：loadHistory 首个 notifyListeners 同步发生，直接在
    // initState 调会在首帧 build 期间 markNeedsBuild 抛异常。
    // force：进页强制刷新——provider 会缓存结果，不强制的话上传了新的
    // 播放记录再进页也看不到（历史页语义要求「进来即最新」）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // ignore: discarded_futures
      context.read<ListenStatsProvider>().loadHistory(force: true);
    });
  }

  Future<void> _loadLocalHistory() async {
    final repo = HistoryRepository();
    final results = await Future.wait([
      repo.getHistory(),
      repo.getPlayCounts(),
    ]);
    if (!mounted) return;
    setState(() {
      // 本地 Tab 仅显示本地歌曲（在线歌曲的播放记录统一走云端历史）
      final all = results[0] as List<Song>;
      _localSongs = all.where((s) => !s.isOnline).toList();
      _localPlayCounts = results[1] as Map<String, int>;
      _localLoading = false;
    });
  }

  void _switchSource(int index) {
    if (index == _source) return;
    setState(() {
      _source = index;
      // 退出编辑模式：多选只属于本地 Tab
      _editMode = false;
      _selectedIds.clear();
    });
    _syncEditChromeSuppressed();
    if (index == 1) {
      // 每次切回本地都重读：期间可能有新的本地歌曲播放记录
      _loadLocalHistory();
    }
  }

  Future<void> _toggleHistorySource() async {
    final stats = context.read<ListenStatsProvider>();
    final next = await stats.switchHistorySource();
    if (!mounted) return;
    final label = next == SettingsRepository.playHistoryReadSourceConcept
        ? '酷狗概念版'
        : '酷狗音乐';
    showToast('播放历史数据源已切换为$label');
    // ignore: discarded_futures
    stats.loadHistory(force: true);
  }

  /// 云端历史顶栏右上角的数据源快速切换按钮：一键在概念版/酷狗音乐间切换。
  Widget _buildHistorySourceAction(BuildContext context) {
    final stats = context.watch<ListenStatsProvider>();
    final isConcept = stats.historyReadSourceIsConcept;
    final currentLabel = isConcept ? '概念版' : '酷狗音乐';
    final otherLabel = isConcept ? '酷狗音乐' : '概念版';
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.sm),
      child: Tooltip(
        message: '当前数据源：$currentLabel，点击切换为$otherLabel',
        child: AppTextButton(
          onPressed: _toggleHistorySource,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.swap_horiz_rounded, size: 18),
              const SizedBox(width: 4),
              Text(currentLabel),
            ],
          ),
        ),
      ),
    );
  }

  void _enterEditMode([String? songId]) {
    setState(() {
      _editMode = true;
      if (songId != null) _selectedIds.add(songId);
    });
    _syncEditChromeSuppressed();
  }

  void _exitEditMode() {
    setState(() {
      _editMode = false;
      _selectedIds.clear();
    });
    _syncEditChromeSuppressed();
  }

  void _toggleSelect(String songId) {
    setState(() {
      if (!_selectedIds.remove(songId)) _selectedIds.add(songId);
    });
  }

  void _toggleSelectAll(List<Song> songs) {
    setState(() {
      if (_selectedIds.length == songs.length) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(songs.map((s) => s.id));
      }
    });
  }

  Future<void> _confirmDeleteSelected() async {
    final count = _selectedIds.length;
    if (count == 0) return;
    final confirmed = await showGlassConfirmDialog(
      context: context,
      title: '删除歌曲',
      content: '确定从播放历史中删除选中的 $count 首歌曲吗？',
      confirmText: '删除',
      destructive: true,
      filled: false,
    );
    if (confirmed == true) {
      await HistoryRepository().removeIds(Set.of(_selectedIds));
      if (mounted) _exitEditMode();
      await _loadLocalHistory();
    }
  }

  @override
  Widget build(BuildContext context) {
    // 可选扩展：筛选/变换状态变更时重建本页（默认监听空信号，无额外开销）。
    //
    // 液态玻璃开关一并并入监听：`MaterialApp.builder` 的 GlassLayer 只换宿主
    // Scope，缓存的页面子树不会重跑 build；不订阅时 `extendBodyBehindAppBar`
    // / 栏体透明 / 顶部内衬会一直停在载入前的值，首屏内容被浮顶栏压住
    // （charts_page.dart 的同一条教训）。
    return ListenableBuilder(
      listenable: Listenable.merge([
        PlayHistoryPage.songFilterListenable ??
            const AlwaysStoppedAnimation<Object?>(null),
        kLiquidGlassEnabled,
      ]),
      builder: (context, _) {
        // 在 builder 内计算：筛选状态变化时重新过滤（build 外计算会被闭包捕获旧值）
        final displaySongs = _displayLocalSongs;
        final editingLocal = _editMode && _source == 1;
        final allSelected =
            displaySongs.isNotEmpty &&
            _selectedIds.length == displaySongs.length;
        final bool glass = glassAppBarFloats();
        return Scaffold(
          // 玻璃态 body 延伸到顶栏之下：这是「顶栏背后有内容可被采样」的前提。
          extendBodyBehindAppBar: glass || frostAppBarFloats(context),
          // 五件套统一走 [glassAppBar]。本页顶栏有切换条（bottom），遮罩只能
          // 盖到「状态栏 + 工具栏」，否则切换条被糊住、透不出下方内容。
          appBar: glassAppBar(
            context,
            leading: editingLocal
                ? AppBackButton(onPressed: _exitEditMode)
                : glassBackLeading(context),
            maskHeight: glassAppBarMaskHeight(context),
            // 显式取 titleLarge：裸 Text 会吃 appBarTheme 的 22/w400，
            // 比其它页标题（titleLarge 22/w600）细一档。
            // 非 TV 的编辑态计数交给底部 Vibrant 悬浮工具栏，顶栏保持页面身份；
            // TV 保留旧「已选 N 首」标题与顶栏动作（遥控不接浮栏）。
            title: Text(
              kTvBuild && editingLocal
                  ? '已选 ${_selectedIds.length} 首'
                  : '播放历史',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            bottom: GlassSegmentBar(
              labels: const ['云端历史', '本地歌曲'],
              selectedIndex: _source,
              onSelect: _switchSource,
              // 计数走页签角标（与本地音乐的曲目/专辑/文件夹角标同款），
              // 不再用列表首行的「共 N 条」占位：那行会把内容压出浮顶栏。
              badges: _segmentBadges(context),
              materialBuilder: () => M3EToggleButtonGroup(
                actions: const [
                  M3EToggleButtonGroupAction(label: Text('云端历史')),
                  M3EToggleButtonGroupAction(label: Text('本地歌曲')),
                ],
                selectedIndex: _source,
                onSelectedIndexChanged: (index) {
                  if (index != null) _switchSource(index);
                },
              ),
            ),
            actions: editingLocal
                // 编辑模式顶栏（仅 TV）：全选 / 删除。非 TV 由底部 Vibrant
                // 悬浮工具栏承载，顶栏不再重复一排动作按钮。
                ? (kTvBuild
                      ? [
                          AppTextButton(
                            onPressed: displaySongs.isEmpty
                                ? null
                                : () => _toggleSelectAll(displaySongs),
                            child: Text(allSelected ? '取消全选' : '全选'),
                          ),
                          AppTextButton(
                            onPressed: _selectedIds.isEmpty
                                ? null
                                : _confirmDeleteSelected,
                            child: Text(
                              '删除',
                              style: TextStyle(
                                color: _selectedIds.isEmpty
                                    ? Theme.of(context).disabledColor
                                    : Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                        ]
                      : const <Widget>[])
                : _source == 1
                ? [
                    // 播放全部 + 批量删除：原先两颗并排的正圆图标钮，收敛成
                    // 一颗分体钮 —— 主段单击仍是播放全部（零额外点击），
                    // 「批量删除」收进尾段菜单。
                    //
                    // 玻璃态与 TV 由 [SplitPlayAllEntry] 内部退回原图标钮形态
                    // （玻璃顶栏是 prism 正圆玻璃，TV 的库菜单不画焦点框）。
                    if (!kTvBuild && displaySongs.isNotEmpty)
                      SplitPlayAllEntry(
                        onPlayAll: () {
                          context.read<PlayerProvider>().playOnlinePlaylist(
                            displaySongs,
                            0,
                          );
                        },
                        actions: [
                          if (_localSongs.isNotEmpty)
                            SplitEntryAction(
                              value: 'batchDelete',
                              icon: Icons.edit_outlined,
                              label: '批量删除',
                              onTap: () => _enterEditMode(),
                            ),
                        ],
                      ),
                    // 可选扩展：宿主注入的额外操作按钮（仅本地 Tab，默认无）
                    ...?PlayHistoryPage.extraAppBarActionsBuilder?.call(context),
                  ]
                : [_buildHistorySourceAction(context)],
          ),
          body: Stack(
            children: [
              ContentWidth(
                // Builder 只为拿到宿主注入后的 MediaQuery（padding.bottom 含悬浮
                // 播放器预留）；玻璃态列表写了显式 padding，会自动补白被关掉。
                child: SecondaryMiniPlayerHost(
                  child: Builder(
                    builder: (context) => _source == 0
                        ? _buildCloudBody(context)
                        : _buildLocalBody(context, displaySongs),
                  ),
                ),
              ),
              if (!kTvBuild && editingLocal)
                _buildEditToolbar(displaySongs, allSelected),
            ],
          ),
        );
      },
    );
  }

  /// 本地 Tab 编辑态的 Vibrant 悬浮工具栏（非 TV）：已选 N 首 + 全选 /
  /// 删除（error 语义）+ 主操作「退出」；左右 16、底 = 手势条净空 + 12。
  /// 玻璃开时由 [M3EFloatingToolbar] 内部换 prism 玻璃胶囊与玻璃圆钮。
  Widget _buildEditToolbar(List<Song> displaySongs, bool allSelected) {
    return Positioned(
      left: AppSpacing.lg,
      right: AppSpacing.lg,
      bottom: MediaQuery.viewPaddingOf(context).bottom + AppSpacing.md,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: M3EFloatingToolbar(
            label: '已选 ${_selectedIds.length} 首',
            primaryLabel: '退出',
            primaryIcon: Icons.close,
            primaryTooltip: '退出选择',
            primaryKey: const ValueKey('history-edit-exit'),
            onPrimary: _exitEditMode,
            actions: <M3EFloatingToolbarAction>[
              M3EFloatingToolbarAction(
                icon: allSelected ? Icons.deselect : Icons.select_all,
                tooltip: allSelected ? '取消全选' : '全选',
                widgetKey: const ValueKey('history-edit-select-all'),
                onPressed: displaySongs.isEmpty
                    ? null
                    : () => _toggleSelectAll(displaySongs),
              ),
              M3EFloatingToolbarAction(
                icon: Icons.delete_outline,
                tooltip: '删除',
                destructive: true,
                widgetKey: const ValueKey('history-edit-delete'),
                onPressed: _selectedIds.isEmpty
                    ? null
                    : _confirmDeleteSelected,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 两个页签的计数角标（玻璃态画在 Dock 图标右下角）。
  ///
  /// 口径与本地音乐页签一致：直接给「当前已加载的条数」，不做 999+ 之类的
  /// 截断（本地音乐同样不截断）。任一计数为 0 时不画角标——`0` 挂在图标上
  /// 只是噪声；云端未登录 / 本地无记录时都没有意义。
  ///
  /// 用 `watch` 主动建依赖：历史条数与本地列表都是异步到的，只有订阅了这
  /// 两个 provider 才会在数据到达后重算角标。
  Map<int, String> _segmentBadges(BuildContext context) {
    final int cloud = context.watch<ListenStatsProvider>().historyEntries.length;
    final int local = _localSongs.length;
    return <int, String>{
      if (cloud > 0) 0: '$cloud',
      if (local > 0) 1: '$local',
    };
  }

  /// 玻璃态列表底部内衬：显式 padding 会关掉 ScrollView 对 MediaQuery 的自动
  /// 补白，系统手势条净空 + 悬浮播放器预留都要显式补回来。
  ///
  /// 必须用**宿主子树里**的 context 读（宿主把胶囊预留注入在
  /// `padding.bottom` 上）；玻璃关闭时返回 0，调用方直接传 `null`。
  double _glassBottomInset(BuildContext context) =>
      appBarFloats(context) ? MediaQuery.paddingOf(context).bottom : 0;

  // ---- 云端历史 Tab ----

  Widget _buildCloudBody(BuildContext context) {
    final bool glass = glassAppBarFloats();
    // 毛玻璃顶栏与液态玻璃同一套浮顶栏列表布局（显式内衬、不塞计数行）。
    final bool floats = glass || frostAppBarFloats(context);
    final loggedIn = context.watch<KugouProvider>().isLoggedIn;
    final stats = context.watch<ListenStatsProvider>();
    if (!loggedIn) return _buildCloudNotLoggedIn();
    if (!stats.historyLoaded && stats.historyLoading) {
      return const Center(child: M3ELoadingIndicator());
    }
    if (stats.historyError != null && stats.historyEntries.isEmpty) {
      return _buildErrorRetry(
        message: '云端历史加载失败',
        onRetry: () => stats.loadHistory(force: true),
      );
    }
    final entries = stats.historyEntries;
    if (entries.isEmpty) return _buildCloudEmpty();
    final Widget list = Md3PullToRefresh(
      onRefresh: () => stats.loadHistory(force: true),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          // 滚动到接近底部时预取下一页（bp 游标翻页）
          if (notification.metrics.pixels >=
                  notification.metrics.maxScrollExtent - 400 &&
              stats.historyHasMore &&
              !stats.historyLoading) {
            // ignore: discarded_futures
            context.read<ListenStatsProvider>().loadMoreHistory();
          }
          return false;
        },
        child: ListView.builder(
          // 内容不满一屏时也能下拉（M3E 指示器依赖 overscroll）
          physics: const AlwaysScrollableScrollPhysics(),
          // 玻璃态写显式 padding 会关掉 ScrollView 对 MediaQuery 的自动补白，
          // 所以顶部内衬与底部系统净空都要显式补；非玻璃态保持 null 原样。
          padding: floats
              ? EdgeInsets.only(
                  // 状态栏 + 工具栏 + 切换条 + 2×遮罩 overhang；切换条高度取
                  // [GlassSegmentBar.height]，与 AppBar.bottom 的 preferredSize
                  // 同源。
                  top: glassTopContentInsetWithMask(
                    context,
                    bottomBarHeight: GlassSegmentBar.height,
                  ),
                  bottom: _glassBottomInset(context),
                )
              : null,
          // 玻璃态**不塞计数行**：条数已经挂在页签角标上（本地音乐同款口径），
          // 首项直接是记录，列表内容能滚到浮顶栏背后。非玻璃态仍由下面的
          // Column 保留「已加载 N 条 / 云端同步」那一行，逐像素不变。
          itemCount: entries.length + (stats.historyHasMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= entries.length) {
              return const Padding(
                key: ValueKey('history-load-more'),
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: M3ELoadingIndicator(),
                  ),
                ),
              );
            }
            return _buildCloudItem(context, entries, index);
          },
        ),
      ),
    );
    if (floats) return list;
    return Column(
      children: [
        _buildCloudHeader(entries.length, stats.historyHasMore),
        Expanded(child: list),
      ],
    );
  }

  Widget _buildCloudHeader(int count, bool hasMore) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Text(
            hasMore ? '已加载 $count 条' : '共 $count 条',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          const Spacer(),
          Text(
            '播放记录已云端同步',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: cs.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCloudItem(
    BuildContext context,
    List<KugouHistoryEntry> entries,
    int index,
  ) {
    final cs = Theme.of(context).colorScheme;
    final entry = entries[index];
    return InkWell(
      onTap: () {
        final songs = entries.map((e) => e.song).toList();
        context.read<PlayerProvider>().playOnlinePlaylist(songs, index);
      },
      child: Padding(
        // SongListItem 自带 10dp，补 6 凑成页面 16dp（原 8 是 18，比别处深 2）
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: AppSpacing.xs),
        child: Row(
          children: [
            Expanded(
              child: SongListItem(
                song: entry.song,
                onTap: () {
                  final songs = entries.map((e) => e.song).toList();
                  context
                      .read<PlayerProvider>()
                      .playOnlinePlaylist(songs, index);
                },
                onMoreTap: () {},
              ),
            ),
            if (entry.timestampSec > 0)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text(
                  _relativeTimeText(entry.timestampSec),
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCloudNotLoggedIn() => const AppEmptyState(
        icon: Icons.cloud_off_outlined,
        title: '登录后可查看云端听歌历史',
        subtitle: '播放记录将自动同步，其他设备也可查看',
      );

  Widget _buildCloudEmpty() => const AppEmptyState(
        icon: Icons.history,
        title: '云端暂无听歌记录',
        subtitle: '播放在线歌曲后会自动同步到云端',
      );

  // ---- 本地歌曲 Tab ----

  Widget _buildLocalBody(BuildContext context, List<Song> displaySongs) {
    final bool glass = glassAppBarFloats();
    // 毛玻璃顶栏与液态玻璃同一套浮顶栏列表布局。
    final bool floats = glass || frostAppBarFloats(context);
    if (_localLoading) {
      return const Center(child: M3ELoadingIndicator());
    }
    if (displaySongs.isEmpty) return _buildLocalEmpty();
    final Widget list = ListView.builder(
      // 玻璃态显式 padding 会关掉自动补白，顶部内衬与底部净空都要显式补。
      padding: floats
          ? EdgeInsets.only(
              // 同上方列表：内衬口径一致，切换条高度与 AppBar.bottom 同源。
              top: glassTopContentInsetWithMask(
                context,
                bottomBarHeight: GlassSegmentBar.height,
              ),
              bottom: _glassBottomInset(context),
            )
          : null,
      // 玻璃态**不塞计数行**：条数已挂在页签角标上（本地音乐同款口径）。
      // 非玻璃态原样保留 Column(计数行, Expanded(列表))，逐像素不变。
      itemCount: displaySongs.length,
      itemBuilder: (context, index) {
        final song = displaySongs[index];
        final playCount = _localPlayCounts[song.id] ?? 0;
        final cs = Theme.of(context).colorScheme;
        return Row(
          children: [
            Expanded(
              child: SongListItem(
                song: song,
                isSelectMode: _editMode,
                isSelected: _selectedIds.contains(song.id),
                onSelectToggle: () => _toggleSelect(song.id),
                onLongPress: _editMode
                    ? null
                    : () => _enterEditMode(song.id),
                onTap: () {
                  context.read<PlayerProvider>().playOnlinePlaylist(
                    displaySongs,
                    index);
                },
                onMoreTap: () {},
              ),
            ),
            // 本地播放次数（本地歌曲不参与云端排行，这里补齐次数信息）
            if (!_editMode && playCount > 0)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text(
                  '$playCount次',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ),
          ],
        );
      },
    );
    if (floats) return list;
    return Column(
      children: [
        _buildHeader(displaySongs),
        Expanded(child: list),
      ],
    );
  }

  Widget _buildLocalEmpty() => const AppEmptyState(
        icon: Icons.library_music_outlined,
        title: '暂无本地歌曲播放记录',
        subtitle: '在线歌曲的播放记录请查看「云端历史」',
      );

  Widget _buildErrorRetry({
    required String message,
    required VoidCallback onRetry,
  }) {
    return AppEmptyState(
      icon: Icons.error_outline,
      title: message,
      action: FilledButton.tonal(onPressed: onRetry, child: const Text('重试')),
    );
  }

  Widget _buildHeader(List<Song> displaySongs) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Text(
            '共 ${displaySongs.length} 首',
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
          const Spacer(),
          // 「播放全部」只在 **TV** 构建下留在行内：触屏/桌面顶栏右上角已有
          // [SplitPlayAllEntry]（见 build 的 actions），这里再放一颗就是同一页
          // 两个播放入口（本轮修掉的重复）。TV 顶栏那条被 `!kTvBuild` 门控掉，
          // 行内这颗是遥控下唯一的整表播放入口，故保留 —— 遥控焦点语义不变。
          if (kTvBuild && displaySongs.isNotEmpty)
            TextButton.icon(
              onPressed: () {
                context.read<PlayerProvider>().playOnlinePlaylist(
                  displaySongs,
                  0,
                );
              },
              icon: const Icon(Icons.play_arrow),
              label: const Text('播放全部'),
            ),
        ],
      ),
    );
  }
}

/// 相对时间展示（云端历史条目）：刚刚 / N 分钟前 / N 小时前 / 昨天 / 日期。
String _relativeTimeText(int timestampSec) {
  final dt = DateTime.fromMillisecondsSinceEpoch(timestampSec * 1000);
  final now = DateTime.now();
  final diff = now.difference(dt);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes}分钟前';
  if (diff.inHours < 24 && dt.day == now.day) return '${diff.inHours}小时前';
  final yesterday = now.subtract(const Duration(days: 1));
  if (dt.year == yesterday.year &&
      dt.month == yesterday.month &&
      dt.day == yesterday.day) {
    return '昨天';
  }
  if (dt.year == now.year) return '${dt.month}月${dt.day}日';
  return '${dt.year}年${dt.month}月${dt.day}日';
}
