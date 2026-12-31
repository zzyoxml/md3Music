import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:provider/provider.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/build_flags.dart';
import '../../core/remote/tv_reorder.dart';
import '../../core/utils/artwork_url.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/layout/adaptive_navigator.dart';
import '../../core/layout/responsive_layout.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_toast.dart';
import '../../core/utils/entry_transition_gate.dart';
import '../../core/utils/app_haptics.dart';
import '../../core/utils/app_text_context_menu.dart';
import '../../data/models/playlist.dart';
import '../../widgets/m3e_undo_pill_host.dart';
import '../../data/models/song.dart';
import '../../data/repositories/collected_playlist_store.dart';
import '../../data/repositories/favorite_lists_cache.dart';
import '../../data/repositories/history_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/playlist_collection_notifier.dart';
import '../../providers/theme_provider.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/alphabet_index_bar.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_dialog.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import '../../widgets/song_list_item.dart';
import '../../widgets/playlist_track_order_list.dart';
import '../../utils/playlist_song_sort.dart';
import '../../utils/playlist_write_payload.dart' show buildTrackAddBatches;
import '../../widgets/m3e_sort_sheet.dart';
import '../../widgets/playlist_comments_view.dart';
import '../../widgets/playlist_cover_hero.dart';
import '../../widgets/keyboard_expand_sheet.dart';
import '../../widgets/m3e_floating_toolbar.dart';
import '../player/secondary_mini_player.dart';
import 'playlist_songs_loader.dart';
import '../../widgets/tv_detail_hero_rail.dart';
import '../../services/kugou_api/playlist_track_order.dart';

class PlaylistPage extends StatefulWidget {
  /// 可选扩展：对显示列表应用变换（默认关闭，由宿主注入，用于筛选等）。
  /// [pageKey] 为页面标识（'playlist'），供扩展状态按页隔离。
  static List<Song> Function(String pageKey, List<Song> songs)? songFilterHook;

  /// 可选扩展：筛选状态变更的监听信号（默认关闭，由宿主注入，
  /// 用于筛选按钮切换后触发本页重建）。
  static Listenable? songFilterListenable;

  /// 可选扩展：顶栏额外操作按钮（默认关闭，由宿主注入）。
  static List<Widget> Function(BuildContext context)? extraAppBarActionsBuilder;

  /// 可选扩展：多选工具栏的额外动作（默认关闭，由宿主注入，用于多选批量操作）。
  /// 返回 [M3EFloatingToolbarAction]：非 TV 直接进底部 Vibrant 悬浮工具栏，
  /// TV 回落顶栏旧图标钮样式（同一份图标 / tooltip / 可用态）。
  static List<M3EFloatingToolbarAction> Function(
    BuildContext context,
    ColorScheme colorScheme,
    int selectedCount,
    List<Song> selectedSongs,
  )?
  extraMultiSelectActions;

  final Playlist playlist;
  // 「我收藏」里的歌单：本身已是已收藏状态，不显示红心收藏按钮。
  final bool isInMyFavorites;
  // 是否为专辑（用于评论类型判断）
  final bool isAlbum;
  // 专辑的 globalCollectionId（用于评论 API）
  final String? albumGlobalCollectionId;
  // 是否为用户自己创建的歌单（可批量删除歌曲）
  final bool isUserCreated;
  // 是否为「我喜欢的」（默认收藏）歌单：加载后把歌曲 hash 喂给
  // FavoritesProvider，保证红心直接是红的（不依赖启动时的同步时序）。
  final bool isDefaultFavorite;

  const PlaylistPage({
    super.key,
    required this.playlist,
    this.isInMyFavorites = false,
    this.isAlbum = false,
    this.albumGlobalCollectionId,
    this.isUserCreated = false,
    this.isDefaultFavorite = false,
  });

  @override
  State<PlaylistPage> createState() => _PlaylistPageState();
}

class _PlaylistPageState extends State<PlaylistPage> {
  /// A-Z 字母索引条开关（设置页控制，默认关闭）。
  bool _alphabetIndexBarEnabled = false;
  bool _isLoading = true;
  List<Song> _songs = [];
  String? _error;
  /// 分页中途失败导致列表不完整（部分数据已展示，提示可重试）。
  bool _songsIncomplete = false;
  // 普通歌单（发现/热门/排行榜）的红心收藏状态
  bool _isCollected = false;
  String? _collectedListId;

  // 排序
  PlaylistSongSort _sortBy = PlaylistSongSort.time;
  bool _sortAscending = false; // 默认降序（最新在前 / Z→A / 长→短）
  PlaylistTrackOrder? _trackOrder;
  List<Song> _orderSongs = [];
  bool _orderSaving = false;

  /// TV 歌单排序控制器：复用播放页列表的 TvReorderItem 语义，但用右键
  /// 拿起 / 放下（与播放列表排序的左键区分）。
  late final TvReorderController _tvOrderReorder;

  void _editTrackOrder() {
    if (_sortBy != PlaylistSongSort.time) return;
    final listId = widget.playlist.subscribedListId ?? widget.playlist.listCreateListid;
    if (listId == null || listId.isEmpty) return;
    if (_undoRequest.value != null) {
      showToast('请等待删除操作完成后再调整顺序');
      return;
    }
    try {
      final songs = sortSongsByPlaylistPosition(List<Song>.of(_songs));
      // 本地检查条目标识，进入排序不发请求；完整性及云端变化在保存时核对。
      validatePlaylistTrackIds(songs);
      setState(() {
        _tvOrderReorder.reset();
        _trackOrder = PlaylistTrackOrder(
          listId, null, songs, accountId: KugouApiClient().userid,
        );
        _orderSongs = _sortAscending ? [...songs] : songs.reversed.toList();
      });
    } catch (error) {
      showToast(error is StateError ? error.message : '加载失败，请稍后重新打开排序', long: true);
    }
  }

  void _cancelTrackOrder() {
    if (!_orderSaving) {
      _tvOrderReorder.reset();
      setState(() => _trackOrder = null);
    }
  }

  Future<void> _finishTrackOrder() async {
    final original = _trackOrder!;
    // 云端保存正序位置；倒序展示的拖动结果先还原为正序。
    final reordered = _sortAscending ? _orderSongs : _orderSongs.reversed.toList();
    if (samePlaylistTrackOrder(original.songs, reordered)) {
      _cancelTrackOrder();
      return;
    }
    setState(() => _orderSaving = true);
    try {
      final order = await KugouApiClient().savePlaylistTrackOrder(original, reordered);
      if (!mounted) return;
      setState(() {
        _songs = order.songs;
        _trackOrder = null;
        _invalidateDisplaySongs();
      });
      _tvOrderReorder.reset();
      final key = _cacheKey();
      if (key != null) await FavoriteListsCache.savePlaylistSongs(key, order.songs);
    } catch (error) {
      showToast(error is StateError ? error.message : '保存未确认成功，请刷新后重试', long: true);
    } finally {
      if (mounted) setState(() => _orderSaving = false);
    }
  }

  /// 切到新维度时的默认方向表：其余维度默认升序。
  static const Set<PlaylistSongSort> _descendingByDefault = {
    PlaylistSongSort.time,
    PlaylistSongSort.playCount,
    PlaylistSongSort.lastPlayed,
  };

  // 播放次数/最近播放数据（选择对应排序时按需从 HistoryRepository 加载）
  Map<String, int> _playCounts = const {};
  Map<String, int> _lastPlayTimes = const {};

  // 歌单内搜索
  bool _isSearching = false;
  /// 页头真实封面是否已拿到加载完成的图片。喂给 `PlaylistCoverHero.destReady`：
  /// 进场飞行落位要等它变 true 才撤走，否则交接瞬间露出的是页头的兜底占位。
  final ValueNotifier<bool> _headerCoverReady = ValueNotifier<bool>(false);
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final FocusNode _searchButtonFocusNode =
      FocusNode(debugLabel: 'playlist-search-button');
  /// TV 进页首焦落在右栏主动作「播放全部」，不让左栏返回钮抢首焦。
  final FocusNode _playAllFocusNode = FocusNode(debugLabel: 'playlist-play-all');
  bool _tvInitialFocusPending = kTvBuild;

  // 定位正在播放歌曲
  String? _highlightSongId;
  // 定位目标项的索引与 GlobalKey：粗滚到附近让目标项构建后，
  // 用 ensureVisible 精确对齐（消除头部 slivers / 非固定行高的估算误差）
  int? _targetScrollIndex;
  GlobalKey? _targetItemKey;

  // 歌单介绍展开/折叠
  bool _isDescriptionExpanded = false;

  // 批量选择模式
  bool _isMultiSelectMode = false;
  final Set<String> _selectedSongIds = {};

  /// 是否由本页持有「底部 chrome 让位」开关（见 [kPrimaryChromeSuppressed]）。
  bool _holdsChromeSuppression = false;

  /// 多选态 ↔ 底部 chrome 让位：非 TV 多选时隐藏二级迷你播放器并释放底部
  /// 预留，把底部让给 Vibrant 悬浮工具栏（与本地音乐文件夹多选同口径）。
  void _syncMultiSelectChromeSuppressed() {
    final bool want = !kTvBuild && _isMultiSelectMode;
    if (want == _holdsChromeSuppression) return;
    _holdsChromeSuppression = want;
    kPrimaryChromeSuppressed.value = want;
  }

  void _releaseChromeSuppression() {
    if (!_holdsChromeSuppression) return;
    _holdsChromeSuppression = false;
    kPrimaryChromeSuppressed.value = false;
  }

  /// M3E 撤销条：删歌采用「延迟提交」——本地列表先移除，撤销窗口（5s）内
  /// 可无网络恢复；倒计时归零 / 点 ✕ / 页面卸载时才真正提交远端删除。
  final ValueNotifier<M3EUndoRequest?> _undoRequest = ValueNotifier(null);

  /// 删除歌曲用的 listid（仅自己创建的歌单有效）
  String? get _deleteListid => widget.playlist.listCreateListid;

  /// 顶栏渐变 ScrollController：监听 CustomScrollView 滚动 offset，
  /// 用于 SliverAppBar pinned 后 fade-in 显示歌单名称
  final ScrollController _scrollController = ScrollController();

  /// 顶栏渐变起点/窗口：与主页 [ScrollAwareAppBar] 同口径的 alpha 渐变，
  /// 仅在 offset 越过 header 折叠点时渐变，窗口 60px（与原版一致）。
  double get _appBarFadeStart =>
      DetailPaneContent.headerHeight(context, 280 ) - kToolbarHeight;
  static const double _appBarFadeRange = 60;

  /// 连续渐变进度（0→1），量化到 60 档：滚动时只在跨档时重建顶栏，
  /// 避免每帧重建 SliverAppBar（与性能口径一致），同时得到平滑 alpha 过渡。
  final ValueNotifier<double> _appBarFade = ValueNotifier<double>(0);

  /// 把 offset 映射成量化后的渐变进度（1/60 步长，控制重建频率）。
  double _appBarFadeOf(double offset) {
    final t = ((offset - _appBarFadeStart) / _appBarFadeRange).clamp(0.0, 1.0);
    return (t * _appBarFadeRange).round() / _appBarFadeRange;
  }

