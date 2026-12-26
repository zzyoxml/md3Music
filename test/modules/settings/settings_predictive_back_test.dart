import '../../test_helpers/filesystem.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/core/navigation/back_coordinator.dart';
import 'package:md3music/core/navigation/back_intent.dart';
import 'package:md3music/core/navigation/back_target_registry.dart';
import 'package:md3music/modules/settings/settings_page.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:md3music/core/services/desktop_lyric_service.dart';

import '../../support/back_gesture.dart';

void main() {
  testWidgets('设置二/三级页可跟手预览、取消回位、提交返回上一级', (tester) async {
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();

    useTestPathProvider('settings_predictive_back');
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 900);
    addTearDown(tester.view.reset);

    final navKey = GlobalKey<NavigatorState>();
    final registry = BackTargetRegistry();
    final coordinator = BackCoordinator(
      registry: registry,
      platformOverride: TargetPlatform.android,
      isEnabled: () => true,
      resolver: () {
        final top = registry.rootTopRoute;
        final state = registry.stateBackFor(top);
        if (state != null && state.canPredictStateBack) {
          return StatePredictiveBackIntent(target: state);
        }
        return intentForTopRoute(top, navKey.currentState);
      },
    )..attach();
    addTearDown(coordinator.dispose);

    await tester.pumpWidget(
      BackCoordinatorScope(
        coordinator: coordinator,
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
            ChangeNotifierProvider(create: (_) => DeviceProvider()),
            ChangeNotifierProvider(create: (_) => CarModeProvider()),
            ChangeNotifierProvider(create: (_) => TabConfigProvider()),
          ],
          child: MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: [registry.rootObserver],
            home: const SettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Finder appBarText(String text) => find.descendant(
      of: find.byType(AppBar),
      matching: find.text(text),
    );

    // 二级页：总览 → 播放
    await tester.tap(find.widgetWithText(ListTile, '播放'));
    await tester.pumpAndSettle();
    expect(appBarText('播放'), findsOneWidget);

    final sim = BackGestureSimulator();
    await sim.start(progress: 0.0);
    await sim.update(progress: 0.5);
    await tester.pump();
    expect(coordinator.activeStateTarget, isNotNull);
    expect(appBarText('设置'), findsOneWidget, reason: '预览下层总览页');
    expect(appBarText('播放'), findsOneWidget, reason: '当前二级页仍在场');

    await sim.cancel();
    await tester.pumpAndSettle();
    expect(appBarText('设置'), findsNothing);
    expect(appBarText('播放'), findsOneWidget);

    await sim.start(progress: 0.0);
    await sim.update(progress: 0.6);
    await sim.commit();
    await tester.pumpAndSettle();
    expect(appBarText('设置'), findsOneWidget);
    expect(appBarText('播放'), findsNothing);

    // 三级页：再次进二级 → 进三级「屏幕、视频与弹幕」
    await tester.tap(find.widgetWithText(ListTile, '播放'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '屏幕、视频与弹幕'));
    await tester.pumpAndSettle();
    expect(appBarText('屏幕、视频与弹幕'), findsOneWidget);

    await sim.start(progress: 0.0);
    await sim.update(progress: 0.5);
    await tester.pump();
    expect(appBarText('播放'), findsOneWidget, reason: '预览下层二级页');
    expect(appBarText('屏幕、视频与弹幕'), findsOneWidget, reason: '当前三级页仍在场');

    await sim.commit();
    await tester.pumpAndSettle();
    expect(appBarText('播放'), findsOneWidget);
    expect(appBarText('屏幕、视频与弹幕'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Pad 双列：预测手势只预览右栏上一级内容', (tester) async {
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();

    useTestPathProvider('settings_predictive_back');
    SharedPreferences.setMockInitialValues({});
    kWindowsTwoPaneEnabled.value = true;
    addTearDown(() => kWindowsTwoPaneEnabled.value = false);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 900);
    addTearDown(tester.view.reset);

    final navKey = GlobalKey<NavigatorState>();
    final registry = BackTargetRegistry();
    final coordinator = BackCoordinator(
      registry: registry,
      platformOverride: TargetPlatform.android,
      isEnabled: () => true,
      resolver: () {
        final top = registry.rootTopRoute;
        final state = registry.stateBackFor(top);
        if (state != null && state.canPredictStateBack) {
          return StatePredictiveBackIntent(target: state);
        }
        return intentForTopRoute(top, navKey.currentState);
      },
    )..attach();
    addTearDown(coordinator.dispose);

    await tester.pumpWidget(
      BackCoordinatorScope(
        coordinator: coordinator,
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
            ChangeNotifierProvider(create: (_) => DeviceProvider()),
            ChangeNotifierProvider(create: (_) => CarModeProvider()),
            ChangeNotifierProvider(create: (_) => TabConfigProvider()),
          ],
          child: MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: [registry.rootObserver],
            home: const SettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(ListTile, '播放'));
    await tester.pumpAndSettle();
    expect(find.text('屏幕、视频与弹幕'), findsOneWidget);

    final sim = BackGestureSimulator();
    await sim.start(progress: 0.0);
    await sim.update(progress: 0.5);
    await tester.pump();
    expect(find.text('从左侧选择分类进行配置'), findsOneWidget,
        reason: '右栏底层预览总览空态');
    expect(find.text('屏幕、视频与弹幕'), findsOneWidget,
        reason: '当前右栏内容仍在场并跟手');
    await sim.commit();
    await tester.pumpAndSettle();
    expect(find.text('从左侧选择分类进行配置'), findsOneWidget);
    expect(find.text('屏幕、视频与弹幕'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('开启预测性返回后界面背景开关与选图入口被禁用', (tester) async {
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();

    useTestPathProvider('settings_predictive_back');
    SharedPreferences.setMockInitialValues({});
    kPredictiveBackEnabled.value = true;
    addTearDown(() => kPredictiveBackEnabled.value = false);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 900);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ChangeNotifierProvider(create: (_) => DeviceProvider()),
          ChangeNotifierProvider(create: (_) => CarModeProvider()),
          ChangeNotifierProvider(create: (_) => TabConfigProvider()),
        ],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(ListTile, '外观'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '界面背景'));
    await tester.pumpAndSettle();

    final switchTile = tester.widget<AppSwitchTile>(
      find.widgetWithText(AppSwitchTile, '启用自定义背景图片'),
    );
    expect(switchTile.onChanged, isNull);
    expect(switchTile.value, isFalse);
    expect(find.text('预测性返回手势开启时不可用，请先关闭预测性返回'), findsOneWidget);
    final pickTile = tester.widget<ListTile>(
      find.widgetWithText(ListTile, '选择背景图片'),
    );
    expect(pickTile.onTap, isNull);
    expect(pickTile.enabled, isFalse);
  });
}