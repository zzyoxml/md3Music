import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/glass/glass_layer.dart';
import 'package:kupod_musicdisk/core/glass/glass_localizations.dart';
import 'package:kupod_musicdisk/core/glass/glass_mode.dart';
import 'package:kupod_musicdisk/core/glass/glass_style.dart';
import 'package:kupod_musicdisk/core/navigation/back_coordinator.dart';
import 'package:kupod_musicdisk/core/navigation/back_intent.dart';
import 'package:kupod_musicdisk/core/navigation/back_target_registry.dart';
import 'package:kupod_musicdisk/core/navigation/predictive_back_sheet.dart';
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/widgets/glass/glass_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../support/back_gesture.dart';

typedef _Open = Future<void> Function(BuildContext context, WidgetBuilder b);

void main() {
  tearDown(() => kLiquidGlassEnabled.value = false);

  final cases = <String, ({bool glass, _Open open})>{
    'Flutter 彈窗': (
      glass: false,
      open: (c, b) => showGlassModalSheet<void>(context: c, builder: b),
    ),
    'M3E 彈窗': (
      glass: false,
      open: (c, b) => showGlassM3EModalSheet<void>(context: c, builder: b),
    ),
    '玻璃彈窗': (
      glass: true,
      open: (c, b) => showGlassModalSheet<void>(context: c, builder: b),
    ),
  };

  for (final MapEntry(key: name, value: config) in cases.entries) {
    Future<({NavigatorState nav, PredictiveBackSheetRoute<dynamic> route})>
    openSheet(WidgetTester tester, {bool blocked = false}) async {
      kLiquidGlassEnabled.value = config.glass;
      final navKey = GlobalKey<NavigatorState>();
      final registry = BackTargetRegistry();
      final coordinator = BackCoordinator(
        registry: registry,
        platformOverride: TargetPlatform.android,
        resolver: () =>
            intentForTopRoute(registry.rootTopRoute, navKey.currentState),
      )..attach();
      addTearDown(coordinator.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<PlayerProvider>(
              create: (_) => PlayerProvider(),
            ),
            ChangeNotifierProvider<CarModeProvider>(
              create: (_) => CarModeProvider(),
            ),
          ],
          child: MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: [registry.rootObserver],
            localizationsDelegates: const [GlassUiLocalizations.delegate],
            builder: (_, child) => GlassLayer(
              enabled: config.glass,
              tier: GlassTier.standard,
              child: child!,
            ),
            home: const Scaffold(body: Text('home')),
          ),
        ),
      );
      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => config.open(
                  context,
                  (_) => PopScope(
                    canPop: !blocked,
                    child: const SizedBox(height: 200, child: Text('sheet')),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return (
        nav: navKey.currentState!,
        route: registry.rootTopRoute! as PredictiveBackSheetRoute<dynamic>,
      );
    }

    testWidgets('$name：跟手縮小但不下滑，取消後回位', (tester) async {
      final (nav: _, :route) = await openSheet(tester);
      final before = tester.getRect(find.text('sheet'));
      final sim = BackGestureSimulator();
      await sim.start();
      await sim.update(progress: 1);
      await tester.pump();
      expect(route.isPredictingBack, isTrue);
      expect(route.animation!.value, 1);
      expect(
        tester.getRect(find.text('sheet')).height,
        closeTo(before.height * (1 - 48 / 640), 0.01),
      );
      await sim.cancel();
      await tester.pumpAndSettle();
      expect(route.isPredictingBack, isFalse);
      expect(tester.getRect(find.text('sheet')), before);
    });

    testWidgets('$name：提交只關掉彈窗，不退下層頁面', (tester) async {
      final (:nav, route: _) = await openSheet(tester);
      final sim = BackGestureSimulator();
      await sim.start();
      await sim.update(progress: 0.6);
      await tester.pump();
      await sim.commit();
      await tester.pumpAndSettle();
      expect(find.text('sheet'), findsNothing);
      expect(find.text('open'), findsOneWidget);
      expect(nav.canPop(), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$name：禁止返回時不預覽', (tester) async {
      final (nav: _, :route) = await openSheet(tester, blocked: true);
      final sim = BackGestureSimulator();
      await sim.start();
      await tester.pump();
      expect(route.isPredictingBack, isFalse);
    });
  }
}
