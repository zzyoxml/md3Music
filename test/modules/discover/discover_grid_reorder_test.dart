import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/modules/discover/discover_grid_reorder.dart';
import 'package:md3music/modules/discover/discover_sections.dart';

void main() {
  const a = DiscoverSection.daily;
  const b = DiscoverSection.newSongs;
  const c = DiscoverSection.homeDiscover;

  test('拖到另一块中心即按来自哪一侧换到另一侧，向上向下语义一致', () {
    final rects = {
      b: const Rect.fromLTWH(0, 0, 100, 100),
      c: const Rect.fromLTWH(112, 0, 100, 100),
    };
    // 被拖模块原在 b 前：中心进入 b 中心 → 放到 b 后。
    final down = DiscoverReorderTracker(items: [b, c], rects: rects, initialGap: 0)
      ..update(cardCenter: rects[b]!.center);
    expect(down.insertionIndex, 1);
    expect(down.targetSection, b);
    expect(down.afterTarget, isTrue);

    // 被拖模块原在 b 后：中心进入 b 中心 → 放到 b 前。
    final up = DiscoverReorderTracker(items: [b, c], rects: rects, initialGap: 1)
      ..update(cardCenter: rects[b]!.center);
    expect(up.insertionIndex, 0);
    expect(up.targetSection, b);
    expect(up.afterTarget, isFalse);
  });

  test('同一目标内中心附近有死区，重复事件不会左右来回跳', () {
    final rect = const Rect.fromLTWH(0, 0, 100, 100);
    final tracker = DiscoverReorderTracker(
      items: const [b],
      rects: {b: rect},
      initialGap: 0,
    )..update(cardCenter: const Offset(50, 70));
    expect(tracker.insertionIndex, 1);
    tracker.update(cardCenter: const Offset(50, 55));
    expect(tracker.insertionIndex, 1, reason: '中点上方 5dp 仍在死区内');
    tracker.update(cardCenter: const Offset(50, 40));
    expect(tracker.insertionIndex, 0);
  });

  test('远离目标后按稳定基准继续选目标，翻页只平移判定坐标', () {
    final rects = {
      b: const Rect.fromLTWH(0, 0, 100, 100),
      c: const Rect.fromLTWH(0, 112, 100, 100),
    };
    final tracker = DiscoverReorderTracker(
      items: const [b, c],
      rects: rects,
      initialGap: 2,
    )
      ..update(cardCenter: const Offset(50, 20));
    expect(tracker.targetSection, b);
    expect(tracker.insertionIndex, 0, reason: '从下方拖到第一块上半部 → 插到最前');

    // 页面向上滚 112：c 来到原 b 的位置，指针位置不变也应命中 c。
    tracker.update(cardCenter: const Offset(50, 50), scrollDelta: 112);
    expect(tracker.targetSection, c);
  });

  test('屏外懒加载模块尚无矩形时不崩溃，进入已登记目标后才更新插入位', () {
    final cRect = const Rect.fromLTWH(0, 120, 100, 100);
    final tracker = DiscoverReorderTracker(
      items: const [b, c],
      rects: {c: cRect},
      initialGap: 0,
    );
    tracker.update(cardCenter: const Offset(50, 115));
    expect(tracker.insertionIndex, 0, reason: '未进入任何槽位时保持起手缺口');

    tracker.registerRect(b, const Rect.fromLTWH(0, 0, 100, 100));
    tracker.update(cardCenter: const Offset(50, 50));
    expect(tracker.targetSection, b);
    expect(tracker.insertionIndex, 1);
  });

  test('插入位保留隐藏模块在 order 中的相对位置，不把可见下标直接当 order 下标', () {
    const hidden = DiscoverSection.newAlbums;
    final config = DiscoverSectionConfig(
      order: const [a, hidden, b, c],
      hidden: const {hidden},
      sizes: const {
        a: DiscoverSectionSize.compact,
        b: DiscoverSectionSize.compact,
        c: DiscoverSectionSize.compact,
        hidden: DiscoverSectionSize.compact,
      },
    );
    expect(config.visible, [a, b, c]);

    final moved = insertSectionAtVisibleGap(config, a, 1);
    expect(moved.order, [hidden, b, a, c]);
    expect(moved.hidden, config.hidden);

    final toEnd = insertSectionAtVisibleGap(config, a, 2);
    expect(toEnd.order, [hidden, b, c, a]);

    final unchanged = insertSectionAtVisibleGap(config, a, 0);
    expect(identical(unchanged, config), isTrue);
  });
}