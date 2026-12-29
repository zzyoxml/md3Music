import 'package:material_ui/material_ui.dart';
import '../../widgets/app_empty_state.dart';
import 'package:provider/provider.dart';

import '../../core/layout/adaptive_navigator.dart';
import '../../core/layout/adaptive_content_grid.dart';
import '../../core/layout/glass_dock_raise.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/utils/app_toast.dart';
import '../../data/models/music_folder.dart';
import '../../data/models/song.dart';
import '../../providers/library_provider.dart';
import '../../providers/listen_together_provider.dart';
import '../../providers/player_provider.dart';
import '../../widgets/app_animation.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_dialog.dart';
import '../../widgets/glass_floating_header.dart';
import '../../widgets/song_list_item.dart';
import '../player/secondary_mini_player.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import 'folders_toolbar.dart';

class FoldersPage extends StatefulWidget {
  final List<MusicFolder> folders;

  /// 网格顶部内衬：玻璃态传入顶栏总高，内容滚到栏下时可被页签玻璃采样。
  final double topInset;

  /// 多选工具条控制器；为空时本页自建一个。
  final FoldersToolbarController? toolbar;

  /// 是否在**列表上方自带一行**计数 + 多选 / 全选 / 移除按钮。
  ///
  /// 本地音乐页把这些按钮提到页面顶栏（用户要求，见 [FoldersToolbarActions]），
  /// 故传 `false`。**宿主若用透明浮顶栏（`extendBodyBehindAppBar`），必须传
  /// false**：那一行会落在顶栏矩形内，被 `GlassTopMask` 盖住且被 `AppBar` 的
  /// `Material` 吞掉点击（本轮报障的根因）。
  final bool showHeaderActions;

  const FoldersPage({
    super.key,
    required this.folders,
    this.topInset = 0,
    this.toolbar,
    this.showHeaderActions = true,
  });

  @override
  State<FoldersPage> createState() => _FoldersPageState();
}

class _FoldersPageState extends State<FoldersPage> {
  FoldersToolbarController? _ownToolbar;

  FoldersToolbarController get _toolbar =>
      widget.toolbar ?? (_ownToolbar ??= FoldersToolbarController());

  @override
  void initState() {
    super.initState();
    _registerRemove();
  }

  @override
  void didUpdateWidget(covariant FoldersPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // controller 换身份时把「移除」回调挪到新的那份上。
    if (oldWidget.toolbar != widget.toolbar) _registerRemove();
  }

  @override
  void dispose() {
    // 外部注入的 controller 归宿主释放。**不在这里清掉 onRemoveSelected**：
    // TabBarView 会销毁滚走的页签，清掉会让顶栏的「移除」在切回前一直禁用；
    // 悬空的回调由 [_removeSelected] 的 mounted 守卫兜住（无操作）。
    _ownToolbar?.dispose();
    super.dispose();
  }

  void _registerRemove() {
    _toolbar.onRemoveSelected = _removeSelected;
    // 立即回填一次，顶栏首帧就是正确状态（列表首帧也会再 sync，幂等）。
    _toolbar.syncFolders(widget.folders.map((folder) => folder.path));
  }

