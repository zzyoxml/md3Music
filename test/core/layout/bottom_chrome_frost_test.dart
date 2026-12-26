import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/layout/bottom_chrome_frost.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/widgets/glass/top_bar_frost.dart';
import 'package:md3music/widgets/glass/glass_chrome.dart';
import 'package:md3music/widgets/glass_floating_header.dart';
import 'package:md3music/widgets/scroll_aware_app_bar.dart';

/// body 探针：把当前子树读到的底部 padding 与毛玻璃作用域状态渲染成文本，
/// 验证「合并栏高度经 Scaffold 注入 MediaQuery」与「作用域覆盖页面」。
class _BodyProbe extends StatelessWidget {
  const _BodyProbe();

  @override
  Widget build(BuildContext context) {
    final double bottom = MediaQuery.paddingOf(context).bottom;
    final bool frost = BottomChromeFrostScope.of(context);
    return Center(
      child: Text(
        'bottom=$bottom frost=$frost',
        key: const Key('frost-body-probe'),
      ),
    );
  }
}

/// 常驻条替身：记录自己看到的毛玻璃作用域（真实 MiniPlayer 据此让出底色）。
class _LeadingProbe extends StatelessWidget {
  const _LeadingProbe();

  @override
  Widget build(BuildContext context) {
    final bool frost = BottomChromeFrostScope.of(context);
    return SizedBox(
      key: const Key('frost-leading'),
      height: 50.0,
      child: Center(child: Text('leading frost=$frost')),
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    kBottomChromeBlurEnabled.value = false;
  });

  tearDown(() {
    kBottomChromeBlurEnabled.value = false;
  });

  test('毛玻璃开关默认关闭，持久化默认 false 且可往返读写', () async {
    expect(kBottomChromeBlurEnabled.value, isFalse);
    final repo = SettingsRepository();
    expect(await repo.getBottomChromeBlurEnabled(), isFalse);
    await repo.setBottomChromeBlurEnabled(true);
    expect(await repo.getBottomChromeBlurEnabled(), isTrue);
    await repo.setBottomChromeBlurEnabled(false);
    expect(await repo.getBottomChromeBlurEnabled(), isFalse);
  });

  test('resolveBottomChromeFrostTint：半透明表面色，壁纸模式更透', () {
    const cs = ColorScheme.light(surface: Color(0xFFFEF7FF));
    final normal = resolveBottomChromeFrostTint(cs);
    final wallpaper =
        resolveBottomChromeFrostTint(cs, useBackgroundImage: true);
    expect(normal.r, cs.surface.r);
    expect(normal.g, cs.surface.g);
    expect(normal.b, cs.surface.b);
    expect(normal.a, closeTo(0.72, 1e-6));
    expect(wallpaper.a, closeTo(0.5, 1e-6));
    expect(wallpaper.a, lessThan(normal.a));
  });

