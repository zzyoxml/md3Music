import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kupod_musicdisk/core/layout/bottom_chrome_sink.dart';
import 'package:kupod_musicdisk/core/navigation/back_coordinator.dart';
import 'package:kupod_musicdisk/core/navigation/back_intent.dart';
import 'package:kupod_musicdisk/core/services/desktop_lyric_service.dart';
import 'package:kupod_musicdisk/core/widgets/page_reveal_backdrop.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/modules/player/full_player_route.dart';
import 'package:kupod_musicdisk/modules/player/player_cover_morph.dart';
import 'package:kupod_musicdisk/modules/player/player_cover_morph_layer.dart';
import 'package:kupod_musicdisk/modules/player/secondary_mini_player.dart';
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';

class _FakePlayer extends PlayerProvider {
  @override
  Song? get currentSong => Song(
    id: 's0',
    title: '标题',
    artist: 'artist',
    album: 'album',
    duration: const Duration(seconds: 60),
  );

  @override
  bool get isPlaying => false;
}

const Size _kLandscape = Size(869, 400);
const Size _kPortrait = Size(400, 869);

/// 播放页里转屏后收起：封面 / 歌名必须飞向**当前视口**里的胶囊。
///
/// 播放页铺满时胶囊封面被 `Opacity(0)` 包住、不 paint，探针不会更新登记簿；
/// 落点要由路由在收起动作开始、进度仍为 1 时重测。
void main() {
  Zone.root.run<void>(() => DesktopLyricService.instance);

  late ValueNotifier<bool> collapsed;
  late GlobalKey<NavigatorState> nav;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    playerExpansion.value = 0.0;
    collapsed = ValueNotifier<bool>(false);
    nav = GlobalKey<NavigatorState>();
  });

  tearDown(() {
    collapsed.dispose();
    playerExpansion.value = 0.0;
    PlayerPanelSignal.publishAnchor(top: 0, bottom: 0);
    PlayerCoverMorphBus.instance.reset();
  });

  Widget bar() => SecondaryMiniPlayer(
    collapsed: collapsed,
    onRequestExpand: () {},
  );

  Widget pageWithBar() => Stack(
    fit: StackFit.expand,
    children: <Widget>[
      Positioned(left: 0, right: 0, bottom: 0, child: bar()),
    ],
  );

  /// [scaled]：胶囊挂在页面里（专辑 / 歌手等二级页），会随内容区一起缩小；
  /// 底部留 100 让内容区中心不与屏幕中心重合，换算错了参照系就会露馅。
  Widget host({required bool scaled, bool hiddenTab = false}) {
    Widget page = KeyedSubtree(key: GlobalKey(), child: pageWithBar());
    if (hiddenTab) {
      page = Stack(
        fit: StackFit.expand,
        children: <Widget>[
          page,
          // 与 ResponsiveShell 同构：后台 tab 保活在树上，TickerMode 关闭。
          Visibility.maintain(
            visible: false,
            child: TickerMode(
              enabled: false,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 200),
                child: pageWithBar(),
              ),
            ),
          ),
        ],
      );
    }
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerProvider>(create: (_) => _FakePlayer()),
        ChangeNotifierProvider<CarModeProvider>(
          create: (_) => CarModeProvider(),
        ),
        ChangeNotifierProvider<DeviceProvider>(create: (_) => DeviceProvider()),
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        navigatorKey: nav,
        builder: (_, child) => Stack(
          fit: StackFit.expand,
          children: <Widget>[child!, const PlayerCoverMorphLayer()],
        ),
        home: Scaffold(
          body: scaled
              ? Padding(
                  padding: const EdgeInsets.only(bottom: 100),
                  child: PageRevealBackdrop(
                    expansion: playerExpansion,
                    child: page,
                  ),
                )
              : page,
        ),
      ),
    );
  }

  void setViewport(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
  }

  void expectRect(Rect? actual, Rect expected, String reason) {
    expect(actual, isNotNull, reason: reason);
    expect(actual!.left, closeTo(expected.left, 0.5), reason: reason);
    expect(actual.top, closeTo(expected.top, 0.5), reason: reason);
    expect(actual.width, closeTo(expected.width, 0.5), reason: reason);
    expect(actual.height, closeTo(expected.height, 0.5), reason: reason);
  }

  Future<DraggablePlayerRoute<void>> openThenRotate(
    WidgetTester tester,
    Widget app, {
    required Size from,
    required Size to,
  }) async {
    final bus = PlayerCoverMorphBus.instance;
    setViewport(tester, from);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();

    // 形变层真的接管，胶囊封面才会全程 Opacity(0)（生产形态）。
    bus.settledRect = const Rect.fromLTWH(50, 100, 300, 300);
    bus.settledTextRect = const Rect.fromLTWH(50, 420, 300, 50);
    bus.eligible = true;
    bus.textEligible = true;

    final route = DraggablePlayerRoute<void>(
      builder: (_) => const SizedBox.expand(),
    );
    unawaited(nav.currentState!.push(route));
    await tester.pumpAndSettle();
    expect(playerExpansion.value, 1.0);

    final Rect stale = bus.miniRect!;
    setViewport(tester, to);
    await tester.pumpAndSettle();
    expect(bus.miniRect, stale, reason: '前置条件：转屏本身不会更新落点');
    return route;
  }

  /// 收起结束、胶囊回到静止原位之后的真实矩形。
  Future<({Rect cover, Rect text})> settledTruth(WidgetTester tester) async {
    await tester.pumpAndSettle();
    expect(playerExpansion.value, 0.0);
    final bus = PlayerCoverMorphBus.instance;
    bus.remeasureMiniSources();
    return (cover: bus.miniRect!, text: bus.miniTextRect!);
  }

  PredictiveBackEvent backEvent(double progress) =>
      PredictiveBackEvent.fromMap(<String, dynamic>{
        'touchOffset': <double>[5, 300],
        'progress': progress,
        'swipeEdge': 0,
      });

  /// 走 App 真正的入口：协调器按栈顶路由解析目标，再由它驱动路由。
  /// 播放器路由有自己的跟手过渡（`StateBackPredictable`），只直接调路由方法
  /// 会测不到真机上的那条路径。
  BackCoordinator coordinatorFor(DraggablePlayerRoute<void> route) {
    final coordinator = BackCoordinator(
      resolver: () => intentForTopRoute(route, nav.currentState),
      isEnabled: () => true,
      platformOverride: TargetPlatform.android,
    );
    addTearDown(coordinator.dispose);
    return coordinator;
  }

  late BackCoordinator coordinator;

  final exits = <String, Future<void> Function(DraggablePlayerRoute<void>)>{
    '下拉': (route) async {
      route.beginDrag();
      route.controller.value = 1.0;
      route.controller.value = 0.9;
    },
    '按钮': (route) async => route.dismiss(),
    '系统返回': (route) async => nav.currentState!.pop(),
    '返回手势': (route) async {
      coordinator = coordinatorFor(route);
      expect(coordinator.handleStartBackGesture(backEvent(0.05)), isTrue);
      coordinator.handleUpdateBackGestureProgress(backEvent(0.8));
    },
  };

  for (final (String name, Size from, Size to) in <(String, Size, Size)>[
    ('横转竖', _kLandscape, _kPortrait),
    ('竖转横', _kPortrait, _kLandscape),
  ]) {
    for (final exit in exits.entries) {
      for (final bool scaled in <bool>[false, true]) {
        testWidgets('$name + ${exit.key}（内容区缩放: $scaled）：落点是当前视口', (
          tester,
        ) async {
          final bus = PlayerCoverMorphBus.instance;
          final route = await openThenRotate(
            tester,
            host(scaled: scaled),
            from: from,
            to: to,
          );

          await exit.value(route);
          final Rect cover = bus.miniRect!;
          final Rect text = bus.miniTextRect!;

          if (exit.key == '下拉') route.dismiss();
          if (exit.key == '返回手势') {
            // 手势途中已经在画飞行封面，松手后再继续收起。
            await tester.pump();
            coordinator.handleCommitBackGesture();
          }
          final truth = await settledTruth(tester);
          expectRect(cover, truth.cover, '封面落点');
          expectRect(text, truth.text, '歌名落点');

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 1));
        });
      }
    }
  }

  testWidgets('下拉途中松手收起：不再重测', (tester) async {
    final bus = PlayerCoverMorphBus.instance;
    final route = await openThenRotate(
      tester,
      host(scaled: false),
      from: _kLandscape,
      to: _kPortrait,
    );
    route.beginDrag();
    route.controller.value = 0.6;
    await tester.pump();
    const Rect sentinel = Rect.fromLTWH(1, 2, 3, 4);
    bus.miniRect = sentinel;
    route.dismiss();
    expect(bus.miniRect, sentinel);

    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('后台 tab 保活的胶囊不参与重测', (tester) async {
    final bus = PlayerCoverMorphBus.instance;
    final route = await openThenRotate(
      tester,
      host(scaled: false, hiddenTab: true),
      from: _kLandscape,
      to: _kPortrait,
    );
    route.dismiss();
    // 前台胶囊：底距 12，封面 58 在 64 高的胶囊里居中。
    expect(bus.miniRect!.bottom, closeTo(_kPortrait.height - 15, 0.5));

    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
