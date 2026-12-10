import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';

import 'package:md3music/widgets/glass/glass_fab_menu.dart';

void main() {
  testWidgets('玻璃关：委托 M3EFabMenu，点开/项点击/点外部链路完整', (tester) async {
    var rescanTaps = 0;
    var openStates = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GlassFabMenu(
              tooltip: 'fab trigger',
              items: [
                GlassFabMenuItem(
                  icon: const Icon(Icons.refresh),
                  label: '扫描音乐',
                  onPressed: () => rescanTaps++,
                ),
              ],
              onOpenChanged: (open) => openStates.add(open),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 触发器即 m3e 标准 M3EFab（委托分支），tooltip 由适配层统一包裹。
    expect(find.byType(M3EFab), findsOneWidget);
    expect(find.byTooltip('fab trigger'), findsOneWidget);
    expect(find.text('扫描音乐'), findsNothing);

    // 跨图标库（material_ui / flutter）codepoint 不同，按 tooltip 定位触发器。
    await tester.tap(find.byTooltip('fab trigger'));
    await tester.pumpAndSettle();
    expect(openStates.last, isTrue);
    expect(find.text('扫描音乐'), findsOneWidget);

    await tester.tap(find.text('扫描音乐'));
    await tester.pumpAndSettle();
    expect(rescanTaps, 1);
    expect(find.text('扫描音乐'), findsNothing, reason: '项点击后菜单收起');
    expect(openStates.last, isFalse);

    // 重新展开，点菜单外区域收起。
    await tester.tap(find.byTooltip('fab trigger'));
    await tester.pumpAndSettle();
    expect(find.text('扫描音乐'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('扫描音乐'), findsNothing);
    expect(openStates.last, isFalse);
    expect(tester.takeException(), isNull);
  });
}
