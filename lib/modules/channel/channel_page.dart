import 'dart:async';

import '../../core/layout/adaptive_navigator.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import '../../widgets/md3_pull_to_refresh.dart';

import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/remote/tv_card_focus.dart';
import '../../core/remote/tv_scroll_region.dart';
import '../../data/repositories/channel_cache.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/glass/glass_tab_bar.dart';
import '../../widgets/pinchable_grid_view.dart';
import '../../widgets/playlist_cover_hero.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import '../login/login_page.dart';
import 'channel_detail_page.dart';

/// 主页「频道」Tab 根页。
///
/// 顶部居中两个分页：「推荐」展示概念版发现页频道推荐卡片（card 3104），
/// 「我的」展示用户订阅的频道列表（/youth/channel/all）。
/// 两个列表各自先用本地缓存秒开，再独立后台刷新；任一接口慢不阻塞另一页。
/// 点击频道进入 [ChannelDetailPage]，返回后刷新（订阅状态可能变化）。
class ChannelPage extends StatefulWidget {
  const ChannelPage({super.key});

  @override
  State<ChannelPage> createState() => _ChannelPageState();
}

class _ChannelPageState extends State<ChannelPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final ScrollController _recommendScrollController = ScrollController();
  final ScrollController _mineScrollController = ScrollController();
  bool _recommendedLoading = true;
  bool _recommendedLoadingMore = false;
  bool _recommendHasMore = false;
  int _recommendNextOffset = 0;
  bool _mineLoading = true;
  bool _needsLogin = false;
  int _subscribedRequestId = 0;
  int _recommendedRequestId = 0;
  List<KugouYouthChannel> _channels = [];
  List<KugouYouthChannel> _recommendedRaw = [];

  /// 推荐列表剔除已订阅频道；订阅列表更新后过滤结果自动跟随。
  List<KugouYouthChannel> get _recommendedChannels {
    final subscribedIds = _channels.map((c) => c.id).toSet();
    return _recommendedRaw.where((c) => !subscribedIds.contains(c.id)).toList();
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _recommendScrollController.addListener(_onRecommendScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _init();
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    _recommendScrollController.removeListener(_onRecommendScroll);
    _recommendScrollController.dispose();
    _mineScrollController.dispose();
    super.dispose();
  }

  void _onRecommendScroll() {
    if (!mounted || !_recommendScrollController.hasClients) return;
    final pos = _recommendScrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 240) {
      unawaited(_loadMoreRecommended());
    }
  }

  Future<void> _init() async {
    final loggedIn = await KugouApiClient().isLoggedInWhenReady();
    // 先读本地缓存立即渲染（与收藏歌单/红心收藏同口径），网络刷新随后进行。
    final cachedMine = await ChannelCache.readSubscribed();
    final cachedRecommend = await ChannelCache.readRecommended();
    if (!mounted) return;
    setState(() {
      _needsLogin = !loggedIn;
      if (loggedIn && cachedMine.isNotEmpty) {
        _channels = cachedMine;
        _mineLoading = false;
      }
      if (cachedRecommend.isNotEmpty) {
        _recommendedRaw = cachedRecommend;
        _recommendedLoading = false;
        _recommendNextOffset = cachedRecommend.length;
        _recommendHasMore = true;
      }
      if (!loggedIn) _mineLoading = false;
    });
    // 两个接口独立拉取，慢接口不阻塞另一分页先出内容。
    unawaited(_loadSubscribed());
    unawaited(_loadRecommended());
  }

  static int? _errorCodeOf(Map<String, dynamic>? json) {
    final v = json?['error_code'];
    if (v is num) return v.toInt();
    return int.tryParse('${v ?? ''}');
  }

  static bool _isOkResponse(Map<String, dynamic>? json) {
    if (json == null) return false;
    final err = _errorCodeOf(json);
    // 有 error_code 时以它为准（部分 youth 接口成功时 status 仍为 0）。
    if (err != null) return err == 0;
    final status = json['status'];
    return status != 0 && status != false;
  }

  Future<void> _loadSubscribed() async {
    final requestId = ++_subscribedRequestId;
    if (!KugouApiClient().isLoggedIn) {
      if (mounted && requestId == _subscribedRequestId) {
        setState(() {
          _mineLoading = false;
          _needsLogin = true;
        });
      }
      return;
    }
    Map<String, dynamic>? r;
    try {
      r = await KugouApiClient().getYouthChannels();
    } catch (_) {
      r = null;
    }
    // 丢弃过期响应（如初次加载晚于返回后的刷新，避免把新订阅覆盖掉）。
    if (!mounted || requestId != _subscribedRequestId) return;
    final err = _errorCodeOf(r);
    final loginError = err != null && err != 0 && err == 20002;
    if (_isOkResponse(r)) {
      final channels = _parseChannels(r);
      setState(() {
        _channels = channels;
        _needsLogin = false;
        _mineLoading = false;
      });
      unawaited(ChannelCache.saveSubscribed(channels));
    } else {
      // 请求失败保留已有缓存内容，不把页面清空。
      setState(() {
        _needsLogin = loginError;
        _mineLoading = false;
      });
    }
  }

  Future<void> _loadRecommended() async {
    final requestId = ++_recommendedRequestId;
    Map<String, dynamic>? r;
    try {
      r = await KugouApiClient().getDiscoveryCardChannel(biIndex: '0');
    } catch (_) {
      r = null;
    }
    if (!mounted || requestId != _recommendedRequestId) return;
    if (!_isOkResponse(r)) {
      // 推荐失败不影响订阅列表，保留已有推荐/缓存。
      setState(() {
        _recommendedLoading = false;
        _recommendedLoadingMore = false;
      });
      return;
    }
    final rawCount = _listOf(r).length;
    final channels = _parseChannels(r);
    setState(() {
      _recommendedRaw = channels;
      _recommendedLoading = false;
      _recommendedLoadingMore = false;
      _recommendNextOffset = rawCount;
      _recommendHasMore = rawCount > 0;
    });
    unawaited(ChannelCache.saveRecommended(channels));
  }

  /// 推荐翻页：上游 3104 返回固定窗口（默认 9 条），`bi_index` 作为窗口
  /// 偏移量可一直向后滑动；按已拉取条数推进偏移并做跨页去重，重复/空页即到底。
  Future<void> _loadMoreRecommended() async {
    if (_recommendedLoading ||
        _recommendedLoadingMore ||
        !_recommendHasMore) {
      return;
    }
    final requestId = _recommendedRequestId;
    final offset = _recommendNextOffset;
    setState(() => _recommendedLoadingMore = true);
    Map<String, dynamic>? r;
    try {
      r = await KugouApiClient().getDiscoveryCardChannel(biIndex: '$offset');
    } catch (_) {
      r = null;
    }
    if (!mounted || requestId != _recommendedRequestId) return;
    if (!_isOkResponse(r)) {
      setState(() => _recommendedLoadingMore = false);
      return;
    }
    final rawCount = _listOf(r).length;
    final parsed = _parseChannels(r);
    final existingIds = _recommendedRaw.map((c) => c.id).toSet();
    final fresh = parsed.where((c) => existingIds.add(c.id)).toList();
    setState(() {
      _recommendedLoadingMore = false;
      _recommendNextOffset = offset + rawCount;
      if (rawCount == 0 || fresh.isEmpty) {
        _recommendHasMore = false;
      } else {
        _recommendedRaw = [..._recommendedRaw, ...fresh];
      }
    });
    if (fresh.isNotEmpty) {
      unawaited(ChannelCache.saveRecommended(_recommendedRaw));
    }
  }

  Future<void> _refreshAll() async {
    await Future.wait([_loadSubscribed(), _loadRecommended()]);
  }

  List<KugouYouthChannel> _parseChannels(Map<String, dynamic>? json) {
    final out = <KugouYouthChannel>[];
    final seen = <String>{};
    for (final e in _listOf(json)) {
      if (e is! Map<String, dynamic>) continue;
      final c = KugouYouthChannel.fromJson(e);
      if (c.id.isNotEmpty && seen.add(c.id)) out.add(c);
    }
    return out;
  }

  /// 从响应中提取列表（防御：data 可能是 Map 或 List，list 字段名多变）
  List<dynamic> _listOf(Map<String, dynamic>? json) {
    if (json == null) return const [];
    final d = json['data'];
    if (d is Map<String, dynamic>) {
      final l = d['list'] ??
          d['info'] ??
          d['channels'] ??
          d['channel_list'] ??
          d['items'] ??
          d['data'];
      if (l is List) return l;
      // info 可能是 Map（如 {list: [...]}）时继续下钻
      final inner = l is Map<String, dynamic>
          ? (l['list'] ?? l['items'] ?? l['data'])
          : null;
      if (inner is List) return inner;
    }
    if (d is List) return d;
    final l = json['list'] ?? json['info'];
    if (l is List) return l;
    return const [];
  }

  Future<void> _goLogin() async {
    await Navigator.of(
      context,
      rootNavigator: true,
    ).push(MaterialPageRoute(builder: (_) => const LoginPage()));
    if (!mounted) return;
    await _init();
  }

  @override
  Widget build(BuildContext context) {
    // 液态玻璃开关翻转时本页必须自己重建（高度/内衬/顶栏形态随之切换）。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final bool glass = glassAppBarFloats();
    final bool floats = glass || frostAppBarFloats(context);
    final double tabBarHeight = glass
        ? GlassTabBar.glassHeight
        : kTextTabBarHeight;
    final tabBar = GlassTabBar(
      labels: const ['推荐', '我的'],
      selectedIndex: _tabController.index,
      indexAnimation: _tabController.animation,
      indexOf: () => _tabController.index,
      onSelect: (index) => _tabController.animateTo(index),
      materialBuilder: () => TabBar(
        controller: _tabController,
        isScrollable: true,
        tabAlignment: TabAlignment.center,
        dividerColor: Colors.transparent,
        labelStyle: tt.titleSmall,
        unselectedLabelStyle: tt.titleSmall,
        tabs: const [
          Tab(text: '推荐'),
          Tab(text: '我的'),
        ],
      ),
    );
    final Widget channelTabView = TabBarView(
      controller: _tabController,
      // 一级页面禁止左右横滑切换，只允许点顶部页签。
      physics: const NeverScrollableScrollPhysics(),
      children: [
        _buildRecommendedTab(context, cs, floats, tabBarHeight),
        _buildMineTab(context, cs, floats, tabBarHeight),
      ],
    );
    return Scaffold(
      extendBodyBehindAppBar: !kTvBuild && floats,
      appBar: kTvBuild ? null : glassAppBar(
        context,
        centerTitle: true,
        title: Text(
          '频道',
          style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
        maskHeight: glass ? glassAppBarMaskHeight(context) : null,
        bottom: tabBar,
      ),
      // TV 去掉「频道」大字行，推荐/我的分段页签直接放到正文顶部。
      body: kTvBuild
          ? Column(
              children: [
                tabBar,
                Expanded(child: channelTabView),
              ],
            )
          : channelTabView,
    );
  }

  EdgeInsets _listPadding(
    BuildContext context,
    bool floats,
    double tabBarHeight,
  ) {
    return EdgeInsets.only(
      top: floats
          ? (kTvBuild
              ? 0
              : glassTopContentInsetWithMask(
                  context,
                  bottomBarHeight: tabBarHeight,
                ))
          : 0,
      bottom: glassBottomContentInset(context, min: 16),
    );
  }

  Widget _buildRecommendedTab(
    BuildContext context,
    ColorScheme cs,
    bool floats,
    double tabBarHeight,
  ) {
    final channels = _recommendedChannels;
    if (_recommendedLoading && channels.isEmpty) {
      return const Center(child: M3ELoadingIndicator());
    }
    // 已订阅频道全被过滤掉但还有后续页可拉时，仍展示「加载更多」入口。
    if (channels.isEmpty && !_recommendHasMore) {
      return _buildEmpty(cs, message: '暂无推荐频道');
    }
    return _buildGridTab(
      channels: channels,
      controller: _recommendScrollController,
      memoryKey: 'tv/channel-recommend-grid',
      padding: _listPadding(context, floats, tabBarHeight),
      footer: _buildRecommendFooter(context, cs),
    );
  }

  Widget _buildRecommendFooter(BuildContext context, ColorScheme cs) {
    if (_recommendHasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: _recommendedLoadingMore
              ? const M3ECircularProgressIndicator(size: 24, strokeWidth: 2)
              : OutlinedButton.icon(
                  onPressed: _loadMoreRecommended,
                  icon: const Icon(Icons.expand_more),
                  label: const Text('加载更多'),
                ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Text(
          '没有更多了',
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ),
    );
  }

  Widget _buildMineTab(
    BuildContext context,
    ColorScheme cs,
    bool floats,
    double tabBarHeight,
  ) {
    if (_mineLoading && _channels.isEmpty) {
      return const Center(child: M3ELoadingIndicator());
    }
    if (_channels.isEmpty) {
      return _buildEmpty(
        cs,
        message: _needsLogin ? '登录后可查看订阅的频道' : '暂无订阅频道',
        needsLogin: _needsLogin,
      );
    }
    return _buildGridTab(
      channels: _channels,
      controller: _mineScrollController,
      memoryKey: 'tv/channel-grid',
      padding: _listPadding(context, floats, tabBarHeight),
    );
  }

  Widget _buildGridTab({
    required List<KugouYouthChannel> channels,
    required ScrollController controller,
    required String memoryKey,
    required EdgeInsets padding,
    Widget? footer,
  }) {
    return Md3PullToRefresh(
      onRefresh: _refreshAll,
      // tv: 频道网格补区域语义，网格内可遥控遍历。
      child: TvScrollRegion(
        memoryKey: memoryKey,
        horizontalEdge: DpadEdgeBehavior.leave,
        child: ListView(
          controller: controller,
          // 液态玻璃：显式 padding 关掉自动补白，补顶栏/页签/底栏让位。
          padding: padding,
          children: [
            _buildChannelGrid(channels),
            ?footer,
          ],
        ),
      ),
    );
  }

  /// 频道网格（随页面整体滚动，Pad 双指捏合列数仍生效）。
  Widget _buildChannelGrid(List<KugouYouthChannel> channels) {
    final heroFirstIndex = firstIndexById(channels.map((c) => c.id));
    return PinchableGridView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: channels.length,
      childAspectRatio: 0.72,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      itemBuilder: (context, i) => _buildChannelCard(
        channels[i],
        // 该 id 首次出现的卡才参与飞行（避免同子树重复 tag）。
        heroTag: heroFirstIndex[channels[i].id] == i
            ? channelCoverHeroTag(channels[i].id)
            : null,
      ),
    );
  }

  Widget _buildChannelCard(KugouYouthChannel channel, {String? heroTag}) {
    return _ChannelCard(
      channel: channel,
      heroTag: heroTag,
      onTap: () async {
        await AdaptiveNav.openDetail(
          context,
          (_) => ChannelDetailPage(channel: channel),
        );
        // 返回后刷新（订阅状态可能变化）
        if (mounted) unawaited(_refreshAll());
      },
    );
  }

  Widget _buildEmpty(
    ColorScheme cs, {
    required String message,
    bool needsLogin = false,
  }) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.dynamic_feed_outlined,
            size: 48,
            color: cs.onSurfaceVariant.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 12),
          Text(
            message,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
          if (needsLogin) ...[
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: _goLogin,
              icon: const Icon(Icons.login),
              label: const Text('去登录'),
            ),
          ],
        ],
      ),
    );
  }
}

