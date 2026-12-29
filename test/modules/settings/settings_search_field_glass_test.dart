import '../../test_helpers/filesystem.dart';
import 'settings_search_field_cases.dart';
// 设置页顶部搜索框的液态玻璃适配回归。
//
// **背景**：2026-12-01 用户要求「设置页的搜索框也适配液态玻璃」。搜索框是设置
// 总览页唯一一处输入框，此前一直是实色 `TextField`（`surfaceContainerHighest`
// 半透明填充），玻璃开关对它完全无效 —— 页面顶栏已经是玻璃了，只有这枚输入框
// 还是一块实色补丁。
//
// 钉三件事：
// 1. 玻璃开：`TextField` 外套 prism `LiquidGlass` 胶囊，填充改透明；
// 2. 玻璃关：无任何 `LiquidGlass`、填充回落 `surfaceContainerHighest`；
// 3. 运行时翻转开关：两态即时互换（缺 `ListenableBuilder` / 未读开关时必失败）。
//
// 宿主与已并入本套件的桌面搜索框显隐用例同构（桌面布局关闭，
// 宽度 900 —— 桌面布局/TV 下设置页本就不渲染搜索框）。

import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/core/services/desktop_lyric_service.dart';
import 'package:md3music/core/theme/app_dimens.dart';
import 'package:md3music/modules/settings/settings_page.dart';
import 'package:md3music/modules/settings/settings_search_index.g.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';

