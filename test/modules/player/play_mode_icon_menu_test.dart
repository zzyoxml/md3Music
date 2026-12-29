import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:md3music/modules/player/play_mode_picker_sheet.dart';
import 'package:md3music/providers/player_provider.dart';

void main() {
  const anchorKey = ValueKey('play-mode-anchor');

  Widget host({
    required PlayerPlayMode currentMode,
    required ValueChanged<PlayerPlayMode> onSelected,
    Color triggerIconColor = Colors.white,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 44),
            child: Builder(
              builder: (anchorContext) => IconButton(
                key: anchorKey,
                onPressed: () => showPlayModeIconMenu(
                  context: anchorContext,
                  anchorContext: anchorContext,
                  currentMode: currentMode,
                  triggerIconColor: triggerIconColor,
                  onSelected: onSelected,
                ),
                icon: Icon(Icons.repeat_outlined, color: triggerIconColor),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> openMenu(WidgetTester tester, Widget app) async {
    await tester.pumpWidget(app);
    await tester.tap(find.byKey(anchorKey));
    await tester.pumpAndSettle();
  }

  testWidgets('播放模式菜单使用五个图标并锚定在按钮正上方', (tester) async {
    await openMenu(
      tester,
      host(currentMode: PlayerPlayMode.off, onSelected: (_) {}),
    );

    final menuItems = find.byType(PopupMenuItem<PlayerPlayMode>);
    expect(menuItems, findsNWidgets(5));
    expect(
      find.descendant(of: menuItems, matching: find.byType(Text)),
      findsNothing,
    );

    for (final icon in [
      Icons.repeat_outlined,
      Icons.repeat,
      Icons.repeat_one,
      Icons.shuffle,
      Icons.favorite,
    ]) {
      expect(
        find.descendant(of: menuItems, matching: find.byIcon(icon)),
        findsOneWidget,
      );
    }

    final anchor = tester.getRect(find.byKey(anchorKey));
    final menu = tester.getRect(menuItems.first);
    final lastItem = tester.getRect(menuItems.last);
    expect(menu.left, greaterThanOrEqualTo(8));
    expect(menu.right, lessThanOrEqualTo(tester.view.physicalSize.width));
    expect(lastItem.bottom, lessThanOrEqualTo(anchor.top));

    final anchorCenter = anchor.center.dx;
    final menuCenter = (menu.left + menu.right) / 2;
    expect((menuCenter - anchorCenter).abs(), lessThanOrEqualTo(1));
  });

  testWidgets('点选图标只回调对应播放模式并关闭菜单', (tester) async {
    final picked = <PlayerPlayMode>[];
    await openMenu(
      tester,
      host(currentMode: PlayerPlayMode.off, onSelected: picked.add),
    );

    final shuffle = find.descendant(
      of: find.byType(PopupMenuItem<PlayerPlayMode>),
      matching: find.byIcon(Icons.shuffle),
    );
    await tester.tap(shuffle);
    await tester.pumpAndSettle();

    expect(picked, [PlayerPlayMode.shuffle]);
    expect(find.byType(PopupMenuItem<PlayerPlayMode>), findsNothing);
  });

  testWidgets('菜单保留背景和选中背景，下方四项复用触发图标的精确透明度', (tester) async {
    final triggerIconColor = Colors.white.withValues(alpha: 0.45);
    await openMenu(
      tester,
      host(
        currentMode: PlayerPlayMode.shuffle,
        triggerIconColor: triggerIconColor,
        onSelected: (_) {},
      ),
    );

    final menuItems = find.byType(PopupMenuItem<PlayerPlayMode>);
    final ancestors = find
        .ancestor(of: menuItems.first, matching: find.byType(Material))
        .evaluate()
        .map((element) => element.widget as Material);
    expect(
      ancestors.any(
        (material) => material.color!.a > 0 && material.elevation > 0,
      ),
      isTrue,
    );

    final trigger = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(anchorKey),
        matching: find.byIcon(Icons.repeat_outlined),
      ),
    );
    final triggerOpacity = trigger.color!.a;
    expect(triggerOpacity, 0.45);

    final effectiveOpacities = <double>[];
    for (var index = 0; index < 5; index++) {
      final item = menuItems.at(index);
      final container = tester.widget<Container>(
        find.descendant(of: item, matching: find.byType(Container)),
      );
      final decoration = container.decoration as BoxDecoration?;
      final isSelected = index == 3;
      if (isSelected) {
        expect(decoration?.color?.a, closeTo(0.16, 0.001));
        expect(decoration?.borderRadius, BorderRadius.circular(12));
      } else {
        expect(decoration, isNull);
      }

      final icon = tester.widget<Icon>(
        find.descendant(of: item, matching: find.byType(Icon)),
      );
      final opacity = tester.widget<Opacity>(
        find.descendant(of: item, matching: find.byType(Opacity)),
      );
      expect(icon.color!.a, 1);
      effectiveOpacities.add(icon.color!.a * opacity.opacity);
    }

    expect(effectiveOpacities.first, 1);
    for (final opacity in effectiveOpacities.skip(1)) {
      expect(opacity, triggerOpacity);
    }

    // showMenu 的 initialValue 会给整条 PopupMenuItem 外面再套一层矩形
    // ColoredBox，圆角透明处因此露出方角。菜单内部不允许再有这种底色。
    final coloredBoxes = tester.widgetList<ColoredBox>(
      find.descendant(
        of: find.byKey(const ValueKey('play-mode-icon-menu-surface')),
        matching: find.byType(ColoredBox),
      ),
    );
    expect(
      coloredBoxes.every((box) => box.color == Colors.transparent),
      isTrue,
    );
  });

  testWidgets('菜单从底边向上展开，底部图标先出现、顶部图标后出现', (tester) async {
    await tester.pumpWidget(
      host(currentMode: PlayerPlayMode.all, onSelected: (_) {}),
    );
    await tester.tap(find.byKey(anchorKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));

    final surface = find.byKey(const ValueKey('play-mode-icon-menu-surface'));
    final midRect = tester.getRect(surface);
    final midOpacities = [
      for (var index = 0; index < 5; index++)
        tester
            .widget<FadeTransition>(
              find.byKey(ValueKey('play-mode-menu-item-$index')),
            )
            .opacity
            .value,
    ];
    expect(midOpacities.last, greaterThan(midOpacities.first));
    expect(midOpacities.last, greaterThan(0));
    for (var index = 1; index < midOpacities.length; index++) {
      expect(
        midOpacities[index],
        greaterThanOrEqualTo(midOpacities[index - 1]),
      );
    }

    await tester.pumpAndSettle();
    final finalRect = tester.getRect(surface);
    expect(midRect.height, greaterThan(0));
    expect(midRect.height, lessThan(finalRect.height));
    expect(midRect.bottom, closeTo(finalRect.bottom, 0.01));
    expect(midRect.top, greaterThan(finalRect.top));

    for (var index = 0; index < 5; index++) {
      final opacity = tester
          .widget<FadeTransition>(
            find.byKey(ValueKey('play-mode-menu-item-$index')),
          )
          .opacity
          .value;
      expect(opacity, 1);
    }
  });
}
