import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/navigation/back_coordinator.dart';
import 'package:kupod_musicdisk/core/navigation/back_intent.dart';
import 'package:kupod_musicdisk/core/navigation/back_target_registry.dart';
import 'package:kupod_musicdisk/core/navigation/predictive_back_transition_builder.dart';

import '../../support/back_gesture.dart';

void main() {
  group('RouteStackObserver / intentForTopRoute', () {
    testWidgets('栈顺序：push / replace / pop / remove 后栈顶正确', (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final observer = RouteStackObserver();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: [observer],
          home: const Scaffold(body: Text('home')),
        ),
      );
      final home = observer.topRoute!;
      final a = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('a')),
      );
      final b = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('b')),
      );
      navKey.currentState!.push(a);
      await tester.pumpAndSettle();
      expect(identical(observer.topRoute, a), isTrue);
      expect(observer.routes.length, 2);

      navKey.currentState!.pushReplacement(b);
      await tester.pumpAndSettle();
      expect(identical(observer.topRoute, b), isTrue);
      expect(observer.routes.contains(a), isFalse);
      expect(observer.routes.first == home, isTrue);

      navKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(identical(observer.topRoute, home), isTrue);
      expect(observer.routes.length, 1);
    });

    testWidgets('intentForTopRoute：拦截/禁用/非 Transition 均返回 StateBackIntent', (
      tester,
    ) async {
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: Text('home')),
        ),
      );
      final nav = navKey.currentState!;

      final blocked = MaterialPageRoute<void>(
        builder: (_) => PopScope(
          canPop: false,
          child: const Scaffold(body: Text('blocked')),
        ),
      );
      nav.push(blocked);
      await tester.pumpAndSettle();
      expect(intentForTopRoute(blocked, nav), isA<StateBackIntent>());

      final disabled = _DisabledRoute();
      nav.push(disabled);
      await tester.pumpAndSettle();
      expect(
        intentForTopRoute(disabled, nav),
        isA<StateBackIntent>().having(
          (i) => i.reason,
          'reason',
          'predictive-disabled',
        ),
      );

      final normal = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('normal')),
      );
      nav.push(normal);
      await tester.pumpAndSettle();
      final intent = intentForTopRoute(normal, nav);
      expect(intent, isA<PopRouteIntent>());
      expect(identical((intent as PopRouteIntent).route, normal), isTrue);
    });
  });

  group('预测视觉 builder 不挂每路由检测器', () {
    testWidgets('无协调器时起手不修改任何路由动画（stock 检测器已移除）', (
      tester,
    ) async {
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          theme: ThemeData(
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {
                TargetPlatform.android:
                    AppPredictiveBackPageTransitionsBuilder(),
              },
            ),
          ),
          home: const Scaffold(body: Text('home')),
        ),
      );
      final route = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('second')),
      );
      navKey.currentState!.push(route);
      await tester.pumpAndSettle();

      final sim = BackGestureSimulator();
      await sim.start(progress: 0.0);
      await sim.update(progress: 0.5);
      await tester.pump();
      expect(route.animation!.value, closeTo(1.0, 0.001));
      await sim.cancel();
      await tester.pumpAndSettle();
      expect(find.text('second'), findsOneWidget);
    });
  });

  group('PredictiveBackProgressBuilder 提交连续性', () {
    testWidgets('reverse(from: 1) 提交首帧从当前跟手进度继续，不跳回原点', (
      tester,
    ) async {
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
          frameBuilder: (context, value, exit, child) {
            progress = value;
            commitExit = exit;
            return child;
          },
          child: const SizedBox(),
        ),
      );
      controller.value = 0.4;
      await tester.pump();
      expect(progress, closeTo(0.6, 0.001));

      // 模拟框架 handleCommitBackGesture：didPop 先 reverse()（状态转 reverse），
// 紧接 _handleDragEnd 再 reverse(from: upperBound) 把 value 重置为 1。
      controller.reverse();
      controller.reverse(from: 1.0);
      await tester.pump();
      expect(progress, closeTo(0.6, 0.01));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 1));
      expect(progress, closeTo(0.6, 0.01));
      expect(commitExit, greaterThan(0.9));
      await tester.pumpAndSettle();
      expect(commitExit, closeTo(1.0, 0.001));
    });

    testWidgets('取消回弹按 1 - animation.value 平滑回到 0', (tester) async {
      final controller = AnimationController(
        vsync: const TestVSync(),
        duration: const Duration(milliseconds: 200),
        value: 1.0,
      );
      addTearDown(controller.dispose);
      double? progress;
      await tester.pumpWidget(
        PredictiveBackProgressBuilder(
          animation: controller,
          frameBuilder: (context, value, exit, child) {
            progress = value;
            return child;
          },
          child: const SizedBox(),
        ),
      );
      controller.value = 0.3;
      await tester.pump();
      expect(progress, closeTo(0.7, 0.001));

      controller.forward();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(progress, lessThan(0.7));
      await tester.pumpAndSettle();
      expect(progress, closeTo(0.0, 0.001));
    });
  });

  group('ModalBottomSheetRoute 由协调器驱动', () {
    testWidgets('起手跟手、取消回位、提交只关当前弹层', (tester) async {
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
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    showModalBottomSheet<void>(
                      context: context,
                      builder: (_) => const SizedBox(
                        height: 200,
                        child: Center(child: Text('sheet-content')),
                      ),
                    );
                  },
                  child: const Text('open-sheet'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open-sheet'));
      await tester.pumpAndSettle();
      expect(find.text('sheet-content'), findsOneWidget);
      final sheetRoute = registry.rootTopRoute! as ModalBottomSheetRoute<void>;
      expect(sheetRoute, isA<PopupRoute<void>>());
      expect(sheetRoute.popGestureEnabled, isTrue);

      final sim = BackGestureSimulator();
      await sim.start(progress: 0.0);
      await tester.pump();
      expect(coordinator.hasActiveGesture, isTrue);
      expect(identical(coordinator.activeRoute, sheetRoute), isTrue);

      await sim.update(progress: 0.4);
      await tester.pump();
      expect(sheetRoute.animation!.value, closeTo(0.6, 0.001));

      await sim.cancel();
      await tester.pumpAndSettle();
      expect(find.text('sheet-content'), findsOneWidget);
      expect(sheetRoute.animation!.value, closeTo(1.0, 0.001));

      await sim.start(progress: 0.1);
      await tester.pump();
      await sim.update(progress: 0.8);
      await tester.pump();
      await sim.commit();
      await tester.pumpAndSettle();
      expect(find.text('sheet-content'), findsNothing);
      expect(find.text('open-sheet'), findsOneWidget);
      expect(navKey.currentState!.canPop(), isFalse);
    });
  });
}

class _DisabledRoute extends MaterialPageRoute<void>
    implements PredictiveBackDisabled {
  _DisabledRoute()
      : super(builder: (_) => const Scaffold(body: Text('disabled')));
}