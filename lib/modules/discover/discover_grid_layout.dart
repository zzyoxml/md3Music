import 'dart:ui';

import 'discover_sections.dart';

/// 发现页模块网格的几何常量。
///
/// 固定 4 列、固定档位（1×1 / 2×1 / 2×2 / 整行），不做自由缩放；
/// 列宽由可用内容宽度推导，因此同一份逻辑布局在任意宽度下都只是等比换算。
class DiscoverGridMetrics {
  const DiscoverGridMetrics._();

  /// 网格列数。
  static const int columns = 4;

  /// 格子之间的间距。
  static const double gap = 12;

  /// 整行模块槽位左右页边距。
  ///
  /// 槽位不再叠加内边距：整行内容自带 16dp（区块 `_SectionBlock` 的内边距 /
  /// 私人 FM 自身的 `horizontalInset`），离屏边即 16dp，
  /// 与矩形网格、顶栏标题左缘对齐。
  static const double horizontalPadding = 0;

  /// 矩形网格左右页边距：与整行模块自带的 16dp 同值，四矩形总宽度与 FM 卡片
  /// 视觉对齐。
  static const double gridHorizontalPadding = 16;

  /// 相邻分带（band）之间的纵向间距。
  static const double bandSpacing = 16;
}

/// 一个参与格子打包的模块及其相对所在分带左上角的矩形。
class DiscoverGridItem {
  const DiscoverGridItem({
    required this.section,
    required this.size,
    required this.rect,
  });

  final DiscoverSection section;
  final DiscoverSectionSize size;
  final Rect rect;
}

/// 分带：一组连续的非整行模块（格子打包），或一个独占整行的模块。
///
/// 整行模块不参与格子打包，高度由内容自然决定，所以 [height] 为 0，
/// 渲染层用普通 sliver 项承载它。
class DiscoverGridBand {
  const DiscoverGridBand.grid({required this.items, required this.height})
      : fullSection = null;

  const DiscoverGridBand.full(this.fullSection)
      : items = const [],
        height = 0;

  final List<DiscoverGridItem> items;

  /// 非空表示这一带是独占整行的模块。
  final DiscoverSection? fullSection;

  /// 格子分带的高度（整行带为 0）。
  final double height;

  bool get isFull => fullSection != null;
}

/// 一次布局计算的结果。
class DiscoverGridLayout {
  const DiscoverGridLayout({required this.bands, required this.cell});

  final List<DiscoverGridBand> bands;

  /// 单格边长（dp）。宽度过窄时为 0。
  final double cell;

  /// 按模块查它所在的格子项（整行模块返回 null）。
  DiscoverGridItem? itemOf(DiscoverSection section) {
    for (final band in bands) {
      for (final item in band.items) {
        if (item.section == section) return item;
      }
    }
    return null;
  }
}

/// 按可见顺序 + 档位 + 可用内容宽度计算分带布局。
///
/// 规则：
/// - 顺序遍历可见模块；遇到整行档先冲刷当前格子带，整行模块自成一带；
/// - 格子带内按顺序做行优先首次适配（扫描 y 从 0 起、每行 x 从 0 起，
///   找第一个能放下 w×h 且不与已放模块重叠的位置）；
/// - 行高 = 格宽；带高 = 行数 × 格宽 + (行数 - 1) × 间距；
/// - 宽度只影响格宽，不影响分带关系与顺序。
DiscoverGridLayout computeDiscoverGridLayout({
  required List<DiscoverSection> visible,
  required DiscoverSectionSize Function(DiscoverSection) sizeOf,
  required double width,
}) {
  const pad = DiscoverGridMetrics.gridHorizontalPadding;
  const gap = DiscoverGridMetrics.gap;
  const cols = DiscoverGridMetrics.columns;
  final usable = width - pad * 2 - gap * (cols - 1);
  final cell = usable > 0 ? usable / cols : 0.0;

  final bands = <DiscoverGridBand>[];
  var pending = <(DiscoverSection, DiscoverSectionSize)>[];

  void flush() {
    if (pending.isEmpty) return;
    bands.add(_packBand(pending, cell));
    pending = <(DiscoverSection, DiscoverSectionSize)>[];
  }

  for (final section in visible) {
    final size = sizeOf(section);
    if (size == DiscoverSectionSize.full) {
      flush();
      bands.add(DiscoverGridBand.full(section));
    } else {
      pending.add((section, size));
    }
  }
  flush();
  return DiscoverGridLayout(bands: List.unmodifiable(bands), cell: cell);
}

/// TV 发现页布局：所有可见模块都独占整行，不参与 4 列格子打包。
///
/// 每日推荐 / 新歌速递等原本在宽屏两两并排的模块，在 TV 上必须上下独立成行；
/// 顺序与显隐仍严格沿用 [visible]。
DiscoverGridLayout computeTvDiscoverGridLayout({
  required List<DiscoverSection> visible,
  required double width,
}) {
  return computeDiscoverGridLayout(
    visible: visible,
    sizeOf: (_) => DiscoverSectionSize.full,
    width: width,
  );
}

class _Placed {
  const _Placed(this.x, this.y, this.w, this.h);
  final int x;
  final int y;
  final int w;
  final int h;

  bool overlaps(int ox, int oy, int ow, int oh) =>
      ox < x + w && ox + ow > x && oy < y + h && oy + oh > y;
}

DiscoverGridBand _packBand(
  List<(DiscoverSection, DiscoverSectionSize)> pending,
  double cell,
) {
  const gap = DiscoverGridMetrics.gap;
  const cols = DiscoverGridMetrics.columns;
  final placed = <_Placed>[];
  final items = <DiscoverGridItem>[];
  var rows = 0;

  for (final (section, size) in pending) {
    final (w, h) = switch (size) {
      DiscoverSectionSize.compact => (1, 1),
      DiscoverSectionSize.wide => (2, 1),
      DiscoverSectionSize.tall => (1, 2),
      DiscoverSectionSize.large => (2, 2),
      DiscoverSectionSize.full => (cols, 1),
    };
    var placedX = 0;
    var placedY = 0;
    var found = false;
    for (var y = 0; !found; y++) {
      for (var x = 0; x <= cols - w; x++) {
        var collides = false;
        for (final p in placed) {
          if (p.overlaps(x, y, w, h)) {
            collides = true;
            break;
          }
        }
        if (!collides) {
          placedX = x;
          placedY = y;
          found = true;
          break;
        }
      }
    }
    placed.add(_Placed(placedX, placedY, w, h));
    if (placedY + h > rows) rows = placedY + h;
    items.add(DiscoverGridItem(
      section: section,
      size: size,
      rect: Rect.fromLTWH(
        placedX * (cell + gap),
        placedY * (cell + gap),
        w * cell + (w - 1) * gap,
        h * cell + (h - 1) * gap,
      ),
    ));
  }

  final height = rows > 0 ? rows * cell + (rows - 1) * gap : 0.0;
  return DiscoverGridBand.grid(items: List.unmodifiable(items), height: height);
}
