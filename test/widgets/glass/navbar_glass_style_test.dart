import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/widgets/glass/glass_tab_bar.dart';

/// 导航栏（底部 Dock + 页签条）的玻璃样式跟随自定义档参数。
///
/// 回归背景：导航栏用 prism `NavigationDock`，库内原本硬编码 pill 预设，
/// 自定义档参数只经 glassPillStyleOf 下发给按钮/卡片，导航栏读不到。
/// 本文件钉住「三个调用点都传 style 且订阅 overrides」。

const _kCustom = GlassStyleOverrides(
  blur: 12,
  haze: 0.31,
  hazeBlur: 22,
  refraction: 77,
  bevel: 15,
  dispersion: 6,
  rim: 0.62,
  saturation: 2.4,
  brightness: 1.25,
);

/// 取出所有 prism 玻璃面板的 style，按「体块（pill/lens）优先」排序：
/// Dock 主体是最外层那块 `_DockSurface`，其 style 即为导航栏样式。
List<prism.LiquidGlassStyle> _glassStyles(WidgetTester tester) => tester
    .widgetList<prism.LiquidGlass>(find.byType(prism.LiquidGlass))
    .map((w) => w.style)
    .toList();

void _expectPanelsFollow(List<prism.LiquidGlassStyle> styles) {
  expect(styles, isNotEmpty, reason: '应至少有一块玻璃面板');
  final body = styles.firstWhere(
    (s) => s.haze == _kCustom.haze && s.refraction == _kCustom.refraction,
    orElse: () => throw TestFailure(
      '未找到跟随自定义参数的导航栏玻璃面板：'
      '${styles.map((s) => 'haze=${s.haze},refraction=${s.refraction}').join(' | ')}',
    ),
  );
  expect(body.blur, _kCustom.blur);
  expect(body.hazeBlur, _kCustom.hazeBlur);
  expect(body.bevel, _kCustom.bevel);
  expect(body.dispersion, _kCustom.dispersion);
  expect(body.rim, _kCustom.rim);
  expect(body.saturation, _kCustom.saturation);
  expect(body.brightness, _kCustom.brightness);
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Widget _glassHost({required Widget child}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<PlayerProvider>(create: (_) => PlayerProvider()),
      ChangeNotifierProvider<CarModeProvider>(create: (_) => CarModeProvider()),
      ChangeNotifierProvider<DeviceProvider>(create: (_) => DeviceProvider()),
      ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ChangeNotifierProvider<TabConfigProvider>(
        create: (_) => TabConfigProvider(),
      ),
    ],
    child: MaterialApp(
      localizationsDelegates: const [GlassUiLocalizations.delegate],
      builder: (context, child) => GlassLayer(
        enabled: true,
        tier: kGlassTier.value,
        child: child!,
      ),
      home: child,
    ),
  );
}

void main() {
  setUp(() {
    kLiquidGlassEnabled.value = true;
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassTier.value = GlassTier.standard;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
  });

  testWidgets('GlassTabBar：自定义档参数下发到 Dock 玻璃主体', (tester) async {
    kGlassTier.value = GlassTier.custom;
    kGlassStyleOverrides.value = _kCustom;
    await tester.pumpWidget(_glassHost(
      child: Scaffold(
        appBar: AppBar(
          bottom: GlassTabBar(
            labels: const ['曲目', '专辑'],
            selectedIndex: 0,
            materialBuilder: () => const SizedBox(height: kTextTabBarHeight),
          ),
        ),
        body: const SizedBox.shrink(),
      ),
    ));
    await _pumpFrames(tester);

    expect(find.byType(prism.NavigationDock), findsOneWidget);
    _expectPanelsFollow(_glassStyles(tester));
  });

  testWidgets('GlassTabBar：运行时拖动参数即时生效（无需重建页面）', (tester) async {
    kGlassTier.value = GlassTier.custom;
    kGlassStyleOverrides.value = const GlassStyleOverrides(blur: 4);
    await tester.pumpWidget(_glassHost(
      child: Scaffold(
        appBar: AppBar(
          bottom: GlassTabBar(
            labels: const ['曲目', '专辑'],
            selectedIndex: 0,
            materialBuilder: () => const SizedBox(height: kTextTabBarHeight),
          ),
        ),
        body: const SizedBox.shrink(),
      ),
    ));
    await _pumpFrames(tester);
    expect(_glassStyles(tester).first.blur, 4);

    // 模拟设置页滑杆拖动：只改全局值，不重新 pumpWidget。
    kGlassStyleOverrides.value = _kCustom;
    await tester.pump();
    await _pumpFrames(tester);

    _expectPanelsFollow(_glassStyles(tester));
  });

  testWidgets('标准 / 极致档：覆盖值被忽略，回到 pill 预设', (tester) async {
    for (final tier in [GlassTier.standard, GlassTier.ultra]) {
      kGlassTier.value = tier;
      kGlassStyleOverrides.value = _kCustom;
      await tester.pumpWidget(_glassHost(
        child: Scaffold(
          appBar: AppBar(
            bottom: GlassTabBar(
              labels: const ['曲目', '专辑'],
              selectedIndex: 0,
              materialBuilder: () => const SizedBox(height: kTextTabBarHeight),
            ),
          ),
          body: const SizedBox.shrink(),
        ),
      ));
      await _pumpFrames(tester);

      final styles = _glassStyles(tester);
      expect(styles, isNotEmpty);
      expect(styles.first.haze, isNot(_kCustom.haze),
          reason: '$tier 档不应套用自定义覆盖');
      expect(styles.first.refraction, isNot(_kCustom.refraction),
          reason: '$tier 档不应套用自定义覆盖');
    }
  });

  testWidgets('底部 Dock：自定义参数下发，且槽位几何不受影响', (tester) async {
    kGlassTier.value = GlassTier.custom;
    kGlassStyleOverrides.value = _kCustom;
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(_glassHost(
      child: ResponsiveScaffold(
        destinations: const <NavigationDestination>[
          NavigationDestination(icon: Icon(Icons.home_outlined), label: '发现'),
          NavigationDestination(
            icon: Icon(Icons.favorite_outline),
            label: '收藏',
          ),
          NavigationDestination(
            icon: Icon(Icons.grid_view_outlined),
            label: 'LaunchPad',
          ),
          NavigationDestination(
            icon: Icon(Icons.library_music_outlined),
            label: '本地音乐',
          ),
          NavigationDestination(icon: Icon(Icons.person_outline), label: '我的'),
        ],
        railDestinations: const <NavigationRailDestination>[],
        drawerDestinations: const <NavigationDrawerDestination>[],
        selectedIndex: 0,
        onDestinationSelected: (_) {},
        glassWideRowCapsulePresent: false,
        body: const SizedBox.expand(),
      ),
    ));
    await _pumpFrames(tester);

    expect(find.byType(prism.NavigationDock), findsOneWidget);
    _expectPanelsFollow(_glassStyles(tester));
    // 槽位几何由 _buildGlassDock 在订阅 builder 之外发布，样式变化不应改变它。
    expect(glassDockSlotHeight, greaterThan(0));
  });
}