  @override
  void dispose() {
    PlaylistPage.songFilterListenable?.removeListener(_onFilterChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _appBarFade.dispose();
    _headerCoverReady.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _searchButtonFocusNode.dispose();
    _playAllFocusNode.dispose();
    _tvOrderReorder.dispose();
    // 页面卸载必须放开底部 chrome 让位，避免后续页面播放器被全局开关藏掉。
    _releaseChromeSuppression();
    // 宿主卸载时若撤销窗口未结算，M3EUndoPillHost 会先触发远端提交
    _undoRequest.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _sortAscending = widget.isAlbum || widget.isDefaultFavorite;
    _tvOrderReorder = TvReorderController(
      itemCount: () => _orderSongs.length,
      onReorder: _onTvTrackOrderReorder,
      labelOf: (i) =>
          i >= 0 && i < _orderSongs.length ? _orderSongs[i].title : '',
      onToast: (msg, {bool long = false}) => showToast(msg, long: long),
      pickDirection: TraversalDirection.right,
    );
    // ignore: avoid_print
    print('[FlashTrace] PlaylistPage initState id=${widget.playlist.id} '
        'name=${widget.playlist.name} hash=$hashCode');
    // 筛选缓存的失效挂在监听上：放在 build 里会让每次页面重建都重排整个歌单
    PlaylistPage.songFilterListenable?.addListener(_onFilterChanged);
    _scrollController.addListener(_onScroll);
    _loadAlphabetIndexBarPreference();
    _loadSortPreference();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // 转场动画对象必须在任何 await 之前抓好：后续的让路逻辑不再碰 context。
      _entryAnim = ModalRoute.of(context)?.animation;
      _checkCollected();
      // 页面恢复滚动位置（如返回上一页）时校正顶栏折叠状态
      if (_scrollController.hasClients) {
        _appBarFade.value = _appBarFadeOf(_scrollController.offset);
      }
      await _startLoadingAfterEntry();
    });
  }

  /// 列表首次就绪后把 TV 首焦交给右栏「播放全部」。
  ///
  /// 加载期间播放按钮尚未入树，不能在 initState 的帧末直接 requestFocus；
  /// 只尝试一次，用户已经移走焦点或将页面压在别的路由下时不抢焦点。
  void _scheduleTvInitialFocusIfPending() {
    if (!kTvBuild || !_tvInitialFocusPending) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_tvInitialFocusPending) return;
      if (_isLoading || _isMultiSelectMode || _trackOrder != null) return;
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
      if (_playAllFocusNode.context == null) return;
      _tvInitialFocusPending = false;
      _playAllFocusNode.requestFocus();
    });
  }

  /// 进场转场动画（首个帧末捕获；见 _startLoadingAfterEntry 的让路逻辑）。
  Animation<double>? _entryAnim;

  /// 进场转场收敛后才开始拉列表（真机反馈：歌曲列表加载会阻塞进入动画）。
  ///
  /// 拉取 = 分页 HTTP + JSON→Song 映射，再叠加全量排序与列表首屏构建，全部跑在
  /// UI 线程上；原来在 initState 的帧末回调里立刻开跑，正好把 300ms 的进入动画
  /// （以及骑在它上面的封面连贯过渡）顶停。动画期间页面上只有页头和加载占位，
  /// 列表晚约 300ms 出现没有可感知损失，动画却不再掉帧。
  /// 「永远不加载」不可能发生：[waitUntilEntrySettled] 有超时兜底。
  ///
  /// 转场收敛后**还要让过底栏收起动画**（约 500ms，二级上报推迟到转场后才触发，
  /// 见 [waitUntilBottomChromeSettled]）：否则列表首屏构建正好撞上收起动画
  /// （真机反馈卡顿）。
  Future<void> _startLoadingAfterEntry() async {
    final waited = await waitUntilEntrySettled(_entryAnim);
    if (!mounted) return;
    // completed 回调跑在帧的动画阶段，再让出一帧，首屏构建才不会挤进转场最后一帧。
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    if (waited > 0) {
      // ignore: avoid_print
      print('[FlashTrace] PlaylistPage 让路转场 ${waited}ms '
          'id=${widget.playlist.id}');
    }
    await waitUntilBottomChromeSettled(context);
    if (!mounted) return;
    // 「我的收藏」里的歌单：先 await 缓存就位（避免 dio 失败先于
    // SharedPreferences 读到 cache，导致 _error 覆盖了缓存歌曲列表）
    if (widget.isInMyFavorites) {
      await _loadCachedSongs();
    }
    if (!mounted) return;
    await _fetchSongs();
  }

  /// 「我的收藏」歌单的本地缓存读取。无网络时立即显示。失败忽略。
  Future<void> _loadCachedSongs() async {
    final key = _cacheKey();
    if (key == null || key.isEmpty) return;
    try {
      final cached = await FavoriteListsCache.readPlaylistSongs(key);
      if (!mounted) return;
      if (cached.isNotEmpty && _songs.isEmpty) {
        setState(() {
          _songs = cached;
          _isLoading = false;
          // 兜底：清掉之前网络失败留下的错误文案（dio 失败通常比
          // SharedPreferences 快，会先写 _error 覆盖 UI）
          _error = null;
        });
        _scheduleTvInitialFocusIfPending();
      }
    } catch (_) {
      // 忽略
    }
  }

  /// 歌单内容缓存 key。与 [_fetchSongs] 实际请求用的 id 对齐：
  /// `subscribedListId` 优先（用户订阅/收藏版本的 listid），其次 `listCreateListid`（自建），
  /// 最后 fallback 到 `id`。
  String? _cacheKey() {
    if (!widget.isInMyFavorites) return null;
    return widget.playlist.subscribedListId ??
        widget.playlist.listCreateListid ??
        widget.playlist.id;
  }

  /// 滚动监听：只更新量化后的渐变进度，跨档才通知（60 档/滚屏），
  /// SliverAppBar 仅在跨档时重建；flexibleSpace 有实例缓存不参与重建。
  void _onScroll() {
    if (!mounted) return;
    final fade = _appBarFadeOf(_scrollController.offset);
    if (fade != _appBarFade.value) {
      _appBarFade.value = fade;
    }
  }

  /// 缓存的过滤/排序结果，避免每次 build 重新计算
  List<Song>? _cachedDisplaySongs;
  String? _lastSearchQuery;
  PlaylistSongSort? _lastSortBy;
  bool? _lastSortAscending;

  /// 筛选结果缓存（叠加在 [_cachedDisplaySongs] 之上）：
  /// 输入未变时不再对每首歌曲重复全量遍历（itemBuilder 每构建一个新项
  /// 都会访问 [_displaySongs]，筛选开启时 O(N) 遍历会放大滚动卡顿）。
  List<Song>? _cachedFilteredSongs;

  /// 获取当前显示的歌曲列表（带缓存；可选扩展筛选结果同样缓存，
  /// 仅排序/搜索输入变化或筛选开关切换时重算）。
  List<Song> get _displaySongs {
    if (_cachedDisplaySongs != null &&
        _lastSearchQuery == _searchQuery &&
        _lastSortBy == _sortBy &&
        _lastSortAscending == _sortAscending) {
      _cachedFilteredSongs ??= _applyDisplayFilter(_cachedDisplaySongs!);
      return _cachedFilteredSongs!;
    }
    _rebuildDisplaySongs();
    _cachedFilteredSongs = _applyDisplayFilter(_cachedDisplaySongs!);
    return _cachedFilteredSongs!;
  }

  /// 应用可选扩展注入的列表变换（如按本地持久化筛选；每次调用重新执行）。
  List<Song> _applyDisplayFilter(List<Song> list) {
    final filter = PlaylistPage.songFilterHook;
    return filter == null ? list : filter('playlist', list);
  }

  /// 筛选开关切换：只丢弃筛选结果缓存。排序结果与筛选无关，重排是浪费。
  void _onFilterChanged() {
    _cachedFilteredSongs = null;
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
    sortPlaylistSongs(
      list,
      baseOrder: _songs,
      sort: _sortBy,
      ascending: _sortAscending,
      playCounts: _playCounts,
      lastPlayTimes: _lastPlayTimes,
    );
    _cachedDisplaySongs = list;
    _lastSearchQuery = _searchQuery;
    _lastSortBy = _sortBy;
    _lastSortAscending = _sortAscending;
  }

  /// 使显示列表缓存失效
  void _invalidateDisplaySongs() {
    _cachedDisplaySongs = null;
    _cachedFilteredSongs = null;
  }

  // ==================== A-Z 字母索引（仅标题排序时） ====================

  /// 计算当前显示列表中**实际出现的首字母集合**，保持排序方向。
  ///
  /// 使用 [pinyinSortKey] 取拼音首字母，确保中文歌名也归入正确的 A-Z 段。
  /// 非字母字符（数字、标点）归入 `#`。降序排列时列表由父级反转传入 letters。
  List<String> _computeActiveLetters() {
    final songs = _displaySongs;
    if (songs.isEmpty) return const [];
    final seen = <String>{};
    for (final song in songs) {
      final key = pinyinSortKey(song.displayName);
      if (key.isEmpty) continue;
      var first = key.substring(0, 1).toUpperCase();
      // 非字母开头 → 归入 #
      if (!first.contains(RegExp(r'[A-Z]'))) first = '#';
      seen.add(first);
    }
    var sorted = seen.toList()..sort();
    if (!_sortAscending) sorted = sorted.reversed.toList();
    return sorted;
  }



  /// 播放次数/最近播放数据只在首次选中对应维度时加载一次；
  /// 加载完成后使缓存失效重排。并发调用由 _sortDataLoading 去重。
  bool _sortDataLoading = false;
  bool _playCountsLoaded = false;
  bool _lastPlayTimesLoaded = false;

  Future<void> _ensureSortData(PlaylistSongSort sort) async {
    final needCounts = sort == PlaylistSongSort.playCount && !_playCountsLoaded;
    final needTimes =
        sort == PlaylistSongSort.lastPlayed && !_lastPlayTimesLoaded;
    if ((!needCounts && !needTimes) || _sortDataLoading) return;
    _sortDataLoading = true;
    final repo = HistoryRepository();
    Map<String, int>? counts;
    Map<String, int>? times;
    try {
      if (needCounts) counts = await repo.getPlayCounts();
      if (needTimes) times = await repo.getLastPlayTimestamps();
    } finally {
      _sortDataLoading = false;
    }
    if (!mounted) return;
    setState(() {
      if (counts != null) {
        _playCounts = counts;
        _playCountsLoaded = true;
      }
      if (times != null) {
        _lastPlayTimes = times;
        _lastPlayTimesLoaded = true;
      }
      _invalidateDisplaySongs();
    });
  }

  /// 「我喜欢」独立保存排序方向，默认按服务端 sort 从小到大。
  static const String _kSortByKey = 'playlist_song_sort_by';
  static const String _kSortAscKey = 'playlist_song_sort_asc';
  static const String _kFavoriteSortByKey = 'favorite_song_sort_by';
  static const String _kFavoriteSortAscKey = 'favorite_song_sort_asc';

  String get _sortByKey =>
      widget.isAlbum ? 'album_song_sort_by' :
      widget.isDefaultFavorite ? _kFavoriteSortByKey : _kSortByKey;
  String get _sortAscKey =>
      widget.isAlbum ? 'album_song_sort_asc' :
      widget.isDefaultFavorite ? _kFavoriteSortAscKey : _kSortAscKey;

  Future<void> _loadAlphabetIndexBarPreference() async {
    final enabled = await SettingsRepository().getPlaylistAlphabetIndexBarEnabled();
    if (mounted) setState(() => _alphabetIndexBarEnabled = enabled);
  }

  Future<void> _loadSortPreference() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final restored = PlaylistSongSort.values.firstWhere(
      (e) => e.name == prefs.getString(_sortByKey),
      orElse: () => PlaylistSongSort.time,
    );
    setState(() {
      _sortBy = restored;
      _sortAscending = prefs.getBool(_sortAscKey) ??
          (widget.isAlbum || widget.isDefaultFavorite);
      _invalidateDisplaySongs();
    });
    // 恢复的维度若依赖播放数据，立即补加载
    _ensureSortData(restored);
  }

  Future<void> _saveSortPreference() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sortByKey, _sortBy.name);
    await prefs.setBool(_sortAscKey, _sortAscending);
  }

  // ==================== 批量选择模式 ====================

  void _enterMultiSelectMode(String songId) {
    setState(() {
      _isMultiSelectMode = true;
      _selectedSongIds.clear();
      _selectedSongIds.add(songId);
      // 退出搜索状态，显示全部歌曲供选择
      _isSearching = false;
      _searchQuery = '';
      _searchController.clear();
      _invalidateDisplaySongs();
    });
    _syncMultiSelectChromeSuppressed();
  }

  void _exitMultiSelectMode() {
    setState(() {
      _isMultiSelectMode = false;
      _selectedSongIds.clear();
    });
    _syncMultiSelectChromeSuppressed();
  }

  void _toggleSongSelection(String songId) {
    setState(() {
      if (_selectedSongIds.contains(songId)) {
        _selectedSongIds.remove(songId);
        // 如果取消选中了最后一首，自动退出多选
        if (_selectedSongIds.isEmpty) {
          _isMultiSelectMode = false;
        }
      } else {
        _selectedSongIds.add(songId);
      }
    });
    _syncMultiSelectChromeSuppressed();
  }

  void _toggleSelectAll() {
    setState(() {
      if (_selectedSongIds.length == _displaySongs.length) {
        _selectedSongIds.clear();
      } else {
        _selectedSongIds
          ..clear()
          ..addAll(_displaySongs.map((s) => s.id));
      }
    });
  }

  // tv: TV 构建下歌曲行的 OK 键激活（播放 / 多选切换选中）。与触屏
  // SliverM3ESegmentedList.onTap 完全同一逻辑，供 TV SliverList 分支复用。
  void _activateSongRow(int index) {
    AppHaptics.tick(HapticCategory.listItem);
    final song = _displaySongs[index];
    if (_isMultiSelectMode) {
      _toggleSongSelection(song.id);
    } else {
      // 整单播放入口：标记队列来源歌单（歌单内切歌/上下首不变更该标记）。
      context.read<PlayerProvider>().playOnlinePlaylist(
        _displaySongs,
        index,
        playingSourcePlaylistId: widget.playlist.id,
      );
    }
  }

  /// 歌曲行（触屏分段列表与 TV SliverList 分支共用）：定位 GlobalKey、
  /// 高亮底色与 SongListItem 装配保持一致。
  ///
  /// tv: TV 构建下整行手势交由 SongListItem 承担（其内部 DpadFocusable 提供
  /// 单停点：OK=播放/切换选中、OK 长按=进多选）；触屏构建保持空手势，
  /// 点击/长按仍由 SliverM3ESegmentedList 列表级接管（行为零变化）。
  Widget _buildTvOrderRow(BuildContext context, int index) {
    final song = _orderSongs[index];
    return KeyedSubtree(
      key: ValueKey(song.fileId),
      child: TvReorderItem(
        index: index,
        controller: _tvOrderReorder,
        child: SongListItem(
          song: song,
          onMoreTap: () {},
          trailingOverride: Icon(
            Icons.drag_indicator,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            size: 20,
          ),
        ),
      ),
    );
  }

  Widget _buildSongRow(BuildContext context, int index) {
    final song = _displaySongs[index];
    final isHighlighted = _highlightSongId == song.id;
    final isSelected = _selectedSongIds.contains(song.id);
    final colorScheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      // 定位目标项挂 GlobalKey，供 ensureVisible 精确对齐
      key: index == _targetScrollIndex ? _targetItemKey : null,
      duration: const Duration(milliseconds: 300),
      color: isHighlighted && !_isMultiSelectMode
          ? colorScheme.primaryContainer.withValues(alpha: 0.5)
          : Colors.transparent,
      child: SongListItem(
        song: song,
        isSelectMode: _isMultiSelectMode,
        isSelected: isSelected,
        onMoreTap: () {},
        // tv: 仅 TV 构建挂整行手势；触屏构建保持 null（列表级手势接管，原样）。
        onTap: kTvBuild ? () => _activateSongRow(index) : null,
        onLongPress: kTvBuild ? () => _enterMultiSelectMode(song.id) : null,
        onContextMenuOverride: kTvBuild
            ? () => _enterMultiSelectMode(song.id)
            : null,
      ),
    );
  }

  /// 批量删除选中歌曲（M3E 撤销条「延迟提交」模式）。
  ///
  /// 流程：确认对话框 → 本地列表乐观移除 + 弹出撤销条 →
  /// - 撤销：按原索引插回（纯本地，零网络）；
  /// - 倒计时归零 / 点 ✕ / 页面卸载：才真正调用远端 deletePlaylistTracks。
  Future<void> _deleteSelectedSongs() async {
    if (_selectedSongIds.isEmpty) return;
    final listid = _deleteListid;
    if (listid == null || listid.isEmpty) return;

    final count = _selectedSongIds.length;
    final confirmed = await showGlassConfirmDialog(
      context: context,
      title: '删除歌曲',
      content: '确定从歌单中删除选中的 $count 首歌曲吗？',
      confirmText: '删除',
    );
    if (confirmed != true || !mounted) return;

    // 构造 fileids：优先用 fileId（>0），否则用 song.id（hash）
    final fileids = _songs
        .where((s) => _selectedSongIds.contains(s.id))
        .map((s) {
          if (s.fileId != null && s.fileId! > 0) return s.fileId.toString();
          return s.id;
        })
        .join(',');

    // 删除前快照（原索引 + 歌曲对象）：撤销时按原位插回
    final entries = <({int index, Song song})>[
      for (var i = 0; i < _songs.length; i++)
        if (_selectedSongIds.contains(_songs[i].id)) (index: i, song: _songs[i]),
    ];
    // 闭包捕获实例而非 context：撤销窗口结束后页面可能已卸载
    final collectionNotifier = context.read<PlaylistCollectionNotifier>();

    setState(() {
      // 本地乐观移除（远端删除延后到撤销窗口结束）
      _songs.removeWhere((s) => _selectedSongIds.contains(s.id));
      _isMultiSelectMode = false;
      _selectedSongIds.clear();
      _invalidateDisplaySongs();
    });
    _syncMultiSelectChromeSuppressed();

    void commitDelete() {
      // 通知「我的收藏」刷新歌曲数
      collectionNotifier.notifyChanged();
      // ignore: discarded_futures
      () async {
        try {
          final api = KugouApiClient();
          final result = await api.deletePlaylistTracks(listid, fileids);
          if (result == null) {
            showToast('删除失败，请重试', long: true);
          }
        } catch (e) {
          showToast('删除失败: $e', long: true);
        }
      }();
    }

    void restoreSongs() {
      if (!mounted) return;
      setState(() {
        final sorted = [...entries]..sort((a, b) => a.index.compareTo(b.index));
        for (final e in sorted) {
          if (_songs.any((s) => s.id == e.song.id)) continue;
          final idx = e.index.clamp(0, _songs.length);
          _songs.insert(idx, e.song);
        }
        _invalidateDisplaySongs();
      });
    }

    _undoRequest.value = M3EUndoRequest(
      label: '已从歌单移除 $count 首歌曲',
      onUndo: restoreSongs,
      onConfirm: commitDelete,
    );
  }

  /// 歌单排序列表的 TV 重排出口（TvReorderController 使用 ReorderableListView