/// 单个频道卡片：封面 + 名称（样式对齐 scene_page 的 _SceneCard）
class _ChannelCard extends StatelessWidget {
  final KugouYouthChannel channel;
  final VoidCallback? onTap;

  /// 非空时封面参与封面连贯过渡（channelCoverHeroTag 命名空间）。
  final String? heroTag;

  const _ChannelCard({
    required this.channel,
    this.onTap,
    this.heroTag,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final cover = channel.coverUrl != null
        ? CachedNetworkImage(
            imageUrl: channel.coverUrl!,
            // 只给宽度，解码时按原图比例缩放，避免同时指定宽高被拉伸。
            memCacheWidth: 540,
            fit: BoxFit.cover,
            errorWidget: (_, _, _) => ColoredBox(
              color: Colors.transparent,
              child: Center(
                child: Icon(
                  Icons.dynamic_feed_outlined,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          )
        : ColoredBox(
            color: Colors.transparent,
            child: Center(
              child: Icon(
                Icons.dynamic_feed_outlined,
                color: cs.onSurfaceVariant,
              ),
            ),
          );
    final card = ClipRRect(
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: cs.surfaceContainerLow,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                // 卡外层 ClipRRect 全圆 16，封面只占上部 → 可见圆角仅上两角。
                child: heroTag == null
                    ? cover
                    : PlaylistCoverHero(
                        tag: heroTag!,
                        radius: const BorderRadius.vertical(
                          top: Radius.circular(16),
                        ),
                        child: cover,
                      ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Text(
                  channel.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: tt.labelMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    // tv: 卡片单停点（OK = 进入频道详情）。网格此前零 TV 接线，
    // 卡是裸 InkWell，遥控完全选不中（2026-10-08）。
    return TvCardFocus(
      onSelect: onTap,
      debugLabel: 'channel-card',
      child: card,
    );
  }
}
