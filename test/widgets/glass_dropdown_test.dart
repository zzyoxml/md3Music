// 液态玻璃下拉（GlassDropdownMenu + TvDropdownMenu 玻璃分支）契约。
//
// 玻璃分支为什么必须自建一层：M3E 的面板是库内 OverlayPortal 私有实现，
// 外框恒为 `Material(elevation: 3, color: surfaceContainer)`，`containerRadius`
// 只改圆角、改不了材质，也没有 builder 注入点（详见 glass_dropdown.dart 头注释）。
//
// 本文件锁四件事：
// 1. 玻璃关 → 仍是原生 M3EDropdownMenu（逐像素不变）；
// 2. 玻璃开 → 字段走 prism 玻璃、展开是 prism.PopupMenu，且条目/禁用态正确；
// 3. 选中契约与 M3E 一致：选非当前项回传 [item]，再选当前项回传 const []；
// 4. 展开形变层（platter）取到的 prism 主题必须与当前明暗档一致
//    （深色模式曾先闪一块浅色玻璃，见 §7.7）。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' as mu;
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/widgets/glass/glass_dropdown.dart';
import 'package:md3music/widgets/tv_dropdown_menu.dart';

/// 玻璃宿主：与 app.dart 的结构一致（Scope + Host 包住整棵树），
/// 并注册 prism 文案委托 —— 缺了它 `AnchoredPopupRoute` 取 barrierLabel
/// 时会在 `UiLocalizations.of` 里 assert。
///
/// **必须用 material_ui 的 MaterialApp / ThemeData**（与 app.dart 同源）：
/// `prismColorSchemeFrom` 走的是 material_ui 的 `Theme.of`，换成
/// `flutter/material` 的同名类型时它取不到主题、恒回落浅色默认 —— 那会把
/// 「深色档」用例验成假阳性。
///
/// [brightness] 只在需要验证明暗档的用例里传；默认浅色，既有用例逐像素不变。
/// [tier] 同理：默认标准档，验证「弹层子树钉在 standard」的用例传极致档。
Widget _host(
  Widget child, {
  Brightness brightness = Brightness.light,
  GlassTier tier = GlassTier.standard,
}) {
  return mu.MaterialApp(
    theme: mu.ThemeData(brightness: brightness),
    localizationsDelegates: const [GlassUiLocalizations.delegate],
    builder: (context, inner) => ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => GlassLayer(
        enabled: kLiquidGlassEnabled.value,
        tier: tier,
        child: inner!,
      ),
    ),
    home: mu.Scaffold(body: Center(child: child)),
  );
}

List<M3EDropdownItem<String>> _items({String current = 'b'}) => [
      M3EDropdownItem(label: '选项 A', value: 'a', selected: current == 'a'),
      M3EDropdownItem(label: '选项 B', value: 'b', selected: current == 'b'),
      M3EDropdownItem(
        label: '选项 C（不可用）',
        value: 'c',
        selected: current == 'c',
        disabled: true,
      ),
    ];

