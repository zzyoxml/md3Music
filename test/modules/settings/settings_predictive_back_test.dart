import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kupod_musicdisk/core/theme/app_dimens.dart';
import 'package:kupod_musicdisk/core/layout/responsive_layout.dart';
import 'package:kupod_musicdisk/core/navigation/back_coordinator.dart';
import 'package:kupod_musicdisk/core/navigation/back_intent.dart';
import 'package:kupod_musicdisk/core/navigation/back_target_registry.dart';
import 'package:kupod_musicdisk/modules/settings/settings_page.dart';
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:kupod_musicdisk/providers/tab_config_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
// path_provider 的平台测试接口，用于隔离设置页初始化时的原生缓存目录查询。
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:kupod_musicdisk/core/services/desktop_lyric_service.dart';

import '../../support/back_gesture.dart';

class _TestPaths extends PathProviderPlatform {
  @override
  Future<String?> getExternalStoragePath() async =>
      Directory('tmp/settings-predictive-back-cache').absolute.path;
}

void main() {
  testWidgets('设置二/三级页可跟手预览、取消回位、提交返回上一级', (tester) async {
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths();
    addTearDown(() => PathProviderPlatform.instance = paths);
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

    // 三级页：再次进二级 → 进三级「屏幕与视频」
    await tester.tap(find.widgetWithText(ListTile, '播放'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '屏幕与视频'));
    await tester.pumpAndSettle();
    expect(appBarText('屏幕与视频'), findsOneWidget);

    await sim.start(progress: 0.0);
    await sim.update(progress: 0.5);
    await tester.pump();
    expect(appBarText('播放'), findsOneWidget, reason: '预览下层二级页');
    expect(appBarText('屏幕与视频'), findsOneWidget, reason: '当前三级页仍在场');

    await sim.commit();
    await tester.pumpAndSettle();
    expect(appBarText('播放'), findsOneWidget);
    expect(appBarText('屏幕与视频'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Pad 双列：预测手势只预览右栏上一级内容', (tester) async {
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths();
    addTearDown(() => PathProviderPlatform.instance = paths);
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
    expect(find.text('屏幕与视频'), findsOneWidget);

    final sim = BackGestureSimulator();
    await sim.start(progress: 0.0);
    await sim.update(progress: 0.5);
    await tester.pump();
    expect(find.text('从左侧选择分类进行配置'), findsOneWidget,
        reason: '右栏底层预览总览空态');
    expect(find.text('屏幕与视频'), findsOneWidget,
        reason: '当前右栏内容仍在场并跟手');
    // 跟手层须自带不透明底色并铺满右栏，否则两层内容会叠在一起。
    final surface = find.byKey(
      const ValueKey('settings-predictive-detail-surface'),
    );
    expect(tester.widget<Material>(surface).color!.a, 1.0);
    expect(
      find.descendant(of: surface, matching: find.text('屏幕与视频')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: surface, matching: find.text('从左侧选择分类进行配置')),
      findsNothing,
    );
    expect(
      tester.getSize(surface).width,
      900 - AppLayout.twoPaneMasterWidth - 1,
    );
    await sim.commit();
    await tester.pumpAndSettle();
    expect(find.text('从左侧选择分类进行配置'), findsOneWidget);
    expect(find.text('屏幕与视频'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
