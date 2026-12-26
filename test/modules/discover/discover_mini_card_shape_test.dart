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

  testWidgets('编辑块：每个异形下标题与副标题都落在轮廓内（不被裁）', (tester) async {
    for (final shape in DiscoverCardShape.values) {
      if (shape == DiscoverCardShape.rounded) continue;
      for (final entry in const {
        DiscoverSectionSize.compact: Size(96, 96),
        DiscoverSectionSize.wide: Size(280, 132),
        DiscoverSectionSize.tall: Size(132, 280),
        DiscoverSectionSize.large: Size(280, 280),
      }.entries) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(600, 600);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: entry.value.width,
                height: entry.value.height,
                child: DiscoverEditTile(
                  section: DiscoverSection.newSongs,
                  size: entry.key,
                  shape: shape,
                  onMore: () {},
                ),
              ),
            ),
          ),
        ));
        await tester.pump();
        final card = tester.getRect(find.byType(DiscoverEditTile));
        _expectInsideShape(tester, shape,
            finder: find.text('新歌速递'), cardRect: card, what: '${entry.key.name} 编辑块标题');
        if (entry.key != DiscoverSectionSize.compact) {
          // 副标题在安全区高度足够时才显示；显示了就必须落在轮廓内。
          final sub = find.text(entry.key.label);
          if (sub.evaluate().isNotEmpty) {
            _expectInsideShape(tester, shape,
                finder: sub, cardRect: card, what: '${entry.key.name} 编辑块档位副标题');
          }
          expect(find.byKey(const ValueKey('discover-more-newSongs')), findsOneWidget);
          expect(find.byKey(const ValueKey('discover-resize-handle-newSongs')), findsOneWidget);
        } else {
          // 1×1 没有右上管理 ⋯（整块点按打开管理），但右下角调整长宽比的把手保留。
          expect(find.byKey(const ValueKey('discover-more-newSongs')), findsNothing);
          expect(find.byKey(const ValueKey('discover-resize-handle-newSongs')), findsOneWidget);
        }
        expect(tester.takeException(), isNull,
            reason: '${shape.name} ${entry.key.name} 编辑块不应溢出');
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
}
