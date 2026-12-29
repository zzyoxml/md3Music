import 'dart:async';

import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import 'package:provider/provider.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/glass/glass_style.dart';
import '../../core/layout/bottom_chrome_frost.dart';
import '../../core/layout/bottom_chrome_scope.dart';
import '../../core/layout/glass_dock_raise.dart';
import '../../core/layout/page_title_alignment.dart';
import '../../core/utils/app_haptics.dart';
import '../../core/utils/app_text_context_menu.dart';
import '../../core/utils/app_toast.dart';
import '../../providers/kugou_provider.dart';
import '../../providers/listen_together_provider.dart';
import '../../providers/player_provider.dart';
import '../../services/kugou_api/listen_together_api.dart';
import '../../services/kugou_api/listen_together_models.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/glass/glass_tab_bar.dart';
import '../../widgets/glass/glass_top_mask.dart';
import '../../widgets/glass/top_bar_frost.dart';
import '../../widgets/md3_pull_to_refresh.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import 'create_room_sheet.dart';
import 'join_room_sheet.dart';
import 'room_page.dart';
import 'widgets/room_cover_image.dart';
import 'widgets/room_preview_sheet.dart';

/// 广场内容的最大宽度：横屏/平板下居中限宽，避免卡片被拉得过宽。
const double _kSquareMaxWidth = 760;

/// 一起听（众乐房）广场页。
///
/// 三态展示：加载中 / 加载失败可重试 / 房间列表（MD3E 卡片列表）。
/// 支持下拉刷新、触底自动加载更多、创建房间与房间号加入。
class ListenTogetherPage extends StatefulWidget {
  const ListenTogetherPage({super.key});

  @override
  State<ListenTogetherPage> createState() => _ListenTogetherPageState();
}

class _ListenTogetherPageState extends State<ListenTogetherPage> {
  /// 0 = 广场，1 = 我的房间。
  int _scopeIndex = 0;

