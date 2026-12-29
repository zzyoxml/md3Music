import 'dart:convert';

import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/build_flags.dart';
import '../../core/platform_capabilities.dart';
import '../../core/remote/tv_card_focus.dart';
import '../../core/remote/tv_reorder.dart';
import '../../core/utils/app_toast.dart';
import '../../widgets/glass/glass_controls.dart';
import 'discover_card_shape.dart';

export 'discover_grid.dart' show DiscoverSectionsSliver, DiscoverSectionsSliverState;
export 'discover_card_shape.dart' show DiscoverCardShape;

enum DiscoverSection {
  personalFm,
  daily,
  newSongs,
  newAlbums,
  homeDiscover,
  conceptNewSong,

  /// 概念发现卡片的第 1~10 张，每张是可独立排序/显隐/调档位/外形/旋转的条目。
  /// `discoveryCards` 退为整组开关；这些槽位按上游返回顺序取前 [kConceptCardSlots] 张。
  conceptCard1,
  conceptCard2,
  conceptCard3,
  conceptCard4,
  conceptCard5,
  conceptCard6,
  conceptCard7,
  conceptCard8,
  conceptCard9,
  conceptCard10,
  discoveryCards,
}

/// 概念发现卡片最多渲染的卡片数（与槽位数一致）。
const int kConceptCardSlots = 10;

/// 所有概念卡片槽位，按序号排列。
const List<DiscoverSection> kConceptCardSections = [
  DiscoverSection.conceptCard1,
  DiscoverSection.conceptCard2,
  DiscoverSection.conceptCard3,
  DiscoverSection.conceptCard4,
  DiscoverSection.conceptCard5,
  DiscoverSection.conceptCard6,
  DiscoverSection.conceptCard7,
  DiscoverSection.conceptCard8,
  DiscoverSection.conceptCard9,
  DiscoverSection.conceptCard10,
];

/// 全平台默认隐藏的概念卡片槽位：概念卡片 5~8。
///
/// 冷启动默认只展示前四张概念卡片；旧存档（v<5）加载时也会并入这些默认隐藏项，
/// 用户之后可在编辑态「添加组件」逐个恢复。
const Set<DiscoverSection> kDefaultHiddenConceptCardSlots = {
  DiscoverSection.conceptCard5,
  DiscoverSection.conceptCard6,
  DiscoverSection.conceptCard7,
  DiscoverSection.conceptCard8,
};

/// 某槽位是否属于概念发现卡片。
bool isConceptCardSection(DiscoverSection section) =>
    kConceptCardSections.contains(section);

/// 槽位对应的 0 基下标（非槽位返回 -1）。
int conceptCardIndex(DiscoverSection section) =>
    kConceptCardSections.indexOf(section);

/// 模块档位：固定五档，不做自由缩放。
///
/// 只描述逻辑档位，像素尺寸由当前可用宽度换算（见 discover_grid_layout.dart）。
enum DiscoverSectionSize {
  compact,
  wide,
  tall,
  large,
  full,
}

extension DiscoverSectionSizeInfo on DiscoverSectionSize {
  String get label => switch (this) {
        DiscoverSectionSize.compact => '小 1×1',
        DiscoverSectionSize.wide => '宽 2×1',
        DiscoverSectionSize.tall => '竖 1×2',
        DiscoverSectionSize.large => '大 2×2',
        DiscoverSectionSize.full => '整行',
      };
}

double discoverSectionManagerSheetHeight(double viewportHeight) =>
    (viewportHeight * 0.85).clamp(0.0, 440.0).toDouble();

extension DiscoverSectionInfo on DiscoverSection {
  String get label => switch (this) {
        DiscoverSection.personalFm => '私人 FM',
        DiscoverSection.daily => '每日推荐',
        DiscoverSection.homeDiscover => '刷歌推荐',
        DiscoverSection.newSongs => '新歌速递',
        DiscoverSection.newAlbums => '新碟上架',
        DiscoverSection.conceptNewSong => '概念新歌速递',
        DiscoverSection.conceptCard1 => '概念卡片 1',
        DiscoverSection.conceptCard2 => '概念卡片 2',
        DiscoverSection.conceptCard3 => '概念卡片 3',
        DiscoverSection.conceptCard4 => '概念卡片 4',
        DiscoverSection.conceptCard5 => '概念卡片 5',
        DiscoverSection.conceptCard6 => '概念卡片 6',
        DiscoverSection.conceptCard7 => '概念卡片 7',
        DiscoverSection.conceptCard8 => '概念卡片 8',
        DiscoverSection.conceptCard9 => '概念卡片 9',
        DiscoverSection.conceptCard10 => '概念卡片 10',
        DiscoverSection.discoveryCards => '概念发现卡片',
      };

