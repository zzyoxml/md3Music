import 'package:dpad/dpad.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:md3music/core/build_flags.dart';
import 'package:md3music/data/models/album.dart';
import 'package:md3music/widgets/album_card.dart';
import 'package:md3music/widgets/tv_discover_shelf.dart';

Album _album(int i) => Album(
  id: 'album-$i',
  name: '专辑 $i',
  artist: '歌手 $i',
  artworkUri: null,
  songCount: 10,
);

List<TvDiscoverShelfItem> _items(int count) => [
  for (var i = 0; i < count; i++)
    TvDiscoverShelfItem(
      album: _album(i),
      onTap: () {},
    ),
];

Widget _host({
  required List<TvDiscoverShelfItem> items,
  VoidCallback? onViewAll,
}) {
  return MaterialApp(
    builder: Dpad.wrap(theme: const DpadThemeData()),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 960,
          child: TvDiscoverShelf(
            regionKey: 'tv/test-discover-shelf',
            items: items,
            onViewAll: onViewAll,
          ),
        ),
      ),
    ),
  );
}

void _useWideViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(960, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('每行最多 9 张内容卡 + 第 10 张查看全部卡', (tester) async {
    _useWideViewport(tester);
    await tester.pumpWidget(_host(items: _items(12), onViewAll: () {}));
    await tester.pumpAndSettle();

    expect(find.byType(AlbumCard), findsNWidgets(9));
    expect(find.text('查看全部'), findsOneWidget);
    expect(find.text('专辑 9'), findsNothing, reason: '第 10 张内容卡不得进入货架');
  });

  testWidgets('960 宽下卡片约 4.5 张/屏（卡宽约 195.6dp）', (tester) async {
    _useWideViewport(tester);
    await tester.pumpWidget(_host(items: _items(3), onViewAll: () {}));
    await tester.pumpAndSettle();

    final cardSize = tester.getSize(find.byType(AlbumCard).first);
    // (960 - 左右 16*2 - 4 个间距 12) / 4.5 = 195.56。
    expect(cardSize.width, closeTo(195.56, 0.1));
    expect(cardSize.height, closeTo(195.56 + 56, 0.1));
  });

  testWidgets('查看全部卡内部图标使用 M3E shapes 装饰底', (tester) async {
    _useWideViewport(tester);
    await tester.pumpWidget(_host(items: _items(3), onViewAll: () {}));
    await tester.pumpAndSettle();

    final plate = find.byKey(const ValueKey('tv-discover-view-all-shape'));
    expect(plate, findsOneWidget);
    expect(
      find.descendant(of: plate, matching: find.byType(M3EShape)),
      findsOneWidget,
    );
  });

  testWidgets('无详情页（onViewAll 为空）不生成查看全部卡', (tester) async {
    _useWideViewport(tester);
    await tester.pumpWidget(_host(items: _items(3)));
    await tester.pumpAndSettle();

    expect(find.byType(AlbumCard), findsNWidgets(3));
    expect(find.text('查看全部'), findsNothing);
  });

  testWidgets('TV：从带外右侧进入货架优先落首张卡片（entry）', (tester) async {
    _useWideViewport(tester);
    final header = FocusNode(debugLabel: 'header-right');
    addTearDown(header.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: Dpad.wrap(theme: const DpadThemeData(effects: [])),
        home: Scaffold(
          body: Column(
            children: [
              Align(
                alignment: Alignment.topRight,
                child: DpadFocusable(
                  focusNode: header,
                  onSelect: () {},
                  child: const SizedBox(width: 80, height: 40),
                ),
              ),
              SizedBox(
                width: 960,
                child: TvDiscoverShelf(
                  regionKey: 'tv/test-entry',
                  items: _items(9),
                  onViewAll: () {},
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    header.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();

    final primary = FocusManager.instance.primaryFocus;
    final card = primary?.context?.findAncestorWidgetOfExactType<AlbumCard>();
    expect(
      card?.album.id,
      'album-0',
      reason: '进入带内应优先命中 entry 标记的首张卡，而不是几何最近的第 4 张',
    );
  }, skip: !kTvBuild);

  testWidgets('TV：焦点可横向移到第 10 张并 OK 进入查看全部', (tester) async {
    _useWideViewport(tester);
    var opened = 0;
    await tester.pumpWidget(_host(items: _items(12), onViewAll: () => opened++));
    await tester.pumpAndSettle();

    final firstCard = tester.element(find.byType(AlbumCard).first);
    Focus.of(firstCard).requestFocus();
    await tester.pumpAndSettle();
    expect(Focus.of(firstCard).hasFocus, isTrue);

    // 9 张内容卡之后是第 10 张「查看全部」卡，逐次右移必须能越过屏幕宽度到达。
    for (var i = 0; i < 9; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(opened, 1, reason: '第 10 张查看全部卡走 DpadFocusable.onSelect 一次');
  }, skip: !kTvBuild);
}