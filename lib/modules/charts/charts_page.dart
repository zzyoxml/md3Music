import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/layout/adaptive_navigator.dart';
import '../../core/remote/tv_card_focus.dart';
import '../../core/remote/tv_scroll_region.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import '../../widgets/app_empty_state.dart';
import 'package:provider/provider.dart';

import '../../widgets/glass/glass_controls.dart';
import 'package:m3e_core/m3e_core.dart';
import '../../widgets/md3_pull_to_refresh.dart';

import '../../core/theme/app_dimens.dart';
import '../../data/models/song.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/player_provider.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/pinchable_grid_view.dart';
import '../../widgets/m3e_split_sheet.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import '../../widgets/song_list_item.dart';
import '../player/secondary_mini_player.dart';

class ChartsPage extends StatefulWidget {
  const ChartsPage({super.key});

  @override
  State<ChartsPage> createState() => _ChartsPageState();
}

class _ChartsPageState extends State<ChartsPage> {
  /// 顶栏渐变 ScrollController：与 ScrollAwareAppBar 共享
  final ScrollController _scrollController = ScrollController();

  /// 布局模式：true=列表（一行一个），false=卡片网格（默认）
  bool _isListMode = false;
  bool _isLoading = true;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await context.read<KugouProvider>().getRankList();
      if (mounted) setState(() => _isLoading = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    // 液态玻璃开关在设置页/冷启动载入时翻转，本页必须自己订阅重建：
    // MaterialApp.builder 的 GlassLayer 只换宿主 Scope，缓存的 child 子树
    // 不会重建。不订阅时 extendBodyBehindAppBar / 顶部内衬会一直停在
    // 载入前的 false/0，首屏内容被浮顶栏压住（搜索页正是靠订阅才生效）。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      extendBodyBehindAppBar: !kTvBuild && appBarFloats(context),
      appBar: kTvBuild ? null : ScrollAwareAppBar(
        title: '排行榜',
        // 有壁纸时顶栏完全透明（与发现页一致），无壁纸时恒不透明 surface
        opaque: true,
        scrollController: _scrollController,
        actions: [
          AppIconButton(
            icon: Icon(
              _isListMode ? Icons.grid_view_rounded : Icons.view_list_rounded,
            ),
            tooltip: _isListMode ? '切换为网格布局' : '切换为列表布局',
            onPressed: () => setState(() => _isListMode = !_isListMode),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: M3ELoadingIndicator())
          : _isListMode
          ? _buildRankList(context, cs)
          : _buildRankGrid(context, cs),
    );
  }

  Widget _buildRankList(BuildContext context, ColorScheme cs) {
    final tt = Theme.of(context).textTheme;
    return Selector<KugouProvider, KugouRankList?>(
      selector: (_, kugou) => kugou.rankList,
      builder: (context, ranks, _) {
        if (ranks == null || ranks.ranks.isEmpty) {
          return AppEmptyState(
            icon: Icons.trending_up,
            title: '暂无排行榜数据',
            action: FilledButton.tonal(
              onPressed: () => context.read<KugouProvider>().getRankList(
                forceRefresh: true,
              ),
              child: const Text('重试'),
            ),
          );
        }
        return Md3PullToRefresh(
          onRefresh: () =>
              context.read<KugouProvider>().getRankList(forceRefresh: true),
          child: TvScrollRegion(
            memoryKey: 'tv/charts-board',
            horizontalEdge: DpadEdgeBehavior.leave,
            child: ListView.builder(
            controller: _scrollController,
            // 液态玻璃：显式 padding 关掉了自动补白，这里补顶栏与底栏让位。
            // 顶部留白与发现页二级页同口径：顶栏高 + 2×遮罩 overhang，
            // 首行从遮罩完全透明处开始，不被半透明渐隐区压暗。
            padding: EdgeInsets.fromLTRB(
              AppSpacing.lg,
              kTvBuild ? AppSpacing.lg : glassTopContentInsetWithMask(context),
              AppSpacing.lg,
              glassBottomContentInset(context, min: AppSpacing.lg),
            ),
            itemCount: ranks.ranks.length,
            itemBuilder: (context, i) {
              final rank = ranks.ranks[i];
              // tv: 榜单行的动作抽成一份，InkWell 与遥控停点共用同一个入口，
              // 避免两处各写一遍后语义漂移。
              void openRank() => AdaptiveNav.openDetail(
                context,
                (_) => _RankSongPage(
                    rankId: rank.id,
                    rankName: rank.name),
              );
              final row = Container(
                margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                decoration: BoxDecoration(
                  borderRadius: AppRadius.lgAll,
                  color: cs.surfaceContainerLow,
                ),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: AppRadius.lgAll,
                    onTap: openRank,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.md,
                      ),
                      child: Row(
                        children: [
                          // 排名徽章
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: i < 3
                                  ? cs.primary.withValues(alpha: 0.12)
                                  : cs.surfaceContainerHighest,
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              '${i + 1}',
                              style: tt.labelMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: i < 3
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const Gap(AppSpacing.md),
                          // 封面
                          ClipRRect(
                            borderRadius: AppRadius.mdAll,
                            child: SizedBox(
                              width: 52,
                              height: 52,
                              child: rank.coverUrl != null
                                  ? CachedNetworkImage(
                                      imageUrl: rank.coverUrl!,
                                      memCacheWidth: 156,
                                      memCacheHeight: 156,
                                      fit: BoxFit.cover,
                                    )
                                  : Container(
                                      color: cs.surfaceContainerHighest,
                                      child: Icon(
                                        Icons.album,
                                        color: cs.onSurfaceVariant,
                                        size: 24,
                                      ),
                                    ),
                            ),
                          ),
                          const Gap(AppSpacing.md),
                          // 标题
                          Expanded(
                            child: Text(
                              rank.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tt.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Icon(
                            Icons.chevron_right,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                            size: 22,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
              // tv: 行单停点（OK = 进入榜单页）。裸 InkWell 行遥控无反馈（2026-10-08）。
              return TvCardFocus(
                onSelect: openRank,
                debugLabel: 'charts-board-row',
                child: row,
              );
            },
          ),
          ),
        );
      },
    );
  }

  /// 网格布局：一行两个榜单，类似搜索专辑的卡片样式
  Widget _buildRankGrid(BuildContext context, ColorScheme cs) {
    return Selector<KugouProvider, KugouRankList?>(
      selector: (_, kugou) => kugou.rankList,
      builder: (context, ranks, _) {
        if (ranks == null || ranks.ranks.isEmpty) {
          return AppEmptyState(
            icon: Icons.trending_up,
            title: '暂无排行榜数据',
            action: FilledButton.tonal(
              onPressed: () => context.read<KugouProvider>().getRankList(
                forceRefresh: true,
              ),
              child: const Text('重试'),
            ),
          );
        }
        return Md3PullToRefresh(
          onRefresh: () =>
              context.read<KugouProvider>().getRankList(forceRefresh: true),
          // 使用 PinchableGridView 替代固定2列 GridView：
          // Pad 模式下双指捏合可动态调整列数，非 Pad 模式按局部可用宽度自动调整列数
          child: TvScrollRegion(
            memoryKey: 'tv/charts-grid-1',
            horizontalEdge: DpadEdgeBehavior.leave,
            child: PinchableGridView(
            controller: _scrollController,
            // 液态玻璃：显式 padding 关掉了自动补白，这里补顶栏与底栏让位。
            // 顶部留白与发现页二级页同口径：顶栏高 + 2×遮罩 overhang。
            padding: EdgeInsets.only(
              left: AppSpacing.md,
              top: kTvBuild ? AppSpacing.lg : glassTopContentInsetWithMask(context),
              right: AppSpacing.md,
              bottom: glassBottomContentInset(context, min: AppSpacing.sm),
            ),
            spacing: 12.0,
            childAspectRatio: 0.78,
            itemCount: ranks.ranks.length,
            itemBuilder: (context, i) {
              final rank = ranks.ranks[i];
              return _RankGridCard(
                name: rank.name,
                coverUrl: rank.coverUrl,
                songCount: rank.songCount,
                onTap: () => AdaptiveNav.openDetail(context,
                  (_) =>
                        _RankSongPage(rankId: rank.id, rankName: rank.name),
                ),
              );
            },
          ),
          ),
        );
      },
    );
  }
}

/// 网格布局下的排行榜卡片：封面 + 标题 + 歌曲数
class _RankGridCard extends StatelessWidget {
  final String name;
  final String? coverUrl;
  final int songCount;
  final VoidCallback? onTap;

  const _RankGridCard({
    required this.name,
    this.coverUrl,
    this.songCount = 0,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    final card = ClipRRect(
      borderRadius: AppRadius.mdAll,
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: colorScheme.surfaceContainerLow,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: coverUrl != null
                    ? CachedNetworkImage(
                        imageUrl: coverUrl!,
                        memCacheWidth: 540,
                        memCacheHeight: 540,
                        fit: BoxFit.cover,
                        width: double.infinity,
                        placeholder: (_, _) => _buildPlaceholder(colorScheme),
                        errorWidget: (_, _, _) =>
                            _buildPlaceholder(colorScheme),
                      )
                    : _buildPlaceholder(colorScheme),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.sm, AppSpacing.md, AppSpacing.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colorScheme.onSurface,
                      ),
                    ),
                    if (songCount > 0) ...[
                      const Gap(AppSpacing.xxs),
                      Text(
                        '$songCount 首',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    // tv: 网格卡片单停点（OK = 原 onTap）。
    return TvCardFocus(
      onSelect: onTap,
      debugLabel: 'charts-rank-card',
      child: card,
    );
  }

  Widget _buildPlaceholder(ColorScheme colorScheme) {
    return Container(
      color: colorScheme.surfaceContainerHighest,
      child: Center(
        child: Icon(
          Icons.trending_up,
          color: colorScheme.onSurfaceVariant,
          size: 32,
        ),
      ),
    );
  }
}

class _RankSongPage extends StatefulWidget {
  final String rankId;
  final String rankName;
  const _RankSongPage({required this.rankId, required this.rankName});
  @override
  State<_RankSongPage> createState() => _RankSongPageState();
}

class _RankSongPageState extends State<_RankSongPage> {
  /// 顶栏渐变 ScrollController：与 ScrollAwareAppBar 共享。
  final ScrollController _scrollController = ScrollController();

  bool _isLoading = true;

  /// 玻璃态列表顶部内衬：顶栏总高 + 2×遮罩 overhang，且不小于 [AppSpacing.lg]。
  ///
  /// **必须取 State 的 context（Scaffold 之上）**，不能改用 body 子树里的
  /// context：Scaffold 给 body 注入的是 `removeTopPadding: appBar != null` 的
  /// MediaQuery，在那里读 `viewPadding.top` 会拿到 0，少一整个状态栏
  /// （实测 56 而非 80，首行被压进渐隐区）。因此本方法**不收 context 参数**。
  double get _listTopInset {
    if (kTvBuild) return AppSpacing.lg;
    final double inset = glassTopContentInsetWithMask(context);
    return inset > AppSpacing.lg ? inset : AppSpacing.lg;
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await context.read<KugouProvider>().getRankSongs(rankId: widget.rankId);
      if (mounted) setState(() => _isLoading = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    // 液态玻璃开关翻转时本页必须自己重建：GlassLayer 只换宿主 Scope，缓存的
    // 子页不会重跑 build，不订阅时 extendBodyBehindAppBar / 顶部内衬会一直停在
    // 载入前的值，首屏内容被浮顶栏压住（根页 charts_page 是同一条教训）。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    return Scaffold(
      // 玻璃态 body 顶到栏下：栏体透明 + 遮罩才有内容可透出。非玻璃态为 false，
      // body 仍从栏底开始，逐像素与改动前一致。
      extendBodyBehindAppBar: appBarFloats(context),
      // 榜单页是二级页（从根页 push 进来）：玻璃态顶栏带正圆玻璃返回键 +
      // alpha 渐变遮罩，与发现页二级页同款；`leading` 由 ScrollAwareAppBar
      // 内部走 glassBackLeading，非玻璃态回落 Material 自动 leading。
      appBar: ScrollAwareAppBar(
        title: widget.rankName,
        // 标题居中：二级页判定（centerPageTitle 对非 tab 页恒居中），
        // 与原裸 AppBar 的默认居中一致。
        scrollController: _scrollController,
        // 播放全部 / 随机播放：本页原先**没有任何整表播放入口**，只能逐行点。
        // 主段单击即播放全部（零额外点击），随机播放收在尾段菜单。
        actions: [
          Selector<KugouProvider, List<KugouSongDetail>>(
            selector: (_, kugou) => kugou.rankSongs,
            builder: (context, songs, _) {
              if (songs.isEmpty) return const SizedBox.shrink();
              final list = songs.map((e) => e.toSong()).toList();
              return SplitPlayAllEntry(
                onPlayAll: () => context
                    .read<PlayerProvider>()
                    .playOnlinePlaylist(list, 0),
                actions: [
                  SplitEntryAction(
                    value: 'shuffle',
                    icon: Icons.shuffle,
                    label: '随机播放',
                    onTap: () {
                      final shuffled = List<Song>.from(list)..shuffle();
                      context
                          .read<PlayerProvider>()
                          .playOnlinePlaylist(shuffled, 0);
                    },
                  ),
                ],
              );
            },
          ),
        ],
      ),
      body: SecondaryMiniPlayerHost(
        child: _isLoading
          ? const Center(child: M3ELoadingIndicator())
          : Selector<KugouProvider, List<KugouSongDetail>>(
              selector: (_, kugou) => kugou.rankSongs,
              builder: (context, songs, _) {
                if (songs.isEmpty) {
                  return AppEmptyState(
                    icon: Icons.music_off,
                    title: '暂无数据',
                    action: FilledButton.tonal(
                      onPressed: () async {
                        setState(() => _isLoading = true);
                        await context.read<KugouProvider>().getRankSongs(
                          rankId: widget.rankId,
                          forceRefresh: true,
                        );
                        if (mounted) setState(() => _isLoading = false);
                      },
                      child: const Text('重试'),
                    ),
                  );
                }
                return TvScrollRegion(
                  memoryKey: 'tv/charts-rank-songs',
                  horizontalEdge: DpadEdgeBehavior.leave,
                  child: ListView.builder(
                    controller: _scrollController,
                    // 左右补 6：SongListItem 自带 10dp 内衬，6+10=16 才是页面边距；
                    // 原来给 16 会变成 26（双重缩进），与其它列表页不一致。
                    //
                    // 顶部：玻璃态叠加「顶栏高 + 2×遮罩 overhang」，首行从遮罩
                    // 完全透明处开始、不被半透明渐隐区压暗（与排行榜根页、发现页
                    // 二级页同口径）；玻璃关闭时该 helper 返回 0，顶部仍是原来的
                    // AppSpacing.lg，逐像素不变。
                    //
                    // 底部**保持原样**：显式 padding 会关掉 ScrollView 对
                    // MediaQuery 的自动补白，故系统手势条高度仍要显式相加；
                    // 玻璃态的悬浮胶囊预留也由宿主注入在 padding.bottom 里，
                    // 这里读到的就是含预留后的值，不能再叠一次。
                    padding: EdgeInsets.fromLTRB(
                      6,
                      // 玻璃态用完整内衬（顶栏总高 + 2×遮罩 overhang）替换原来的
                      // 16dp：两者相加会让首行落到栏底外多出一段无用留白。
                      _listTopInset,
                      6,
                      AppSpacing.lg + MediaQuery.paddingOf(context).bottom,
                    ),
                    itemCount: songs.length,
                    itemBuilder: (context, i) {
                      final song = songs[i].toSong();
                      return SongListItem(
                        song: song,
                        onTap: () =>
                            context.read<PlayerProvider>().playOnlinePlaylist(
                              songs.map((e) => e.toSong()).toList(),
                              i,
                            ),
                        onMoreTap: () {},
                      );
                    },
                ),
                );
              },
            ),
      ),
    );
  }
}
