import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/navigation/back_coordinator.dart';
import 'package:md3music/core/navigation/back_intent.dart';
import 'package:md3music/core/navigation/back_target_registry.dart';
import 'package:md3music/core/navigation/predictive_back_transition_builder.dart';

import '../../support/back_gesture.dart';

void main() {
  group('BackCoordinator 标准页面路由', () {
    testWidgets('起手→更新→取消→再次起手→提交：只 pop 一次', (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final registry = BackTargetRegistry();
      var enabled = true;
      final coordinator = BackCoordinator(
        registry: registry,
        platformOverride: TargetPlatform.android,
        isEnabled: () => enabled,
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
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {
                TargetPlatform.android:
                    AppPredictiveBackPageTransitionsBuilder(),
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
      expect(find.text('second-page'), findsOneWidget);
      expect(route.popGestureEnabled, isTrue);

      final sim = BackGestureSimulator();
      await sim.start(progress: 0.0);
      await tester.pump();
      expect(coordinator.hasActiveGesture, isTrue);
      expect(identical(coordinator.activeRoute, route), isTrue);
      expect(route.animation!.value, closeTo(1.0, 0.001));

      await sim.update(progress: 0.4);
      await tester.pump();
      expect(route.animation!.value, closeTo(0.6, 0.001));

      await sim.cancel();
      await tester.pumpAndSettle();
      expect(coordinator.hasActiveGesture, isFalse);
      expect(find.text('second-page'), findsOneWidget);
      expect(route.animation!.value, closeTo(1.0, 0.001));

      // 连续 start→cancel→start：第二次仍能正常接管并只提交一次。
      await sim.start(progress: 0.1);
      await tester.pump();
      expect(coordinator.hasActiveGesture, isTrue);
      await sim.update(progress: 0.7);
      await tester.pump();
      expect(route.animation!.value, closeTo(0.3, 0.001));
      await sim.commit();
      await tester.pumpAndSettle();
      expect(coordinator.hasActiveGesture, isFalse);
      expect(find.text('second-page'), findsNothing);
      expect(find.text('root-page'), findsOneWidget);
    });

    testWidgets('isButtonEvent / 非 Android / 开关关闭时均不接管', (tester) async {
      final navKey = GlobalKey<NavigatorState>();
      final registry = BackTargetRegistry();
      var enabled = true;
      final coordinator = BackCoordinator(
        registry: registry,
        platformOverride: TargetPlatform.android,
        isEnabled: () => enabled,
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
          home: const Scaffold(body: Text('root-page')),
        ),
      );
      final route = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('second-page')),
      );
      navKey.currentState!.push(route);
      await tester.pumpAndSettle();

      final sim = BackGestureSimulator();
      await sim.start(progress: 0.0, isButtonEvent: true);
      await tester.pump();
      expect(coordinator.hasActiveGesture, isFalse);

      enabled = false;
      await sim.start(progress: 0.0);
      await tester.pump();
      expect(coordinator.hasActiveGesture, isFalse);
      expect(route.animation!.value, closeTo(1.0, 0.001));
    });

    testWidgets('被 PopScope(canPop:false) 拦截的路由不接管，且不穿透到下层', (
      tester,
    ) async {
      final navKey = GlobalKey<NavigatorState>();
      final registry = BackTargetRegistry();
      final innerNavKey = GlobalKey<NavigatorState>();
      var popScopeCalls = 0;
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
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {
                TargetPlatform.android:
                    AppPredictiveBackPageTransitionsBuilder(),
              },
            ),
          ),
          home: Scaffold(
            body: Navigator(
              key: innerNavKey,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('inner-root')),
              ),
            ),
          ),
        ),
      );
      // 内层栈有一条可 pop 的页面。
      final innerRoute = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('inner-second')),
      );
      innerNavKey.currentState!.push(innerRoute);
      await tester.pumpAndSettle();

      // 根栈推一条被 PopScope(canPop:false) 拦截的页面盖在上面。
      final blockedRoute = MaterialPageRoute<void>(
        builder: (_) => PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) popScopeCalls++;
          },
          child: const Scaffold(body: Text('blocked-page')),
        ),
      );
      navKey.currentState!.push(blockedRoute);
      await tester.pumpAndSettle();
      expect(blockedRoute.popGestureEnabled, isFalse);

      final sim = BackGestureSimulator();
      await sim.start(progress: 0.0);
      await tester.pump();
      expect(coordinator.hasActiveGesture, isFalse);
      expect(blockedRoute.animation!.value, closeTo(1.0, 0.001));
      expect(innerRoute.animation!.value, closeTo(1.0, 0.001));
      expect(find.text('blocked-page'), findsOneWidget);

      await sim.commit();
      await tester.pumpAndSettle();
      // 未接管：回退普通返回，由 PopScope 回调消费一次；内层页绝不被退。
      expect(popScopeCalls, 1);
      expect(find.text('blocked-page'), findsOneWidget);
      expect(innerRoute.isActive, isTrue);
      expect(innerRoute.isCurrent, isTrue);
      expect(innerRoute.animation!.value, closeTo(1.0, 0.001));
    });

    testWidgets('手势中途被 push 新路由：后续 update/commit 被忽略，不误弹', (
      tester,
    ) async {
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
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {
                TargetPlatform.android:
                    AppPredictiveBackPageTransitionsBuilder(),
              },
            ),
          ),
          home: const Scaffold(body: Text('root-page')),
        ),
      );
      final second = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('second-page')),
      );
      navKey.currentState!.push(second);
      await tester.pumpAndSettle();

      final sim = BackGestureSimulator();
      await sim.start(progress: 0.0);
      await sim.update(progress: 0.3);
      await tester.pump();
      expect(coordinator.hasActiveGesture, isTrue);

      final third = MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('third-page')),
      );
      navKey.currentState!.push(third);
      await tester.pumpAndSettle();
      expect(third.isCurrent, isTrue);

      await sim.update(progress: 0.8);
      await tester.pump();
      await sim.commit();
      await tester.pumpAndSettle();
      expect(coordinator.hasActiveGesture, isFalse);
      // 新 push 的 third 留在栈顶，second 不被误提交弹出。
      expect(find.text('third-page'), findsOneWidget);
      expect(find.text('second-page'), findsNothing);
    });
  });
}