  /// 广场搜索词（纯本地过滤房间名/房主/正在播放，不发请求）。
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final lt = context.read<ListenTogetherProvider>();
      // 并发触发解散记忆恢复（完成后 notifyListeners 刷新列表剔除），
      // 与首屏加载并行、不阻塞首屏
      unawaited(lt.restoreDissolvedRooms());
      lt.loadSquare();
    });
  }

  /// 液态玻璃判定：每次构建重算；[build] 顶层订阅总开关与自定义参数，
  /// 运行时翻转 / 拖动参数都能即时换型。
  bool get _glassOn => kLiquidGlassSupported && kLiquidGlassEnabled.value;

  /// 搜索行的几何拆分（三处都从这里取，改任一处让位自动跟上）。
  ///
  /// 原先写死 `_kGlassSearchRowHeight = 60`，但真实构成是
  /// 「浮层上下留白 6+6 + 胶囊内 4+4 + 字段 48」= **68**：让位少算 8dp，
  /// 静止时首张房间卡上沿会钻到搜索胶囊底下（2026-12-01 收敛时改掉）。
  static const double _kSearchFieldHeight = 48;
  static const double _kSearchCapsulePaddingY = 4;
  static const double _kSearchRowPaddingY = 6;

  /// 玻璃搜索行完整高度 = 浮层上下留白 + 胶囊 + 字段。
  static const double _kGlassSearchRowHeight = _kSearchFieldHeight +
      _kSearchCapsulePaddingY * 2 +
      _kSearchRowPaddingY * 2;

  /// 玻璃浮顶栏 + 页签 + 搜索行之下，滚动内容顶部应让出的高度。非浮层形态为 0。
  ///
  /// 内衬放在**滚动视图内部**（列表 listPadding）：静止时首项落在搜索框
  /// 下方不被遮住；滚动时首项上移、从浮层玻璃件**背后**经过 ——
  /// prism 才能折射到真实卡片（其他页面同款做法）。
  ///
  /// 毛玻璃顶栏（与液态玻璃互斥，共用底栏的毛玻璃开关）沿用同一套浮层几何：
  /// 栏体变模糊，页签条回落普通 Material 页签（48）而非加高的玻璃页签（70）。
  double _glassTopInset(BuildContext context) => appBarFloats(context)
      ? glassTopContentInset(context) +
          (_glassOn ? GlassTabBar.glassHeight : kTextTabBarHeight) +
          (_scopeIndex == 0 ? _kGlassSearchRowHeight : 0)
      : 0;

  String? _selfUserId() => context.read<KugouProvider>().userid;

  /// 切换广场 / 我的房间；我的房间需要登录态。
  Future<void> _switchScope(int? index) async {
    if (index == null || index == _scopeIndex) return;
    setState(() {
      _scopeIndex = index;
      // 搜索框只存在于广场 Tab：切走时重置，避免返回后「无输入框却仍在过滤」
      _searchQuery = '';
    });
    if (index != 1) return;
    final userId = _selfUserId();
    if (userId == null) {
      showToast('请先登录后再查看我的房间');
      setState(() => _scopeIndex = 0);
      return;
    }
    await context.read<ListenTogetherProvider>().loadMyRooms(selfUserId: userId);
  }

  /// 加入房间并跳转房间页。
  Future<void> _openRoom(String roomId, String roomName) async {
    final lt = context.read<ListenTogetherProvider>();
    final player = context.read<PlayerProvider>();
    final account = context.read<KugouProvider>();
    if (account.userid == null) {
      showToast('请先登录后再使用一起听');
      return;
    }
    try {
      final ok = await lt.enter(
        roomId: roomId,
        roomName: roomName,
        player: player,
        account: account,
      );
      if (!ok || !mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => RoomPage(roomId: roomId)),
      );
    } on ListenTogetherApiError catch (e) {
      if (lt.isKnownDissolved(roomId)) {
        showToast('房间已解散，已从列表移除');
      } else {
        // 上游已给出可读中文时保留，否则回退到错误码映射
        showToast(listenTogetherErrorText(e), long: true);
      }
    } catch (_) {
      showToast('加入房间失败，请稍后重试');
    }
  }

  /// 点卡片先弹预览托盘（room_state 存活校验 + 详情/成员预览，对齐
  /// EchoMusic inspectRoom），确认「加入一起听」后再走原有入房流程。
  Future<void> _previewThenOpen(String roomId, String roomName) async {
    // 按房间号从当前 Tab 列表匹配卡片摘要（懒加载，找不到用占位对象兜底）
    final lt = context.read<ListenTogetherProvider>();
    MusicRoomBrief? brief;
    for (final r in (_scopeIndex == 1 ? lt.myRooms : lt.rooms)) {
      if (r.roomId == roomId) {
        brief = r;
        break;
      }
    }
    final joined = await showGlassM3EModalSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => RoomPreviewSheet(brief: brief ?? MusicRoomBrief.byRoomId(roomId)),
    );
    if (joined != true || !mounted) return;
    await _openRoom(roomId, roomName);
  }

  Future<void> _createRoom() async {
    final created = await showGlassM3EModalSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const CreateRoomSheet(),
    );
    if (created != true || !mounted) return;
    final roomId = context.read<ListenTogetherProvider>().session?.roomId;
    if (roomId == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => RoomPage(roomId: roomId)),
    );
  }

  Future<void> _joinById() async {
    final id = await showGlassM3EModalSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const JoinRoomSheet(),
    );
    if (id == null || id.isEmpty) return;
    await _openRoom(id, '一起听房间');
  }

  /// 脱离态横幅：听众在房间外播放其他音乐时提示可一键回到房间。
  /// 会话存在且已脱离时返回横幅，否则返回 null（不占位）。
  Widget? _buildDetachBanner(ListenTogetherProvider lt) {
    if (!(lt.inRoom && (lt.session?.playbackDetached ?? false))) return null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Card(
        child: ListTile(
          leading: const Icon(Icons.music_note),
          title: const Text('正在播放其他音乐，房间仍在后台同步'),
          trailing: FilledButton.tonal(
            onPressed: () async {
              try {
                await lt.session?.resumeRoomPlayback();
              } catch (_) {
                showToast('恢复失败，请稍后重试');
              }
            },
            child: const Text('回到房间'),
          ),
        ),
      ),
    );
  }

  /// 广场 / 我的房间切换控件（玻璃关：body 内的 M3E 二选一；玻璃开：
  /// AppBar.bottom 的玻璃 Dock）。文案与图标只在此处声明一次。
  Widget _scopeToggle() => M3EToggleButtonGroup(
        actions: const [
          M3EToggleButtonGroupAction(
            label: Text('广场'),
            icon: Icon(Icons.explore_outlined),
          ),
          M3EToggleButtonGroupAction(
            label: Text('我的房间'),
            icon: Icon(Icons.meeting_room_outlined),
          ),
        ],
        selectedIndex: _scopeIndex,
        onSelectedIndexChanged: _switchScope,
      );

  @override
  Widget build(BuildContext context) {
    // MaterialApp.builder 的 GlassLayer 只换宿主 Scope，缓存的 child 子树
    // 不会重建；不订阅时开关翻转后 extendBodyBehindAppBar / 顶部内衬会停在
    // 旧值（charts_page.dart 的既有教训）。自定义参数档也要即时生效。
    return ListenableBuilder(
      listenable: Listenable.merge([kLiquidGlassEnabled, kGlassStyleOverrides]),
      builder: (context, _) => _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    final provider = context.watch<ListenTogetherProvider>();
    // 顶栏浮层形态：液态玻璃或毛玻璃（与底栏共用毛玻璃开关）二者其一。
    // 毛玻璃只换栏体背景层（模糊），页签条 / 搜索框 / 按钮栏沿用浮层几何。
    final bool glassLike = appBarFloats(context);
    return Scaffold(
      // 玻璃 / 毛玻璃态：内容滚到浮顶栏之下，背景层才有内容可透出。
      extendBodyBehindAppBar: glassLike,
      appBar: glassLike
          // 手写五件套外套一层 [GlassChromeAppBar]：停在列表顶部时隐去遮罩与
          // 顶栏按钮的玻璃底，开始滚动后淡入（见 glass_chrome.dart）。
          // 非玻璃 / 非毛玻璃态走下面的 ScrollAwareAppBar 分支，不经过本外壳。
          ? GlassChromeAppBar(
              // 显隐驱动器只服务液态玻璃；毛玻璃顶栏是常驻衬底，不经 Host。
              enabled: _glassOn,
              appBar: AppBar(
                backgroundColor: Colors.transparent,
                elevation: 0,
                scrolledUnderElevation: 0,
                surfaceTintColor: Colors.transparent,
                foregroundColor: Theme.of(context).colorScheme.onSurface,
                leading: glassBackLeading(context),
                centerTitle: centerPageTitle(
                  context,
                  tabId: 'listen_together',
                ),
                title: Text(
                  '一起听',
                  style: Theme.of(context)
                      .textTheme
                      .titleLarge
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                // 玻璃态遮罩只覆盖「状态栏 + 工具栏」，否则下面的页签 Dock 会被
                // 糊住（同 favorites_page.dart 的做法）；毛玻璃态整条顶栏（含
                // 页签条）共用一块模糊背景层。
                flexibleSpace: _glassOn
                    ? GlassChromeFade(
                        child: GlassTopMask(
                          height: MediaQuery.viewPaddingOf(context).top +
                              kToolbarHeight,
                        ),
                      )
                    : const TopBarFrostLayer(),
                // 玻璃态切换行换成与底部 Dock 同款的玻璃页签；毛玻璃 / 普通态
                // 由 materialBuilder 逐像素回落原 M3E 二选一（非玻璃页签高 48）。
                bottom: GlassTabBar(
                  labels: const ['广场', '我的房间'],
                  selectedIndex: _scopeIndex,
                  onSelect: (index) => unawaited(_switchScope(index)),
                  materialBuilder: () => SizedBox(
                    height: kTextTabBarHeight,
                    child: Center(child: _scopeToggle()),
                  ),
                ),
              ),
            )
          : ScrollAwareAppBar(title: '一起听'),
      // 玻璃 / 毛玻璃态用 Stack：列表铺满、搜索框与底栏作为浮层盖在列表之上，
      // 房间卡片从它们**底下滚过**，背景层才有内容可采样（否则玻璃后面只有
      // 一片纯色背景，看着「没优化」）。其余态保持原 Column 逐像素不变。
      body: glassLike
          ? _buildGlassBody(provider)
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 6, 0, 6),
                  child: Center(child: _scopeToggle()),
                ),
                Expanded(
                  child: Md3PullToRefresh(
                    onRefresh: _scopeIndex == 0
                        ? () => provider.loadSquare(refresh: true)
                        : () async {
                            final userId = _selfUserId();
                            if (userId == null) return;
                            await provider.loadMyRooms(selfUserId: userId);
                          },
                    child: Center(
                      child: ConstrainedBox(
                        constraints:
                            const BoxConstraints(maxWidth: _kSquareMaxWidth),
                        child: _buildBody(provider),
                      ),
                    ),
                  ),
                ),
                // 底部固定按钮栏：按钮占独立空间而非悬浮在卡片上，
                // 列表滚动时不会被按钮盖住（此前 FAB 会截断卡片）
                _CreateRoomBar(onCreate: _createRoom, onJoin: _joinById),
              ],
            ),
    );
  }

  /// 玻璃态页面主体：列表铺满整屏，顶部留出自状态栏 + 工具栏 + 页签的高度，
  /// 底部留出浮层按钮栏高度；玻璃搜索框与按钮栏浮在列表之上，卡片从其后滚过。
  Widget _buildGlassBody(ListenTogetherProvider provider) {
    final bool frost = !_glassOn && appBarFloats(context);
    final double tabBarHeight =
        _glassOn ? GlassTabBar.glassHeight : kTextTabBarHeight;
    final double searchTop = MediaQuery.viewPaddingOf(context).top +
        kToolbarHeight +
        tabBarHeight;
    return Stack(
      children: [
        // 列表本体：顶/底内衬都放进滚动视图内部（见 _buildBody 的 listPadding），
        // 这样卡片会滚到玻璃搜索框和按钮栏**背后**，玻璃才有真实内容可折射。
        // 这里绝不能再套一层固定 Padding —— 那会让玻璃后面只剩一片空白。
        Positioned.fill(
          child: Md3PullToRefresh(
            // 搜索框是自定义 Stack 浮层、没进 MediaQuery：显式把指示器让到
            // 浮层头部（含页签条 + 搜索行）下方，与列表 listPadding.top 同源。
            topOffset: _glassTopInset(context),
            onRefresh: _scopeIndex == 0
                ? () => provider.loadSquare(refresh: true)
                : () async {
                    final userId = _selfUserId();
                    if (userId == null) return;
                    await provider.loadMyRooms(selfUserId: userId);
                  },
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _kSquareMaxWidth),
                child: _buildBody(provider),
              ),
            ),
          ),
        ),
        // 搜索框浮层（仅广场 Tab）：钉在页签下方，卡片从它背后滚过。
        // 毛玻璃态整行由 BottomChromeFrostBar 托底（模糊 + 着色），搜索框回落
        // 普通 M3 输入框，不再照搬液态玻璃的透明胶囊。
        if (_scopeIndex == 0)
          Positioned(
            top: searchTop,
            left: 0,
            right: 0,
            child: frost
                ? BottomChromeFrostBar(
                    child: Center(
                      child: ConstrainedBox(
                        constraints:
                            const BoxConstraints(maxWidth: _kSquareMaxWidth),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(
                            16,
                            _kSearchRowPaddingY,
                            16,
                            _kSearchRowPaddingY,
                          ),
                          child: SizedBox(
                            height: _kSearchFieldHeight +
                                _kSearchCapsulePaddingY * 2,
                            child: Center(child: _buildSearchField()),
                          ),
                        ),
                      ),
                    ),
                  )
                : Center(
                    child: ConstrainedBox(
                      constraints:
                          const BoxConstraints(maxWidth: _kSquareMaxWidth),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          16,
                          _kSearchRowPaddingY,
                          16,
                          _kSearchRowPaddingY,
                        ),
                        child: _buildSearchField(),
                      ),
                    ),
                  ),
          ),
        // 按钮栏浮层（钉底），卡片从它背后滚过，玻璃采样到真实内容。
        // 毛玻璃态整条按钮栏由 BottomChromeFrostBar 托底（模糊 + 着色），
        // 不再用实色 ColoredBox 遮死列表，也不是液态玻璃的透明按钮样式。
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: _glassOn
              ? _CreateRoomBar(onCreate: _createRoom, onJoin: _joinById)
              : frost
              ? BottomChromeFrostBar(
                  child: _CreateRoomBar(
                    onCreate: _createRoom,
                    onJoin: _joinById,
                  ),
                )
              : _CreateRoomBar(onCreate: _createRoom, onJoin: _joinById),
        ),
      ],
    );
  }

  /// 广场搜索框：玻璃态外套液态玻璃胶囊（输入、中文菜单、本地过滤全部沿用
  /// 原 TextField），关闭时逐像素沿用现状。与 search_page.dart 同款做法。
  Widget _buildSearchField() {
    void onChanged(String v) => setState(() => _searchQuery = v.trim());
    // 非液态玻璃（含毛玻璃）：普通 M3 输入框。毛玻璃态由顶部模糊栏托底，
    // 不再照搬液态玻璃那套「透明无损描边胶囊」的适配。
    if (!_glassOn) {
      return TextField(
        contextMenuBuilder: buildAppTextContextMenu,
        decoration: const InputDecoration(
          hintText: '搜索房间名 / 房主 / 正在播放',
          isDense: true,
          prefixIcon: Icon(Icons.search),
          border: OutlineInputBorder(),
        ),
        onChanged: onChanged,
      );
    }
    // 玻璃态：文字竖向居中（textAlignVertical + 对称 contentPadding），
    // 去掉描边框让外层 LiquidGlass 成为唯一可见面。
    final field = TextField(
      contextMenuBuilder: buildAppTextContextMenu,
      textAlignVertical: TextAlignVertical.center,
      decoration: InputDecoration(
        hintText: '搜索房间名 / 房主 / 正在播放',
        isDense: false,
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        prefixIcon: const Icon(Icons.search, size: 20),
        filled: true,
        fillColor: Colors.transparent,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
      ),
      onChanged: onChanged,
    );
    return prismThemed(
      context,
      prism.LiquidGlass(
        style: glassPillStyleOf(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: _kSearchCapsulePaddingY,
          ),
          child: SizedBox(height: _kSearchFieldHeight, child: field),
        ),
      ),
    );
  }

  Widget _buildBody(ListenTogetherProvider provider) {
    if (_scopeIndex == 1) return _buildMyRoomsBody(provider);
    final rooms = provider.rooms;
    // 首屏加载态
    if (provider.loadingSquare && rooms.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: _glassTopInset(context)),
        child: const Center(child: M3ELoadingIndicator()),
      );
    }
    // 加载失败态（可重试）
    final error = provider.squareError;
    if (rooms.isEmpty && error != null && error.contains('失败')) {
      final cs = Theme.of(context).colorScheme;
      return Padding(
        padding: EdgeInsets.only(top: _glassTopInset(context)),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off, size: 56, color: cs.outline),
              const SizedBox(height: 12),
              Text(error, style: Theme.of(context).textTheme.bodyLarge),
              const SizedBox(height: 16),
              M3EFilledButton(
                onPressed: () => provider.loadSquare(refresh: true),
                child: const Text('重新加载'),
              ),
            ],
          ),
        ),
      );
    }
    // 脱离态横幅（广场/我的房间两个 Tab 的列表首位都展示）
    final detachBanner = _buildDetachBanner(provider);
    // 空态
    if (rooms.isEmpty) {
      final cs = Theme.of(context).colorScheme;
      return ListView(
        children: [
          SizedBox(height: _glassTopInset(context)),
          ?detachBanner,
          const SizedBox(height: 120),
          Icon(Icons.groups_outlined, size: 64, color: cs.outline),
          const SizedBox(height: 12),
          Center(
            child: Text(
              error ?? '暂无房间',
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: M3EFilledButton(
              onPressed: _createRoom,
              child: const Text('创建第一个房间'),
            ),
          ),
        ],
      );
    }
    // 本地过滤（对齐 EchoMusic 广场搜索口径：名称/房主/正在播放歌曲）
    final filteredRooms = _searchQuery.isEmpty
        ? rooms
        : rooms
            .where((r) =>
                r.name.contains(_searchQuery) ||
                r.ownerName.contains(_searchQuery) ||
                r.currentSongName.contains(_searchQuery))
            .toList();
    // 房间列表：MD3E 卡片列表（整组卡片共享外圆角，组内用内圆角 + 细缝）
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        // 接近底部时增量加载下一页（列表不显示底部加载条）
        if (provider.hasMore &&
            !provider.loadingSquare &&
            !provider.loadingMore &&
            notification.metrics.extentAfter < 400) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) provider.loadSquare(refresh: false);
          });
        }
        return false;
      },
      // 列表首位插入脱离横幅，下方房间卡片列表占满剩余高度。
      // 玻璃态搜索框已上提到页面 Stack 的浮层（内容从它底下滚过，玻璃才有
      // 东西可折射），这里不再占一行；顶部内衬已把搜索行高度算进去。
      child: Column(
        children: [
          if (!appBarFloats(context))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: _buildSearchField(),
            ),
          // 脱离横幅在浮层态需要避开浮顶栏（body 从 y=0 起），
          // 非浮层态保持原来的紧贴布局。
          if (appBarFloats(context) && detachBanner != null)
            Padding(
              padding: EdgeInsets.only(top: _glassTopInset(context)),
              child: detachBanner,
            )
          else
            ?detachBanner,
          Expanded(
            child: filteredRooms.isEmpty
                // 搜索过滤后无结果：轻提示（保留搜索框便于修改关键词）
                ? Center(
                    child: Text(
                      '没有匹配的房间',
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                  )
                : _tvActivateWrap(
                    M3ESegmentedList.builder(
                      itemCount: filteredRooms.length,
                      itemBuilder: (context, index) =>
                          _RoomTile(room: filteredRooms[index]),
                      margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                      padding: const EdgeInsets.all(14),
                      outerRadius: 20,
                      innerRadius: 6,
                      gap: 3,
                      // 顶部内衬放在**列表内部**：滚动时首项上移，从浮层玻璃
                      // 背后经过，prism 才能折射到真实卡片（同 favorites 页）。
                      listPadding: EdgeInsets.only(top: _glassTopInset(context)),
                      // 房间行的触觉不走 m3e（它的 haptic 只经 m3e_haptics 原生通道，
                      // 只能被「滑块调节」闸门整体拦下），改由 Dart 侧声明为 listItem。
                      haptic: M3EHapticFeedback.none,
                      onTap: (index) => _openRoomAt(filteredRooms, index),
                      // tv: 记住当前行，OK 键按下时由 _tvActivateWrap 取用
                      onFocusChange: (index, focused) {
                        if (focused) _focusedRoomIndex = index;
                      },
                    ),
                    (index) => _openRoomAt(filteredRooms, index),
                  ),
          ),
        ],
      ),
    );
  }

  /// 打开第 [index] 个房间：触屏 `onTap` 与 TV 的 OK 键共用同一条路径。
  void _openRoomAt(List<MusicRoomBrief> rooms, int index) {
    if (index < 0 || index >= rooms.length) return;
    AppHaptics.tick(HapticCategory.listItem);
    _previewThenOpen(rooms[index].roomId, rooms[index].name);
  }

  /// tv: 当前聚焦的房间行下标（由 [M3ESegmentedList.onFocusChange] 回填），
  /// 供 OK 键（[ActivateIntent]）取用。
  int _focusedRoomIndex = 0;

  /// tv: 给「自带焦点节点但不响应 OK 键」的列表补 [ActivateIntent]。
  ///
  /// ## 为什么不能像别处那样包 [DpadFocusable]
  ///
  /// [M3ESegmentedList] 的每个 item **自带**一个 `M3ESegmentedItem_N` 焦点
  /// 节点（m3e_core `m3e_segmented_item.dart:398`），且它位于 itemBuilder
  /// 内容的**外层**。包在 itemBuilder 里的 DpadFocusable 是内层节点，dpad 的
  /// 几何候选会先选中外层那个 —— 实测按下键后 `primaryFocus=M3ESegmentedItem_0`
  /// 而非 `room0`，`room0.hasFocus == false`（tmp 探针复现）。
  ///
  /// ## 那为什么按 OK 还是没反应
  ///
  /// 列表自带的节点只把 **Enter / Space 字面键**映射到 onTap
  /// （`_handleCardKeyEvent`），遥控器的 OK 是 DPAD_CENTER →
  /// `LogicalKeyboardKey.select` → `ActivateIntent`，而列表没有注册对应的
  /// Action —— 焦点落得上去、按 OK 毫无反应（2026-10-05 实测）。
  ///
  /// 故这里用列表自己的 `onFocusChange` 记住当前行，再把 ActivateIntent
  /// 接到 [onActivate] 上。触屏的 `onTap` 原样保留、零变化。
  Widget _tvActivateWrap(Widget child, ValueChanged<int> onActivate) {
    if (!kTvBuild) return child;
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (ActivateIntent intent) {
            onActivate(_focusedRoomIndex);
            return null;
          },
        ),
      },
      child: child,
    );
  }

  /// 「我的房间」视图：加载中 / 空态 / 我创建的房间列表（复用广场卡片）。
  Widget _buildMyRoomsBody(ListenTogetherProvider provider) {
    final rooms = provider.myRooms;
    final detachBanner = _buildDetachBanner(provider);
    if (provider.loadingMyRooms && rooms.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: _glassTopInset(context)),
        child: const Center(child: M3ELoadingIndicator()),
      );
    }
    if (rooms.isEmpty) {
      final cs = Theme.of(context).colorScheme;
      return ListView(
        children: [
          SizedBox(height: _glassTopInset(context)),
          ?detachBanner,
          const SizedBox(height: 100),
          Icon(Icons.meeting_room_outlined, size: 64, color: cs.outline),
          const SizedBox(height: 12),
          Center(
            child: Text(
              provider.myRoomsError ?? '还没有可管理的众乐房',
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ),
          const SizedBox(height: 6),
          Center(
            child: Text(
              '近期创建且仍有效的众乐房会显示在这里',
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: M3EFilledButton(
              onPressed: _createRoom,
              child: const Text('创建房间'),
            ),
          ),
        ],
      );
    }
    return Column(
      children: [
        ?detachBanner,
        Expanded(
          child: _tvActivateWrap(
            M3ESegmentedList.builder(
              itemCount: rooms.length,
              itemBuilder: (context, index) =>
                  _RoomTile(room: rooms[index], mine: true),
              margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              padding: const EdgeInsets.all(14),
              outerRadius: 20,
              innerRadius: 6,
              gap: 3,
              // 顶部内衬放在列表内部，内容可从浮层玻璃背后滚过（同广场 Tab）。
              listPadding: EdgeInsets.only(top: _glassTopInset(context)),
              // 同上：房间行触觉由 Dart 侧按 listItem 发出
              haptic: M3EHapticFeedback.none,
              onTap: (index) => _openRoomAt(rooms, index),
              // tv: 同上，记住当前行
              onFocusChange: (index, focused) {
                if (focused) _focusedRoomIndex = index;
              },
            ),
            (index) => _openRoomAt(rooms, index),
          ),
        ),
      ],
    );
  }
}