  IconData get icon => switch (this) {
        DiscoverSection.personalFm => Icons.radio_outlined,
        DiscoverSection.daily => Icons.today_outlined,
        DiscoverSection.homeDiscover => Icons.refresh,
        DiscoverSection.newSongs => Icons.music_note_outlined,
        DiscoverSection.newAlbums => Icons.album_outlined,
        DiscoverSection.conceptNewSong => Icons.auto_awesome_outlined,
        DiscoverSection.conceptCard1 || DiscoverSection.conceptCard2 ||
        DiscoverSection.conceptCard3 || DiscoverSection.conceptCard4 ||
        DiscoverSection.conceptCard5 || DiscoverSection.conceptCard6 ||
        DiscoverSection.conceptCard7 || DiscoverSection.conceptCard8 ||
        DiscoverSection.conceptCard9 || DiscoverSection.conceptCard10 =>
          Icons.album_outlined,
        DiscoverSection.discoveryCards => Icons.grid_view_outlined,
      };

  /// 该模块是否支持「卡片发现UI」形态（轮播/大卡）。
  ///
  /// 私人 FM 自带电台卡形态，不参与卡片 UI 切换。概念卡片槽位与其余区块
  /// 同权：每张卡可独立开关卡片 UI（轮播形态）。
  bool get supportsCardUi => this != DiscoverSection.personalFm;

  /// 允许的尺寸档位。
  ///
  /// - 私人 FM：只保留整行档（仅能调位置/显隐）；它的外形用于卡片内部的封面。
  /// - 概念发现卡片：一张卡一块的 N 块堆叠，只允许整行。
  Set<DiscoverSectionSize> get allowedSizes => switch (this) {
        DiscoverSection.personalFm => const {DiscoverSectionSize.full},
        DiscoverSection.discoveryCards => const {DiscoverSectionSize.full},
        // 概念卡片槽位默认整行，但允许全部档位（用户可自由调整）。
        DiscoverSection.conceptCard1 || DiscoverSection.conceptCard2 ||
        DiscoverSection.conceptCard3 || DiscoverSection.conceptCard4 ||
        DiscoverSection.conceptCard5 || DiscoverSection.conceptCard6 ||
        DiscoverSection.conceptCard7 || DiscoverSection.conceptCard8 ||
        DiscoverSection.conceptCard9 || DiscoverSection.conceptCard10 =>
          const {
            DiscoverSectionSize.compact,
            DiscoverSectionSize.wide,
            DiscoverSectionSize.tall,
            DiscoverSectionSize.large,
            DiscoverSectionSize.full,
          },
        _ => const {
            DiscoverSectionSize.compact,
            DiscoverSectionSize.wide,
            DiscoverSectionSize.tall,
            DiscoverSectionSize.large,
            DiscoverSectionSize.full,
          },
      };

  DiscoverSectionSize get defaultSize => switch (this) {
        DiscoverSection.personalFm => DiscoverSectionSize.full,
        DiscoverSection.discoveryCards => DiscoverSectionSize.full,
        // 概念卡片槽位默认整行：保持「一张卡一块堆叠」的既有观感。
        DiscoverSection.conceptCard1 || DiscoverSection.conceptCard2 ||
        DiscoverSection.conceptCard3 || DiscoverSection.conceptCard4 ||
        DiscoverSection.conceptCard5 || DiscoverSection.conceptCard6 ||
        DiscoverSection.conceptCard7 || DiscoverSection.conceptCard8 ||
        DiscoverSection.conceptCard9 || DiscoverSection.conceptCard10 =>
          DiscoverSectionSize.full,
        _ => DiscoverSectionSize.wide,
      };

  /// 该模块的默认外形（MD3E shape 节奏：不同模块给不同轮廓，整行档忽略）。
  DiscoverCardShape get defaultShape => switch (this) {
        DiscoverSection.personalFm => DiscoverCardShape.rounded,
        DiscoverSection.daily => DiscoverCardShape.arch,
        DiscoverSection.newSongs => DiscoverCardShape.puffy,
        DiscoverSection.newAlbums => DiscoverCardShape.cookie,
        DiscoverSection.homeDiscover => DiscoverCardShape.clover,
        DiscoverSection.conceptNewSong => DiscoverCardShape.flower,
        DiscoverSection.conceptCard1 || DiscoverSection.conceptCard2 ||
        DiscoverSection.conceptCard3 || DiscoverSection.conceptCard4 ||
        DiscoverSection.conceptCard5 || DiscoverSection.conceptCard6 ||
        DiscoverSection.conceptCard7 || DiscoverSection.conceptCard8 ||
        DiscoverSection.conceptCard9 || DiscoverSection.conceptCard10 ||
        DiscoverSection.discoveryCards => DiscoverCardShape.rounded,
      };

