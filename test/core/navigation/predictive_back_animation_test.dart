import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SwipeEdge;
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/navigation/back_coordinator.dart';
import 'package:kupod_musicdisk/core/navigation/back_intent.dart';
import 'package:kupod_musicdisk/core/navigation/back_target_registry.dart';
import 'package:kupod_musicdisk/core/navigation/predictive_back_transition_builder.dart';

import '../../support/back_gesture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('预测性返回动画视觉', () {
    tearDown(
      () => kPredictiveBackPointer.value = (edge: SwipeEdge.left, dy: 0),
    );

    Future<void> pumpVisual(
      WidgetTester tester,
      double progress, {
      double commitExit = 0,
    }) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(
          builder: (context) => buildAppPredictiveBackVisual(
            context: context,
            progress: progress,
            commitExit: commitExit,
            child: const SizedBox(width: 200, height: 100),
          ),
        ),
      ),
    );

    // 測試視窗 800×600：水平最大位移 800/20-8=32，垂直 600/20-8=22。
    List<Transform> transforms(WidgetTester tester) =>
        tester.widgetList<Transform>(find.byType(Transform)).toList();
    double scale(WidgetTester tester) =>
        transforms(tester).first.transform.storage[0];
    Offset shift(WidgetTester tester) {
      final m = transforms(tester).last.transform.storage;
      return Offset(m[12], m[13]);
    }

    testWidgets('跟手中段：縮小、朝右輕移、圓角，不透明', (tester) async {
      await pumpVisual(tester, 0.5);
      expect(scale(tester), closeTo(0.95, 0.001));
      expect(shift(tester).dx, closeTo(16, 0.01));
      expect(shift(tester).dy, 0);
      expect(find.byType(ClipRRect), findsOneWidget);
      expect(find.byType(Opacity), findsNothing);
    });

    testWidgets('從右邊緣滑入時朝左移', (tester) async {
      kPredictiveBackPointer.value = (edge: SwipeEdge.right, dy: 0);
      await pumpVisual(tester, 0.5);
      expect(shift(tester).dx, closeTo(-16, 0.01));
    });

    testWidgets('跟隨手指上下微移，且不超過上限', (tester) async {
      kPredictiveBackPointer.value = (edge: SwipeEdge.left, dy: 100);
      await pumpVisual(tester, 0.5);
      expect(shift(tester).dy, inExclusiveRange(0, 22));
      kPredictiveBackPointer.value = (edge: SwipeEdge.left, dy: -9999);
      await pumpVisual(tester, 0.5);
      await pumpVisual(tester, 0.6);
      expect(shift(tester).dy, closeTo(-22, 0.01));
    });

    testWidgets('原位不加包裝；拖到底仍可見；提交完成才完全透明並恢復大小', (
      tester,
    ) async {
      await pumpVisual(tester, 0);
      expect(find.byType(Transform), findsNothing);
      await pumpVisual(tester, 1);
      expect(find.byType(Opacity), findsNothing);
      await pumpVisual(tester, 0.5, commitExit: 1);
      expect(
        tester.widget<Opacity>(find.byType(Opacity)).opacity,
        closeTo(0, 0.001),
      );
      expect(scale(tester), closeTo(1, 0.001));
    });
  });

  group('接入路由后的完整手势', () {
    testWidgets('起手跟手→取消→再次提交只弹一次', (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final registry = BackTargetRegistry();
      final coordinator = BackCoordinator(
        registry: registry,
        platformOverride: TargetPlatform.android,
        isEnabled: () => true,
        resolver: () {
          final nav = navKey.currentState;
          final top = registry.rootTopRoute;
          if (nav == null || top == null || top.isFirst) {
            return const StateBackIntent('root');
          }
          return intentForTopRoute(top, nav);
        },
      )..attach();
      addTearDown(coordinator.dispose);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: [registry.rootObserver],
          theme: ThemeData(
            pageTransitionsTheme: PageTransitionsTheme(
              builders: {
                TargetPlatform.android:
                    const AppPredictiveBackPageTransitionsBuilder(),
              },
            ),
          ),
          home: const Scaffold(body: Text('root-page')),
        ),
      );
      final route = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('second-page')),
      );
      navKey.currentState!.push(route);
      await tester.pumpAndSettle();

      final sim = BackGestureSimulator();
      await sim.start(progress: 0.0);
      await sim.update(progress: 0.5);
      await tester.pump();
      expect(coordinator.activeRoute, same(route));
      expect(route.animation!.value, closeTo(0.5, 0.001));
      expect(tester.takeException(), isNull);

      await sim.cancel();
      await tester.pumpAndSettle();
      expect(find.text('second-page'), findsOneWidget);
      expect(route.animation!.value, closeTo(1.0, 0.001));

      await sim.start(progress: 0.1);
      await sim.update(progress: 0.6);
      await tester.pump();
      await sim.commit();
      await tester.pumpAndSettle();
      expect(find.text('second-page'), findsNothing);
      expect(find.text('root-page'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('只退当前 tab，隐藏 tab 的二级页不受影响', (tester) async {
      final visible = GlobalKey<NavigatorState>();
      final hidden = GlobalKey<NavigatorState>();
      final observer = RouteStackObserver();
      final coordinator = BackCoordinator(
        platformOverride: TargetPlatform.android,
        resolver: () =>
            intentForTopRoute(observer.topRoute, visible.currentState),
      )..attach();
      addTearDown(coordinator.dispose);
      Widget tab(
        GlobalKey<NavigatorState> key, [
        List<NavigatorObserver> observers = const [],
      ]) => Navigator(
        key: key,
        observers: observers,
        onGenerateRoute: (_) =>
            MaterialPageRoute<void>(builder: (_) => const Text('root')),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            platform: TargetPlatform.android,
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {
                TargetPlatform.android:
                    AppPredictiveBackPageTransitionsBuilder(),
              },
            ),
          ),
          home: IndexedStack(
            children: [
              tab(visible, [observer]),
              tab(hidden),
            ],
          ),
        ),
      );
      for (final key in [visible, hidden]) {
        key.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const Text('second')),
        );
      }
      await tester.pumpAndSettle();

      final sim = BackGestureSimulator();
      await sim.start();
      await sim.update(progress: 0.5);
      await tester.pump();
      await sim.commit();
      await tester.pumpAndSettle();

      expect(visible.currentState!.canPop(), isFalse);
      expect(hidden.currentState!.canPop(), isTrue);
    });
  });

  group('提交退场速度', () {
    testWidgets('提交后前 25% 反向时长内完成视觉退出，不长时间残留', (tester) async {
      final controller = AnimationController(
        vsync: const TestVSync(),
        duration: const Duration(milliseconds: 200),
        value: 1.0,
      );
      addTearDown(controller.dispose);
      double? progress;
      double? commitExit;
      await tester.pumpWidget(
        PredictiveBackProgressBuilder(
          animation: controller,
          commitExitFraction: 0.25,
          frameBuilder: (context, value, exit, child) {
            progress = value;
            commitExit = exit;
            return child;
          },
          child: const SizedBox(),
        ),
      );

      // 拖到 40% 进度时松手。
      controller.value = 0.6;
      await tester.pump();
      expect(progress, closeTo(0.4, 0.001));
      expect(commitExit, closeTo(0.0, 0.001));

      // 模拟框架 handleCommitBackGesture 的 reverse(from: 1.0)。
      controller.reverse();
      controller.reverse(from: 1.0);
      await tester.pump();
      expect(progress, closeTo(0.4, 0.001));
      expect(commitExit, closeTo(0.0, 0.001));

      // 25% 反向时长（50ms）后视觉已完全退出。
      await tester.pump(const Duration(milliseconds: 25));
      expect(commitExit, closeTo(0.5, 0.05));
      expect(progress, closeTo(0.4, 0.001));
      await tester.pump(const Duration(milliseconds: 25));
      expect(commitExit, closeTo(1.0, 0.001));
      expect(progress, closeTo(0.4, 0.001));
      await tester.pump(const Duration(milliseconds: 100));
      expect(commitExit, closeTo(1.0, 0.001));
      expect(progress, closeTo(0.4, 0.001));
      await tester.pumpAndSettle();
    });
  });
}
