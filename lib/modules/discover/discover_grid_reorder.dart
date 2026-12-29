import 'dart:math' as math;
import 'dart:ui';

import 'discover_sections.dart';

/// 发现页编辑态拖动的稳定落点解析。
///
/// 避让预览会随候选顺序重排，若落点也按重排后的坐标算，目标槽位就会
/// “躲着走”。这里只使用起手时除被拖模块外的稳定矩形：指针滚动时统一平移，
/// 卡片中心进入另一块的内部（带内缩回滞）才换目标。
class DiscoverReorderTracker {
  DiscoverReorderTracker({
    required List<DiscoverSection> items,
    required Map<DiscoverSection, Rect> rects,
    required int initialGap,
  })  : items = List.unmodifiable(items),
        _baseRects = {
          for (final section in items)
            if (rects[section] != null) section: rects[section]!,
        } {
    if (this.items.isEmpty) return;
    final gap = initialGap;
    _pendingGap = gap.clamp(0, this.items.length);
    if (_baseRects.isEmpty) return;
    // 起手时只量得到已挂载的槽位；懒加载的屏外模块先留空，滚入视口后再登记。
    for (var i = 0; i < this.items.length; i++) {
      if (!_baseRects.containsKey(this.items[i])) continue;
      _targetIndex = i;
      _after = i < gap;
      break;
    }
    if (_targetIndex < 0) {
      for (var i = this.items.length - 1; i >= 0; i--) {
        if (_baseRects.containsKey(this.items[i])) {
          _targetIndex = i;
          _after = true;
          break;
        }
      }
    }
  }

  /// 除被拖模块外的可见模块，按起手时的阅读顺序。
  final List<DiscoverSection> items;

  final Map<DiscoverSection, Rect> _baseRects;

  int _targetIndex = -1;
  bool _after = false;
  bool _insideTarget = false;
  int? _pendingGap;

  /// 登记起手时未挂载、拖动中才滚入视口的槽位（传入起手坐标系矩形）。
  void registerRect(DiscoverSection section, Rect baseRect) {
    if (items.contains(section)) _baseRects.putIfAbsent(section, () => baseRect);
  }

  /// 触发换目标所需进入另一块内部的深度。
  static const double _kSwitchInset = 8;

  /// 同一目标内“放前面 / 放后面”分界的中点死区。
  static const double _kSideDeadZone = 8;

  static const double _kEndZoneExtra = 8;

  DiscoverSection? get targetSection => _targetIndex < 0
      ? null
      : (_targetIndex < items.length ? items[_targetIndex] : null);

  bool get afterTarget => _after;

  /// 插入到 [items] 中的位置，范围 0..items.length。
  int get insertionIndex {
    if (items.isEmpty) return 0;
    if (_pendingGap != null) return _pendingGap!;
    if (_targetIndex < 0) return 0;
    return _targetIndex + (_after ? 1 : 0);
  }