/// 玻璃件含持续动效，用有界帧泵代替 pumpAndSettle。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 40}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  tearDown(() => kLiquidGlassEnabled.value = false);

  testWidgets('玻璃关：仍是原生 M3EDropdownMenu，不出现玻璃字段', (tester) async {
    kLiquidGlassEnabled.value = false;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: TvDropdownMenu<String>(
            items: _items(),
            fieldStyle: const M3EDropdownFieldStyle(hintText: '选择'),
            onSelectionChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(M3EDropdownMenu<String>), findsOneWidget);
    expect(find.byType(prism.PopupMenu), findsNothing);
    expect(find.text('选项 B'), findsOneWidget, reason: '字段显示当前值');
  });

  testWidgets('玻璃开 + glassField:false：字段保持 M3E 实色外观，只有选项是玻璃',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: TvDropdownMenu<String>(
            items: _items(),
            // full player 评论页范围筛选的接法：按钮保持原风格，
            // 只有点击后展开的选项换玻璃。
            glassField: false,
            fieldStyle: const M3EDropdownFieldStyle(
              padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            ),
            onSelectionChanged: (_) {},
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    // 字段不是玻璃：展开前整棵树里不该有 LiquidGlass。
    expect(
      find.byType(prism.LiquidGlass),
      findsNothing,
      reason: 'glassField:false 时字段必须逐像素沿用 M3E 外观',
    );
    // 但字段仍是实色面 + ink，且能显示当前值。
    // 注意 InkWell 必须用 material_ui 的同名类型：本文件 import 的是
    // material_ui（与 app.dart 一致），flutter/material 的 InkWell 是另一个类型。
    expect(find.byType(mu.InkWell), findsWidgets);
    expect(find.text('选项 B'), findsOneWidget);

    // 点击后展开的选项才是玻璃。
    await tester.tap(find.text('选项 B'));
    await _pumpFrames(tester);

    expect(find.byType(prism.PopupMenu), findsOneWidget);
    expect(find.text('选项 A'), findsOneWidget);
    // 面板是玻璃绘制（LiquidGlassPane 由 prism 菜单内部创建）。
    expect(find.byType(prism.PopupMenuCard), findsWidgets);
  });

  testWidgets('玻璃开 + glassField:false：点击字段能开菜单并可选', (tester) async {
    kLiquidGlassEnabled.value = true;
    final calls = <List<M3EDropdownItem<String>>>[];
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: TvDropdownMenu<String>(
            items: _items(),
            glassField: false,
            onSelectionChanged: calls.add,
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.text('选项 B'));
    await _pumpFrames(tester);
    await tester.tap(find.text('选项 A'));
    await _pumpFrames(tester);

    expect(calls, hasLength(1));
    expect(calls.single.first.value, 'a');
  });

  testWidgets('玻璃开：字段换玻璃胶囊，M3EDropdownMenu 不再出现', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: TvDropdownMenu<String>(
            items: _items(),
            onSelectionChanged: (_) {},
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    expect(find.byType(M3EDropdownMenu<String>), findsNothing);
    // 字段本身就是一块玻璃面板（展开前只有这一处）。
    expect(find.byType(prism.LiquidGlass), findsWidgets);
    expect(find.text('选项 B'), findsOneWidget);
  });

  testWidgets('玻璃开：点击弹出 prism 菜单，列出全部条目并勾选当前项',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: TvDropdownMenu<String>(
            items: _items(),
            onSelectionChanged: (_) {},
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.text('选项 B'));
    await _pumpFrames(tester);

    expect(find.byType(prism.PopupMenu), findsOneWidget);
    // 字段 1 处 + 菜单 1 处，共 2 处同名。
    expect(find.text('选项 A'), findsOneWidget);
    expect(find.text('选项 B'), findsNWidgets(2));
    // 当前项的勾选标记由 prism 行渲染（GlyphIcon 不是 Text，按条目 checked 断言）。
    final menu = tester.widget<prism.PopupMenu>(find.byType(prism.PopupMenu));
    expect(menu.items.map((e) => e.label), containsAll(<String>[
      '选项 A',
      '选项 B',
      '选项 C（不可用）',
    ]));
    expect(menu.items[1].checked, isTrue, reason: '当前项要有勾选态');
    expect(menu.items[0].checked, isFalse);
  });

  testWidgets('玻璃开 + 宿主极致档：锚定弹层子树的质量档钉在 standard',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    prism.LiquidGlassQuality? menuQuality;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: GlassDropdownMenu<String>(
            items: _items(),
            onPicked: (_) {},
            footerItemsBuilder: (context, refresh) {
              // footer 在菜单路由子树内构建，其 context 正是读质量档的位置
              // （prism `_buildPopup` 据此走形变 coarse 路径）。
              menuQuality = prism.LiquidGlassScope.qualityOf(context);
              return const [];
            },
          ),
        ),
        tier: GlassTier.ultra,
      ),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.text('选项 B'));
    await _pumpFrames(tester);

    expect(find.byType(prism.PopupMenu), findsOneWidget);
    // 宿主 Scope 是 ultra，菜单路由嵌套的 standard Scope 必须赢下这个读数。
    expect(menuQuality, prism.LiquidGlassQuality.standard);
  });

  testWidgets('玻璃开：选非当前项 → 回调 [item] 且菜单关闭', (tester) async {
    kLiquidGlassEnabled.value = true;
    final calls = <List<M3EDropdownItem<String>>>[];
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: TvDropdownMenu<String>(
            items: _items(),
            onSelectionChanged: calls.add,
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.text('选项 B'));
    await _pumpFrames(tester);
    await tester.tap(find.text('选项 A'));
    await _pumpFrames(tester);

    expect(calls, hasLength(1));
    expect(calls.single, hasLength(1));
    expect(calls.single.first.value, 'a');
    expect(find.byType(prism.PopupMenu), findsNothing, reason: '选完要关菜单');
  });

  testWidgets('玻璃开：再选当前项 → 回传空列表（M3E 单选重复点击语义）',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    final calls = <List<M3EDropdownItem<String>>>[];
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: TvDropdownMenu<String>(
            items: _items(),
            onSelectionChanged: calls.add,
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.text('选项 B'));
    await _pumpFrames(tester);
    // 菜单里第二处「选项 B」才是行（第一处是字段）。
    await tester.tap(find.text('选项 B').last);
    await _pumpFrames(tester);

    expect(calls, hasLength(1));
    expect(
      calls.single,
      isEmpty,
      reason: '选中当前项必须回传空列表，否则依赖该语义的守卫会失效',
    );
  });

  testWidgets('玻璃开：禁用项可见但点击不回调、不关菜单', (tester) async {
    kLiquidGlassEnabled.value = true;
    final calls = <List<M3EDropdownItem<String>>>[];
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: TvDropdownMenu<String>(
            items: _items(),
            onSelectionChanged: calls.add,
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.text('选项 B'));
    await _pumpFrames(tester);
    await tester.tap(find.text('选项 C（不可用）'));
    await _pumpFrames(tester, frames: 20);

    expect(calls, isEmpty, reason: '禁用项不该触发选择');
    expect(find.byType(prism.PopupMenu), findsOneWidget, reason: '点禁用项不关菜单');
  });

  testWidgets('玻璃开 + enabled:false：点击不弹菜单，且不用 Opacity 灰显',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: TvDropdownMenu<String>(
            items: _items(),
            enabled: false,
            onSelectionChanged: (_) {},
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.text('选项 B'), warnIfMissed: false);
    await _pumpFrames(tester);

    expect(find.byType(prism.PopupMenu), findsNothing);
    // 普通 Opacity 会被 prism 判为离屏、玻璃采样不到背景（整颗变灰块），
    // 故玻璃分支必须靠前景色 alpha 灰显。0.38 是 M3E 分支灰显档，不该出现。
    expect(
      find.byWidgetPredicate((w) => w is Opacity && w.opacity == 0.38),
      findsNothing,
    );
  });

  testWidgets('玻璃开：玻璃胶囊圆角跟随 containerRadius', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 220,
          child: TvDropdownMenu<String>(
            items: _items(),
            containerRadius: 24,
            onSelectionChanged: (_) {},
          ),
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    final glass = tester.widgetList<prism.LiquidGlass>(
      find.byType(prism.LiquidGlass),
    );
    expect(
      glass.any((g) => g.borderRadius == BorderRadius.circular(24)),
      isTrue,
      reason: '字段圆角必须与 containerRadius 同档，开关切换时才不跳变',
    );
  });

  // 展开过程发白（深色模式）回归
  //
  // 根因：platter（从字段长出玻璃的形变层）的配色由 prism `_buildPopup` 用
  // **route 自己的 context** 现算（`LiquidGlassStyle.regular` → `menu`）。
  // 该 context 在 `GlassDropdownMenu.builder` 的 `prism.Theme` 之外，取不到
  // 主题时回落库的**浅色**默认 → 深色模式下形变阶段是浅色奶白玻璃，落定后
  // 卡片才变深。修法是把主题包到 `buildTransitions` 那一层（见
  // `_GlassAnchoredPopupRoute`）。
  //
  // 判据：弹层过渡层里的 `prism.Theme` 必须与当前 Material 主题同明暗档。
  // 这两条在修复前必然失败 —— 那时该层根本没有 prism.Theme。
  for (final brightness in [Brightness.dark, Brightness.light]) {
    testWidgets('玻璃开 + ${brightness.name}：弹层过渡层取到同档 prism 配色',
        (tester) async {
      kLiquidGlassEnabled.value = true;
      await tester.pumpWidget(
        _host(
          SizedBox(
            width: 220,
            child: TvDropdownMenu<String>(
              items: _items(),
              onSelectionChanged: (_) {},
            ),
          ),
          brightness: brightness,
        ),
      );
      await _pumpFrames(tester, frames: 5);

      await tester.tap(find.text('选项 B'));
      await _pumpFrames(tester);

      final routeTheme = tester.widget<prism.Theme>(
        find.byKey(glassPopupRouteThemeKey),
      );
      expect(
        routeTheme.data.colorScheme.brightness,
        brightness,
        reason: '形变层配色必须跟随当前主题，否则深色模式展开时先闪一块浅色玻璃',
      );
      // 端到端：菜单子树里**实际查到的** prism 亮度也要是同档 —— 只断言
      // Theme 实例存在还不够，包的位置错了（比如包在形变层之内）同样会漏。
      expect(
        prism.Theme.brightnessOf(tester.element(find.byType(prism.PopupMenu))),
        brightness,
        reason: '菜单内容与形变层必须共用同一份 prism 主题',
      );
      // 层级配色同源：深色档浮层是 block、浅色是 card（prism 的
      // `SurfaceLevel.floatingOf`）。这条锁住「只补过渡层主题、漏掉卡片层级」
      // 的半修状态。
      final surfaceScope = tester.widget<prism.SurfaceScope>(
        find.byType(prism.SurfaceScope).last,
      );
      expect(
        surfaceScope.level,
        brightness == Brightness.dark
            ? prism.SurfaceLevel.block
            : prism.SurfaceLevel.card,
        reason: '菜单落定后的层级配色必须与当前明暗档一致',
      );
    });
  }
}
