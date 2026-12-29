import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import '../../widgets/md3_pull_to_refresh.dart';
import 'package:provider/provider.dart';

import '../../core/remote/tv_card_focus.dart';
import '../../core/remote/tv_scroll_region.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/utils/app_toast.dart';
import '../../data/repositories/channel_cache.dart';
import '../../providers/player_provider.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/glass/glass_dialog.dart';
import '../../widgets/playlist_cover_hero.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import '../../widgets/song_list_item.dart';
import '../login/login_page.dart';
import '../player/secondary_mini_player.dart';
import 'channel_story_detail_page.dart';

/// 音乐故事条目（/youth/channel/song 列表项）。
///
/// 兼容两种结构：平铺歌曲字段，或 story 帖（含嵌套 files 音频数组）。
class _ChannelStory {
  final String fileId; // 故事 fileid，用于下钻详情
  final String title;
  final String? coverUrl;
  final String? desc;
  final KugouSongDetail? song; // hash 非空才可播放

  const _ChannelStory({
    required this.fileId,
    required this.title,
    this.coverUrl,
    this.desc,
    this.song,
  });
}

/// 安利板块（/youth/channel/amway）解析结果。
class _AmwayInfo {
  final String title;
  final String content;
  final String? coverUrl;
  final List<KugouSongDetail> songs;

  const _AmwayInfo({
    this.title = '',
    this.content = '',
    this.coverUrl,
    this.songs = const [],
  });

  bool get isEmpty => title.isEmpty && content.isEmpty && songs.isEmpty;
}

/// 频道详情页。
///
/// 并行加载：频道详情（detail）+ 安利（amway）+ 音乐故事（song，分页）+
/// 相似频道（similar）。支持订阅/取消订阅（sub）。
class ChannelDetailPage extends StatefulWidget {
  final KugouYouthChannel channel;

  const ChannelDetailPage({super.key, required this.channel});

  @override
  State<ChannelDetailPage> createState() => _ChannelDetailPageState();
}

class _ChannelDetailPageState extends State<ChannelDetailPage> {
  static const int _pageSize = 30;

  final ScrollController _scrollController = ScrollController();
  bool _isLoading = true;
  bool _storiesLoading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  int _page = 1;

  // 头部
  String _name = '';
  String? _coverUrl;

  /// 页头真实封面是否已拿到加载完成的图片。喂给 `PlaylistCoverHero.destReady`：
  /// 详情接口可能替换 `_coverUrl`，落位要等首图真正画出再撤飞行封面。
  final ValueNotifier<bool> _headerCoverReady = ValueNotifier<bool>(false);
  String? _desc;
  bool _subscribed = true;

  /// 用户在本页手动点过订阅/取消订阅后，晚到的详情响应不再覆盖订阅态。
  bool _subscribedTouched = false;

  _AmwayInfo _amway = const _AmwayInfo();
  List<_ChannelStory> _stories = [];
  List<KugouYouthChannel> _similar = [];

  @override
  void initState() {
    super.initState();
    _name = widget.channel.name;
    _coverUrl = widget.channel.coverUrl;
    _desc = widget.channel.desc;
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _headerCoverReady.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadMore();
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    _loadingMore = true;
    await _loadSongs(reset: false);
    _loadingMore = false;
  }

