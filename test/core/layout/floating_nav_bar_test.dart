import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/layout/floating_nav_bar.dart';
import 'package:material_ui/material_ui.dart';

const _labels = ['发现', '收藏', '启动台', '音乐库', '我的', '搜索', '封面流'];

void main() {
  Future<void> pump(
    WidgetTester tester, {
    required NavigationDestinationLabelBehavior behavior,
    double width = 360,
    int count = 5,
    int selected = 1,
    ValueChanged<int>? onSelected,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        navigationBarTheme: NavigationBarThemeData(labelBehavior: behavior),
      ),
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          child: FloatingNavBar(
            destinations: [
              for (final label in _labels.take(count))
                NavigationDestination(
                  icon: const Icon(Icons.circle),
                  label: label,
                ),
            ],
            selectedIndex: selected,
            onSelected: onSelected ?? (_) {},
          ),
        ),
      ),
    ),
  );

  Rect container(WidgetTester tester) => tester.getRect(
    find
        .descendant(
          of: find.byType(FloatingNavBar),
          matching: find.byType(Material),
        )
        .first,
  );

  testWidgets('不顯示文字：容器依內容收緊、置中', (tester) async {
    await pump(tester, behavior: NavigationDestinationLabelBehavior.alwaysHide);
    final rect = container(tester);
    // 8 + 4×48 + 56 + 4×4 + 8；高 8 + 40 + 8。
    expect(rect.size, const Size(280, 56));
    expect(rect.center.dx, 180);
    expect(find.text('收藏'), findsNothing);
    // 選中項的圖示在膠囊正中央：8 + 48 + 4 + 56/2。
    expect(
      tester.getCenter(find.byIcon(Icons.circle).at(1)).dx,
      closeTo(rect.left + 88, 0.5),
    );
  });

  testWidgets('只顯示目前頁：文字在圖示旁邊，切換後換到新的一頁', (tester) async {
    const behavior = NavigationDestinationLabelBehavior.onlyShowSelected;
    await pump(tester, behavior: behavior);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('发现'), findsNothing);
    expect(
      tester.getCenter(find.text('收藏')).dy,
      closeTo(tester.getCenter(find.byIcon(Icons.circle).at(1)).dy, 1),
    );
    await pump(tester, behavior: behavior, selected: 3);
    await tester.pumpAndSettle();
    expect(find.text('收藏'), findsNothing);
    expect(find.text('音乐库'), findsOneWidget);
  });

  for (final behavior in NavigationDestinationLabelBehavior.values) {
    testWidgets('各種寬度與項目數都放得下，且每項都點得到 $behavior', (tester) async {
      for (final width in [320.0, 360.0, 412.0, 600.0]) {
        for (int count = 2; count <= 7; count++) {
          final tapped = <int>[];
          await pump(
            tester,
            behavior: behavior,
            width: width,
            count: count,
            onSelected: tapped.add,
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$width × $count');
          expect(container(tester).left, greaterThanOrEqualTo(15.99));
          for (int i = 0; i < count; i++) {
            await tester.tapAt(
              tester.getCenter(find.byIcon(Icons.circle).at(i)),
            );
          }
          expect(tapped, List.generate(count, (i) => i));
        }
      }
    });
  }

  testWidgets('全部顯示文字：放不下的名稱縮小而不截斷，圖示仍在同一條線上', (tester) async {
    await pump(
      tester,
      behavior: NavigationDestinationLabelBehavior.alwaysShow,
      width: 320,
      count: 7,
    );
    final icons = find.byIcon(Icons.circle);
    for (int i = 0; i < 7; i++) {
      expect(
        tester.getCenter(icons.at(i)).dy,
        closeTo(tester.getCenter(icons.first).dy, 0.01),
      );
      final pill = tester.getRect(find.byType(InkWell).at(i));
      final label = tester.getRect(find.text(_labels[i]));
      expect(label.width, lessThanOrEqualTo(pill.width * 0.82 + 0.01));
    }
  });

  testWidgets('全部顯示文字：膠囊整塊包住圖示和下方的文字', (tester) async {
    await pump(tester, behavior: NavigationDestinationLabelBehavior.alwaysShow);
    final pill = tester.getRect(find.byType(InkWell).at(1));
    final icon = tester.getRect(find.byIcon(Icons.circle).at(1));
    final label = tester.getRect(find.text('收藏'));
    expect(label.top, greaterThanOrEqualTo(icon.bottom));
    for (final content in [icon, label]) {
      expect(pill.expandToInclude(content), pill);
    }
  });

  for (final behavior in NavigationDestinationLabelBehavior.values) {
    testWidgets('頭尾兩項的膠囊與容器四周等距（圓角同心）$behavior', (tester) async {
      for (final selected in [0, 4]) {
        await pump(tester, behavior: behavior, selected: selected);
        await tester.pumpAndSettle();
        final bar = container(tester);
        // 波紋與膠囊同形。
        final pill = tester.getRect(find.byType(InkWell).at(selected));
        final side = selected == 0
            ? pill.left - bar.left
            : bar.right - pill.right;
        expect(side, closeTo(pill.top - bar.top, 0.01));
        expect(side, closeTo(bar.bottom - pill.bottom, 0.01));
        final vertical =
            behavior == NavigationDestinationLabelBehavior.alwaysShow;
        expect(side, closeTo(vertical ? 4 : 8, 0.01));
        expect(pill.height, vertical ? 56 : 40);
      }
    });
  }

  testWidgets('切換頁面時容器寬度連續，不會先跳一下', (tester) async {
    const behavior = NavigationDestinationLabelBehavior.onlyShowSelected;
    await pump(tester, behavior: behavior, selected: 0);
    await tester.pumpAndSettle();
    final before = container(tester).width;
    // 「发现」→「启动台」，兩者文字寬度不同。
    await pump(tester, behavior: behavior, selected: 2);
    expect(container(tester).width, closeTo(before, 0.01));
    await tester.pumpAndSettle();
    expect(container(tester).width, greaterThan(before + 4));
  });

  testWidgets('讀屏能讀到名稱與選中狀態', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, behavior: NavigationDestinationLabelBehavior.alwaysHide);
    expect(
      tester.getSemantics(find.bySemanticsLabel('收藏')),
      isSemantics(label: '收藏', isButton: true, isSelected: true, hasTapAction: true),
    );
    handle.dispose();
  });
}
