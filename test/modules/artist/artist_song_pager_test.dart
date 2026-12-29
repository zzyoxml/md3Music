import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/modules/artist/artist_song_pager.dart';

/// 记录调用并返回 canned 数据的假 fetch；可注入延迟以观察并发。
class FakeFetch {
  FakeFetch(this._pages, {this.delay = const Duration(milliseconds: 5)});

  /// page → 该页条目；未配置的页返回空。
  final Map<int, List<String>> _pages;
  final Duration delay;

  final List<int> calls = <int>[];
  int inFlight = 0;
  int maxInFlight = 0;

  Future<ArtistSongPageResult<String>> call(int page, int pagesize) async {
    calls.add(page);
    inFlight++;
    maxInFlight = maxInFlight > inFlight ? maxInFlight : inFlight;
    await Future<void>.delayed(delay);
    inFlight--;
    final items = _pages[page] ?? const <String>[];
    return (items: items, total: 0);
  }

  /// 配置某页 total（仅用于 total 达标终止测试）。
  void setTotal(int page, int total) {
    _totals[page] = total;
  }

  final Map<int, int> _totals = <int, int>{};

  int totalFor(int page) => _totals[page] ?? 0;
}

ArtistSongPager<String> pagerFor(
  FakeFetch fetch, {
  void Function(List<String> items, int pagesLoaded)? onBatch,
  void Function()? onComplete,
  void Function(Object error)? onError,
  bool Function()? isCurrent,
  int concurrency = 3,
  int maxPages = 100,
  int pageSize = 500,
}) {
  return ArtistSongPager<String>(
    fetch: (page, pagesize) async {
      final res = await fetch.call(page, pagesize);
      return (items: res.items, total: fetch.totalFor(page));
    },
    dedupeKey: (s) => s,
    onBatch: onBatch,
    onComplete: onComplete,
    onError: onError,
    concurrency: concurrency,
    maxPages: maxPages,
    pageSize: pageSize,
    isCurrent: isCurrent,
  );
}

/// 满页数据：pageSize 个互不相同的条目（重复串会被 dedupeKey 正确折叠）。
List<String> fullPage(int page, int pageSize) =>
    List.generate(pageSize, (i) => 'p${page}_$i');

