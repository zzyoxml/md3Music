import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/layout/adaptive_navigator.dart';
import 'package:kupod_musicdisk/core/layout/ui_density.dart';
import 'package:kupod_musicdisk/core/navigation/back_coordinator.dart';
import 'package:kupod_musicdisk/core/navigation/back_intent.dart';
import 'package:kupod_musicdisk/core/navigation/back_target_registry.dart';
import 'package:kupod_musicdisk/core/navigation/predictive_back_transition_builder.dart';
import 'package:kupod_musicdisk/core/theme/app_theme.dart';
import 'package:kupod_musicdisk/core/widgets/app_background.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:kupod_musicdisk/widgets/playlist_cover_hero.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/back_gesture.dart';

/// 預測性返回常駐後，與它並存的功能：封面連貫過渡、自訂壁紙、對話框。
void main() {
  late BackTargetRegistry registry;

  void attach(NavigatorState? Function() nav) {
    registry = BackTargetRegistry();
    final coordinator = BackCoordinator(
      registry: registry,
      platformOverride: TargetPlatform.android,
      resolver: () => intentForTopRoute(registry.rootTopRoute, nav()),
    )..attach();
    addTearDown(coordinator.dispose);
  }

  testWidgets('雙欄封面：手勢取消與提交都不起飛，封面不消失', (tester) async {
    final bus = PlaylistCoverFlightBus.instance..debugReset();
    addTearDown(bus.debugReset);
    final pane = GlobalKey<NavigatorState>();
    attach(() => pane.currentState);
    Widget cover(double size) => SizedBox.square(
      dimension: size,
      child: PlaylistCoverHero(
        tag: playlistCoverHeroTag('1'),
        radius: BorderRadius.zero,
        child: const ColoredBox(color: Colors.red),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPaneScope(
          detailKey: pane,
          child: Stack(
            children: [
              Column(
                children: [
                  cover(52),
                  Expanded(
                    child: Navigator(
                      key: pane,
                      observers: [registry.rootObserver],
                      onGenerateRoute: (s) => MaterialPageRoute<void>(
                        settings: s,
                        builder: (_) => const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ],
              ),
              const PlaylistCoverFlightLayer(),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    pane.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => Center(child: cover(140))),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 160));
    expect(bus.flights, isEmpty);

    double coverOpacity() => tester
        .widget<Opacity>(
          find
              .descendant(
                of: find.byType(PlaylistCoverHero).last,
                matching: find.byType(Opacity),
              )
              .first,
        )
        .opacity;

    final sim = BackGestureSimulator();
    await sim.start();
    for (final p in [0.2, 0.5]) {
      await sim.update(progress: p);
      await tester.pump(const Duration(milliseconds: 16));
      expect(bus.flights, isEmpty);
      expect(coverOpacity(), 1);
    }
    await sim.cancel();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(bus.flights, isEmpty);
      expect(coverOpacity(), 1);
    }
    await tester.pumpAndSettle();

    await sim.start();
    await sim.update(progress: 0.5);
    await sim.commit();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(bus.flights, isEmpty);
    }
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistCoverHero), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('單欄封面：手勢返回不觸發 Hero 飛行', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    attach(() => nav.currentState);
    const shuttle = Key('shuttle');
    Widget hero() => Hero(
      tag: 'cover',
      flightShuttleBuilder: (_, _, _, _, _) => const SizedBox(key: shuttle),
      child: const SizedBox.square(dimension: 80),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightThemeFromSeed(
          Colors.blue,
        ).copyWith(platform: TargetPlatform.android),
        navigatorKey: nav,
        navigatorObservers: [registry.rootObserver],
        home: Align(alignment: Alignment.topLeft, child: hero()),
      ),
    );
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => Center(child: hero())),
    );
    await tester.pumpAndSettle();
    final sim = BackGestureSimulator();
    await sim.start();
    await sim.update(progress: 0.5);
    await tester.pump();
    expect(find.byKey(shuttle), findsNothing);
    await sim.commit();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byKey(shuttle), findsNothing);
    }
    await tester.pumpAndSettle();
    expect(nav.currentState!.canPop(), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自訂壁紙：手勢全程自帶壁紙，並與整屏壁紙對齊', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final theme = ThemeProvider();
    await theme.backgroundSettingsReady;
    await theme.setUseBackgroundImage(true);
    addTearDown(theme.dispose);
    final progress = ValueNotifier<double>(0);
    addTearDown(progress.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: theme,
        child: MaterialApp(
          home: DisplayScaleAnchor(
            child: Padding(
              // 模擬雙欄：面板從 x=300 開始。
              padding: const EdgeInsets.only(left: 300),
              child: AnimatedBuilder(
                animation: progress,
                builder: (context, _) => buildAppPredictiveBackVisual(
                  context: context,
                  progress: progress.value,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final bg = find.byType(AppBackground);
    expect(bg, findsOneWidget, reason: '進度 0 也要遮住上一頁');
    expect(tester.getRect(bg), const Rect.fromLTWH(0, 0, 800, 600));
    progress.value = 0.5;
    await tester.pump();
    expect(bg, findsOneWidget);
    expect(tester.getSize(bg), const Size(800, 600));

    await theme.setUseBackgroundImage(false);
    await tester.pump();
    expect(bg, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('對話框：跟手淡出，取消恢復，提交關閉', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    attach(() => nav.currentState);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        navigatorObservers: [registry.rootObserver],
        home: const Scaffold(),
      ),
    );
    showDialog<void>(
      context: nav.currentContext!,
      builder: (_) => const AlertDialog(title: Text('標題')),
    );
    await tester.pumpAndSettle();
    double fade() => tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: find.text('標題'),
            matching: find.byType(FadeTransition),
          ),
        )
        .map((w) => w.opacity.value)
        .reduce((a, b) => a * b);
    expect(fade(), 1);
    final sim = BackGestureSimulator();
    await sim.start();
    await sim.update(progress: 0.6);
    await tester.pump();
    expect(fade(), inExclusiveRange(0, 1));
    await sim.cancel();
    await tester.pumpAndSettle();
    expect(fade(), 1);
    await sim.start();
    await sim.update(progress: 0.6);
    await sim.commit();
    await tester.pumpAndSettle();
    expect(find.text('標題'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
