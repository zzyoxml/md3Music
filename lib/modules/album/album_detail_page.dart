import '../../core/layout/adaptive_navigator.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import '../../widgets/app_empty_state.dart';
import 'package:provider/provider.dart';
import 'package:m3e_core/m3e_core.dart';

import '../../core/glass/glass_mode.dart';
import '../../core/build_flags.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_text_context_menu.dart';
import '../../core/utils/app_toast.dart';
import '../../core/utils/entry_transition_gate.dart';
import '../../data/models/album.dart';
import '../../data/models/song.dart';
import '../../data/repositories/collected_playlist_store.dart';
import '../../providers/player_provider.dart';
import '../../providers/playlist_collection_notifier.dart';
import '../../providers/theme_provider.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/keyboard_expand_sheet.dart';
import '../../widgets/m3e_sort_sheet.dart';
import '../../widgets/playlist_comments_view.dart';
import '../../widgets/playlist_cover_hero.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import '../../widgets/song_list_item.dart';
import '../../widgets/tv_detail_hero_rail.dart';
import '../player/secondary_mini_player.dart';

class AlbumDetailPage extends StatefulWidget {
  final Album album;

  const AlbumDetailPage({super.key, required this.album});

  @override
  State<AlbumDetailPage> createState() => _AlbumDetailPageState();
}

enum _SortBy { time, title, duration }

class _AlbumDetailPageState extends State<AlbumDetailPage> {
  bool _isLoading = true;
  List<Song> _songs = [];
  String? _error;
  KugouAlbumDetail? _albumDetail;

  /// 页头真实封面是否已拿到加载完成的图片。喂给 `PlaylistCoverHero.destReady`：
  /// 进场飞行落位要等它变 true 才撤走，否则交接瞬间露出的是页头的兜底占位。
  final ValueNotifier<bool> _headerCoverReady = ValueNotifier<bool>(false);

  /// 进场转场动画（在任何 await 之前捕获，见 [_startLoadingAfterEntry]）。
  Animation<double>? _entryAnim;

  // 排序
  _SortBy _sortBy = _SortBy.time;
  bool _sortAscending = true;

  // 专辑内搜索
  bool _isSearching = false;
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  // 定位正在播放歌曲
  String? _highlightSongId;

  // 专辑介绍展开/折叠
  bool _isDescriptionExpanded = false;

  /// TV 进页首焦落在左栏「播放全部」，不让返回钮抢首焦。
  final FocusNode _tvPlayAllFocusNode =
      FocusNode(debugLabel: 'album-play-all');
  bool _tvInitialFocusPending = kTvBuild;

  // 收藏状态
  bool _isCollected = false;
  String? _collectedListId;

  // 滚动监听
  final ScrollController _scrollController = ScrollController();
  double _scrollOffset = 0;
  double _lastReportedOffset = 0;

  // 缓存的过滤/排序结果
  List<Song>? _cachedDisplaySongs;
  String? _lastSearchQuery;
  _SortBy? _lastSortBy;
  bool? _lastSortAscending;

  List<Song> get _displaySongs {
    if (_cachedDisplaySongs != null &&
        _lastSearchQuery == _searchQuery &&
        _lastSortBy == _sortBy &&
        _lastSortAscending == _sortAscending) {
      return _cachedDisplaySongs!;
    }
    _rebuildDisplaySongs();
    return _cachedDisplaySongs!;
  }

  void _rebuildDisplaySongs() {
    List<Song> list;
    if (_searchQuery.isEmpty) {
      list = List.of(_songs);
    } else {
      final q = _searchQuery.toLowerCase();
      list = _songs.where((s) {
        return s.title.toLowerCase().contains(q) ||
            s.artist.toLowerCase().contains(q) ||
            (s.album?.toLowerCase().contains(q) ?? false);
      }).toList();
    }
    // 预建 id→下标 map：「时间」排序用原列表位置做键，
    // 避免 indexOf 在比较器里 O(N²) 扫描（与 playlist_song_sort 同一做法）。
    final rank = <String, int>{
      for (var i = 0; i < _songs.length; i++) _songs[i].id: i,
    };
    int indexRank(Song song) => rank[song.id] ?? _songs.length;
    list.sort((a, b) {
      int cmp;
      switch (_sortBy) {
        case _SortBy.time:
          cmp = indexRank(a).compareTo(indexRank(b));
          break;
        case _SortBy.title:
          cmp = a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
          break;
        case _SortBy.duration:
          cmp = a.duration.compareTo(b.duration);
          break;
      }
      return _sortAscending ? cmp : -cmp;
    });
    _cachedDisplaySongs = list;
    _lastSearchQuery = _searchQuery;
    _lastSortBy = _sortBy;
    _lastSortAscending = _sortAscending;
  }