/// 在 FakeAsync 时区**外**预热桌面歌词单例。
///
/// `DesktopLyricService` 的构造器会启动 5s 周期巡检 Timer
/// （`_startNativeSyncProbe`）；它在哪个用例的 FakeAsync 区内首次被构造，那个
/// 用例收尾就会被判「A Timer is still pending」。设置页 `initState` 无条件取
/// `DesktopLyricService.instance`，所以必须在 pump 之前把首次构造挪到根 Zone
/// （真实 Timer 不参与用例收尾的 pending 检查）。同
/// `bottom_bar_form_flight_test.dart` 的既有做法。
void _prewarmDesktopLyricServiceOutsideFakeAsync() {
  Zone.root.run<void>(() => DesktopLyricService.instance);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      // 桌面布局关闭：搜索框在窄屏布局下才渲染（桌面布局 / TV 恒隐藏）。
      'flutter.settings_desktop_mode_enabled': false,
    });
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
  });

  /// 设置页搜索框的 hint 文本，全页唯一。
  Finder searchBox() => find.widgetWithText(TextField, '搜索设置项');

  Future<void> pumpSettings(WidgetTester tester, {required bool glass}) async {
    // 必须在 pump 之前：把单例的 5s 周期定时器建在根 Zone，别让它落进本用例
    // 的 FakeAsync 区（否则收尾报 Pending timers）。
    _prewarmDesktopLyricServiceOutsideFakeAsync();


    useTestPathProvider('settings_search_field_glass');

    kLiquidGlassEnabled.value = glass;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.padding = FakeViewPadding.zero;
      tester.view.viewPadding = FakeViewPadding.zero;
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ChangeNotifierProvider(create: (_) => DeviceProvider()),
          ChangeNotifierProvider(create: (_) => CarModeProvider()),
          ChangeNotifierProvider(create: (_) => TabConfigProvider()),
        ],
        child: MaterialApp(
          localizationsDelegates: const [GlassUiLocalizations.delegate],
          builder: (context, child) => ListenableBuilder(
            listenable: kLiquidGlassEnabled,
            builder: (context, _) => GlassLayer(
              enabled: kLiquidGlassEnabled.value,
              tier: GlassTier.standard,
              child: child!,
            ),
          ),
          home: const SettingsPage(),
        ),
      ),
    );
    // 设置页初始化会拉起若干原生服务；玻璃件含持续动效，不能 pumpAndSettle。
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('玻璃开：搜索框外套 prism 玻璃胶囊，填充改透明', (tester) async {
    await pumpSettings(tester, glass: true);

    expect(searchBox(), findsOneWidget);
    // 输入框必须是 LiquidGlass 的后代
    expect(
      find.ancestor(
        of: searchBox(),
        matching: find.byType(prism.LiquidGlass),
      ),
      findsWidgets,
      reason: '玻璃态设置页搜索框应外套 LiquidGlass 胶囊（与搜索页同款）',
    );
    // 填充透明：外层玻璃才是可视层（不透明填充会盖掉折射）
    final field = tester.widget<TextField>(searchBox());
    final InputDecoration deco = field.decoration!;
    expect(deco.fillColor, Colors.transparent,
        reason: '玻璃态填充必须是透明，实色填充会盖掉外层玻璃');
  });

  testWidgets('玻璃关：无玻璃胶囊，填充回落实色', (tester) async {
    await pumpSettings(tester, glass: false);

    expect(searchBox(), findsOneWidget);
    expect(find.byType(prism.LiquidGlass), findsNothing,
        reason: '玻璃关时不应有任何 prism 玻璃面板');

    final field = tester.widget<TextField>(searchBox());
    final InputDecoration deco = field.decoration!;
    expect(deco.fillColor, isNot(Colors.transparent),
        reason: '非玻璃态必须保留原来的半透明实色填充');
  });

  testWidgets('运行时翻转开关：搜索框两态即时互换', (tester) async {
    await pumpSettings(tester, glass: false);
    expect(find.byType(prism.LiquidGlass), findsNothing);

    kLiquidGlassEnabled.value = true;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(
      find.ancestor(
        of: searchBox(),
        matching: find.byType(prism.LiquidGlass),
      ),
      findsWidgets,
      reason: '设置页必须订阅 kLiquidGlassEnabled，否则缓存的子树不会重跑 build',
    );

    kLiquidGlassEnabled.value = false;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(prism.LiquidGlass), findsNothing);
  });

  testWidgets('搜索框不跟随列表滚动（在 ListView 之外，固定不动）', (tester) async {
    await pumpSettings(tester, glass: false);

    // 搜索框绝不能是 ListView 的后代：在列表里就会跟着一起滚走，
    // 顶栏下方那块控件就跟着位移（真机反馈「设置页搜索框应该不跟随位移」）。
    expect(
      find.ancestor(
        of: searchBox(),
        matching: find.byType(ListView),
      ),
      findsNothing,
      reason: '搜索框必须在 ListView 之外固定，否则会跟随列表滚动',
    );

    final Rect before = tester.getRect(searchBox());

    // 滚列表：搜索框纵坐标必须纹丝不动。
    final list = find.byType(ListView).first;
    await tester.drag(list, const Offset(0, -300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final Rect after = tester.getRect(searchBox());
    expect(after.top, before.top,
        reason: '列表滚动后搜索框不应位移（前 ${before.top}，后 ${after.top}）');
    expect(after.left, before.left);
  });

  testWidgets('玻璃开：搜索框是浮层（列表铺到 y=0 从它背后滚过）', (tester) async {
    await pumpSettings(tester, glass: true);

    expect(searchBox(), findsOneWidget);
    // 列表视口必须铺满整个 body：搜索胶囊背后才有内容经过，玻璃才透得出东西。
    // 若头部改回「占位」（列表在它下方才开始），胶囊背后是空白页面底，
    // 读起来就是一块实色（真机反馈「底下无法透出内容」）。
    final listTop = tester.getRect(find.byType(ListView).first).top;
    expect(listTop, 0,
        reason: '玻璃态列表视口必须铺到 y=0，头部应是浮层而非占位（实测 $listTop）');

    // 顶栏到搜索框的间距只剩搜索框自身的上边距（AppSpacing.sm = 8dp）：
    // 浮层头部内衬不含遮罩 overhang（2026-12-01 按用户要求收紧）。
    // 2× 内衬（`glassTopContentInsetWithMask`）会到 52dp，1× 会到 32dp。
    final double gap = tester.getRect(searchBox()).top -
        tester.getRect(find.byType(AppBar)).bottom;
    expect(gap, lessThanOrEqualTo(12),
        reason: '搜索框应几乎贴着栏底，只留自身边距，实测间距 $gap');
  });

  // ==================== 二级/三级页顶栏搜索按钮 ====================
  //
  // 2026-12-06：二级/三级页没有搜索框，顶栏右侧那枚「搜索设置」入口此前是
  // 裸 IconButton —— 玻璃开启时与同栏的正圆玻璃返回键风格断裂（同页其他
  // 顶栏按钮早已走 AppIconButton）。这里钉住它随玻璃开关换形态。

  /// 导航进「外观」分类二级页（分类条目是总览列表第一条 ListTile）。
  Future<void> openCategorySection(WidgetTester tester) async {
    await tester.tap(find.text('外观'));
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 顶栏「搜索设置」入口按钮（tooltip 全页唯一）。
  Finder searchEntryButton() => find.byTooltip('搜索设置');

  testWidgets('玻璃开：二级页顶栏搜索入口是正圆玻璃按钮', (tester) async {
    await pumpSettings(tester, glass: true);
    await openCategorySection(tester);

    expect(searchEntryButton(), findsOneWidget,
        reason: '二级页顶栏应渲染搜索入口（桌面布局/TV 关闭时）');
    // 按钮必须是 AppIconButton（玻璃适配层），而不是裸 IconButton
    expect(find.ancestor(
      of: searchEntryButton(),
      matching: find.byType(AppIconButton),
    ), findsOneWidget,
        reason: '搜索入口应走 AppIconButton，与返回键/预览按钮同一套玻璃语汇');
    // 玻璃面：正圆 LiquidGlass 在按钮子树里（Tooltip 命中的是包裹层，
    // 玻璃面要按 descendant 找）
    expect(
      find.descendant(
        of: searchEntryButton(),
        matching: find.byType(prism.LiquidGlass),
      ),
      findsWidgets,
      reason: '玻璃态搜索入口应带 LiquidGlass 玻璃面',
    );
  });

  testWidgets('玻璃关：二级页顶栏搜索入口回落普通 IconButton', (tester) async {
    await pumpSettings(tester, glass: false);
    await openCategorySection(tester);

    expect(searchEntryButton(), findsOneWidget);
    expect(find.byType(prism.LiquidGlass), findsNothing,
        reason: '玻璃关时二级页不应残留任何玻璃面板');
    expect(
      find.ancestor(
        of: searchEntryButton(),
        matching: find.byType(IconButton),
      ),
      findsOneWidget,
      reason: '玻璃关时搜索入口应回落普通 Material IconButton',
    );
  });

  testWidgets('运行时翻转：二级页搜索入口两态即时互换', (tester) async {
    await pumpSettings(tester, glass: false);
    await openCategorySection(tester);
    expect(find.byType(prism.LiquidGlass), findsNothing);

    kLiquidGlassEnabled.value = true;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(
      find.descendant(
        of: searchEntryButton(),
        matching: find.byType(prism.LiquidGlass),
      ),
      findsWidgets,
      reason: '翻转后搜索入口应即时带上玻璃面（顶栏在顶层 ListenableBuilder 内）',
    );

    kLiquidGlassEnabled.value = false;
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(prism.LiquidGlass), findsNothing,
        reason: '翻转回关后玻璃面应即时撤下');
    expect(searchEntryButton(), findsOneWidget,
        reason: '按钮本身始终存在，只是形态切换');
  });

  testWidgets('「最近查看」词条为纯色底、无描边的圆角标签', (tester) async {
    // 取索引里真实存在的一条，页面加载时会过滤掉已失效的 label。
    final entry = kSettingsSearchIndex.first;
    SharedPreferences.setMockInitialValues({
      'flutter.settings_desktop_mode_enabled': false,
      'recent_settings_entries': [
        '${entry.label}\u001f${entry.category}\u001f${entry.subpage}',
      ],
    });
    await pumpSettings(tester, glass: false);

    final chip = tester.widget<ActionChip>(
      find.widgetWithText(ActionChip, entry.label),
    );
    final scheme =
        Theme.of(tester.element(find.byType(ActionChip))).colorScheme;
    // 全局 chipTheme 带描边：词条必须在自身显式写死无描边与纯色底。
    expect(chip.side, BorderSide.none);
    expect(chip.backgroundColor, scheme.surfaceContainerHigh);
    expect(
      chip.shape,
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
    );
  });

  group('桌面布局搜索框显隐', registerSettingsSearchFieldVisibilityTests);
}
