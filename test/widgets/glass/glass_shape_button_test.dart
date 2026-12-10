// test/widgets/glass/glass_shape_button_test.dart
//
// 歌手页三按钮在玻璃态下的形状接线：侧钮必须是 shapes 轮廓的玻璃面
// （clipper 非空且与 Material 分支同一个 Shapes），主钮是胶囊圆角分支。
// 两分支形状不一致时，切换玻璃开关整行会跳变。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';

Widget _host(Widget child) => MaterialApp(
      localizationsDelegates: const [GlassUiLocalizations.delegate],
      builder: (context, inner) => GlassLayer(
        enabled: true,
        tier: GlassTier.standard,
        child: inner!,
      ),
      home: Scaffold(body: Center(child: child)),
    );

Future<void> _frames(WidgetTester tester, {int frames = 30}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets('传形状：玻璃面按该 Shapes 轮廓裁（clipper 非空）', (tester) async {
    await tester.pumpWidget(_host(GlassShapeButton(
      onPressed: () {},
      size: const Size.square(56),
      shape: Shapes.c4SidedCookie,
      icon: const Icon(Icons.info_outline),
    )));
    await _frames(tester);

    final glass = tester.widget<prism.LiquidGlass>(
      find.byType(prism.LiquidGlass),
    );
    expect(glass.clipper, isA<M3EClipper>());
    expect((glass.clipper! as M3EClipper).shape, Shapes.c4SidedCookie);
    expect(glass.borderRadius, isNull);
    expect(tester.getSize(find.byType(prism.LiquidGlass)),
        const Size.square(56));
  });

  testWidgets('不传形状：胶囊分支（圆角 = 高/2，clipper 为空）', (tester) async {
    await tester.pumpWidget(_host(GlassShapeButton(
      onPressed: () {},
      size: const Size(128, 56),
      iconSize: 28,
      icon: const Icon(Icons.play_arrow),
    )));
    await _frames(tester);

    final glass = tester.widget<prism.LiquidGlass>(
      find.byType(prism.LiquidGlass),
    );
    expect(glass.clipper, isNull);
    expect(glass.borderRadius, BorderRadius.circular(28));
    expect(tester.getSize(find.byType(prism.LiquidGlass)),
        const Size(128, 56));
  });

  testWidgets('禁用：图标淡到 0.38 且点击不触发', (tester) async {
    // 注意：这里不能用 `var taps = 0` + `expect(taps, 0)` 那种写法——
    // onPressed 为 null 时根本没有回调可触发，计数器永远不会被赋值，
    // 断言恒真、零覆盖力（执行期实测发现）。改为断言可观测的生效图标色：
    // 玻璃分支的禁用语义是「只淡图标、不套 Opacity」（见 GlassShapeButton
    // 的注释，整颗淡下去会破坏玻璃背景采样），所以 alpha 必须是 0.38。
    await tester.pumpWidget(_host(GlassShapeButton(
      onPressed: null,
      size: const Size.square(56),
      shape: Shapes.sunny,
      icon: const Icon(Icons.favorite_border),
    )));
    await _frames(tester);

    final iconFinder = find.byIcon(Icons.favorite_border);
    final iconTheme = tester.widget<IconTheme>(
      find.ancestor(of: iconFinder, matching: find.byType(IconTheme)).first,
    );
    expect(iconTheme.data.color?.a, closeTo(0.38, 0.01),
        reason: '禁用态必须只淡图标（alpha 0.38），不是整颗 Opacity');
    expect(find.byType(prism.LiquidGlass), findsOneWidget,
        reason: '禁用态玻璃面仍要渲染，否则按钮变成看不见的空洞');

    await tester.tap(find.byType(prism.LiquidGlass), warnIfMissed: false);
    await _frames(tester, frames: 5);
    // 玻璃面照常在，且没有被禁用的按压态遗留（ElasticPress 在 enabled=false
    // 时不吃形变；尺寸应仍是 56）。
    expect(tester.getSize(find.byType(prism.LiquidGlass)),
        const Size.square(56));
  });
}
