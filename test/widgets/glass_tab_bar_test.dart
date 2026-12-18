import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/widgets/glass/glass_tab_bar.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

/// 显式 controller 形态（library / favorites / ip / blacklist 等页）。
Widget _explicitHost() {
  return MaterialApp(
    localizationsDelegates: const [GlassUiLocalizations.delegate],
    builder: (context, child) => ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => GlassLayer(
        enabled: kLiquidGlassEnabled.value,
        tier: GlassTier.standard,
        child: child!,
      ),
    ),
    home: const _ExplicitPage(),
  );
}

class _ExplicitPage extends StatefulWidget {
  const _ExplicitPage();

  @override
  State<_ExplicitPage> createState() => _ExplicitPageState();
}

class _ExplicitPageState extends State<_ExplicitPage>
    with SingleTickerProviderStateMixin {
  late final TabController _controller = TabController(length: 3, vsync: this);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        bottom: GlassTabBar(
          labels: const ['曲目', '专辑', '艺术家'],
          selectedIndex: _controller.index,
          // 页面自身不订阅 controller：横滑时不会 setState，
          // 指示器只能靠组件跟着 controller 的动画值走。
          indexAnimation: _controller.animation,
          indexOf: () => _controller.index,
          onSelect: (index) => setState(() => _controller.animateTo(index)),
          materialBuilder: () => TabBar(
            controller: _controller,
            tabs: const [
              Tab(text: '曲目'),
              Tab(text: '专辑'),
              Tab(text: '艺术家'),
            ],
          ),
        ),
      ),
      body: TabBarView(
        controller: _controller,
        children: const [
          Center(child: Text('页1')),
          Center(child: Text('页2')),
          Center(child: Text('页3')),
        ],
      ),
    );
  }
}

/// DefaultTabController 形态（import_playlist_page）。
Widget _defaultHost() {
  return MaterialApp(
    localizationsDelegates: const [GlassUiLocalizations.delegate],
    builder: (context, child) => ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => GlassLayer(
        enabled: kLiquidGlassEnabled.value,
        tier: GlassTier.standard,
        child: child!,
      ),
    ),
    home: DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          bottom: GlassTabBar(
            labels: const ['链接导入', '截图导入'],
            materialBuilder: () => const TabBar(
              tabs: [Tab(text: '链接导入'), Tab(text: '截图导入')],
            ),
          ),
        ),
        body: const TabBarView(
          children: [Center(child: Text('A页')), Center(child: Text('B页'))],
        ),
      ),
    ),
  );
}

/// 稳定的分帧推进：玻璃 Dock 的弹簧与 PageView 吸附都有行程，
/// `pumpAndSettle` 在液态玻璃下容易一直有帧，这里固定推 1.2s。
Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 60; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// 玻璃 Dock 当前驱动下标。
int _dockIndex(WidgetTester tester) =>
    tester
        .widget<prism.NavigationDock>(find.byType(prism.NavigationDock))
        .selectedIndex;

