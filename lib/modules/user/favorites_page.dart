import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart' hide M3EPullToRefreshIndicator;
import '../../widgets/m3e_pull_to_refresh_fixed.dart';
import '../../widgets/md3_pull_to_refresh.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/build_flags.dart';
import '../../core/services/player_frame_driver.dart';
import '../../core/layout/adaptive_content_grid.dart';
import '../../core/layout/glass_dock_raise.dart';
import '../../core/layout/adaptive_navigator.dart';
import '../../core/layout/page_layout.dart';
import '../../core/layout/page_title_alignment.dart';
import '../../core/remote/tv_reorder.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_text_context_menu.dart';
import '../../core/utils/app_toast.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_dialog.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/glass/glass_tab_bar.dart';
import '../../widgets/glass_floating_header.dart';
import '../../data/repositories/favorite_lists_cache.dart';
import '../../data/repositories/settings_repository.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/playlist_collection_notifier.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../utils/playlist_write_payload.dart';
import '../../widgets/app_empty_state.dart';
import '../../widgets/playlist_cover_hero.dart';
import '../artist/artist_detail_page.dart';
import 'playlist_edit_dialog.dart';
import '../playlist/playlist_page.dart';
import '../playlist/playlist_songs_loader.dart';
import 'import_playlist_page.dart';
import 'playlist_cover_morph.dart';
import 'widgets/offline_banner.dart';
import '../../widgets/scroll_aware_app_bar.dart';

/// 毛玻璃态收藏页页签条高度（`Tab(height: 52)` 的 Material 页签条）。
///
/// 与 `GlassTabBar.preferredSize`（非玻璃 kTextTabBarHeight = 48）不同：
/// 实际 Material TabBar 的 tab 高度是 52，放进 `AppBar.bottom` 必须按真实
/// 高度给 `PreferredSize` 并同步到内容顶部内衬，否则页签条与列表对不齐。
const double _kFavoritesTabBarHeight = 52;

class FavoritesPage extends StatefulWidget {
  const FavoritesPage({super.key});

  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  /// 页签是否随滚动收起（上滑滚走、下滑回顶再出现）。
  bool _tabsCollapsed = false;

  // 歌单
  List<KugouPlaylistBrief> _playlists = [];
  bool _isLoadingPlaylists = true;
  int _playlistPage = 1;
  bool _hasMorePlaylists = true;
  bool _isLoadingMorePlaylists = false;
  static const int _playlistPageSize = 30;

  // 专辑
  List<KugouPlaylistBrief> _albums = [];
  bool _isLoadingAlbums = true;

  // 歌手
  List<Map<String, dynamic>> _artists = [];
  bool _isLoadingArtists = true;

  // 上次成功同步时间（用于 banner 文字与 cache 同步时间）
  DateTime? _lastSyncTime;

  // 网络状态主动探测定时器：兜底用于"用户什么操作都不做、但服务端被关"
  // 的场景。dio 拦截器本身会在任意请求失败时即时更新
  // KugouApiClient.networkReachable，这里只兜底"长时间没有任何 dio 调用"。
  Timer? _networkProbeTimer;
  PlaylistCollectionNotifier? _playlistCollectionNotifier;

  // 分组折叠状态
  bool _createdExpanded = true;
  bool _collectedExpanded = true;

  // 分组手动排序：拖拽产生的歌单 ID 顺序列表（key=globalCollectionId ?? id）。
  // 空列表表示未手动排序，退回默认顺序/「最近点击」。
  List<String> _createdManualOrder = [];
  List<String> _collectedManualOrder = [];

  // 排序模式：0=无分组在排序，1=「我创建的歌单」，2=「我收藏的歌单」。
  // 进入后分组标题右侧按钮变为「完成」，列表项可长按拖拽调整顺序。
  int _reorderingGroup = 0;

  // 拖拽产生的顺序尚未同步到云端（`/playlist/sort`）。退出排序模式时消费一次。
  // 两组各自独立置脏/消费：分组排序是逐组退出的，全局脏标记会让后退出的一组
  // 被先退出的一组连带吞掉（云端停在旧顺序）。
  bool _createdSortDirty = false;
  bool _collectedSortDirty = false;

  // 歌单访问排序：歌单 ID → 最后访问时间戳（毫秒）
  // 点击歌单后记录时间，列表按最近访问排序（最近访问的排最前）
  Map<String, int> _playlistAccessOrder = {};
  static const _accessOrderKey = 'playlist_access_order';

  // 是否按「最近点击」排序（设置页可开关，默认关闭）
  final SettingsRepository _settingsRepository = SettingsRepository();
  bool _sortByLatestClick = false;

  // 管理模式（批量选择）
  bool _isManaging = false;
  // _managingTab 记录当前批量管理的是哪个 tab（0=歌单, 1=专辑），
  // AppBar 删除按钮按此分发到对应的批量删除逻辑。
  int _managingTab = 0;
  final Set<int> _selectedIndices = {};

  /// 顶栏渐变 ScrollController：与 ScrollAwareAppBar 共享
  ///
  /// `keepScrollOffset: false` —— 关闭跨重建的位置恢复。TabBarView 切换
  /// tab 时非活动 tab 的 ListView 会被 PageView 销毁/重建，默认的
  /// `keepScrollOffset = true` 会让重建后的 ListView 恢复旧 offset，
  /// `extentBefore > 0` 致 M3E 下拉条件（extentBefore == 0）不满足、
  /// 歌单 tab 无法下拉刷新；专辑/歌手 tab 用临时 controller 不受影响。
  final ScrollController _scrollController = ScrollController(keepScrollOffset: false);

  /// 「我喜欢」歌单动态封面：解析出的（歌单接口第一首）专辑封面 URL，
  /// 持久化到 SharedPreferences，离线启动仍可显示（见改版计划四）。
  /// App 内最新点红心的歌由 FavoritesProvider 实时优先，二者都缺失时
  /// 回退歌单接口自带封面。
  String? _myFavoriteCoverUrl;
  static const String _kMyFavoriteCoverKey = 'fav_my_favorite_cover_v1';
  bool _resolvingMyFavoriteCover = false;

  /// 正在「点击封面一键播放」的歌单行下标：封面上显示进度并防重复点击。
  final Set<int> _coverPlayingIndices = {};

