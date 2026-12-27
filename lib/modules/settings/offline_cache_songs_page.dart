import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/services/cache/offline_cache_policy.dart';
import '../../core/services/cache/offline_cache_store.dart';
import '../../core/utils/app_toast.dart';
import '../../data/models/song.dart';
import '../../widgets/glass/glass_dialog.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import '../../widgets/song_list_item.dart';

enum _OfflineSongSort { size, recent }

/// 離線歌曲管理頁，從設定頁各自的容量列進入。
///
/// 一首歌只會出現在其中一頁：有完整音訊的歸「离线固化数据」，其餘歸
/// 「临时歌曲缓存」。
class OfflineCacheSongsPage extends StatefulWidget {
  const OfflineCacheSongsPage.finalized({super.key, this.store})
    : finalized = true;

  const OfflineCacheSongsPage.temporary({super.key, this.store})
    : finalized = false;

  final bool finalized;

  /// 測試用；預設為 [OfflineCacheStore.instance]。
  @visibleForTesting
  final OfflineCacheStore? store;

  @override
  State<OfflineCacheSongsPage> createState() => _OfflineCacheSongsPageState();
}

class _OfflineCacheSongsPageState extends State<OfflineCacheSongsPage> {
  late final OfflineCacheStore _store =
      widget.store ?? OfflineCacheStore.instance;
  List<OfflineCachedSongSummary> _songs = const <OfflineCachedSongSummary>[];
  OfflineCacheStats? _stats;
  _OfflineSongSort _sort = _OfflineSongSort.size;
  bool _loading = true;
  bool _busy = false;

  String get _title => widget.finalized ? '离线固化数据' : '临时歌曲缓存';

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final (stats, songs) = await (
        _store.getStats(),
        _store.listCachedSongSummaries(),
      ).wait;
      if (!mounted) return;
      setState(() {
        _stats = stats;
        _songs = songs
            .where((item) => item.hasComplete == widget.finalized)
            .toList();
        _applySort();
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// 固化頁只算固化資料，與頁首的容量同口徑。
  int _bytesOf(OfflineCachedSongSummary item) =>
      item.totalDataBytes + (widget.finalized ? 0 : item.tempCacheBytes);

  void _applySort() {
    _songs.sort((a, b) {
      final bySize = _sort == _OfflineSongSort.size
          ? _bytesOf(b).compareTo(_bytesOf(a))
          : 0;
      return bySize != 0 ? bySize : b.lastPlayedAt.compareTo(a.lastPlayedAt);
    });
  }

  /// 執行刪除類動作；期間鎖住按鈕，結束後重新讀取。
  Future<void> _run(Future<String?> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final message = await action();
      await _reload();
      if (mounted && message != null) showToast(message);
    } catch (_) {
      if (mounted) showToast('删除失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteSong(OfflineCachedSongSummary item) => _run(
    () async => await _store.deleteSongData(item.songId)
        ? null
        : '正在播放中的歌曲无法删除',
  );

  Future<void> _clearAll() async {
    if (_busy) return;
    final confirmed = await showGlassConfirmDialog(
      context: context,
      title: '清空$_title',
      content: widget.finalized
          ? '确定要删除所有已固化的歌曲、封面与歌词吗？正在播放中的歌曲会保留。'
          : '确定要删除所有临时缓存吗？已固化的歌曲不受影响，正在播放中的歌曲会保留。',
      confirmText: '清空',
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      if (widget.finalized) {
        // 逐首刪除；store 的 clearAllData 會連臨時快取一起清掉。
        for (final item in _songs.toList()) {
          await _store.deleteSongData(item.songId);
        }
      } else {
        await _store.clearTempCache();
      }
      return '已清空$_title';
    });
  }

  @override
  Widget build(BuildContext context) {
    // 液態玻璃開關翻轉時本頁要自己重建（頂欄是否浮在內容上）。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) {
        final bool glass = glassAppBarFloats();
        final double bottomInset = MediaQuery.paddingOf(context).bottom;
        return Scaffold(
          extendBodyBehindAppBar: glass,
          appBar: glassAppBar(
            context,
            leading: glassBackLeading(context),
            title: Text(_title),
          ),
          body: CustomScrollView(
            slivers: <Widget>[
              if (glass)
                SliverPadding(
                  padding: EdgeInsets.only(top: glassTopContentInsetWithMask(context)),
                ),
              SliverToBoxAdapter(child: _buildHeader(context)),
              if (_loading)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: M3ELoadingIndicator()),
                )
              else if (_songs.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Text(
                      widget.finalized ? '暂无已固化的歌曲' : '暂无临时缓存',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else
                SliverList.builder(
                  itemCount: _songs.length,
                  itemBuilder: (context, index) =>
                      _buildSongRow(context, _songs[index]),
                ),
              SliverPadding(
                padding: EdgeInsets.only(bottom: bottomInset + 12),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final stats = _stats;
    final canClear =
        !_busy &&
        (widget.finalized
            ? _songs.isNotEmpty
            : (stats?.tempCacheBytes ?? 0) > 0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            stats == null
                ? '读取中…'
                : widget.finalized
                ? '${formatDecimalBytes(stats.totalDataBytes)} / '
                      '${formatOfflineCacheLimit(stats.dataLimitBytes)} · '
                      '${_songs.length} 首'
                : '${formatDecimalBytes(stats.tempCacheBytes)} · '
                      '${_songs.length} 首（保留 7 天，过期后于充电且闲置时清除）',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: M3EToggleButtonGroup(
                    actions: const [
                      M3EToggleButtonGroupAction(label: Text('大小')),
                      M3EToggleButtonGroupAction(label: Text('最近播放')),
                    ],
                    selectedIndex: _sort.index,
                    onSelectedIndexChanged: (index) {
                      if (index == null) return;
                      setState(() {
                        _sort = _OfflineSongSort.values[index];
                        _applySort();
                      });
                    },
                  ),
                ),
              ),
              TextButton(
                onPressed: canClear ? _clearAll : null,
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                ),
                child: const Text('清空'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 與其他歌曲列表共用 [SongListItem]，封面與列高才會一致。
  Widget _buildSongRow(BuildContext context, OfflineCachedSongSummary item) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final song =
        item.song ??
        Song(
          id: item.songId,
          title: item.songId,
          artist: '未知歌手',
          album: '',
          duration: Duration.zero,
        );
    final subtitle = <String>[
      song.artist,
      if (item.quality.isNotEmpty) offlineQualityLabel(item.quality),
      formatDecimalBytes(_bytesOf(item)),
    ].join(' · ');
    void delete() => _deleteSong(item);

    return SongListItem(
      key: ValueKey<String>(item.songId),
      song: song,
      // 電視版整行只有一個焦點，刪除鍵選不到，改為按確認鍵刪除。
      onTap: kTvBuild ? delete : null,
      onContextMenuOverride: delete,
      // 只為關掉「更多」選單；行尾實際顯示的是下面的刪除鍵。
      trailingActions: SongTrailingActions.favoriteOnly,
      subtitleOverride: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(
          color: colorScheme.onSurfaceVariant,
        ),
      ),
      trailingOverride: IconButton(
        tooltip: item.isActive ? '播放中' : '删除',
        onPressed: _busy || item.isActive ? null : delete,
        icon: Icon(
          item.isActive ? Icons.graphic_eq : Icons.delete_outline,
          color: item.isActive ? colorScheme.primary : colorScheme.error,
        ),
      ),
    );
  }
}
