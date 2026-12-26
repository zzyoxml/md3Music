import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/navigation/back_coordinator.dart';
import 'package:md3music/core/navigation/back_intent.dart';
import 'package:md3music/core/navigation/back_target_registry.dart';
import 'package:md3music/core/navigation/predictive_back_style.dart';
import 'package:md3music/core/navigation/predictive_back_transition_builder.dart';
import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/back_gesture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PredictiveBackAnimationStyle 持久化', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('未设置时默认经典', () async {
      expect(
        await SettingsRepository().getPredictiveBackAnimation(),
        PredictiveBackAnimationStyle.classic,
      );
    });

    test('四种风格均可写入并读回', () async {
      final repo = SettingsRepository();
      for (final style in PredictiveBackAnimationStyle.values) {
        await repo.setPredictiveBackAnimation(style);
        expect(await repo.getPredictiveBackAnimation(), style);
      }
    });

    test('未知/损坏的存量值回落到经典', () async {
      SharedPreferences.setMockInitialValues({
        SettingsRepository.predictiveBackAnimationPreferenceKey: 'removed-style',
      });
      expect(
        await SettingsRepository().getPredictiveBackAnimation(),
        PredictiveBackAnimationStyle.classic,
      );
      expect(
        PredictiveBackAnimationStyle.fromStorage(null),
        PredictiveBackAnimationStyle.classic,
      );
    });
  });

  group('预测性返回动画视觉', () {
    Future<void> pumpVisual(
      WidgetTester tester,
      PredictiveBackAnimationStyle style,
      double progress,
    ) {
      return tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(
            builder: (context) => buildAppPredictiveBackVisual(
              context: context,
              style: style,
              progress: progress,
              child: const SizedBox(
                key: ValueKey('page'),
                width: 200,
                height: 100,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('各风格跟手中段视觉互不相同', (tester) async {
      await pumpVisual(tester, PredictiveBackAnimationStyle.classic, 0.5);
      final classicShift =
          tester.widget<FractionalTranslation>(find.byType(FractionalTranslation)).translation.dx;
      final classicOpacity = tester.widget<Opacity>(find.byType(Opacity)).opacity;
      expect(classicShift, closeTo(0.03, 0.001));
      expect(classicOpacity, closeTo(0.94, 0.001));

      await pumpVisual(tester, PredictiveBackAnimationStyle.slide, 0.5);
      final slideShift =
          tester.widget<FractionalTranslation>(find.byType(FractionalTranslation)).translation.dx;
      final slideOpacity = tester.widget<Opacity>(find.byType(Opacity)).opacity;
      expect(slideShift, closeTo(0.15, 0.001));
      expect(slideOpacity, closeTo(0.96, 0.001));

      await pumpVisual(tester, PredictiveBackAnimationStyle.zoom, 0.5);
      expect(find.byType(FractionalTranslation), findsNothing);
      final zoomOpacity = tester.widget<Opacity>(find.byType(Opacity)).opacity;
      expect(zoomOpacity, closeTo(0.84, 0.001));

      await pumpVisual(tester, PredictiveBackAnimationStyle.flip, 0.5);
      final flipShift =
          tester.widget<FractionalTranslation>(find.byType(FractionalTranslation)).translation.dx;
      expect(flipShift, closeTo(0.04, 0.001));
      expect(find.byType(Transform), findsWidgets);
    });

    testWidgets('RTL 下侧滑方向反转', (tester) async {
      await tester.pumpWidget(
        Builder(
          builder: (context) => Directionality(
            textDirection: TextDirection.rtl,
            child: Builder(
              builder: (innerContext) => buildAppPredictiveBackVisual(
                context: innerContext,
                style: PredictiveBackAnimationStyle.slide,
                progress: 0.5,
                child: const SizedBox(width: 200, height: 100),
              ),
            ),
          ),
        ),
      );
      final shift =
          tester.widget<FractionalTranslation>(find.byType(FractionalTranslation)).translation.dx;
      expect(shift, closeTo(-0.15, 0.001));
    });

    testWidgets('进度到 1 时完全透明，提交末段不残留', (tester) async {
      for (final style in PredictiveBackAnimationStyle.values) {
        await tester.pumpWidget(
          Builder(
            builder: (context) => Directionality(
              textDirection: TextDirection.ltr,
              child: Builder(
                builder: (innerContext) => buildAppPredictiveBackVisual(
                  context: innerContext,
                  style: style,
                  progress: 1.0,
                  child: const SizedBox(width: 200, height: 100),
                ),
              ),
            ),
          ),
        );
        final opacity = tester.widget<Opacity>(find.byType(Opacity)).opacity;
        expect(opacity, closeTo(0.0, 0.001), reason: 'style=$style');
      }
    });
  });

  group('各动画风格接入路由后的完整手势', () {
    for (final style in PredictiveBackAnimationStyle.values) {
      testWidgets('style=$style 起手跟手→取消→再次提交只弹一次', (tester) async {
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
                      AppPredictiveBackPageTransitionsBuilder(style: style),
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
    }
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
          builder: (context, value, child) => child,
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
      expect(progress, closeTo(0.7, 0.05));
      await tester.pump(const Duration(milliseconds: 25));
      expect(commitExit, closeTo(1.0, 0.001));
      expect(progress, closeTo(1.0, 0.001));
      await tester.pump(const Duration(milliseconds: 100));
      expect(commitExit, closeTo(1.0, 0.001));
      expect(progress, closeTo(1.0, 0.001));
      await tester.pumpAndSettle();
    });

    testWidgets('commitExit 直接参与透明度淡出', (tester) async {
      await tester.pumpWidget(
        Builder(
          builder: (context) => Directionality(
            textDirection: TextDirection.ltr,
            child: Builder(
              builder: (innerContext) => buildAppPredictiveBackVisual(
                context: innerContext,
                style: PredictiveBackAnimationStyle.classic,
                progress: 0.5,
                commitExit: 0.5,
                child: const SizedBox(width: 200, height: 100),
              ),
            ),
          ),
        ),
      );
      final opacity = tester.widget<Opacity>(find.byType(Opacity)).opacity;
      expect(opacity, closeTo(0.94 * 0.5, 0.001));
    });
  });
}