import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/modules/discover/discover_grid_layout.dart';
import 'package:md3music/modules/discover/discover_sections.dart';

void main() {
  group('DiscoverSectionSize 档位约束', () {
    test('私人 FM 只允许整行（仅位置调节），任意旧档位归一为整行；概念卡片只允许整行', () {
      expect(DiscoverSection.personalFm.allowedSizes, {DiscoverSectionSize.full});
      expect(DiscoverSection.personalFm.defaultSize, DiscoverSectionSize.full);
      for (final old in [
        DiscoverSectionSize.compact,
        DiscoverSectionSize.wide,
        DiscoverSectionSize.tall,
        DiscoverSectionSize.large,
      ]) {
        expect(DiscoverSection.personalFm.normalizeSize(old), DiscoverSectionSize.full);
      }
      expect(DiscoverSection.discoveryCards.allowedSizes, {DiscoverSectionSize.full});
      expect(DiscoverSection.discoveryCards.normalizeSize(DiscoverSectionSize.compact),
          DiscoverSectionSize.full);
      for (final s in [
        DiscoverSection.daily,
        DiscoverSection.newSongs,
        DiscoverSection.newAlbums,
        DiscoverSection.homeDiscover,
        DiscoverSection.conceptNewSong,
      ]) {
        expect(s.allowedSizes, DiscoverSectionSize.values.toSet());
        expect(s.defaultSize, DiscoverSectionSize.wide);
      }
    });

    test('卡片 UI 仅私人 FM 不支持（概念卡片槽位已独立支持）', () {
      expect(DiscoverSection.personalFm.supportsCardUi, isFalse);
      expect(
        DiscoverSection.values.where((s) => s.supportsCardUi).toSet(),
        DiscoverSection.values
            .where((s) => s != DiscoverSection.personalFm)
            .toSet(),
      );
    });
  });

  group('computeDiscoverGridLayout 纯布局', () {
    const visible = [
      DiscoverSection.personalFm,
      DiscoverSection.daily,
      DiscoverSection.newSongs,
      DiscoverSection.newAlbums,
      DiscoverSection.homeDiscover,
    ];

    DiscoverSectionSize wideOf(DiscoverSection s) => s.defaultSize;

    test('4 列网格：格宽 = (宽 - 左右 16*2 - 间距 12*3) / 4', () {
      const width = 400.0;
      final layout = computeDiscoverGridLayout(
        visible: visible,
        sizeOf: wideOf,
        width: width,
      );
      final expectedCell = (width - 32 - 36) / 4;
      expect(layout.cell, closeTo(expectedCell, 1e-9));
      // FM 整行独占一带，不参与格子打包。
      expect(layout.bands.first.isFull, isTrue);
      expect(layout.bands.first.fullSection, DiscoverSection.personalFm);
      expect(layout.itemOf(DiscoverSection.personalFm), isNull);
      // 其余 4 个 wide（2×1）两两一行。
      final grid = layout.bands[1];
      expect(grid.isFull, isFalse);
      expect(grid.items.length, 4);
      final daily = grid.items[0].rect;
      final songs = grid.items[1].rect;
      final albums = grid.items[2].rect;
      final home = grid.items[3].rect;
      expect(daily.width, closeTo(expectedCell * 2 + 12, 1e-9));
      expect(daily.height, closeTo(expectedCell, 1e-9));
      expect(songs.left, closeTo(expectedCell * 2 + 12 + 12, 1e-9));
      expect(songs.top, daily.top);
      expect(albums.top, closeTo(expectedCell + 12, 1e-9));
      expect(albums.left, 0);
      expect(home.top, albums.top);
      expect(grid.height, closeTo(expectedCell * 2 + 12, 1e-9));
    });

    test('compact / wide / large 档位尺寸与首次适配不重叠', () {
      const width = 400.0;
      final cell = (width - 32 - 36) / 4;
      const sizes = {
        DiscoverSection.personalFm: DiscoverSectionSize.full,
        DiscoverSection.daily: DiscoverSectionSize.compact,
        DiscoverSection.newSongs: DiscoverSectionSize.compact,
        DiscoverSection.newAlbums: DiscoverSectionSize.large,
        DiscoverSection.homeDiscover: DiscoverSectionSize.wide,
      };
      final layout = computeDiscoverGridLayout(
        visible: visible,
        sizeOf: (s) => sizes[s]!,
        width: width,
      );
      final grid = layout.bands[1];
      final daily = layout.itemOf(DiscoverSection.daily)!;
      final songs = layout.itemOf(DiscoverSection.newSongs)!;
      final albums = layout.itemOf(DiscoverSection.newAlbums)!;
      final home = layout.itemOf(DiscoverSection.homeDiscover)!;
      // 首次适配：两个 compact 排在第一行前两列；large 2×2 放在第一行右侧空出的
      // 两列（x=2,y=0）；wide 2×1 再回填第一列第二行空位（x=0,y=1）。
      expect(daily.rect.size, Size(cell, cell));
      expect(songs.rect.top, daily.rect.top);
      expect(songs.rect.left, closeTo(cell + 12, 1e-9));
      expect(albums.rect.width, closeTo(cell * 2 + 12, 1e-9));
      expect(albums.rect.height, closeTo(cell * 2 + 12, 1e-9));
      expect(albums.rect.left, closeTo(cell * 2 + 24, 1e-9));
      expect(albums.rect.top, 0);
      expect(home.rect.width, closeTo(cell * 2 + 12, 1e-9));
      expect(home.rect.height, closeTo(cell, 1e-9));
      expect(home.rect.left, 0);
      expect(home.rect.top, closeTo(cell + 12, 1e-9));
      // 任意两块不重叠。
      for (var i = 0; i < grid.items.length; i++) {
        for (var j = i + 1; j < grid.items.length; j++) {
          expect(grid.items[i].rect.overlaps(grid.items[j].rect), isFalse,
              reason: '${grid.items[i].section} 与 ${grid.items[j].section} 重叠');
        }
      }
    });

    test('tall 竖 1×2 档位：宽 1 格、高 2 格，与邻居不重叠，行数/带高正确', () {
      const width = 400.0;
      final cell = (width - 32 - 36) / 4;
      const sizes = {
        DiscoverSection.daily: DiscoverSectionSize.tall,
        DiscoverSection.newSongs: DiscoverSectionSize.wide,
        DiscoverSection.newAlbums: DiscoverSectionSize.compact,
      };
      final layout = computeDiscoverGridLayout(
        visible: const [
          DiscoverSection.daily,
          DiscoverSection.newSongs,
          DiscoverSection.newAlbums,
        ],
        sizeOf: (s) => sizes[s]!,
        width: width,
      );
      final grid = layout.bands[0];
      final tall = layout.itemOf(DiscoverSection.daily)!;
      final wide = layout.itemOf(DiscoverSection.newSongs)!;
      final compact = layout.itemOf(DiscoverSection.newAlbums)!;
      // tall 占第一列两行（x=0,y=0）；wide 2×1 放第一行第 2~3 列；compact 回填第一行第 4 列。
      expect(tall.rect.left, 0);
      expect(tall.rect.top, 0);
      expect(tall.rect.width, closeTo(cell, 1e-9));
      expect(tall.rect.height, closeTo(cell * 2 + 12, 1e-9));
      expect(wide.rect.left, closeTo(cell + 12, 1e-9));
      expect(wide.rect.top, 0);
      expect(compact.rect.left, closeTo(cell * 3 + 36, 1e-9));
      expect(compact.rect.top, 0);
      // 两块高：带高 = 2 行 × 格宽 + 1 个间距。
      expect(grid.height, closeTo(cell * 2 + 12, 1e-9));
      for (var i = 0; i < grid.items.length; i++) {
        for (var j = i + 1; j < grid.items.length; j++) {
          expect(grid.items[i].rect.overlaps(grid.items[j].rect), isFalse);
        }
      }
    });

    test('整行模块冲刷分带：整行前后各自成带，隐藏项不占位', () {
      final layout = computeDiscoverGridLayout(
        visible: const [
          DiscoverSection.daily,
          DiscoverSection.newSongs,
          DiscoverSection.personalFm,
          DiscoverSection.newAlbums,
          DiscoverSection.homeDiscover,
        ],
        sizeOf: (s) => s == DiscoverSection.personalFm
            ? DiscoverSectionSize.full
            : DiscoverSectionSize.wide,
        width: 400,
      );
      expect(layout.bands.map((b) => b.isFull).toList(), [false, true, false]);
      expect(layout.bands[0].items.map((i) => i.section),
          [DiscoverSection.daily, DiscoverSection.newSongs]);
      expect(layout.bands[2].items.map((i) => i.section),
          [DiscoverSection.newAlbums, DiscoverSection.homeDiscover]);
    });

    test('TV 单列布局：所有可见模块独占整行，每日推荐与新歌速递不同行', () {
      final layout = computeTvDiscoverGridLayout(
        visible: const [
          DiscoverSection.personalFm,
          DiscoverSection.daily,
          DiscoverSection.newSongs,
          DiscoverSection.newAlbums,
          DiscoverSection.homeDiscover,
        ],
        width: 960,
      );
      expect(layout.bands.every((b) => b.isFull), isTrue);
      expect(
        layout.bands.map((b) => b.fullSection).toList(),
        [
          DiscoverSection.personalFm,
          DiscoverSection.daily,
          DiscoverSection.newSongs,
          DiscoverSection.newAlbums,
          DiscoverSection.homeDiscover,
        ],
      );
      final dailyBand = layout.bands.indexWhere(
        (b) => b.fullSection == DiscoverSection.daily,
      );
      final newSongsBand = layout.bands.indexWhere(
        (b) => b.fullSection == DiscoverSection.newSongs,
      );
      expect(newSongsBand, dailyBand + 1);
    });

    test('宽度变化只改像素，不改分带关系与相对顺序', () {
      const sizes = {
        DiscoverSection.personalFm: DiscoverSectionSize.full,
        DiscoverSection.daily: DiscoverSectionSize.large,
        DiscoverSection.newSongs: DiscoverSectionSize.compact,
        DiscoverSection.newAlbums: DiscoverSectionSize.wide,
        DiscoverSection.homeDiscover: DiscoverSectionSize.wide,
      };
      String signature(double w) {
        final l = computeDiscoverGridLayout(
          visible: visible,
          sizeOf: (s) => sizes[s]!,
          width: w,
        );
        return l.bands
            .map((b) => b.isFull
                ? 'F:${b.fullSection!.name}'
                : b.items
                    .map((i) =>
                        '${i.section.name}@${(i.rect.left / (l.cell + DiscoverGridMetrics.gap)).toStringAsFixed(2)},${(i.rect.top / (l.cell + DiscoverGridMetrics.gap)).toStringAsFixed(2)}')
                    .join('|'))
            .join(';');
      }

      final base = computeDiscoverGridLayout(
        visible: visible,
        sizeOf: (s) => sizes[s]!,
        width: 390,
      );
      final grid = base.bands[1];
      // 分带关系与格子坐标（以格宽+间距为步长）必须与宽度无关。
      final stride = base.cell + DiscoverGridMetrics.gap;
      for (final w in [600.0, 720.0, 1200.0]) {
        final l = computeDiscoverGridLayout(
          visible: visible,
          sizeOf: (s) => sizes[s]!,
          width: w,
        );
        final lStride = l.cell + DiscoverGridMetrics.gap;
        expect(l.bands.length, base.bands.length);
        expect(l.bands[1].items.length, grid.items.length);
        for (var i = 0; i < grid.items.length; i++) {
          final a = grid.items[i];
          final b = l.bands[1].items[i];
          expect(b.section, a.section);
          expect(b.rect.left / lStride, closeTo(a.rect.left / stride, 1e-6));
          expect(b.rect.top / lStride, closeTo(a.rect.top / stride, 1e-6));
        }
      }
      // 签名在相同宽度下稳定。
      expect(signature(600), signature(600));
    });

    test('宽度过窄时 cell 归零但不崩', () {
      final layout = computeDiscoverGridLayout(
        visible: visible,
        sizeOf: (s) => DiscoverSectionSize.wide,
        width: 10,
      );
      expect(layout.cell, 0);
    });
  });

  group('平台默认布局', () {
    test('默认隐藏新碟上架；Windows 便携版每日推荐/新歌速递 2×1、其余整行；安卓刷歌推荐整行、其余主区块保持默认档', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final windowsDefaults = DiscoverSectionConfig.platformDefaults();
        expect(windowsDefaults.sizeOf(DiscoverSection.daily),
            DiscoverSectionSize.wide);
        expect(windowsDefaults.sizeOf(DiscoverSection.newSongs),
            DiscoverSectionSize.wide);
        for (final section in [
          DiscoverSection.newAlbums,
          DiscoverSection.homeDiscover,
          DiscoverSection.conceptNewSong,
          DiscoverSection.personalFm,
          DiscoverSection.conceptCard1,
        ]) {
          expect(windowsDefaults.sizeOf(section), DiscoverSectionSize.full,
              reason: '${section.name} 在 Windows 默认应为整行');
        }
        // 与运行中便携版保存的布局一致：隐藏新碟上架、概念新歌速递、概念卡片 5~8，
        // 卡片 UI 全关，外形全圆角。
        expect(windowsDefaults.hidden, {
          DiscoverSection.conceptNewSong,
          DiscoverSection.newAlbums,
        });
        expect(windowsDefaults.visible,
            isNot(contains(DiscoverSection.newAlbums)));
        expect(windowsDefaults.hiddenCardSlots,
            kDefaultHiddenConceptCardSlots);
        expect(windowsDefaults.cardUiSections, isEmpty);
        expect(windowsDefaults.shapeOf(DiscoverSection.daily),
            DiscoverCardShape.rounded);
        // 刷歌推荐上游加载慢，Windows 便携版默认同样排最后。
        expect(windowsDefaults.visible.last, DiscoverSection.homeDiscover);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      final androidDefaults = DiscoverSectionConfig.platformDefaults();
      expect(androidDefaults.hidden, {
        DiscoverSection.conceptNewSong,
        DiscoverSection.newAlbums,
      });
      expect(androidDefaults.visible, isNot(contains(DiscoverSection.newAlbums)));
      for (final section in [
        DiscoverSection.daily,
        DiscoverSection.newSongs,
      ]) {
        expect(androidDefaults.sizeOf(section), DiscoverSectionSize.wide,
            reason: '${section.name} 在安卓默认应为 2×1 矩形');
      }
      expect(androidDefaults.sizeOf(DiscoverSection.homeDiscover),
          DiscoverSectionSize.full,
          reason: '刷歌推荐在安卓默认应为整行列表');
      expect(androidDefaults.visible.last, DiscoverSection.homeDiscover);
      for (final section in [
        DiscoverSection.daily,
        DiscoverSection.newSongs,
        DiscoverSection.newAlbums,
        DiscoverSection.homeDiscover,
      ]) {
        expect(androidDefaults.shapeOf(section), DiscoverCardShape.rounded,
            reason: '${section.name} 在安卓默认/恢复默认后应为圆角');
      }
    });
  });

  group('hiddenComponents / restore 添加组件', () {
    test('只列出用户显式隐藏的条目，按 order 顺序', () {
      const base = DiscoverSectionConfig();
      expect(base.hiddenComponents, isEmpty);
      // 普通模块隐藏 + 概念槽位单独隐藏 + 整组关闭。
      final hidden = DiscoverSectionConfig(
        hidden: const {
          DiscoverSection.daily,
          DiscoverSection.discoveryCards,
        },
        hiddenCardSlots: const {DiscoverSection.conceptCard2},
      );
      expect(
        hidden.hiddenComponents,
        [
          DiscoverSection.daily,
          DiscoverSection.conceptCard2,
          DiscoverSection.discoveryCards,
        ],
      );
      // 整组关闭时槽位不重复列出（组键已代表整组）。
      final groupOnly = DiscoverSectionConfig(
        hidden: const {DiscoverSection.discoveryCards},
      );
      expect(groupOnly.hiddenComponents, [DiscoverSection.discoveryCards]);
    });

    test('restore 恢复普通模块/概念槽位/整组，不影响其它配置', () {
      final hidden = DiscoverSectionConfig(
        hidden: const {
          DiscoverSection.daily,
          DiscoverSection.discoveryCards,
          DiscoverSection.conceptNewSong,
        },
        hiddenCardSlots: const {DiscoverSection.conceptCard2},
      );
      // 普通模块：从 hidden 移除，其余不变。
      final afterDaily = hidden.restore(DiscoverSection.daily);
      expect(afterDaily.hidden, {
        DiscoverSection.discoveryCards,
        DiscoverSection.conceptNewSong,
      });
      expect(afterDaily.hiddenCardSlots, {DiscoverSection.conceptCard2});
      // 整组开关：从 hidden 移除后整组卡片可见。
      final afterGroup = hidden.restore(DiscoverSection.discoveryCards);
      expect(afterGroup.conceptCardsGroupVisible, isTrue);
      expect(afterGroup.hidden, {
        DiscoverSection.daily,
        DiscoverSection.conceptNewSong,
      });
      // 概念槽位：走 toggleConceptCardSlot，清掉单独隐藏；该槽位恢复可见。
      final afterSlot = hidden.restore(DiscoverSection.conceptCard2);
      expect(afterSlot.hiddenCardSlots, isEmpty);
      expect(afterSlot.visible, contains(DiscoverSection.conceptCard2));
      // 组开着但槽位被单独隐藏时，恢复该槽位不关整组。
      final slotOnly = DiscoverSectionConfig(
        hiddenCardSlots: const {DiscoverSection.conceptCard3},
      );
      final restored = slotOnly.restore(DiscoverSection.conceptCard3);
      expect(restored.conceptCardsGroupVisible, isTrue);
      expect(restored.hiddenCardSlots, isEmpty);
    });
  });
}