  /// 把任意档位夹到该模块允许的档位：优先原档，其次取档位序列里最近的合法档。
  DiscoverSectionSize normalizeSize(DiscoverSectionSize size) {
    final allowed = allowedSizes;
    if (allowed.contains(size)) return size;
    var best = defaultSize;
    var bestDistance = 99;
    for (final candidate in DiscoverSectionSize.values) {
      if (!allowed.contains(candidate)) continue;
      final distance = (candidate.index - size.index).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        best = candidate;
      }
    }
    return best;
  }
}

/// 与导航栏的 Tab 配置独立；一个快照保存顺序、显隐、档位与各模块卡片 UI。
class DiscoverSectionConfig {
  const DiscoverSectionConfig({
    this.order = DiscoverSection.values,
    this.hidden = const {},
    this.sizes = const {},
    this.cardUiSections = const {},
    this.shapes = const {},
    this.rotations = const {},
    this.hiddenCardSlots = const {},
    this.availableCardCount = -1,
  });

  /// 默认布局：新碟上架、概念新歌速递默认隐藏（opt-in，可在编辑态「添加组件」恢复）；
  /// 概念发现卡片组默认开启——冷启动即请求并渲染，不依赖用户先进编辑态。
  /// 已保存过配置的用户不受影响。
  static DiscoverSectionConfig platformDefaults() => DiscoverSectionConfig(
        // 刷歌推荐接口上游响应稳定在 1s 左右，放到最后避免首屏长时间骨架。
        order: const [
          DiscoverSection.personalFm,
          DiscoverSection.daily,
          DiscoverSection.newSongs,
          DiscoverSection.newAlbums,
          DiscoverSection.conceptNewSong,
          DiscoverSection.conceptCard1,
          DiscoverSection.conceptCard2,
          DiscoverSection.conceptCard3,
          DiscoverSection.conceptCard4,
          DiscoverSection.conceptCard5,
          DiscoverSection.conceptCard6,
          DiscoverSection.conceptCard7,
          DiscoverSection.conceptCard8,
          DiscoverSection.conceptCard9,
          DiscoverSection.conceptCard10,
          DiscoverSection.homeDiscover,
          DiscoverSection.discoveryCards,
        ],
        hidden: {
          DiscoverSection.conceptNewSong,
          DiscoverSection.newAlbums,
        },
        // 全平台默认隐藏概念卡片 5~8，避免冷启动铺出过多整行概念卡片；
        // 用户可在编辑态「添加组件」里按需找回。前四张默认展示。
        hiddenCardSlots: kDefaultHiddenConceptCardSlots,
        // 安卓四个默认 2×1 矩形使用圆角外形（恢复默认后同样回落圆角）。
        shapes: {
          DiscoverSection.daily: DiscoverCardShape.rounded,
          DiscoverSection.newSongs: DiscoverCardShape.rounded,
          DiscoverSection.newAlbums: DiscoverCardShape.rounded,
          DiscoverSection.homeDiscover: DiscoverCardShape.rounded,
        },
      );

  /// 整组概念卡片是否开启：作为组开关，隐藏时所有槽位不参与布局、不请求数据。
  bool get conceptCardsGroupVisible => !hidden.contains(DiscoverSection.discoveryCards);

  // settings_ 前缀确保「还原所有设置」会清除布局，但不涉及账号数据。
  static const preferenceKey = 'settings_discover_sections';
  final List<DiscoverSection> order;
  final Set<DiscoverSection> hidden;

  /// 各模块档位。未记录的模块取 [DiscoverSectionInfo.defaultSize]。
  final Map<DiscoverSection, DiscoverSectionSize> sizes;

  /// 开启「卡片发现UI」的模块集合（按模块独立）。
  final Set<DiscoverSection> cardUiSections;

  /// 各模块外形（MD3E shapes）；未记录的模块取 [DiscoverSectionInfo.defaultShape]。
  final Map<DiscoverSection, DiscoverCardShape> shapes;

  /// 各模块外形的旋转角度（0/90/180/270，顺时针）；未记录按 0°。
  final Map<DiscoverSection, int> rotations;

  /// 被用户单独隐藏的概念卡片槽位。与组开关 `discoveryCards` 分离：
  /// 组开时只有这里的槽位不显示；组关时全部槽位都不显示。
  final Set<DiscoverSection> hiddenCardSlots;

  /// 上游实际返回的卡片数（-1 = 不限，仅配置层不裁剪）。渲染层据此隐藏没有
  /// 对应数据的槽位；不落盘。见 [withAvailableCardCount]。
  final int availableCardCount;

  /// 把任意整数角度规范成 0/90/180/270 之一（其它值取最近 90°）。
  static int normalizeRotation(int degrees) {
    final mod = ((degrees % 360) + 360) % 360;
    final snapped = ((mod + 45) ~/ 90) * 90;
    return snapped % 360;
  }

  /// 某模块外形的旋转角度（0/90/180/270）。
  int rotationOf(DiscoverSection section) =>
      normalizeRotation(rotations[section] ?? 0);

