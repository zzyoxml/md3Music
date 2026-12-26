// 本地音乐顶栏排序按钮的玻璃口径回归钉。
//
// 背景（2026-11-25 用户反馈）：关掉液态玻璃后，本地音乐的下拉仍是玻璃效果。
// 根因是 `songs_toolbar.dart` 把 `M3ESortButton.glass` **硬编码为 true**：
// 该参数只表示「玻璃模式下换成玻璃钮」，真正的开关判定在调用方。写死 true
// 后玻璃关掉时这里仍走玻璃分支 —— 图标钮内部的 AppIconButton 自带开关判断
// 所以看着正常，只有**点击后展开的菜单**会露馅（它不判断开关）。
//
// 本文件钉两件事：
// 1. 玻璃关 → 排序按钮走 M3E 下拉，树里没有 prism 玻璃；
// 2. 玻璃开 → 走玻璃钮 + prism 菜单；
// 3. 运行中翻转开关 → 立即换型（glass 是构造参数，必须有人订阅开关）。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/modules/library/songs_toolbar.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/m3e_sort_sheet.dart';

/// 与 app.dart 同构的玻璃宿主：Scope + Host 包住整棵树，并注册 prism 文案
/// 委托（缺了它 AnchoredPopupRoute 取 barrierLabel 时会在
/// `UiLocalizations.of` 里 assert）。
Widget _host(SongsToolbarController controller) {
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
    home: Scaffold(
      appBar: AppBar(
        title: const Text('曲目'),
        actions: [SongsToolbarActions(controller: controller)],
      ),
      body: const SizedBox.shrink(),
    ),
  );
}

Future<void> _pumpFrames(WidgetTester tester, {int frames = 40}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// 排序触发器当前是否走**玻璃钮**分支。
///
/// 判据是「M3ESortButton 下有没有 AppIconButton」：玻璃开时排序触发器由
/// GlassDropdownMenu 的 fieldBuilder 提供（就是一个 AppIconButton）；玻璃关时
/// 走 M3E 透明字段 + 裸图标。随机/定位那两枚始终是 AppIconButton（内部判断
/// 开关），所以不能直接按 AppIconButton 总数判断。
Finder muSortGlass(WidgetTester tester) => find.descendant(
      of: find.byType(M3ESortButton<SongSortBy>),
      matching: find.byType(AppIconButton),
    );

void main() {
  late SongsToolbarController controller;

  setUp(() => controller = SongsToolbarController());
  tearDown(() {
    controller.dispose();
    kLiquidGlassEnabled.value = false;
  });

  testWidgets('玻璃关：排序按钮走 M3E 下拉，不出现玻璃钮与 prism 菜单',
      (tester) async {
    kLiquidGlassEnabled.value = false;
    await tester.pumpWidget(_host(controller));
    await _pumpFrames(tester, frames: 5);

    // 随机/定位这两枚**始终**是 AppIconButton（它在内部判断开关，玻璃关时
    // 自己回落 Material IconButton），所以不能拿 AppIconButton 的数量当判据。
    // 判据是：排序按钮这一支必须是 M3E 下拉，且树里没有任何 prism 玻璃。
    expect(find.byType(M3ESortButton<SongSortBy>), findsOneWidget);
    expect(muSortGlass(tester), findsNothing);
    expect(find.byType(prism.LiquidGlass), findsNothing);
    expect(find.byTooltip('排序'), findsOneWidget);
  });

  testWidgets('玻璃关：点击排序按钮弹出的是 M3E 面板，不是 prism 玻璃菜单',
      (tester) async {
    kLiquidGlassEnabled.value = false;
    await tester.pumpWidget(_host(controller));
    await _pumpFrames(tester, frames: 5);

    // 玻璃关时排序触发器是裸图标（无玻璃钮），直接点它。
    final sortTrigger = find.byTooltip('排序');
    expect(sortTrigger, findsOneWidget);
    await tester.tap(sortTrigger);
    await _pumpFrames(tester);

    expect(
      find.byType(prism.PopupMenu),
      findsNothing,
      reason: '玻璃关掉后展开的选项必须是 M3E 面板，不能残留玻璃菜单',
    );
    // M3E 面板里的排序项可见即可（面板由库内 OverlayPortal 渲染）。
    expect(find.text('按标题'), findsWidgets);
  });

  testWidgets('玻璃开：排序按钮换玻璃钮，点击弹出 prism 玻璃菜单', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host(controller));
    await _pumpFrames(tester, frames: 5);

    // 玻璃开时排序触发器也是玻璃钮（与随机/定位一致）。
    expect(muSortGlass(tester), findsOneWidget);

    await tester.tap(find.byType(AppIconButton).last);
    await _pumpFrames(tester);

    expect(find.byType(prism.PopupMenu), findsOneWidget);
  });

  testWidgets('运行中关掉玻璃：排序按钮立即回落 M3E，不留玻璃菜单',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host(controller));
    await _pumpFrames(tester, frames: 5);
    expect(muSortGlass(tester), findsOneWidget);

    // 翻转开关（等价于设置页关掉液态玻璃）。
    kLiquidGlassEnabled.value = false;
    await _pumpFrames(tester, frames: 10);

    expect(
      muSortGlass(tester),
      findsNothing,
      reason: 'glass 是构造参数，SongsToolbarActions 必须订阅开关才会换型',
    );

    await tester.tap(find.byTooltip('排序'));
    await _pumpFrames(tester);
    expect(find.byType(prism.PopupMenu), findsNothing);
  });
}
