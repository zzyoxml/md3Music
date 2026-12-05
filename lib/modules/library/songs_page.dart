import 'package:material_ui/material_ui.dart';
import '../../widgets/app_empty_state.dart';
import 'package:provider/provider.dart';

import '../../core/layout/glass_dock_raise.dart';
import '../../data/models/song.dart';
import '../../providers/player_provider.dart';
import '../../widgets/song_list_item.dart';
import 'songs_toolbar.dart';

/// 本地音乐「曲目」页。
///
/// 随机播放 / 定位 / 排序三枚按钮已上提到**页面顶栏**（见
/// [SongsToolbarActions]），本页只负责列表与滚动定位；排序状态由外部
/// 注入的 [SongsToolbarController] 持有，两边共享同一份真值。
class SongsPage extends StatefulWidget {
  final List<Song> songs;

  /// 顶栏工具条控制器；为空时本页自建一个。
  final SongsToolbarController? toolbar;

  /// 是否在**列表上方自带一行**随机/定位/排序。
  ///
  /// 本地音乐页把这些按钮提到页面顶栏（用户要求），故传 `false`；
  /// 其它复用本页的地方（收藏 tab、远程存储）保持原有的一行工具条。
  final bool showHeaderActions;

  /// 列表顶部内衬：玻璃态传入顶栏总高，内容滚到栏下时可被页签玻璃采样。
  final double topInset;

  const SongsPage({
    super.key,
    required this.songs,
    this.toolbar,
    this.showHeaderActions = true,
    this.topInset = 0,
  });

  @override
  State<SongsPage> createState() => _SongsPageState();
}

class _SongsPageState extends State<SongsPage> {
  SongsToolbarController? _ownToolbar;
  final ScrollController _scrollController = ScrollController();
  // 定位目标项的索引与 GlobalKey：滚到位后用 ensureVisible 精确对齐。
  GlobalKey? _targetItemKey;
  int _targetScrollIndex = -1;

  SongsToolbarController get _toolbar =>
      widget.toolbar ?? (_ownToolbar ??= SongsToolbarController());

  @override
  void initState() {
    super.initState();
    // 独立使用时自建控制器，需要自己加载/注册；外部注入时由页面负责。
    if (widget.toolbar == null) {
      _ownToolbar = SongsToolbarController()..load();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _toolbar
        ..onShuffle = _shuffle
        ..onLocate = () => _scrollToCurrentSong(_currentIndex());
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _ownToolbar?.dispose();
    super.dispose();
  }

  List<Song> get _sortedSongs => _toolbar.sort(widget.songs);

  int _currentIndex() {
    final songs = _sortedSongs;
    final currentId = context.read<PlayerProvider>().currentSong?.id;
    if (currentId == null || songs.isEmpty) return -1;
    return songs.indexWhere((s) => s.id == currentId);
  }

  void _shuffle() {
    final songs = _sortedSongs;
    if (songs.isEmpty || blockedByRoomOwnership(context)) return;
    final shuffled = List<Song>.from(songs)..shuffle();
    context.read<PlayerProvider>().playPlaylist(shuffled, 0);
  }

  /// 定位当前播放歌曲并在视口中居中。
  ///
  /// 行高不是常量：SongListItem 的高度取封面（52）与文字列（随 uiScale
  /// 0.5~2.0 变化）中较高者，故不能用固定值换算偏移。这里改为从
  /// ScrollPosition 反推实测行高——本列表所有项等高，此时 Flutter 对
  /// SliverChildBuilderDelegate 的 extent 估算恰好精确——再用 GlobalKey +
  /// ensureVisible 做最终对齐，消除任何残余偏差。
  Future<void> _scrollToCurrentSong(int index) async {
    if (index < 0 || !_scrollController.hasClients) return;
    final songs = _sortedSongs;

    setState(() {
      _targetScrollIndex = index;
      _targetItemKey = GlobalKey();
    });

    final position = _scrollController.position;
    final viewport = position.viewportDimension;
    // 反推实测行高（列表所有项等高）
    final rowHeight = (position.maxScrollExtent + viewport) / songs.length;
    final target = (index * rowHeight - viewport / 2 + rowHeight / 2).clamp(
      0.0,
      position.maxScrollExtent,
    );
    await _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
    );
    if (!mounted) return;

    // 滚动后目标项已构建：精确居中
    final targetContext = _targetItemKey?.currentContext;
    if (targetContext != null && targetContext.mounted) {
      await Scrollable.ensureVisible(
        targetContext,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        alignment: 0.5,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final songs = _sortedSongs;
    final currentIndex = _currentIndex();
    // 顶栏的定位按钮可用性由本页回填（hasClients 在首帧必为 false，
    // 故不能在此处直接作为禁用依据，实际检查在 _scrollToCurrentSong）。
    _toolbar.setCanLocate(currentIndex >= 0);
    // 顶栏按钮与列表分处两棵树：空态时顶栏也得知道，否则会挂着排序按钮
    // 却没有任何内容（收藏 tab 的搜索无匹配就是这种情况）。
    _toolbar.setHasSongs(songs.isNotEmpty);

    if (songs.isEmpty) {
      return const AppEmptyState.text(title: '暂无歌曲');
    }

    final Widget list = ListView.builder(
      controller: _scrollController,
      // SongListItem 自带 10dp 内衬，补齐到页面的 16dp；底部保留播放栏占位，
      // 玻璃模式下再叠加悬浮胶囊的 Dock 抬升量（否则末项被胶囊压住）。
      padding: EdgeInsets.fromLTRB(
        6,
        widget.topInset + 8,
        6,
        16 +
            MediaQuery.paddingOf(context).bottom +
            floatingPlayerBottomAvoidance(context),
      ),
      itemCount: songs.length,
      itemBuilder: (context, index) {
        return SongListItem(
          // 定位目标项挂 GlobalKey，供 ensureVisible 精确对齐
          key: index == _targetScrollIndex ? _targetItemKey : null,
          song: songs[index],
          onTap: () {
            if (blockedByRoomOwnership(context)) return;
            context.read<PlayerProvider>().playPlaylist(songs, index);
          },
          onMoreTap: () {},
        );
      },
    );

    // 本地音乐页：按钮在顶栏，这里只给列表。
    if (!widget.showHeaderActions) return list;

    // 其它复用点（收藏 tab / 远程存储）：保留原「一行工具条 + 列表」结构。
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Text(
                '${songs.length} 首歌曲',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              SongsToolbarActions(controller: _toolbar),
            ],
          ),
        ),
        Expanded(child: list),
      ],
    );
  }
}
