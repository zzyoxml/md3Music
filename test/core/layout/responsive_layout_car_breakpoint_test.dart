import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/theme_provider.dart';

/// 横屏车机侧边面板的两处回归：
/// 1. 主界面被压窄后不能从 rail 退化成 compact（底部 NavigationBar 会挡住内容）；
/// 2. MiniPlayer 隐藏后，rail 布局要自己让出底部系统 Taskbar 的 inset。
void main() {
  Widget scaffold({
    required bool useFullWidthForBreakpoint,
    double paddingLeft = 0,
    double paddingBottom = 0,
    double viewPaddingBottom = 0,
    NavigationDestinationLabelBehavior labelBehavior =
        NavigationDestinationLabelBehavior.alwaysShow,
    bool compactPhoneRail = false,
    double railWidthAdjustment = 0,
    bool? railWidthAdjustmentIsAndroid,
  }) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: ThemeData(
          navigationBarTheme: NavigationBarThemeData(
            labelBehavior: labelBehavior,
          ),
        ),
        // Center 松开 tight 约束，让 SizedBox 真正把主界面压到 500dp 宽；
        // MediaQuery 仍是整屏 800dp，模拟车机侧边面板下的主界面。
        home: Center(
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: EdgeInsets.only(
                  left: paddingLeft,
                  bottom: paddingBottom,
                ),
                viewPadding: EdgeInsets.only(
                  left: paddingLeft,
                  bottom: viewPaddingBottom,
                ),
              ),
              child: SizedBox(
                width: 500,
                height: 600,
                child: ResponsiveScaffold(
                  destinations: const <NavigationDestination>[
                    NavigationDestination(
                      icon: Icon(Icons.home),
                      label: '首页',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.search),
                      label: '搜索',
                    ),
                  ],
                  railDestinations: const <NavigationRailDestination>[
                    NavigationRailDestination(
                      icon: Icon(Icons.home),
                      label: Text('首页'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.search),
                      label: Text('搜索'),
                    ),
                  ],
                  drawerDestinations: const <NavigationDrawerDestination>[
                    NavigationDrawerDestination(
                      icon: Icon(Icons.home),
                      label: Text('首页'),
                    ),
                    NavigationDrawerDestination(
                      icon: Icon(Icons.search),
                      label: Text('搜索'),
                    ),
                  ],
                  selectedIndex: 0,
                  onDestinationSelected: (_) {},
                  body: const SizedBox.expand(key: Key('rail-body')),
                  useFullWidthForBreakpoint: useFullWidthForBreakpoint,
                  reserveBottomInRail: true,
                  compactPhoneRail: compactPhoneRail,
                  railWidthAdjustment: railWidthAdjustment,
                  railWidthAdjustmentIsAndroid: railWidthAdjustmentIsAndroid,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('未开启时仍按局部宽度判定为 compact，出现底部导航栏', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(scaffold(useFullWidthForBreakpoint: false));

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('车机侧边面板开启时按整屏宽度保持 rail，不出现底部导航栏', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(scaffold(useFullWidthForBreakpoint: true));

    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('车机 rail 按 viewPadding.bottom 让出系统 Taskbar 净空', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);

    // edge-to-edge 下 Taskbar 可能只记在 viewPadding：padding=10，viewPadding=40。
    await tester.pumpWidget(scaffold(
      useFullWidthForBreakpoint: true,
      paddingBottom: 10,
      viewPaddingBottom: 40,
    ));

    final body = tester.getRect(find.byKey(const Key('rail-body')));
    expect(body.bottom, closeTo(600 - 40, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('仅图标 rail 收窄，且保留左侧挖孔安全区', (tester) async {
    expect(kNavigationRailIconOnlyWidth, 56, reason: '手机默认基准 48 + 8dp');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(scaffold(
      useFullWidthForBreakpoint: true,
      paddingLeft: 55,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
      compactPhoneRail: true,
    ));
    await tester.pumpAndSettle();

    final body = tester.getRect(find.byKey(const Key('rail-body')));
    final scaffoldLeft = tester
        .getTopLeft(find.byType(ResponsiveScaffold))
        .dx;
    // 55 安全区 + 56 rail + 1 分隔线；SizedBox 在 800dp 测试屏中居中。
    expect(
      body.left,
      closeTo(
        scaffoldLeft + 55 + kNavigationRailIconOnlyWidth + 1,
        0.5,
      ),
    );
    expect(
      navigationRailReservedWidth,
      closeTo(kNavigationRailIconOnlyWidth + 1, 0.5),
    );
    final cutoutBackground = find.byKey(
      const ValueKey('rail_cutout_background'),
    );
    expect(cutoutBackground, findsOneWidget);
    expect(
      tester.getSize(cutoutBackground).width,
      closeTo(55, 0.5),
      reason: '只补安全区底色，不改变原有避让宽度',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('未启用手机窄栏时，仅图标仍保留原 96dp rail', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(scaffold(
      useFullWidthForBreakpoint: true,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
    ));
    await tester.pumpAndSettle();

    final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail.minWidth, isNull, reason: '非手机沿用原主题，不覆盖宽度');
    final body = tester.getRect(find.byKey(const Key('rail-body')));
    expect(body.left, greaterThan(80));
    expect(
      navigationRailReservedWidth,
      greaterThan(kNavigationRailIconOnlyWidth + 1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽度增量对非手机也生效，桌面最大增加 100dp', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 700);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(scaffold(
      useFullWidthForBreakpoint: true,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
      railWidthAdjustment: 100,
      railWidthAdjustmentIsAndroid: false,
    ));
    await tester.pumpAndSettle();

    final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
    expect(rail.minWidth, closeTo(96 + 100, 0.5));
    expect(
      navigationRailReservedWidth,
      closeTo(96 + 100 + 1, 0.5),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('显示文字时 rail 保留宽度，避免标签被压缩', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(scaffold(
      useFullWidthForBreakpoint: true,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
    ));
    await tester.pumpAndSettle();

    final body = tester.getRect(find.byKey(const Key('rail-body')));
    expect(body.left, greaterThanOrEqualTo(kNavigationRailLabeledWidth));
    expect(tester.takeException(), isNull);
  });

  group('手机窄栏设备范围', () {
    bool enabled({
      bool isAndroid = true,
      bool isTv = false,
      bool isLandscape = true,
      bool isPad = false,
      DeviceType deviceType = DeviceType.auto,
      bool carModeActive = false,
    }) {
      return shouldUseCompactPhoneRail(
        isAndroid: isAndroid,
        isTv: isTv,
        isLandscape: isLandscape,
        isPad: isPad,
        deviceType: deviceType,
        carModeActive: carModeActive,
      );
    }

    test('仅 Android 手机横屏启用', () {
      expect(enabled(), isTrue);
      expect(enabled(deviceType: DeviceType.phone), isTrue);
      expect(enabled(isLandscape: false), isFalse);
    });

    test('Windows、TV、Pad 与车机均保持原 rail', () {
      expect(enabled(isAndroid: false), isFalse, reason: 'Windows/桌面');
      expect(enabled(isTv: true), isFalse);
      expect(enabled(isPad: true), isFalse);
      expect(enabled(deviceType: DeviceType.pad), isFalse);
      expect(
        enabled(deviceType: DeviceType.phone, carModeActive: true),
        isFalse,
        reason: '车机即使沿用手机设备设置也不缩窄',
      );
    });
  });
}
