// 「顶部玻璃 UI 随滚动显隐」的回归钉。
//
// 需求：很多页面停在最顶部时顶栏背后没有内容，此时不该显示 alpha 遮罩，顶栏
// 按钮也不该有玻璃底；页面开始滑动、离开顶部后再淡入，滚回顶部再淡出。
//
// 这里钉四件事：
// 1. 顶部：遮罩淡入层与按钮玻璃面透明度为 0，但图标仍在、仍可点；
// 2. 离开顶部 8dp 后两者淡入到 1，且 AppBar 高度 / 按钮尺寸全程不变；
// 3. 回滞：1dp / 8dp 之间不翻转（纯函数边界 + 页面级）；
// 4. 玻璃关 / `GlassAppBarChrome.always` / 无 Scope 三种情况都回落「常显」。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/widgets/glass/glass_chrome.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:md3music/widgets/scroll_aware_app_bar.dart';

/// 玻璃件含持续动效，`pumpAndSettle` 会超时；有界帧泵代替。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 20}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// 遮罩那一层：`GlassChromeFade` 内部的淡入层。
///
/// 不能直接按「GlassTopMask 的祖先 FadeTransition」找：路由转场本身也有
/// FadeTransition，会一次命中好几层。
///
/// `GlassChromeFade` 在拿不到 Scope（`chrome: always` / 玻璃关）时原样返回
/// child，没有淡入层 —— 那种情况下遮罩本来就是常显的满值。
double _maskPresence(WidgetTester tester) {
  expect(find.byType(GlassTopMask), findsOneWidget);
  final fade = find.descendant(
    of: find.byType(GlassChromeFade),
    matching: find.byType(FadeTransition),
  );
  if (fade.evaluate().isEmpty) return 1;
  expect(fade, findsOneWidget, reason: '玻璃态遮罩必须被 GlassChromeFade 包住');
  return tester.widget<FadeTransition>(fade).opacity.value;
}

/// 顶栏按钮的玻璃面：`AppIconButton` 里的 `LiquidGlassFade`。
///
/// 没有淡入层（不在顶栏 Scope 内）时视为常显。
double _buttonPresence(WidgetTester tester) {
  final fade = find.descendant(
    of: find.byType(AppIconButton),
    matching: find.byType(prism.LiquidGlassFade),
  );
  if (fade.evaluate().isEmpty) return 1;
  expect(fade, findsWidgets, reason: '顶栏按钮的玻璃底必须被 LiquidGlassFade 包住');
  return tester.widget<prism.LiquidGlassFade>(fade.first).opacity.value;
}

/// 页面宿主：真实 Scaffold（提供 ScrollNotificationObserver）+ 玻璃宿主层。
Widget _page({
  required ListView body,
  required PreferredSizeWidget Function(BuildContext context) appBarOf,
}) {
  return MultiProvider(
    providers: [ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider())],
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
      home: Builder(
        // 页面必须**自己**订阅开关：`GlassLayer` 只换宿主 Scope，缓存的页面
        // 子树不会重跑 build（全仓同一条教训），否则翻转后顶栏停在旧态。
        builder: (context) => ListenableBuilder(
          listenable: kLiquidGlassEnabled,
          builder: (context, _) => Scaffold(
            extendBodyBehindAppBar: glassAppBarFloats(),
            appBar: appBarOf(context),
            body: body,
          ),
        ),
      ),
    ),
  );
}

/// 长列表：40 项 × 100dp，保证能滚出 8dp 以上。
ListView _longList(ScrollController controller) => ListView.builder(
  controller: controller,
  itemCount: 40,
  itemBuilder: (_, index) => SizedBox(
    height: 100,
    child: Text('row-$index'),
  ),
);

