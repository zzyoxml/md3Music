// 封面流页液态玻璃顶栏回归钉。
//
// 封面流是可选 tab，结构与其它页不同：
// - 竖屏用 ScrollAwareAppBar（玻璃态透明 + alpha 遮罩），但此前 body 没有
//   extendBodyBehindAppBar → 栏后没有内容可采样，玻璃顶栏看着就是一条纯色；
// - 横屏沉浸态没有顶栏，返回键是一枚裸 IconButton，在玻璃页面上很突兀。
//
// 钉四件事：
// 1. 竖屏玻璃开：body 延伸到栏下（卡片/壁纸能从栏后透出）+ 顶栏带遮罩；
// 2. 竖屏玻璃关：逐像素回落（body 不在栏下、无遮罩）；
// 3. 横屏玻璃开：返回键换成正圆玻璃钮；玻璃关：仍是裸 IconButton；
// 4. 运行时翻转开关：两态即时互换（缺 ListenableBuilder 时必失败）。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/modules/coverflow/coverflow_page.dart';
import 'package:md3music/modules/coverflow/coverflow_source.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:md3music/widgets/scroll_aware_app_bar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    KugouApiClient.markServerStartFailed(KugouApiClient.markServerStarting());
    SharedPreferences.setMockInitialValues({});
    kCoverFlowIndex = 0;
    kCoverFlowSource.value = CoverFlowSource.daily;
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kCoverFlowSource.value = CoverFlowSource.daily;
    kCoverFlowIndex = 0;
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    required bool glass,
    required Size viewport,
  }) async {
    kLiquidGlassEnabled.value = glass;
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>(
            create: (_) => KugouProvider(registerDeviceOnStart: false),
          ),
          ChangeNotifierProvider<PlayerProvider>(create: (_) => PlayerProvider()),
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ChangeNotifierProvider<TabConfigProvider>(
            create: (_) => TabConfigProvider(),
          ),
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
          home: const CoverFlowPage(),
        ),
      ),
    );
    // 玻璃件含持续动效，pumpAndSettle 会超时；有界帧泵代替。
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  const portrait = Size(400, 800);
  const landscape = Size(800, 400);

  group('竖屏', () {
    testWidgets('玻璃开：body 延伸到栏下 + 顶栏带遮罩', (tester) async {
      await pumpPage(tester, glass: true, viewport: portrait);

      expect(find.byType(ScrollAwareAppBar), findsOneWidget);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.extendBodyBehindAppBar, isTrue,
          reason: 'body 不延伸到栏下，玻璃顶栏背后就没有内容可采样');
      expect(find.byType(GlassTopMask), findsOneWidget);
    });

    testWidgets('玻璃关：逐像素回落', (tester) async {
      await pumpPage(tester, glass: false, viewport: portrait);

      expect(find.byType(ScrollAwareAppBar), findsOneWidget);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.extendBodyBehindAppBar, isFalse);
      expect(find.byType(GlassTopMask), findsNothing);
    });

    testWidgets('玻璃开：右上角数据源按钮走正圆玻璃钮', (tester) async {
      await pumpPage(tester, glass: true, viewport: portrait);

      final dropdown = find.byKey(const ValueKey('coverflow-source-dropdown'));
      expect(dropdown, findsOneWidget);
      expect(
        find.descendant(
          of: dropdown,
          matching: find.byType(prism.LiquidGlass),
        ),
        findsOneWidget,
        reason: '玻璃态数据源按钮必须是正圆玻璃 AppIconButton，不能是实色控件',
      );
      expect(
        find.descendant(
          of: dropdown,
          matching: find.byIcon(Icons.auto_awesome_motion),
        ),
        findsOneWidget,
      );
    });

    testWidgets('运行时翻转开关：两态即时互换', (tester) async {
      await pumpPage(tester, glass: false, viewport: portrait);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).extendBodyBehindAppBar,
        isFalse,
      );

      kLiquidGlassEnabled.value = true;
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).extendBodyBehindAppBar,
        isTrue,
        reason: '页面必须订阅 kLiquidGlassEnabled，否则缓存子树不会重跑 build',
      );

      kLiquidGlassEnabled.value = false;
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).extendBodyBehindAppBar,
        isFalse,
      );
    });
  });

  group('横屏沉浸态', () {
    testWidgets('玻璃开：返回键是正圆玻璃钮', (tester) async {
      await pumpPage(tester, glass: true, viewport: landscape);

      // 沉浸态无顶栏
      expect(find.byType(ScrollAwareAppBar), findsNothing);
      expect(find.byType(AppBackButton), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBackButton),
          matching: find.byType(prism.LiquidGlass),
        ),
        findsOneWidget,
      );
    });

    testWidgets('玻璃关返回键仍是裸 IconButton，可点击', (tester) async {
      var backCount = 0;
      kLiquidGlassEnabled.value = false;
      tester.view.physicalSize = landscape;
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<KugouProvider>(
              create: (_) => KugouProvider(registerDeviceOnStart: false),
            ),
            ChangeNotifierProvider<PlayerProvider>(create: (_) => PlayerProvider()),
            ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
            ChangeNotifierProvider<TabConfigProvider>(
              create: (_) => TabConfigProvider(),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: const [GlassUiLocalizations.delegate],
            home: CoverFlowPage(onBack: () => backCount++),
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }

      expect(find.byType(AppBackButton), findsNothing);
      expect(find.byKey(const ValueKey('coverflow-back')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('coverflow-back')));
      await tester.pump();
      expect(backCount, 1, reason: '返回回调必须仍可触发');
    });
  });
}