  void _invalidateDisplaySongs() {
    _cachedDisplaySongs = null;
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // 转场动画对象必须在任何 await 之前抓好：让路逻辑之后不再碰 context。
      _entryAnim = ModalRoute.of(context)?.animation;
      _checkCollected();
      await _startLoadingAfterEntry();
    });
  }

  /// 进场转场收敛后才开始拉专辑详情/歌曲。
  ///
  /// `_fetchAlbum` 是两次 HTTP + 逐首 `toSong()` 映射，全跑在 UI 线程；落在转场
  /// 那几十帧里会把封面连贯过渡顶停（与 playlist_page 同一教训，见
  /// `lib/core/utils/entry_transition_gate.dart`）。页头现在首帧即渲染，所以动画
  /// 期间页面并不空。超时兜底由 `waitUntilEntrySettled` 保证，不会不加载。
  /// 转场后还要让过底栏收起动画（同 playlist_page，见 `waitUntilBottomChromeSettled`）。
  Future<void> _startLoadingAfterEntry() async {
    final waited = await waitUntilEntrySettled(_entryAnim);
    if (!mounted) return;
    // completed 回调跑在帧的动画阶段，再让出一帧，首屏列表构建才不挤进转场末帧。
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    if (waited > 0) {
      // ignore: avoid_print
      print('[FlashTrace] AlbumDetailPage 让路转场 ${waited}ms '
          'id=${widget.album.id}');
    }
    await waitUntilBottomChromeSettled(context);
    if (!mounted) return;
    await _fetchAlbum();
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _tvPlayAllFocusNode.dispose();
    _headerCoverReady.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!mounted) return;
    final offset = _scrollController.offset;
    if ((offset - _lastReportedOffset).abs() > 1.0) {
      _lastReportedOffset = offset;
      _scrollOffset = offset;
      setState(() {});
    }
  }

  void _toggleSearch() {
    setState(() {
      _isSearching = !_isSearching;
      if (!_isSearching) {
        _searchQuery = '';
        _searchController.clear();
        _invalidateDisplaySongs();
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _searchFocusNode.requestFocus();
        });
      }
    });
  }

  void _scrollToPlayingSong() {
    final player = context.read<PlayerProvider>();
    final currentSong = player.currentSong;
    if (currentSong == null) return;

    final displayList = _displaySongs;
    final index = displayList.indexWhere((s) => s.id == currentSong.id);
    if (index == -1) return;

    setState(() => _highlightSongId = currentSong.id);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightSongId = null);
    });

    const itemHeight = 72.0;
    final targetOffset = index * itemHeight;
    _scrollController.animateTo(
      targetOffset.clamp(0.0, _scrollController.position.maxScrollExtent),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  Future<void> _fetchAlbum() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final api = KugouApiClient();
      final detailFuture = api.getAlbumDetail(widget.album.id);
      final songsFuture = api.getAlbumSongsAll(widget.album.id);

      final results = await Future.wait([detailFuture, songsFuture]);

      final detail = results[0] as KugouAlbumDetail?;
      final songsResult = results[1] as KugouAlbumSongs?;

      setState(() {
        _albumDetail = detail;
        _songs = songsResult?.songs.map((e) => e.toSong()).toList() ?? [];
        _invalidateDisplaySongs();
      });
    } catch (e) {
      setState(() {
        _error = e.toString();
      });
    }
    setState(() {
      _isLoading = false;
    });
    _scheduleTvInitialFocusIfPending();
  }

  void _scheduleTvInitialFocusIfPending() {
    if (!kTvBuild || !_tvInitialFocusPending) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_tvInitialFocusPending) return;
      if (_isLoading || _error != null) return;
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
      if (_tvPlayAllFocusNode.context == null) return;
      _tvInitialFocusPending = false;
      _tvPlayAllFocusNode.requestFocus();
    });
  }

  void _playAll() {
    final songs = _displaySongs;
    if (songs.isNotEmpty) {
      context.read<PlayerProvider>().playOnlinePlaylist(songs, 0);
    }
  }

  void _playShuffle() {
    final songs = _displaySongs;
    if (songs.isNotEmpty) {
      final shuffled = List<Song>.from(songs)..shuffle();
      context.read<PlayerProvider>().playOnlinePlaylist(shuffled, 0);
    }
  }

  // ==================== 收藏 ====================

  Future<void> _checkCollected() async {
    final api = KugouApiClient();
    if (!api.isLoggedIn) return;

    final cached = await CollectedPlaylistStore.getListId(widget.album.id);
    if (cached != null) {
      if (mounted) {
        setState(() {
          _isCollected = true;
          _collectedListId = cached;
        });
      }
      return;
    }

    final listid = await _findCollectedListId(api);
    if (listid != null && mounted) {
      await CollectedPlaylistStore.setListId(widget.album.id, listid);
      setState(() {
        _isCollected = true;
        _collectedListId = listid;
      });
    }
  }

  Future<String?> _findCollectedListId(KugouApiClient api) async {
    try {
      final result = await api.getUserPlaylist(pagesize: 50);
      if (result == null) return null;
      final data = result['data'];
      List<dynamic>? list;
      if (data is List) {
        list = data;
      } else if (data is Map<String, dynamic>) {
        list = data['info'] as List<dynamic>?;
        list ??= data['list'] as List<dynamic>?;
      }
      if (list == null) return null;
      for (final item in list) {
        if (item is Map<String, dynamic>) {
          final gid = item['global_collection_id']?.toString() ?? '';
          final name = item['name']?.toString() ?? '';
          if (gid == widget.album.id || name == widget.album.name) {
            return item['listid']?.toString();
          }
        }
      }
    } catch (e) {
      // 忽略
    }
    return null;
  }

  Future<void> _collectAlbum() async {
    final api = KugouApiClient();
    if (!api.isLoggedIn) {
      if (mounted) {
        showToast('请先登录', long: true);
      }
      return;
    }

    // 乐观更新：立即显示已收藏状态
    setState(() {
      _isCollected = true;
    });

    try {
      String artistId = _albumDetail?.artistId ?? '';
      if (artistId.isEmpty && _songs.isNotEmpty) {
        artistId = _songs.first.artistId ?? '';
      }
      final result = await api.collectAlbum(
        widget.album.name,
        artistId: artistId,
        albumId: widget.album.id,
      );
      if (result == null) {
        // 回滚
        if (mounted) {
          setState(() { _isCollected = false; });
          showToast('收藏失败，请重试', long: true);
        }
        return;
      }
      String? newId = await _findCollectedListId(api);
      await CollectedPlaylistStore.setListId(widget.album.id, newId);
      if (mounted) {
        setState(() { _collectedListId = newId; });
        context.read<PlaylistCollectionNotifier>().notifyChanged();
      }
    } catch (e) {
      // 回滚
      if (mounted) {
        setState(() { _isCollected = false; });
        showToast('收藏失败', long: true);
      }
    }
  }

  Future<void> _uncollectAlbum() async {
    final api = KugouApiClient();
    if (!api.isLoggedIn) return;

    // 乐观更新：立即显示未收藏状态
    setState(() {
      _isCollected = false;
    });

    String? listId = await CollectedPlaylistStore.getListId(widget.album.id);
    listId ??= _collectedListId;
    listId ??= await _findCollectedListId(api);
    if (listId == null || listId.isEmpty) {
      if (mounted) {
        setState(() { _isCollected = true; });
        showToast('找不到收藏记录，无法取消', long: true);
      }
      return;
    }

    try {
      final result = await api.deletePlaylist(listId, type: 0);
      if (result != null && mounted) {
        await CollectedPlaylistStore.remove(widget.album.id);
        setState(() { _collectedListId = null; });
        context.read<PlaylistCollectionNotifier>().notifyChanged();
      } else if (mounted) {
        // 回滚
        setState(() { _isCollected = true; });
        showToast('取消收藏失败，请重试', long: true);
      }
    } catch (e) {
      if (mounted) {
        // 回滚
        setState(() { _isCollected = true; });
        showToast('取消收藏失败', long: true);
      }
    }
  }

  // ==================== 评论 ====================

  void _showCommentsSheet(BuildContext context) {
    const minChildSize = 0.3;
    const maxChildSize = 1.0;
    showGlassModalSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => KeyboardExpandScrollableSheet(
        // Windows 桌面用鼠标时内容区拖不动托盘（Flutter 默认不含鼠标拖拽），
        // 默认就开到近全屏；顶部标题区仍可用鼠标拖到 1.0 或收回。
        initialChildSize: commentSheetInitialChildSize(),
        minChildSize: minChildSize,
        // 允许拖到最顶部（全屏高度），与歌曲评论托盘同口径；键盘弹出时
        // 也展开到这里，否则打字时列表被托盘比例限制成一条缝
        maxChildSize: maxChildSize,
        builderWithController: (context, scrollController, sheetController) {
          final colorScheme = Theme.of(context).colorScheme;
          return Column(
            children: [
              DraggableSheetHeader(
                controller: sheetController,
                minChildSize: minChildSize,
                maxChildSize: maxChildSize,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                    vertical: AppSpacing.md,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.comment_outlined,
                        size: 20,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      const Gap(AppSpacing.sm),
                      Text(
                        '评论',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: PlaylistCommentsView(
                  specialId: widget.album.globalCollectionId ?? widget.album.id,
                  commentType: 'album',
                  scrollController: scrollController,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // ==================== UI ====================

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final useBackgroundImage =
        context.watch<ThemeProvider>().useBackgroundImage;
    // 字段级 fallback：API 返回的 albumDetail 优先，但其 artworkUri 为 null 时
    // 保留传入的 widget.album.artworkUri（即 song.artworkUri），避免丢失初始封面
    final apiAlbum = _albumDetail?.toAlbum();
    final displayAlbum = apiAlbum != null
        ? (apiAlbum.artworkUri == null && widget.album.artworkUri != null
            ? apiAlbum.copyWith(artworkUri: widget.album.artworkUri)
            : apiAlbum)
        : widget.album;
    final description = _albumDetail?.description;

    if (kTvBuild) {
      return _buildTvContent(
        context,
        colorScheme,
        displayAlbum,
        description,
      );
    }

    return Scaffold(
      body: SecondaryMiniPlayerHost(
        // 页头恒渲染：封面连贯过渡的**终点**必须在转场期间就存在，否则飞行只能
        // 等页面滑完后单独补飞（与 playlist_page 同一教训）。加载态降级成列表区的
        // 占位 sliver（见下方 `if (_isLoading)`），不再整页替换。
        // 错误仍走整页错误页——失败发生在转场之后，观感与改动前一致。
        child: _error != null
            ? _buildError(context, colorScheme)
            : Column(
                  children: [
                    Expanded(
                      child: CustomScrollView(
                        controller: _scrollController,
                        slivers: [
                          SliverAppBar(
                            expandedHeight: DetailPaneContent.headerHeight(
                            context,
                            280,
                          ),
                            pinned: true,
                            // 玻璃模式换成正圆玻璃返回键；关闭时回落 Material 自动 leading。
                            leading: glassBackLeading(context),
                            // 背景图模式：顶栏恒透明——flexibleSpace 是普通 Stack
                            // （非 FlexibleSpaceBar，折叠时不产生视差位移，壁纸层顶部
                            // 固定裁剪），任意滚动位置壁纸都与主体背景对齐、不透 UI；
                            // 非背景图：上划渐变到 surface（遮住列表不穿透）
                            // 玻璃：顶栏透明让内容从栏下透出；壁纸：恒透明；
                            // 其余走主页同款 surface alpha 渐变（不再 lerp 发灰）。
                            backgroundColor: (kLiquidGlassSupported &&
                                        kLiquidGlassEnabled.value) ||
                                    useBackgroundImage
                                ? Colors.transparent
                                : colorScheme.surface.withValues(
                                    alpha: ((_scrollOffset -
                                                (DetailPaneContent.headerHeight(
                                                      context,
                                                      280,
                                                    ) -
                                                    kToolbarHeight)) /
                                            60.0)
                                        .clamp(0.0, 1.0),
                                  ),
                            surfaceTintColor: Colors.transparent,
                            scrolledUnderElevation: 0,
                            actions: [
                              if (_songs.isNotEmpty)
                                AppIconButton(
                                  icon: Icon(_isSearching ? Icons.close : Icons.search,
                                ),
                                  // a11y: 纯图标按钮缺 tooltip 时读屏只念「按钮」。
                                  tooltip: _isSearching ? '退出搜索' : '搜索',
                                  onPressed: _toggleSearch,
                                ),
                              if (_songs.isNotEmpty)
                                AppIconButton(
                                  icon: const Icon(Icons.comment_outlined),
                                  onPressed: () => _showCommentsSheet(context),
                                  tooltip: '评论',
                                ),
                              if (_songs.isNotEmpty)
                                AppIconButton(
                                  icon: const Icon(Icons.my_location),
                                  onPressed: _scrollToPlayingSong,
                                  tooltip: '定位正在播放',
                                ),
                              if (_songs.isNotEmpty)
                                M3ESortButton<_SortBy>(
                                  glass: kLiquidGlassSupported &&
                                      kLiquidGlassEnabled.value,
                                  tooltip: '排序',
                                  // 图标随升/降序切换（与歌单页一致）
                                  icon: _sortAscending
                                      ? Icons.arrow_upward_rounded
                                      : Icons.arrow_downward_rounded,
                                  current: _sortBy,
                                  options: const [
                                    (value: _SortBy.time, label: '专辑顺序'),
                                    (value: _SortBy.title, label: '歌曲名称'),
                                    (value: _SortBy.duration, label: '时长'),
                                  ],
                                  onPicked: (value) {
                                    setState(() {
                                      _sortBy = value;
                                      _sortAscending = true;
                                      _invalidateDisplaySongs();
                                    });
                                  },
                                  ascending: _sortAscending,
                                  onDirectionChanged: (ascending) {
                                    setState(() {
                                      _sortAscending = ascending;
                                      _invalidateDisplaySongs();
                                    });
                                  },
                                ),
                            ],
                            title: Opacity(
                              opacity: ((_scrollOffset - (DetailPaneContent.headerHeight(
                                                  context,
                                                  280 ,
                                                ) - kToolbarHeight)) / 60.0)
                                  .clamp(0.0, 1.0),
                              child: Text(
                                displayAlbum.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600,
                              ),
                              ),
                            ),
                            flexibleSpace: ClipRect(
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  // 折叠时 flexibleSpace 高度从 224px 缩到 0：
                                  // 封面随可用高度平滑缩放（140 → 0）而非固定
                                  // 140 被视口上边界截断，避免 RenderFlex
                                  // overflow；可用高度不足以容纳封面+文字时
                                  // 文字淡出。与歌单页（playlist_page.dart）
                                  // 的防溢出方案保持一致。
                                  final safeTop = MediaQuery.paddingOf(context,
                                ).top;
                                  final availH = (constraints.maxHeight - 64 - safeTop)
                                      .clamp(0.0, constraints.maxHeight);
                                  final coverSize = availH.clamp(0.0, 140.0);
                                  // 标题透明度连续映射：可用高度充足时全显示，
                                  // 折叠到阈值以下时淡出，实现平滑过渡。
                                  final textOpacity = ((availH - 100) / 22).clamp(0.0, 1.0,
                                );
                                  return Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      Container(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: [
                                              // 开启壁纸时主题色渐变半透明叠加在壁纸上，
                                              // 渐变可见且壁纸透出；未开启时实色渐变
                                              useBackgroundImage
                                                  ? colorScheme.primaryContainer
                                                      .withValues(alpha: 0.35)
                                                  : colorScheme.primaryContainer,
                                              // 底部渐变到透明：启用全局背景图（页面背景透明）时，
                                              // 若此处仍是实色 surface 会与下方背景图形成接缝穿帮。
                                              colorScheme.surface.withValues(alpha: 0,
                                            ),
                                            ],
                                          ),
                                        ),
                                        child: SafeArea(
                                          child: Padding(
                                            padding: const EdgeInsets.fromLTRB(AppSpacing.xl, AppSpacing.xxxl, AppSpacing.xl, AppSpacing.lg,
                                          ),
                                            child: Row(
                                              crossAxisAlignment: CrossAxisAlignment.end,
                                              children: [
                                                SizedBox(
                                                  width: coverSize,
                                                  height: coverSize,
                                                  child: PlaylistCoverHero(
                                                    // tag 一律取 widget.album.id：与来源卡片
                                                    // （搜索专辑 tab / 新碟上架）同一个 Album 对象，
                                                    // 天然对齐。不能用 displayAlbum.id（_albumDetail
                                                    // 到位后会换一份 toAlbum()），也不能用
                                                    // globalCollectionId（已被歌单命名空间占用）。
                                                    tag: albumCoverHeroTag(
                                                      widget.album.id,
                                                    ),
                                                    radius: AppRadius.mdAll,
                                                    destReady: _headerCoverReady,
                                                    child: displayAlbum.artworkUri !=
                                                            null
                                                        ? CachedNetworkImage(
                                                            imageUrl: displayAlbum.artworkUri!,
                                                            memCacheWidth: 420,
                                                            memCacheHeight: 420,
                                                            // 兜底占位淡出默认 1s、图片淡入默认
                                                            // 500ms。共享元素过渡本身就是动画，
                                                            // 两端都不要再做渐变，否则落位时暗一下。
                                                            fadeOutDuration: Duration.zero,
                                                            fadeInDuration: Duration.zero,
                                                            // 真实封面的就绪信号：imageBuilder 只在
                                                            // 图片加载完成后被调用，此时占位图已经不
                                                            // 会再出现。
                                                            imageBuilder: (context, provider) {
                                                              if (!_headerCoverReady.value) {
                                                                WidgetsBinding.instance
                                                                    .addPostFrameCallback((_) {
                                                                      if (mounted) {
                                                                        _headerCoverReady.value = true;
                                                                      }
                                                                    });
                                                              }
                                                              // 与 CachedNetworkImage 内部同键
                                                              // （memCache 会包一层 ResizeImage），
                                                              // 不会多解码一份。
                                                              return Image(
                                                                image: ResizeImage(
                                                                  provider,
                                                                  width: 420,
                                                                  height: 420,
                                                                ),
                                                                fit: BoxFit.cover,
                                                              );
                                                            },
                                                            fit: BoxFit.cover,
                                                            placeholder: (_, _) => Container(
                                                              color: colorScheme.surfaceContainerHighest,
                                                              child: Icon(Icons.album, size: 48, color: colorScheme.onSurfaceVariant,
                                                            ),
                                                            ),
                                                            errorWidget: (_, _, _) => Container(
                                                              color: colorScheme.surfaceContainerHighest,
                                                              child: Icon(Icons.album, size: 48, color: colorScheme.onSurfaceVariant,
                                                            ),
                                                            ),
                                                          )
                                                        : Container(
                                                            color: colorScheme.surfaceContainerHighest,
                                                            child: Icon(Icons.album, size: 48, color: colorScheme.onSurfaceVariant,
                                                          ),
                                                          ),
                                                  ),
                                                ),
                                                const Gap(AppSpacing.xl),
                                                Expanded(
                                                  // 文字区可视高度随 availH 收缩：超出部分由
                                                  // ClipRect 裁掉并配合淡出，折叠过程中不触发
                                                  // RenderFlex overflow（黄条）。
                                                  child: SizedBox(
                                                    height: availH,
                                                    child: Align(
                                                      alignment: Alignment.bottomLeft,
                                                      child: ClipRect(
                                                        child: Opacity(
                                                          opacity: textOpacity,
                                                          child: Column(
                                                            crossAxisAlignment: CrossAxisAlignment.start,
                                                            mainAxisSize: MainAxisSize.min,
                                                            children: [
                                                              Text(
                                                                displayAlbum.name,
                                                                maxLines: 2,
                                                                overflow: TextOverflow.ellipsis,
                                                                style: textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold,
                                                                  ),
                                                              ),
                                                              if (displayAlbum.artist.isNotEmpty) ...[
                                                                const Gap(AppSpacing.xs,
                                                              ),
                                                                Text(
                                                                  displayAlbum.artist,
                                                                  style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant,
                                                                    ),
                                                                ),
                                                              ],
                                                              const Gap(AppSpacing.xs,
                                                            ),
                                                              Text(
                                                                // 页头现在首帧即渲染，歌曲却要等接口：
                                                                // 加载期取传入 album 自带的曲数，否则会先
                                                                // 闪一帧「0 首歌曲」。
                                                                '${_songs.isNotEmpty ? _songs.length : displayAlbum.songCount} 首歌曲',
                                                                style: textTheme.labelMedium?.copyWith(color: colorScheme.onSurfaceVariant,
                                                                  ),
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                        ),
                          // 专辑元数据（发行时间 / 语言）
                          // 上游 /kmr/v2/albums 一直在返回 publish_date 与 language，
                          // 此前模型未接 language、页面也没展示任何一项（discussion #252：
                          // 「专辑界面介绍更加详细」）。有值才渲染，无值不占位。
                          if ((_albumDetail?.publishDate != null &&
                                  _albumDetail!.publishDate!.isNotEmpty) ||
                              (_albumDetail?.language != null &&
                                  _albumDetail!.language!.isNotEmpty))
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                    AppSpacing.lg, AppSpacing.sm, AppSpacing.lg, AppSpacing.none),
                                child: Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: AppSpacing.md, vertical: AppSpacing.sm),
                                  decoration: BoxDecoration(
                                    color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                                    borderRadius: AppRadius.mdAll,
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      if (_albumDetail?.publishDate != null &&
                                          _albumDetail!.publishDate!.isNotEmpty)
                                        _buildAlbumMetaRow(
                                          context,
                                          icon: Icons.event_outlined,
                                          label: '发行时间',
                                          value: _albumDetail!.publishDate!,
                                        ),
                                      if (_albumDetail?.publishDate != null &&
                                          _albumDetail!.publishDate!.isNotEmpty &&
                                          _albumDetail?.language != null &&
                                          _albumDetail!.language!.isNotEmpty)
                                        const Gap(AppSpacing.sm),
                                      if (_albumDetail?.language != null &&
                                          _albumDetail!.language!.isNotEmpty)
                                        _buildAlbumMetaRow(
                                          context,
                                          icon: Icons.translate_outlined,
                                          label: '语言',
                                          value: _albumDetail!.language!,
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          // 专辑介绍
                          if (description != null && description.isNotEmpty)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.sm, AppSpacing.lg, AppSpacing.none,
                              ),
                                child: GestureDetector(
                                  onTap: () {
                                    setState(() {
                                      _isDescriptionExpanded = !_isDescriptionExpanded;
                                    });
                                  },
                                  child: Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(AppSpacing.md),
                                    decoration: BoxDecoration(
                                      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                                      borderRadius: AppRadius.mdAll,
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Icon(Icons.info_outline, size: 16, color: colorScheme.onSurfaceVariant,
                                          ),
                                            const Gap(AppSpacing.sm),
                                            Text(
                                              '专辑介绍',
                                              style: textTheme.labelLarge?.copyWith(color: colorScheme.onSurfaceVariant,
                                                ),
                                            ),
                                            const Spacer(),
                                            AnimatedRotation(
                                              turns: _isDescriptionExpanded ? 0.5 : 0,
                                              duration: const Duration(milliseconds: 200,
                                            ),
                                              child: Icon(Icons.keyboard_arrow_down, size: 20, color: colorScheme.onSurfaceVariant,
                                            ),
                                            ),
                                          ],
                                        ),
                                        const Gap(AppSpacing.sm),
                                        AnimatedSize(
                                          duration: const Duration(milliseconds: 250,
                                        ),
                                          curve: Curves.easeInOut,
                                          alignment: Alignment.topCenter,
                                          clipBehavior: Clip.hardEdge,
                                          child: Text(
                                            description,
                                            maxLines: _isDescriptionExpanded ? null : 2,
                                            overflow: _isDescriptionExpanded ? null : TextOverflow.ellipsis,
                                            style: textTheme.bodyMedium?.copyWith(
                                              color: colorScheme.onSurfaceVariant,
                                              height: 1.5,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          // 搜索栏
                          if (_isSearching)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.sm, AppSpacing.lg, AppSpacing.none,
                              ),
                                child: TextField(
                                  controller: _searchController,
                                  focusNode: _searchFocusNode,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  decoration: InputDecoration(
                                    hintText: '搜索专辑内的歌曲...',
                                    prefixIcon: const Icon(Icons.search),
                                    suffixIcon: _searchQuery.isNotEmpty
                                        ? IconButton(
                                            icon: const Icon(Icons.clear),
                                            onPressed: () {
                                              _searchController.clear();
                                              setState(() {
                                                _searchQuery = '';
                                                _invalidateDisplaySongs();
                                              });
                                            },
                                          )
                                        : null,
                                    filled: true,
                                    fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                                    border: OutlineInputBorder(
                                      borderRadius: AppRadius.xlAll,
                                      borderSide: BorderSide.none,
                                    ),
                                    contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.md,
                                  ),
                                  ),
                                  onChanged: (value) {
                                    setState(() {
                                      _searchQuery = value;
                                      _invalidateDisplaySongs();
                                    });
                                  },
                                ),
                              ),
                            ),
                          // 加载中：歌曲区只挂占位，页头/介绍首帧即渲染（见 body 处说明）。
                          // 原实现整页加载闸门期间只有转圈，页头（封面连贯过渡的终点实体）
                          // 要等专辑详情回来才存在，观感变成「先看加载、再看到动画」。
                          if (_isLoading)
                            const SliverToBoxAdapter(
                              child: Padding(
                                padding: EdgeInsets.symmetric(vertical: 48),
                                child: Center(child: M3ELoadingIndicator()),
                              ),
                            ),
                          // 播放按钮 + 收藏红心
                          if (!_isLoading)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.sm,
                            ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: FilledButton.icon(
                                      onPressed: () {
                                        final songs = _displaySongs;
                                        if (songs.isNotEmpty) {
                                          context.read<PlayerProvider>().playOnlinePlaylist(songs, 0);
                                        }
                                      },
                                      icon: const Icon(Icons.play_arrow),
                                      label: Text(
                                        '播放全部${_isSearching && _searchQuery.isNotEmpty ? ' (${_displaySongs.length})' : ''}',
                                      ),
                                    ),
                                  ),
                                  const Gap(AppSpacing.md),
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      onPressed: () {
                                        final songs = _displaySongs;
                                        if (songs.isNotEmpty) {
                                          final shuffled = List<Song>.from(songs)..shuffle();
                                          context.read<PlayerProvider>().playOnlinePlaylist(shuffled, 0);
                                        }
                                      },
                                      icon: const Icon(Icons.shuffle),
                                      label: const Text('随机播放'),
                                    ),
                                  ),
                                  const Gap(AppSpacing.md),
                                  IconButton.filledTonal(
                                    onPressed: _isCollected ? _uncollectAlbum : _collectAlbum,
                                    icon: Icon(
                                      _isCollected ? Icons.favorite : Icons.favorite_border,
                                      color: _isCollected ? colorScheme.error : null,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          // 歌曲列表
                          // SliverPadding 补 6：SongListItem 自带 10dp，6+10=16 才能与
                          // 上方介绍块 / 搜索框的页面边距对齐（原先是 10，比同页其它内容浅 6）。
                          if (!_isLoading)
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            sliver: SliverList(
                            delegate: SliverChildBuilderDelegate(
                              (context, index,
                          ) {
                                final song = _displaySongs[index];
                                final isHighlighted = _highlightSongId == song.id;
                                return AnimatedContainer(
                                  duration: const Duration(milliseconds: 300),
                                  color: isHighlighted
                                      ? colorScheme.primaryContainer.withValues(alpha: 0.5,
                                    )
                                      : Colors.transparent,
                                  child: SongListItem(
                                    song: song,
                                    onTap: () {
                                      context.read<PlayerProvider>().playOnlinePlaylist(_displaySongs, index);
                                    },
                                    onMoreTap: () {},
                                  ),
                                );
                              },
                              childCount: _displaySongs.length),
                          ),
                          ),
                          // 搜索无结果
                          if (_isSearching && _displaySongs.isEmpty && _songs.isNotEmpty)
                            SliverToBoxAdapter(
                              child: AppEmptyState.inline(
                                icon: Icons.search_off,
                                title: '没有找到「$_searchQuery」相关的歌曲',
                              ),
                            ),
                          // 宿主已把悬浮播放器高度合入底部 padding，这里显式补成可滚动空间，
                          // 让专辑最后一首歌也能滚到悬浮条上方。
                          SliverToBoxAdapter(
                            child: SizedBox(
                              height: MediaQuery.paddingOf(context).bottom,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
      ),
    );
  }

  Widget _buildTvContent(
    BuildContext context,
    ColorScheme cs,
    Album displayAlbum,
    String? description,
  ) {
    final count = _songs.isNotEmpty ? _songs.length : displayAlbum.songCount;
    final metaParts = <String>[
      if (displayAlbum.artist.isNotEmpty) displayAlbum.artist,
      if (count > 0) '$count 首歌曲',
    ];
    return Scaffold(
      body: SecondaryMiniPlayerHost(
        child: TvDetailSplitLayout(
          rail: TvDetailHeroRail(
            keyPrefix: 'tv-album',
            title: displayAlbum.name,
            kicker: '专辑 · Album',
            metadata: metaParts.join(' · '),
            artworkUri: displayAlbum.artworkUri,
            songArtworkUris: [
              for (final song in _songs.take(3)) song.artworkUri,
            ],
            description: description,
            descriptionLabel: '专辑介绍',
            descriptionDebugLabel: 'tv-album-description',
            details: _buildTvAlbumDetails(context),
            toolbar: _buildTvRailToolbar(context),
            actions: _buildTvRailActions(),
            onBack: () => Navigator.of(context).maybePop(),
          ),
          child: _error != null
              ? _buildError(context, cs)
              : _buildTvRightContent(context, cs),
        ),
      ),
    );
  }

  Widget _buildTvRailToolbar(BuildContext context) {
    final hasSongs = _songs.isNotEmpty;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        if (hasSongs)
          TvDetailIconButton(
            icon: _isSearching ? Icons.close : Icons.search,
            tooltip: _isSearching ? '退出搜索' : '搜索',
            debugLabel: 'tv-album-search',
            onSelect: _toggleSearch,
          ),
        if (hasSongs)
          TvDetailIconButton(
            icon: Icons.comment_outlined,
            tooltip: '评论',
            debugLabel: 'tv-album-comments',
            onSelect: () => _showCommentsSheet(context),
          ),
        if (hasSongs)
          TvDetailIconButton(
            icon: Icons.my_location,
            tooltip: '定位正在播放',
            debugLabel: 'tv-album-locate',
            onSelect: _scrollToPlayingSong,
          ),
        if (hasSongs)
          M3ESortButton<_SortBy>(
            glass: false,
            tvToolbarStyle: true,
            tooltip: '排序',
            panelWidth: 220,
            icon: _sortAscending
                ? Icons.arrow_upward_rounded
                : Icons.arrow_downward_rounded,
            current: _sortBy,
            options: const [
              (value: _SortBy.time, label: '专辑顺序'),
              (value: _SortBy.title, label: '歌曲名称'),
              (value: _SortBy.duration, label: '时长'),
            ],
            onPicked: (value) {
              setState(() {
                _sortBy = value;
                _sortAscending = true;
                _invalidateDisplaySongs();
              });
            },
            ascending: _sortAscending,
            onDirectionChanged: (ascending) {
              setState(() {
                _sortAscending = ascending;
                _invalidateDisplaySongs();
              });
            },
          ),
        if (!_isLoading && _error == null)
          TvDetailIconButton(
            icon: _isCollected ? Icons.favorite : Icons.favorite_border,
            tooltip: _isCollected ? '取消收藏' : '收藏',
            selected: _isCollected,
            debugLabel: 'tv-album-collect',
            onSelect: _isCollected ? _uncollectAlbum : _collectAlbum,
          ),
      ],
    );
  }

  Widget _buildTvRailActions() {
    final enabled = !_isLoading && _error == null && _songs.isNotEmpty;
    return Column(
      children: [
        TvDetailActionButton(
          icon: Icons.play_arrow,
          label: '播放全部',
          focusNode: _tvPlayAllFocusNode,
          debugLabel: 'tv-album-play-all',
          onSelect: enabled ? _playAll : null,
        ),
        const SizedBox(height: 8),
        TvDetailActionButton(
          icon: Icons.shuffle,
          label: '随机播放',
          primary: false,
          debugLabel: 'tv-album-shuffle',
          onSelect: enabled ? _playShuffle : null,
        ),
      ],
    );
  }

  Widget _buildTvRightContent(
    BuildContext context,
    ColorScheme cs,
  ) {
    return CustomScrollView(
      controller: _scrollController,
      slivers: [
        const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.sm)),
        if (_isSearching)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.sm,
                AppSpacing.lg,
                0,
              ),
              child: TextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                contextMenuBuilder: buildAppTextContextMenu,
                decoration: InputDecoration(
                  hintText: '搜索专辑内的歌曲...',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _searchQuery.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _searchController.clear();
                            setState(() {
                              _searchQuery = '';
                              _invalidateDisplaySongs();
                            });
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                  border: OutlineInputBorder(
                    borderRadius: AppRadius.xlAll,
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                    vertical: AppSpacing.md,
                  ),
                ),
                onChanged: (value) {
                  setState(() {
                    _searchQuery = value;
                    _invalidateDisplaySongs();
                  });
                },
              ),
            ),
          ),
        if (_isLoading)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Center(child: M3ELoadingIndicator()),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final song = _displaySongs[index];
                  final isHighlighted = _highlightSongId == song.id;
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    color: isHighlighted
                        ? cs.primaryContainer.withValues(alpha: 0.5)
                        : Colors.transparent,
                    child: SongListItem(
                      song: song,
                      onTap: () {
                        context
                            .read<PlayerProvider>()
                            .playOnlinePlaylist(_displaySongs, index);
                      },
                      onMoreTap: () {},
                    ),
                  );
                },
                childCount: _displaySongs.length,
              ),
            ),
          ),
        if (_isSearching && _displaySongs.isEmpty && _songs.isNotEmpty)
          SliverToBoxAdapter(
            child: AppEmptyState.inline(
              icon: Icons.search_off,
              title: '没有找到「$_searchQuery」相关的歌曲',
            ),
          ),
        SliverToBoxAdapter(
          child: SizedBox(height: MediaQuery.paddingOf(context).bottom),
        ),
      ],
    );
  }

  /// TV：专辑发行时间 / 语言等元数据放在左栏主视觉面板内，右栏只保留歌曲列表。
  Widget? _buildTvAlbumDetails(BuildContext context) {
    final publishDate = _albumDetail?.publishDate;
    final language = _albumDetail?.language;
    final hasPublishDate = publishDate != null && publishDate.isNotEmpty;
    final hasLanguage = language != null && language.isNotEmpty;
    if (!hasPublishDate && !hasLanguage) return null;
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hasPublishDate)
            _buildAlbumMetaRow(
              context,
              icon: Icons.event_outlined,
              label: '发行时间',
              value: publishDate,
            ),
          if (hasPublishDate && hasLanguage) const Gap(AppSpacing.sm),
          if (hasLanguage)
            _buildAlbumMetaRow(
              context,
              icon: Icons.translate_outlined,
              label: '语言',
              value: language,
            ),
        ],
      ),
    );
  }

  /// 专辑元数据一行（标签 + 值），用于发行时间 / 语言等详情展示。
  /// 样式与「专辑介绍」卡片内的标签行保持一致（labelLarge + onSurfaceVariant）。
  Widget _buildAlbumMetaRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String value,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 16, color: colorScheme.onSurfaceVariant),
        const Gap(AppSpacing.sm),
        Flexible(
          child: Text(
            '$label：$value',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildError(BuildContext context, ColorScheme colorScheme) {
    return AppEmptyState(
      icon: Icons.cloud_off,
      title: '加载失败',
      subtitle: _error ?? '未知错误',
      action: FilledButton.tonal(onPressed: _fetchAlbum, child: const Text('重试')),
    );
  }
}