  /// 实际渲染用的旋转角度：私人 FM 用 [rotationOf]（封面外形旋转）；
  /// 其它模块在整行档固定圆角，旋转恒为 0；其余用 [rotationOf]。
  int displayRotationFor(DiscoverSection section) =>
      shapeSelectableFor(section) ? rotationOf(section) : 0;

  /// 该模块是否允许旋转外形：只有非圆角的外形旋转才有可感知变化。
  bool canRotateShape(DiscoverSection section) =>
      shapeSelectableFor(section) && shapeOf(section) != DiscoverCardShape.rounded;

  /// 设置单个模块外形的旋转角度（会规范到 90° 倍数）；整行档位（非 FM）
  /// 或圆角外形下直接返回 this。
  DiscoverSectionConfig withRotation(DiscoverSection section, int degrees) {
    if (!canRotateShape(section)) return this;
    final normalized = normalizeRotation(degrees);
    if (rotationOf(section) == normalized && rotations.containsKey(section)) return this;
    final next = {...rotations, section: normalized};
    return DiscoverSectionConfig(
      order: order,
      hidden: hidden,
      sizes: sizes,
      cardUiSections: cardUiSections,
      shapes: shapes,
      rotations: Map.unmodifiable(next),
      hiddenCardSlots: hiddenCardSlots,
    );
  }

  /// 某模块的外形；非法/未知值回退默认。
  ///
  /// 私人 FM 的 `shapeOf` 表示卡片内部封面的外形；其它模块的外形只作用于
  /// 非整行档，整行时一律按圆角渲染（见 [displayShapeFor]）。
  DiscoverCardShape shapeOf(DiscoverSection section) =>
      shapes[section] ?? section.defaultShape;

  /// 该模块在当前档位下是否还能选择外形：私人 FM 恒可（封面外形），
  /// 其它模块选了整行后外形被禁用并已回落为圆角。
  bool shapeSelectableFor(DiscoverSection section) =>
      section == DiscoverSection.personalFm ||
      sizeOf(section) != DiscoverSectionSize.full;

  /// 实际渲染用的外形：私人 FM 用 [shapeOf]（封面外形）；其它模块整行时
  /// 固定圆角矩形，不沿用任何个性形状；其余用 [shapeOf]。
  DiscoverCardShape displayShapeFor(DiscoverSection section) =>
      shapeSelectableFor(section) ? shapeOf(section) : DiscoverCardShape.rounded;

  /// 平台默认档位：
  /// - Windows 便携版：每日推荐与新歌速递并排为 2×1，其余模块整行
  ///   （私人 FM、刷歌推荐、概念卡片全整行）；
  /// - 安卓端：刷歌推荐同为整行，其余沿用模块默认档（每日推荐/新歌速递 2×1）。
  static DiscoverSectionSize platformDefaultSizeOf(DiscoverSection section) {
    if (!isWindowsDesktop && section != DiscoverSection.homeDiscover) {
      return section.defaultSize;
    }
    return switch (section) {
      DiscoverSection.daily ||
      DiscoverSection.newSongs => DiscoverSectionSize.wide,
      _ => DiscoverSectionSize.full,
    };
  }

  /// 某模块的档位（永远落在 allowedSizes 内）。
  DiscoverSectionSize sizeOf(DiscoverSection section) => section
      .normalizeSize(sizes[section] ?? platformDefaultSizeOf(section));

  /// 某模块是否开启卡片 UI。
  bool cardUiFor(DiscoverSection section) => cardUiSections.contains(section);

  /// 概念卡片槽位的卡片 UI 形态：槽位自身独立开关（与其他模块同权）。
  /// 旧配置里的整组开关 key（discoveryCards）已在 load() 迁移为各槽位开启。
  bool cardUiForSlot(DiscoverSection slot) => cardUiSections.contains(slot);

  /// 兼容旧语义：任一模块开启卡片 UI 即为 true。
  bool get cardUi => cardUiSections.isNotEmpty;

