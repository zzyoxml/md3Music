import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/m3e_sort_sheet.dart';

/// 玻璃宿主：Scope + Host 包住整棵树（与 app.dart 一致），并注册 prism 文案
/// 委托 —— 缺了它 `AnchoredPopupRoute` 取 barrierLabel 时会在
/// `UiLocalizations.of` 里 assert。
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
    home: Scaffold(body: Center(child: child)),
  );
}

/// 玻璃件含持续动效，用有界帧泵代替 pumpAndSettle。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 40}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  tearDown(() => kLiquidGlassEnabled.value = false);

  M3ESortButton<String> buildButton({
    required bool glass,
    void Function(String)? onPicked,
    void Function(bool)? onDirectionChanged,
  }) =>
      M3ESortButton<String>(
        tooltip: '排序',
        glass: glass,
        options: const [
          (value: 'a', label: 'A'),
          (value: 'b', label: 'B'),
        ],
        current: 'a',
        onPicked: onPicked ?? (_) {},
        // ascending 与 onDirectionChanged 必须成对出现：组件在 ascending 非 null
        // 时会 `onDirectionChanged!`，只给一个会在 build 里空断言爆炸。
        ascending: onDirectionChanged == null ? null : true,
        onDirectionChanged: onDirectionChanged,
      );

  testWidgets('玻璃关：排序按钮保留 M3E 下拉字段入口', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: buildButton(glass: false))),
      ),
    );

    expect(find.byType(M3EDropdownMenu<String>), findsOneWidget);
    expect(find.byType(AppIconButton), findsNothing);
    expect(find.byType(prism.PopupMenu), findsNothing);
  });

  testWidgets('玻璃开：触发器换正圆玻璃按钮，点击弹出 prism 玻璃菜单', (tester) async {
    // flutter_test 默认目标平台即 android，kLiquidGlassSupported 为真。
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host(buildButton(glass: true)));
    await _pumpFrames(tester, frames: 5);

    expect(find.byType(AppIconButton), findsOneWidget);
    // M3E 下拉完全退场：面板是库内 OverlayPortal 私有实现、无法注入玻璃。
    expect(find.byType(M3EDropdownMenu<String>), findsNothing);

    await tester.tap(find.byType(AppIconButton));
    await _pumpFrames(tester);

    expect(find.byType(prism.PopupMenu), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('玻璃开：菜单含「排序方向」分区两行，点方向不关菜单', (tester) async {
    kLiquidGlassEnabled.value = true;
    final directions = <bool>[];
    await tester.pumpWidget(
      _host(
        buildButton(
          glass: true,
          onDirectionChanged: directions.add,
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.byType(AppIconButton));
    await _pumpFrames(tester);

    final menu = tester.widget<prism.PopupMenu>(find.byType(prism.PopupMenu));
    final labels = menu.items.map((e) => e.label).toList();
    expect(labels, containsAll(<String>['A', 'B', '正序', '倒序']));
    // 分区挂在「正序」这一行上（prism 在该行前画分隔线 + 分区标题）。
    final ascItem = menu.items.firstWhere((e) => e.label == '正序');
    expect(ascItem.section?.title, '排序方向');
    // 当前 ascending=true → 正序带勾；方向行必须 keepsOpen，点完不关菜单。
    expect(ascItem.checked, isTrue);
    expect(ascItem.keepsOpen, isTrue);
    final descItem = menu.items.firstWhere((e) => e.label == '倒序');
    expect(descItem.checked, isFalse);
    expect(descItem.keepsOpen, isTrue);

    await tester.tap(find.text('倒序'));
    await _pumpFrames(tester, frames: 20);

    expect(directions, [false]);
    expect(find.byType(prism.PopupMenu), findsOneWidget, reason: '点方向不关菜单');
  });

  testWidgets('玻璃开：点「倒序」后两项互斥，不会同时勾选', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(
      _host(buildButton(glass: true, onDirectionChanged: (_) {})),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.byType(AppIconButton));
    await _pumpFrames(tester);

    // 点前：只有正序勾选。
    var menu = tester.widget<prism.PopupMenu>(find.byType(prism.PopupMenu));
    expect(menu.items.firstWhere((e) => e.label == '正序').checked, isTrue);
    expect(menu.items.firstWhere((e) => e.label == '倒序').checked, isFalse);

    await tester.tap(find.text('倒序'));
    await _pumpFrames(tester, frames: 20);

    // 点后：勾选必须整体翻转，且方向组里**恰好一项**为 true。
    // 这是本用例的核心：prism 的 `_isChecked` 是异或（见
    // _buildGlassDirectionItems 注释），复用旧 PopupMenuItem 实例会让
    // 正序、倒序同时显示勾选。
    //
    // 只统计方向行：排序字段（A/B）是另一组独立勾选，当前排序项本来
    // 就带勾，把它算进来会让计数恒 ≥ 2。
    menu = tester.widget<prism.PopupMenu>(find.byType(prism.PopupMenu));
    final directionItems = menu.items
        .where((e) => e.label == '正序' || e.label == '倒序')
        .toList();
    expect(directionItems, hasLength(2));
    expect(
      directionItems.where((e) => e.checked ?? false).length,
      1,
      reason: '单选：同一时刻只能有一个方向被勾选',
    );
    expect(
      menu.items.firstWhere((e) => e.label == '正序').checked,
      isFalse,
    );
    expect(
      menu.items.firstWhere((e) => e.label == '倒序').checked,
      isTrue,
    );
  });

  testWidgets('玻璃开：重复点当前方向不下发回调', (tester) async {
    kLiquidGlassEnabled.value = true;
    final directions = <bool>[];
    await tester.pumpWidget(
      _host(buildButton(glass: true, onDirectionChanged: directions.add)),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.byType(AppIconButton));
    await _pumpFrames(tester);

    // 当前是正序，再点正序不该产生一次「方向变化」。
    await tester.tap(find.text('正序'));
    await _pumpFrames(tester, frames: 20);

    expect(directions, isEmpty, reason: '同值不该下发，避免父级无意义重建');
    final menu = tester.widget<prism.PopupMenu>(find.byType(prism.PopupMenu));
    expect(menu.items.firstWhere((e) => e.label == '正序').checked, isTrue);
    expect(menu.items.firstWhere((e) => e.label == '倒序').checked, isFalse);
  });

  testWidgets('玻璃开：父级回灌方向后，菜单勾选跟随外部真值', (tester) async {
    kLiquidGlassEnabled.value = true;
    var ascending = true;
    final chan = ValueNotifier<bool>(true);

    await tester.pumpWidget(
      _host(
        ValueListenableBuilder<bool>(
          valueListenable: chan,
          builder: (context, value, _) {
            ascending = value;
            return buildButton(
              glass: true,
              onDirectionChanged: (next) => chan.value = next,
            );
          },
        ),
      ),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.byType(AppIconButton));
    await _pumpFrames(tester);
    await tester.tap(find.text('倒序'));
    await _pumpFrames(tester, frames: 20);

    expect(ascending, isFalse);
    // 外部真值已变 → 菜单里的勾选也必须落在倒序上（不能停留在本地旧值）。
    final menu = tester.widget<prism.PopupMenu>(find.byType(prism.PopupMenu));
    expect(menu.items.firstWhere((e) => e.label == '倒序').checked, isTrue);
    expect(menu.items.firstWhere((e) => e.label == '正序').checked, isFalse);
  });

  testWidgets('玻璃开：无方向概念（ascending=null）时不出现方向行', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(
      _host(buildButton(glass: true)),
    );
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.byType(AppIconButton));
    await _pumpFrames(tester);

    final menu = tester.widget<prism.PopupMenu>(find.byType(prism.PopupMenu));
    final labels = menu.items.map((e) => e.label).toList();
    expect(labels, isNot(contains('正序')));
    expect(labels, isNot(contains('倒序')));
  });

  testWidgets('玻璃开：选中排序项切换并关菜单', (tester) async {
    kLiquidGlassEnabled.value = true;
    final picked = <String>[];
    await tester.pumpWidget(_host(buildButton(glass: true, onPicked: picked.add)));
    await _pumpFrames(tester, frames: 5);

    await tester.tap(find.byType(AppIconButton));
    await _pumpFrames(tester);
    await tester.tap(find.text('B'));
    await _pumpFrames(tester);

    expect(picked, ['b']);
    expect(find.byType(prism.PopupMenu), findsNothing);
  });
}
