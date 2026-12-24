import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';

import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';

void main() {
  tearDown(() => kLiquidGlassEnabled.value = false);

  testWidgets('玻璃关：回落 M3EFab，点击仍触发回调', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GlassFab(
              onPressed: () => taps++,
              icon: const Icon(Icons.add),
            ),
          ),
        ),
      ),
    );

    expect(find.byType(M3EFab), findsOneWidget);
    expect(find.byType(GlassFab), findsOneWidget);
    await tester.tap(find.byType(GlassFab));
    expect(taps, 1);
  });

  testWidgets('玻璃开：换正圆玻璃，点击仍触发回调', (tester) async {
    // flutter_test 的 defaultTargetPlatform 默认即 android（仓库既有口径，
    // 见 platform_capabilities_test 等注释），`kLiquidGlassSupported` 因此为真。
    kLiquidGlassEnabled.value = true;
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: GlassFab(
              onPressed: () => taps++,
              icon: const Icon(Icons.add),
              tooltip: '扫描本地音乐',
            ),
          ),
        ),
      ),
    );

    // 非玻璃回落件不再挂载，玻璃分支为唯一真身；手势仍由 GlassFab 接住。
    expect(find.byType(M3EFab), findsNothing);
    expect(find.byTooltip('扫描本地音乐'), findsOneWidget);
    await tester.tap(find.byType(GlassFab));
    expect(taps, 1);
  });
}