  // —— 歌单封面预览态（页面级单选） ——
  // 空闲封面单击进入预览（遮罩+小三角，3 秒超时退回），再次单击触发一键播放；
  // 点击其他封面时预览转移。key 与 [_playlistKey] 同口径。
  String? _previewPlaylistId;
  Timer? _previewTimer;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(_onTabChanged);
    // 立即探测一次网络 + 每 30 秒兜底探测（dio 拦截器会同步更新
    // KugouApiClient.networkReachable，banner 自动跟随）。
    unawaited(_probeNetwork());
    _networkProbeTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => unawaited(_probeNetwork()),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 先 await 缓存就位（避免 dio 失败先于 SharedPreferences 读到 cache，
      // 导致 banner 在 cache 显示后才被清掉，闪烁）。
      await _loadCachedData();
      await _loadAccessOrder();
      _sortByLatestClick = await _settingsRepository
          .getSortCollectedByLatestClick();
      _createdManualOrder = await _settingsRepository.getCreatedPlaylistOrder();
      _collectedManualOrder = await _settingsRepository
          .getCollectedPlaylistOrder();
      if (!mounted) return;
      setState(() {});
      _loadAllData();
      final notifier = context.read<PlaylistCollectionNotifier>();
      _playlistCollectionNotifier = notifier;
      notifier.addListener(_onCollectionChanged);
    });
  }

  /// 歌单在排序持久化中的稳定 key（与 _playlistAccessOrder 同口径）。
  String _playlistKey(KugouPlaylistBrief p) => p.globalCollectionId ?? p.id;

  /// 轻量级网络探测：用 /server/now 接口。结果通过 dio 拦截器自动
  /// 反映到 KugouApiClient.networkReachable。
  Future<void> _probeNetwork() async {
    try {
      await KugouApiClient().getServerNow();
    } catch (_) {
      // 忽略：dio 拦截器已经处理网络状态
    }
  }

  @override
  void dispose() {
    // 排序模式下直接离开页面（返回/切 tab）时补一次云端同步：
    // 否则用户拖完顺序就退出，云端永远停在旧顺序，下次启动又会拉回来覆盖本地。
    // 不 await（dispose 不能异步），失败路径已由 mounted 守卫挡住 toast。
    // 卸载页面时兜底补发尚未同步的组（当前仍在排序模式的那组）。
    if (_reorderingGroup == 1 && _createdSortDirty) {
      // ignore: discarded_futures
      _syncPlaylistOrderToCloud(1);
    } else if (_reorderingGroup == 2 && _collectedSortDirty) {
      // ignore: discarded_futures
      _syncPlaylistOrderToCloud(2);
    }
    _networkProbeTimer?.cancel();
    _previewTimer?.cancel();
    _playlistCollectionNotifier?.removeListener(_onCollectionChanged);
    _playlistCollectionNotifier = null;
    _tabController.removeListener(_onTabChanged);
    _tabController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// 从本地缓存读取上次同步的歌单/专辑/歌手与同步时间，立即渲染。
  /// 不抛异常；任何失败都视为无缓存。
  Future<void> _loadCachedData() async {
    try {
      final cachedPlaylists = await FavoriteListsCache.readPlaylists();
      final cachedAlbums = await FavoriteListsCache.readAlbums();
      final cachedArtists = await FavoriteListsCache.readArtists();
      final lastSync = await FavoriteListsCache.readLastSyncTime();
      // 「我喜欢」缓存封面：离线启动即可显示最近解析出的专辑封面
      String? cachedCover;
      try {
        final prefs = await SharedPreferences.getInstance();
        cachedCover = prefs.getString(_kMyFavoriteCoverKey);
      } catch (_) {}
      if (!mounted) return;
      final hasAny =
          cachedPlaylists.isNotEmpty ||
          cachedAlbums.isNotEmpty ||
          cachedArtists.isNotEmpty;
      if (hasAny) {
        setState(() {
          _playlists = cachedPlaylists;
          _albums = cachedAlbums;
          _artists = cachedArtists;
          _lastSyncTime = lastSync;
          _myFavoriteCoverUrl = cachedCover;
          _isLoadingPlaylists = false;
          _isLoadingAlbums = false;
          _isLoadingArtists = false;
        });
      } else {
        setState(() {
          _lastSyncTime = lastSync;
          _myFavoriteCoverUrl = cachedCover;
        });
      }
    } catch (_) {
      // 缓存读取失败，忽略
    }
  }

  void _onCollectionChanged() {
    if (!mounted || _reorderingGroup != 0) return;
    _loadPlaylists(forceNoCache: true);
    _loadAlbums(noCache: true);
    // 歌单/专辑/歌手收藏变更都走这个 notifier，歌手列表也要一并刷新
    _loadArtists(noCache: true);
  }

  /// 加载歌单访问排序记录
  Future<void> _loadAccessOrder() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_accessOrderKey);
      if (raw != null && raw.isNotEmpty) {
        final parts = raw.split(',');
        final map = <String, int>{};
        for (final part in parts) {
          final kv = part.split(':');
          if (kv.length == 2) {
            final ts = int.tryParse(kv[1]);
            if (ts != null) map[kv[0]] = ts;
          }
        }
        _playlistAccessOrder = map;
      }
    } catch (_) {}
  }

  /// 记录歌单访问时间戳并持久化
  Future<void> _recordPlaylistAccess(KugouPlaylistBrief playlist) async {
    final key = playlist.globalCollectionId ?? playlist.id;
    final now = DateTime.now().millisecondsSinceEpoch;
    _playlistAccessOrder[key] = now;
    setState(() {});
    try {
      final prefs = await SharedPreferences.getInstance();
      final parts = _playlistAccessOrder.entries
          .map((e) => '${e.key}:${e.value}')
          .join(',');
      await prefs.setString(_accessOrderKey, parts);
    } catch (_) {}
  }

  Future<void> _loadAllData() async {
    // 全部走 noCache：绕过本地代理 apicache，收藏/取消收藏后
    // 进入页面即可看到最新数据（否则需手动下拉或重启 App 才生效）
    await Future.wait([
      _loadPlaylists(forceNoCache: true, showLoading: false),
      _loadAlbums(noCache: true, showLoading: false),
      _loadArtists(noCache: true, showLoading: false),
    ]);
    // 歌单就位后解析「我喜欢」动态封面（不阻塞主加载）
    unawaited(_resolveMyFavoriteCover());
  }

  /// 找到收藏页里的「我喜欢」默认歌单（name == 我喜欢）。
  KugouPlaylistBrief? get _myFavoritePlaylist {
    for (final p in _playlists) {
      if (p.name == '我喜欢') return p;
    }
    return null;
  }

  /// 解析「我喜欢」动态封面：取服务端 sort 顺序的第一首带封面的歌，
  /// 写入 SharedPreferences 供离线启动显示。
  /// App 内最新红心由 FavoritesProvider 在 tile 里实时优先（最新在前）。
  /// 纯旁路刷新，失败静默，不阻塞任何收藏操作。
  Future<void> _resolveMyFavoriteCover() async {
    if (_resolvingMyFavoriteCover) return;
    final playlist = _myFavoritePlaylist;
    if (playlist == null) return;
    _resolvingMyFavoriteCover = true;
    try {
      final p = playlist.toPlaylist();
      // 复用歌单加载器：缓存优先，缓存为空再拉网络（同详情页接口/缓存）
      var songs = await PlaylistSongsLoader.readCached(
        p,
        isInMyFavorites: true,
      );
      if (songs.isEmpty) {
        if (!mounted) return;
        final r = await PlaylistSongsLoader.fetch(context, p);
        songs = r.songs;
      }
      // 不按响应数组顺序猜测；加载器已按服务端 sort 排列。
      String? cover;
      for (final s in songs) {
        final art = s.artworkUri;
        if (art != null && art.isNotEmpty) {
          cover = art;
          break;
        }
      }
      if (cover == null || cover == _myFavoriteCoverUrl) return;
      if (mounted) setState(() => _myFavoriteCoverUrl = cover);
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_kMyFavoriteCoverKey, cover);
      } catch (_) {}
    } catch (_) {
      // 忽略：封面解析失败继续用歌单自带封面
    } finally {
      _resolvingMyFavoriteCover = false;
    }
  }

  /// 点击歌单行左侧封面：加载该歌单并从第一首开始播放（改版计划四）。
  /// 复用歌单加载器（缓存优先），加载中封面显示进度并防重复点击；
  /// 失败保留原队列并提示，不进入空播放。
  Future<void> _playPlaylistFromCover(
    KugouPlaylistBrief playlist,
    int index,
  ) async {
    if (_coverPlayingIndices.contains(index)) return; // 防重复点击
    setState(() => _coverPlayingIndices.add(index));
    try {
      final p = playlist.toPlaylist();
      var songs = await PlaylistSongsLoader.readCached(
        p,
        isInMyFavorites: true,
      );
      if (songs.isEmpty) {
        if (!mounted) return;
        final r = await PlaylistSongsLoader.fetch(context, p);
        songs = r.songs;
      }
      if (!mounted) return;
      if (songs.isEmpty) {
        showToast('歌单加载失败，请检查网络后重试', long: true);
        return;
      }
      await _recordPlaylistAccess(playlist);
      if (!mounted) return;
      // 「我喜欢」按服务端 sort 播放；其余歌单保留原有封面倒序播放行为。
      final ordered = playlist.name == '我喜欢'
          ? songs
          : songs.reversed.toList();
      // 只等到队列构建完成即释放进度环，不等整条 URL 解析/播放链
      // （playOnlinePlaylist 内部自带 try/catch，失败时会链式 next()，
      //  若在此 await 整条链，进度环会长期不消失 → 一直转圈）。
      unawaited(
        context.read<PlayerProvider>().playOnlinePlaylist(
          ordered,
          0,
          // 整单播放入口：标记队列来源歌单（与 _playlistKey 同口径），
          // 封面 overlay 据此进入播放/暂停态。
          playingSourcePlaylistId: playlist.globalCollectionId ?? playlist.id,
        ),
      );
      showToast('开始播放「${playlist.name}」');
    } catch (_) {
      if (mounted) showToast('歌单加载失败，请检查网络后重试', long: true);
    } finally {
      if (mounted) {
        setState(() => _coverPlayingIndices.remove(index));
      } else {
        _coverPlayingIndices.remove(index);
      }
    }
  }

  /// 歌单封面单击（空闲/预览/播放/暂停四态入口，改版计划四）：
  /// - 队列来源=该歌单：播放中→暂停、暂停中→恢复（不动来源标记）；
  /// - 已处预览态：触发一键播放，预览态清除、让位加载进度环；
  /// - 空闲：进入预览态（3 秒超时自动退回）。
  void _onPlaylistCoverTap(KugouPlaylistBrief playlist, int index) {
    final key = _playlistKey(playlist);
    final player = context.read<PlayerProvider>();
    if (player.playingSourcePlaylistId == key) {
      if (player.isPlaying) {
        unawaited(player.pause());
      } else {
        unawaited(player.resume());
      }
      return;
    }
    if (_previewPlaylistId == key) {
      _clearPlaylistCoverPreview();
      unawaited(_playPlaylistFromCover(playlist, index));
      return;
    }
    _showPlaylistCoverPreview(playlist);
  }

  /// 进入/转移封面预览态：3 秒无操作自动退回空闲。
  void _showPlaylistCoverPreview(KugouPlaylistBrief playlist) {
    final key = _playlistKey(playlist);
    _previewTimer?.cancel();
    if (_previewPlaylistId != key) {
      setState(() => _previewPlaylistId = key);
    }
    _previewTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      setState(() => _previewPlaylistId = null);
    });
  }

  /// 清除封面预览态（触发播放等场景）。
  void _clearPlaylistCoverPreview() {
    _previewTimer?.cancel();
    _previewTimer = null;
    if (_previewPlaylistId != null) {
      setState(() => _previewPlaylistId = null);
    }
  }

  String? get _currentUserId => KugouApiClient().userid;

  bool _isCreated(KugouPlaylistBrief p) {
    final uid = _currentUserId;
    if (uid == null) return false;
    if (p.listCreateUserid != null && p.listCreateUserid!.isNotEmpty) {
      return p.listCreateUserid == uid;
    }
    if (p.type == 0 && p.source != 2) return true;
    if (p.name == '我喜欢' || p.name == '默认收藏') return true;
    if (p.type == 1 || p.source == 2) return false;
    return false;
  }

  int _getAccessTime(KugouPlaylistBrief p) =>
      _playlistAccessOrder[p.globalCollectionId ?? p.id] ?? 0;

  /// 对分组列表应用排序：手动拖拽顺序（manualOrder）优先，
  /// 未列入手动顺序的歌单排在最后且保持相对顺序；
  /// 无手动顺序时退回「最近点击」排序逻辑（_sortByLatestClick）。
  void _applySort(List<KugouPlaylistBrief> list, List<String> manualOrder) {
    if (manualOrder.isNotEmpty) {
      final rank = <String, int>{
        for (var i = 0; i < manualOrder.length; i++) manualOrder[i]: i,
      };
      final originalIndex = <String, int>{
        for (var i = 0; i < list.length; i++) _playlistKey(list[i]): i,
      };
      list.sort((a, b) {
        final fallbackA = manualOrder.length + (originalIndex[_playlistKey(a)] ?? 0);
        final fallbackB = manualOrder.length + (originalIndex[_playlistKey(b)] ?? 0);
        return (rank[_playlistKey(a)] ?? fallbackA).compareTo(
          rank[_playlistKey(b)] ?? fallbackB,
        );
      });
    } else if (_sortByLatestClick) {
      list.sort((a, b) => _getAccessTime(b).compareTo(_getAccessTime(a)));
    }
  }

  List<KugouPlaylistBrief> get _createdPlaylists {
    final list = _playlists.where(_isCreated).toList();
    _applySort(list, _createdManualOrder);
    return list;
  }

  List<KugouPlaylistBrief> get _collectedPlaylists {
    final list = _playlists.where((p) => !_isCreated(p)).toList();
    _applySort(list, _collectedManualOrder);
    return list;
  }

  /// 分组拖拽排序回调：更新内存顺序并立即持久化。
  /// [newIndex] 已由拖拽回调换算为移除后的插入位置，无需再修正。
  ///
  /// 这里**只写本地**并置脏标记：拖拽过程中每移动一格都会回调，逐次发请求会把
  /// 服务端打满。真正的云端同步在退出排序模式（或页面销毁）时由
  /// [_syncPlaylistOrderToCloud] 发一次。
  void _reorderGroup(int group, int oldIndex, int newIndex) {
    // getter 返回的是已排序的新列表副本，可直接原地调整
    final list = group == 1 ? _createdPlaylists : _collectedPlaylists;
    final item = list.removeAt(oldIndex);
    list.insert(newIndex, item);
    final order = list.map(_playlistKey).toList();
    setState(() {
      if (group == 1) {
        _createdManualOrder = order;
        _createdSortDirty = true;
      } else {
        _collectedManualOrder = order;
        _collectedSortDirty = true;
      }
    });
    if (group == 1) {
      _settingsRepository.setCreatedPlaylistOrder(order);
    } else {
      _settingsRepository.setCollectedPlaylistOrder(order);
    }
  }

  /// 排序按钮：点击进入该分组的自由排序模式，再次点击（✓）退出。
  ///
  /// 退出时把该组的顺序同步到云端（`/playlist/sort`）。进入时不发请求。
  void _toggleReorderingGroup(int group) {
    final leaving = _reorderingGroup == group;
    setState(
      () => _reorderingGroup = leaving ? 0 : group,
    );
    if (leaving) _syncPlaylistOrderToCloud(group);
  }

  /// 把分组的当前顺序同步到云端（`/playlist/sort`）。
  ///
  /// group 1（我创建的歌单）→ type 0；group 2（我收藏的歌单）→ type 1。
  /// 两类的 sort 各自从 0 开始独立编号（上游如此约定，混编会互相覆盖）。
  ///
  /// 失败不撤回本地顺序：本地顺序才是用户刚操作过的意图，云端下次同步会再提交一次。
  Future<void> _syncPlaylistOrderToCloud(int group) async {
    final dirty = group == 1 ? _createdSortDirty : _collectedSortDirty;
    if (!dirty) return;
    final api = KugouApiClient();
    if (!api.isLoggedIn) return;

    final playlists = group == 1 ? _createdPlaylists : _collectedPlaylists;
    final entries = buildPlaylistSortEntries(playlists, type: group == 1 ? 0 : 1);
    final data = buildListSortData(entries);
    if (data.isEmpty) return;

    // 消费本组脏标记：本次是「退出排序模式」这次机会，后续无改动不必重复提交
    if (group == 1) {
      _createdSortDirty = false;
    } else {
      _collectedSortDirty = false;
    }

    final result = await api.sortPlaylists(
      data,
      totalVer: api.lastKnownPlaylistTotalVer,
    );
    if (!mounted) return;
    final ok = result != null &&
        (result['status'] == 1 || result['error_code'] == 0);
    if (!ok) {
      debugPrint('[PlaylistSort] 同步失败 data=$data result=$result');
      showToast('排序同步失败，本地顺序已保留', long: true);
    }
  }

  // ==================== 数据加载 ====================

  Future<Map<String, dynamic>?>? _collectionsRequest;

  Future<Map<String, dynamic>?> _fetchCollections({required bool noCache}) {
    final pending = _collectionsRequest;
    if (pending != null) return pending;
    final request = KugouApiClient().getAllUserPlaylists(noCache: noCache);
    _collectionsRequest = request;
    return request.whenComplete(() {
      if (identical(_collectionsRequest, request)) _collectionsRequest = null;
    });
  }

  Future<void> _loadPlaylists({
    bool forceNoCache = false,
    bool showLoading = true,
  }) async {
    // 排序模式下禁止刷新，避免拖动中列表被重建
    if (_reorderingGroup != 0) return;
    if (!mounted) return;
    // 重置分页状态
    _playlistPage = 1;
    _hasMorePlaylists = false;
    // 刷新时重新读取「最近点击排序」开关，使设置改动无需重启即可生效
    _sortByLatestClick = await _settingsRepository
        .getSortCollectedByLatestClick();
    if (!mounted) return;
    if (showLoading) setState(() => _isLoadingPlaylists = true);

    try {
      final result = await _fetchCollections(
        noCache: forceNoCache,
      );
      if (!mounted) return;
      if (_reorderingGroup != 0) return;

      // KugouApiClient._get 在网络/服务异常时返回 null（吞了 DioException），
      // 不抛异常。把 null 视为离线信号。
      if (result == null) {
        setState(() {
          _isLoadingPlaylists = false;
        });
        return;
      }

      final data = result['data'];
      List<dynamic>? list;
      if (data is List) {
        list = data;
      } else if (data is Map<String, dynamic>) {
        list = data['info'] as List<dynamic>?;
        list ??= data['list'] as List<dynamic>?;
      }

      if (list != null) {
        final filtered = list!
            .where((e) {
              final json = e as Map<String, dynamic>;
              final type = int.tryParse('${json['type']}') ?? 0;
              final source = int.tryParse('${json['source']}') ?? 0;
              if (type == 1 && source == 2) return false;
              return true;
            })
            .map((e) => KugouPlaylistBrief.fromJson(e as Map<String, dynamic>))
            .toList();
        final now = DateTime.now();
        // 已按原始列表拉完所有页，不再依赖过滤后的滚动高度触发加载。
        _hasMorePlaylists = false;
        setState(() {
          _playlists = filtered;
          _isLoadingPlaylists = false;
          _lastSyncTime = now;
        });
        // 写入本地缓存（异步，不阻塞 UI）
        FavoriteListsCache.savePlaylists(filtered);
        FavoriteListsCache.saveLastSyncTime(now);
        return;
      }
      // API 返回 200 但 data 列表为空（合法空状态，非网络问题）
      _hasMorePlaylists = false;
      setState(() {
        _isLoadingPlaylists = false;
      });
    } catch (e) {
      debugPrint('[FavoritesSync] 歌单同步失败，保留旧缓存: $e');
      if (mounted) {
        setState(() {
          _isLoadingPlaylists = false;
        });
      }
    }
  }

  /// 加载更多歌单（分页追加）
  Future<void> _loadMorePlaylists() async {
    // 排序模式下禁止追加加载，避免拖动中列表变化
    if (_reorderingGroup != 0) return;
    if (!_hasMorePlaylists || _isLoadingMorePlaylists || !mounted) return;
    setState(() => _isLoadingMorePlaylists = true);

    try {
      final api = KugouApiClient();
      final nextPage = _playlistPage + 1;
      final result = await api.getUserPlaylist(
        page: nextPage,
        pagesize: _playlistPageSize,
      );
      if (!mounted) return;

      if (result == null) {
        setState(() => _isLoadingMorePlaylists = false);
        return;
      }

      final data = result['data'];
      List<dynamic>? list;
      if (data is List) {
        list = data;
      } else if (data is Map<String, dynamic>) {
        list = data['info'] as List<dynamic>?;
        list ??= data['list'] as List<dynamic>?;
      }

      if (list != null && list.isNotEmpty) {
        final filtered = list!
            .where((e) {
              final json = e as Map<String, dynamic>;
              final type = json['type'] as int? ?? 0;
              final source = json['source'] as int? ?? 0;
              if (type == 1 && source == 2) return false;
              return true;
            })
            .map((e) => KugouPlaylistBrief.fromJson(e as Map<String, dynamic>))
            .toList();
        _playlistPage = nextPage;
        _hasMorePlaylists = list!.length >= _playlistPageSize;
        setState(() {
          _playlists.addAll(filtered);
          _isLoadingMorePlaylists = false;
        });
        // 更新本地缓存
        FavoriteListsCache.savePlaylists(_playlists);
      } else {
        _hasMorePlaylists = false;
        setState(() => _isLoadingMorePlaylists = false);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoadingMorePlaylists = false);
      }
    }
  }

  Future<void> _loadAlbums({bool noCache = false, bool showLoading = true}) async {
    if (!mounted) return;
    if (showLoading) setState(() => _isLoadingAlbums = true);

    try {
      final result = await _fetchCollections(noCache: noCache);
      if (!mounted) return;

      if (result == null) {
        setState(() {
          _isLoadingAlbums = false;
        });
        return;
      }

      final data = result['data'];
      List<dynamic>? list;
      if (data is List) {
        list = data;
      } else if (data is Map<String, dynamic>) {
        list = data['info'] as List<dynamic>?;
        list ??= data['list'] as List<dynamic>?;
      }

      if (list != null) {
        final albums = list!
            .where((e) {
              final json = e as Map<String, dynamic>;
              final type = int.tryParse('${json['type']}') ?? 0;
              final source = int.tryParse('${json['source']}') ?? 0;
              return type == 1 && source == 2;
            })
            .map((e) => KugouPlaylistBrief.fromJson(e as Map<String, dynamic>))
            .toList();
        final now = DateTime.now();
        setState(() {
          _albums = albums;
          _isLoadingAlbums = false;
          _lastSyncTime = now;
        });
        FavoriteListsCache.saveAlbums(albums);
        FavoriteListsCache.saveLastSyncTime(now);
        return;
      }
      setState(() => _isLoadingAlbums = false);
    } catch (e) {
      debugPrint('[FavoritesSync] 专辑同步失败，保留旧缓存: $e');
      if (mounted) {
        setState(() {
          _isLoadingAlbums = false;
        });
      }
    }
  }

  Future<void> _loadArtists({bool noCache = false, bool showLoading = true}) async {
    if (!mounted) return;
    if (showLoading) setState(() => _isLoadingArtists = true);

    try {
      final api = KugouApiClient();
      final result = await api.getAllUserFollow(noCache: noCache);
      if (!mounted) return;

      if (result == null) {
        setState(() {
          _isLoadingArtists = false;
        });
        return;
      }

      final data = result['data'];
      List<dynamic>? list;

      // API 返回格式: {data: {total: N, lists: [...]}}
      if (data is Map<String, dynamic>) {
        list = data['lists'] as List<dynamic>?;
        list ??= data['info'] as List<dynamic>?;
        list ??= data['list'] as List<dynamic>?;
        list ??= data['fans'] as List<dynamic>?;
      } else if (data is List) {
        list = data;
      }

      if (list != null) {
        final artists = list!.map((e) => e as Map<String, dynamic>).toList();
        final now = DateTime.now();
        setState(() {
          _artists = artists;
          _isLoadingArtists = false;
          _lastSyncTime = now;
        });
        FavoriteListsCache.saveArtists(artists);
        FavoriteListsCache.saveLastSyncTime(now);
        return;
      }
      setState(() {
        _isLoadingArtists = false;
      });
    } catch (e) {
      debugPrint('[Follow] Error: $e');
      if (mounted) {
        setState(() {
          _isLoadingArtists = false;
        });
      }
    }
  }

  // ==================== 歌单操作 ====================

  /// 打开「编辑歌单」页；有改动返回时刷新列表（名称/封面都会变）。
  ///
  /// totalVer 用**列表级**全局版本 [KugouApiClient.lastKnownPlaylistTotalVer]
  /// （`/user/playlist` 响应的 `data.total_ver`）：v4 modify_list 的乐观锁是
  /// 整个歌单列表的版本（kugou_sdk 实网口径，2026-10-14 本机探针验证
  /// pre_total_ver=119 → total_ver=120），不是 brief 里逐条的 `list_ver`。
  /// 打开「编辑歌单」弹窗；有改动返回时刷新列表（名称/封面都会变）。
  ///
  /// totalVer 用**列表级**全局版本 [KugouApiClient.lastKnownPlaylistTotalVer]
  /// （`/user/playlist` 响应的 `data.total_ver`）：v4 modify_list 的乐观锁是
  /// 整个歌单列表的版本，不是 brief 里逐条的 `list_ver`。
  ///
  /// 编辑模式里的编辑笔只出现在自建歌单封面上，故 type 固定 0（自建）。
  Future<void> _showEditPlaylistDialog(KugouPlaylistBrief playlist) async {
    final api = KugouApiClient();
    if (!api.isLoggedIn) {
      showToast('请先登录', long: true);
      return;
    }
    final changed = await showEditPlaylistDialog(
      context,
      playlist: playlist.toPlaylist(),
      totalVer: api.lastKnownPlaylistTotalVer,
      type: 0,
    );
    if (changed && mounted) {
      _loadPlaylists(forceNoCache: true, showLoading: false);
    }
  }

  /// 打开「导入外部歌单」功能页；导入成功返回后刷新歌单列表。
  Future<void> _openImportPlaylistPage() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const ImportPlaylistPage()),
    );
    if (changed == true && mounted) {
      _loadPlaylists(forceNoCache: true);
    }
  }

  /// 新建歌单对话框（名称 + 是否隐私）。
  ///
  /// `is_pri` 只在**创建**歌单时生效（参考 `module/playlist_add.js:21-23`：只有
  /// `type === 0` 才把 `is_pri` 写进 dataMap），故这里不做持久化记忆，
  /// 每次新建都默认公开。
  Future<void> _showCreatePlaylistDialog() async {
    final api = KugouApiClient();
    // 未登录时上游必然失败，提前拦下比发一次注定失败的请求更清楚
    if (!api.isLoggedIn) {
      showToast('请先登录', long: true);
      return;
    }

    // controller 由 [_CreatePlaylistDialog] 的 State 持有：弹窗路由退出动画
    // 期间 TextField 仍在逐帧重建，若由调用方在 showDialog 返回后立即
    // dispose，动画帧会访问已释放的 controller 抛断言，被全局兜底顶成
    // 「此处内容加载出错」（2026-10-15 回归测试钉住，取消/创建两条路径都中）。
    final result = await showDialog<_CreatePlaylistResult>(
      context: context,
      builder: (ctx) => const _CreatePlaylistDialog(),
    );

    if (result == null || result.name.isEmpty) return;

    final response = await api.createPlaylist(
      result.name,
      isPri: result.isPrivate ? 1 : 0,
    );
    if (!mounted) return;

    // 现状无条件刷新，把失败也当成成功。这里按 status / error_code 判定，
    // 失败时把上游 msg 透出来（如「歌单名称已存在」）。
    final ok = response != null &&
        (response['status'] == 1 || response['error_code'] == 0);
    if (!ok) {
      final msg = response?['msg']?.toString();
      showToast(
        (msg != null && msg.isNotEmpty) ? msg : '创建歌单失败，请稍后重试',
        long: true,
      );
      return;
    }

    showToast(result.isPrivate ? '已创建隐私歌单「${result.name}」' : '已创建歌单「${result.name}」');
    _loadPlaylists(forceNoCache: true);
  }

  void _enterManageMode(int tab) {
    setState(() {
      _isManaging = true;
      _managingTab = tab;
      _selectedIndices.clear();
    });
  }

  void _exitManageMode() {
    setState(() {
      _isManaging = false;
      _managingTab = 0;
      _selectedIndices.clear();
    });
  }

  /// tab 切换完成后重建页签选中态，并自动退出批量管理模式（避免歌单/专辑选中错位）
  void _onTabChanged() {
    if (_tabController.indexIsChanging) return;
    if (_isManaging) {
      _exitManageMode(); // 内部已 setState
    } else if (mounted) {
      setState(() {}); // 页签移入 body 后由父页重建选中态
    }
  }

  Future<void> _deleteSelectedPlaylists() async {
    if (_selectedIndices.isEmpty) return;

    final confirm = await showGlassConfirmDialog(
      context: context,
      title: '确认删除',
      content: '确定要删除选中的 ${_selectedIndices.length} 个歌单吗？',
      confirmText: '删除',
      destructive: true,
    );

    if (confirm != true) return;

    final api = KugouApiClient();
    var okCount = 0;
    var failCount = 0;
    for (final index in _selectedIndices) {
      if (index < 0 || index >= _playlists.length) {
        failCount++;
        continue;
      }
      final playlist = _playlists[index];
      final listId = playlist.listId;
      if (listId.isEmpty) {
        failCount++;
        continue;
      }
      // type 语义（与 JS playlist_del.js 及歌单详情页/专辑页一致）：
      //   type=1 删除自己创建的歌单，type=0 取消收藏别人的歌单。
      // 检查删除结果：status==1 或 error_code==0 视为成功，失败不再静默。
      final type = _isCreated(playlist) ? 1 : 0;
      final r = await api.deletePlaylist(listId, type: type);
      debugPrint(
        '[DeletePlaylist] listid=$listId type=$type result=$r',
      );
      if (r?['status'] == 1 || r?['error_code'] == 0) {
        okCount++;
      } else {
        failCount++;
      }
    }

    _exitManageMode();
    _loadPlaylists(forceNoCache: true);

    // 删除结果用 toast 提示。
    if (mounted) {
      final msg = failCount == 0
          ? '成功删除 $okCount 个歌单'
          : okCount > 0
              ? '成功删除 $okCount 个，$failCount 个失败'
              : '删除失败，请稍后重试';
      showToast(msg, long: true);
    }
  }

  Future<void> _deleteSelectedAlbums() async {
    if (_selectedIndices.isEmpty) return;

    final confirm = await showGlassConfirmDialog(
      context: context,
      title: '确认删除',
      content: '确定要删除选中的 ${_selectedIndices.length} 个专辑吗？',
      confirmText: '删除',
      destructive: true,
    );

    if (confirm != true) return;

    final api = KugouApiClient();
    var okCount = 0;
    var failCount = 0;
    for (final index in _selectedIndices) {
      if (index < 0 || index >= _albums.length) {
        failCount++;
        continue;
      }
      final album = _albums[index];
      final listId = album.listId;
      if (listId.isEmpty) {
        failCount++;
        continue;
      }
      // 专辑都是「收藏别人的」，取消收藏固定用 type=0（与专辑详情页一致）。
      final r = await api.deletePlaylist(listId, type: 0);
      debugPrint(
        '[DeleteAlbum] listid=$listId type=0 result=$r',
      );
      if (r?['status'] == 1 || r?['error_code'] == 0) {
        okCount++;
      } else {
        failCount++;
      }
    }

    _exitManageMode();
    _loadAlbums(noCache: true);

    // 删除结果用 toast 提示。
    if (mounted) {
      final msg = failCount == 0
          ? '成功删除 $okCount 个专辑'
          : okCount > 0
              ? '成功删除 $okCount 个，$failCount 个失败'
              : '删除失败，请稍后重试';
      showToast(msg, long: true);
    }
  }

  // ==================== UI构建 ====================

  /// 页签条：从原 AppBar.bottom 原样提取，参数全部保留。
  Widget _buildTabStrip(TextTheme textTheme) {
    return GlassTabBar(
      labels: const ['歌单', '专辑', '歌手'],
      selectedIndex: _tabController.index,
      // 横滑时父页不一定重绘，指示器交给组件自己跟 controller 走。
      indexAnimation: _tabController.animation,
      indexOf: () => _tabController.index,
      onSelect: (index) => _tabController.animateTo(index),
      materialBuilder: () => TabBar(
        controller: _tabController,
        // 图标与文字都比顶栏标题小一档；分组标题（_GroupSection）再小一档
        labelStyle: textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: textTheme.labelMedium,
        labelPadding: const EdgeInsets.symmetric(
          vertical: AppSpacing.xxs,
        ),
        tabs: const [
          Tab(
            height: 52,
            icon: Icon(Icons.queue_music, size: 18),
            text: '歌单',
          ),
          Tab(
            height: 52,
            icon: Icon(Icons.album, size: 18),
            text: '专辑',
          ),
          Tab(
            height: 52,
            icon: Icon(Icons.person, size: 18),
            text: '歌手',
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final bool glass = glassAppBarFloats();
    final bool frost = !glass && frostAppBarFloats(context);
    final bool floats = glass || frost;
    // TV 主壳顶栏 tab 已标明「收藏」，非批量管理模式下去掉「我的收藏」大字行，
    // 保留下方歌单/专辑/歌手分段条（直接走非浮层 body 结构，不留顶部空白）。
    final suppressTvAppBar = kTvBuild && !_isManaging;
    // 批量管理模式下拦截系统返回：退出管理模式而非退出 App
    return PopScope(
      canPop: !_isManaging,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _exitManageMode();
      },
      child: Scaffold(
        // 玻璃 / 毛玻璃模式：body 延伸到顶栏下，页签后面的列表内容才能透出
        // 玻璃 / 被毛玻璃栏采样。
        extendBodyBehindAppBar: !suppressTvAppBar && floats,
        // 五件套统一走 [glassAppBar]。
        appBar: suppressTvAppBar
            ? null
            : glassAppBar(
          context,
          leading: kTvBuild ? null : glassBackLeading(context),
          maskHeight: glass ? glassAppBarMaskHeight(context) : null,
          // 统一对齐规则：作为底部导航栏一级页面时左对齐，被 push 成二级页面时居中
          centerTitle: centerPageTitle(context, tabId: 'favorites'),
          toolbarHeight: kTvBuild ? 44 : null,
          title: kTvBuild
              ? const SizedBox.shrink()
              : Text(
                  '我的收藏',
                  style:
                      textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
          // 毛玻璃态页签条进顶栏（AppBar.bottom），整条页签连指示器一起坐在
          // 顶栏的模糊背景上——不再像液态玻璃那样把透明页签浮在列表上方。
          bottom: frost
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(_kFavoritesTabBarHeight),
                  child: _buildTabStrip(textTheme),
                )
              : null,
          actions: [
            // 新建/导入/排序等常规操作已收敛到歌单分组头右侧的 ⋯ 弹层，
            // 这里只在批量管理模式下保留删除按钮。
            if (_isManaging)
              AppIconButton(
                icon: const Icon(Icons.delete),
                // a11y: 批量管理的删除图标缺名字。
                tooltip: '删除所选',
                onPressed: _managingTab == 1
                    ? _deleteSelectedAlbums
                    : _deleteSelectedPlaylists,
              ),
          ],
        ),
        body: NotificationListener<ScrollNotification>(
          // 只看纵向滚动：TabBarView 横滑切 tab 的 PageView 滚动要放过。
          onNotification: _onVerticalScroll,
          // 液态玻璃态：可折叠页签与离线横幅做浮层头部；毛玻璃态：页签已进
          // 顶栏，浮层只留离线横幅；其余态保持原「占位头部 + Expanded 列表」。
          child: suppressTvAppBar
              ? _buildMaterialBody(textTheme)
              : glass
              ? _buildGlassBody(textTheme)
              : frost
              ? _buildFrostBody(textTheme)
              : _buildMaterialBody(textTheme),
        ),
      ),
    );
  }

  /// 上下滚动的折叠判定（滞回防抖，形状与改造前逐字一致）。
  bool _onVerticalScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    final double pixels = notification.metrics.pixels;
    // 滞回：>120 才收起、<20 才展开，中间区不动，避免临界抖动。
    // 只在目标态与当前态不同时 setState，禁止每帧重建。
    if (pixels > 120 && !_tabsCollapsed) {
      setState(() => _tabsCollapsed = true);
    } else if (pixels < 20 && _tabsCollapsed) {
      setState(() => _tabsCollapsed = false);
    }
    return false; // 继续冒泡，下拉刷新等组件仍依赖该通知
  }

  /// 玻璃态 body：页签条 + 离线横幅是**浮层**，列表视口铺到 y=0 从它背后滚过。
  ///
  /// 页签若在 `Column` 里占位，列表只能从页签下方才开始，页签胶囊背后永远是
  /// 空白页面底 —— 玻璃读起来就是一块实色（真机反馈「页签底下无法透过内容」，
  /// 与云盘页 / 设置页同一条教训）。让位由 [GlassFloatingHeader] 按**实测**
  /// 头部高度经 `MediaQuery.padding.top` 注入，收起页签时自动收缩。
  Widget _buildGlassBody(TextTheme textTheme) {
    return ContentWidth(
      child: GlassFloatingHeader(
        // 内衬必须在**页面 context** 求值：Scaffold 会给 body 注入
        // `removeTopPadding` 的 MediaQuery，body 内读 viewPadding.top 恒为 0。
        topInset: glassTopContentInset(context),
        header: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildCollapsibleTabStrip(textTheme),
            _buildOfflineBanner(),
          ],
        ),
        child: Builder(
          builder: (inner) {
            // 让位值来自组件写进 MediaQuery.padding.top 的「内衬 + 实测头部高」。
            // **必须显式读**：三处列表都自带 padding（底部要叠系统净空与胶囊
            // 避让），ScrollView 一旦收到非 null padding 就不再消费 MediaQuery。
            final double top = MediaQuery.paddingOf(inner).top;
            return TabBarView(
              controller: _tabController,
              physics: const NeverScrollableScrollPhysics(), // 横滑切一级页，子页签点按钮选择
              children: [
                _buildPlaylistsTab(top),
                _buildAlbumsTab(top),
                _buildArtistsTab(top),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 毛玻璃态 body：页签条已进顶栏（`AppBar.bottom`），这里只剩可能出现的离线
/// 横幅做浮层头部；列表顶部内衬 = 状态栏 + 工具栏 + 页签条高（由顶栏的
/// 毛玻璃背景整块覆盖），滚动时内容从整条毛玻璃顶栏背后穿过。
  Widget _buildFrostBody(TextTheme textTheme) {
    return ContentWidth(
      child: GlassFloatingHeader(
        topInset: glassTopContentInset(
          context,
          bottomBarHeight: _kFavoritesTabBarHeight,
        ),
        header: _buildOfflineBanner(),
        child: Builder(
          builder: (inner) {
            final double top = MediaQuery.paddingOf(inner).top;
            return TabBarView(
              controller: _tabController,
              physics: const NeverScrollableScrollPhysics(), // 横滑切一级页，子页签点按钮选择
              children: [
                _buildPlaylistsTab(top),
                _buildAlbumsTab(top),
                _buildArtistsTab(top),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 非玻璃态 body：改造前的结构原样保留（顶部内衬恒 0、头部占位）。
  Widget _buildMaterialBody(TextTheme textTheme) {
    return Column(
      children: [
        // 可折叠页签：与下方 TabBarView 同走 ContentWidth，保证胶囊
        // 与列表内容左右基线一致。收起时高度归 0，Expanded 自动长高。
        ContentWidth(child: _buildCollapsibleTabStrip(textTheme)),
        _buildOfflineBanner(),
        Expanded(
          // 大屏限宽：桌面/平板把 1936px 的窗口铺满会让单行拉到 1700px，
          // 行尾图标被甩到最右、视线横跨整屏（用户反馈「不够高级」的
          // 主要来源之一）。与其它页面同走 ContentWidth（92% 居中，
          // 手机端无变化），只做限宽、不改任何行结构或交互。
          child: ContentWidth(
            child: TabBarView(
              controller: _tabController,
              physics: const NeverScrollableScrollPhysics(), // 横滑切一级页，子页签点按钮选择
              children: [
                _buildPlaylistsTab(0),
                _buildAlbumsTab(0),
                _buildArtistsTab(0),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 可折叠页签条（收起时高度归 0，AnimatedSize 过渡）。
  Widget _buildCollapsibleTabStrip(TextTheme textTheme) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeInOut,
      clipBehavior: Clip.hardEdge,
      alignment: Alignment.topCenter,
      child: _tabsCollapsed
          ? const SizedBox(width: double.infinity)
          : SizedBox(
              width: double.infinity,
              child: _buildTabStrip(textTheme),
            ),
    );
  }

  /// 离线横幅：监听 dio 拦截器维护的全局网络状态，任意请求失败即显示。
  Widget _buildOfflineBanner() {
    return ValueListenableBuilder<bool>(
      valueListenable: KugouApiClient.networkReachable,
      builder: (context, reachable, _) {
        if (reachable) return const SizedBox.shrink();
        return OfflineBanner(
          lastSyncTime: _lastSyncTime,
          onRetry: _retryFromBanner,
        );
      },
    );
  }

  /// banner 上的"点击重试"：强制无缓存拉一遍三个 tab。
  /// banner 显示与否已由 dio 拦截器维护的 networkReachable 决定，
  /// 这里无需手动 setState _isOffline。
  Future<void> _retryFromBanner() async {
    await Future.wait([
      _loadPlaylists(forceNoCache: true),
      _loadAlbums(noCache: true),
      _loadArtists(noCache: true),
    ]);
  }

  // ==================== 歌单Tab ====================

  /// [topInset]：列表顶部让位。玻璃态由 [GlassFloatingHeader] 注入的
  /// 「内衬 + 实测头部高」，非玻璃态为 0（页签在列表上方占位）。
  Widget _buildPlaylistsTab(double topInset) {
    if (_isLoadingPlaylists) {
      return const Center(child: M3ELoadingIndicator());
    }

    if (_playlists.isEmpty) {
      // 空态统一走 AppEmptyState（图标 48 + titleMedium + bodySmall，全站同一契约）；
      // 空列表时分组标题不渲染，这里保留新建歌单入口作引导
      return AppEmptyState(
        icon: Icons.queue_music,
        title: '还没有歌单',
        subtitle: '去发现页找找喜欢的歌单吧',
        action: FilledButton.tonalIcon(
          onPressed: _showCreatePlaylistDialog,
          icon: const Icon(Icons.add),
          label: const Text('新建歌单'),
        ),
      );
    }

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollEndNotification &&
            notification.metrics.maxScrollExtent > 0 &&
            notification.metrics.pixels >=
                notification.metrics.maxScrollExtent - 200) {
          _loadMorePlaylists();
        }
        return false;
      },
      child: M3EPullToRefreshIndicator(
        onRefresh: () => _loadPlaylists(forceNoCache: true, showLoading: false),
        child: ListView(
          controller: _scrollController,
          // 内容不满一屏时也能下拉（M3EPullToRefreshIndicator 依赖 overscroll）
          physics: const AlwaysScrollableScrollPhysics(),
          // 底部叠加系统手势条（小横条）高度，避免末项被压住；
          // 顶部内衬让内容能滚到页签后面（玻璃态由浮层注入，非玻璃态为 0）。
          padding: EdgeInsets.only(
            top: topInset + AppSpacing.sm,
            bottom: AppSpacing.sm +
                MediaQuery.paddingOf(context).bottom +
                floatingPlayerBottomAvoidance(context),
          ),
          children: [
            // 分组标题常驻（即使暂无自建歌单），保证分组操作入口始终可达
            _GroupSection(
              title: '我创建的歌单',
              expanded: _createdExpanded,
              onToggle: () =>
                  setState(() => _createdExpanded = !_createdExpanded),
              playlists: _createdPlaylists,
              reordering: _reorderingGroup == 1,
              onReorder: (oldIndex, newIndex) =>
                  _reorderGroup(1, oldIndex, newIndex),
              keyFor: _playlistKey,
              onBuildTile: (playlist) =>
                  _buildPlaylistTile(playlist, _playlists.indexOf(playlist)),
              // 新建/导入/排序/批量管理收进 ⋯ 弹层：分组头只留一个操作点，
              // 该组进入排序模式时原位变 ✓ 退出按钮
              trailing: _isManaging ? null : _buildGroupTrailing(1),
            ),
            if (_collectedPlaylists.isNotEmpty)
              _GroupSection(
                title: '我收藏的歌单',
                expanded: _collectedExpanded,
                onToggle: () =>
                    setState(() => _collectedExpanded = !_collectedExpanded),
                playlists: _collectedPlaylists,
                reordering: _reorderingGroup == 2,
                onReorder: (oldIndex, newIndex) =>
                    _reorderGroup(2, oldIndex, newIndex),
                keyFor: _playlistKey,
                onBuildTile: (playlist) =>
                    _buildPlaylistTile(playlist, _playlists.indexOf(playlist)),
                trailing: _isManaging ? null : _buildGroupTrailing(2),
              ),
            // 底部加载更多指示器
            if (_isLoadingMorePlaylists)
              const Padding(
                padding: EdgeInsets.all(AppSpacing.lg),
                child: Center(child: M3ELoadingIndicator()),
              )
            else if (!_hasMorePlaylists &&
                _playlists.length > _playlistPageSize)
              Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Center(
                  child: Text(
                    '没有更多了',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 分组头 trailing：常规态只留一个 ⋯（导入/新建/排序/批量管理收进弹层，
  /// 页面不再摆一排按钮）；该组处于排序模式时原位变 ✓，点击退出排序
  /// （退出语义与旧排序按钮一致：同步该组顺序到云端）。
  Widget _buildGroupTrailing(int group) {
    final cs = Theme.of(context).colorScheme;
    if (_reorderingGroup == group) {
      return IconButton(
        icon: Icon(Icons.check, size: 20, color: cs.primary),
        visualDensity: VisualDensity.compact,
        tooltip: '完成排序',
        onPressed: () => _toggleReorderingGroup(group),
      );
    }
    return IconButton(
      icon: const Icon(Icons.more_horiz, size: 20),
      visualDensity: VisualDensity.compact,
      tooltip: '更多操作',
      onPressed: () => _showPlaylistGroupActions(group),
    );
  }

  /// 打开分组操作底部弹层：分组头原外露的 导入/新建/排序 按钮收敛于此。
  ///
  /// 容器结构照抄 user_center_page 的「账号管理」面板（本模块弹层标准范例）。
  /// 走 [showGlassM3EModalSheet]：玻璃开换成 prism 玻璃托盘（拖拽把手 / 玻璃
  /// 遮罩 / 圆角 / 底部净空由该层统一承担），玻璃关逐参数回落原
  /// `showM3EModalBottomSheet`，两态下本函数的内容结构完全一致。
  Future<void> _showPlaylistGroupActions(int group) async {
    final created = group == 1;
    final count = created
        ? _createdPlaylists.length
        : _collectedPlaylists.length;
    await showGlassM3EModalSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
      builder: (sheetCtx) {
        final cs = Theme.of(sheetCtx).colorScheme;
        final tt = Theme.of(sheetCtx).textTheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              0,
              AppSpacing.lg,
              AppSpacing.lg,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(sheetCtx).size.height * 0.7,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        created ? '我创建的歌单' : '我收藏的歌单',
                        style: tt.titleMedium,
                      ),
                      const Spacer(),
                      Text(
                        '$count 个歌单',
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  const Gap(AppSpacing.sm),
                  const Divider(height: 1),
                  // m3e 弹层链路插入的是 material_ui 的同名 Material，
                  // 内层 ListTile 必须自带一层透明 Material
                  // （同 cloud_upload_queue_sheet.dart 的处理）。
                  Material(
                    type: MaterialType.transparency,
                    child: Column(
                      children: [
                        if (created) ...[
                          _groupActionRow(
                            sheetCtx,
                            Icons.add,
                            '新建歌单',
                            _showCreatePlaylistDialog,
                          ),
                          _groupActionRow(
                            sheetCtx,
                            Icons.input,
                            '导入外部歌单',
                            _openImportPlaylistPage,
                          ),
                        ],
                        _groupActionRow(
                          sheetCtx,
                          Icons.sort,
                          '手动排序',
                          () => _toggleReorderingGroup(group),
                        ),
                        _groupActionRow(
                          sheetCtx,
                          Icons.checklist,
                          '批量管理',
                          () => _enterManageMode(0),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 弹层菜单行：先关弹层再执行动作（沿用 song_list_item 弹层菜单的模式）。
  /// TV 包 DpadFocusable 保证遥控可达（触屏路径零变化，模式同
  /// library_page 的 _tvSheetRow）。
  Widget _groupActionRow(
    BuildContext sheetCtx,
    IconData icon,
    String label,
    VoidCallback action,
  ) {
    void run() {
      Navigator.pop(sheetCtx, true);
      action();
    }

    final row = ListTile(
      leading: Icon(
        icon,
        color: Theme.of(sheetCtx).colorScheme.onSurfaceVariant,
      ),
      title: Text(label),
      onTap: run,
    );
    if (!kTvBuild) return row;
    return DpadFocusable(onSelect: run, enabled: true, child: row);
  }

  /// 52×52 圆角封面图（含占位/错误兜底）。
  Widget _coverImage(String? url, ColorScheme cs) {
    final placeholder = Container(
      color: cs.surfaceContainerHighest,
      child: Icon(Icons.queue_music, size: 24, color: cs.onSurfaceVariant),
    );
    if (url == null || url.isEmpty) return placeholder;
    return CachedNetworkImage(
      imageUrl: url,
      memCacheWidth: 156,
      memCacheHeight: 156,
      fit: BoxFit.cover,
      // 这份封面会被歌单连贯过渡的飞行层拿去画（`PlaylistCoverHero` 的来源端内容）：
      // OctoImage 默认「图片淡入 500ms + 占位淡出 1s」，飞行层每次都是新建元素，
      // 只要不是同帧同步命中缓存就会带着透明度爬坡 → 飞行途中「暗一下」。
      // 共享元素过渡本身就是动画，这里不再叠加渐变。
      fadeInDuration: Duration.zero,
      fadeOutDuration: Duration.zero,
      placeholder: (_, _) => placeholder,
      errorWidget: (_, _, _) => placeholder,
    );
  }

  /// 歌单行左侧封面：点击直接从第一首播放（改版计划四）；加载中显示进度环。
  /// 「我喜欢」歌单动态封面 = App 内最新红心歌曲专辑封面（FavoritesProvider
  /// 实时优先），回退解析缓存 [_myFavoriteCoverUrl]，再回退歌单自带封面。
  Widget _buildPlaylistCover(
    KugouPlaylistBrief playlist,
    int index,
    ColorScheme cs,
  ) {
    final isMyFavorite = playlist.name == '我喜欢';
    final reordering = _isCreated(playlist)
        ? _reorderingGroup == 1
        : _reorderingGroup == 2;
    final loading = _coverPlayingIndices.contains(index);

    final Widget cover = isMyFavorite
        ? Selector<FavoritesProvider, String?>(
            // FavoritesProvider.favorites 本地点红心按新增时间**倒序**（最新在前，
            // toggleFavorite insert(0)），取 first 即最新收藏。封面随最新红心实时更新。
            selector: (_, fav) => fav.favorites.isNotEmpty
                ? fav.favorites.first.artworkUri
                : null,
            builder: (context, newestArt, _) {
              final url = (newestArt != null && newestArt.isNotEmpty)
                  ? newestArt
                  : (_myFavoriteCoverUrl ?? playlist.coverUrl);
              return _coverImage(url, cs);
            },
          )
        : _coverImage(playlist.coverUrl, cs);

    final clipped = ClipRRect(
      borderRadius: AppRadius.smAll,
      child: SizedBox(
        width: 52,
        height: 52,
        child: Stack(
          fit: StackFit.expand,
          children: [
            PlaylistCoverHero(
              tag: playlistCoverHeroTag(
                playlist.globalCollectionId ?? playlist.id,
              ),
              radius: AppRadius.smAll,
              child: cover,
            ),
            // 封面状态机 overlay（空闲/预览/播放/暂停/加载，改版计划四）：
            // 原右下角常驻圆徽角标已删除，统一由 overlay 表达。
            // 只订阅「来源歌单 + 播放中」两个低频字段（Selector 值不变不重建），
            // 不走整页 setState。整体不吃命中：包 IgnorePointer，点击仍落到封面。
            Selector<PlayerProvider, (String?, bool)>(
              selector: (_, p) => (p.playingSourcePlaylistId, p.isPlaying),
              builder: (context, snap, _) {
                final key = playlist.globalCollectionId ?? playlist.id;
                return _PlaylistCoverOverlay(
                  playlistKey: key,
                  loading: loading,
                  isSource: snap.$1 == key,
                  isPlaying: snap.$2,
                  preview: _previewPlaylistId == key,
                );
              },
            ),
          ],
        ),
      ),
    );

    // 管理/排序模式下不劫持封面点击，交给整行的选择/拖拽逻辑
    if (_isManaging || reordering) return clipped;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: loading ? null : () => _onPlaylistCoverTap(playlist, index),
      child: clipped,
    );
  }

  Widget _buildPlaylistTile(KugouPlaylistBrief playlist, int index) {
    final colorScheme = Theme.of(context).colorScheme;
    final isSelected = _selectedIndices.contains(index);
    // 排序模式下禁用点击跳转与长按管理，长按留给 M3E 列表的整行拖拽
    final reordering = _isCreated(playlist)
        ? _reorderingGroup == 1
        : _reorderingGroup == 2;

    final VoidCallback? tapAction = reordering
        ? null
        : _isManaging
        ? () {
            setState(() {
              if (isSelected) {
                _selectedIndices.remove(index);
              } else {
                _selectedIndices.add(index);
              }
            });
          }
        : () async {
            await _recordPlaylistAccess(playlist);
            if (!mounted) return;
            AdaptiveNav.openDetail(
              context,
              (_) => PlaylistPage(
                playlist: playlist.toPlaylist(),
                isInMyFavorites: true,
                isUserCreated: _isCreated(playlist),
                isDefaultFavorite: playlist.name == '我喜欢',
              ),
            );
          };
    final VoidCallback? longPressAction = reordering || _isManaging
        ? null
        : () {
            _enterManageMode(0);
            setState(() => _selectedIndices.add(index));
          };

    Widget content = InkWell(
        onTap: tapAction,
        onLongPress: longPressAction,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.sm),
          color: isSelected
              ? colorScheme.primaryContainer.withValues(alpha: 0.3)
              : null,
          child: Row(
            children: [
              if (_isManaging)
                Padding(
                  padding: const EdgeInsets.only(right: AppSpacing.md),
                  child: Icon(
                    isSelected ? Icons.check_circle : Icons.circle_outlined,
                    color: isSelected
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                    size: 22,
                  ),
                ),
              _buildPlaylistCover(playlist, index, colorScheme),
              const Gap(AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const Gap(AppSpacing.xxs),
                    // 副文本对齐项目行副标题标准档位（SongListItem 同款 labelSmall）
                    Text(
                      '${playlist.songCount} 首',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              // 歌单行右侧不再显示箭头（改版计划四）；排序模式保留拖拽把手。
              if (reordering)
                Icon(
                  Icons.drag_indicator,
                  color: colorScheme.onSurfaceVariant,
                  size: 20,
                )
              // 编辑入口（仅触屏）：自己创建的歌单可改名称/标签/简介/封面。
              // 这是编辑能力唯一的 UI 入口——歌单详情页（PlaylistPage）顶栏
              // 已按需求不再放编辑按钮。
              // tv: 不在此处提供——TV 整行是单个 DpadFocusable 停点
              // （excludeChildFocus），行内图标收不到焦点，故 TV 侧暂无入口。
              else if (!kTvBuild && !_isManaging && _isCreated(playlist))
                IconButton(
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  visualDensity: VisualDensity.compact,
                  tooltip: '编辑歌单',
                  onPressed: () => _showEditPlaylistDialog(playlist),
                ),
            ],
          ),
        ),
      );

    // tv: TV 构建下歌单卡单停点（DpadFocusable 默认 excludeChildFocus，
    // 内层 InkWell 不再产生第二个停点）；OK=打开/切换选中，OK 长按=进管理模式并选中。
    // 排序模式（tapAction 为 null）时对遍历不可用，与触屏禁用语义一致。
    if (kTvBuild) {
      content = DpadFocusable(
        onSelect: tapAction,
        onLongSelect: longPressAction,
        enabled: tapAction != null,
        child: content,
      );
    }
    return content;
  }

  // ==================== 专辑Tab ====================

  /// [topInset]：列表顶部让位（玻璃态由浮层头部注入，非玻璃态为 0）。
  Widget _buildAlbumsTab(double topInset) {
    if (_isLoadingAlbums) {
      return const Center(child: M3ELoadingIndicator());
    }

    if (_albums.isEmpty) {
      // 空态与歌单 Tab 同走 AppEmptyState，补副文案引导
      return AppEmptyState(
        icon: Icons.album,
        title: '还没有收藏专辑',
        subtitle: '去发现页找找喜欢的专辑吧',
      );
    }

    return Md3PullToRefresh(
      onRefresh: () => _loadAlbums(noCache: true, showLoading: false),
      // 卡片类内容按实宽自适应：手机竖屏（<600）保持单列，横屏 / 平板变宽后
      // 铺成多列横向卡片（计划 ⑥）。歌曲列表不走此组件、始终单列。
      child: AdaptiveContentGrid(
        // 顶部内衬让内容能滚到页签后面。
        padding: EdgeInsets.only(
          top: topInset + AppSpacing.sm,
          bottom: AppSpacing.sm +
              MediaQuery.paddingOf(context).bottom +
              floatingPlayerBottomAvoidance(context),
        ),
        targetExtent: 300,
        childAspectRatio: 3.5,
        spacing: AppSpacing.sm,
        minColumns: 2,
        maxColumns: 6,
        itemCount: _albums.length,
        itemBuilder: (context, index) {
          final album = _albums[index];
          return _buildAlbumTile(album, index);
        },
      ),
    );
  }

  Widget _buildAlbumTile(KugouPlaylistBrief album, int index) {
    final colorScheme = Theme.of(context).colorScheme;
    // 使用收藏记录中的专辑编号，保留原歌手和发行版本。
    final originalId = album.numericId;
    final isSelected = _selectedIndices.contains(index);

    return InkWell(
      onTap: _isManaging
          ? () {
              setState(() {
                if (isSelected) {
                  _selectedIndices.remove(index);
                } else {
                  _selectedIndices.add(index);
                }
              });
            }
          : () {
              AdaptiveNav.openDetail(
                context,
                (_) => PlaylistPage(
                  playlist: album.toPlaylist(),
                  isInMyFavorites: true,
                  isAlbum: true,
                  albumGlobalCollectionId: originalId,
                ),
              );
            },
      onLongPress: _isManaging
          ? null
          : () {
              _enterManageMode(1);
              setState(() => _selectedIndices.add(index));
            },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.sm),
        color: isSelected
            ? colorScheme.primaryContainer.withValues(alpha: 0.3)
            : null,
        child: Row(
          children: [
            if (_isManaging)
              Padding(
                padding: const EdgeInsets.only(right: AppSpacing.md),
                child: Icon(
                  isSelected ? Icons.check_circle : Icons.circle_outlined,
                  color: isSelected
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                  size: 22,
                ),
              ),
            SizedBox(
              width: 52,
              height: 52,
              child: PlaylistCoverHero(
                tag: playlistCoverHeroTag(album.globalCollectionId ?? album.id),
                radius: AppRadius.smAll,
                child: album.coverUrl != null
                    ? CachedNetworkImage(
                        imageUrl: album.coverUrl!,
                        memCacheWidth: 156,
                        memCacheHeight: 156,
                        fit: BoxFit.cover,
                        placeholder: (_, _) => Container(
                          color: colorScheme.surfaceContainerHighest,
                          child: Icon(
                            Icons.album,
                            size: 24,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        errorWidget: (_, _, _) => Container(
                          color: colorScheme.surfaceContainerHighest,
                          child: Icon(
                            Icons.album,
                            size: 24,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    : Container(
                        color: colorScheme.surfaceContainerHighest,
                        child: Icon(
                          Icons.album,
                          size: 24,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
              ),
            ),
            const Gap(AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                // mainAxisSize.min：Column 默认吃掉格子全部高度（85），文字被顶到上沿、
                // 与垂直居中的 52 封面错位；收缩到内容高度后才真正同心居中。
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    album.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const Gap(AppSpacing.xxs),
                  Text(
                    '${album.songCount} 首',
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            // 行尾不放箭头：与歌单行（改版计划四）口径统一，整行点击即进入
          ],
        ),
      ),
    );
  }

  // ==================== 歌手Tab ====================

  /// [topInset]：列表顶部让位（玻璃态由浮层头部注入，非玻璃态为 0）。
  Widget _buildArtistsTab(double topInset) {
    if (_isLoadingArtists) {
      return const Center(child: M3ELoadingIndicator());
    }

    if (_artists.isEmpty) {
      // 空态与歌单/专辑 Tab 同走 AppEmptyState，补副文案引导
      return AppEmptyState(
        icon: Icons.person,
        title: '还没有关注的歌手',
        subtitle: '去发现页找找喜欢的歌手吧',
      );
    }

    return Md3PullToRefresh(
      onRefresh: () => _loadArtists(noCache: true, showLoading: false),
      // 卡片类内容按实宽自适应：手机竖屏（<600）保持单列，变宽后铺成多列
      // 横向卡片（计划 ⑥）。
      child: AdaptiveContentGrid(
        // 顶部内衬让内容能滚到页签后面。
        padding: EdgeInsets.only(
          top: topInset + AppSpacing.sm,
          bottom: AppSpacing.sm +
              MediaQuery.paddingOf(context).bottom +
              floatingPlayerBottomAvoidance(context),
        ),
        targetExtent: 300,
        childAspectRatio: 3.5,
        spacing: AppSpacing.sm,
        minColumns: 2,
        maxColumns: 6,
        itemCount: _artists.length,
        itemBuilder: (context, index) {
          final artist = _artists[index];
          return _buildArtistTile(artist);
        },
      ),
    );
  }

  /// 将 http:// URL 转换为 https://
  String? _fixImageUrl(String? url) {
    if (url == null || url.isEmpty) return null;
    if (url.startsWith('http://')) {
      return url.replaceFirst('http://', 'https://');
    }
    return url;
  }

  Widget _buildArtistTile(Map<String, dynamic> artist) {
    final colorScheme = Theme.of(context).colorScheme;
    final name =
        artist['nickname'] ?? artist['user_name'] ?? artist['name'] ?? '';
    final avatar = _fixImageUrl(
      (artist['pic'] ??
              artist['user_pic'] ??
              artist['user_img'] ??
              artist['avatar'])
          ?.toString(),
    );
    // 使用 singerid 作为歌手 ID（userid 是用户 ID，不是歌手 ID）
    final id =
        artist['singerid']?.toString() ??
        artist['userid']?.toString() ??
        artist['id']?.toString() ??
        '';

    return InkWell(
      onTap: () {
        AdaptiveNav.openDetail(
          context,
          (_) => ArtistDetailPage(
            artistId: id,
            artistName: name.toString(),
            avatarUrl: avatar,
            initialIsFollowed: true,
          ),
        );
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.sm),
        child: Row(
          children: [
            CircleAvatar(
              radius: 26,
              backgroundColor: colorScheme.surfaceContainerHighest,
              backgroundImage: avatar != null
                  ? CachedNetworkImageProvider(avatar)
                  : null,
              child: avatar == null
                  ? Icon(
                      Icons.person,
                      size: 24,
                      color: colorScheme.onSurfaceVariant,
                    )
                  : null,
            ),
            const Gap(AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    name.toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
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
}

/// 新建歌单对话框的返回值。
class _CreatePlaylistResult {
  final String name;
  final bool isPrivate;
  const _CreatePlaylistResult({required this.name, required this.isPrivate});
}

/// 「新建歌单」对话框内容（名称 + 是否隐私）。
///
/// [TextEditingController] 由本 State 持有并随元素卸载 dispose：弹窗路由的
/// 退出动画播放期间 TextField 仍在逐帧重建，controller 必须活到动画结束。
/// 早先由调用方在 `showDialog` 返回后立即 dispose，取消/创建两条路径都会
/// 让动画帧访问已释放的 controller 抛断言，被全局 `_FallbackErrorWidget`
/// 顶成「此处内容加载出错」（2026-10-15 回归测试钉住）。
class _CreatePlaylistDialog extends StatefulWidget {
  const _CreatePlaylistDialog();

  @override
  State<_CreatePlaylistDialog> createState() => _CreatePlaylistDialogState();
}

class _CreatePlaylistDialogState extends State<_CreatePlaylistDialog> {
  final _controller = TextEditingController();
  bool _isPrivate = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建歌单'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _controller,
            contextMenuBuilder: buildAppTextContextMenu,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: '输入歌单名称',
              border: OutlineInputBorder(),
            ),
          ),
          const Gap(AppSpacing.sm),
          // 用 CheckboxListTile 而非 Switch：三态语义（公开/隐私）在对话框里
          // 用勾选框更贴近「附加选项」，且 m3e 无对应组件时优先核心组件。
          CheckboxListTile(
            value: _isPrivate,
            onChanged: (v) => setState(() => _isPrivate = v ?? false),
            title: const Text('设为隐私歌单'),
            subtitle: const Text('仅自己可见，创建后不可更改'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            dense: true,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            _CreatePlaylistResult(
              name: _controller.text.trim(),
              isPrivate: _isPrivate,
            ),
          ),
          child: const Text('创建'),
        ),
      ],
    );
  }
}

/// 可折叠/展开的歌单分组，带有平滑过渡动画。
///
/// 使用 [AnimationController] + [SizeTransition] 实现高度渐变，
/// [AnimatedRotation] 实现箭头图标旋转。
class _GroupSection extends StatefulWidget {
  final String title;
  final bool expanded;
  final VoidCallback onToggle;
  final List<KugouPlaylistBrief> playlists;
  final Widget Function(KugouPlaylistBrief) onBuildTile;

  /// 是否处于自由排序模式：分组主体切换为可拖拽的 M3E 列表。
  final bool reordering;

  /// 拖拽调整顺序回调（reordering 为 true 时必填）。
  final void Function(int oldIndex, int newIndex)? onReorder;

  /// 歌单的稳定 key（reordering 为 true 时必填，供拖拽列表去重）。
  final String Function(KugouPlaylistBrief)? keyFor;

  /// 标题行最右侧的附加控件（如分组头收敛后的 ⋯ 操作入口）。
  final Widget? trailing;

  const _GroupSection({
    required this.title,
    required this.expanded,
    required this.onToggle,
    required this.playlists,
    required this.onBuildTile,
    this.reordering = false,
    this.onReorder,
    this.keyFor,
    this.trailing,
  });

  @override
  State<_GroupSection> createState() => _GroupSectionState();
}

class _GroupSectionState extends State<_GroupSection>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _sizeAnimation;

  /// tv: 遥控拖拽排序状态机（与播放队列/Tab 管理同口径）。非 TV 不接线。
  ///
  /// onReorder 出口与 M3E 列表**同一个**：先把 ReorderableListView 语义换成
  /// 页面 onReorder（_reorderGroup）的「移除后插入位」语义（既有 -1 补偿），
  /// 保证手动顺序的写回逐字不变（见 M3E 列表调用处 2077-2085 的注释）。
  late final TvReorderController _reorder = TvReorderController(
    itemCount: () => widget.playlists.length,
    onReorder: (oldIndex, newIndex) => widget.onReorder!(
      oldIndex,
      newIndex > oldIndex ? newIndex - 1 : newIndex,
    ),
    labelOf: (index) => widget.playlists[index].name,
    onToast: (msg, {long = false}) => showToast(msg, long: long),
  );

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 200),
      vsync: this,
      value: widget.expanded ? 1.0 : 0.0,
    );
    _sizeAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeInOut,
    );
  }

  @override
  void didUpdateWidget(covariant _GroupSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded != oldWidget.expanded) {
      if (widget.expanded) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _reorder.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: widget.onToggle,
          child: Padding(
            // 分组标题属于「组与组」的分界：下间距收紧（xs）让它贴近
            // 自己那一组；上间距从 xl 收到 md，压缩分组头的纵向占位。
            padding: const EdgeInsets.only(
              left: AppSpacing.lg,
              right: AppSpacing.lg,
              top: AppSpacing.md,
              bottom: AppSpacing.xs,
            ),
            child: Row(
              children: [
                AnimatedRotation(
                  turns: widget.expanded ? 0.5 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  child: Icon(
                    Icons.expand_more,
                    color: colorScheme.onSurfaceVariant,
                    size: 18,
                  ),
                ),
                const Gap(AppSpacing.xs),
                // 分组标题：原为 labelSmall(11) 比行标题(14) 还小，层级倒挂
                // （页面上最不重要的字反而是分区标题）。升到 labelLarge(14/w600)，
                // 用字重与行标题区分，字号不再倒挂。
                Text(
                  widget.title,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
                const Gap(AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.xxs,
                  ),
                  decoration: ShapeDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    shape: const StadiumBorder(),
                  ),
                  child: Text(
                    '${widget.playlists.length}',
                    style:
                        Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                  ),
                ),
                // trailing 与标题同处一个 Row 才能严格同线：原先放在外层 Row
                // 的第二个子项、两个子项各自按行高居中——标题块带着上 xl/下 xs
                // 的不对称内衬参与居中，文字视觉重心整体偏下，与居中的 ⋯ 错位
                // （表现为「标题置底、圆点居中」）。Spacer 把按钮推到行尾，
                // 右基线与原先 Padding(right: lg) 一致。
                if (widget.trailing != null) ...[
                  const Spacer(),
                  widget.trailing!,
                ],
              ],
            ),
          ),
        ),
        ClipRect(
          child: SizeTransition(
            sizeFactor: _sizeAnimation,
            alignment: Alignment.topCenter,
            child: widget.reordering
                // 排序模式：嵌套在外层 ListView 内，自适应高度且禁止自滚动；
                // 整行长按（M3E 200ms 延迟拖拽）触发重排
                ? M3EReorderableDismissibleList(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: widget.playlists.length,
                    // key 由 M3E 内部套用（KeyedSubtree），保证重排后行状态稳定
                    keyBuilder: (index) =>
                        ValueKey(widget.keyFor!(widget.playlists[index])),
                    // M3E 的 newIndex 是「移除前」的插入位（等同标准
                    // ReorderableListView.onReorder，源码在 to > from 时补 +1）；
                    // 而 widget.onReorder（_reorderGroup）沿用旧 material_ui
                    // onReorderItem 的「移除后」语义（直接用 newIndex 做 insert），
                    // 故此处补回框架原先自动做的 -1，保证手动顺序的写回逐字不变。
                    onReorder: (oldIndex, newIndex) => widget.onReorder!(
                      oldIndex,
                      newIndex > oldIndex ? newIndex - 1 : newIndex,
                    ),
                    // 置零 M3E 卡片自身的背景/圆角/间距/内边距：行内是自带样式的自绘行；
                    // 同时用 direction: none 关掉滑动（本列表只有拖拽排序，没有删除）
                    style: M3EDismissibleCardStyle(
                      outerRadius: 0,
                      innerRadius: 0,
                      gap: 0,
                      padding: EdgeInsets.zero,
                      color: Colors.transparent,
                      // tv: 同播放队列——TV 构建关掉 M3E 卡片自绘的焦点环，
                      // 只留全局 TvFocusHighlight 一层（详见 player_playlist_view.dart）。
                      focusRingColor: kTvBuild ? Colors.transparent : null,
                      direction: DismissDirection.none,
                    ),
                    itemBuilder: (context, index) {
                      final row = widget.onBuildTile(
                        widget.playlists[index],
                      );
                      // tv: 整行单停点 + 排序方向键。排序模式禁用点击跳转
                      // （触屏语义），故不传 onSelect（拿起态 OK 仍收口到放下）。
                      if (!kTvBuild) return row;
                      return TvReorderItem(
                        index: index,
                        controller: _reorder,
                        child: row,
                      );
                    },
                  )
                : Column(
                    children: widget.playlists.map((playlist) {
                      return widget.onBuildTile(playlist);
                    }).toList(),
                  ),
          ),
        ),
      ],
    );
  }
}

/// 歌单封面 overlay（收藏页歌单 Tab，52×52）：按队列来源与播放状态显示叠加层。
///
/// 状态与视觉（封面单击入口见 [_FavoritesPageState._onPlaylistCoverTap]）：
/// - 空闲：无叠加；
/// - 预览（空闲封面单击，3 秒超时退回）：遮罩 40% + 居中描边圆角三角；
/// - 加载（一键播放进行中）：遮罩 + 进度环；
/// - 播放（队列来源=该歌单且播放中）：遮罩 45% + 居中波动线；
/// - 暂停（队列来源=该歌单且已暂停）：遮罩 45% + 居中描边圆角三角（常驻）。
///
/// 三角与波形是同一自绘元素的两种形态（[PlaylistCoverMorphPainter] 逐点
/// 形变，t=0/1），
/// 播放↔暂停为形态连贯变换（约 300ms），进入波形态振幅约 500ms ramp。
/// 动效全部隐式动画（AnimatedContainer/AnimatedOpacity/AnimatedScale/
/// AnimatedSwitcher/TweenAnimationBuilder）；唯一常驻动画是波形态的相位流动，
/// 已挂共享 `PlayerFrameDriver`（挂/摘纪律照抄 wavy_playback_line.dart：
/// TickerMode、前后台、不可见即摘）。TV 下 overlay 为纯视觉层
/// （IgnorePointer），不影响 DpadFocusable 单停点语义。
class _PlaylistCoverOverlay extends StatefulWidget {
  const _PlaylistCoverOverlay({
    required this.playlistKey,
    required this.loading,
    required this.isSource,
    required this.isPlaying,
    required this.preview,
  });

  /// 歌单稳定 key（globalCollectionId ?? id，与收藏页 [_playlistKey] 同口径）。
  final String playlistKey;

  /// 一键播放加载中（进度环）。
  final bool loading;

  /// 队列来源 = 该歌单。
  final bool isSource;

  final bool isPlaying;

  /// 处于页面级预览态。
  final bool preview;

  @override
  State<_PlaylistCoverOverlay> createState() => _PlaylistCoverOverlayState();
}

class _PlaylistCoverOverlayState extends State<_PlaylistCoverOverlay>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // —— 波形相位（挂/摘纪律照抄 wavy_playback_line.dart §10.3） ——
  // 仅波形态推进相位，离开波形态（暂停/空闲/加载）即冻结并摘驱动；
  // TickerMode 关闭（被路由覆盖/切 tab）与 App 退后台时同步摘除。
  late final AnimationController _phase;
  bool _phaseDriverBound = false;
  bool _tickerModeMuted = false;
  bool _appSuspended = false;

  // 遮罩淡入 180ms、淡出 200ms（40%↔45% 档位过渡同走淡入口径，
  // 与设计的 200ms 差 20ms、肉眼不可辨）。
  static const Duration _maskIn = Duration(milliseconds: 180);
  static const Duration _maskOut = Duration(milliseconds: 200);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 波长 18px / 波速 20px/s → 一个周期 900ms（与 WavyPlaybackLine 同口径）。
    _phase = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
    _syncPhaseDriver();
  }

  /// 波形态目标：来源=该歌单且播放中且未被加载进度环接管。
  bool get _waveWanted =>
      widget.isSource && widget.isPlaying && !widget.loading;

  /// 相位驱动需要运行：波形态 + TickerMode 开启 + 前台。
  bool get _phaseWanted => _waveWanted && !_tickerModeMuted && !_appSuspended;

  /// 唯一收口：仅在需要流动时挂共享 60fps 节拍（幂等）。
  void _syncPhaseDriver() {
    final shouldRun = _phaseWanted;
    if (shouldRun == _phaseDriverBound) return;
    if (shouldRun) {
      PlayerFrameDriver.instance.addListener(_onPhaseTick);
    } else {
      PlayerFrameDriver.instance.removeListener(_onPhaseTick);
    }
    _phaseDriverBound = shouldRun;
  }

  /// 共享节拍回调：按一个波长周期步进相位（0→1 循环）。
  void _onPhaseTick() {
    final int ms = _phase.duration?.inMilliseconds ?? 0;
    if (ms <= 0) return;
    _phase.value =
        (_phase.value + PlayerFrameDriver.step.inMilliseconds / ms) % 1.0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool muted = !TickerMode.valuesOf(context).enabled;
    if (muted == _tickerModeMuted) return;
    _tickerModeMuted = muted;
    _syncPhaseDriver();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool suspended = state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached;
    if (suspended == _appSuspended) return;
    _appSuspended = suspended;
    _syncPhaseDriver();
  }

  @override
  void didUpdateWidget(covariant _PlaylistCoverOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 播放↔暂停/来源变化：重估相位驱动（离开波形态相位即冻结）。
    _syncPhaseDriver();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_phaseDriverBound) {
      PlayerFrameDriver.instance.removeListener(_onPhaseTick);
      _phaseDriverBound = false;
    }
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final showPreviewIcon =
        widget.preview && !widget.isSource && !widget.loading;
    // 遮罩：预览约 40%、播放/暂停/加载 45%。取 M3 语义遮罩色 scrim
    // （仓内既有先例），不硬编码黑白色。
    final maskVisible = widget.loading || widget.isSource || widget.preview;
    final maskAlpha = showPreviewIcon ? 0.40 : 0.45;
    // 形变元素（三角↔波形）可见：预览态与播放/暂停态显示；空闲与加载隐藏。
    final morphVisible = !widget.loading && (widget.isSource || widget.preview);

    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 遮罩层：AnimatedContainer 同步承担「淡入/淡出」与
            // 40%↔45% 档位过渡（同为隐式动画，无 Ticker 开销）。
            AnimatedContainer(
              duration: maskVisible ? _maskIn : _maskOut,
              curve: Curves.easeOut,
              color: cs.scrim.withValues(alpha: maskVisible ? maskAlpha : 0),
            ),
            // 加载进度环：AnimatedSwitcher 挂载/卸载，淡入淡出各 150ms
            // （卸载即停转，不会在不可见时持续 tick）。
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 150),
              child: widget.loading
                  ? Center(
                      key: const ValueKey('cover-loading'),
                      child: M3ECircularProgressIndicator(
                        size: AppCapsule.cellIcon,
                        strokeWidth: AppSpacing.xxs,
                        color: cs.onPrimary,
                      ),
                    )
                  : const SizedBox.shrink(key: ValueKey('cover-idle')),
            ),
            // 单一形变元素（居中）：三角(t=0)↔中央波形(t=1) 连贯形变，
            // 预览与暂停同款圆角三角、播放态铺平为波动线。淡入 180ms +
            // 缩放 0.85→1.0；淡出口径：加载接管 150ms，其余（空闲）200ms。
            Center(
              child: AnimatedOpacity(
                opacity: morphVisible ? 1.0 : 0.0,
                duration: morphVisible
                    ? _maskIn
                    : (widget.loading
                          ? const Duration(milliseconds: 150)
                          : _maskOut),
                curve: Curves.easeOut,
                child: AnimatedScale(
                  scale: morphVisible ? 1.0 : 0.85,
                  duration: _maskIn,
                  curve: Curves.easeOut,
                  child: SizedBox(
                    // 宽 42 为波形全宽；高 26 容纳三角（圆角后 ≈21.3）+
                    // 描边端帽外探，二者水平/垂直共用同一居中盒。
                    width: 42,
                    height: 26,
                    child: TweenAnimationBuilder<double>(
                      // morph t：播放↔暂停 300ms easeInOutCubic；
                      // 换队列淡出时与形态复位并行（前半程形态基本保持当前形态）。
                      tween: Tween(begin: 0.0, end: _waveWanted ? 1.0 : 0.0),
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeInOutCubic,
                      builder: (context, t, _) =>
                          TweenAnimationBuilder<double>(
                            // 振幅 ramp：进入波形态 0→2 约 500ms（替代原展开）。
                            tween: Tween(
                              begin: 0.0,
                              end: _waveWanted ? 2.0 : 0.0,
                            ),
                            duration: const Duration(milliseconds: 500),
                            curve: Curves.easeOut,
                            builder: (context, amp, _) => CustomPaint(
                              painter: PlaylistCoverMorphPainter(
                                repaint: _phase,
                                morphT: t,
                                amplitude: amp,
                                phase: _phase,
                              ),
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}