/// 语义：向下移动时 newIndex 已含 +1，这里换算为 remove/insert 下标）。
  void _onTvTrackOrderReorder(int oldIndex, int newIndex) {
    final count = _orderSongs.length;
    if (oldIndex < 0 || oldIndex >= count) return;
    final int target = (newIndex > oldIndex ? newIndex - 1 : newIndex)
        .clamp(0, count - 1)
        .toInt();
    if (target == oldIndex) return;
    setState(() {
      final song = _orderSongs.removeAt(oldIndex);
      _orderSongs.insert(target, song);
    });
  }

  void _toggleSearch() {
    if (_isSearching) {
      _exitSearch();
      return;
    }
    setState(() => _isSearching = true);
    // 延迟聚焦，等 UI 构建完成
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  /// 退出歌单内搜索：清空关键词并恢复完整列表；TV 下把焦点交给左栏搜索钮，
  /// 避免焦点随搜索框卸载掉回路由 scope。
  void _exitSearch() {
    if (!_isSearching) return;
    setState(() {
      _isSearching = false;
      _searchQuery = '';
      _searchController.clear();
      _invalidateDisplaySongs();
    });
    if (kTvBuild) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _searchButtonFocusNode.context != null) {
          _searchButtonFocusNode.requestFocus();
        }
      });
    }
  }

  Future<void> _scrollToPlayingSong() async {
    final player = context.read<PlayerProvider>();
    final currentSong = player.currentSong;
    if (currentSong == null) return;

    final displayList = _displaySongs;
    final index = displayList.indexWhere((s) => s.id == currentSong.id);
    // 随机播放 / 跨歌单场景：当前歌曲可能不在本歌单显示列表中，提示而非静默失败
    if (index == -1) {
      showToast('当前播放歌曲不在本歌单中', long: true);
      return;
    }

    // 高亮提示
    setState(() {
      _highlightSongId = currentSong.id;
      // 每次定位新建 GlobalKey 挂到目标项（itemBuilder 使用），
      // 避免旧 key 残留导致重复 GlobalKey 冲突
      _targetItemKey = GlobalKey();
      _targetScrollIndex = index;
    });
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightSongId = null);
    });

    // 目标项可能已构建（用户已滚到附近）：直接精确居中，省去滚动开销
    var targetContext = _targetItemKey?.currentContext;
    if (targetContext != null) {
      await Scrollable.ensureVisible(
        targetContext,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
        alignment: 0.5,
      );
      return;
    }

    // SliverChildBuilderDelegate 懒构建：目标项在视口外时没有 RenderObject，
    // ensureVisible 拿不到位置。头部 slivers（SliverAppBar 280 + 歌单介绍 +
    // 搜索框 + 播放按钮行等）收缩后约 240px 高；粗滚取「欠滚」保守位置
    // （宁少勿多），让目标项落在视口下方附近再分步下滚命中。
    // 行高按 72 估算：实际行高更大时欠滚（向下补找），实际行高更小时会
    // 滚过头（目标项停在视口上方且从未构建，GlobalKey 拿不到 context）——
    // 因此向下找不到后回粗滚位置向上回找，双向兜底。
    const itemHeight = 72.0;
    final rough = index * itemHeight + 150;
    await _scrollController.animateTo(
      rough,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
    if (!mounted) return;

    // 向下分步找：目标项进入视口即被构建
    const step = 400.0;
    var guard = 0;
    while (targetContext == null && guard < 20 && mounted) {
      guard++;
      final pos = _scrollController.position;
      final current = _scrollController.offset;
      final next = (current + step).clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      );
      if (next <= current) break; // 已触底
      await _scrollController.animateTo(
        next,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
      );
      targetContext = _targetItemKey?.currentContext;
    }

    // 向下未命中：粗滚过头（实际行高 < 估算 72），回粗滚位置向上回找
    if (targetContext == null && mounted) {
      final pos = _scrollController.position;
      final back = rough.clamp(pos.minScrollExtent, pos.maxScrollExtent);
      await _scrollController.animateTo(
        back,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
      guard = 0;
      while (targetContext == null && guard < 20 && mounted) {
        guard++;
        final p = _scrollController.position;
        final current = _scrollController.offset;
        final next = (current - step).clamp(
          p.minScrollExtent,
          p.maxScrollExtent,
        );
        if (next >= current) break; // 已到顶
        await _scrollController.animateTo(
          next,
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOut,
        );
        targetContext = _targetItemKey?.currentContext;
      }
    }
    if (!mounted || targetContext == null || !targetContext.mounted) return;

    // 精确滚动到目标项并居中：消除固定行高估算与头部 slivers 的累计偏差
    await Scrollable.ensureVisible(
      targetContext,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
      alignment: 0.5,
    );
  }

  void _showCommentsSheet(BuildContext context) {
    // 收藏歌单使用 listCreateGid 作为评论 ID（原始歌单的 global_collection_id）
    // 专辑使用 globalCollectionId（如果有的话）
    final commentId = widget.isAlbum
        ? (widget.albumGlobalCollectionId ?? widget.playlist.id)
        : (widget.playlist.listCreateGid ?? widget.playlist.id);
    final commentType = widget.isAlbum ? 'album' : 'playlist';
    debugPrint(
      '[CommentsSheet] commentId=$commentId, commentType=$commentType',
    );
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
                // 把手由玻璃 pane 提供，这里只保留标题行（可拖拽调高）。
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
              // 评论列表（使用 DraggableScrollableSheet 的 controller 实现拖拽扩展）
              Expanded(
                child: PlaylistCommentsView(
                  specialId: commentId,
                  commentType: commentType,
                  scrollController: scrollController,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 「相似歌单」底部弹窗：调 /playlist/similar 获取相似歌单并展示。
  /// 使用 original 歌单的 global_collection_id（listCreateGid 兜底 id）。
  void _showSimilarPlaylists(BuildContext context) {
    final gid = widget.playlist.listCreateGid ?? widget.playlist.id;
    if (gid.isEmpty) return;
    showGlassModalSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        expand: false,
        builder: (context, scrollController) {
          final colorScheme = Theme.of(context).colorScheme;
          // 实色 surface Container 已删：内容直接坐在玻璃 pane 上
          //（顶角由 pane 的 28dp 圆角提供）。
          return _SimilarPlaylistsView(
            gid: gid,
            scrollController: scrollController,
            colorScheme: colorScheme,
          );
        },
      ),
    );
  }

  // ==================== 收藏本地缓存（解决后端 user/playlist 列表 ~1-2 分钟缓存才同步的问题）====================

  /// 查询当前歌单是否已被收藏。
  /// 「我收藏」里点进来的歌单本身已是已收藏状态，直接标记为已收藏。
  Future<void> _checkCollected() async {
    final api = KugouApiClient();
    if (!api.isLoggedIn) return;

    // 「我收藏」里的歌单直接标记为已收藏
    if (widget.isInMyFavorites) {
      if (mounted) {
        setState(() {
          _isCollected = true;
        });
      }
      return;
    }

    // 1) 本地缓存优先：即时显示红心，不再等后端 1~2 分钟的缓存
    final cached = await CollectedPlaylistStore.getListId(widget.playlist.id);
    if (cached != null) {
      if (mounted) {
        setState(() {
          _isCollected = true;
          _collectedListId = cached;
        });
      }
      return;
    }

    // 2) 本地无记录时回退到服务器查询（覆盖在官方 App / 其他端收藏的外部场景）
    final listid = await _findCollectedListId(api);
    if (listid != null && mounted) {
      await CollectedPlaylistStore.setListId(widget.playlist.id, listid);
      setState(() {
        _isCollected = true;
        _collectedListId = listid;
      });
    }
  }

  /// 尽量多路径地从 playlist/add 响应里解析出新建歌单的 listid
  String? _parseListId(Map<String, dynamic>? result) {
    if (result == null) return null;
    final data = result['data'];
    if (data is Map) {
      for (final key in const ['listid', 'list_id', 'ListId', 'id']) {
        final v = data[key];
        if (v != null && v.toString().isNotEmpty) return v.toString();
      }
    }
    for (final key in const ['listid', 'list_id', 'id']) {
      final v = result[key];
      if (v != null && v.toString().isNotEmpty) return v.toString();
    }
    return null;
  }

  /// 兜底：重新拉取用户歌单列表，按 gid/name 匹配出新收藏歌单的 listid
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
          if (gid == widget.playlist.id || name == widget.playlist.name) {
            return item['listid']?.toString();
          }
        }
      }
    } catch (e) {
      // 忽略
    }
    return null;
  }

  Future<void> _collectPlaylist() async {
    final api = KugouApiClient();
    if (!api.isLoggedIn) {
      if (mounted) {
        showToast('请先登录', long: true);
      }
      return;
    }
    try {
      String? listCreateUserid = widget.playlist.listCreateUserid;
      String? listCreateListid = widget.playlist.listCreateListid;
      if ((listCreateUserid == null || listCreateListid == null) &&
          widget.playlist.id.contains('_')) {
        final parts = widget.playlist.id.split('_');
        if (parts.length >= 4) {
          listCreateUserid ??= parts[2];
          listCreateListid ??= parts[3];
        }
      }
      final result = await api.createPlaylist(
        widget.playlist.name,
        type: 1,
        listCreateUserid: listCreateUserid,
        listCreateListid: listCreateListid,
        globalCollectionId: widget.playlist.id,
      );
      // status/error_code 双判定：上游业务失败时也可能回 200 + status:0，
      // 只看 null 会把失败当成功（红心变红了但云端没收到）。
      final collected = result != null &&
          (result['status'] == 1 || result['error_code'] == 0);
      if (!collected) {
        if (mounted) {
          final msg = result?['msg']?.toString();
          showToast(
            (msg != null && msg.isNotEmpty) ? msg : '收藏失败，请重试',
            long: true,
          );
        }
        return;
      }
      // 尽量解析新建歌单的 listid；解析不到再回退到服务器查询
      String? newId = _parseListId(result);
      newId ??= await _findCollectedListId(api);
      await CollectedPlaylistStore.setListId(widget.playlist.id, newId);
      if (mounted) {
        setState(() {
          _isCollected = true;
          _collectedListId = newId;
        });
        // 通知「我的收藏」tab 立即刷新（绕过本地代理 2 分钟缓存）
        context.read<PlaylistCollectionNotifier>().notifyChanged();
        showToast('收藏成功', long: true);
      }
      // 把原歌单下的歌曲搬进新收藏的歌单（API 文档的推荐做法：
      // 「收藏成功后建议使用 /playlist/tracks/add 把原歌单下的歌曲添加到新的歌单」）。
      // 不做的话新歌单在云端是空的，只有本页内存里看着有歌。
      _migrateTracksToCollectedPlaylist(api, newId);
    } catch (e) {
      if (mounted) {
        showToast('收藏失败', long: true);
      }
    }
  }

  /// 收藏成功后把已在内存里的歌曲批量搬进新歌单（后台，不阻塞 UI）。
  ///
  /// 分批（[buildTrackAddBatches]）而非一次全量：data 走 URL query，
  /// 全量提交在大歌单上会被网关按 URI 过长截断。
  ///
  /// 用 `_songs`（进页面时已加载的完整歌单）而不是重新拉一遍——本按钮只在
  /// 歌单详情页出现，此刻歌曲通常已在内存；若确实为空则跳过并留日志，
  /// 用户仍可手动「添加到歌单」补。
  void _migrateTracksToCollectedPlaylist(
    KugouApiClient api,
    String? newListId,
  ) {
    if (newListId == null || newListId.isEmpty) {
      debugPrint('[CollectPlaylist] 无新歌单 listid，跳过歌曲搬迁');
      return;
    }
    final songs = List<Song>.of(_songs);
    if (songs.isEmpty) {
      debugPrint('[CollectPlaylist] 歌曲列表为空，跳过搬迁');
      return;
    }

    final batches = buildTrackAddBatches(songs);
    debugPrint(
      '[CollectPlaylist] 搬迁 ${songs.length} 首到 listid=$newListId，'
      '共 ${batches.length} 批',
    );

    // 顺序提交（不并发）：add_song 对同一 listid 的写是读改写，
    // 并发会让后一批基于过期 list_ver 覆盖前一批。
    () async {
      var okBatches = 0;
      for (final data in batches) {
        final r = await api.addPlaylistTracks(newListId, data);
        final ok =
            r != null && (r['status'] == 1 || r['error_code'] == 0);
        if (!ok) {
          debugPrint('[CollectPlaylist] 批次搬迁失败 result=$r data=$data');
          break;
        }
        okBatches++;
      }
      if (okBatches < batches.length) {
        showToast('收藏成功，但部分歌曲未同步完成', long: true);
      }
      debugPrint('[CollectPlaylist] 搬迁完成 $okBatches/${batches.length} 批');
    }();
  }

  Future<void> _uncollectPlaylist() async {
    final api = KugouApiClient();
    if (!api.isLoggedIn) return;

    // 优先取本地缓存 / 页面状态里的 listid，取不到再回查服务器
    String? listId = await CollectedPlaylistStore.getListId(widget.playlist.id);
    listId ??= _collectedListId;
    listId ??= await _findCollectedListId(api);
    if (listId == null || listId.isEmpty) {
      if (mounted) {
        showToast('找不到收藏记录，无法取消', long: true);
      }
      return;
    }

    try {
      // 收藏的歌单用 type=0 取消（与「我的收藏」页删除收藏歌单保持一致）
      final result = await api.deletePlaylist(listId, type: 0);
      if (result != null && mounted) {
        await CollectedPlaylistStore.remove(widget.playlist.id);
        setState(() {
          _isCollected = false;
          _collectedListId = null;
        });
        // 通知「我的收藏」tab 立即刷新（绕过本地代理 2 分钟缓存）
        context.read<PlaylistCollectionNotifier>().notifyChanged();
        showToast('已取消收藏', long: true);
      } else if (mounted) {
        showToast('取消收藏失败，请重试', long: true);
      }
    } catch (e) {
      if (mounted) {
        showToast('取消收藏失败', long: true);
      }
    }
  }

  Future<void> _fetchSongs() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      // 复用歌单详情页 / 收藏页共用的加载器（listid / global_collection_id
      // 接口 + 本地缓存，见 PlaylistSongsLoader），避免两套歌单解析逻辑。
      final result = await PlaylistSongsLoader.fetch(
        context,
        widget.playlist,
        isInMyFavorites: widget.isInMyFavorites,
        isAlbum: widget.isAlbum,
        albumId: widget.albumGlobalCollectionId,
      );
      if (!mounted) return;
      final all = result.songs;
      setState(() {
        _songsIncomplete = !result.isComplete;
        // 网络拿到数据时正常覆盖；网络空但本地已有 cache 时保留 cache，
        // 避免断网重进歌单时被空响应覆盖掉本地缓存的歌曲
        if (all.isNotEmpty || _songs.isEmpty) {
          _songs = all;
        }
        _invalidateDisplaySongs();
      });
      // 「我喜欢的」歌单：本歌单里的歌都算已收藏，直接把 hash 喂给
      // FavoritesProvider，红心无需等待启动同步即可显示为红色。
      if (widget.isDefaultFavorite && _songs.isNotEmpty) {
        context.read<FavoritesProvider>().addFavoriteIds(
          _songs.map((s) => s.id).toList(),
        );
      }
      // 缓存写入已由 PlaylistSongsLoader.fetch 处理（同 key）。网络失败
      // （apiSucceeded=false）时：有 cache 保留显示；无 cache 报错。
      if (!result.apiSucceeded) {
        setState(() {
          if (_songs.isEmpty) {
            _error = '加载失败，请检查手机网络连接（WiFi / 移动数据）';
          } else {
            _error = null;
          }
        });
      }
    } catch (e) {
      // 已有本地缓存（_songs 非空）时，吞掉错误，保留 cache 给用户查看
      if (mounted) {
        setState(() {
          if (_songs.isNotEmpty) {
            _isLoading = false;
            _error = null;
          } else {
            _error = e.toString();
          }
        });
      }
    }
    if (mounted) {
      setState(() {
        _isLoading = false;
      });
      _scheduleTvInitialFocusIfPending();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    // 「我喜欢」（默认收藏）歌单本身无封面：头部封面套用与收藏页一致的
    // 动态来源——最新收藏歌曲的专辑封面（FavoritesProvider 实时优先，
    // favorites 本地点红心按新增时间倒序，first 即最新），
    // 回退到按服务端 sort 排序后的歌单封面，最后才用歌单自带封面。
    // 始终优先「最新收藏」，不再因云端返回了非空默认封面而跳过动态解析
    // （见改版计划补充二）。
    String? effectiveArtwork = widget.playlist.artworkUri;
    if (widget.isDefaultFavorite) {
      final favs = context.watch<FavoritesProvider>().favorites;
      if (favs.isNotEmpty &&
          favs.first.artworkUri != null &&
          favs.first.artworkUri!.isNotEmpty) {
        effectiveArtwork = favs.first.artworkUri; // 应用内实时最新收藏（倒序取首）
      } else if (_songs.isNotEmpty) {
        // 数组位置不等于歌单顺序；加载器已按服务端 sort 排序。
        for (final s in _songs) {
          if (s.artworkUri != null && s.artworkUri!.isNotEmpty) {
            effectiveArtwork = s.artworkUri;
            break;
          }
        }
      }
    }
    final displayPlaylist = widget.playlist.copyWith(
      songs: _songs,
      artworkUri: effectiveArtwork,
    );
    final useBackgroundImage = context
        .watch<ThemeProvider>()
        .useBackgroundImage;

    // 可选扩展：筛选/变换状态变更时重建本页（默认监听空信号，无额外开销）
    return ListenableBuilder(
      listenable:
          PlaylistPage.songFilterListenable ??
          const AlwaysStoppedAnimation<Object?>(null),
      builder: (context, _) {
        // 本 builder 只负责「筛选切换时重建」；缓存失效在 _onFilterChanged
        // （initState 注册）。在此处失效会让每次页面重建都重排整个歌单。
        final tvToolbar =
            kTvBuild ? _buildTvRailToolbar(context) : null;
        final tvActions = kTvBuild
            ? Column(
                children: [
                  TvDetailActionButton(
                    icon: Icons.play_arrow,
                    label: '播放全部',
                    focusNode: _playAllFocusNode,
                    debugLabel: 'tv-playlist-play-all',
                    onSelect: _isLoading ||
                            _trackOrder != null ||
                            _displaySongs.isEmpty
                        ? null
                        : () {
                            final songs = _displaySongs;
                            if (songs.isNotEmpty) {
                              context.read<PlayerProvider>().playOnlinePlaylist(
                                    songs,
                                    0,
                                    playingSourcePlaylistId:
                                        widget.playlist.id,
                                  );
                            }
                          },
                  ),
                  const SizedBox(height: 8),
                  TvDetailActionButton(
                    icon: Icons.shuffle,
                    label: '随机播放',
                    primary: false,
                    debugLabel: 'tv-playlist-shuffle',
                    onSelect: _isLoading ||
                            _trackOrder != null ||
                            _displaySongs.isEmpty
                        ? null
                        : () {
                            final songs = List<Song>.from(_displaySongs)
                              ..shuffle();
                            if (songs.isNotEmpty) {
                              context.read<PlayerProvider>().playOnlinePlaylist(
                                    songs,
                                    0,
                                    playingSourcePlaylistId:
                                        widget.playlist.id,
                                  );
                            }
                          },
                  ),
                ],
              )
            : null;
        final contentColumn = Column(
              children: [
                // 加载失败时显示顶部 banner（不再完全覆盖 UI，
                // 歌单的元数据/封面/描述仍可见）
                if (_error != null)
                  _buildErrorBanner(context, colorScheme, textTheme),
                // 分页中途失败、列表不完整：次级提示条（区别于整页加载失败）
                if (_error == null && _songsIncomplete)
                  _buildIncompleteBanner(colorScheme, textTheme),
                if (_isMultiSelectMode)
                  kTvBuild
                      ? _buildMultiSelectBar(colorScheme, textTheme)
                      : _buildMultiSelectTopBar(
                          colorScheme,
                          textTheme,
                          displayPlaylist,
                        ),
                if (_orderSaving)
                  const M3ELinearWavyProgressIndicator(
                    height: 6,
                    strokeWidth: 2,
                    trackStrokeWidth: 2,
                  ),
                Expanded(
                  child: Stack(
                    children: [
                      CustomScrollView(
                      controller: _scrollController,
                      slivers: [
                        if (!_isMultiSelectMode)
                          // 顶栏只在渐变进度跨档时重建（60 档），
                          // 背景/标题用连续 alpha 过渡，与主页顶栏一致。
                          ValueListenableBuilder<double>(
                            valueListenable: _appBarFade,
                            builder: (context, fade, _) => _buildAppBar(
                              context,
                              colorScheme,
                              textTheme,
                              displayPlaylist,
                              useBackgroundImage,
                              fade,
                            ),
                          ),
                        // 歌单介绍（默认折叠，最多显示2行，带动画）
                        // TV 下移入左侧主视觉栏，可落焦展开/收起。
                        if (!_isMultiSelectMode &&
                            !kTvBuild &&
                            displayPlaylist.description != null &&
                            displayPlaylist.description!.isNotEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                AppSpacing.lg,
                                AppSpacing.sm,
                                AppSpacing.lg,
                                0,
                              ),
                              child: GestureDetector(
                                onTap: () {
                                  setState(() {
                                    _isDescriptionExpanded =
                                        !_isDescriptionExpanded;
                                  });
                                },
                                child: Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(AppSpacing.md,
                                    ),
                                  decoration: BoxDecoration(
                                    color: colorScheme.surfaceContainerHighest
                                        .withValues(alpha: 0.5),
                                    borderRadius: AppRadius.mdAll,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(
                                            Icons.info_outline,
                                            size: 16,
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                          const Gap(AppSpacing.sm),
                                          Text(
                                            '歌单介绍',
                                            style: textTheme.labelLarge
                                                ?.copyWith(
                                                  color: colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                          ),
                                          const Spacer(),
                                          AnimatedRotation(
                                            turns: _isDescriptionExpanded
                                                ? 0.5
                                                : 0,
                                            duration: const Duration(
                                              milliseconds: 200,
                                            ),
                                            child: Icon(
                                              Icons.keyboard_arrow_down,
                                              size: 20,
                                              color:
                                                  colorScheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const Gap(AppSpacing.sm),
                                      AnimatedSize(
                                        duration: const Duration(
                                          milliseconds: 250,
                                        ),
                                        curve: Curves.easeInOut,
                                        alignment: Alignment.topCenter,
                                        clipBehavior: Clip.hardEdge,
                                        child: Text(
                                          displayPlaylist.description!,
                                          maxLines: _isDescriptionExpanded
                                              ? null
                                              : 2,
                                          overflow: _isDescriptionExpanded
                                              ? null
                                              : TextOverflow.ellipsis,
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
                        // 歌单内搜索栏（点击搜索图标后展开）
                        if (!_isMultiSelectMode && _isSearching && _trackOrder == null)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                AppSpacing.lg,
                                AppSpacing.sm,
                                AppSpacing.lg,
                                0,
                              ),
                              child: Focus(
                                canRequestFocus: false,
                                skipTraversal: true,
                                onKeyEvent: (node, event) {
                                  if (event is KeyDownEvent &&
                                      (event.logicalKey ==
                                              LogicalKeyboardKey.goBack ||
                                          event.logicalKey ==
                                              LogicalKeyboardKey.escape ||
                                          event.logicalKey ==
                                              LogicalKeyboardKey.gameButtonB)) {
                                    _exitSearch();
                                    return KeyEventResult.handled;
                                  }
                                  return KeyEventResult.ignored;
                                },
                                child: TextField(
                                  controller: _searchController,
                                  focusNode: _searchFocusNode,
                                  contextMenuBuilder: buildAppTextContextMenu,
                                  decoration: InputDecoration(
                                    hintText: '搜索歌单内的歌曲...',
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
                                    fillColor: colorScheme
                                        .surfaceContainerHighest
                                        .withValues(alpha: 0.5),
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
                          ),
                        // 加载中：歌曲区先占位，加载完再挂列表（页头/介绍/按钮
                        // 首帧即渲染——原实现整页加载闸门期间只显示转圈，页头
                        // （含封面连贯过渡的终点实体）要等歌单加载完才存在，观感
                        // 变成「先看加载、再看到动画」，转场与页面各走各的）。
                        if (_isLoading)
                          const SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.symmetric(vertical: 48),
                              child: Center(child: M3ELoadingIndicator()),
                            ),
                          )
                        else if (!_isMultiSelectMode && !kTvBuild)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.lg,
                                vertical: AppSpacing.sm,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: FilledButton.icon(
                                      focusNode: _playAllFocusNode,
                                      onPressed: _trackOrder != null ? null : () {
                                        final songs = _displaySongs;
                                        if (songs.isNotEmpty) {
                                          context
                                              .read<PlayerProvider>()
                                              .playOnlinePlaylist(
                                                songs,
                                                0,
                                                // 整单播放入口：标记队列来源歌单
                                                playingSourcePlaylistId:
                                                    widget.playlist.id,
                                              );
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
                                      onPressed: _trackOrder != null ? null : () {
                                        final songs = _displaySongs;
                                        if (songs.isNotEmpty) {
                                          final shuffled = List<Song>.from(
                                            songs,
                                          )..shuffle();
                                          context
                                              .read<PlayerProvider>()
                                              .playOnlinePlaylist(
                                                shuffled,
                                                0,
                                                // 随机整单播放：同样标记队列来源歌单
                                                playingSourcePlaylistId:
                                                    widget.playlist.id,
                                              );
                                        }
                                      },
                                      icon: const Icon(Icons.shuffle),
                                      label: const Text('随机播放'),
                                    ),
                                  ),
                                  // 红心收藏按钮：搜索/发现页需要收藏功能，保留显示；
                                  // 「我收藏」和「我创建的歌单」可通过长按删除，隐藏红心。
                                  if (!widget.isInMyFavorites &&
                                      !widget.isUserCreated) ...[
                                    const Gap(AppSpacing.md),
                                    IconButton.filledTonal(
                                      onPressed: _isCollected
                                          ? _uncollectPlaylist
                                          : _collectPlaylist,
                                      icon: Icon(
                                        _isCollected
                                            ? Icons.favorite
                                            : Icons.favorite_border,
                                        color: _isCollected
                                            ? colorScheme.error
                                            : null,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        // tv: TV 构建下退回普通 SliverList——m3e 分段项自身持有
                        // 可遍历 Focus（m3e 包不支持关闭行级焦点），会与
                        // SongListItem 的整行 DpadFocusable 形成双重停点；
                        // 退回后单停点由 SongListItem 承担（OK=播放/切换选中，
                        // OK 长按=进多选），触屏路径不变。
                        if (_trackOrder != null && kTvBuild)
                          SliverList(
                            delegate: SliverChildBuilderDelegate(
                              _buildTvOrderRow,
                              childCount: _orderSongs.length,
                              findChildIndexCallback: (key) {
                                if (key is! ValueKey) return null;
                                final value = key.value;
                                final index = _orderSongs.indexWhere(
                                  (s) => s.fileId == value,
                                );
                                return index < 0 ? null : index;
                              },
                            ),
                          )
                        else if (_trackOrder != null)
                          PlaylistTrackOrderList(
                            songs: _orderSongs,
                            enabled: !_orderSaving,
                            onReorder: (from, to) => setState(() {
                              _orderSongs.insert(to, _orderSongs.removeAt(from));
                            }),
                          )
                        else if (kTvBuild)
                          SliverList(
                            delegate: SliverChildBuilderDelegate(
                              _buildSongRow,
                              childCount: _displaySongs.length,
                            ),
                          )
                        else
                        // 歌曲列表：改用 m3e_core 分段列表（试点）。
                        // 这里用 sliver 变体 SliverM3ESegmentedList 替换原 SliverList：
                        // 它同样基于 SliverChildBuilderDelegate 懒构建、不引入嵌套
                        // Scrollable，所以 _scrollController 折叠逻辑与
                        // Scrollable.ensureVisible 定位链路完全不受影响。
                        // 分段项自带卡片背景/圆角/内边距，这里全部置零——行内已有
                        // 自己的内边距（水平 10 / 垂直 6）且背景透明，避免出现
                        // 双层留白与多余底色。行本身无自带圆角，故无双层圆角。
                        SliverM3ESegmentedList(
                          itemCount: _displaySongs.length,
                          outerRadius: 0,
                          innerRadius: 0,
                          gap: 0,
                          padding: EdgeInsets.zero,
                          color: Colors.transparent,
                          // 悬停底色：M3E 分段项会先用该色铺容器底色、再把它作为
                          // InkWell 悬停色叠一层，故取主题悬停色的一半——两层叠加
                          // 后 ≈ 原行内 InkWell 的单层悬停高亮；若传 null 会铺
                          // surfaceContainerHigh 大块实色，离现状更远。
                          hoverColor: Theme.of(context).hoverColor.withValues(
                            alpha: Theme.of(context).hoverColor.a / 2,
                          ),
                          // 聚焦不铺底色（聚焦反馈由 M3E 焦点环提供）
                          focusColor: Colors.transparent,
                          // 点击/长按统一由列表级手势接管：行内不再挂手势，否则行内
                          // InkWell 会在 gesture arena 中胜出，列表级回调永远不会触发。
                          // enableFeedback: false 关闭 InkWell 自带的平台反馈。
                          // 触觉不再交给 m3e：m3e 的 haptic 走 m3e_haptics 原生通道，
                          // 只能被「滑块调节」闸门整体拦下（见 MainActivity HapticsGate），
                          // 列表行必须由 Dart 侧声明成 listItem，否则「列表条目」开关对
                          // 最常用的歌单列表失效。
                          enableFeedback: false,
                          haptic: M3EHapticFeedback.none,
                          onTap: _activateSongRow,
                          onLongPress: (index) =>
                              _enterMultiSelectMode(_displaySongs[index].id),
                          itemBuilder: _buildSongRow,
                        ),
                        // 胶囊悬浮在列表上方；显式消费宿主注入的占位，
                        // 让末行能滚到悬浮栏上方，不被其点击层挡住。
                        SliverToBoxAdapter(
                          // 必须在宿主注入 MediaQuery 的子树中取 context，不能用页面外层 context。
                          child: Builder(
                            builder: (context) => SizedBox(
                              key: const ValueKey('playlist-player-clearance'),
                              height: MediaQuery.paddingOf(context).bottom,
                            ),
                          ),
                        ),
                        // 搜索无结果提示
                        if (!_isLoading &&
                            _trackOrder == null &&
                            !_isMultiSelectMode &&
                            _isSearching &&
                            _displaySongs.isEmpty &&
                            _songs.isNotEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.all(AppSpacing.xxl),
                              child: Column(
                                children: [
                                  Icon(
                                    Icons.search_off,
                                    size: 48,
                                    color: colorScheme.onSurfaceVariant
                                        .withValues(alpha: 0.5),
                                  ),
                                  const Gap(AppSpacing.sm),
                                  Text(
                                    '没有找到「$_searchQuery」相关的歌曲',
                                    style: textTheme.bodyMedium?.copyWith(
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        // 离线/首次打开无缓存时：歌单歌曲为空状态
                        if (!_isLoading &&
                            !_isMultiSelectMode &&
                            _songs.isEmpty)
                          SliverToBoxAdapter(
                            child: _buildEmptySongsHint(colorScheme, textTheme,
                              ),
                          ),
                      ],
                    ),

                    // ── A-Z 字母索引条（仅标题排序、非搜索/编辑/拖拽排序）──
                    if (_sortBy == PlaylistSongSort.title &&
                        _alphabetIndexBarEnabled &&
                        !_isSearching &&
                        !_isMultiSelectMode &&
                        _trackOrder == null &&
                        !kTvBuild)
                      Positioned(
                        right: 1,
                        top: kToolbarHeight + 8,
                        bottom: 0,
                        width: 20,
                        child: AlphabetIndexBar(
                          scrollController: _scrollController,
                          letters: _computeActiveLetters(),
                          bubbleBgColor: colorScheme.primaryContainer,
                          bubbleFgColor: colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
        return PopScope(
          canPop: !_isMultiSelectMode &&
              _trackOrder == null &&
              !_orderSaving &&
              !_isSearching,
          onPopInvokedWithResult: (didPop, _) {
            // 搜索态返回先退出搜索，不直接退出详情页。
            if (!didPop && _isSearching) _exitSearch();
            if (!didPop && _isMultiSelectMode) _exitMultiSelectMode();
            if (!didPop && _trackOrder != null) _cancelTrackOrder();
          },
          child: Scaffold(
            body: Stack(
              children: [
                SecondaryMiniPlayerHost(
                  child: kTvBuild
                      ? TvDetailSplitLayout(
                          rail: TvDetailHeroRail(
                            title: displayPlaylist.name,
                            kicker: widget.isAlbum
                                ? '专辑 · Album'
                                : '歌单 · Playlist',
                            metadata: _tvRailMetadata(displayPlaylist),
                            artworkUri: displayPlaylist.artworkUri,
                            songArtworkUris: [
                              for (final song in _songs.take(3))
                                song.artworkUri,
                            ],
                            description: displayPlaylist.description,
                            descriptionLabel: widget.isAlbum
                                ? '专辑介绍'
                                : '歌单介绍',
                            descriptionDebugLabel: widget.isAlbum
                                ? 'tv-album-description'
                                : 'tv-playlist-description',
                            toolbar: tvToolbar,
                            actions: tvActions,
                            onBack: () => Navigator.of(context).maybePop(),
                          ),
                          child: contentColumn,
                        )
                      : contentColumn,
                ),
                // M3E 撤销条（延迟提交型删除的撤销窗口）
                M3EUndoPillHost(request: _undoRequest),
                // 多选态 Vibrant 悬浮工具栏（非 TV）：已选 N 首 + 全选 / 宿主
                // 扩展动作（如私有批量下载）/ 删除 + 主操作「退出」；位置与
                // 本地音乐文件夹多选同口径（左右 16、底 = 手势条净空 + 12）。
                if (!kTvBuild && _isMultiSelectMode)
                  _buildMultiSelectToolbar(
                    colorScheme,
                    textTheme,
                    displayPlaylist,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// TV 左栏顶栏工具栏：把原右栏 AppBar actions 统一搬进左侧详情面板。
  Widget _buildTvRailToolbar(BuildContext context) {
    final showTrackOrder = !widget.isAlbum &&
        (widget.isUserCreated || widget.isDefaultFavorite) &&
        KugouApiClient().isLoggedIn &&
        _songs.isNotEmpty;
    final canSort = _songs.isNotEmpty && _trackOrder == null;
    final showCollect = !widget.isInMyFavorites && !widget.isUserCreated;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        if (showTrackOrder)
          TvDetailIconButton(
            icon: _trackOrder == null ? Icons.sort : Icons.check,
            tooltip: _sortBy != PlaylistSongSort.time
                ? '请先切换为歌单顺序'
                : _trackOrder == null
                    ? '自由排序'
                    : '完成排序',
            selected: _trackOrder != null,
            debugLabel: 'tv-playlist-free-sort',
            onSelect: _isLoading ||
                    _isMultiSelectMode ||
                    _orderSaving ||
                    _sortBy != PlaylistSongSort.time
                ? null
                : _trackOrder == null
                    ? _editTrackOrder
                    : _finishTrackOrder,
          ),
        if (canSort)
          TvDetailIconButton(
            icon: _isSearching ? Icons.close : Icons.search,
            tooltip: _isSearching ? '退出搜索' : '搜索',
            debugLabel: 'tv-playlist-search',
            focusNode: _searchButtonFocusNode,
            onSelect: _toggleSearch,
          ),
        if (canSort)
          TvDetailIconButton(
            icon: Icons.comment_outlined,
            tooltip: '评论',
            debugLabel: 'tv-playlist-comments',
            onSelect: () => _showCommentsSheet(context),
          ),
        if (canSort)
          TvDetailIconButton(
            icon: Icons.my_location,
            tooltip: '定位正在播放',
            debugLabel: 'tv-playlist-locate',
            onSelect: _scrollToPlayingSong,
          ),
        if (canSort && !widget.isAlbum && !widget.isUserCreated)
          TvDetailIconButton(
            icon: Icons.auto_awesome,
            tooltip: '相似歌单',
            debugLabel: 'tv-playlist-similar',
            onSelect: () => _showSimilarPlaylists(context),
          ),
        if (canSort)
          M3ESortButton<PlaylistSongSort>(
            glass: false,
            tvToolbarStyle: true,
            tooltip: '排序',
            panelWidth: showTrackOrder ? 268 : 220,
            icon: _sortAscending
                ? Icons.arrow_upward_rounded
                : Icons.arrow_downward_rounded,
            current: _sortBy,
            options: [
              (value: PlaylistSongSort.time, label: widget.isAlbum ? '专辑顺序' : '歌单顺序'),
              (value: PlaylistSongSort.title, label: '歌曲名称'),
              (value: PlaylistSongSort.artist, label: '歌手名'),
              (value: PlaylistSongSort.duration, label: '时长'),
              (value: PlaylistSongSort.playCount, label: '播放次数'),
              (value: PlaylistSongSort.lastPlayed, label: '最近播放'),
            ],
            onPicked: (value) {
              setState(() {
                _sortBy = value;
                _sortAscending = (widget.isAlbum && value == PlaylistSongSort.time) ||
                    !_descendingByDefault.contains(value);
                _invalidateDisplaySongs();
              });
              _saveSortPreference();
              _ensureSortData(_sortBy);
            },
            ascending: _sortAscending,
            onDirectionChanged: (ascending) {
              setState(() {
                _sortAscending = ascending;
                _invalidateDisplaySongs();
              });
              _saveSortPreference();
            },
          ),
        if (_songs.isNotEmpty && _trackOrder == null && showCollect)
          TvDetailIconButton(
            icon: _isCollected ? Icons.favorite : Icons.favorite_border,
            tooltip: _isCollected ? '取消收藏' : '收藏',
            selected: _isCollected,
            debugLabel: 'tv-playlist-collect',
            onSelect: _isCollected ? _uncollectPlaylist : _collectPlaylist,
          ),
      ],
    );
  }

  /// 顶栏 SliverAppBar：背景/标题依赖连续渐变进度 [fade]（量化 60 档），
  /// 由 `ValueListenableBuilder<double>` 在跨档时局部重建——滚动中绝大多数
  /// 帧零重建；背景用主页同款 alpha 渐变（surface.withValues(alpha: t)），
  /// 玻璃模式顶栏透明，让滚动内容从栏下透出供玻璃按钮折射。
  Widget _buildAppBar(
    BuildContext context,
    ColorScheme colorScheme,
    TextTheme textTheme,
    Playlist displayPlaylist,
    bool useBackgroundImage,
    double fade,
  ) {
    final showTrackOrder = !widget.isAlbum &&
        (widget.isUserCreated || widget.isDefaultFavorite) &&
        KugouApiClient().isLoggedIn && _songs.isNotEmpty;
    final bool glass = kLiquidGlassSupported && kLiquidGlassEnabled.value;
    final bool tv = kTvBuild;
    return SliverAppBar(
      primary: !tv,
      toolbarHeight: tv ? 8 : kToolbarHeight,
      expandedHeight: tv ? 8 : DetailPaneContent.headerHeight(context, 280),
      pinned: true,
      automaticallyImplyLeading: false,
      // 玻璃模式：顶栏透明，滚动内容从栏下透出供玻璃按钮折射；
      // 背景图模式恒透明透出壁纸；其余走主页同款 surface alpha 渐变
      // （不再 Color.lerp 中点发灰）。TV 右栏使用紧凑透明工具条，不重复页头。
      backgroundColor: tv
          ? Colors.transparent
          : glass || useBackgroundImage
          ? Colors.transparent
          : colorScheme.surface.withValues(alpha: fade),
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      // 保留完整头部（封面/渐变）：玻璃模式下它本身就是被折射的内容，
      // 不能被顶栏遮罩替换掉。TV 页头已移到左栏主视觉，右栏不重复渲染。
      flexibleSpace: tv
          ? null
          : _buildCachedFlexibleSpace(
              context,
              colorScheme,
              textTheme,
              displayPlaylist,
              useBackgroundImage,
            ),
      leading: tv ? null : glassBackLeading(context),
      // TV：顶栏按钮全部搬进左栏主视觉面板的工具栏，右栏不再保留顶栏操作，
      // 避免左右两块顶栏各自维护焦点与点击路径。
      actions: tv ? const <Widget>[] : [
        // 可选扩展：宿主注入的额外操作按钮（默认无）
        ...?PlaylistPage.extraAppBarActionsBuilder?.call(context),
        if (showTrackOrder)
          AppIconButton(
            tooltip: _sortBy != PlaylistSongSort.time
                ? '请先切换为歌单顺序'
                : _trackOrder == null ? '自由排序' : '完成排序',
            icon: Icon(
              _trackOrder == null ? Icons.sort : Icons.check,
              size: 20,
              color: _trackOrder == null ? null : colorScheme.primary,
            ),
            onPressed: _isLoading || _isMultiSelectMode || _orderSaving ||
                _sortBy != PlaylistSongSort.time
                ? null : _trackOrder == null ? _editTrackOrder : _finishTrackOrder,
          ),
        if (_songs.isNotEmpty && _trackOrder == null)
          AppIconButton(
            icon: Icon(_isSearching ? Icons.close : Icons.search),
            // a11y: 纯图标按钮缺 tooltip 时读屏只念「按钮」。
            tooltip: _isSearching ? '退出搜索' : '搜索',
            onPressed: _toggleSearch,
          ),
        if (_songs.isNotEmpty && _trackOrder == null)
          AppIconButton(
            icon: const Icon(Icons.comment_outlined),
            onPressed: () => _showCommentsSheet(context),
            tooltip: '评论',
          ),
        if (_songs.isNotEmpty && _trackOrder == null)
          AppIconButton(
            icon: const Icon(Icons.my_location),
            onPressed: _scrollToPlayingSong,
            tooltip: '定位正在播放',
          ),
        // 专辑详情（isAlbum）与用户自建歌单（isUserCreated）不展示相似歌单
        if (_songs.isNotEmpty &&
            !widget.isAlbum &&
            !widget.isUserCreated &&
            _trackOrder == null)
          AppIconButton(
            icon: const Icon(Icons.auto_awesome),
            onPressed: () => _showSimilarPlaylists(context),
            tooltip: '相似歌单',
          ),
        if (_songs.isNotEmpty && _trackOrder == null)
          M3ESortButton<PlaylistSongSort>(
            glass: glass,
            tooltip: '排序',
            // 新增自由排序时，高亮范围向左扩展一个按钮位。
            panelWidth: showTrackOrder ? 268 : 220,
            // 图标随升/降序切换（与本地音乐页一致）
            icon: _sortAscending
                ? Icons.arrow_upward_rounded
                : Icons.arrow_downward_rounded,
            current: _sortBy,
            options: [
              (value: PlaylistSongSort.time, label: widget.isAlbum ? '专辑顺序' : '歌单顺序'),
              (value: PlaylistSongSort.title, label: '歌曲名称'),
              (value: PlaylistSongSort.artist, label: '歌手名'),
              (value: PlaylistSongSort.duration, label: '时长'),
              (value: PlaylistSongSort.playCount, label: '播放次数'),
              (value: PlaylistSongSort.lastPlayed, label: '最近播放'),
            ],
            onPicked: (value) {
              setState(() {
                _sortBy = value;
                _sortAscending = (widget.isAlbum && value == PlaylistSongSort.time) ||
                    !_descendingByDefault.contains(value);
                _invalidateDisplaySongs();
              });
              _saveSortPreference();
              _ensureSortData(_sortBy);
            },
            ascending: _sortAscending,
            onDirectionChanged: (ascending) {
              setState(() {
                _sortAscending = ascending;
                _invalidateDisplaySongs();
              });
              _saveSortPreference();
            },
          ),
      ],
      // pinned 后顶栏标题：与背景同一渐变进度连续淡入（主页同款口径）。
      // TV 标题已在左栏，右栏不再重复。
      title: tv
          ? null
          : Opacity(
              opacity: fade,
              child: Text(
                displayPlaylist.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
    );
  }

  /// 左栏元数据：创建者 · 歌曲数 · 总时长（不新增网络请求，全部来自当前状态）。
  String _tvRailMetadata(Playlist displayPlaylist) {
    final parts = <String>[];
    final creator = displayPlaylist.creator?.trim();
    if (creator != null && creator.isNotEmpty) parts.add(creator);
    if (_isLoading) {
      parts.add('加载中…');
    } else if (_error != null && _songs.isEmpty) {
      parts.add('暂不可用');
    } else {
      parts.add('${_songs.length} 首');
      final total = _songs.fold(
        Duration.zero,
        (sum, song) => sum + song.duration,
      );
      if (total > Duration.zero) {
        final hours = total.inHours;
        final minutes = total.inMinutes.remainder(60);
        parts.add(
          hours > 0
              ? '约 $hours 小时 $minutes 分'
              : '约 ${total.inMinutes > 0 ? total.inMinutes : 1} 分钟',
        );
      }
    }
    return parts.join(' · ');
  }

  // ── flexibleSpace 实例缓存 ──
  // SliverAppBar 折叠状态翻转时重建，但 flexibleSpace 内容完全不依赖折叠
  // 状态/滚动 offset：缓存同一 widget 实例，父级 rebuild 时 updateChild 因
  // identical 跳过整棵子树重建（封面图、渐变、壁纸不再重复 build）；
  // RepaintBoundary 隔离重绘。
  Widget? _cachedFlexibleSpace;
  String? _cachedFsName;
  String? _cachedFsArtwork;
  String? _cachedFsCreator;
  int _cachedFsSongCount = -1;
  bool? _cachedFsUseBgImage;
  ColorScheme? _cachedFsColorScheme;

  Widget _buildCachedFlexibleSpace(
    BuildContext context,
    ColorScheme colorScheme,
    TextTheme textTheme,
    Playlist displayPlaylist,
    bool useBackgroundImage,
  ) {
    if (_cachedFlexibleSpace != null &&
        _cachedFsName == displayPlaylist.name &&
        _cachedFsArtwork == displayPlaylist.artworkUri &&
        _cachedFsCreator == displayPlaylist.creator &&
        _cachedFsSongCount == _songs.length &&
        _cachedFsUseBgImage == useBackgroundImage &&
        _cachedFsColorScheme == colorScheme) {
      return _cachedFlexibleSpace!;
    }
    _cachedFsName = displayPlaylist.name;
    _cachedFsArtwork = displayPlaylist.artworkUri;
    _cachedFsCreator = displayPlaylist.creator;
    _cachedFsSongCount = _songs.length;
    _cachedFsUseBgImage = useBackgroundImage;
    _cachedFsColorScheme = colorScheme;
    _cachedFlexibleSpace = RepaintBoundary(
      child: ClipRect(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // 折叠时 flexibleSpace 高度从 224px 缩到 0：封面随可用高度平滑
            // 缩放（140 → 0）而非固定 140 被视口上边界截断，同时不触发
            // RenderFlex overflowed；可用高度不足以容纳封面+文字时隐藏文字。
            // 可用高度需同时扣除 SafeArea 顶部 inset（状态栏）与 padding 上下 64，
            // 否则折叠过程中 coverSize 会按偏大的高度计算，超出 Row 真实可用高度
            // 触发 RenderFlex overflow（曾出现最多 12px 的下方溢出）。
            final safeTop = MediaQuery.paddingOf(context).top;
            final availH = (constraints.maxHeight - 64 - safeTop)
                .clamp(0.0, constraints.maxHeight);
            final coverSize = availH.clamp(0.0, 140.0);
            // 标题透明度连续映射：可用高度充足时全显示（1.0），折叠到阈值
            // 以下时淡出（0.0），实现平滑淡出而非折叠瞬间直接消失。
            final textOpacity = ((availH - 100) / 22).clamp(0.0, 1.0);
            return Stack(
              fit: StackFit.expand,
              children: [
                Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        // 开启壁纸时主题色渐变半透明（alpha 0.5）叠加在壁纸上：
                        // 主题色渐变可见且壁纸透出；未开启时实色渐变
                        useBackgroundImage
                            ? colorScheme.primaryContainer.withValues(
                                alpha: 0.35,
                              )
                            : colorScheme.primaryContainer,
                        // 底部渐变到透明：启用全局背景图（页面背景透明）时，
                        // 若此处仍是实色 surface 会与下方背景图形成接缝穿帮。
                        colorScheme.surface.withValues(alpha: 0),
                      ],
                    ),
                  ),
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.xl,
                        AppSpacing.xxxl,
                        AppSpacing.xl,
                        AppSpacing.lg,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          SizedBox(
                            width: coverSize,
                            height: coverSize,
                            child: PlaylistCoverHero(
                              tag: playlistCoverHeroTag(displayPlaylist.id),
                              radius: AppRadius.mdAll,
                              // 落位保持到真实封面拿到图片为止（信号来自下面那张图的
                              // imageBuilder，它只在图片加载完成后才被调用）。
                              destReady: _headerCoverReady,
                              child: displayPlaylist.artworkUri != null
                                  ? CachedNetworkImage(
                                      imageUrl: displayPlaylist.artworkUri!,
                                      memCacheWidth: 420,
                                      memCacheHeight: 420,
                                      // 兜底占位淡出默认 1s、**图片淡入默认 500ms**
                                      // （OctoImage 两个独立参数）。飞行层每挂一次航班
                                      // 都要新建一份封面元素：只要不是同帧同步命中缓存，
                                      // 它就会带着 500ms 的透明度爬坡——这就是「飞行途中/
                                      // 落位时暗一下」。共享元素过渡本身就是动画，占位与
                                      // 图片都不该再做渐变。
                                      fadeOutDuration: Duration.zero,
                                      fadeInDuration: Duration.zero,
                                      // 真实封面的就绪信号：imageBuilder 只在图片加载
                                      // 完成后被调用，此时占位图已经不会再出现了。
                                      imageBuilder: (context, provider) {
                                        if (!_headerCoverReady.value) {
                                          WidgetsBinding.instance
                                              .addPostFrameCallback((_) {
                                                if (mounted) {
                                                  _headerCoverReady.value = true;
                                                }
                                              });
                                        }
                                        // 与 CachedNetworkImage 内部同键（memCache
                                        // 会包一层 ResizeImage），不会多解码一份。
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
                                        color:
                                            colorScheme.surfaceContainerHighest,
                                        child: Icon(
                                          Icons.queue_music,
                                          size: 48,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                      errorWidget: (_, _, _) => Container(
                                        color:
                                            colorScheme.surfaceContainerHighest,
                                        child: Icon(
                                          Icons.queue_music,
                                          size: 48,
                                          color: colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    )
                                  : Container(
                                      color:
                                          colorScheme.surfaceContainerHighest,
                                      child: Icon(
                                        Icons.queue_music,
                                        size: 48,
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                            ),
                          ),
                          const Gap(AppSpacing.xl),
                          Expanded(
                            // 文字区可视高度随 availH 收缩：超出部分由 ClipRect
                            // 裁掉并配合淡出（opacity），封面缩小时不会残留文字
                            // 超出 Row 实际高度而触发 RenderFlex overflow（黄条）。
                            child: SizedBox(
                              height: availH,
                              child: Align(
                                alignment: Alignment.bottomLeft,
                                child: ClipRect(
                                  child: Opacity(
                                    opacity: textOpacity,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          displayPlaylist.name,
                                          maxLines: 2,
                                          overflow: TextOverflow.fade,
                                          style: textTheme.headlineSmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.bold,
                                              ),
                                        ),
                                        const Gap(AppSpacing.xs),
                                        Text(
                                          '${displayPlaylist.creator ?? ''} · ${_songs.length} 首',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: textTheme.labelMedium?.copyWith(
                                            color: colorScheme.onSurfaceVariant,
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
    );
    return _cachedFlexibleSpace!;
  }

  /// 离线时无缓存歌曲的空状态：仅展示歌单元数据，不显示错误页面。
  Widget _buildEmptySongsHint(ColorScheme colorScheme, TextTheme textTheme) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xxl),
      child: Column(
        children: [
          Icon(
            _error != null ? Icons.cloud_off_outlined : Icons.queue_music,
            size: 48,
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
          ),
          const Gap(AppSpacing.md),
          Text(
            _error != null ? '暂无缓存的歌曲' : '暂无歌曲',
            style: textTheme.titleMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          if (_error != null) ...[
            const Gap(AppSpacing.xs),
            Text(
              '联网后下拉刷新即可加载',
              style: textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const Gap(AppSpacing.md),
            FilledButton.tonal(
              onPressed: _fetchSongs,
              child: const Text('重新加载'),
            ),
          ],
        ],
      ),
    );
  }

  /// 加载失败顶部 banner：歌单元数据仍可看，不完全覆盖 UI。
  Widget _buildErrorBanner(
    BuildContext context,
    ColorScheme colorScheme,
    TextTheme textTheme,
  ) {
    return Material(
      color: colorScheme.errorContainer.withValues(alpha: 0.85),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: 10),
        child: Row(
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 18,
              color: colorScheme.onErrorContainer,
            ),
            const Gap(AppSpacing.sm),
            Expanded(
              child: Text(
                _error ?? '',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onErrorContainer,
                ),
              ),
            ),
            TextButton(
              onPressed: _fetchSongs,
              style: TextButton.styleFrom(
                foregroundColor: colorScheme.onErrorContainer,
              ),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  /// 列表不完整提示条：分页中途失败，当前展示的是部分歌曲，
  /// 排序结果也只覆盖已载部分；提供重新加载入口。
  Widget _buildIncompleteBanner(
    ColorScheme colorScheme,
    TextTheme textTheme,
  ) {
    return Material(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.9),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: 8),
        child: Row(
          children: [
            Icon(
              Icons.warning_amber_outlined,
              size: 16,
              color: colorScheme.onSurfaceVariant,
            ),
            const Gap(AppSpacing.sm),
            Expanded(
              child: Text(
                '歌单未加载完整，当前排序仅覆盖已载歌曲',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            TextButton(
              onPressed: _fetchSongs,
              child: const Text('重新加载'),
            ),
          ],
        ),
      ),
    );
  }

  /// 多选模式顶栏（仅 TV）：控件 / 全选 / 宿主扩展动作 / 删除。
  /// 遥控器不适合底部悬浮工具栏，TV 保留原顶栏路径；同一份扩展动作模型
  /// [PlaylistPage.extraMultiSelectActions] 在非 TV 进 Vibrant 浮栏。
  Widget _buildMultiSelectBar(ColorScheme colorScheme, TextTheme textTheme) {
    final selectedCount = _selectedSongIds.length;
    final totalCount = _displaySongs.length;
    final allSelected = selectedCount == totalCount && totalCount > 0;
    final extraActions =
        PlaylistPage.extraMultiSelectActions?.call(
          context,
          colorScheme,
          selectedCount,
          _songs.where((s) => _selectedSongIds.contains(s.id)).toList(),
        ) ??
        const <M3EFloatingToolbarAction>[];
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surface,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs, vertical: AppSpacing.xs),
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: _exitMultiSelectMode,
                tooltip: '退出选择',
              ),
              Expanded(
                child: Text(
                  '已选 $selectedCount 首',
                  style: textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                icon: Icon(allSelected ? Icons.deselect : Icons.select_all),
                onPressed: totalCount == 0 ? null : _toggleSelectAll,
                tooltip: allSelected ? '取消全选' : '全选',
              ),
              // 可选扩展：宿主注入的额外操作按钮（默认无）
              for (final action in extraActions)
                IconButton(
                  key: action.widgetKey,
                  icon: Icon(action.icon),
                  color: action.onPressed == null
                      ? null
                      : action.destructive
                      ? colorScheme.error
                      : colorScheme.primary,
                  onPressed: action.onPressed,
                  tooltip: action.tooltip,
                ),
              if (widget.isUserCreated)
                IconButton(
                  icon: Icon(
                    Icons.delete_outline,
                    color: selectedCount > 0 ? colorScheme.error : null,
                  ),
                  onPressed: selectedCount > 0 ? _deleteSelectedSongs : null,
                  tooltip: '删除',
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 多选模式顶部导航条（非 TV）：退出 + 歌单名。批量动作全部交给底部
  /// Vibrant 悬浮工具栏（[_buildMultiSelectToolbar]），顶栏只做身份与返回，
  /// 不再挤一排动作按钮。
  Widget _buildMultiSelectTopBar(
    ColorScheme colorScheme,
    TextTheme textTheme,
    Playlist displayPlaylist,
  ) {
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs,
          vertical: AppSpacing.xs,
        ),
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.close),
              onPressed: _exitMultiSelectMode,
              tooltip: '退出选择',
            ),
            Expanded(
              child: Text(
                displayPlaylist.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 多选态底部 Vibrant 悬浮工具栏（非 TV）：已选 N 首 + 全选 / 宿主扩展
  /// 动作 / 删除 + 主操作「退出」。玻璃开时由 [M3EFloatingToolbar] 内部换
  /// prism 玻璃胶囊与玻璃圆钮，不另写一套玻璃分支。
  Widget _buildMultiSelectToolbar(
    ColorScheme colorScheme,
    TextTheme textTheme,
    Playlist displayPlaylist,
  ) {
    final selectedCount = _selectedSongIds.length;
    final totalCount = _displaySongs.length;
    final allSelected = selectedCount == totalCount && totalCount > 0;
    final extraActions =
        PlaylistPage.extraMultiSelectActions?.call(
          context,
          colorScheme,
          selectedCount,
          _songs.where((s) => _selectedSongIds.contains(s.id)).toList(),
        ) ??
        const <M3EFloatingToolbarAction>[];
    return Positioned(
      left: AppSpacing.lg,
      right: AppSpacing.lg,
      bottom: MediaQuery.viewPaddingOf(context).bottom + AppSpacing.md,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: M3EFloatingToolbar(
            semanticLabel: '${displayPlaylist.name}，已选 $selectedCount 首',
            label: '已选 $selectedCount 首',
            primaryLabel: '退出',
            primaryIcon: Icons.close,
            primaryTooltip: '退出选择',
            primaryKey: const ValueKey('playlist-selection-exit'),
            onPrimary: _exitMultiSelectMode,
            actions: <M3EFloatingToolbarAction>[
              M3EFloatingToolbarAction(
                icon: allSelected ? Icons.deselect : Icons.select_all,
                tooltip: allSelected ? '取消全选' : '全选',
                widgetKey: const ValueKey('playlist-selection-select-all'),
                onPressed: totalCount == 0 ? null : _toggleSelectAll,
              ),
              ...extraActions,
              if (widget.isUserCreated)
                M3EFloatingToolbarAction(
                  icon: Icons.delete_outline,
                  tooltip: '删除',
                  destructive: true,
                  widgetKey: const ValueKey('playlist-selection-delete'),
                  onPressed: selectedCount > 0 ? _deleteSelectedSongs : null,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「相似歌单」底部弹窗内容：拉取 /playlist/similar 并展示相似歌单列表。
class _SimilarPlaylistsView extends StatefulWidget {
  final String gid;
  final ScrollController scrollController;
  final ColorScheme colorScheme;

  const _SimilarPlaylistsView({
    required this.gid,
    required this.scrollController,
    required this.colorScheme,
  });

  @override
  State<_SimilarPlaylistsView> createState() => _SimilarPlaylistsViewState();
}

class _SimilarPlaylistsViewState extends State<_SimilarPlaylistsView> {
  List<KugouPlaylistBrief> _playlists = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await KugouApiClient().getPlaylistSimilar(widget.gid);
      debugPrint('[SimilarPL] gid=${widget.gid} rawResult=${result}');
      final parsed = _parseSimilarList(result);
      debugPrint('[SimilarPL] parsed=${parsed.length}');
      if (parsed.isNotEmpty) {
        debugPrint(
          '[SimilarPL] first name=${parsed.first.name} id=${parsed.first.id} gid=${parsed.first.globalCollectionId}',
        );
      }
      if (!mounted) return;
      setState(() {
        _playlists = parsed;
        _loading = false;
      });
    } catch (e) {
      debugPrint('[SimilarPL] error=$e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '加载失败，请稍后重试';
      });
    }
  }

  /// 从 /playlist/similar 响应中自适应提取相似歌单列表。
  ///
  /// 实测返回结构：`data: [{ collection_list: [ { collection_name, flexible_cover,
  /// global_collection_id, heat, ... }, ... ] }]`，需先解 `collection_list`，
  /// 再用针对性的字段映射（而非 KugouPlaylistBrief.fromJson 的标准字段）。
  List<KugouPlaylistBrief> _parseSimilarList(Map<String, dynamic>? r) {
    if (r == null) return const [];
    final d = r['data'];
    List<dynamic> raw = const [];
    if (d is Map<String, dynamic>) {
      final list =
          d['collection_list'] ??
          d['list'] ??
          d['info'] ??
          d['songs'] ??
          d['data'];
      if (list is List) raw = list;
    } else if (d is List) {
      raw = d;
    }
    final out = <KugouPlaylistBrief>[];
    for (final e in raw) {
      if (e is! Map<String, dynamic>) continue;
      // 兼容 { collection_list: [...] } 的包装层
      final cl = e['collection_list'];
      if (cl is List) {
        for (final item in cl) {
          if (item is Map<String, dynamic>) {
            final b = _mapSimilarPlaylist(item);
            if (b != null) out.add(b);
          }
        }
      } else {
        final b = _mapSimilarPlaylist(e);
        if (b != null) out.add(b);
      }
    }
    return out;
  }

  /// 针对 /playlist/similar 单项字段的映射：collection_name / flexible_cover /
  /// global_collection_id / songs（数量）。
  KugouPlaylistBrief? _mapSimilarPlaylist(Map<String, dynamic> item) {
    final gid = (item['global_collection_id'] ?? item['gid'] ?? '').toString();
    if (gid.isEmpty) return null;
    final name =
        (item['collection_name'] ?? item['name'] ?? item['specialname'] ?? '')
            .toString()
            .replaceAll(RegExp(r'<[^>]*>'), '')
            .trim();
    if (name.isEmpty) return null;
    int songCount = 0;
    final songs = item['songs'];
    if (songs is List) songCount = songs.length;
    return KugouPlaylistBrief(
      id: gid,
      name: name,
      coverUrl: _resolveSimilarCover(
        item['flexible_cover'] ??
            item['cover'] ??
            item['imgurl'] ??
            item['sizable_cover'],
      ),
      songCount: songCount,
      globalCollectionId: gid,
    );
  }

  /// 封面 URL：处理 `//` 协议相对路径与 `{size}` 占位符。
  String? _resolveSimilarCover(dynamic v) {
    if (v == null) return null;
    var s = v.toString();
    if (s.isEmpty) return null;
    if (s.startsWith('//')) s = 'https:$s';
    return resolveArtworkUriForPlatform(s, fallbackSize: 200);
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = widget.colorScheme;
    return Column(
      children: [
        // 拖动手柄
        Container(
          margin: const EdgeInsets.only(top: AppSpacing.md),
          width: 40,
          height: 4,
          decoration: BoxDecoration(
            color: cs.onSurfaceVariant.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        // 标题栏
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.md),
          child: Row(
            children: [
              Icon(Icons.auto_awesome, size: 20, color: cs.onSurfaceVariant),
              const Gap(AppSpacing.sm),
              Text(
                '相似歌单',
                style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.close, size: 20),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.3)),
        Expanded(child: _buildBody(cs, tt)),
      ],
    );
  }

  Widget _buildBody(ColorScheme cs, TextTheme tt) {
    if (_loading) return const Center(child: M3ELoadingIndicator());
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.error_outline,
              size: 48,
              color: cs.onSurfaceVariant.withValues(alpha: 0.4),
            ),
            const Gap(AppSpacing.sm),
            Text(
              _error!,
              style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
            const Gap(AppSpacing.sm),
            TextButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    if (_playlists.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.queue_music,
              size: 48,
              color: cs.onSurfaceVariant.withValues(alpha: 0.4),
            ),
            const Gap(AppSpacing.sm),
            Text(
              '暂无相似歌单',
              style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        ),
      );
    }
    // Hero tag 唯一性防护：相似歌单来自服务端，可能出现重复 id；
    // 只给每个 id 的首次出现挂 Hero（重复 tag 会在转场收集阶段抛 FlutterError）。
    final firstIndexById = <String, int>{};
    for (var i = 0; i < _playlists.length; i++) {
      firstIndexById.putIfAbsent(
        _playlists[i].globalCollectionId ?? _playlists[i].id,
        () => i,
      );
    }
    return ListView.builder(
      controller: widget.scrollController,
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      itemCount: _playlists.length,
      itemBuilder: (context, i) {
        final pl = _playlists[i];
        final cleanName = pl.name.replaceAll(RegExp(r'<[^>]*>'), '');
        return ListTile(
          leading: SizedBox(
            width: 48,
            height: 48,
            child: PlaylistCoverHero(
              tag: firstIndexById[pl.globalCollectionId ?? pl.id] == i
                  ? playlistCoverHeroTag(pl.globalCollectionId ?? pl.id)
                  : playlistCoverHeroTag(
                      'dup-${pl.globalCollectionId ?? pl.id}-$i'),
              radius: AppRadius.smAll,
              child: pl.coverUrl != null
                  ? CachedNetworkImage(
                      imageUrl: pl.coverUrl!,
                      fit: BoxFit.cover,
                      errorWidget: (_, _, _) => _coverPlaceholder(cs),
                    )
                  : _coverPlaceholder(cs),
            ),
          ),
          title: Text(cleanName, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: pl.songCount > 0 ? Text('${pl.songCount} 首歌曲') : null,
          onTap: () {
            final target = pl.toPlaylist();
            if (isDesktopLayout(context)|| DetailPaneContent.isTwoPaneOf(context)) {
              // 桌面双栏：在详情 pane 内前进到相似歌单，浏览器式前进/后退接管；
              // 不在 pane 作用域时 openDetail 自动回落为中央 Navigator push。
              AdaptiveNav.openDetail(
                context,
                (_) => PlaylistPage(playlist: target),
              );
            } else {
              // 手机：保留「替换当前歌单」语义，避免相似歌单链式堆栈。
              // 先取 navigator 再 pop，避免 pop 后使用已销毁的 context。
              final navigator = Navigator.of(context);
              navigator.pop();
              navigator.push(
                MaterialPageRoute(
                  builder: (_) => PlaylistPage(playlist: target),
                ),
              );
            }
          },
        );
      },
    );
  }

  Widget _coverPlaceholder(ColorScheme cs) {
    return Container(
      color: cs.surfaceContainerHighest,
      child: const Center(child: Icon(Icons.queue_music, color: Colors.grey)),
    );
  }
}
