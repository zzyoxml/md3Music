import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/remote/tv_hint_bar.dart';
import '../../core/remote/tv_menu_key_shortcuts.dart';
import '../../data/models/song.dart';
import '../../providers/player_provider.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/player_playlist_view.dart';
import '../coverflow/coverflow_page.dart';
import 'tv_player_stage.dart';

enum _TvPlaylistPageMode { coverflow, itemActions, manage, clearConfirm, sort, edit }

/// 与 [buildTvPlaylistPushRoute] 的整页推入时长保持同源；
/// 背景固定，仅前景 UI 使用这组曲线完成入场/退场。
const Curve _kTvPlaylistForegroundEnterCurve = Cubic(0.05, 0.7, 0.1, 1);

/// TV 播放列表整页：复用现有封面流视觉与 TV 翻页交互，替代旧的横向卡片队列覆盖层。
///
/// - 进入时居中当前播放曲（`player.currentIndex`）；
/// - ←→ 翻页、OK 播放居中曲、菜单键打开当前项操作面板；
/// - 模式条（随机 / 循环 / 心动）与管理（清空二次确认 / 排序 / 编辑排序）沿用
///   原队列覆盖层的数据层与 `PlayerPlaylistView` 能力，不重写队列逻辑。
class TvPlaylistPage extends StatefulWidget {
  const TvPlaylistPage({
    super.key,
    this.useAmColors = false,
    this.backgroundBuilder,
  });

  /// 编辑排序页内嵌 [PlayerPlaylistView] 的配色口径（AM 深色 / MD 主题色）。
  final bool useAmColors;

  /// 由播放页注入的背景层（跟随当前 MD / AM 播放页原有背景）。
  final WidgetBuilder? backgroundBuilder;

  @override
  State<TvPlaylistPage> createState() => _TvPlaylistPageState();
}

class _TvPlaylistPageState extends State<TvPlaylistPage> {
  _TvPlaylistPageMode _mode = _TvPlaylistPageMode.coverflow;
  int _centeredIndex = 0;
  final PlaylistScrollAnchor _editScrollAnchor = PlaylistScrollAnchor();
  final FocusNode _coverflowFocus = FocusNode(
    debugLabel: 'tv/playlist-coverflow',
  );
  final FocusNode _topBarBackFocus = FocusNode(
    debugLabel: 'tv/playlist-back',
  );