  Future<void> _removeSelected() async {
    if (!mounted) return;
    final targets = Set<String>.of(_toolbar.selected);
    if (targets.isEmpty || _toolbar.removing) return;
    final confirmed = await showGlassConfirmDialog(
      context: context,
      title: '移除 ${targets.length} 个文件夹？',
      content:
          '仅移除本地音乐索引，文件夹及其歌曲将不再显示，也不会被重新扫描加入。设备上的音频文件会保留，可通过加号重新添加文件夹。',
      confirmText: '移除索引',
    );
    if (confirmed != true || !mounted) return;
    _toolbar.setRemoving(true);
    try {
      await context.read<LibraryProvider>().removeFoldersFromIndex(targets);
      if (!mounted) return;
      _toolbar.clearSelection();
      showToast('已移除文件夹索引，音频文件已保留');
    } catch (_) {
      if (mounted) showToast('移除失败，请重试');
    } finally {
      if (mounted) _toolbar.setRemoving(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final folders = widget.folders;

    // 回填可见项：剔除已被移除的选中路径，列表清空时自动退出多选。
    // 放在空列表早退**之前**：重新扫描把目录清空时也要收敛选中集合。
    _toolbar.syncFolders(folders.map((folder) => folder.path));

    if (folders.isEmpty) {
      return const AppEmptyState.text(title: '暂无文件夹');
    }

    final grid = ContentEntrance(
      child: AdaptiveContentGrid(
        targetExtent: 320,
        childAspectRatio: 4,
        padding: EdgeInsets.fromLTRB(
          16,
          widget.topInset + 16,
          16,
          16 +
              MediaQuery.paddingOf(context).bottom +
              floatingPlayerBottomAvoidance(context),
        ),
        itemCount: folders.length,
        itemBuilder: (context, index) {
          final folder = folders[index];
          return ListenableBuilder(
            listenable: _toolbar,
            builder: (context, _) {
              final selecting = _toolbar.selecting;
              return ListTile(
                // tv: 长按进入多选不接 D-pad（TV 多选经顶栏「多选」按钮进入，
                // ListTile 本身原生可聚焦、OK=打开/切换勾选）
                leading: selecting
                    ? Checkbox(
                        value: _toolbar.selected.contains(folder.path),
                        onChanged: _toolbar.removing
                            ? null
                            : (_) => _toolbar.toggle(folder.path),
                      )
                    : const Icon(Icons.folder),
                title: Text(
                  folder.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text('${folder.songCount} 首歌曲'),
                trailing: selecting ? null : const Icon(Icons.chevron_right),
                onLongPress: _toolbar.removing
                    ? null
                    : () {
                        if (_toolbar.selecting) {
                          _toolbar.toggle(folder.path);
                        } else {
                          _toolbar.selectOnly(folder.path);
                        }
                      },
                onTap: _toolbar.removing
                    ? null
                    : () {
                        if (_toolbar.selecting) {
                          _toolbar.toggle(folder.path);
                          return;
                        }
                        // 清除搜索框及其焦点历史，避免详情返回时恢复焦点弹出输入法。
                        FocusManager.instance.primaryFocus?.unfocus();
                        FocusManager.instance.applyFocusChangesIfNeeded();
                        AdaptiveNav.openDetail(
                          context,
                          (_) => FolderSongsPage(folder: folder),
                        );
                      },
              );
            },
          );
        },
      ),
    );

    // 本地音乐页：按钮在顶栏，这里只给网格。
    if (!widget.showHeaderActions) return grid;

    // 独立使用（单测 / 其它复用点）：保留原「一行工具条 + 列表」结构。
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: ListenableBuilder(
            listenable: _toolbar,
            builder: (context, _) => Row(
              children: [
                Text(
                  _toolbar.selecting
                      ? '已选 ${_toolbar.selectedCount} 个'
                      : '${folders.length} 个文件夹',
                ),
                const Spacer(),
                if (_toolbar.selecting) ...[
                  TextButton(
                    onPressed: _toolbar.removing
                        ? null
                        : _toolbar.toggleSelectAll,
                    child: Text(
                      _toolbar.allSelected ? '取消全选' : '全选',
                    ),
                  ),
                  AppIconButton(
                    tooltip: '移除所选文件夹索引',
                    onPressed: _toolbar.canRemove
                        ? _toolbar.onRemoveSelected
                        : null,
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
                TextButton(
                  onPressed:
                      _toolbar.removing ? null : _toolbar.toggleSelecting,
                  child: Text(_toolbar.selecting ? '完成' : '多选'),
                ),
              ],
            ),
          ),
        ),
        Expanded(child: grid),
      ],
    );
  }
}

class FolderSongsPage extends StatelessWidget {
  final MusicFolder folder;

  const FolderSongsPage({super.key, required this.folder});

  /// 一起听房主在房间里：本地音乐不能本地起播（与 SongsPage 同口径）。
  bool _blockedByRoomOwnership(BuildContext context) {
    final session = context.read<ListenTogetherProvider>().session;
    if (session == null || !session.isOwner) return false;
    showToast('当前是「一起听」房主，房间里只能播放房间歌单中的在线歌曲', long: true);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // 液态玻璃开关翻转时本页必须自己重建：GlassLayer 只换宿主 Scope，
    // 缓存的页面子树不会重跑 build，否则 extendBodyBehindAppBar / 栏体透明度 /
    // 顶部内衬会一直停在旧值（charts_page 的既有教训）。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final library = context.read<LibraryProvider>();
    final songs = library.getSongsInFolder(folder.path);
    final bool glass = glassAppBarFloats();
    // 毛玻璃顶栏（与液态玻璃互斥）：沿用同一套「浮顶栏 + 浮层计数行」布局。
    final bool floats = glass || frostAppBarFloats(context);

    return Scaffold(
      // 玻璃 / 毛玻璃态 body 延伸到顶栏下：歌曲列表才能滚到栏底遮罩背后透出。
      extendBodyBehindAppBar: floats,
      // 五件套走 [glassAppBar]；本页顶栏没有 bottom，遮罩铺满整条栏。
      appBar: glassAppBar(
        context,
        leading: glassBackLeading(context),
        title: Text(
          folder.displayName,
          style: Theme.of(
            context,
          ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
      body: SecondaryMiniPlayerHost(
        child: songs.isEmpty
            ? Center(
                child: Text(
                  '此文件夹暂无歌曲',
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            // 计数行 + 列表。玻璃态计数行必须是**浮层**：若留在 Column 里占位，
            // 列表从它下方才开始，顶栏遮罩背后永远是空白的页面底，玻璃透不出
            // 内容（与云盘页 / 设置页同一条教训）。
            : floats
            ? GlassFloatingHeader(
                topInset: glassTopContentInset(context),
                header: _buildCountRow(context, songs),
                child: _buildSongList(context, songs),
              )
            : Column(
                children: [
                  _buildCountRow(context, songs),
                  Expanded(child: _buildSongList(context, songs)),
                ],
              ),
      ),
    );
  }

  /// 计数行：`N 首歌曲` + 随机播放。
  Widget _buildCountRow(BuildContext context, List<Song> songs) {
    return Padding(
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
          AppIconButton(
            icon: const Icon(Icons.shuffle),
            tooltip: '随机播放',
            onPressed: () {
              if (_blockedByRoomOwnership(context)) return;
              final shuffled = List<Song>.from(songs)..shuffle();
              context.read<PlayerProvider>().playPlaylist(shuffled, 0);
            },
          ),
        ],
      ),
    );
  }

  /// 歌曲列表。玻璃态不写 padding：让位由 [GlassFloatingHeader] 经 MediaQuery
  /// 注入，ListView 会消费成 `padding.top`，视口仍从 y=0 铺满。
  Widget _buildSongList(BuildContext context, List<Song> songs) {
    return ListView.builder(
      itemCount: songs.length,
      itemBuilder: (context, index) {
        return SongListItem(
          song: songs[index],
          onTap: () {
            if (_blockedByRoomOwnership(context)) return;
            context.read<PlayerProvider>().playPlaylist(songs, index);
          },
        );
      },
    );
  }
}