void main() {
  group('loadFirstPage', () {
    test('第一页立即回调；短页即视为加载完成', () async {
      final batches = <List<String>>[];
      final completed = <bool>[];
      final fetch = FakeFetch({1: ['a', 'b', 'c']});
      final p = pagerFor(
        fetch,
        onBatch: (items, page) => batches.add(items),
        onComplete: () => completed.add(true),
      );
      await p.loadFirstPage();
      expect(p.items, ['a', 'b', 'c']);
      expect(p.fullyLoaded, isTrue, reason: '3 < pageSize(500) 即短页');
      expect(p.failed, isFalse);
      expect(batches.single, ['a', 'b', 'c']);
      expect(completed, [true]);
      expect(fetch.calls, [1]);
    });

    test('满页第一页不完成，等待 loadRemaining', () async {
      final fetch = FakeFetch({1: fullPage(1, 500)});
      final p = pagerFor(fetch);
      await p.loadFirstPage();
      expect(p.items.length, 500);
      expect(p.fullyLoaded, isFalse);
    });

    test('第一页失败：failed=true 并经 onError 通知', () async {
      Object? caught;
      final throwing = ArtistSongPager<String>(
        fetch: (page, pagesize) async => throw StateError('boom'),
        dedupeKey: (s) => s,
        onError: (e) => caught = e,
      );
      await throwing.loadFirstPage();
      expect(throwing.failed, isTrue);
      expect(caught, isStateError);
    });

    test('重复调用 loadFirstPage 不重复拉取', () async {
      final fetch = FakeFetch({1: ['a']});
      final p = pagerFor(fetch);
      await p.loadFirstPage();
      await p.loadFirstPage();
      expect(fetch.calls, [1]);
    });
  });

  group('loadRemaining', () {
    test('并发不超过 concurrency，页码连续推进', () async {
      final pages = <int, List<String>>{
        for (var i = 1; i <= 10; i++) i: fullPage(i, 500),
      };
      final fetch = FakeFetch(pages);
      final p = pagerFor(fetch, concurrency: 3, maxPages: 10);
      await p.loadFirstPage();
      await p.loadRemaining();
      expect(p.fullyLoaded, isFalse, reason: 'maxPages=10 收尾，未完成');
      // 10 页 = 首页 1 + 批 2-4 / 5-7 / 8-10
      expect(fetch.calls, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
      expect(fetch.maxInFlight, 3, reason: '批内 3 路并发');
      expect(p.items.length, 10 * 500);
    });

    test('短页收尾：末页不满 pageSize 即完成', () async {
      final pages = <int, List<String>>{
        1: fullPage(1, 500),
        2: fullPage(2, 500),
        3: ['c1', 'c2'], // 短页
      };
      final completed = <bool>[];
      final fetch = FakeFetch(pages);
      final p = pagerFor(fetch, onComplete: () => completed.add(true));
      await p.loadFirstPage();
      await p.loadRemaining();
      expect(p.fullyLoaded, isTrue);
      expect(completed, [true]);
      expect(p.items.length, 1002);
    });

    test('total 达标即完成，多余页不再拉取', () async {
      final pages = <int, List<String>>{
        1: fullPage(1, 500),
        2: fullPage(2, 500),
      };
      // concurrency=1：批内只发一页，才能断言「达标后不再拉下一页」
      final fetch = FakeFetch(pages)..setTotal(1, 600);
      final p = pagerFor(fetch, concurrency: 1);
      await p.loadFirstPage();
      await p.loadRemaining();
      expect(p.fullyLoaded, isTrue);
      expect(p.items.length, 1000);
      expect(fetch.calls, [1, 2], reason: '1000 >= total(600) 达标后不再拉第 3 页');
    });

    test('跨页重复条目按 dedupeKey 去重', () async {
      final pages = <int, List<String>>{
        1: ['a', 'b'],
        2: ['b', 'c'], // b 重复
      };
      final fetch = FakeFetch(pages);
      final p = pagerFor(fetch, pageSize: 2);
      await p.loadFirstPage();
      await p.loadRemaining();
      expect(p.items, ['a', 'b', 'c']);
    });

    test('isCurrent 变 false：在途批次作废，不触发 onComplete', () async {
      final pages = <int, List<String>>{
        for (var i = 1; i <= 10; i++) i: fullPage(i, 500),
      };
      final fetch = FakeFetch(pages);
      var current = true;
      final completed = <bool>[];
      final batchCount = <int>[];
      final p = pagerFor(
        fetch,
        onBatch: (items, page) => batchCount.add(page),
        onComplete: () => completed.add(true),
        isCurrent: () => current,
      );
      await p.loadFirstPage();
      final remaining = p.loadRemaining();
      current = false; // 模拟排序切换 / 页面销毁
      await remaining;
      expect(p.fullyLoaded, isFalse);
      expect(completed, isEmpty);
      // 首页批次已回调，后续批次的回调被 isCurrent 拦截
      expect(batchCount, [1]);
    });

    test('后台批次失败：保留已加载部分，failed=true，不完成', () async {
      final pages = <int, List<String>>{
        1: fullPage(1, 500),
        2: fullPage(2, 500),
      };
      final fetch = FakeFetch(pages);
      Object? caught;
      final completed = <bool>[];
      final p = ArtistSongPager<String>(
        fetch: (page, pagesize) async {
          if (page == 2) throw StateError('network down');
          final res = await fetch.call(page, pagesize);
          return (items: res.items, total: 0);
        },
        dedupeKey: (s) => s,
        onError: (e) => caught = e,
        onComplete: () => completed.add(true),
      );
      await p.loadFirstPage();
      await p.loadRemaining();
      expect(p.failed, isTrue);
      expect(p.fullyLoaded, isFalse);
      expect(p.items.length, 500, reason: '首页数据保留');
      expect(caught, isStateError);
      expect(completed, isEmpty);
    });

    test('maxPages 上限：超限收尾不报错', () async {
      final pages = <int, List<String>>{
        for (var i = 1; i <= 20; i++) i: fullPage(i, 500),
      };
      final fetch = FakeFetch(pages);
      final p = pagerFor(fetch, concurrency: 3, maxPages: 5);
      await p.loadFirstPage();
      await p.loadRemaining();
      expect(p.fullyLoaded, isFalse);
      expect(p.items.length, 5 * 500);
      expect(fetch.calls.length, 5);
    });
  });
}