  /// 用卡片中心刷新落点；[scrollDelta] 是相对起手时的页面滚动增量。
  void update({
    required Offset cardCenter,
    double scrollDelta = 0,
  }) {
    if (items.isEmpty || _baseRects.isEmpty) return;
    final measured = <(int, Rect)>[
      for (var i = 0; i < items.length; i++)
        if (_baseRects[items[i]] != null)
          (i, _baseRects[items[i]]!.translate(0, -scrollDelta)),
    ];
    if (measured.isEmpty) return;

    if (_targetIndex < 0 || !_baseRects.containsKey(items[_targetIndex])) {
      _targetIndex = measured.first.$1;
      _after = false;
      _insideTarget = false;
    }

    final top = measured.map((e) => e.$2.top).reduce(math.min);
    final bottom = measured.map((e) => e.$2.bottom).reduce(math.max);

    if (cardCenter.dy < top - _kEndZoneExtra) {
      _pendingGap = null;
      _targetIndex = measured.first.$1;
      _after = false;
      _insideTarget = false;
      return;
    }
    if (cardCenter.dy > bottom + _kEndZoneExtra) {
      _pendingGap = null;
      _targetIndex = measured.last.$1;
      _after = true;
      _insideTarget = false;
      return;
    }

    int? entered;
    for (final entry in measured) {
      if (entry.$2.deflate(_kSwitchInset).contains(cardCenter)) {
        entered = entry.$1;
        break;
      }
    }

    final rects = <DiscoverSection, Rect>{
      for (final section in items)
        if (_baseRects[section] != null)
          section: _baseRects[section]!.translate(0, -scrollDelta),
    };
    if (entered != null) {
      final oldGap = insertionIndex;
      _pendingGap = null;
      final rect = rects[items[entered]]!;
      final nx = (cardCenter.dx - rect.center.dx) / math.max(rect.width, 1);
      final ny = (cardCenter.dy - rect.center.dy) / math.max(rect.height, 1);
      final verticalDominant = ny.abs() >= nx.abs();
      final rawAfter = verticalDominant
          ? cardCenter.dy > rect.center.dy
          : cardCenter.dx > rect.center.dx;
      final outsideDeadZone = verticalDominant
          ? (cardCenter.dy - rect.center.dy).abs() > _kSideDeadZone
          : (cardCenter.dx - rect.center.dx).abs() > _kSideDeadZone;

      if (entered != _targetIndex) {
        final gapWasBeforeTarget = oldGap <= entered;
        _targetIndex = entered;
        _after = outsideDeadZone ? rawAfter : gapWasBeforeTarget;
        _insideTarget = true;
        return;
      }
      if (!_insideTarget) {
        // 刚进入目标内部：落在中心附近也按“来自哪一侧就换到另一侧”处理，
        // 拖到目标中心即可完成换位，不必再追着中心多走一截。
        final gapWasBeforeTarget = oldGap <= entered;
        _after = outsideDeadZone ? rawAfter : gapWasBeforeTarget;
        _insideTarget = true;
        return;
      }
    } else {
      // 还没进入任何目标内部时保持起手缺口，不能因首尾有未挂载模块就自己换位。
      if (_pendingGap != null) return;
      _insideTarget = false;
    }

    final rect = rects[items[_targetIndex]]!;
    final dx = cardCenter.dx - rect.center.dx;
    final dy = cardCenter.dy - rect.center.dy;
    final nx = dx.abs() / math.max(rect.width, 1);
    final ny = dy.abs() / math.max(rect.height, 1);
    if (ny >= nx) {
      if (_after) {
        if (dy < -_kSideDeadZone) _after = false;
      } else if (dy > _kSideDeadZone) {
        _after = true;
      }
    } else {
      if (_after) {
        if (dx < -_kSideDeadZone) _after = false;
      } else if (dx > _kSideDeadZone) {
        _after = true;
      }
    }
  }
}

/// 把 [section] 插到“除它外的可见模块”之间的 [gapIndex] 位置，
/// 同时保留被隐藏模块在 [order] 里的相对位置。
DiscoverSectionConfig insertSectionAtVisibleGap(
  DiscoverSectionConfig config,
  DiscoverSection section,
  int gapIndex,
) {
  final base = config.visible.where((s) => s != section).toList();
  if (base.isEmpty) return config;

  final gap = gapIndex.clamp(0, base.length);
  final visibleSet = base.toSet();
  var currentGap = 0;
  for (final s in config.order) {
    if (s == section) break;
    if (visibleSet.contains(s)) currentGap++;
  }
  if (gap == currentGap) return config;

  final nextOrder = [...config.order]..remove(section);
  if (gap < base.length) {
    final anchor = nextOrder.indexOf(base[gap]);
    if (anchor < 0) return config;
    nextOrder.insert(anchor, section);
  } else {
    final anchor = nextOrder.indexOf(base.last);
    if (anchor < 0) return config;
    nextOrder.insert(anchor + 1, section);
  }

  var same = nextOrder.length == config.order.length;
  if (same) {
    for (var i = 0; i < nextOrder.length; i++) {
      if (nextOrder[i] != config.order[i]) {
        same = false;
        break;
      }
    }
  }
  if (same) return config;

  return DiscoverSectionConfig(
    order: List.unmodifiable(nextOrder),
    hidden: config.hidden,
    sizes: config.sizes,
    cardUiSections: config.cardUiSections,
    shapes: config.shapes,
    rotations: config.rotations,
    hiddenCardSlots: config.hiddenCardSlots,
    availableCardCount: config.availableCardCount,
  );
}