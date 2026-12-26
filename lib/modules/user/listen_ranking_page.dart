import '../../core/layout/page_layout.dart';
import '../../core/layout/adaptive_navigator.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import '../../widgets/md3_pull_to_refresh.dart';
import 'package:provider/provider.dart';

import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/listen_stats_provider.dart';
import '../../providers/player_provider.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/song_list_item.dart';
import '../player/secondary_mini_player.dart';
import 'listen_stats_page.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_segment_bar.dart';
import '../../widgets/scroll_aware_app_bar.dart';

/// 听歌排行页面（云端实现）。
///
/// 数据来源：**云端播放历史 `/user/history` 聚合派生**（见 [ListenStatsProvider]）
/// —— 最近一周 = 历史中 7 天窗口内曲目按累计次数排序；全部累计 = 全部历史
/// 曲目按累计次数排序。[type] 与既有 UI 的「最近一周 / 全部累计」切换一一对应。
///
/// 不再使用 listenservice 榜单（`/user/listen`）：2026-10-11 实机核对确认其
/// 不消费 `/playhistory/upload` 上传（周榜恒空、快照停在 2024 年），
/// 而播放历史为同一写入路径、天然含官方 App 的跨设备收听记录。
class ListenRankingPage extends StatefulWidget {
  const ListenRankingPage({super.key});

  @override
  State<ListenRankingPage> createState() => _ListenRankingPageState();
}

class _ListenRankingPageState extends State<ListenRankingPage> {
  int _currentType = 0; // 0=最近一周, 1=全部累计

