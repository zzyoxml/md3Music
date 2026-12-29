// 发现页运行态卡片（DiscoverMiniCard）在异形轮廓下的内容避让回归：
// 标题、副标题、播放按钮都必须落在形状路径内，1×1 放不下时降级为只显示标题。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import 'package:md3music/modules/discover/discover_card_shape.dart';
import 'package:md3music/modules/discover/discover_sections.dart';
import 'package:md3music/modules/discover/discover_tile.dart';

Future<void> _pumpCard(
  WidgetTester tester, {
  required DiscoverCardShape shape,
  required DiscoverSectionSize size,
  required Size box,
  String title = '每日推荐',
  String? subtitle = '日推一',
  bool withPlay = true,
  bool empty = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(600, 600);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Center(
        child: DiscoverSlotShape(
          shape: shape,
          child: SizedBox(
            width: box.width,
            height: box.height,
            child: DiscoverMiniCard(
              title: title,
              subtitle: subtitle,
              size: size,
              emptyText: empty ? '暂无内容' : null,
              icon: Icons.today_outlined,
              onTap: () {},
              onPlay: withPlay && !empty ? () {} : null,
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.pump();
}

void _expectInsideShape(
  WidgetTester tester,
  DiscoverCardShape shape, {
  required Finder finder,
  required Rect cardRect,
  required String what,
}) {
  expect(finder, findsOneWidget, reason: '$what 未渲染');
  final path = discoverCardShapePath(shape, cardRect.size)!;
  final rect = tester.getRect(finder);
  // 以卡片本地坐标取文本/按钮矩形，四角略内缩 0.5px 避免恰好压在曲线边界上。
  final local = rect.shift(-cardRect.topLeft).deflate(0.5);
  for (final corner in [
    local.topLeft,
    local.topRight,
    local.bottomLeft,
    local.bottomRight,
  ]) {
    expect(
      path.contains(corner),
      isTrue,
      reason: '$what 的角 $corner 落在 ${shape.name}（${cardRect.size}）轮廓之外',
    );
  }
}

void main() {
  const sizes = <DiscoverSectionSize, Size>{
    // 420 宽手机：4 列格宽 90、2×1 为 192×90、2×2 为 192×192，
    // 但 <240 宽时 2×1/2×2 回退到 compact 布局，所以宽档单独用 ≥240 的尺寸验证。
    DiscoverSectionSize.compact: Size(96, 96),
    DiscoverSectionSize.wide: Size(280, 132),
    DiscoverSectionSize.large: Size(280, 280),
  };

  for (final shape in DiscoverCardShape.values) {
    if (shape == DiscoverCardShape.rounded) continue;
    testWidgets('${shape.name}：标题与播放按钮在轮廓安全区内（compact/wide/large）',
        (tester) async {
      for (final entry in sizes.entries) {
        await _pumpCard(
          tester,
          shape: shape,
          size: entry.key,
          box: entry.value,
          // 1×1 安全区放不下「标题 + 播放钮」时按设计只留标题。
          withPlay: entry.key != DiscoverSectionSize.compact,
        );
        final card = tester.getRect(find.byType(DiscoverMiniCard));
        expect(card.size, entry.value);
        _expectInsideShape(tester, shape,
            finder: find.text('每日推荐'), cardRect: card, what: '${entry.key.name} 标题');
        if (entry.key == DiscoverSectionSize.compact) {
          expect(find.bySemanticsLabel(RegExp('播放')), findsNothing,
              reason: '${shape.name} 1×1 放不下播放按钮时不应渲染它');
        } else {
          _expectInsideShape(
            tester,
            shape,
            finder: find.bySemanticsLabel(RegExp('^播放每日推荐')).first,
            cardRect: card,
            what: '${entry.key.name} 播放按钮',
          );
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('圆角宽/竖/大卡：统一封面满铺 + 底部标题与播放钮（与安卓同款覆盖样式）', (tester) async {
    for (final entry in const {
      DiscoverSectionSize.wide: Size(700, 343),
      DiscoverSectionSize.tall: Size(344, 700),
      DiscoverSectionSize.large: Size(688, 688),
    }.entries) {
      await _pumpCard(
        tester,
        shape: DiscoverCardShape.rounded,
        size: entry.key,
        box: entry.value,
      );
      final card = tester.getRect(find.byType(DiscoverMiniCard));
      final title = tester.getRect(find.text('每日推荐'));
      final play = tester.getRect(find.bySemanticsLabel(RegExp('^播放每日推荐')).first);
      expect(card.contains(title.topLeft), isTrue);
      expect(card.contains(title.bottomRight), isTrue);
      expect(card.contains(play.topLeft), isTrue);
      expect(card.contains(play.bottomRight), isTrue);
      expect(title.top, greaterThan(card.top + card.height * 0.6),
          reason: '${entry.key.name} 标题应在卡片底部覆盖显示');
      expect(play.center.dx, greaterThan(card.center.dx),
          reason: '${entry.key.name} 播放钮应在右下角');
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('异形 1×1：放不下两样时只居中显示标题，不渲染内联播放钮', (tester) async {
    await _pumpCard(
      tester,
      shape: DiscoverCardShape.flower,
      size: DiscoverSectionSize.compact,
      box: const Size(96, 96),
    );
    expect(find.text('每日推荐'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^播放每日推荐')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('异形空态：提示文字在轮廓内且不溢出', (tester) async {
    for (final shape in [DiscoverCardShape.flower, DiscoverCardShape.bun]) {
      await _pumpCard(
        tester,
        shape: shape,
        size: DiscoverSectionSize.compact,
        box: const Size(96, 96),
        empty: true,
      );
      await tester.pump();
      expect(find.text('暂无内容'), findsOneWidget);
      final card = tester.getRect(find.byType(DiscoverMiniCard));
      _expectInsideShape(tester, shape,
          finder: find.text('暂无内容'), cardRect: card, what: '空态文字');
      expect(tester.takeException(), isNull, reason: '${shape.name} 空态不应溢出');
    }
  });

  testWidgets('编辑态覆盖层：每个外形、每个档位下都与真实卡片共用同一副裁剪，角落控件落在槽位内',
      (tester) async {
    // 改版前这里测的是替身编辑块（DiscoverEditTile）的文字避让；现在编辑态
    // 直接在真实内容上叠覆盖层，映射为：覆盖层铺满槽位且不另起裁剪、内容点不中、
    // ⋯ 与圆角把手都在槽位矩形内。
    for (final shape in DiscoverCardShape.values) {
      for (final size in const [
        DiscoverSectionSize.compact,
        DiscoverSectionSize.wide,
        DiscoverSectionSize.tall,
        DiscoverSectionSize.large,
      ]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(420, 1600);
        addTearDown(tester.view.reset);
        var config = DiscoverSectionConfig(
          hidden: DiscoverSection.values
              .where((s) => s != DiscoverSection.newSongs)
              .toSet(),
        );
        config = config
            .withSize(DiscoverSection.newSongs, size)
            .withShape(DiscoverSection.newSongs, shape);
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                DiscoverSectionsSliver(
                  config: config,
                  editing: true,
                  onEdit: () {},
                  onConfigChanged: (_) {},
                  sectionBuilder: (_) =>
                      const SizedBox.expand(key: Key('real-content')),
                ),
              ],
            ),
          ),
        ));
        await tester.pumpAndSettle();

        final slot = find.byKey(const ValueKey('discover-slot-newSongs'));
        final rect = tester.getRect(slot);
        final veil = find.byKey(const ValueKey('discover-veil-newSongs'));
        expect(veil, findsOneWidget, reason: '${shape.name} ${size.name} 覆盖层');
        expect(tester.getRect(veil), rect,
            reason: '${shape.name} ${size.name} 覆盖层应铺满槽位');
        // 外形裁剪只有卡片壳这一处：覆盖层在壳内，不另起一副 ClipPath。
        final clips = find.descendant(of: slot, matching: find.byType(ClipPath));
        expect(clips, shape == DiscoverCardShape.rounded ? findsNothing : findsOneWidget,
            reason: '${shape.name} ${size.name} 裁剪数量');
        // 真实内容被屏蔽交互。
        expect(find.byKey(const Key('real-content')).hitTestable(), findsNothing,
            reason: '${shape.name} ${size.name} 编辑态内容不应可点');
        // 角落控件叠在覆盖层之上，且落在槽位矩形内。
        final more =
            tester.getRect(find.byKey(const ValueKey('discover-more-newSongs')));
        final handle = tester
            .getRect(find.byKey(const ValueKey('discover-resize-handle-newSongs')));
        // Rect.contains 的右/下边界是开区间：角落控件恰好贴边，判定时外扩半像素。
        final bounds = rect.inflate(0.5);
        expect(bounds.contains(more.topLeft) && bounds.contains(more.bottomRight), isTrue,
            reason: '${shape.name} ${size.name} ⋯ 越出槽位：slot=$rect ⋯=$more');
        expect(bounds.contains(handle.topLeft) && bounds.contains(handle.bottomRight), isTrue,
            reason: '${shape.name} ${size.name} 把手越出槽位：slot=$rect 把手=$handle');
        expect(tester.takeException(), isNull,
            reason: '${shape.name} ${size.name} 编辑态不应溢出');
      }
    }
  });

  testWidgets('rounded 保持原有贴角布局：标题在左下、播放钮在右下', (tester) async {
    await _pumpCard(
      tester,
      shape: DiscoverCardShape.rounded,
      size: DiscoverSectionSize.compact,
      box: const Size(96, 96),
    );
    final card = tester.getRect(find.byType(DiscoverMiniCard));
    final title = tester.getRect(find.text('每日推荐'));
    final play = tester.getRect(find.bySemanticsLabel(RegExp('^播放每日推荐')).first);
    expect(title.left - card.left, closeTo(10, 0.6));
    expect(card.bottom - play.bottom, closeTo(6, 0.6));
  });

  testWidgets('配色角色：tone 落到壳底色与空态前景（成对 on* 角色）', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 600);
    addTearDown(tester.view.reset);
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorScheme: scheme),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 160,
              height: 100,
              child: DiscoverCardShell(
                shape: DiscoverCardShape.rounded,
                radius: 24,
                tone: DiscoverCardTone.tertiary,
                child: DiscoverMiniCard(
                  title: '概念卡片',
                  size: DiscoverSectionSize.wide,
                  emptyText: '暂无内容',
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // 壳底色走 tertiaryContainer（rounded 静止态是 BoxDecoration）。
    final decorated = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byType(DiscoverCardShell),
        matching: find.byType(DecoratedBox),
      ).first,
    );
    expect((decorated.decoration as BoxDecoration).color, scheme.tertiaryContainer);
    // 空态提示文字 / 图标走成对 onTertiaryContainer。
    final emptyText = tester.widget<Text>(find.text('暂无内容'));
    expect(emptyText.style?.color, scheme.onTertiaryContainer);
    final icon = tester.widget<Icon>(find.byIcon(Icons.music_note_outlined));
    expect(icon.color, scheme.onTertiaryContainer);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DiscoverCardShell 外形切换：形变帧走 Morph 裁剪，结束后落回精确 SVG 外壳', (tester) async {
    Widget buildShell(DiscoverCardShape shape, {bool reduceMotion = false}) {
      return MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 160,
                height: 100,
                child: DiscoverCardShell(
                  shape: shape,
                  radius: 24,
                  child: const ColoredBox(color: Colors.blue),
                ),
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildShell(DiscoverCardShape.arch));
    await tester.pumpAndSettle();
    expect(find.byType(ClipPath), findsOneWidget);
    expect(
      tester.widget<ClipPath>(find.byType(ClipPath)).clipper,
      isA<DiscoverShapeClipper>(),
      reason: '静止态应使用精确 SVG 外形路径',
    );

    // 切到 flower：形变中途是 Morph 裁剪器（不是静止态的 DiscoverShapeClipper）。
    await tester.pumpWidget(buildShell(DiscoverCardShape.flower));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(ClipPath), findsOneWidget);
    expect(
      tester.widget<ClipPath>(find.byType(ClipPath)).clipper,
      isNot(isA<DiscoverShapeClipper>()),
      reason: '形变帧应走 Morph 裁剪',
    );

    // 形变结束：回到精确 SVG 外壳（只有一个 ClipPath，无异常）。
    await tester.pumpAndSettle();
    expect(find.byType(ClipPath), findsOneWidget);
    expect(
      tester.widget<ClipPath>(find.byType(ClipPath)).clipper,
      isA<DiscoverShapeClipper>(),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('DiscoverCardShell 形变：减弱动效直接落终态（rounded 无 ClipPath）', (tester) async {
    Widget buildShell(DiscoverCardShape shape) {
      return MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 160,
                height: 100,
                child: DiscoverCardShell(
                  shape: shape,
                  radius: 24,
                  child: const ColoredBox(color: Colors.blue),
                ),
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildShell(DiscoverCardShape.arch));
    await tester.pump();
    expect(find.byType(ClipPath), findsOneWidget);
    // 切到圆角：减弱动效下不播形变，单帧即落静止圆角（ClipRRect，无 ClipPath）。
    await tester.pumpWidget(buildShell(DiscoverCardShape.rounded));
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(ClipPath), findsNothing);
    expect(find.byType(ClipRRect), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
