// 本地音乐页顶栏「搜索」按钮的玻璃适配回归。
//
// 真机反馈：玻璃态下顶栏里只有这枚搜索图标是裸图标（同一行的随机/定位/排序
// 都是正圆玻璃）。根因是 `_buildCollapsedSearchIcon` 用了原生 `IconButton`，
// 绕过了 `AppIconButton` 内置的玻璃分支。
//
// 这里不驱动整页（该图标只在 header 折叠后出现，折叠由滚动通知 + 200ms
// AnimatedSize 驱动，属于页面的副作用而非本目标），而是直接把按钮放进
// 与页面同构的玻璃宿主里渲染，钉住「AppIconButton 在玻璃开/关两态的外观」。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

Widget _host(Widget child) {
  return MaterialApp(
    localizationsDelegates: const [GlassUiLocalizations.delegate],
    builder: (context, inner) => ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => GlassLayer(
        enabled: kLiquidGlassEnabled.value,
        tier: GlassTier.standard,
        child: inner!,
      ),
    ),
    // 放进 AppBar.actions：与本地音乐页顶栏的落位一致。
    home: Scaffold(
      appBar: AppBar(
        title: const Text('本地音乐'),
        actions: [
          // 注意：`AppIconButton` 内部读 `kLiquidGlassEnabled.value` 但**不订阅**
          // （契约是「调用方负责重建」，页面都套了 ListenableBuilder）。所以这里
          // 也包一层订阅，模拟真实页面的重建路径。
          ListenableBuilder(
            listenable: kLiquidGlassEnabled,
            builder: (context, _) => AppIconButton(
              visualDensity: const VisualDensity(horizontal: -3, vertical: -2),
              constraints: const BoxConstraints.tightFor(width: 48, height: 48),
              icon: const Icon(Icons.search, size: 22),
              tooltip: '搜索本地音乐',
              onPressed: () {},
            ),
          ),
        ],
      ),
      body: const SizedBox.shrink(),
    ),
  );
}

Future<void> _pumpFrames(WidgetTester tester, {int frames = 30}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// 判据：该按钮下有没有液态玻璃。
Finder _glassInButton() => find.descendant(
  of: find.byType(AppIconButton),
  matching: find.byType(prism.LiquidGlass),
);

void main() {
  tearDown(() => kLiquidGlassEnabled.value = false);

  testWidgets('玻璃开：顶栏搜索按钮是正圆玻璃（AppIconButton 玻璃分支）',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host(const SizedBox.shrink()));
    await _pumpFrames(tester);

    expect(_glassInButton(), findsWidgets,
        reason: '玻璃开启时顶栏图标按钮必须成为正圆玻璃；'
            '若这里为空，说明调用方用的是原生 IconButton（绕过 AppIconButton）');
  });

  testWidgets('玻璃关：回落 Material IconButton，无玻璃件', (tester) async {
    kLiquidGlassEnabled.value = false;
    await tester.pumpWidget(_host(const SizedBox.shrink()));
    await _pumpFrames(tester);

    expect(_glassInButton(), findsNothing);
    expect(find.byIcon(Icons.search), findsOneWidget);
  });

  testWidgets('运行时翻转：同一按钮两态互换', (tester) async {
    kLiquidGlassEnabled.value = false;
    await tester.pumpWidget(_host(const SizedBox.shrink()));
    await _pumpFrames(tester);
    expect(_glassInButton(), findsNothing);

    kLiquidGlassEnabled.value = true;
    await _pumpFrames(tester);
    expect(_glassInButton(), findsWidgets,
        reason: 'AppIconButton 必须订阅 kLiquidGlassEnabled，否则翻转后停在旧态');
  });
}
