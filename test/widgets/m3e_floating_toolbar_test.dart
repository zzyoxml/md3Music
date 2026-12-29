import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/m3e_floating_toolbar.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  tearDown(() => kLiquidGlassEnabled.value = false);

  testWidgets('玻璃关：走 M3E 实底 Vibrant 栏，主操作与动作可点、动作带 tooltip', (tester) async {
    var primary = 0;
    var action = 0;
    await tester.pumpWidget(
      _host(
        M3EFloatingToolbar(
          label: '已选 2 项',
          primaryLabel: '退出',
          primaryKey: const ValueKey('toolbar-primary'),
          onPrimary: () => primary++,
          actions: [
            M3EFloatingToolbarAction(
              icon: Icons.select_all,
              tooltip: '全选',
              onPressed: () => action++,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(M3EHorizontalFloatingToolbar), findsOneWidget);
    expect(find.byType(prism.LiquidGlass), findsNothing);
    expect(find.text('已选 2 项'), findsOneWidget);
    expect(find.byTooltip('全选'), findsOneWidget);
    await tester.tap(find.byTooltip('全选'));
    await tester.tap(find.byKey(const ValueKey('toolbar-primary')));
    expect(action, 1);
    expect(primary, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('玻璃开：走 prism 玻璃胶囊 + 玻璃圆钮，回调仍触发', (tester) async {
    kLiquidGlassEnabled.value = true;
    var primary = 0;
    var action = 0;
    await tester.pumpWidget(
      _host(
        M3EFloatingToolbar(
          label: '已选 2 项',
          primaryLabel: '退出',
          primaryTooltip: '退出多选',
          primaryKey: const ValueKey('toolbar-primary'),
          onPrimary: () => primary++,
          actions: [
            M3EFloatingToolbarAction(
              icon: Icons.delete_outline,
              tooltip: '移除所选',
              destructive: true,
              widgetKey: const ValueKey('toolbar-remove'),
              onPressed: () => action++,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(M3EHorizontalFloatingToolbar), findsNothing);
    // 外层面板胶囊 + 圆钮各一颗玻璃面。
    expect(find.byType(prism.LiquidGlass), findsAtLeastNWidgets(2));
    expect(find.byType(GlassCircleButton), findsOneWidget);
    expect(find.byTooltip('移除所选'), findsOneWidget);
    expect(find.byTooltip('退出多选'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('toolbar-remove')));
    await tester.tap(find.byKey(const ValueKey('toolbar-primary')));
    await tester.pumpAndSettle();
    expect(action, 1);
    expect(primary, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('禁用态：回调为 null 不触发任何动作（两种外观都不崩）', (tester) async {
    for (final glass in [false, true]) {
      kLiquidGlassEnabled.value = glass;
      await tester.pumpWidget(
        _host(
          M3EFloatingToolbar(
            label: '已选 0 项',
            primaryLabel: '退出',
            primaryKey: const ValueKey('toolbar-primary'),
            onPrimary: null,
            actions: const [
              M3EFloatingToolbarAction(
                icon: Icons.delete_outline,
                tooltip: '移除所选',
                widgetKey: ValueKey('toolbar-remove'),
                onPressed: null,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('移除所选'), warnIfMissed: false);
      await tester.tap(
        find.byKey(const ValueKey('toolbar-primary')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('窄屏 + 多个动作 + 长计数：两种外观都不溢出，标签可省略', (tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    for (final glass in [false, true]) {
      kLiquidGlassEnabled.value = glass;
      await tester.pumpWidget(
        _host(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: M3EFloatingToolbar(
              label: '已选 123 首歌曲',
              primaryLabel: '退出',
              primaryIcon: Icons.close,
              primaryKey: const ValueKey('toolbar-primary'),
              onPrimary: () {},
              actions: [
                M3EFloatingToolbarAction(
                  icon: Icons.select_all,
                  tooltip: '全选',
                  onPressed: () {},
                ),
                M3EFloatingToolbarAction(
                  icon: Icons.download_outlined,
                  tooltip: '下载',
                  onPressed: () {},
                ),
                M3EFloatingToolbarAction(
                  icon: Icons.delete_outline,
                  tooltip: '删除',
                  destructive: true,
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'glass=$glass 不应 RenderFlex overflow');
      expect(find.byType(M3EFloatingToolbar), findsOneWidget);
    }
  });

  testWidgets('语义：整条工具栏是 liveRegion 容器，播报模式 / 计数文案', (tester) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(
        M3EFloatingToolbar(
          semanticLabel: '已选 2 项',
          label: '已选 2 项',
          primaryLabel: '退出',
          onPrimary: () {},
          actions: [
            M3EFloatingToolbarAction(
              icon: Icons.select_all,
              tooltip: '全选',
              onPressed: () {},
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('已选 2 项'), findsOneWidget);
    handle.dispose();
  });
}