  Widget host({
    Widget? leading,
    Widget? body,
  }) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        home: ResponsiveScaffold(
          destinations: const <NavigationDestination>[
            NavigationDestination(icon: Icon(Icons.home_outlined), label: '首页'),
            NavigationDestination(icon: Icon(Icons.search_outlined), label: '搜索'),
          ],
          railDestinations: const <NavigationRailDestination>[
            NavigationRailDestination(
              icon: Icon(Icons.home_outlined),
              label: Text('首页'),
            ),
            NavigationRailDestination(
              icon: Icon(Icons.search_outlined),
              label: Text('搜索'),
            ),
          ],
          drawerDestinations: const <NavigationDrawerDestination>[],
          selectedIndex: 0,
          onDestinationSelected: (int _) {},
          body: body ?? const _BodyProbe(),
          bottomChromeLeading: leading,
        ),
      ),
    );
  }

  void setPhoneViewportWithGestureBar(WidgetTester tester) {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.padding = const FakeViewPadding(bottom: 20);
    addTearDown(tester.view.reset);
  }

  testWidgets('毛玻璃底栏：导航栏与常驻条合并进 bottomNavigationBar 并叠 BackdropFilter', (tester) async {
    setPhoneViewportWithGestureBar(tester);
    await tester.pumpWidget(host(leading: const _LeadingProbe()));
    await tester.pumpAndSettle();

    // 底栏本体：ClipRect > BackdropFilter（真实模糊），内容含常驻条与 NavigationBar。
    expect(find.byType(BottomChromeFrostBar), findsOneWidget);
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(BackdropFilter),
        matching: find.byKey(const Key('frost-leading')),
      ),
      findsOneWidget,
      reason: '常驻 MiniPlayer 与导航栏应合并进同一条模糊栏',
    );
    expect(
      find.descendant(
        of: find.byType(BackdropFilter),
        matching: find.byType(NavigationBar),
      ),
      findsOneWidget,
    );

    // 页面内容延伸到整条栏之下（extendBody），页面与底栏同在毛玻璃作用域内。
    final Scaffold scaffold = tester.widget<Scaffold>(
      find.descendant(
        of: find.byType(ResponsiveScaffold),
        matching: find.byType(Scaffold),
      ),
    );
    expect(scaffold.extendBody, isTrue);
    expect(scaffold.bottomNavigationBar, isA<BottomChromeFrostBar>());

    // Scaffold 把合并栏实测高度（常驻条 50 + 导航栏 64 + 手势条 20 = 134）经
    // MediaQuery.padding.bottom 传给页面，列表末项据此避开整条模糊栏。
    final Text probe = tester.widget<Text>(
      find.byKey(const Key('frost-body-probe')),
    );
    expect(probe.data, 'bottom=134.0 frost=true');

    // 常驻条在作用域内：真实 MiniPlayer 据此让出自身不透明底色。
    expect(find.text('leading frost=true'), findsOneWidget);
    // 毛玻璃下导航栏自身底色透明，把背景交给整条栏的模糊 + 着色。
    final NavigationBar navBar = tester.widget<NavigationBar>(
      find.byType(NavigationBar),
    );
    expect(navBar.backgroundColor, Colors.transparent);
    expect(navBar.elevation, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未开启毛玻璃：不叠模糊、非 extendBody，原布局与底部 padding 不变', (tester) async {
    setPhoneViewportWithGestureBar(tester);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(find.byType(BottomChromeFrostBar), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);
    final Scaffold scaffold = tester.widget<Scaffold>(
      find.descendant(
        of: find.byType(ResponsiveScaffold),
        matching: find.byType(Scaffold),
      ),
    );
    expect(scaffold.extendBody, isFalse);
    expect(scaffold.bottomNavigationBar, isNot(isA<BottomChromeFrostBar>()));
    // 普通底栏在场时 Scaffold 移除 body 底部 padding（与改造前一致）。
    final Text probe = tester.widget<Text>(
      find.byKey(const Key('frost-body-probe')),
    );
    expect(probe.data, 'bottom=0.0 frost=false');
    final NavigationBar navBar = tester.widget<NavigationBar>(
      find.byType(NavigationBar),
    );
    expect(navBar.backgroundColor, isNull);
    expect(navBar.elevation, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏命中 rail：毛玻璃不介入，常驻条回落为页面下方独立一条', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1000, 500);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(leading: const _LeadingProbe()));
    await tester.pumpAndSettle();

    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byType(BottomChromeFrostBar), findsNothing);
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byKey(const Key('frost-leading')), findsOneWidget);
    expect(
      find.text('leading frost=false'),
      findsOneWidget,
      reason: 'rail 回落形态不启用模糊，常驻条保持原底色',
    );
    // 回落排列：常驻条在 rail 内容区下方、不叠在页面之上。
    final Rect leadingRect =
        tester.getRect(find.byKey(const Key('frost-leading')));
    expect(leadingRect.bottom, 500.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('glassBottomContentInset：毛玻璃作用域内消费 Scaffold 注入的栏高', (tester) async {
    double? inside;
    double? outside;
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            Builder(
              builder: (BuildContext context) {
                outside = glassBottomContentInset(context, min: 12);
                return const SizedBox(height: 10);
              },
            ),
            BottomChromeFrostScope(
              active: true,
              child: MediaQuery(
                data: const MediaQueryData(
                  padding: EdgeInsets.only(bottom: 134),
                ),
                child: Builder(
                  builder: (BuildContext context) {
                    inside = glassBottomContentInset(context, min: 12);
                    return const SizedBox(height: 10);
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
    expect(outside, 12.0);
    expect(inside, 134.0);
  });

  group('毛玻璃顶栏', () {
    testWidgets('Scope 生效：顶栏浮动，顶部内衬 = 状态栏 + 工具栏（+ 页签条高）', (
      tester,
    ) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              padding: EdgeInsets.only(top: 24),
              viewPadding: EdgeInsets.only(top: 24),
            ),
            child: BottomChromeFrostScope(
              active: true,
              child: Builder(
                builder: (BuildContext context) {
                  ctx = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      expect(frostAppBarFloats(ctx), isTrue);
      expect(appBarFloats(ctx), isTrue);
      expect(glassTopContentInset(ctx), 24 + kToolbarHeight);
      expect(
        glassTopContentInset(ctx, bottomBarHeight: 48),
        24 + kToolbarHeight + 48,
      );
      // 毛玻璃没有液态玻璃的 alpha 遮罩 overhang：WithMask 与 Inset 同值。
      expect(glassTopContentInsetWithMask(ctx), glassTopContentInset(ctx));
    });

    testWidgets('Scaffold body 内：removePadding 清掉 viewPadding.top 后仍返回整条顶栏高度', (
      tester,
    ) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              padding: EdgeInsets.only(top: 24),
              viewPadding: EdgeInsets.only(top: 24),
            ),
            child: BottomChromeFrostScope(
              active: true,
              child: Scaffold(
                extendBodyBehindAppBar: true,
                appBar: AppBar(title: const Text('顶栏')),
                body: Builder(
                  builder: (BuildContext context) {
                    ctx = context;
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),
          ),
        ),
      );
      // body 内 viewPadding.top 被 Scaffold 的 removePadding 归零，不能再靠它加
      // 工具栏高度；应直接落在 Scaffold 注入的完整 AppBar 高度（状态栏 + 工具栏）。
      expect(MediaQuery.viewPaddingOf(ctx).top, 0);
      expect(glassTopContentInset(ctx), 24 + kToolbarHeight);
    });

    testWidgets('Scope 未生效：顶栏不浮动、内衬为 0', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              padding: EdgeInsets.only(top: 24),
              viewPadding: EdgeInsets.only(top: 24),
            ),
            child: BottomChromeFrostScope(
              active: false,
              child: Builder(
                builder: (BuildContext context) {
                  ctx = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      expect(frostAppBarFloats(ctx), isFalse);
      expect(appBarFloats(ctx), isFalse);
      expect(glassTopContentInset(ctx), 0);
      expect(glassTopContentInsetWithMask(ctx), 0);
    });

    testWidgets('TopBarFrostLayer：不在 GlassChromeHost 内时常显模糊层，松约束下铺满', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            // Stack 默认 StackFit.loose：子级只拿到 0..320 × 0..80 的松约束，
            // 与 AppBar.flexibleSpace 实际拿到的约束形态一致（此前 ColoredBox
            // 没有子级会缩成 0×0，整层不可见）。
            child: SizedBox(
              width: 320,
              height: 80,
              child: Stack(
                children: const [TopBarFrostLayer()],
              ),
            ),
          ),
        ),
      );
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(tester.getSize(find.byType(TopBarFrostLayer)), const Size(320, 80));
      expect(tester.getSize(find.byType(BackdropFilter)), const Size(320, 80));
      final ColoredBox box = tester.widget<ColoredBox>(
        find.descendant(
          of: find.byType(TopBarFrostLayer),
          matching: find.byType(ColoredBox),
        ),
      );
      expect(box.color.a, closeTo(0.72, 1e-6));
      expect(tester.takeException(), isNull);
    });

    testWidgets('ScrollAwareAppBar：毛玻璃态透明栏体，模糊层常驻不随滚动 / 回顶淡出', (
      tester,
    ) async {
      final ScrollController controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(
            home: BottomChromeFrostScope(
              active: true,
              child: Builder(
                builder: (BuildContext context) => Scaffold(
                  extendBodyBehindAppBar: appBarFloats(context),
                  appBar: ScrollAwareAppBar(
                    title: '毛玻璃顶栏',
                    scrollController: controller,
                  ),
                  body: ListView.builder(
                    controller: controller,
                    itemCount: 40,
                    itemBuilder: (_, int index) => SizedBox(
                      height: 100,
                      child: Text('row-$index'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final AppBar appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.elevation, 0);
      expect(appBar.scrolledUnderElevation, 0);
      expect(appBar.backgroundColor, Colors.transparent);
      expect(appBar.surfaceTintColor, Colors.transparent);
      expect(find.byType(TopBarFrostLayer), findsOneWidget);
      // 毛玻璃栏常显：停在顶部也直接挂着 BackdropFilter（不能像液态玻璃那样
      // 淡出成透明，否则搜索框 / 按钮会裸浮在列表内容上）。
      expect(find.byType(BackdropFilter), findsOneWidget);
      // 模糊层必须铺满整条顶栏（不能是 0×0 的空层）。
      final Size frostSize = tester.getSize(find.byType(TopBarFrostLayer));
      expect(frostSize.width, 800);
      expect(frostSize.height, greaterThanOrEqualTo(kToolbarHeight));
      expect(tester.getSize(find.byType(BackdropFilter)).height, frostSize.height);

      await tester.drag(find.byType(ListView), const Offset(0, -120));
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);

      controller.jumpTo(0);
      await tester.pump();
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('glassAppBar：毛玻璃态返回裸 AppBar + 常驻模糊层，不挂 GlassChromeHost', (
      tester,
    ) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(
            home: BottomChromeFrostScope(
              active: true,
              child: Builder(
                builder: (BuildContext context) => Scaffold(
                  extendBodyBehindAppBar: appBarFloats(context),
                  appBar: glassAppBar(context, title: const Text('毛玻璃')),
                  body: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(GlassChromeHost), findsNothing);
      expect(find.byType(TopBarFrostLayer), findsOneWidget);
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('GlassFloatingHeader：毛玻璃态浮层头部铺全宽模糊托底栏', (
      tester,
    ) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(
            home: BottomChromeFrostScope(
              active: true,
              child: Center(
                child: SizedBox(
                  width: 400,
                  height: 600,
                  child: GlassFloatingHeader(
                    topInset: 24,
                    header: const SizedBox(
                      height: 40,
                      child: Center(child: Text('筛选区')),
                    ),
                    child: ListView(
                      children: const [
                        SizedBox(height: 100, child: Text('row-0')),
                        SizedBox(height: 100, child: Text('row-1')),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(GlassFloatingHeader), findsOneWidget);
      final Finder barFinder = find.descendant(
        of: find.byType(GlassFloatingHeader),
        matching: find.byType(BottomChromeFrostBar),
      );
      expect(barFinder, findsOneWidget);
      final Rect barRect = tester.getRect(barFinder);
      final Rect headerRect = tester.getRect(find.byType(GlassFloatingHeader));
      expect(barRect.width, 400, reason: '托底栏必须全宽，不能只包住搜索框 / 按钮');
      expect(barRect.left, headerRect.left);
      expect(barRect.height, 40);
      expect(tester.getRect(find.text('筛选区')).center.dy, 24 + 20);
      expect(tester.getRect(find.byType(ListView)).top, headerRect.top);
      expect(tester.takeException(), isNull);
    });
  });
}