/// tv: [DpadFocusable] 包装器（非 TV 构建原样返回，触屏路径零变化）。
Widget _tvFocusableButton(VoidCallback? action, Widget child) {
  if (!kTvBuild) return child;
  return DpadFocusable(
    onSelect: action,
    enabled: action != null,
    child: child,
  );
}

/// 底部固定的操作按钮栏：与列表互不遮挡。
/// 左侧主操作「创建房间」，右侧次操作「房间号加入」（托盘弹出）。
class _CreateRoomBar extends StatefulWidget {
  final VoidCallback onCreate;
  final VoidCallback onJoin;

  const _CreateRoomBar({required this.onCreate, required this.onJoin});

  @override
  State<_CreateRoomBar> createState() => _CreateRoomBarState();
}

class _CreateRoomBarState extends State<_CreateRoomBar> {
  @override
  Widget build(BuildContext context) {
    // 背景交给 Scaffold：背景图模式下全局 theme 已把 scaffoldBackgroundColor
    // 置为透明，底部栏若自带 `cs.surface` 不透明打底会挡住自定义壁纸
    // （与其它页面底部栏口径不一致）。按钮自带容器色，无需再打底。
    //
    // 关键：底部遮挡高度必须**跟着底栏收起动画逐帧变化**。
    // 从 LaunchPad 进入本页时它是二级路由，navbar 会收起（500ms）——悬浮胶囊
    // 逐帧下沉。若只在 build 里取 `floatingPlayerBottomAvoidance` 快照，整页
    // 又不订阅收起动画，按钮就会停在「navbar 还在」时的满抬升位，看着被抬高。
    // 这里与 MiniPlayer 的净空层同款：订阅 collapse 逐帧源，只有最内层 Padding
    // 随帧重建，按钮子树作为 child 跨帧复用。
    final collapse = BottomChromeScope.collapseStateOf(context).animation ??
        const AlwaysStoppedAnimation<double>(1.0);
    return AnimatedBuilder(
      animation: Listenable.merge([collapse, kLiquidGlassEnabled]),
      builder: (context, child) {
        // 关键：此函数内部读的是 `chrome.animation?.value`（逐帧源），
        // 放在 AnimatedBuilder 里就会随收起动画每帧重算；宽屏同排等既有口径
        // 也一并保留，不在这里重解一遍几何。
        final glassRaise = floatingPlayerBottomAvoidance(context);
        return Material(
          type: MaterialType.transparency,
          child: SafeArea(
            top: false,
            child: Center(
              // 横屏/平板下与列表同一限宽，视觉对齐
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _kSquareMaxWidth),
                child: Padding(
                  // 底部留足高度，避免按钮贴边误触全面屏手势；再叠加胶囊抬升。
                  padding: EdgeInsets.fromLTRB(16, 10, 16, 16 + glassRaise),
                  child: child!,
                ),
              ),
            ),
          ),
        );
      },
      // 按钮子树跨帧缓存：逐帧只更新上面的 Padding，不重建玻璃按钮。
      child: Row(
        children: [
          // 左右等宽：创建房间与房间号加入同为一级操作
          // tv: M3E 按钮不带焦点节点，TV 下包成 DpadFocusable 才能选中。
          // 点击仍走按钮自身的 onPressed（内层手势优先于外层
          // DpadFocusable 的 GestureDetector），onSelect 只服务 OK 键。
          Expanded(
            child: _tvFocusableButton(
              widget.onCreate,
              kLiquidGlassSupported && kLiquidGlassEnabled.value
                  ? GlassPillButton(
                      onPressed: widget.onCreate,
                      primary: true,
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.add),
                          SizedBox(width: 8),
                          Text('创建房间'),
                        ],
                      ),
                    )
                  : M3EFilledButton(
                      onPressed: widget.onCreate,
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.add),
                          SizedBox(width: 8),
                          Text('创建房间'),
                        ],
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _tvFocusableButton(
              widget.onJoin,
              kLiquidGlassSupported && kLiquidGlassEnabled.value
                  ? GlassPillButton(
                      onPressed: widget.onJoin,
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.dialpad, size: 18),
                          SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              '房间号加入',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    )
                  : M3EOutlinedButton(
                      onPressed: widget.onJoin,
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.dialpad, size: 18),
                          SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              '房间号加入',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 房间卡片内容（卡片外壳由 [M3ESegmentedList] 提供，此处只放内容）。
class _RoomTile extends StatelessWidget {
  final MusicRoomBrief room;

