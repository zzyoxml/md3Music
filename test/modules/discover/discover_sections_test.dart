import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:md3music/modules/discover/discover_sections.dart';
import 'package:md3music/data/models/album.dart';
import 'package:md3music/widgets/compact_album_grid.dart';
import 'package:md3music/widgets/m3e_floating_toolbar.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _layout(DiscoverSectionConfig config, VoidCallback onEdit, {Widget? status}) =>
    MaterialApp(home: Scaffold(body: CustomScrollView(slivers: [
      DiscoverSectionsSliver(
        config: config, onEdit: onEdit, status: status,
        sectionBuilder: (section) => SizedBox(
          key: ValueKey('cell-${section.name}'),
          height: section == DiscoverSection.personalFm ? 120 : 260,
          child: Text(section.label),
        ),
      ),
    ])));

Finder _cell(DiscoverSection section) => find.byKey(ValueKey('cell-${section.name}'));

/// 默认可见顺序：新碟上架/概念新歌与概念卡片 5~8 默认隐藏，其中刷歌推荐
/// 放在最后（上游加载较慢，避免首屏骨架）。
const List<DiscoverSection> _defaultVisibleSections = [
  DiscoverSection.personalFm,
  DiscoverSection.daily,
  DiscoverSection.newSongs,
  DiscoverSection.conceptCard1,
  DiscoverSection.conceptCard2,
  DiscoverSection.conceptCard3,
  DiscoverSection.conceptCard4,
  DiscoverSection.conceptCard9,
  DiscoverSection.conceptCard10,
  DiscoverSection.homeDiscover,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('默认新碟上架、概念新歌与概念卡片 5~8 隐藏；概念卡片组默认开启', () async {
    final config = await DiscoverSectionConfig.load();
    expect(config.visible, _defaultVisibleSections);
    expect(config.hidden, {
      DiscoverSection.conceptNewSong,
      DiscoverSection.newAlbums,
    });
    expect(config.hiddenCardSlots, kDefaultHiddenConceptCardSlots);
    // 改档位/旋转必须保留默认隐藏槽位，否则编辑一次就会把 5~8 重新露出来。
    expect(
      config.withSize(DiscoverSection.daily, DiscoverSectionSize.full)
          .hiddenCardSlots,
      kDefaultHiddenConceptCardSlots,
    );
    expect(
      config.withRotation(DiscoverSection.personalFm, 90).hiddenCardSlots,
      kDefaultHiddenConceptCardSlots,
    );
    expect(config.cardUi, isFalse);
    expect(config.order, [
      DiscoverSection.personalFm,
      DiscoverSection.daily,
      DiscoverSection.newSongs,
      DiscoverSection.newAlbums,
      DiscoverSection.conceptNewSong,
      ...kConceptCardSections,
      DiscoverSection.homeDiscover,
      DiscoverSection.discoveryCards,
    ]);
    await config.toggle(DiscoverSection.newSongs).save();
    final restored = await DiscoverSectionConfig.load();
    expect(restored.hidden, {
      DiscoverSection.newSongs,
      DiscoverSection.conceptNewSong,
      DiscoverSection.newAlbums,
    });
    expect((await SharedPreferences.getInstance()).getKeys(), {DiscoverSectionConfig.preferenceKey});
  });

  test('发现页管理弹层跟随内容高度并受屏幕高度限制', () {
    expect(discoverSectionManagerSheetHeight(720), 440);
    expect(discoverSectionManagerSheetHeight(300), 255);
  });

  test('发现页新碟预览显示四张，其它紧凑专辑网格仍默认为六张', () {
    const albums = <Album>[];
    final discoverPreview = CompactAlbumGrid(
      albums: albums, onTap: (_) {}, regionKey: 'discover-preview', maxItems: 4,
    );
    final defaultGrid = CompactAlbumGrid(
      albums: albums, onTap: (_) {}, regionKey: 'default-preview',
    );
    expect(discoverPreview.maxItems, 4);
    expect(defaultGrid.maxItems, 6);
  });

  test('上下拖动语义正确，顺序与开关作为同一快照跨重载保留', () async {
    var config = const DiscoverSectionConfig(hidden: {});
    config = config.reorder(3, 1).toggle(DiscoverSection.daily);
    await config.save();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.order[1], DiscoverSection.newAlbums);
    expect(loaded.hidden, {DiscoverSection.daily});
    final movedDown = loaded.reorder(1, 5);
    expect(movedDown.order[4], DiscoverSection.newAlbums);
    expect(movedDown.reorder(-1, 0), same(movedDown));
    expect(movedDown.reorder(0, movedDown.order.length + 1), same(movedDown));
  });

  test('卡片发现UI默认关闭，开关与排序、显隐共用同一份快照', () async {
    var config = const DiscoverSectionConfig(hidden: {}).withCardUi(true);
    config = config.toggle(DiscoverSection.daily).reorder(3, 1);
    await config.save();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.cardUi, isTrue);
    expect(loaded.hidden, {DiscoverSection.daily});
    expect(loaded.order[1], DiscoverSection.newAlbums);
    final reset = DiscoverSectionConfig.platformDefaults();
    expect(reset.cardUi, isFalse);
  });

  test('旧配置去重、忽略无效 ID，并将新碟等缺失区块补到末尾', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(DiscoverSectionConfig.preferenceKey, jsonEncode({
      'order': ['newSongs', 'deleted', 'newSongs', 'daily'],
      'hidden': ['deleted', 'daily'],
    }));
    final config = await DiscoverSectionConfig.load();
    expect(config.order.take(2), [DiscoverSection.newSongs, DiscoverSection.daily]);
    // discoveryCards 已不是可见条目（仅整组开关），不参与排序列表。
    expect(config.order.toSet(),
        DiscoverSection.values.where((s) => s != DiscoverSection.discoveryCards).toSet());
    expect(config.order.length, DiscoverSection.values.length - 1);
    expect(config.hidden, {DiscoverSection.daily});
    await prefs.setString(DiscoverSectionConfig.preferenceKey, '{bad json');
    expect((await DiscoverSectionConfig.load()).visible, _defaultVisibleSections);
  });

  test('v5 旧默认顺序迁移：刷歌推荐移到最后，自定义顺序保持不变', () async {
    final prefs = await SharedPreferences.getInstance();
    final legacyOrder = [
      'personalFm',
      'daily',
      'newSongs',
      'newAlbums',
      'homeDiscover',
      'conceptNewSong',
      ...kConceptCardSections.map((s) => s.name),
    ];
    await prefs.setString(
      DiscoverSectionConfig.preferenceKey,
      jsonEncode({'v': 5, 'order': legacyOrder, 'hidden': []}),
    );
    final migrated = await DiscoverSectionConfig.load();
    expect(migrated.order.last, DiscoverSection.homeDiscover);
    expect(migrated.visible.last, DiscoverSection.homeDiscover);

    final customOrder = ['homeDiscover', 'daily', 'personalFm'];
    await prefs.setString(
      DiscoverSectionConfig.preferenceKey,
      jsonEncode({'v': 5, 'order': customOrder, 'hidden': []}),
    );
    final customized = await DiscoverSectionConfig.load();
    expect(
      customized.order.take(customOrder.length).map((s) => s.name).toList(),
      customOrder,
    );
  });

  test('还原所有设置清除发现页配置但保留登录状态', () async {
    FlutterSecureStorage.setMockInitialValues({});
    await const DiscoverSectionConfig(hidden: {DiscoverSection.daily}).save();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('kugou_current_userid', 'fixture-user');
    await SettingsRepository().resetAllSettingsToDefaults();
    expect(prefs.containsKey(DiscoverSectionConfig.preferenceKey), isFalse);
    expect(prefs.getString('kugou_current_userid'), 'fixture-user');
    expect((await DiscoverSectionConfig.load()).visible, _defaultVisibleSections);
  });

  testWidgets('宽屏：FM/刷歌整行，每日推荐与新歌速递 2×1 并排；编辑只在页尾出现', (tester) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var edits = 0;
    // 只显示 5 个主区块（其余概念区块/卡片槽位隐藏），便于直接核对排布与页尾编辑按钮。
    final shown = DiscoverSectionConfig(
      hidden: DiscoverSection.values
          .where((s) => ![
                DiscoverSection.personalFm,
                DiscoverSection.daily,
                DiscoverSection.newSongs,
                DiscoverSection.newAlbums,
                DiscoverSection.homeDiscover,
              ].contains(s))
          .toSet(),
    );
    await tester.pumpWidget(_layout(shown, () => edits++));
    await tester.pumpAndSettle();
    final fmWidth = tester.getSize(_cell(DiscoverSection.personalFm)).width;
    final daily = tester.getRect(_cell(DiscoverSection.daily));
    final home = tester.getRect(_cell(DiscoverSection.homeDiscover));
    final songs = tester.getRect(_cell(DiscoverSection.newSongs));
    final albums = tester.getRect(_cell(DiscoverSection.newAlbums));
    // 整行 FM 占满内容宽（槽位无页边距，卡片自带 16 内边距）。
    expect(fmWidth, 1200);
    // 格宽 = (宽 - 左右各 16 - 间距 12×3) / 4，wide 2×1 = 格宽×2 + 间距 12。
    final wideW = (1200 - 32 - 36) / 4 * 2 + 12;
    expect(daily.width, closeTo(wideW, 0.01));
    expect(songs.width, closeTo(wideW, 0.01));
    expect(albums.width, closeTo(wideW, 0.01));
    // 每日/新歌 2×1 同一行；新碟单独一行 wide；刷歌整行与 FM 同宽。
    expect(daily.top, songs.top);
    expect(songs.left, greaterThan(daily.left));
    expect(albums.top, greaterThan(daily.top));
    expect(home.top, greaterThan(albums.top));
    expect(home.width, closeTo(fmWidth, 0.01));
    final edit = find.byKey(const ValueKey('discover-edit'));
    // 编辑按钮在所有区块之后（页尾），不在网格块中间。
    expect(tester.getTopLeft(edit).dy, greaterThan(home.bottom));
    await tester.ensureVisible(edit);
    await tester.pumpAndSettle();
    expect(edit.hitTestable(), findsOneWidget);
    await tester.tap(edit);
    expect(edits, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏下概念卡片槽位整行独占，不与邻居并排；旧的整行聚合条目不再渲染', (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 只显示概念新歌 + 第一张概念卡片槽位。
    final config = DiscoverSectionConfig(
      hidden: DiscoverSection.values
          .where((s) =>
              s != DiscoverSection.conceptNewSong &&
              s != DiscoverSection.conceptCard1 &&
              s != DiscoverSection.discoveryCards)
          .toSet(),
    );
    await tester.pumpWidget(_layout(config, () {}));
    await tester.pumpAndSettle();

    // 槽位默认整行：占满内容宽；旧的 discoveryCards 整行条目不再出现。
    final card = tester.getRect(_cell(DiscoverSection.conceptCard1));
    expect(card.width, 1200);
    expect(card.left, 0);
    expect(_cell(DiscoverSection.discoveryCards), findsNothing);
    expect(tester.getRect(_cell(DiscoverSection.conceptNewSong)).width,
        closeTo((1200 - 32 - 36) / 4 * 2 + 12, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏单列：默认 wide 档仍为两列宽（2×1），隐藏后不留空位', (tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final config = const DiscoverSectionConfig(hidden: {})
        .reorder(0, 5)
        .toggle(DiscoverSection.homeDiscover);
    await tester.pumpWidget(_layout(config, () {}));
    await tester.pumpAndSettle();
    expect(_cell(DiscoverSection.homeDiscover), findsNothing);
    // wide 2×1 在 390 宽下占内容宽的一半（四列网格的两列）。
    expect(tester.getSize(_cell(DiscoverSection.daily)).width,
        closeTo((390 - 32 - 36) / 4 * 2 + 12, 0.01));
    expect(tester.getRect(_cell(DiscoverSection.newSongs)).top,
        tester.getRect(_cell(DiscoverSection.daily)).top);
    expect(tester.getSize(_cell(DiscoverSection.personalFm)).width, 390);
    expect(tester.takeException(), isNull);
  });

  testWidgets('概念两区块默认隐藏不渲染；在管理面板打开后才出现在列表中', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 默认配置：概念新歌速递隐藏；概念卡片组默认开启，第一张卡即构建。
    await tester.pumpWidget(_layout(DiscoverSectionConfig.platformDefaults(), () {}));
    await tester.pumpAndSettle();
    expect(_cell(DiscoverSection.conceptNewSong), findsNothing);
    expect(_cell(DiscoverSection.conceptCard1), findsOneWidget);
    expect(_cell(DiscoverSection.newSongs), findsOneWidget);

    // 手动打开概念新歌速递后按顺序构建；旧的 discoveryCards 聚合条目不渲染。
    final shown = DiscoverSectionConfig.platformDefaults()
        .toggle(DiscoverSection.conceptNewSong);
    await tester.pumpWidget(_layout(shown, () {}));
    await tester.pumpAndSettle();
    expect(_cell(DiscoverSection.conceptNewSong), findsOneWidget);
    expect(_cell(DiscoverSection.conceptCard1), findsOneWidget);
    expect(_cell(DiscoverSection.discoveryCards), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑态浮栏「恢复默认」提交当前平台默认布局', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    DiscoverSectionConfig? committed;
    final shown = DiscoverSectionConfig(
      hidden: DiscoverSection.values
          .where((s) => s != DiscoverSection.personalFm && s != DiscoverSection.daily)
          .toSet(),
    ).withSize(DiscoverSection.daily, DiscoverSectionSize.compact);
    // 复刻页面接线：网格 + 底部 Vibrant 悬浮工具栏，恢复默认走网格 State 的
    // 公共入口（非 TV 的编辑动作已从页尾迁到浮栏）。
    final gridKey = GlobalKey<DiscoverSectionsSliverState>();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Stack(children: [
      CustomScrollView(slivers: [
        DiscoverSectionsSliver(
          key: gridKey,
          config: shown,
          editing: true,
          onEdit: () {},
          onConfigChanged: (next) => committed = next,
          sectionBuilder: (section) => const SizedBox(height: 40),
        ),
      ]),
      Positioned(
        left: 16,
        right: 16,
        bottom: 12,
        child: Center(
          child: M3EFloatingToolbar(
            label: '编辑模式',
            primaryLabel: '完成',
            onPrimary: () {},
            actions: [
              M3EFloatingToolbarAction(
                icon: Icons.restore,
                tooltip: '恢复默认',
                widgetKey: const ValueKey('discover-reset-default'),
                onPressed: () => gridKey.currentState?.resetToDefaults(),
              ),
            ],
          ),
        ),
      ),
    ]))));
    await tester.pumpAndSettle();
    final reset = find.byKey(const ValueKey('discover-reset-default'));
    expect(reset, findsOneWidget);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(committed, isNotNull);
    expect(committed!.sizeOf(DiscoverSection.daily), DiscoverSectionSize.wide);
    expect(committed!.visible, DiscoverSectionConfig.platformDefaults().visible);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全部关闭或加载失败仍能进入编辑，不会锁死布局', (tester) async {
    // 视口给足高度，确保页尾编辑按钮在屏内（懒加载 sliver 不会挂载屏外项）。
    tester.view.physicalSize = const Size(800, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // 本用例测错误态可编辑性：显式隐藏概念卡片组，避免默认开启的卡片把
    // 页尾编辑按钮顶出视口干扰断言。
    final noCards = DiscoverSectionConfig.platformDefaults()
        .toggle(DiscoverSection.discoveryCards);
    await tester.pumpWidget(_layout(
      DiscoverSectionConfig(hidden: DiscoverSection.values.toSet()), () {},
      status: const Text('加载中'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('加载中'), findsNothing);
    expect(find.byKey(const ValueKey('discover-edit')).hitTestable(), findsOneWidget);
    await tester.pumpWidget(_layout(noCards, () {},
        status: const Text('网络错误')));
    await tester.pumpAndSettle();
    expect(find.text('网络错误'), findsOneWidget);
    expect(find.byKey(const ValueKey('discover-edit')).hitTestable(), findsOneWidget);
  });

  test('v1 配置（无 sizes）：默认档位全为 wide、FM/概念卡片为 full；无 cardUiSections 时按旧 cardUi 迁移', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(DiscoverSectionConfig.preferenceKey, jsonEncode({
      'order': ['personalFm', 'daily', 'discoveryCards'],
      'hidden': [],
      'cardUi': true,
    }));
    final config = await DiscoverSectionConfig.load();
    expect(config.sizeOf(DiscoverSection.personalFm), DiscoverSectionSize.full);
    expect(config.sizeOf(DiscoverSection.discoveryCards), DiscoverSectionSize.full);
    expect(config.sizeOf(DiscoverSection.daily), DiscoverSectionSize.wide);
    expect(config.sizeOf(DiscoverSection.newSongs), DiscoverSectionSize.wide);
    // 旧全局 cardUi=true → 所有支持卡片 UI 的模块开启，FM 不参与；
    // 旧组键 discoveryCards 迁移为「全部概念卡片槽位开启」。
    expect(config.cardUiFor(DiscoverSection.daily), isTrue);
    expect(config.cardUiFor(DiscoverSection.newAlbums), isTrue);
    expect(config.cardUiFor(DiscoverSection.discoveryCards), isFalse);
    expect(config.cardUiForSlot(DiscoverSection.conceptCard1), isTrue);
    expect(config.cardUiSections.contains(DiscoverSection.personalFm), isFalse);
  });

  test('Windows 旧版配置（v<4）一次性迁移为全整行；v4 自定义档位保留', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(DiscoverSectionConfig.preferenceKey, jsonEncode({
        'v': 3,
        'order': ['personalFm', 'daily', 'newSongs'],
        'hidden': ['newSongs'],
        'sizes': {
          'daily': 'wide',
          'newSongs': 'tall',
          'conceptCard1': 'compact',
        },
      }));
      final migrated = await DiscoverSectionConfig.load();
      expect(migrated.sizeOf(DiscoverSection.personalFm), DiscoverSectionSize.full);
      expect(migrated.sizeOf(DiscoverSection.daily), DiscoverSectionSize.full);
      expect(migrated.sizeOf(DiscoverSection.newSongs), DiscoverSectionSize.full);
      expect(migrated.sizeOf(DiscoverSection.conceptCard1), DiscoverSectionSize.full);
      expect(migrated.hidden, contains(DiscoverSection.newSongs));
      // 迁移后保存为 v4，用户主动调整的档位不再被覆盖。
      final customized =
          migrated.withSize(DiscoverSection.daily, DiscoverSectionSize.tall);
      await customized.save();
      final loaded = await DiscoverSectionConfig.load();
      expect(loaded.sizeOf(DiscoverSection.daily), DiscoverSectionSize.tall);
      expect(loaded.sizeOf(DiscoverSection.newSongs), DiscoverSectionSize.full);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('v2 配置：每模块卡片 UI 独立、非法档位回退/夹取、往返一致', () async {
    var config = const DiscoverSectionConfig(hidden: {})
        .withSectionCardUi(DiscoverSection.daily, true)
        .withSectionCardUi(DiscoverSection.newSongs, false)
        // 私人 FM 只允许整行：任意档位都归一为整行
        .withSize(DiscoverSection.personalFm, DiscoverSectionSize.compact)
        .withSize(DiscoverSection.newAlbums, DiscoverSectionSize.large)
        // 概念发现卡片只允许整行
        .withSize(DiscoverSection.discoveryCards, DiscoverSectionSize.wide);
    expect(config.sizeOf(DiscoverSection.personalFm), DiscoverSectionSize.full);
    expect(config.sizeOf(DiscoverSection.newAlbums), DiscoverSectionSize.large);
    expect(config.sizeOf(DiscoverSection.discoveryCards), DiscoverSectionSize.full);
    expect(config.withSectionCardUi(DiscoverSection.personalFm, true).cardUiFor(DiscoverSection.personalFm), isFalse);
    // 修改一个模块的卡片 UI 不影响其它模块。
    config = config.withSectionCardUi(DiscoverSection.daily, false)
        .withSectionCardUi(DiscoverSection.newAlbums, true);
    expect(config.cardUiFor(DiscoverSection.daily), isFalse);
    expect(config.cardUiFor(DiscoverSection.newAlbums), isTrue);
    expect(config.cardUiFor(DiscoverSection.newSongs), isFalse);
    await config.save();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.cardUiFor(DiscoverSection.newAlbums), isTrue);
    expect(loaded.cardUiFor(DiscoverSection.daily), isFalse);
    for (final s in DiscoverSection.values) {
      expect(loaded.sizeOf(s), config.sizeOf(s), reason: '档位往返一致：$s');
    }
    // 直接写入非法档位名/未知 id 时安全回退。
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(DiscoverSectionConfig.preferenceKey, jsonEncode({
      'sizes': {'daily': 'gigantic', 'unknown': 'full'},
      'cardUiSections': ['daily', 'personalFm', 'unknown'],
      'hidden': [],
    }));
    final sanitized = await DiscoverSectionConfig.load();
    expect(sanitized.sizeOf(DiscoverSection.daily), DiscoverSectionSize.wide);
    // 旧配置里 FM 的 wide/large/compact 读入时都归一为整行（仅位置调节）。
    await prefs.setString(DiscoverSectionConfig.preferenceKey, jsonEncode({
      'sizes': {'personalFm': 'large', 'daily': 'compact'},
      'hidden': [],
    }));
    final migrated = await DiscoverSectionConfig.load();
    expect(migrated.sizeOf(DiscoverSection.personalFm), DiscoverSectionSize.full);
    expect(migrated.sizeOf(DiscoverSection.daily), DiscoverSectionSize.compact);
    expect(sanitized.cardUiFor(DiscoverSection.daily), isTrue);
    expect(sanitized.cardUiSections.contains(DiscoverSection.personalFm), isFalse);
  });

  test('外形（shapes）：默认映射、withShape 只改一个模块、v2 往返与非法回退', () async {
    const defaults = DiscoverSectionConfig(hidden: {});
    expect(defaults.shapeOf(DiscoverSection.daily), DiscoverCardShape.arch);
    expect(defaults.shapeOf(DiscoverSection.newSongs), DiscoverCardShape.puffy);
    expect(defaults.shapeOf(DiscoverSection.newAlbums), DiscoverCardShape.cookie);
    expect(defaults.shapeOf(DiscoverSection.homeDiscover), DiscoverCardShape.clover);
    expect(defaults.shapeOf(DiscoverSection.conceptNewSong), DiscoverCardShape.flower);
    // 私人 FM 的外形用于卡片内封面，默认保持圆角（不影响旧观感）。
    expect(defaults.shapeOf(DiscoverSection.personalFm), DiscoverCardShape.rounded);
    expect(defaults.shapeOf(DiscoverSection.discoveryCards), DiscoverCardShape.rounded);

    final changed = defaults
        .withShape(DiscoverSection.daily, DiscoverCardShape.cookie)
        .withShape(DiscoverSection.newSongs, DiscoverCardShape.rounded);
    expect(changed.shapeOf(DiscoverSection.daily), DiscoverCardShape.cookie);
    expect(changed.shapeOf(DiscoverSection.newSongs), DiscoverCardShape.rounded);
    // 其它模块不受影响。
    expect(changed.shapeOf(DiscoverSection.newAlbums), DiscoverCardShape.cookie);
    expect(changed.shapeOf(DiscoverSection.homeDiscover), DiscoverCardShape.clover);
    // 其它字段保留。
    expect(changed.order, defaults.order);
    expect(changed.sizeOf(DiscoverSection.daily), DiscoverSectionSize.wide);
    await changed.save();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.shapeOf(DiscoverSection.daily), DiscoverCardShape.cookie);
    expect(loaded.shapeOf(DiscoverSection.newSongs), DiscoverCardShape.rounded);
    // 刷歌默认整行：整行档固定圆角，load 时非圆角外形回落圆角。
    expect(loaded.shapeOf(DiscoverSection.homeDiscover), DiscoverCardShape.rounded);
    // 从 v1（没有 shapes 字段）加载走默认外形。
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(DiscoverSectionConfig.preferenceKey, jsonEncode({'order': ['daily'], 'hidden': []}));
    final legacy = await DiscoverSectionConfig.load();
    expect(legacy.shapeOf(DiscoverSection.newSongs), DiscoverCardShape.puffy);
    // 非法形状名回退到模块默认。
    await prefs.setString(DiscoverSectionConfig.preferenceKey, jsonEncode({
      'sizes': {},
      'shapes': {'daily': 'hexagon', 'unknown': 'arch'},
      'hidden': [],
    }));
    final sanitized = await DiscoverSectionConfig.load();
    expect(sanitized.shapeOf(DiscoverSection.daily), DiscoverCardShape.arch);
    expect(sanitized.shapes.containsKey(DiscoverSection.daily), isTrue);
  });

  test('整行档位禁用外形并自动回落圆角；缩回小档仍可从圆角重新选', () async {
    const base = DiscoverSectionConfig(hidden: {});
    expect(base.shapeSelectableFor(DiscoverSection.daily), isTrue);
    expect(base.displayShapeFor(DiscoverSection.daily), DiscoverCardShape.arch);
    // 个性化后切到整行：自动回落 rounded，且整行下 withShape 无效。
    final full = base
        .withShape(DiscoverSection.daily, DiscoverCardShape.cookie)
        .withSize(DiscoverSection.daily, DiscoverSectionSize.full);
    expect(full.sizeOf(DiscoverSection.daily), DiscoverSectionSize.full);
    expect(full.shapeOf(DiscoverSection.daily), DiscoverCardShape.rounded);
    expect(full.displayShapeFor(DiscoverSection.daily), DiscoverCardShape.rounded);
    expect(full.shapeSelectableFor(DiscoverSection.daily), isFalse);
    expect(full.withShape(DiscoverSection.daily, DiscoverCardShape.gem).shapeOf(DiscoverSection.daily),
        DiscoverCardShape.rounded);
    // 其它模块不受影响。
    expect(full.shapeOf(DiscoverSection.newSongs), DiscoverCardShape.puffy);
    expect(full.displayShapeFor(DiscoverSection.newSongs), DiscoverCardShape.puffy);
    // 已经整行（sizes 里记着 full、shapes 没有该模块）时 withShape 同样无效。
    final fullNoEntry = base.withSize(DiscoverSection.homeDiscover, DiscoverSectionSize.full);
    expect(fullNoEntry.withShape(DiscoverSection.homeDiscover, DiscoverCardShape.gem)
            .shapeOf(DiscoverSection.homeDiscover),
        DiscoverCardShape.rounded);
    // 缩回大 2×2：仍保持回落后的圆角，可再选个性形状。
    final back = full.withSize(DiscoverSection.daily, DiscoverSectionSize.large);
    expect(back.shapeSelectableFor(DiscoverSection.daily), isTrue);
    expect(back.shapeOf(DiscoverSection.daily), DiscoverCardShape.rounded);
    final rePicked = back.withShape(DiscoverSection.daily, DiscoverCardShape.gem);
    expect(rePicked.shapeOf(DiscoverSection.daily), DiscoverCardShape.gem);
    expect(rePicked.displayShapeFor(DiscoverSection.daily), DiscoverCardShape.gem);
    // 私人 FM 的 shapes 是封面外形：整行下始终可选、不被重置。
    final fm = base
        .withShape(DiscoverSection.personalFm, DiscoverCardShape.gem)
        .withSize(DiscoverSection.personalFm, DiscoverSectionSize.full);
    expect(fm.shapeSelectableFor(DiscoverSection.personalFm), isTrue);
    expect(fm.shapeOf(DiscoverSection.personalFm), DiscoverCardShape.gem);
    expect(fm.displayShapeFor(DiscoverSection.personalFm), DiscoverCardShape.gem);
    expect(fm.withShape(DiscoverSection.personalFm, DiscoverCardShape.cookie)
            .shapeOf(DiscoverSection.personalFm),
        DiscoverCardShape.cookie);
    // v2 往返：整行回落后的 rounded 被持久化。
    await full.save();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.shapeOf(DiscoverSection.daily), DiscoverCardShape.rounded);
    expect(loaded.shapeSelectableFor(DiscoverSection.daily), isFalse);
    // 旧配置里「非 FM 模块整行却带着个性形状」：读入即回落为圆角，FM 的封面外形保留。
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        DiscoverSectionConfig.preferenceKey,
        jsonEncode({
          'sizes': {'daily': 'full', 'newSongs': 'large', 'personalFm': 'full'},
          'shapes': {
            'daily': 'gem',
            'newSongs': 'gem',
            'personalFm': 'flower',
            'discoveryCards': 'arch',
          },
          'hidden': [],
        }));
    final migrated = await DiscoverSectionConfig.load();
    expect(migrated.shapeOf(DiscoverSection.daily), DiscoverCardShape.rounded);
    expect(migrated.shapeOf(DiscoverSection.newSongs), DiscoverCardShape.gem);
    expect(migrated.shapeOf(DiscoverSection.personalFm), DiscoverCardShape.flower);
    expect(migrated.shapeOf(DiscoverSection.discoveryCards), DiscoverCardShape.rounded);
  });

  test('外形旋转（rotations）：默认 0、withRotation 只改一个模块、v2 往返、整行回落与圆角忽略', () async {
    const base = DiscoverSectionConfig(hidden: {});
    // 默认全部 0°。
    for (final s in DiscoverSection.values) {
      expect(base.rotationOf(s), 0, reason: '$s 默认不旋转');
    }
    // 非整行、非圆角形状可旋转：只改该模块，其它字段保留。
    final daily = base
        .withShape(DiscoverSection.daily, DiscoverCardShape.arch)
        .withRotation(DiscoverSection.daily, 90);
    expect(daily.rotationOf(DiscoverSection.daily), 90);
    expect(daily.displayRotationFor(DiscoverSection.daily), 90);
    expect(daily.shapeOf(DiscoverSection.daily), DiscoverCardShape.arch);
    expect(daily.rotationOf(DiscoverSection.newSongs), 0);
    expect(daily.sizeOf(DiscoverSection.daily), DiscoverSectionSize.wide);
    // 任意整数角度规范到 0/90/180/270。
    expect(daily.withRotation(DiscoverSection.daily, 450).rotationOf(DiscoverSection.daily), 90);
    expect(daily.withRotation(DiscoverSection.daily, -90).rotationOf(DiscoverSection.daily), 270);
    expect(daily.withRotation(DiscoverSection.daily, 135).rotationOf(DiscoverSection.daily), 180);
    expect(DiscoverSectionConfig.normalizeRotation(360), 0);
    expect(DiscoverSectionConfig.normalizeRotation(44), 0);
    expect(DiscoverSectionConfig.normalizeRotation(46), 90);
    // 圆角外形旋转无变化：忽略。
    final rounded = base.withShape(DiscoverSection.newSongs, DiscoverCardShape.rounded);
    expect(rounded.canRotateShape(DiscoverSection.newSongs), isFalse);
    expect(rounded.withRotation(DiscoverSection.newSongs, 90).rotationOf(DiscoverSection.newSongs), 0);
    expect(base.canRotateShape(DiscoverSection.daily), isTrue); // arch
    expect(base.canRotateShape(DiscoverSection.newAlbums), isTrue); // cookie
    // 换形状保留旋转；换回圆角后渲染按 0 处理但配置保留。
    final rotatedCookie = daily.withShape(DiscoverSection.daily, DiscoverCardShape.cookie);
    expect(rotatedCookie.rotationOf(DiscoverSection.daily), 90);
    expect(rotatedCookie.canRotateShape(DiscoverSection.daily), isTrue);
    // 非 FM 模块切整行：外形回落圆角且旋转归 0。
    final full = daily.withSize(DiscoverSection.daily, DiscoverSectionSize.full);
    expect(full.shapeOf(DiscoverSection.daily), DiscoverCardShape.rounded);
    expect(full.rotationOf(DiscoverSection.daily), 0);
    expect(full.displayRotationFor(DiscoverSection.daily), 0);
    expect(full.withRotation(DiscoverSection.daily, 90).rotationOf(DiscoverSection.daily), 0);
    expect(full.canRotateShape(DiscoverSection.daily), isFalse);
    // 缩回小档后可重新旋转。
    final back = full.withSize(DiscoverSection.daily, DiscoverSectionSize.wide)
        .withShape(DiscoverSection.daily, DiscoverCardShape.arch);
    expect(back.withRotation(DiscoverSection.daily, 180).rotationOf(DiscoverSection.daily), 180);
    // 私人 FM：封面外形与旋转始终可选（整行不影响）。
    final fm = base
        .withShape(DiscoverSection.personalFm, DiscoverCardShape.gem)
        .withSize(DiscoverSection.personalFm, DiscoverSectionSize.full)
        .withRotation(DiscoverSection.personalFm, 270);
    expect(fm.shapeOf(DiscoverSection.personalFm), DiscoverCardShape.gem);
    expect(fm.rotationOf(DiscoverSection.personalFm), 270);
    expect(fm.displayRotationFor(DiscoverSection.personalFm), 270);
    // v2 往返：旋转持久化，其它模块不受影响。
    await daily.save();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.rotationOf(DiscoverSection.daily), 90);
    expect(loaded.shapeOf(DiscoverSection.daily), DiscoverCardShape.arch);
    expect(loaded.rotationOf(DiscoverSection.newSongs), 0);
    // 旧配置没有 rotations 字段 → 全部 0°。
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(DiscoverSectionConfig.preferenceKey,
        jsonEncode({'sizes': {}, 'shapes': {'daily': 'arch'}, 'hidden': []}));
    final legacy = await DiscoverSectionConfig.load();
    expect(legacy.rotationOf(DiscoverSection.daily), 0);
    // 非法旋转值忽略/归一；非 FM 整行历史配置带旋转 → 读入归 0，FM 保留。
    await prefs.setString(
        DiscoverSectionConfig.preferenceKey,
        jsonEncode({
          'sizes': {'daily': 'full', 'newSongs': 'wide', 'personalFm': 'full'},
          'shapes': {'daily': 'gem', 'newSongs': 'cookie', 'personalFm': 'flower'},
          'rotations': {'daily': 90, 'newSongs': 135, 'personalFm': 270, 'discoveryCards': 90},
          'hidden': [],
        }));
    final migrated = await DiscoverSectionConfig.load();
    expect(migrated.rotationOf(DiscoverSection.daily), 0);
    expect(migrated.shapeOf(DiscoverSection.daily), DiscoverCardShape.rounded);
    expect(migrated.rotationOf(DiscoverSection.newSongs), 180);
    expect(migrated.rotationOf(DiscoverSection.personalFm), 270);
    expect(migrated.rotationOf(DiscoverSection.discoveryCards), 0);
    // 类型错误的旋转值回退 0。
    await prefs.setString(
        DiscoverSectionConfig.preferenceKey,
        jsonEncode({'sizes': {}, 'shapes': {}, 'rotations': {'daily': 'x'}, 'hidden': []}));
    expect((await DiscoverSectionConfig.load()).rotationOf(DiscoverSection.daily), 0);
  });

  test('moveTo 直接目标下标语义并保留档位与卡片 UI', () {
    final config = const DiscoverSectionConfig(hidden: {})
        .withSize(DiscoverSection.daily, DiscoverSectionSize.large)
        .withSectionCardUi(DiscoverSection.daily, true);
    final moved = config.moveTo(1, 3);
    expect(moved.order[3], DiscoverSection.daily);
    expect(moved.order[1], DiscoverSection.newSongs);
    expect(moved.sizeOf(DiscoverSection.daily), DiscoverSectionSize.large);
    expect(moved.cardUiFor(DiscoverSection.daily), isTrue);
    expect(moved.moveTo(-1, 0), same(moved));
    expect(moved.moveTo(0, 0), same(moved));
  });

  testWidgets('管理面板沿用 M3E 排序与开关，立即保存；重置恢复截图默认开关', (tester) async {
    var config = const DiscoverSectionConfig(hidden: {});
    // 面板行高增加（每模块多一行卡片 UI 开关），用高视口确保全部行可见可点。
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DiscoverSectionManager(
      config: config,
      onChanged: (next) async { config = next; await next.save(); },
    ))));
    await tester.pumpAndSettle();
    expect(find.byType(M3EReorderableDismissibleList), findsOneWidget);
    final albumRow = find.byKey(const ValueKey('discover-manager-newAlbums'));
    await tester.tap(find.descendant(of: albumRow, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    // 已保存的配置只记录用户主动开关的项；概念两区块的默认隐藏只在无存档时生效。
    expect((await DiscoverSectionConfig.load()).hidden, {DiscoverSection.newAlbums});
    final list = tester.widget<M3EReorderableDismissibleList>(find.byType(M3EReorderableDismissibleList));
    list.onReorder(3, 1);
    await tester.pumpAndSettle();
    expect((await DiscoverSectionConfig.load()).order[1], DiscoverSection.newAlbums);
    expect(config.hidden, {DiscoverSection.newAlbums});
    final cardUiRow = find.byKey(const ValueKey('discover-manager-card-ui-daily'));
    expect(cardUiRow, findsOneWidget);
    await tester.tap(find.descendant(of: cardUiRow, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    // 只改每日推荐，其它模块保持关闭。
    expect((await DiscoverSectionConfig.load()).cardUiFor(DiscoverSection.daily), isTrue);
    expect((await DiscoverSectionConfig.load()).cardUiFor(DiscoverSection.newSongs), isFalse);
    expect((await DiscoverSectionConfig.load()).cardUi, isTrue);
    expect(config.cardUiFor(DiscoverSection.daily), isTrue);
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    const defaultVisible = _defaultVisibleSections;
    expect(config.visible, defaultVisible);
    expect(config.cardUi, isFalse);
    expect((await DiscoverSectionConfig.load()).visible, defaultVisible);
    expect((await DiscoverSectionConfig.load()).cardUi, isFalse);
    expect(tester.takeException(), isNull);
  });

  test('概念发现卡片槽位可视化：默认整行圆角、组开关统一控制、单卡独立隐藏', () async {
    const defaults = DiscoverSectionConfig(hidden: {});
    // 槽位默认整行圆角，可访问全部档位。
    for (final slot in kConceptCardSections) {
      expect(slot.defaultSize, DiscoverSectionSize.full);
      expect(defaults.sizeOf(slot), DiscoverSectionSize.full);
      expect(defaults.shapeOf(slot), DiscoverCardShape.rounded);
      expect(slot.allowedSizes, DiscoverSectionSize.values.toSet());
      expect(isConceptCardSection(slot), isTrue);
    }
    expect(isConceptCardSection(DiscoverSection.discoveryCards), isFalse);
    expect(conceptCardIndex(DiscoverSection.conceptCard3), 2);
    // 槽位与其他模块同权：独立设 cardUi（轮播形态）。
    expect(DiscoverSection.conceptCard1.supportsCardUi, isTrue);
    expect(defaults.cardUiForSlot(DiscoverSection.conceptCard1), isFalse);
    const slotOn = DiscoverSectionConfig(
      hidden: {},
      cardUiSections: {DiscoverSection.conceptCard1},
    );
    expect(slotOn.cardUiForSlot(DiscoverSection.conceptCard1), isTrue);
    expect(slotOn.cardUiForSlot(DiscoverSection.conceptCard2), isFalse);
    // 单独开关只影响该槽位。
    final onlyFirst = slotOn.withSectionCardUi(DiscoverSection.conceptCard2, true);
    expect(onlyFirst.cardUiForSlot(DiscoverSection.conceptCard1), isTrue);
    expect(onlyFirst.cardUiForSlot(DiscoverSection.conceptCard2), isTrue);
    expect(onlyFirst.cardUiFor(DiscoverSection.daily), isFalse);

    // 旧配置整组开关（discoveryCards 组键）迁移为「全部槽位开启」。
    await DiscoverSectionConfig(
      hidden: {},
      cardUiSections: {DiscoverSection.discoveryCards},
    ).save();
    final migrated = await DiscoverSectionConfig.load();
    expect(migrated.cardUiSections, containsAll(kConceptCardSections));
    expect(migrated.cardUiSections.length, kConceptCardSections.length);
    expect(migrated.cardUiForSlot(DiscoverSection.conceptCard1), isTrue);

    // 组关闭时所有槽位不显示；组打开但无数据时按 availableCardCount 裁剪。
    // 默认组已开启，组关闭态从默认配置显式关掉构造。
    final groupOff = DiscoverSectionConfig.platformDefaults()
        .toggle(DiscoverSection.discoveryCards);
    expect(groupOff.conceptCardsGroupVisible, isFalse);
    for (final slot in kConceptCardSections) {
      expect(groupOff.visible.contains(slot), isFalse);
    }
    final groupOn = DiscoverSectionConfig(
      order: DiscoverSectionConfig.platformDefaults().order,
      hidden: const {},
    );
    expect(groupOn.conceptCardsGroupVisible, isTrue);
    final twoCards = groupOn.withAvailableCardCount(2);
    expect(twoCards.visible.contains(DiscoverSection.conceptCard1), isTrue);
    expect(twoCards.visible.contains(DiscoverSection.conceptCard2), isTrue);
    expect(twoCards.visible.contains(DiscoverSection.conceptCard3), isFalse);

    // 加载中（-1=不裁剪）：所有槽位保留在布局里，骨架才有位置渲染；
    // 数据到达后为 0 才按实际卡片数裁掉全部槽位。
    final loading = groupOn.withAvailableCardCount(-1);
    for (final slot in kConceptCardSections) {
      expect(loading.visible.contains(slot), isTrue);
    }
    final empty = groupOn.withAvailableCardCount(0);
    for (final slot in kConceptCardSections) {
      expect(empty.visible.contains(slot), isFalse);
    }

    // 单独隐藏第三张（不影响其它槽位与其它模块）。
    final hiddenThird = groupOn.toggleConceptCardSlot(DiscoverSection.conceptCard3);
    expect(hiddenThird.hiddenCardSlots, {DiscoverSection.conceptCard3});
    expect(hiddenThird.visible.contains(DiscoverSection.conceptCard3), isFalse);
    expect(hiddenThird.visible.contains(DiscoverSection.conceptCard2), isTrue);
    expect(hiddenThird.hiddenCardSlots.contains(DiscoverSection.daily), isFalse);
    // 单独打开时同时把组开关打开。
    final reopened = hiddenThird
        .toggle(DiscoverSection.discoveryCards) // 关组
        .toggleConceptCardSlot(DiscoverSection.conceptCard3); // 开某卡
    expect(reopened.conceptCardsGroupVisible, isTrue);
    expect(reopened.hiddenCardSlots.contains(DiscoverSection.conceptCard3), isFalse);

    // 每张卡的档位/外形/旋转独立，整行回落圆角规则同样生效。
    var custom = groupOn
        .withSize(DiscoverSection.conceptCard1, DiscoverSectionSize.wide)
        .withShape(DiscoverSection.conceptCard1, DiscoverCardShape.gem)
        .withRotation(DiscoverSection.conceptCard1, 90);
    expect(custom.sizeOf(DiscoverSection.conceptCard1), DiscoverSectionSize.wide);
    expect(custom.shapeOf(DiscoverSection.conceptCard1), DiscoverCardShape.gem);
    expect(custom.rotationOf(DiscoverSection.conceptCard1), 90);
    expect(custom.sizeOf(DiscoverSection.conceptCard2), DiscoverSectionSize.full);
    expect(custom.shapeOf(DiscoverSection.conceptCard2), DiscoverCardShape.rounded);
    // 切整行自动回落圆角且旋转归零。
    custom = custom.withSize(DiscoverSection.conceptCard1, DiscoverSectionSize.full);
    expect(custom.shapeOf(DiscoverSection.conceptCard1), DiscoverCardShape.rounded);
    expect(custom.rotationOf(DiscoverSection.conceptCard1), 0);

    // v2 往返：槽位设置持久化；单独隐藏的槽位也保留。
    await hiddenThird.save();
    final loaded = await DiscoverSectionConfig.load();
    expect(loaded.hiddenCardSlots, {DiscoverSection.conceptCard3});
    expect(loaded.conceptCardsGroupVisible, isTrue);
    // 旧配置（v<5）无 hiddenCardSlots 字段 → 并入新默认隐藏卡片 5~8。
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        DiscoverSectionConfig.preferenceKey,
        jsonEncode({'order': [], 'hidden': [], 'sizes': {}, 'shapes': {}, 'rotations': {}}));
    final legacy = await DiscoverSectionConfig.load();
    expect(legacy.hiddenCardSlots, kDefaultHiddenConceptCardSlots);
    expect(legacy.visible.contains(DiscoverSection.conceptCard5), isFalse);
    expect(legacy.visible.contains(DiscoverSection.conceptCard8), isFalse);
    expect(legacy.visible.contains(DiscoverSection.conceptCard4), isTrue);
    expect(legacy.hiddenComponents, containsAll(kDefaultHiddenConceptCardSlots));
  });
}