  /// 当前路由入场动画（背景固定，只驱动前景 UI 淡入 / 上浮）。
  Animation<double>? _routeAnimation;
  Animation<double>? _routeCurved;
  Animation<Offset>? _routeSlide;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (!identical(animation, _routeAnimation)) {
      _routeAnimation = animation;
      final curved = animation?.drive(
        CurveTween(curve: _kTvPlaylistForegroundEnterCurve),
      );
      _routeCurved = curved;
      _routeSlide = curved == null
          ? null
          : Tween<Offset>(
              begin: const Offset(0, 0.08),
              end: Offset.zero,
            ).animate(curved);
    }
  }

  @override
  void initState() {
    super.initState();
    final player = context.read<PlayerProvider>();
    final count = player.playlist.length;
    _centeredIndex = count == 0 ? 0 : player.currentIndex.clamp(0, count - 1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusCoverflowSoon();
    });
  }

  @override
  void dispose() {
    _editScrollAnchor.dispose();
    _coverflowFocus.dispose();
    _topBarBackFocus.dispose();
    super.dispose();
  }

  void _focusCoverflowSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _mode != _TvPlaylistPageMode.coverflow) return;
      if (_coverflowFocus.context != null && _coverflowFocus.canRequestFocus) {
        _coverflowFocus.requestFocus();
      }
    });
  }

  void _goBack() {
    TvHintBarScope.clear();
    switch (_mode) {
      case _TvPlaylistPageMode.coverflow:
        Navigator.of(context).maybePop();
      case _TvPlaylistPageMode.itemActions:
        setState(() => _mode = _TvPlaylistPageMode.coverflow);
        _focusCoverflowSoon();
      case _TvPlaylistPageMode.manage:
        setState(() => _mode = _TvPlaylistPageMode.coverflow);
        _focusCoverflowSoon();
      case _TvPlaylistPageMode.clearConfirm:
      case _TvPlaylistPageMode.sort:
      case _TvPlaylistPageMode.edit:
        setState(() => _mode = _TvPlaylistPageMode.manage);
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keySet = Dpad.keySetOf(context);
    final direction = keySet.directionOf(event.logicalKey);
    // 封面流焦点覆盖整屏，几何方向搜索找不到叠在顶部的按钮：
    // 按上键时显式把焦点交给顶栏返回钮，之后左右键在顶栏按钮间移动。
    if (_mode == _TvPlaylistPageMode.coverflow &&
        direction == TraversalDirection.up &&
        _coverflowFocus.hasFocus &&
        _topBarBackFocus.context != null &&
        _topBarBackFocus.canRequestFocus) {
      _topBarBackFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (!keySet.isBack(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    _goBack();
    return KeyEventResult.handled;
  }

  KeyEventResult _onTopBarKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final direction = Dpad.keySetOf(context).directionOf(event.logicalKey);
    if (direction == TraversalDirection.down) {
      if (_coverflowFocus.context != null &&
          _coverflowFocus.canRequestFocus) {
        _coverflowFocus.requestFocus();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _openItemActions() {
    TvHintBarScope.clear();
    setState(() => _mode = _TvPlaylistPageMode.itemActions);
  }

  void _returnToCoverflowWithIndex(int index) {
    setState(() {
      _centeredIndex = index;
      _mode = _TvPlaylistPageMode.coverflow;
    });
    _focusCoverflowSoon();
  }

  KugouSongDetail _toDetail(Song song) {
    return KugouSongDetail(
      hash: song.id,
      albumId: song.albumId,
      albumName: song.album.isEmpty ? null : song.album,
      artistId: song.artistId,
      artistName: song.artist,
      artistCredits: song.artistCredits,
      songName: song.displayName,
      duration: song.duration.inSeconds,
      albumAudioId: song.albumAudioId,
      artworkUri: song.artworkUri,
      fileId: song.fileId,
      playlistSort: song.playlistSort,
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    final playlist = player.playlist;
    if (playlist.isNotEmpty && _centeredIndex >= playlist.length) {
      _centeredIndex = playlist.length - 1;
    }
    if (playlist.isEmpty) {
      _centeredIndex = 0;
    }
    final fallbackBg = widget.useAmColors
        ? Colors.black
        : Theme.of(context).colorScheme.surface;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKeyEvent,
      child: TvMenuKeyShortcuts(
        onMenu: _mode == _TvPlaylistPageMode.coverflow && playlist.isNotEmpty
            ? _openItemActions
            : null,
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: widget.backgroundBuilder?.call(context) ??
                    ColoredBox(color: fallbackBg),
              ),
              _buildAnimatedForeground(context, player),
            ],
          ),
        ),
      ),
    );
  }

  /// 一镜到底：背景层常驻不动，前景 UI 单独跟随路由动画淡入 / 上浮。
  ///
  /// 页面内切到操作面板 / 管理 / 排序 / 编辑时，外层 Stack 与背景不重建，
  /// 仅 [_buildModeContent] 做轻量的元素替换动效。
  Widget _buildAnimatedForeground(
    BuildContext context,
    PlayerProvider player,
  ) {
    final foreground = SafeArea(
      child: _buildModeContent(context, player),
    );
    final curved = _routeCurved;
    final slide = _routeSlide;
    if (curved == null || slide == null) return foreground;
    // 始终保留同一层动画包裹，动画到 1 时不切换树结构，避免前景子树重建
    // 导致封面流 FocusNode 脱离 / 焦点丢失。
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(position: slide, child: foreground),
    );
  }

  Widget _buildModeContent(BuildContext context, PlayerProvider player) {
    final content = switch (_mode) {
      _TvPlaylistPageMode.coverflow => _buildCoverflowPage(context, player),
      _TvPlaylistPageMode.itemActions => _buildItemActions(player),
      _TvPlaylistPageMode.manage => _buildManagePage(),
      _TvPlaylistPageMode.clearConfirm => _buildClearConfirm(player),
      _TvPlaylistPageMode.sort => _buildSortPage(player),
      _TvPlaylistPageMode.edit => _buildEditPage(),
    };
    return TweenAnimationBuilder<double>(
      key: ValueKey<_TvPlaylistPageMode>(_mode),
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      child: content,
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: FractionalTranslation(
          translation: Offset(0, (1 - value) * 0.035),
          child: child,
        ),
      ),
    );
  }

  Widget _buildCoverflowPage(BuildContext context, PlayerProvider player) {
    final playlist = player.playlist;
    final cs = Theme.of(context).colorScheme;
    final fg = widget.useAmColors ? Colors.white : cs.onSurface;
    if (playlist.isEmpty) {
      return Stack(
        children: [
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.queue_music,
                  size: 56,
                  color: fg.withValues(alpha: 0.5),
                ),
                const SizedBox(height: 12),
                Text(
                  '播放队列为空',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: fg,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ],
            ),
          ),
          Positioned(
            left: 20,
            top: 10,
            child: TvPlayerPill(
              icon: Icons.arrow_back,
              label: '返回',
              amStyle: widget.useAmColors,
              autofocus: true,
              debugLabel: 'tv/playlist-back',
              hint: '返回播放页',
              onSelect: _goBack,
            ),
          ),
        ],
      );
    }

    final details = playlist.map(_toDetail).toList();
    final index = _centeredIndex.clamp(0, playlist.length - 1);
    final currentSong = playlist[index];
    final isCurrent = index == player.currentIndex;
    return Stack(
      children: [
        Positioned.fill(
          child: CoverFlowView(
            focusNode: _coverflowFocus,
            autofocus: true,
            songs: details,
            initialIndex: index,
            showInfoBar: false,
            playingIndex: player.currentIndex,
            onPageChanged: (i) {
              if (i != _centeredIndex) {
                setState(() => _centeredIndex = i);
              }
            },
            onRefresh: () async {},
            onTvCenterSelect: (i) {
              player.playSongAt(i);
              if (i != _centeredIndex) {
                setState(() => _centeredIndex = i);
              }
            },
            onTvMenu: _openItemActions,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onTopBarKeyEvent,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
              child: Row(
                children: [
                  TvPlayerPill(
                    icon: Icons.arrow_back,
                    label: '返回',
                    amStyle: widget.useAmColors,
                    focusNode: _topBarBackFocus,
                    debugLabel: 'tv/playlist-back',
                    hint: '返回播放页',
                    onSelect: _goBack,
                  ),
                  const SizedBox(width: 16),
                  Text(
                    '播放列表',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: fg,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const Spacer(),
                  _buildModeBar(context, player),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: IgnorePointer(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${currentSong.displayName} — ${currentSong.artist}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: fg,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${index + 1} / ${playlist.length}'
                    '${isCurrent ? ' · 正在播放' : ''}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: fg.withValues(alpha: 0.72),
                        ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '←→ 翻页 · OK 播放居中曲 · 菜单 操作面板 · 返回 退出',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: fg.withValues(alpha: 0.58),
                        ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildModeBar(BuildContext context, PlayerProvider player) {
    final loopLabel = switch (player.loopMode) {
      AppLoopMode.off => '循环：关',
      AppLoopMode.all => '循环：列表',
      AppLoopMode.one => '循环：单曲',
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        TvPlayerPill(
          icon: Icons.shuffle,
          label: '随机',
          amStyle: widget.useAmColors,
          selected: player.shuffleEnabled,
          debugLabel: 'tv/playlist-mode-shuffle',
          hint: '切换随机播放',
          onSelect: () => player.toggleShuffle(),
        ),
        const SizedBox(width: 8),
        TvPlayerPill(
          icon: switch (player.loopMode) {
            AppLoopMode.off => Icons.repeat_outlined,
            AppLoopMode.all => Icons.repeat,
            AppLoopMode.one => Icons.repeat_one,
          },
          label: loopLabel,
          amStyle: widget.useAmColors,
          selected: player.loopMode != AppLoopMode.off,
          debugLabel: 'tv/playlist-mode-loop',
          hint: '切换循环模式',
          onSelect: () {
            final next = switch (player.loopMode) {
              AppLoopMode.off => AppLoopMode.all,
              AppLoopMode.all => AppLoopMode.one,
              AppLoopMode.one => AppLoopMode.off,
            };
            player.setLoopMode(next);
          },
        ),
        const SizedBox(width: 8),
        TvPlayerPill(
          icon: Icons.favorite,
          label: '心动',
          amStyle: widget.useAmColors,
          selected: player.heartbeatEnabled,
          debugLabel: 'tv/playlist-mode-heartbeat',
          hint: '切换心动模式',
          onSelect: () => player.setHeartbeat(!player.heartbeatEnabled),
        ),
        const SizedBox(width: 8),
        TvPlayerPill(
          icon: Icons.tune,
          label: '管理',
          amStyle: widget.useAmColors,
          debugLabel: 'tv/playlist-manage',
          hint: '播放列表管理',
          onSelect: () {
            TvHintBarScope.clear();
            setState(() => _mode = _TvPlaylistPageMode.manage);
          },
        ),
      ],
    );
  }

  Widget _buildSubPageShell({
    required String title,
    required Widget child,
  }) {
    final cs = Theme.of(context).colorScheme;
    final fg = widget.useAmColors ? Colors.white : cs.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          child: Row(
            children: [
              TvPlayerPill(
                icon: Icons.arrow_back,
                label: '返回',
                amStyle: widget.useAmColors,
                onSelect: _goBack,
                debugLabel: 'tv/playlist-sub-back',
              ),
              const SizedBox(width: 16),
              Text(
                title,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ],
          ),
        ),
        Expanded(child: child),
      ],
    );
  }

  Widget _buildActionList(List<Widget> actions) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          children: [
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              actions[i],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildItemActions(PlayerProvider player) {
    final playlist = player.playlist;
    if (playlist.isEmpty) {
      return _buildSubPageShell(
        title: '歌曲操作',
        child: _buildActionList([
          _PlaylistActionTile(
            icon: Icons.arrow_back,
            label: '返回播放列表',
            autofocus: true,
            onSelect: _goBack,
          ),
        ]),
      );
    }
    final index = _centeredIndex.clamp(0, playlist.length - 1);
    final song = playlist[index];
    return _buildSubPageShell(
      title: '歌曲操作 · ${song.displayName}',
      child: _buildActionList([
        _PlaylistActionTile(
          icon: Icons.play_arrow,
          label: '立即播放',
          autofocus: true,
          onSelect: () {
            player.playSongAt(index);
            _returnToCoverflowWithIndex(index);
          },
        ),
        _PlaylistActionTile(
          icon: Icons.arrow_upward,
          label: '上移',
          onSelect: index <= 0
              ? null
              : () {
                  player.reorderPlaylist(index, index - 1);
                  _returnToCoverflowWithIndex(index - 1);
                },
        ),
        _PlaylistActionTile(
          icon: Icons.arrow_downward,
          label: '下移',
          onSelect: index >= playlist.length - 1
              ? null
              : () {
                  player.reorderPlaylist(index, index + 2);
                  _returnToCoverflowWithIndex(index + 1);
                },
        ),
        _PlaylistActionTile(
          icon: Icons.playlist_remove,
          label: '从此队列移除',
          destructive: true,
          onSelect: () async {
            await player.removeFromPlaylist(index);
            if (!mounted) return;
            final remaining = player.playlist.length;
            _returnToCoverflowWithIndex(
              remaining == 0 ? 0 : (index - 1).clamp(0, remaining - 1),
            );
          },
        ),
        _PlaylistActionTile(
          icon: Icons.reorder,
          label: '编辑排序',
          onSelect: () => setState(() => _mode = _TvPlaylistPageMode.edit),
        ),
      ]),
    );
  }

  Widget _buildManagePage() {
    return _buildSubPageShell(
      title: '列表管理',
      child: _buildActionList([
        _PlaylistActionTile(
          icon: Icons.sort,
          label: '排序方式',
          subtitle: '播放顺序 / 标题 / 时长',
          autofocus: true,
          onSelect: () => setState(() => _mode = _TvPlaylistPageMode.sort),
        ),
        _PlaylistActionTile(
          icon: Icons.reorder,
          label: '编辑排序',
          subtitle: '竖向列表 · 复用 TvReorderItem 遥控排序',
          onSelect: () => setState(() => _mode = _TvPlaylistPageMode.edit),
        ),
        _PlaylistActionTile(
          icon: Icons.delete_sweep_outlined,
          label: '清空队列',
          subtitle: '需二次确认（等价全选删除）',
          destructive: true,
          onSelect: () => setState(() => _mode = _TvPlaylistPageMode.clearConfirm),
        ),
        _PlaylistActionTile(
          icon: Icons.arrow_back,
          label: '返回播放列表',
          onSelect: _goBack,
        ),
      ]),
    );
  }

  Widget _buildClearConfirm(PlayerProvider player) {
    final count = player.playlist.length;
    return _buildSubPageShell(
      title: '清空队列？',
      child: _buildActionList([
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Text(
            count == 0 ? '当前队列已是空的。' : '将移除当前队列里的全部 $count 首歌曲。',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: widget.useAmColors
                      ? Colors.white70
                      : Theme.of(context).colorScheme.onSurface,
                ),
          ),
        ),
        _PlaylistActionTile(
          icon: Icons.close,
          label: '取消',
          autofocus: true,
          onSelect: () => setState(() => _mode = _TvPlaylistPageMode.manage),
        ),
        _PlaylistActionTile(
          icon: Icons.delete_forever_outlined,
          label: '确认清空',
          destructive: true,
          onSelect: count == 0
              ? null
              : () async {
                  await player.clearPlaylist();
                  if (!mounted) return;
                  _returnToCoverflowWithIndex(0);
                },
        ),
      ]),
    );
  }

  Widget _buildSortPage(PlayerProvider player) {
    void apply(PlaylistSortBy by, {bool ascending = true}) {
      if (by == PlaylistSortBy.queue) {
        setState(() => _mode = _TvPlaylistPageMode.manage);
        return;
      }
      player.sortPlaylist(by, ascending: ascending);
      setState(() => _mode = _TvPlaylistPageMode.manage);
    }

    return _buildSubPageShell(
      title: '排序方式',
      child: _buildActionList([
        _PlaylistActionTile(
          icon: Icons.queue_music,
          label: '播放顺序',
          subtitle: '保持当前队列顺序',
          autofocus: true,
          onSelect: () => apply(PlaylistSortBy.queue),
        ),
        _PlaylistActionTile(
          icon: Icons.sort_by_alpha,
          label: '标题升序',
          onSelect: () => apply(PlaylistSortBy.title),
        ),
        _PlaylistActionTile(
          icon: Icons.sort_by_alpha,
          label: '标题降序',
          onSelect: () => apply(PlaylistSortBy.title, ascending: false),
        ),
        _PlaylistActionTile(
          icon: Icons.timer_outlined,
          label: '时长升序',
          onSelect: () => apply(PlaylistSortBy.duration),
        ),
        _PlaylistActionTile(
          icon: Icons.timer_outlined,
          label: '时长降序',
          onSelect: () => apply(PlaylistSortBy.duration, ascending: false),
        ),
      ]),
    );
  }

  Widget _buildEditPage() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Row(
            children: [
              TvPlayerPill(
                icon: Icons.arrow_back,
                label: '返回管理',
                amStyle: widget.useAmColors,
                onSelect: _goBack,
                debugLabel: 'tv/playlist-edit-back',
              ),
            ],
          ),
        ),
        Expanded(
          child: PlayerPlaylistView(
            scrollAnchor: _editScrollAnchor,
            useAmColors: widget.useAmColors,
          ),
        ),
      ],
    );
  }
}

class _PlaylistActionTile extends StatelessWidget {
  const _PlaylistActionTile({
    required this.icon,
    required this.label,
    this.subtitle,
    this.onSelect,
    this.autofocus = false,
    this.destructive = false,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final VoidCallback? onSelect;
  final bool autofocus;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final enabled = onSelect != null;
    final foreground = !enabled
        ? cs.onSurface.withValues(alpha: 0.38)
        : destructive
            ? cs.error
            : cs.onSurface;
    return DpadFocusable(
      autofocus: autofocus,
      enabled: enabled,
      debugLabel: 'tv/playlist-action-$label',
      onSelect: onSelect,
      onFocusChange: (focused) {
        if (focused) {
          TvHintBarScope.show('OK $label');
        } else {
          TvHintBarScope.clear();
        }
      },
      builder: (context, state, child) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: state.focused
              ? cs.surfaceContainerHighest
              : cs.surfaceContainerHigh.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: state.focused ? cs.primary : Colors.transparent,
            width: 2,
          ),
        ),
        child: Row(
          children: [
            Icon(icon, size: 22, color: foreground),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: tt.titleSmall?.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: tt.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (enabled)
              Icon(Icons.chevron_right, size: 20, color: cs.onSurfaceVariant),
          ],
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}