  /// 「我的房间」视图下显示归属徽标。
  final bool mine;

  const _RoomTile({required this.room, this.mine = false});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // 优先当前播放歌曲的专辑封面，缺失时回落房间背景图
    final coverUrl = room.thumbnailUrl;
    return Row(
      children: [
        // 封面统一走 RoomCoverImage：磁盘缓存 + 圆角与音符占位由组件承担
        SizedBox(
          width: 56,
          height: 56,
          child: RoomCoverImage(
            url: coverUrl,
            iconSize: 24,
            customRadius: BorderRadius.circular(12),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      room.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  if (mine) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: cs.primaryContainer,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '我的房间',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: cs.onPrimaryContainer,
                            ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              if (room.currentSongName.isNotEmpty)
                Text(
                  '正在播：${room.currentSongName}'
                  '${room.currentArtistName.isNotEmpty ? " - ${room.currentArtistName}" : ""}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.primary),
                )
              else if (room.notice.isNotEmpty)
                Text(
                  room.notice,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.person, size: 14, color: cs.onSurfaceVariant),
                  const SizedBox(width: 4),
                  Text(
                    // 上游广场不提供容量，未知（0）时只显示在线人数
                    room.capacity > 0
                        ? '${room.memberCount}/${room.capacity}'
                        : '${room.memberCount}',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  if (room.ownerName.isNotEmpty) ...[
                    const SizedBox(width: 12),
                    Flexible(
                      child: Text(
                        '房主 ${room.ownerName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        Icon(Icons.chevron_right, color: cs.onSurfaceVariant),
      ],
    );
  }
}