  /// 可见区块：隐藏的项不显示；整组概念卡片关闭时，所有卡片槽位也不显示
  /// （即使槽位自己没被单独隐藏）。这样旧配置里只有 `discoveryCards` 记录了
  /// 显隐也能正确迁移——组开关就是整组显隐的权威。
  List<DiscoverSection> get visible {
    final groupOff = hidden.contains(DiscoverSection.discoveryCards);
    return order.where((section) {
      // discoveryCards 只是整组开关，不再作为可渲染的整行条目出现在网格里。
      if (section == DiscoverSection.discoveryCards) return false;
      if (hidden.contains(section)) return false;
      if (isConceptCardSection(section)) {
        if (groupOff) return false;
        if (hiddenCardSlots.contains(section)) return false;
        if (availableCardCount >= 0 &&
            conceptCardIndex(section) >= availableCardCount) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  /// 按上游实际返回卡片数裁剪可见槽位（只在内存中使用，不落盘）：没有对应
  /// 卡片的槽位不进入网格，避免渲染空白整行；用户仍保留对这些槽位的自定义设置。
  DiscoverSectionConfig withAvailableCardCount(int count) =>
      DiscoverSectionConfig(
        order: order,
        hidden: hidden,
        sizes: sizes,
        cardUiSections: cardUiSections,
        shapes: shapes,
        rotations: rotations,
        hiddenCardSlots: hiddenCardSlots,
        availableCardCount: count,
      );

  /// 单独切换一个概念卡片槽位的显隐；打开槽位时自动把整组开关也打开，
  /// 否则会出现「槽位开了但整组关着、卡片仍不显示」的困惑。
  DiscoverSectionConfig toggleConceptCardSlot(DiscoverSection slot) {
    if (!isConceptCardSection(slot)) return this;
    final nextSlots = {...hiddenCardSlots};
    final next = {...hidden};
    final groupOff = next.contains(DiscoverSection.discoveryCards);
    final slotHidden = nextSlots.contains(slot) || next.contains(slot);
    if (groupOff) {
      // 整组关着：打开整组，并清除该槽位的单独隐藏（让这张卡可见）。
      next.remove(DiscoverSection.discoveryCards);
      next.remove(slot);
      nextSlots.remove(slot);
    } else if (slotHidden) {
      // 组开着但该卡被单独隐藏：恢复它。
      nextSlots.remove(slot);
      next.remove(slot);
    } else {
      // 组开着且该卡可见：单独隐藏它。
      nextSlots.add(slot);
    }
    return DiscoverSectionConfig(
      order: order,
      hidden: Set.unmodifiable(next),
      sizes: sizes,
      cardUiSections: cardUiSections,
      shapes: shapes,
      rotations: rotations,
      hiddenCardSlots: Set.unmodifiable(nextSlots),
    );
  }

  static Future<DiscoverSectionConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(preferenceKey);
    if (saved == null) return platformDefaults();
    try {
      final data = jsonDecode(saved);
      if (data is! Map<String, dynamic>) return platformDefaults();
      final savedVersion = data['v'] is num ? (data['v'] as num).toInt() : 1;
      final byId = {for (final section in DiscoverSection.values) section.name: section};
      final order = <DiscoverSection>[];
      for (final id in (data['order'] is List ? data['order'] as List : const [])) {
        final section = byId[id];
        if (section != null && !order.contains(section)) order.add(section);
      }
      // 去重、忽略旧 ID；将将来新增的区块补到末尾，不重置用户已有顺序。
      // discoveryCards 已不再是可见条目（仅为整组开关），不补进排序列表。
      order.addAll(DiscoverSection.values.where(
          (section) => section != DiscoverSection.discoveryCards && !order.contains(section)));
      order.removeWhere((section) => section == DiscoverSection.discoveryCards);
      // v5 及更早的默认顺序把刷歌推荐放在中间；用户未自定义过顺序时
      // 一次性迁移到末尾（刷歌上游响应慢，放最后避免首屏骨架）。
      if (savedVersion < 6 && order.isNotEmpty) {
        const legacyDefaultOrder =
            'personalFm,daily,newSongs,newAlbums,homeDiscover,conceptNewSong,'
            'conceptCard1,conceptCard2,conceptCard3,conceptCard4,conceptCard5,'
            'conceptCard6,conceptCard7,conceptCard8,conceptCard9,conceptCard10';
        if (order.map((s) => s.name).join(',') == legacyDefaultOrder) {
          order.remove(DiscoverSection.homeDiscover);
          order.add(DiscoverSection.homeDiscover);
        }
      }
      final hidden = <DiscoverSection>{
        for (final id in (data['hidden'] is List ? data['hidden'] as List : const []))
          if (byId[id] != null) byId[id]!,
      };
      // 槽位自身默认可见，整组显隐完全由 discoveryCards 控制（visible getter
      // 会过滤）。旧配置里若曾单独隐藏过槽位，这里读到的 hidden 已包含它们，
      // 保留即可；无需把组开关展开到槽位。
      final sizes = <DiscoverSection, DiscoverSectionSize>{};
      final rawSizes = data['sizes'];
      if (rawSizes is Map) {
        for (final entry in rawSizes.entries) {
          final section = byId[entry.key];
          if (section == null) continue;
          final parsed = DiscoverSectionSize.values.where((s) => s.name == entry.value);
          sizes[section] = parsed.isEmpty ? section.defaultSize : parsed.first;
        }
      }
      // Windows 便携版默认布局从四宫格改为全整行列表：旧存档（v<4）里的
      // 所有非 FM 模块档位一次性迁移为整行，保留顺序/显隐/卡片 UI；之后用户
      // 主动调整并保存（v4）的档位不再覆盖。
      if (isWindowsDesktop && savedVersion < 4) {
        for (final section in DiscoverSection.values) {
          if (section == DiscoverSection.personalFm) continue;
          sizes[section] = DiscoverSectionSize.full;
        }
      }
      final cardUiSections = <DiscoverSection>{};
      if (data['cardUiSections'] is List) {
        for (final id in data['cardUiSections'] as List) {
          final section = byId[id];
          if (section != null && section.supportsCardUi) cardUiSections.add(section);
        }
      } else if (data['cardUi'] == true) {
        // v1 全局开关：迁移为所有支持卡片 UI 的模块都开启。
        cardUiSections.addAll(
            DiscoverSection.values.where((section) => section.supportsCardUi));
      }
      // 旧配置的整组卡片 UI 开关（discoveryCards 组键）迁移为「全部概念卡片
      // 槽位开启」：组键本身不是可渲染条目，槽位独立化后按槽位 membership 生效，
      // 不迁移的话老用户的「概念卡片轮播」设置会静默丢失。
      if (cardUiSections.remove(DiscoverSection.discoveryCards)) {
        cardUiSections.addAll(kConceptCardSections);
      }
      final shapes = <DiscoverSection, DiscoverCardShape>{};
      final rawShapes = data['shapes'];
      if (rawShapes is Map) {
        for (final entry in rawShapes.entries) {
          final section = byId[entry.key];
          if (section == null) continue;
          final parsed = DiscoverCardShape.values.where((s) => s.name == entry.value);
          shapes[section] = parsed.isEmpty ? section.defaultShape : parsed.first;
        }
      }
      // 旧配置里非 FM 模块选了整行却仍带着个性外形：整行固定圆角，读入即回落；
      // 私人 FM 的 shapes 是封面外形，保留。
      final rotations = <DiscoverSection, int>{};
      final rawRotations = data['rotations'];
      if (rawRotations is Map) {
        for (final entry in rawRotations.entries) {
          final section = byId[entry.key];
          if (section == null) continue;
          final value = entry.value;
          if (value is num) {
            rotations[section] = normalizeRotation(value.round());
          }
        }
      }
      for (final section in DiscoverSection.values) {
        if (section == DiscoverSection.personalFm) continue;
        final size = section.normalizeSize(sizes[section] ?? platformDefaultSizeOf(section));
        if (size == DiscoverSectionSize.full) {
          if (shapes[section] != DiscoverCardShape.rounded) {
            shapes[section] = DiscoverCardShape.rounded;
          }
          if ((rotations[section] ?? 0) != 0) rotations[section] = 0;
        }
      }
      // 单独隐藏的卡片槽位（与整组开关分离）。旧配置没有该字段 → 空集。
      final hiddenCardSlots = <DiscoverSection>{};
      final rawHiddenSlots = data['hiddenCardSlots'];
      if (rawHiddenSlots is List) {
        for (final id in rawHiddenSlots) {
          final section = byId[id];
          if (section != null && isConceptCardSection(section)) {
            hiddenCardSlots.add(section);
          }
        }
      }
      // 全平台新默认：概念卡片 5~8 默认隐藏。旧存档（v<5）一次性并入，
      // 之后用户主动恢复并保存（v5）的选择不再被覆盖。
      if (savedVersion < 5) {
        hiddenCardSlots.addAll(kDefaultHiddenConceptCardSlots);
      }
      return DiscoverSectionConfig(
        order: List.unmodifiable(order),
        hidden: Set.unmodifiable(hidden),
        sizes: Map.unmodifiable(sizes),
        cardUiSections: Set.unmodifiable(cardUiSections),
        shapes: Map.unmodifiable(shapes),
        rotations: Map.unmodifiable(rotations),
        hiddenCardSlots: Set.unmodifiable(hiddenCardSlots),
      );
    } catch (_) {
      return platformDefaults();
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(preferenceKey, jsonEncode({
      'v': 6,
      'order': order.map((section) => section.name).toList(),
      'hidden': hidden.map((section) => section.name).toList(),
      'sizes': {
        for (final section in DiscoverSection.values) section.name: sizeOf(section).name,
      },
      'cardUiSections': cardUiSections.map((section) => section.name).toList(),
      // 旧版本降级读取：全开/全关的汇总，新版本读 cardUiSections 为准。
      'cardUi': cardUiSections.isNotEmpty,
      'shapes': {
        for (final section in DiscoverSection.values) section.name: shapeOf(section).name,
      },
      'rotations': {
        for (final section in DiscoverSection.values) section.name: rotationOf(section),
      },
      'hiddenCardSlots': hiddenCardSlots.map((section) => section.name).toList(),
    }));
    if (!saved) throw StateError('保存发现页布局失败');
  }

  DiscoverSectionConfig toggle(DiscoverSection section) {
    final next = {...hidden};
    if (!next.remove(section)) next.add(section);
    return DiscoverSectionConfig(
      order: order,
      hidden: Set.unmodifiable(next),
      sizes: sizes,
      cardUiSections: cardUiSections,
      shapes: shapes,
      rotations: rotations,
      hiddenCardSlots: hiddenCardSlots,
    );
  }

  /// 当前被用户隐藏、可重新加回的条目，按 [order] 顺序。
  ///
  /// 只列用户显式隐藏的：概念槽位仅算 `hidden` / `hiddenCardSlots` 里的，
  /// 不把「整组关闭导致全隐藏」或「上游数据不足没有对应卡片」误列为可添加项。
  List<DiscoverSection> get hiddenComponents => order.where((section) {
        if (section == DiscoverSection.discoveryCards) {
          return hidden.contains(section);
        }
        if (hidden.contains(section)) return true;
        if (isConceptCardSection(section)) {
          return hiddenCardSlots.contains(section);
        }
        return false;
      }).toList();

  /// 把一个已隐藏的条目恢复显示。
  ///
  /// 概念槽位走 [toggleConceptCardSlot]：整组关闭时它会连组一起打开，
  /// 避免出现「槽位恢复了但整组还关着、卡片仍不显示」。
  DiscoverSectionConfig restore(DiscoverSection section) {
    if (isConceptCardSection(section)) return toggleConceptCardSlot(section);
    return toggle(section);
  }

  /// 兼容旧调用：批量开/关所有支持卡片 UI 的模块。
  DiscoverSectionConfig withCardUi(bool value) => DiscoverSectionConfig(
        order: order,
        hidden: hidden,
        sizes: sizes,
        cardUiSections: value
            ? Set.unmodifiable(
                DiscoverSection.values
                    .where((section) => section.supportsCardUi &&
                        section != DiscoverSection.discoveryCards))
            : const {},
        shapes: shapes,
        rotations: rotations,
        hiddenCardSlots: hiddenCardSlots,
      );

  /// 只改一个模块的卡片 UI，不影响其它模块。
  DiscoverSectionConfig withSectionCardUi(DiscoverSection section, bool value) {
    if (!section.supportsCardUi) return this;
    final next = {...cardUiSections};
    if (value) {
      next.add(section);
    } else {
      next.remove(section);
    }
    return DiscoverSectionConfig(
      order: order,
      hidden: hidden,
      sizes: sizes,
      cardUiSections: Set.unmodifiable(next),
      shapes: shapes,
      rotations: rotations,
      hiddenCardSlots: hiddenCardSlots,
    );
  }

  /// 设置模块档位；不在该模块允许范围内的档位会被夹到最近合法档。
  ///
  /// 非 FM 模块（私人 FM 的 shapes 是封面外形）切到整行时，外形同时禁用并
  /// 自动回落为圆角矩形；之后即使缩回小档位，也保持回落后的圆角，用户可再选。
  DiscoverSectionConfig withSize(DiscoverSection section, DiscoverSectionSize size) {
    final normalized = section.normalizeSize(size);
    final forceRounded = section != DiscoverSection.personalFm &&
        normalized == DiscoverSectionSize.full;
    final shapeAlreadyRounded =
        !forceRounded || (shapes[section] ?? section.defaultShape) == DiscoverCardShape.rounded;
    final rotationAlreadyZero = !forceRounded || (rotations[section] ?? 0) == 0;
    if (sizeOf(section) == normalized &&
        sizes.containsKey(section) &&
        shapeAlreadyRounded &&
        rotationAlreadyZero) {
      return this;
    }
    final next = {...sizes, section: normalized};
    final nextShapes = {...shapes};
    final nextRotations = {...rotations};
    if (forceRounded) {
      nextShapes[section] = DiscoverCardShape.rounded;
      nextRotations[section] = 0;
    }
    return DiscoverSectionConfig(
      order: order,
      hidden: hidden,
      sizes: Map.unmodifiable(next),
      cardUiSections: cardUiSections,
      shapes: forceRounded ? Map.unmodifiable(nextShapes) : shapes,
      rotations: forceRounded ? Map.unmodifiable(nextRotations) : rotations,
      hiddenCardSlots: hiddenCardSlots,
    );
  }

  /// 设置单个模块的外形；整行档位（非 FM）下外形已禁用，调用直接返回 this。
  /// 换形状时旋转保持不变；只影响该模块，不影响其它模块。
  DiscoverSectionConfig withShape(DiscoverSection section, DiscoverCardShape shape) {
    if (!shapeSelectableFor(section)) return this;
    if (shapeOf(section) == shape && shapes.containsKey(section)) return this;
    final next = {...shapes, section: shape};
    return DiscoverSectionConfig(
      order: order,
      hidden: hidden,
      sizes: sizes,
      cardUiSections: cardUiSections,
      shapes: Map.unmodifiable(next),
      rotations: rotations,
      hiddenCardSlots: hiddenCardSlots,
    );
  }

  /// 与现成的 M3E / TV 排序组件使用相同下标语义，向下拖动时 newIndex 含 +1。
  DiscoverSectionConfig reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= order.length || newIndex < 0 || newIndex > order.length) return this;
    final next = [...order];
    final section = next.removeAt(oldIndex);
    next.insert(newIndex > oldIndex ? newIndex - 1 : newIndex, section);
    return DiscoverSectionConfig(
      order: List.unmodifiable(next),
      hidden: hidden,
      sizes: sizes,
      cardUiSections: cardUiSections,
      shapes: shapes,
      rotations: rotations,
      hiddenCardSlots: hiddenCardSlots,
    );
  }

  /// 直接目标下标语义（拖拽提交用）：把 [from] 处模块移动到最终下标 [to]。
  DiscoverSectionConfig moveTo(int from, int to) {
    if (from < 0 || from >= order.length || to < 0 || to >= order.length || from == to) return this;
    final next = [...order];
    final section = next.removeAt(from);
    next.insert(to, section);
    return DiscoverSectionConfig(
      order: List.unmodifiable(next),
      hidden: hidden,
      sizes: sizes,
      cardUiSections: cardUiSections,
      shapes: shapes,
      rotations: rotations,
      hiddenCardSlots: hiddenCardSlots,
    );
  }
}

/// 沿用 LaunchPad 管理的 M3E 排序列表 + 开关 + 重置交互，不修改导航栏配置。
class DiscoverSectionManager extends StatefulWidget {
  const DiscoverSectionManager({super.key, required this.config, required this.onChanged});
  final DiscoverSectionConfig config;
  final ValueChanged<DiscoverSectionConfig> onChanged;

  @override
  State<DiscoverSectionManager> createState() => _DiscoverSectionManagerState();
}

class _DiscoverSectionManagerState extends State<DiscoverSectionManager> {
  late DiscoverSectionConfig _config = widget.config;
  late final TvReorderController _reorder = TvReorderController(
    itemCount: () => _config.order.length,
    onReorder: (from, to) => _apply(_config.reorder(from, to)),
    labelOf: (index) => _config.order[index].label,
    onToast: (message, {long = false}) => showToast(message, long: long),
  );

  void _apply(DiscoverSectionConfig next) {
    setState(() => _config = next);
    widget.onChanged(next);
  }

  @override
  void dispose() {
    _reorder.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Row(children: [
          Expanded(child: Text('发现页管理', style: Theme.of(context).textTheme.titleMedium)),
          TvCardFocus(
            onSelect: () => _apply(DiscoverSectionConfig.platformDefaults()),
            debugLabel: 'discover-reset',
            child: M3ETextButton(
              onPressed: () => _apply(DiscoverSectionConfig.platformDefaults()),
              child: const Text('重置'),
            ),
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Text('拖拽排序，开关控制发现页区块是否显示；卡片 UI 可按模块单独开启',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
      ),
      Expanded(child: M3EReorderableDismissibleList(
        listPadding: const EdgeInsets.symmetric(horizontal: 8),
        itemCount: _config.order.length,
        keyBuilder: (index) => ValueKey(_config.order[index].name),
        onReorder: (from, to) => _apply(_config.reorder(from, to)),
        style: M3EDismissibleCardStyle(
          outerRadius: 0, innerRadius: 0, gap: 0, padding: EdgeInsets.zero,
          color: Colors.transparent, direction: DismissDirection.none,
          focusRingColor: kTvBuild ? Colors.transparent : null,
        ),
        itemBuilder: (context, index) {
          final section = _config.order[index];
          final visible = !_config.hidden.contains(section);
          void toggle() => _apply(_config.toggle(section));
          final cardOn = _config.cardUiFor(section);
          final row = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                key: ValueKey('discover-manager-${section.name}'),
                leading: Icon(section.icon, color: visible ? cs.primary : cs.onSurfaceVariant),
                title: Text(section.label),
                subtitle: Text(visible ? '显示在发现页' : '未显示'),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  AppSwitch(value: visible, onChanged: (_) => toggle()),
                  Icon(Icons.drag_handle, size: 20, color: cs.onSurfaceVariant),
                ]),
              ),
              if (section.supportsCardUi &&
                  section != DiscoverSection.discoveryCards)
                Padding(
                  padding: const EdgeInsets.only(left: 56, right: 16, bottom: 4),
                  child: Row(
                    key: ValueKey('discover-manager-card-ui-${section.name}'),
                    children: [
                      Icon(Icons.dashboard_customize_outlined,
                          size: 18,
                          color: cardOn ? cs.primary : cs.onSurfaceVariant),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '卡片 UI（轮播 / 大卡）',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                        ),
                      ),
                      AppSwitch(
                        value: cardOn,
                        onChanged: (value) => _apply(_config.withSectionCardUi(section, value)),
                      ),
                    ],
                  ),
                ),
            ],
          );
          return kTvBuild
              ? TvReorderItem(index: index, controller: _reorder, onSelect: toggle, child: row)
              : row;
        },
      )),
    ]);
  }
}
