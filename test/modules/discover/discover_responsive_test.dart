import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/modules/discover/discover_sections.dart';

Widget layout({
  TargetPlatform platform = TargetPlatform.android,
  DiscoverSectionConfig config = const DiscoverSectionConfig(hidden: {}),
}) =>
    MaterialApp(
      theme: ThemeData(platform: platform),
      home: Scaffold(
        body: CustomScrollView(slivers: [
          DiscoverSectionsSliver(
            config: config,
            onEdit: () {},
            sectionBuilder: (section) => SizedBox(
              key: ValueKey(section.name),
              height: section == DiscoverSection.personalFm ? 100 : 80,
              child: Text(section.label),
            ),
          ),
        ]),
      ),
    );

// 网格左右页边距各 32（见 DiscoverGridMetrics.gridHorizontalPadding），
// 4 列间距 12×3=36；格宽 = (宽 - 32*2 - 12*3) / 4。
double _cellFor(double width) => (width - 64 - 36) / 4;

void main() {
  for (final width in [680.0, 719.0, 720.0, 855.0, 1200.0]) {
    testWidgets('面板实际宽度 $width：wide 档占两列，与宽度断点无关', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 900);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: SizedBox.expand(
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: layout()),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final cell = _cellFor(width);
      final daily = tester.getRect(find.byKey(const ValueKey('daily')));
      final songs = tester.getRect(find.byKey(const ValueKey('newSongs')));
      final albums = tester.getRect(find.byKey(const ValueKey('newAlbums')));
      // 同一行两块 wide（2×1），各占两列宽。
      expect(daily.width, closeTo(cell * 2 + 12, 0.01));
      expect(songs.width, closeTo(cell * 2 + 12, 0.01));
      expect(songs.top, daily.top);
      expect(albums.top, greaterThan(daily.bottom));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('手机横屏按同一份逻辑布局等比换算（不再有 600dp 断点）', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(680, 390);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(layout());
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('newSongs'))).width,
        closeTo(_cellFor(680) * 2 + 12, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows 矮窗口与手机宽度结果一致', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(680, 390);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(layout(platform: TargetPlatform.windows));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('newSongs'))).width,
        closeTo(_cellFor(680) * 2 + 12, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('紧凑档 1×1 占一列，large 2×2 占两列两行', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 900);
    addTearDown(tester.view.reset);
    final config = const DiscoverSectionConfig(hidden: {})
        .withSize(DiscoverSection.daily, DiscoverSectionSize.compact)
        .withSize(DiscoverSection.newSongs, DiscoverSectionSize.large);
    await tester.pumpWidget(layout(config: config));
    await tester.pumpAndSettle();
    final cell = _cellFor(420);
    final daily = tester.getSize(find.byKey(const ValueKey('daily')));
    final songs = tester.getSize(find.byKey(const ValueKey('newSongs')));
    expect(daily.width, closeTo(cell, 0.01));
    expect(daily.height, closeTo(cell, 0.01));
    expect(songs.width, closeTo(cell * 2 + 12, 0.01));
    expect(songs.height, closeTo(cell * 2 + 12, 0.01));
    expect(tester.takeException(), isNull);
  });
}