  /// 首次加载：先展示本地缓存快照，再并行请求 detail / amway / song(第1页) /
  /// similar，各接口返回后独立回填（谁先返回先显示，不等最慢接口）。
  /// 单个接口失败（超时/上游错误）不阻塞整体，失败项保留已有数据。
  Future<void> _load({bool showLoading = true}) async {
    if (showLoading && mounted) setState(() => _isLoading = true);
    final api = KugouApiClient();
    final id = widget.channel.id;

    // 先读本地缓存，避免每次进入频道详情都长时间转圈。
    final cached = await ChannelCache.readDetail(id);
    if (!mounted) return;
    if (cached != null) {
      setState(() {
        _applyDetail(cached.detail);
        _amway = _parseAmway(cached.amway);
        _stories = _parseStories(cached.song);
        _similar = _parseSimilar(cached.similar);
        _page = 1;
        _hasMore = _stories.length >= _pageSize;
        _isLoading = false;
        _storiesLoading = false;
      });
    } else if (showLoading && _stories.isEmpty) {
      setState(() => _storiesLoading = true);
    }

    final detailFuture = _safe(() => api.getYouthChannelDetail(id));
    final amwayFuture = _safe(() => api.getYouthChannelAmway(id));
    final songFuture = _safe(
      () => api.getYouthChannelSong(id, page: 1, pagesize: _pageSize),
    );
    final similarFuture = _safe(() => api.getYouthChannelSimilar(id));

    // 各接口独立回填：慢接口不阻塞其它板块先出现。
    unawaited(
      detailFuture.then((r) {
        if (!mounted || r == null) return;
        setState(() => _applyDetail(r));
      }),
    );
    unawaited(
      amwayFuture.then((r) {
        if (!mounted || r == null) return;
        setState(() {
          _amway = _parseAmway(r);
          _isLoading = false;
        });
      }),
    );
    unawaited(
      songFuture.then((r) {
        if (!mounted || r == null) return;
        final stories = _parseStories(r);
        setState(() {
          _stories = stories;
          _page = 1;
          _hasMore = stories.length >= _pageSize;
          _isLoading = false;
          _storiesLoading = false;
        });
      }),
    );
    unawaited(
      similarFuture.then((r) {
        if (!mounted || r == null) return;
        setState(() {
          _similar = _parseSimilar(r);
          _isLoading = false;
        });
      }),
    );

    final results = await Future.wait([
      detailFuture,
      amwayFuture,
      songFuture,
      similarFuture,
    ]);
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _storiesLoading = false;
    });

    // 成功响应覆盖缓存；失败项沿用上次缓存，避免离线刷新清空已有内容。
    final snapshot = ChannelDetailSnapshot(
      detail: results[0] ?? cached?.detail,
      amway: results[1] ?? cached?.amway,
      song: results[2] ?? cached?.song,
      similar: results[3] ?? cached?.similar,
    );
    unawaited(ChannelCache.saveDetail(id, snapshot));
  }

  /// 应用频道详情响应到头部字段（detail 的 data 可能是 List 或 Map）。
  void _applyDetail(Map<String, dynamic>? detail) {
    final d = detail?['data'];
    final detailObj = d is Map<String, dynamic>
        ? d
        : (d is List && d.isNotEmpty && d.first is Map<String, dynamic>
            ? d.first as Map<String, dynamic>
            : null);
    if (detailObj == null) return;
    final info = KugouYouthChannel.fromJson(detailObj);
    if (info.name.isNotEmpty) _name = info.name;
    if (info.coverUrl != null && info.coverUrl!.isNotEmpty) {
      _coverUrl = info.coverUrl;
    }
    if (info.desc != null && info.desc!.isNotEmpty) _desc = info.desc;
    // 订阅状态：字段名不确定，防御式解析
    final sub = detailObj['is_subscribe'] ??
        detailObj['subscribe'] ??
        detailObj['is_sub'] ??
        detailObj['sub_status'] ??
        detailObj['subscribe_status'];
    if (sub != null && !_subscribedTouched) {
      _subscribed = sub is bool ? sub : sub.toString() == '1';
    }
  }

  /// 音乐故事分页加载。
  Future<void> _loadSongs({required bool reset}) async {
    if (reset) {
      _page = 1;
      _hasMore = true;
    }
    Map<String, dynamic>? r;
    try {
      r = await KugouApiClient().getYouthChannelSong(
        widget.channel.id,
        page: _page,
        pagesize: _pageSize,
      );
    } catch (_) {
      r = null;
    }
    final parsed = _parseStories(r);
    if (!mounted) return;
    setState(() {
      if (reset) {
        _stories = parsed;
      } else {
        _stories.addAll(parsed);
      }
      _hasMore = parsed.length >= _pageSize;
      _page++;
    });
  }

  /// 容错包装：接口异常返回 null，避免 Future.wait 整体失败。
  Future<Map<String, dynamic>?> _safe(
    Future<Map<String, dynamic>?> Function() f,
  ) async {
    try {
      return await f();
    } catch (_) {
      return null;
    }
  }

  // ─────────────────── 防御式解析 ───────────────────

  String _str(dynamic v) => v?.toString().trim() ?? '';

  /// 从响应中提取列表（data 可能是 Map 或 List，list 字段名多变）
  List<dynamic> _listOf(Map<String, dynamic>? json) {
    if (json == null) return const [];
    final d = json['data'];
    if (d is Map<String, dynamic>) {
      final l = d['list'] ?? d['info'] ?? d['items'] ?? d['channels'];
      if (l is List) return l;
    }
    if (d is List) return d;
    final l = json['list'] ?? json['info'];
    if (l is List) return l;
    return const [];
  }

  List<_ChannelStory> _parseStories(Map<String, dynamic>? json) {
    final out = <_ChannelStory>[];
    for (final e in _listOf(json)) {
      if (e is! Map<String, dynamic>) continue;
      final story = _parseStory(e);
      if (story != null) out.add(story);
    }
    return out;
  }

  _ChannelStory? _parseStory(Map<String, dynamic> json) {
    try {
      final fileId = _str(
        json['fileid'] ?? json['file_id'] ?? json['post_id'] ?? json['id'],
      );
      final title =
          _str(
            json['title'] ??
                json['name'] ??
                json['songname'] ??
                json['ori_audio_name'] ??
                json['post_title'] ??
                json['content_title'],
          );
      final cover = _str(
        json['img'] ??
            json['imgurl'] ??
            json['cover'] ??
            json['pic'] ??
            json['channel_pic'],
      );
      final desc = _str(
        json['desc'] ?? json['description'] ?? json['content'],
      );

      // 歌曲：优先平铺字段，story 帖结构则取 files 首个音频
      KugouSongDetail? song;
      final direct = KugouSongDetail.fromJson(json);
      if (direct.hash.isNotEmpty) {
        song = direct;
      } else {
        for (final k in ['files', 'audio', 'songs', 'audio_list']) {
          final arr = json[k];
          if (arr is! List) continue;
          for (final item in arr) {
            if (item is Map<String, dynamic>) {
              final s = KugouSongDetail.fromJson(item);
              if (s.hash.isNotEmpty) {
                song = s;
                break;
              }
            }
          }
          if (song != null) break;
        }
      }
      // 无任何可展示信息则丢弃
      if (title.isEmpty && song == null) return null;
      return _ChannelStory(
        fileId: fileId,
        title: title.isNotEmpty ? title : (song?.songName ?? ''),
        coverUrl: cover.isNotEmpty ? cover : song?.artworkUri,
        desc: desc.isNotEmpty ? desc : song?.artistName,
        song: song,
      );
    } catch (_) {
      // 单个 story 结构异常（如 song 接口的字段类型不兼容）时跳过，
      // 避免中断整个列表加载
      return null;
    }
  }

  List<KugouYouthChannel> _parseSimilar(Map<String, dynamic>? json) {
    final out = <KugouYouthChannel>[];
    for (final e in _listOf(json)) {
      if (e is! Map<String, dynamic>) continue;
      final c = KugouYouthChannel.fromJson(e);
      if (c.id.isNotEmpty && c.id != widget.channel.id) out.add(c);
    }
    return out;
  }

  _AmwayInfo _parseAmway(Map<String, dynamic>? json) {
    if (json == null) return const _AmwayInfo();
    final texts = <String>[];
    String? cover;
    final songs = <KugouSongDetail>[];
    final seenHash = <String>{};

    // 递归扫描未知结构：收集文案字段 / 封面 / 歌曲数组
    void scan(dynamic v) {
      if (v is Map) {
        for (final e in v.entries) {
          final key = e.key.toString().toLowerCase();
          final val = e.value;
          if (val is String && val.trim().isNotEmpty) {
            if (key == 'content' ||
                key == 'text' ||
                key == 'desc' ||
                key == 'intro' ||
                key == 'title' ||
                key == 'sub_title' ||
                key == 'summary') {
              texts.add(val.trim());
            } else if ((key == 'img' ||
                    key == 'cover' ||
                    key == 'pic' ||
                    key == 'imgurl') &&
                cover == null) {
              cover = val.trim();
            }
          } else {
            scan(val);
          }
        }
        for (final k in [
          'files',
          'audio',
          'songs',
          'music',
          'audio_list',
          'content_list',
        ]) {
          final arr = v[k];
          if (arr is! List) continue;
          for (final item in arr) {
            if (item is! Map<String, dynamic>) continue;
            try {
              final s = KugouSongDetail.fromJson(item);
              if (s.hash.isNotEmpty && seenHash.add(s.hash)) songs.add(s);
            } catch (_) {
              // 单个条目结构异常时跳过
            }
          }
        }
      } else if (v is List) {
        for (final item in v) {
          scan(item);
        }
      }
    }

    scan(json);
    // 文案合并去重（保持顺序）
    final unique = <String>{};
    final content = texts.where((t) => unique.add(t)).join('\n');
    return _AmwayInfo(
      title: '安利',
      content: content,
      coverUrl: cover,
      songs: songs,
    );
  }

  // ─────────────────── 交互 ───────────────────

  Future<void> _toggleSubscribe() async {
    if (!KugouApiClient().isLoggedIn) {
      _showLoginRequiredDialog();
      return;
    }
    final target = !_subscribed;
    try {
      final r = await KugouApiClient().subscribeYouthChannel(
        widget.channel.id,
        t: target ? 1 : 0,
      );
      if (!mounted) return;
      final status = _intOf(r?['status']);
      final err = _intOf(r?['error_code']);
      final success = status == 1 || status == 200 || err == 0;
      setState(() {
        if (success) {
          _subscribed = target;
          _subscribedTouched = true;
        }
      });
      showToast(
        success ? (target ? '已订阅' : '已取消订阅') : '操作失败',
        long: true,
      );
    } catch (_) {
      if (mounted) {
        showToast('操作失败', long: true);
      }
    }
  }

  int? _intOf(dynamic v) {
    if (v is num) return v.toInt();
    return int.tryParse('${v ?? ''}');
  }

  Future<void> _showLoginRequiredDialog() async {
    final go = await showGlassConfirmDialog(
      context: context,
      title: '请先登录',
      content: '该操作需要登录账号，是否前往登录？',
      confirmText: '去登录',
      filled: false,
    );
    if (go != true || !mounted) return;
    await Navigator.of(context,
      rootNavigator: true,
    ).push(
      MaterialPageRoute(builder: (_) => const LoginPage()));
  }

  /// 播放音乐故事整表（仅含可播放项）。
  void _playStories(List<_ChannelStory> stories, int index) {
    final playable = stories.where((s) => s.song != null).toList();
    if (playable.isEmpty) return;
    // 找到当前条目在可播放列表中的位置
    final target = stories[index];
    var start = playable.indexWhere((s) => identical(s, target));
    if (start < 0) start = 0;
    context.read<PlayerProvider>().playOnlinePlaylist(
      playable.map((s) => s.song!.toSong()).toList(),
      start,
    );
  }

  void _openStoryDetail(_ChannelStory story) {
    if (story.fileId.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChannelStoryDetailPage(
          channelId: widget.channel.id,
          fileId: story.fileId,
          title: story.title,
        ),
      ),
    );
  }

  // ─────────────────── UI ───────────────────

  @override
  Widget build(BuildContext context) {
    // 液态玻璃开关翻转（含冷启动从持久化载入）时本页必须自己重建：GlassLayer
    // 只换宿主 Scope，缓存的页面子树不会重跑 build，否则 extendBodyBehindAppBar /
    // 顶部内衬会一直停在载入前的值（charts_page 的既有教训）。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    final bool glass = glassAppBarFloats();
    return Scaffold(
      // body 延伸到顶栏之下：这是「内容能滚到栏后、遮罩有东西可透」的前提。
      // 玻璃态下五件套缺这一条，顶栏就浮不起来，遮罩背后永远是空的。
      extendBodyBehindAppBar: glass || frostAppBarFloats(context),
      appBar: ScrollAwareAppBar(
        title: _name,
        scrollController: _scrollController,
      ),
      body: SecondaryMiniPlayerHost(
        // 加载态页头照常渲染：封面连贯过渡的终点必须在进场转场期间就存在，
        // 否则飞行无落点（与专辑/听书详情页同一口径）。
        child: _isLoading
          ? ListView(
              controller: _scrollController,
              padding: EdgeInsets.only(
                top: glassTopContentInsetWithMask(context),
                bottom: glassBottomContentInset(context, min: AppSpacing.xl),
              ),
              children: [
                _buildHeader(context),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48),
                  child: Center(child: M3ELoadingIndicator()),
                ),
              ],
            )
          : Md3PullToRefresh(
              onRefresh: () => _load(showLoading: false),
              child: ListView(
                controller: _scrollController,
                padding: EdgeInsets.only(
                  top: glassTopContentInsetWithMask(context),
                  bottom: glassBottomContentInset(context, min: AppSpacing.xl),
                ),
                children: [
                  _buildHeader(context),
                  if (!_amway.isEmpty) _buildAmway(context),
                  _buildStoriesHeader(context),
                  if (_storiesLoading && _stories.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: M3ECircularProgressIndicator(
                          size: 24,
                          strokeWidth: 2,
                        ),
                      ),
                    ),
                  ..._stories.map(
                    (s) => _buildStoryTile(context, s)),
                  if (_loadingMore)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
                      child: Center(
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: M3ECircularProgressIndicator(size: 24, strokeWidth: 2,
                            ),
                        ),
                      ),
                    ),
                  if (_similar.isNotEmpty) _buildSimilar(context),
                ],
              ),
            ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            height: 110,
            child: PlaylistCoverHero(
              tag: channelCoverHeroTag(widget.channel.id),
              radius: AppRadius.lgAll,
              destReady: _headerCoverReady,
              child: _coverUrl != null
                  ? CachedNetworkImage(
                      imageUrl: _coverUrl!,
                      memCacheWidth: 330,
                      fit: BoxFit.cover,
                      // 共享元素过渡本身就是动画，两端都不要再做渐变。
                      fadeOutDuration: Duration.zero,
                      fadeInDuration: Duration.zero,
                      imageBuilder: (context, provider) {
                        if (!_headerCoverReady.value) {
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) _headerCoverReady.value = true;
                          });
                        }
                        // 与 CachedNetworkImage 内部同键（memCache 会包一层
                        // ResizeImage），不会多解码一份。
                        return Image(
                          image: ResizeImage(
                            provider,
                            width: 330,
                          ),
                          fit: BoxFit.cover,
                        );
                      },
                      errorWidget: (_, _, _) => _coverPlaceholder(cs),
                    )
                  : _coverPlaceholder(cs),
            ),
          ),
          const Gap(AppSpacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
                if (_desc != null && _desc!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    _desc!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: tt.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
                const Gap(AppSpacing.md),
                _subscribed
                    ? OutlinedButton.icon(
                        onPressed: _toggleSubscribe,
                        icon: const Icon(Icons.check, size: 18),
                        label: const Text('已订阅'),
                      )
                    : FilledButton.tonalIcon(
                        onPressed: _toggleSubscribe,
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('订阅'),
                      ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _coverPlaceholder(ColorScheme cs) {
    return Container(
      width: 110,
      height: 110,
      color: cs.surfaceContainerHighest,
      child: Icon(
        Icons.dynamic_feed_outlined,
        color: cs.onSurfaceVariant,
      ),
    );
  }

  /// 安利板块：文案卡片 + 可播放歌曲列表
  Widget _buildAmway(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.sm, AppSpacing.lg, AppSpacing.sm),
          child: Text(
            _amway.title,
            style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        if (_amway.content.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Card(
              margin: EdgeInsets.zero,
              color: cs.surfaceContainerLow,
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_amway.coverUrl != null) ...[
                      ClipRRect(
                        borderRadius: AppRadius.mdAll,
                        child: CachedNetworkImage(
                          imageUrl: _amway.coverUrl!,
                          memCacheWidth: 1080,
                          height: 140,
                          width: double.infinity,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    Text(
                      _amway.content,
                      style: tt.bodyMedium?.copyWith(
                        height: 1.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (_amway.songs.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xs),
            child: Column(
              children: _amway.songs.asMap().entries.map((e) {
                final i = e.key;
                final s = e.value;
                return SongListItem(
                  song: s.toSong(),
                  onTap: () => context.read<PlayerProvider>().playOnlinePlaylist(
                    _amway.songs.map((x) => x.toSong()).toList(),
                    i,
                  ),
                  onMoreTap: () {},
                );
              }).toList(),
            ),
          ),
      ],
    );
  }

  Widget _buildStoriesHeader(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.xs),
      child: Text(
        _stories.isEmpty && !_storiesLoading ? '暂无音乐故事' : '音乐故事',
        style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _buildStoryTile(BuildContext context, _ChannelStory story) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final playable = story.song != null;
    return ListTile(
      leading: ClipRRect(
        borderRadius: AppRadius.smAll,
        child: story.coverUrl != null
            ? CachedNetworkImage(
                imageUrl: story.coverUrl!,
                memCacheWidth: 132,
                width: 44,
                height: 44,
                fit: BoxFit.cover,
                errorWidget: (_, _, _) => _storyPlaceholder(cs),
              )
            : _storyPlaceholder(cs),
      ),
      title: Text(
        story.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tt.bodyLarge,
      ),
      subtitle: story.desc != null && story.desc!.isNotEmpty
          ? Text(
              story.desc!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            )
          : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (story.fileId.isNotEmpty)
            IconButton(
              tooltip: '故事详情',
              icon: const Icon(Icons.article_outlined),
              onPressed: () => _openStoryDetail(story),
            ),
          if (playable)
            IconButton(
              tooltip: '播放',
              icon: const Icon(Icons.play_circle_outline),
              onPressed: () => _playStories(_stories, _stories.indexOf(story)),
            ),
        ],
      ),
      onTap: playable
          ? () => _playStories(_stories, _stories.indexOf(story))
          : (story.fileId.isNotEmpty ? () => _openStoryDetail(story) : null),
    );
  }

  Widget _storyPlaceholder(ColorScheme cs) {
    return Container(
      width: 44,
      height: 44,
      color: cs.surfaceContainerHighest,
      child: Icon(Icons.music_note_outlined, color: cs.onSurfaceVariant),
    );
  }

  /// 相似频道：横向滚动卡片
  Widget _buildSimilar(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    // 同一 id 只有首次出现的卡参与飞行（避免同子树重复 tag）。
    final heroFirstIndex = firstIndexById(_similar.map((c) => c.id));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 20, AppSpacing.lg, AppSpacing.sm),
          child: Text(
            '相似频道',
            style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        SizedBox(
          height: 160,
          child: TvScrollRegion(
            memoryKey: 'tv/channel-similar',
            child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            itemCount: _similar.length,
            separatorBuilder: (_, _) => const Gap(AppSpacing.md),
            itemBuilder: (context, i) => _SimilarChannelCard(
              channel: _similar[i],
              heroTag: heroFirstIndex[_similar[i].id] == i &&
                      _similar[i].coverUrl != null
                  ? channelCoverHeroTag(_similar[i].id)
                  : null,
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        ChannelDetailPage(channel: _similar[i]),
                  ),
                );
              },
            ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 相似频道小卡片：封面 + 名称
class _SimilarChannelCard extends StatelessWidget {
  final KugouYouthChannel channel;
  final VoidCallback? onTap;

  /// 非空时封面参与封面连贯过渡：与目标频道详情页头（channelCoverHeroTag）
  /// 配对，尺寸同为 110/lgAll，落位逐像素重合。
  final String? heroTag;

  const _SimilarChannelCard({
    required this.channel,
    this.onTap,
    this.heroTag,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final card = SizedBox(
      width: 110,
      child: InkWell(
        borderRadius: AppRadius.lgAll,
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: AppRadius.lgAll,
              child: channel.coverUrl != null
                  ? (heroTag == null
                      ? CachedNetworkImage(
                          imageUrl: channel.coverUrl!,
                          memCacheWidth: 330,
                          width: 110,
                          height: 110,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) => Container(
                            color: cs.surfaceContainerHighest,
                            child: Icon(
                              Icons.dynamic_feed_outlined,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        )
                      : PlaylistCoverHero(
                          tag: heroTag!,
                          radius: AppRadius.lgAll,
                          child: CachedNetworkImage(
                            imageUrl: channel.coverUrl!,
                            memCacheWidth: 330,
                            width: 110,
                            height: 110,
                            fit: BoxFit.cover,
                            errorWidget: (_, _, _) => Container(
                              color: cs.surfaceContainerHighest,
                              child: Icon(
                                Icons.dynamic_feed_outlined,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ))
                  : Container(
                      width: 110,
                      height: 110,
                      color: cs.surfaceContainerHighest,
                      child: Icon(
                        Icons.dynamic_feed_outlined,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
            ),
            const SizedBox(height: 6),
            Text(
              channel.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tt.labelMedium?.copyWith(color: cs.onSurface),
            ),
          ],
        ),
      ),
    );

    // tv: 相似频道卡片单停点（OK = 打开该频道详情）。这条带只包了
    // TvScrollRegion、卡本身是裸 InkWell，所以遥控落不到卡上（2026-10-08 真机）。
    return TvCardFocus(
      onSelect: onTap,
      debugLabel: 'channel-similar-card',
      child: card,
    );
  }
}