  @override
  void initState() {
    super.initState();
    // postFrame 延迟（同 PlayHistoryPage）：避免 loadRanking 首个
    // notifyListeners 落在首帧 build 期间。
    // force：进页强制刷新（排行由历史聚合派生，provider 缓存不 force 会看到旧数据）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // ignore: discarded_futures
      context.read<ListenStatsProvider>().loadRanking(_currentType, force: true);
    });
  }

  void _switchType(int type) {
    if (_currentType == type) return;
    setState(() => _currentType = type);
    // ignore: discarded_futures
    context.read<ListenStatsProvider>().loadRanking(type);
  }

  @override
  Widget build(BuildContext context) {
    // 液态玻璃开关翻转（含冷启动从持久化载入）时本页必须自己重建：
    // GlassLayer 只换宿主 Scope，缓存的页面子树不会重跑 build，否则
    // extendBodyBehindAppBar / 栏体透明度 / 顶部内衬会一直停在旧值
    // （charts_page.dart 的同一条教训）。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bool glass = glassAppBarFloats();

    return Scaffold(
      // 玻璃态 body 延伸到顶栏之下：这是「顶栏背后有内容可被采样」的前提。
      extendBodyBehindAppBar: glass || frostAppBarFloats(context),
      // 五件套统一走 [glassAppBar]。本页顶栏有切换条（bottom），遮罩只能
      // 盖到「状态栏 + 工具栏」：给 null 会把切换条一起糊住，它就不透内容了。
      appBar: glassAppBar(
        context,
        leading: glassBackLeading(context),
        maskHeight: glassAppBarMaskHeight(context),
        title: const Text('听歌排行'),
        actions: [
          AppIconButton(
            icon: const Icon(Icons.insights_outlined),
            tooltip: '听歌统计',
            onPressed: () {
              AdaptiveNav.openDetail(context, (_) => const ListenStatsPage());
            },
          ),
          // 播放全部上提到右上角（与发现页二级页同款）：原先它住在列表上方
          // 那一行里，玻璃态下那行正好落在浮顶栏矩形内，内容永远滚不到栏后。
          if (!kTvBuild)
            Selector<ListenStatsProvider, int>(
              selector: (_, stats) => stats.rankingSongs(_currentType).length,
              builder: (context, count, _) {
                if (count == 0) return const SizedBox.shrink();
                return AppIconButton(
                  icon: const Icon(Icons.play_arrow),
                  tooltip: '播放全部',
                  onPressed: () {
                    final list = context
                        .read<ListenStatsProvider>()
                        .rankingSongs(_currentType)
                        .map((r) => r.song)
                        .toList();
                    context.read<PlayerProvider>().playOnlinePlaylist(list, 0);
                  },
                );
              },
            ),
        ],
        bottom: GlassSegmentBar(
          labels: const ['最近一周', '全部累计'],
          selectedIndex: _currentType,
          onSelect: _switchType,
          // 计数走页签角标（与本地音乐的曲目/专辑/文件夹角标同款），不再用
          // 列表首行的「共 N 首」占位：那行会把内容压出浮顶栏。
          badges: _segmentBadges(context),
          materialBuilder: () => M3EToggleButtonGroup(
            actions: const [
              M3EToggleButtonGroupAction(label: Text('最近一周')),
              M3EToggleButtonGroupAction(label: Text('全部累计')),
            ],
            selectedIndex: _currentType,
            onSelectedIndexChanged: (index) {
              if (index != null) _switchType(index);
            },
          ),
        ),
      ),
      body: ContentWidth(
        // Builder 只为拿到宿主注入后的 MediaQuery（`padding.bottom` 含悬浮
        // 播放器预留）；玻璃态列表写了显式 padding，自动补白被关掉。
        child: SecondaryMiniPlayerHost(
          child: Builder(builder: (context) => _buildBody(context, cs)),
        ),
      ),
    );
  }

  /// 两个页签的计数角标（玻璃态画在 Dock 图标右下角）。
  ///
  /// 口径与本地音乐页签一致：直接给当前榜单的条数，不截断、不补 `+`。
  /// 计数为 0 时不画——`0` 挂在图标上只是噪声（未登录 / 该窗口无记录）。
  /// 用 `watch` 建依赖：排行是异步聚合来的，不订阅就不会重算角标。
  Map<int, String> _segmentBadges(BuildContext context) {
    final stats = context.watch<ListenStatsProvider>();
    final int week = stats.rankingSongs(0).length;
    final int all = stats.rankingSongs(1).length;
    return <int, String>{
      if (week > 0) 0: '$week',
      if (all > 0) 1: '$all',
    };
  }

  Widget _buildBody(BuildContext context, ColorScheme cs) {
    final bool glass = glassAppBarFloats();
    // 毛玻璃顶栏（与液态玻璃互斥）：沿用同一套浮顶栏布局（显式顶部内衬 +
    // 首项直接进列表、不塞计数行），只是栏体背景换成模糊。
    final bool floats = glass || frostAppBarFloats(context);
    final loggedIn = context.watch<KugouProvider>().isLoggedIn;
    final stats = context.watch<ListenStatsProvider>();
    if (!loggedIn) return _buildNotLoggedIn(cs);
    if (!stats.isRankingLoaded(_currentType) &&
        stats.isLoadingRanking(_currentType)) {
      return const Center(child: M3ELoadingIndicator());
    }
    if (stats.rankingError(_currentType) != null &&
        stats.rankingSongs(_currentType).isEmpty) {
      return _buildErrorRetry(
        cs,
        () => stats.loadRanking(_currentType, force: true),
      );
    }
    final songs = stats.rankingSongs(_currentType);
    if (songs.isEmpty) return _buildEmpty(cs);
    final Widget list = Md3PullToRefresh(
      onRefresh: () => stats.loadRanking(_currentType, force: true),
      child: ListView.builder(
        // 内容不满一屏时也能下拉（M3E 指示器依赖 overscroll）
        physics: const AlwaysScrollableScrollPhysics(),
        // 玻璃态写显式 padding 会关掉 ScrollView 对 MediaQuery 的自动补白，
        // 所以顶部内衬与底部系统净空都要显式补；非玻璃态保持 null 原样。
        padding: floats
            ? EdgeInsets.only(
                // 状态栏 + 工具栏 + 切换条 + 2×遮罩 overhang。切换条高度取
                // [GlassSegmentBar.height]（玻璃 70 / 非玻璃 48），与
                // `AppBar.bottom` 的 preferredSize 同源。
                top: glassTopContentInsetWithMask(
                  context,
                  bottomBarHeight: GlassSegmentBar.height,
                ),
                bottom: MediaQuery.paddingOf(context).bottom,
              )
            : null,
        // 玻璃态**不塞计数行**：条数已挂在页签角标上（本地音乐同款口径），
        // 首项直接是榜单，列表内容能滚到浮顶栏背后。非玻璃态仍由下面的
        // Column 保留「共 N 首」那一行，逐像素不变。
        itemCount: songs.length,
        itemBuilder: (context, index) {
          return _buildRankingItem(context, songs, index, cs);
        },
      ),
    );
    if (floats) return list;
    return Column(
      children: [
        _buildHeader(cs, songs),
        Expanded(child: list),
      ],
    );
  }

  Widget _buildHeader(ColorScheme cs, List<KugouRankedSong> songs) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Text(
            '共 ${songs.length} 首',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          const Spacer(),
          // 手机/桌面玻璃态下「播放全部」已上提到顶栏右上角，行内不再重复；
          // 非玻璃态与 TV 构建保持行内原样（TV 的遥控焦点语义不变）。
          if (songs.isNotEmpty && (kTvBuild || !appBarFloats(context)))
            TextButton.icon(
              onPressed: () {
                final list = songs.map((r) => r.song).toList();
                context.read<PlayerProvider>().playOnlinePlaylist(list, 0);
              },
              icon: const Icon(Icons.play_arrow),
              label: const Text('播放全部'),
            ),
        ],
      ),
    );
  }

  Widget _buildRankingItem(
    BuildContext context,
    List<KugouRankedSong> songs,
    int index,
    ColorScheme cs,
  ) {
    final ranked = songs[index];
    final song = ranked.song;
    final rank = index + 1;

    // 前三名使用特殊颜色
    Color? rankColor;
    if (rank == 1) rankColor = Colors.amber;
    if (rank == 2) rankColor = Colors.grey[400];
    if (rank == 3) rankColor = Colors.brown[300];

    return InkWell(
      onTap: () {
        final list = songs.map((r) => r.song).toList();
        context.read<PlayerProvider>().playOnlinePlaylist(list, index);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          children: [
            // 排名
            SizedBox(
              width: 40,
              child: Text(
                '$rank',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: rank <= 3 ? 18 : 14,
                  fontWeight: rank <= 3 ? FontWeight.bold : FontWeight.normal,
                  color: rankColor ?? cs.onSurfaceVariant,
                ),
              ),
            ),
            // 歌曲信息
            Expanded(
              child: SongListItem(
                song: song,
                onTap: () {
                  final list = songs.map((r) => r.song).toList();
                  context.read<PlayerProvider>().playOnlinePlaylist(list, index);
                },
                onMoreTap: () {},
              ),
            ),
            // 云端播放次数（响应未提供时不显示）
            if (ranked.playCount != null)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text(
                  '${ranked.playCount}次',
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

  Widget _buildNotLoggedIn(ColorScheme cs) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.cloud_off_outlined,
            size: 64,
            color: cs.onSurfaceVariant.withValues(alpha: 0.4),
          ),
          const SizedBox(height: 12),
          Text(
            '登录后可查看云端听歌排行',
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorRetry(ColorScheme cs, VoidCallback onRetry) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.error_outline,
            size: 64,
            color: cs.onSurfaceVariant.withValues(alpha: 0.4),
          ),
          const SizedBox(height: 12),
          Text(
            '排行加载失败',
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.tonal(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }

  Widget _buildEmpty(ColorScheme cs) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.bar_chart,
            size: 64,
            color: cs.onSurfaceVariant.withValues(alpha: 0.4),
          ),
          const SizedBox(height: 12),
          Text(
            _currentType == 0 ? '最近一周暂无听歌记录' : '暂无听歌记录',
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '播放在线歌曲后会自动同步到云端',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }
}
