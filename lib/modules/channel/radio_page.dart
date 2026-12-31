import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import 'package:provider/provider.dart';
import '../../widgets/md3_pull_to_refresh.dart';

import '../../core/build_flags.dart';
import '../../core/remote/tv_card_focus.dart';
import '../../core/remote/tv_scroll_region.dart';
import '../../core/utils/app_toast.dart';
import '../../providers/player_provider.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import 'radio_station_player.dart';

/// 主页「电台」Tab：推荐电台 + /fm/class 的真实分类与子风格。
///
/// 左侧大类独立滚动；右侧是可纵向滚动的电台列表。子频道通过 parentId
/// 关联，展开后以横向小卡呈现，点击电台拉取歌曲并整组播放。
class RadioPage extends StatefulWidget {
  const RadioPage({super.key});

  @override
  State<RadioPage> createState() => _RadioPageState();
}

enum _RadioView { recommend, category }

class _RadioPageState extends State<RadioPage> {
  final ScrollController _scrollController = ScrollController();

  _RadioView _view = _RadioView.recommend;
  String? _selectedClassId;

  bool _catalogLoading = true;
  bool _recommendError = false;
  List<KugouFmClass> _classes = [];
  List<KugouFmInfo> _recommend = [];

  final Set<String> _expandedParents = <String>{};