void main() {
  tearDown(() => kLiquidGlassEnabled.value = false);

  testWidgets('玻璃关（显式 controller）：回落原 Material TabBar', (tester) async {
    kLiquidGlassEnabled.value = false;
    await tester.pumpWidget(_explicitHost());
    await tester.pumpAndSettle();

    expect(find.byType(TabBar), findsOneWidget);
    expect(find.byType(prism.NavigationDock), findsNothing);
  });

  testWidgets('玻璃开（显式 controller）：换 Dock 且点击切页', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_explicitHost());
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(find.byType(prism.NavigationDock), findsOneWidget);
    expect(find.byType(TabBar), findsNothing);

    await tester.tap(find.text('专辑'));
    // 点按的 animateTo 还在跑（约 300ms）：Dock 在按压时已把镜头送向目标，
    // 指示器不能按动画中途的下标被拉回上一页。
    await tester.pump(const Duration(milliseconds: 40));
    expect(_dockIndex(tester), 1, reason: '点按后指示器应立刻跟到目标，不能中途回弹');
    await _pumpFrames(tester);
    expect(find.text('页2'), findsOneWidget);
    expect(_dockIndex(tester), 1);
  });

  testWidgets('玻璃开（显式 controller）：左右横滑切页后指示器跟随', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_explicitHost());
    await _pumpFrames(tester);

    expect(_dockIndex(tester), 0);

    // 该宿主没有订阅 controller：横滑时只有 TabController 自己变化，
    // 指示器必须由 GlassTabBar 内部同步，否则本用例失败。
    await tester.fling(find.byType(TabBarView), const Offset(-400, 0), 1200);
    await _pumpFrames(tester);

    expect(_dockIndex(tester), 1, reason: '横滑到第 2 页后 Dock 指示器应跟到 1');

    await tester.fling(find.byType(TabBarView), const Offset(400, 0), 1200);
    await _pumpFrames(tester);

    expect(_dockIndex(tester), 0, reason: '再横滑回第 1 页后 Dock 指示器应回到 0');
  });

  testWidgets('玻璃开（显式 controller）：横滑过半页即时切到相邻页签', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_explicitHost());
    await _pumpFrames(tester);

    expect(_dockIndex(tester), 0);

    // 按住不放，只把页面拖过半页：不需要松手，指示器就先跟过去。
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byType(TabBarView)),
    );
    await gesture.moveBy(const Offset(-450, 0));
    await tester.pump();
    expect(_dockIndex(tester), 1, reason: '横滑过半页指示器应即时切到下一页签');
    await gesture.up();
    await _pumpFrames(tester);
    expect(_dockIndex(tester), 1, reason: '松手落定后仍应停在下一页签');
  });

  testWidgets('玻璃关（DefaultTabController）：回落原 TabBar', (tester) async {
    kLiquidGlassEnabled.value = false;
    await tester.pumpWidget(_defaultHost());
    await tester.pumpAndSettle();

    expect(find.byType(TabBar), findsOneWidget);
    expect(find.byType(prism.NavigationDock), findsNothing);
  });

  testWidgets('玻璃开（DefaultTabController）：换 Dock 且点击切页', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_defaultHost());
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(find.byType(prism.NavigationDock), findsOneWidget);
    expect(find.text('A页'), findsOneWidget);

    await tester.tap(find.text('截图导入'));
    await tester.pump(const Duration(milliseconds: 40));
    expect(_dockIndex(tester), 1, reason: '点按后指示器应立刻跟到目标，不能中途回弹');
    await _pumpFrames(tester);
    expect(find.text('B页'), findsOneWidget);
    expect(_dockIndex(tester), 1);
  });

  testWidgets('玻璃开（DefaultTabController）：左右横滑切页后指示器跟随', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_defaultHost());
    await _pumpFrames(tester);

    expect(_dockIndex(tester), 0);

    await tester.fling(find.byType(TabBarView), const Offset(-400, 0), 1200);
    await _pumpFrames(tester);

    expect(_dockIndex(tester), 1, reason: '横滑到第 2 页后 Dock 指示器应跟到 1');
  });

  /// 角标必须骑在**自己那一格图标**的右下角。
  ///
  /// 两种形态都要成立：项数 ≥ 5 时药丸铺满整宽，项数 < 5 时 prism 会把药丸
  /// 收紧到 `count × 86 + 16` 并居中（2 项 = 188）。后者是按「屏宽铺满」推算
  /// 角标时的经典翻车点——角标整体左移，落到左边那格图标上（真机反馈
  /// 「数字的位置不对」）。故两种形态共用同一组断言。
  void expectBadgesRideIcons(
    WidgetTester tester, {
    required Map<int, String> badges,
  }) {
    // prism 的 GlyphIcon 未公开导出，按 runtimeType 名取图标 RenderBox。
    final icons = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == 'GlyphIcon',
    );
    // 角标胶囊（文字的父 RenderBox 链上第一个带 decoration 的盒）。
    Rect badgeRectOf(String label) {
      final RenderBox text =
          tester.renderObject<RenderBox>(find.text(label).first);
      RenderObject? ro = text.parent;
      while (ro != null && ro is! RenderBox) {
        ro = ro.parent;
      }
      final RenderBox box = ro as RenderBox;
      return box.localToGlobal(Offset.zero) & box.size;
    }

    for (final entry in badges.entries) {
      final RenderBox icon = tester.renderObject(icons.at(entry.key));
      final Rect iconRect = icon.localToGlobal(Offset.zero) & icon.size;
      final Rect badge = badgeRectOf(entry.value);
      final String label = entry.value;
      // 水平：中心落在图标右缘内侧一点（半压半出），且不能漂到相邻图标上。
      expect(badge.center.dx, greaterThan(iconRect.center.dx),
          reason: '$label 角标应偏图标右侧');
      expect(badge.center.dx, lessThan(iconRect.right),
          reason: '$label 角标中心应在图标右缘内侧（半压半出）');
      // 垂直：搭在图标下缘附近——上缘在图标内，下缘微微探出。
      expect(badge.top, lessThan(iconRect.bottom),
          reason: '$label 角标上缘应压在图标内');
      expect(badge.bottom, greaterThan(iconRect.bottom),
          reason: '$label 角标下缘应微探出图标');
    }
  }

  for (final (name, labels, badges) in [
    (
      '5 项铺满整宽',
      const ['曲目', '专辑', '艺术家', '文件夹', '收藏'],
      const {0: '12', 3: '8'},
    ),
    // 2 项：药丸被 prism 收紧并居中（历史 / 排行 / 已购三页的真实形态）
    ('2 项药丸收窄居中', const ['最近一周', '全部累计'], const {0: '7', 1: '23'}),
  ]) {
    testWidgets('角标骑在图标右下角（$name）', (tester) async {
      kLiquidGlassEnabled.value = true;
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: const [GlassUiLocalizations.delegate],
        builder: (context, child) => GlassLayer(
          enabled: true,
          tier: GlassTier.standard,
          child: child!,
        ),
        home: Scaffold(
          appBar: AppBar(
            bottom: GlassTabBar(
              labels: labels,
              selectedIndex: 0,
              badges: badges,
              materialBuilder: () => const SizedBox(height: kTextTabBarHeight),
            ),
          ),
          body: const SizedBox.shrink(),
        ),
      ));
      await _pumpFrames(tester);

      expectBadgesRideIcons(tester, badges: badges);
    });
  }
}
