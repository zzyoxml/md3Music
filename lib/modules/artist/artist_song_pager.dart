import 'dart:async';

/// 一页歌手歌曲的拉取结果：条目 + 接口返回的总数（0 表示接口未给总数）。
typedef ArtistSongPageResult<T> = ({List<T> items, int total});

/// 歌手歌曲渐进式分页加载器。
///
/// 对齐 EchoMusic（`PagedSongLoader`）的加载策略：
/// - [loadFirstPage] 只拉第一页并回调，供 UI 立即渲染——首屏不再等全量；
/// - [loadRemaining] 以 [concurrency] 路并发分批拉取剩余页，每批完成经
///   [onBatch] 回调（传当前全量快照，调用方整体替换即可），全部完成经
///   [onComplete]，中途失败经 [onError]（已加载部分保留，由调用方决定提示）；
/// - [isCurrent] 在批次之间检查：页面销毁 / 排序切换（调用方 token 变更）
///   即作废在途批次，避免旧排序的数据覆盖新结果。
///
/// 终止条件与旧串行实现一致：接口给了 [ArtistSongPageResult.total] 时以
/// 达标为准；未给总数时靠「空页 / 短页（少于 pageSize）」收尾；[maxPages]
/// 为硬上限。跨页重复条目按 [dedupeKey] 去重（上游分页偶发重复）。
class ArtistSongPager<T> {
  ArtistSongPager({
    required Future<ArtistSongPageResult<T>> Function(int page, int pagesize) fetch,
    required String Function(T) dedupeKey,
    void Function(List<T> items, int pagesLoaded)? onBatch,
    void Function()? onComplete,
    void Function(Object error)? onError,
    this.pageSize = 500,
    this.concurrency = 3,
    this.maxPages = 100,
    bool Function()? isCurrent,
  })  : _fetch = fetch,
        _dedupeKey = dedupeKey,
        _onBatch = onBatch,
        _onComplete = onComplete,
        _onError = onError,
        _isCurrent = isCurrent ?? _alwaysCurrent;

  /// isCurrent 未传时的恒真实现（不能在初始化列表里写 `=>` 箭头表达式）。
  static bool _alwaysCurrent() => true;

  final Future<ArtistSongPageResult<T>> Function(int page, int pagesize) _fetch;
  final String Function(T) _dedupeKey;
  final void Function(List<T> items, int pagesLoaded)? _onBatch;
  final void Function()? _onComplete;
  final void Function(Object error)? _onError;
  final bool Function() _isCurrent;

  final int pageSize;
  final int concurrency;
  final int maxPages;

  final List<T> _items = <T>[];
  final Set<String> _seenKeys = <String>{};
  int _total = 0;
  int _loadedPages = 0;
  bool _fullyLoaded = false;
  bool _failed = false;

  /// 已加载条目（含去重）。
  List<T> get items => List.unmodifiable(_items);

  /// 接口返回的歌曲总数（0 表示未返回）。
  int get total => _total;

  /// 是否已拉完（或达到 maxPages 上限收尾）。
  bool get fullyLoaded => _fullyLoaded;

  /// 是否已因错误终止。
  bool get failed => _failed;

  /// 拉取第一页：首屏渲染闸门。失败置 [failed] 并经 [onError] 通知，不抛。
  Future<void> loadFirstPage() async {
    if (_loadedPages > 0 || _failed) return;
    try {
      final result = await _fetch(1, pageSize);
      if (!_isCurrent()) return;
      _total = result.total > 0 ? result.total : _total;
      final added = _append(result.items, 1);
      if (added.isNotEmpty) _onBatch?.call(_items, 1);
      if (result.items.length < pageSize) _finish();
    } catch (e) {
      _fail(e);
    }
  }

  /// 后台并发补页：相同加载周期的重复调用共享结果（首次调用后即完成）。
  Future<void> loadRemaining() async {
    if (_fullyLoaded || _failed || _loadedPages == 0) return;
    var page = _loadedPages + 1;
    try {
      while (_isCurrent() && page <= maxPages) {
        if (_total > 0 && _items.length >= _total) break;
        // 本批页码：并发 3 路，批内同时发出
        final batch = <int>[
          for (var i = 0; i < concurrency && page + i <= maxPages; i++) page + i,
        ];
        final results = await Future.wait(
          batch.map((p) => _fetch(p, pageSize)),
        );
        if (!_isCurrent()) return;

        var lastPage = false;
        for (var i = 0; i < batch.length; i++) {
          final result = results[i];
          if (!_isCurrent()) return;
          if (result.total > 0 && result.total > _total) {
            _total = result.total;
          }
          final added = _append(result.items, batch[i]);
          // 短页 / 空页即最后一页（与旧串行实现同口径）
          if (result.items.length < pageSize) lastPage = true;
          if (added.isEmpty) continue;
          _onBatch?.call(_items, batch[i]);
          if (_total > 0 && _items.length >= _total) {
            _finish();
            return;
          }
        }
        if (lastPage || _total > 0 && _items.length >= _total) {
          _finish();
          return;
        }
        page += batch.length;
      }
    } catch (e) {
      _fail(e);
    }
  }

  /// 去重并追加；返回本批实际新增的条目（空表示全是重复）。
  List<T> _append(List<T> items, int page) {
    final added = <T>[];
    for (final item in items) {
      final key = _dedupeKey(item);
      if (_seenKeys.contains(key)) continue;
      _seenKeys.add(key);
      added.add(item);
    }
    _items.addAll(added);
    _loadedPages = page;
    return added;
  }

  void _finish() {
    if (!_isCurrent()) return;
    _fullyLoaded = true;
    _onComplete?.call();
  }

  void _fail(Object error) {
    if (!_isCurrent()) return;
    _failed = true;
    _onError?.call(error);
  }
}