  /// 只保留最近一次电台会话的引用；续播器由播放器槽位易主自行退场。
  RadioRefill? _refill;
  int _playRequestGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadCatalog());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadCatalog() async {
    await Future.wait([_loadClasses(), _loadRecommend()]);
    if (mounted) setState(() => _catalogLoading = false);
  }

  Future<void> _loadClasses() async {
    Map<String, dynamic>? r;
    try {
      r = await KugouApiClient().getFmClass();
    } catch (_) {
      r = null;
    }
    final classes = <KugouFmClass>[];
    final data = r?['data'];
    final raw = data is Map
        ? (data['class_list'] ?? data['classList'] ?? data['list'])
        : r?['class_list'];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final fmClass = KugouFmClass.fromJson(
          item.map((key, value) => MapEntry(key.toString(), value)),
        );
        if (fmClass.id.isNotEmpty &&
            fmClass.name.isNotEmpty &&
            fmClass.roots.isNotEmpty) {
          classes.add(fmClass);
        }
      }
    }
    if (!mounted) return;
    classes.sort((a, b) => a.sort.compareTo(b.sort));
    setState(() {
      if (classes.isNotEmpty) {
        _classes = classes;
        if (_selectedClassId != null &&
            !_classes.any((c) => c.id == _selectedClassId)) {
          _selectedClassId = null;
          _view = _RadioView.recommend;
        }
      }
    });
  }

  Future<void> _loadRecommend() async {
    Map<String, dynamic>? r;
    try {
      r = await KugouApiClient().getFmRecommend();
    } catch (_) {
      r = null;
    }
    final raw = r?['data'];
    final list = <KugouFmInfo>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final station = KugouFmInfo.fromJson(
          item.map((key, value) => MapEntry(key.toString(), value)),
        );
        if (station.id.isNotEmpty && station.name.isNotEmpty) {
          list.add(station);
        }
      }
    }
    if (!mounted) return;
    setState(() {
      if (list.isNotEmpty) {
        _recommend = list;
        _recommendError = false;
      } else if (_recommend.isEmpty) {
        _recommendError = true;
      }
    });
  }

  Future<void> _refresh() async {
    await Future.wait([_loadClasses(), _loadRecommend()]);
  }

  void _selectView(_RadioView view, [String? classId]) {
    if (_view == view && _selectedClassId == classId) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
      return;
    }
    setState(() {
      _view = view;
      _selectedClassId = classId;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
    });
  }

  Future<void> _playStation(KugouFmInfo station) async {
    final generation = ++_playRequestGeneration;
    final batch = await fetchRadioSongBatch(station);
    if (!mounted || generation != _playRequestGeneration) return;
    final songs = batch?.songs ?? const <KugouSongDetail>[];
    if (songs.isEmpty) {
      showToast('暂时没有可播放的电台歌曲', long: true);
      return;
    }

    final player = context.read<PlayerProvider>();
    final queue = songs.map((song) => song.toSong()).toList();
    final refill = RadioRefill(
      station: station,
      player: player,
      songs: queue,
      nextOffset: batch!.nextOffset,
    );
    // 先占住队列结束回调再起播，避免极短歌曲在挂载前播完无人补货。
    player.onPlaylistEnd = refill.onQueueEnd;
    _refill?.retire();
    _refill = refill;
    await player.playOnlinePlaylist(queue, 0);
    // 登录拦截、更新的点歌请求或切页后新请求接管时，不再补这一轮。
    if (generation != _playRequestGeneration ||
        player.currentSong?.id != queue.first.id) {
      refill.retire();
      return;
    }
    // 上游每批通常只有 5 首，起播后立即补一批，队列很快达到连续收听状态。
    // 页面切走也要继续补，因此这里不再读 mounted / context。
    unawaited(refill.append());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: !kTvBuild && appBarFloats(context),
      appBar: kTvBuild ? null : ScrollAwareAppBar(
        title: '电台',
        opaque: true,
        scrollController: _scrollController,
      ),
      body: SafeArea(
        top: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildSidebar(context),
            VerticalDivider(
              width: 1,
              thickness: 1,
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.35),
            ),
            Expanded(child: _buildContent(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildSidebar(BuildContext context) {
    final top = kTvBuild ? 0.0 : glassTopContentInset(context);
    final bottom = glassBottomContentInset(context, min: 12);
    final selectedClass = _view == _RadioView.category
        ? _selectedClassId
        : null;
    return SizedBox(
      width: 92,
      child: TvScrollRegion(
        memoryKey: 'tv/radio-nav',
        horizontalEdge: DpadEdgeBehavior.leave,
        child: ListView(
          padding: EdgeInsets.only(top: top + 6, bottom: bottom),
          children: [
            _RadioNavItem(
              icon: Icons.recommend_outlined,
              selectedIcon: Icons.recommend,
              label: '推荐',
              selected: _view == _RadioView.recommend,
              onTap: () => _selectView(_RadioView.recommend),
            ),
            for (final fmClass in _classes)
              _RadioNavItem(
                icon: _iconForClass(fmClass.name),
                selectedIcon: _iconForClass(fmClass.name, selected: true),
                label: fmClass.name,
                selected: selectedClass == fmClass.id,
                onTap: () => _selectView(
                  _RadioView.category,
                  fmClass.id,
                ),
              ),
          ],
        ),
      ),
    );
  }

  IconData _iconForClass(String name, {bool selected = false}) {
    switch (name) {
      case 'DJ':
        return selected ? Icons.graphic_eq : Icons.graphic_eq_outlined;
      case '语言':
        return Icons.translate;
      case '主题':
        return selected ? Icons.dashboard : Icons.dashboard_outlined;
      case '场景':
        return selected ? Icons.coffee : Icons.coffee_outlined;
      case '心情':
        return selected ? Icons.mood : Icons.mood_outlined;
      case '风格':
        return selected ? Icons.music_note : Icons.music_note_outlined;
      case '人群':
        return selected ? Icons.groups : Icons.groups_outlined;
      case '儿童':
        return selected ? Icons.child_care : Icons.child_care_outlined;
      case '乐器':
        return selected ? Icons.piano : Icons.piano_outlined;
      case '厂牌':
        return selected ? Icons.album : Icons.album_outlined;
      case '综艺':
        return selected ? Icons.star : Icons.star_outline;
      case '国风':
        return Icons.auto_awesome_outlined;
      case '运动':
        return selected ? Icons.fitness_center : Icons.fitness_center_outlined;
      case '下午':
        return selected ? Icons.wb_sunny : Icons.wb_sunny_outlined;
      default:
        return selected ? Icons.radio : Icons.radio_outlined;
    }
  }

  Widget _buildContent(BuildContext context) {
    if (_view == _RadioView.category) {
      KugouFmClass? selected;
      for (final fmClass in _classes) {
        if (fmClass.id == _selectedClassId) {
          selected = fmClass;
          break;
        }
      }
      if (selected != null) return _buildCategory(context, selected);
    }
    return _buildRecommend(context);
  }

  EdgeInsets _listPadding(BuildContext context) => EdgeInsets.fromLTRB(
        16,
        glassTopContentInset(context) + 8,
        16,
        glassBottomContentInset(context, min: 16),
      );

  Widget _buildRecommend(BuildContext context) {
    if (_recommend.isEmpty && _catalogLoading) {
      return const Center(child: M3ELoadingIndicator());
    }
    if (_recommend.isEmpty) {
      return _buildRetry(
        context,
        _recommendError ? '推荐频道加载失败' : '暂无推荐频道',
        _loadCatalog,
      );
    }
    return Md3PullToRefresh(
      onRefresh: _refresh,
      child: TvScrollRegion(
        memoryKey: 'tv/radio-recommend',
        horizontalEdge: DpadEdgeBehavior.leave,
        child: ListView.builder(
          controller: _scrollController,
          padding: _listPadding(context),
          itemCount: _recommend.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return const _RadioListHeader(
                title: '推荐频道',
                subtitle: '挑一个频道，连续听下去',
              );
            }
            final station = _recommend[index - 1];
            return _FmListTile(
              station: station,
              onTap: () => _playStation(station),
            );
          },
        ),
      ),
    );
  }

  Widget _buildCategory(BuildContext context, KugouFmClass fmClass) {
    final roots = fmClass.roots;
    if (roots.isEmpty) {
      return _buildRetry(context, '该分类暂无频道', () => _loadClasses());
    }
    return Md3PullToRefresh(
      onRefresh: _refresh,
      child: TvScrollRegion(
        memoryKey: 'tv/radio-category-${fmClass.id}',
        horizontalEdge: DpadEdgeBehavior.leave,
        child: ListView.builder(
          controller: _scrollController,
          padding: _listPadding(context),
          itemCount: roots.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return _RadioListHeader(
                title: fmClass.name,
                subtitle: '${roots.length} 个频道，展开可查看子分类',
              );
            }
            final station = roots[index - 1];
            final children = fmClass.childrenOf(station.id);
            final expanded = _expandedParents.contains(station.id);
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _FmListTile(
                  station: station,
                  trailing: children.isEmpty
                      ? null
                      : _ExpandChannelButton(
                          expanded: expanded,
                          stationName: station.name,
                          onPressed: () => _toggleExpanded(station.id),
                        ),
                  onTap: () => _playStation(station),
                ),
                if (expanded && children.isNotEmpty)
                  _FmChildrenStrip(
                    parent: station,
                    children: children,
                    onPlay: _playStation,
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _toggleExpanded(String parentId) {
    setState(() {
      if (!_expandedParents.remove(parentId)) {
        _expandedParents.add(parentId);
      }
    });
  }

  Widget _buildRetry(
    BuildContext context,
    String message,
    Future<void> Function() onRetry,
  ) {
    final cs = Theme.of(context).colorScheme;
    return _CenteredHint(
      icon: Icons.cloud_off_outlined,
      title: message,
      color: cs,
      action: FilledButton.tonal(
        onPressed: onRetry,
        child: const Text('重试'),
      ),
    );
  }
}

class _RadioNavItem extends StatelessWidget {
  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _RadioNavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = selected ? cs.onSecondaryContainer : cs.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Semantics(
        container: true,
        selected: selected,
        child: TvCardFocus(
          onSelect: onTap,
          debugLabel: 'channel-nav-$label',
          child: Material(
            color: selected ? cs.secondaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                height: 64,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(selected ? selectedIcon : icon, size: 23, color: color),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: color,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w400,
                          ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RadioListHeader extends StatelessWidget {
  final String title;
  final String? subtitle;

  const _RadioListHeader({required this.title, this.subtitle});

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w600),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

class _FmListTile extends StatelessWidget {
  final KugouFmInfo station;
  final VoidCallback onTap;
  final Widget? trailing;

  const _FmListTile({
    required this.station,
    required this.onTap,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    // 外层只展示电台名，不显示上游附带的示例歌曲。
    final cover = _FmCover(station: station, size: 72, radius: 14);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: TvCardFocus(
              onSelect: onTap,
              debugLabel: 'fm-channel-${station.id}',
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(16),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 4,
                    ),
                    child: Row(
                      children: [
                        cover,
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                station.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tt.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class _ExpandChannelButton extends StatelessWidget {
  final bool expanded;
  final String stationName;
  final VoidCallback onPressed;

  const _ExpandChannelButton({
    required this.expanded,
    required this.stationName,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return TvCardFocus(
      onSelect: onPressed,
      debugLabel: 'fm-channel-expand-$stationName',
      child: IconButton(
        tooltip: expanded ? '收起$stationName子分类' : '展开$stationName子分类',
        onPressed: onPressed,
        icon: Icon(expanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down),
      ),
    );
  }
}

class _FmChildrenStrip extends StatelessWidget {
  final KugouFmInfo parent;
  final List<KugouFmInfo> children;
  final Future<void> Function(KugouFmInfo station) onPlay;

  const _FmChildrenStrip({
    required this.parent,
    required this.children,
    required this.onPlay,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 126,
      child: TvScrollRegion(
        memoryKey: 'tv/radio-children-${parent.id}',
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(4, 2, 4, 10),
          itemCount: children.length,
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (context, index) {
            final child = children[index];
            return _FmChildCard(station: child, onTap: () => onPlay(child));
          },
        ),
      ),
    );
  }
}

class _FmChildCard extends StatelessWidget {
  final KugouFmInfo station;
  final VoidCallback onTap;

  const _FmChildCard({required this.station, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return TvCardFocus(
      onSelect: onTap,
      debugLabel: 'fm-child-${station.id}',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 88,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _FmCover(station: station, size: 84, radius: 12),
                const SizedBox(height: 6),
                Text(
                  station.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: cs.onSurface,
                      ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FmCover extends StatelessWidget {
  final KugouFmInfo station;
  final double size;
  final double radius;

  const _FmCover({
    required this.station,
    required this.size,
    required this.radius,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final image = station.coverUrl == null
        ? ColoredBox(
            color: cs.surfaceContainerHighest,
            child: Icon(Icons.radio_outlined, color: cs.onSurfaceVariant),
          )
        : CachedNetworkImage(
            imageUrl: station.coverUrl!,
            memCacheWidth: 240,
            fit: BoxFit.cover,
            errorWidget: (_, _, _) => ColoredBox(
              color: cs.surfaceContainerHighest,
              child: Icon(Icons.radio_outlined, color: cs.onSurfaceVariant),
            ),
          );
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(width: size, height: size, child: image),
    );
  }
}

class _CenteredHint extends StatelessWidget {
  final IconData icon;
  final String title;
  final ColorScheme color;
  final Widget? action;

  const _CenteredHint({
    required this.icon,
    required this.title,
    required this.color,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: color.onSurfaceVariant.withValues(alpha: 0.5)),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(color: color.onSurfaceVariant),
            ),
            if (action != null) ...[
              const SizedBox(height: 16),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}