void main() {
  tearDown(() {
    kLiquidGlassEnabled.value = false;
  });

  group('回滞纯函数', () {
    test('隐藏态要走到 8dp 才显示，显示态要回到 1dp 内才隐藏', () {
      // 隐藏态：< 8 保持隐藏（含 1.1 / 7.9），>= 8 显示。
      expect(
        resolveGlassChromeVisible(visible: false, extentBefore: 0),
        isFalse,
      );
      expect(
        resolveGlassChromeVisible(visible: false, extentBefore: 1.1),
        isFalse,
      );
      expect(
        resolveGlassChromeVisible(visible: false, extentBefore: 7.9),
        isFalse,
      );
      expect(
        resolveGlassChromeVisible(visible: false, extentBefore: 8),
        isTrue,
      );
      // 显示态：> 1 保持显示（含 1.1 / 7.9），<= 1 隐藏。
      expect(
        resolveGlassChromeVisible(visible: true, extentBefore: 7.9),
        isTrue,
      );
      expect(
        resolveGlassChromeVisible(visible: true, extentBefore: 1.1),
        isTrue,
      );
      expect(
        resolveGlassChromeVisible(visible: true, extentBefore: 1),
        isFalse,
      );
      expect(
        resolveGlassChromeVisible(visible: true, extentBefore: 0),
        isFalse,
      );
    });

    test('非有限值不翻转状态', () {
      expect(
        resolveGlassChromeVisible(visible: true, extentBefore: double.infinity),
        isTrue,
      );
      expect(
        resolveGlassChromeVisible(visible: false, extentBefore: double.nan),
        isFalse,
      );
    });
  });

  group('glassAppBar + Scaffold', () {
    testWidgets('顶部：遮罩与按钮玻璃底为 0，图标仍在', (tester) async {
      kLiquidGlassEnabled.value = true;
      final controller = ScrollController();
      addTearDown(controller.dispose);
      var tapped = 0;

      await tester.pumpWidget(
        _page(
          body: _longList(controller),
          appBarOf: (context) => glassAppBar(
            context,
            leading: AppIconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () => tapped++,
              tooltip: '返回',
            ),
            title: const Text('听歌排行'),
          ),
        ),
      );
      await _pumpFrames(tester);

      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(_maskPresence(tester), 0,
          reason: '停在最顶部、栏后没有内容：遮罩不该显示');
      expect(_buttonPresence(tester), 0,
          reason: '到顶部时顶栏按钮只留图标，玻璃底隐去');
      // 图标本体仍在（淡的只是玻璃那一层），且仍可点击。
      expect(find.byIcon(Icons.arrow_back), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back));
      expect(tapped, 1, reason: '隐去玻璃底不能影响可点性');
    });

    testWidgets('离开顶部 8dp 后淡入，AppBar 高度与按钮尺寸零变化', (tester) async {
      kLiquidGlassEnabled.value = true;
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _page(
          body: _longList(controller),
          appBarOf: (context) => glassAppBar(
            context,
            title: const Text('听歌排行'),
            actions: [
              AppIconButton(
                icon: const Icon(Icons.play_arrow),
                onPressed: () {},
                tooltip: '播放全部',
              ),
            ],
          ),
        ),
      );
      await _pumpFrames(tester);

      final double appBarHeight = tester.getSize(find.byType(AppBar)).height;
      final Size buttonSize = tester.getSize(find.byType(AppIconButton));

      controller.jumpTo(200);
      await _pumpFrames(tester);

      expect(_maskPresence(tester), 1);
      expect(_buttonPresence(tester), 1);
      expect(tester.getSize(find.byType(AppBar)).height, appBarHeight,
          reason: '显隐只作用于绘制，顶栏高度必须不变（否则首屏内容会跳）');
      expect(tester.getSize(find.byType(AppIconButton)), buttonSize);

      controller.jumpTo(0);
      await _pumpFrames(tester);

      expect(_maskPresence(tester), 0, reason: '滚回顶部要淡出');
      expect(_buttonPresence(tester), 0);
    });

    testWidgets('回滞：4dp 处保持原态不抖动', (tester) async {
      kLiquidGlassEnabled.value = true;
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _page(
          body: _longList(controller),
          appBarOf: (context) => glassAppBar(
            context,
            title: const Text('听歌排行'),
          ),
        ),
      );
      await _pumpFrames(tester);

      // 隐藏态停在 4dp（回滞带内）→ 仍隐藏。
      controller.jumpTo(4);
      await _pumpFrames(tester);
      expect(_maskPresence(tester), 0);

      // 越过 8dp 显示，再回到 4dp → 仍显示（不翻转）。
      controller.jumpTo(20);
      await _pumpFrames(tester);
      expect(_maskPresence(tester), 1);
      controller.jumpTo(4);
      await _pumpFrames(tester);
      expect(_maskPresence(tester), 1,
          reason: '1..8dp 是回滞带，显示态不应在此区间内淡出');
    });

    testWidgets('chrome: always 时顶部也显示遮罩', (tester) async {
      kLiquidGlassEnabled.value = true;
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _page(
          body: _longList(controller),
          appBarOf: (context) => glassAppBar(
            context,
            title: const Text('年度总结'),
            chrome: GlassAppBarChrome.always,
          ),
        ),
      );
      await _pumpFrames(tester);

      expect(find.byType(GlassChromeHost), findsNothing,
          reason: '恒显示不挂驱动器，逐像素等于改造前');
      expect(_maskPresence(tester), 1);
    });

    testWidgets('玻璃关：无遮罩、无淡入层，回落 Material', (tester) async {
      kLiquidGlassEnabled.value = false;
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _page(
          body: _longList(controller),
          appBarOf: (context) => glassAppBar(
            context,
            title: const Text('听歌排行'),
            actions: [
              AppIconButton(
                icon: const Icon(Icons.play_arrow),
                onPressed: () {},
              ),
            ],
          ),
        ),
      );
      await _pumpFrames(tester);

      expect(find.byType(GlassTopMask), findsNothing);
      expect(find.byType(GlassChromeHost), findsNothing);
      expect(find.byType(prism.LiquidGlassFade), findsNothing);
      expect(find.byType(IconButton), findsOneWidget);
    });

    testWidgets('运行时翻转开关：两态互换', (tester) async {
      kLiquidGlassEnabled.value = false;
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _page(
          body: _longList(controller),
          appBarOf: (context) => glassAppBar(
            context,
            title: const Text('听歌排行'),
          ),
        ),
      );
      await _pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsNothing);

      kLiquidGlassEnabled.value = true;
      await _pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(_maskPresence(tester), 0, reason: '开启后从「停在顶部」起步');

      kLiquidGlassEnabled.value = false;
      await _pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsNothing);
    });
  });

  group('ScrollAwareAppBar', () {
    testWidgets('顶部隐藏遮罩，滚动后淡入', (tester) async {
      kLiquidGlassEnabled.value = true;
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _page(
          body: _longList(controller),
          appBarOf: (context) => ScrollAwareAppBar(
            title: '发现',
            scrollController: controller,
            opaque: true,
            actions: [
              AppIconButton(icon: const Icon(Icons.search), onPressed: () {}),
            ],
          ),
        ),
      );
      await _pumpFrames(tester);

      expect(_maskPresence(tester), 0);
      expect(_buttonPresence(tester), 0);

      controller.jumpTo(120);
      await _pumpFrames(tester);
      expect(_maskPresence(tester), 1);
      expect(_buttonPresence(tester), 1);
    });
  });

  testWidgets('没有 GlassChromeScope（弹层 / body 内按钮）时玻璃常显', (tester) async {
    kLiquidGlassEnabled.value = true;
    var tapped = 0;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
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
          home: Scaffold(
            body: Center(
              child: AppIconButton(
                icon: const Icon(Icons.sort),
                onPressed: () => tapped++,
              ),
            ),
          ),
        ),
      ),
    );
    await _pumpFrames(tester);

    expect(find.byType(prism.LiquidGlassFade), findsNothing,
        reason: '不在顶栏里的按钮不该被淡出');
    expect(find.byType(prism.LiquidGlass), findsWidgets);
    await tester.tap(find.byIcon(Icons.sort));
    expect(tapped, 1);
  });
}
