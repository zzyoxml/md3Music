import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/glass/glass_mode.dart';
import 'package:kupod_musicdisk/core/layout/adaptive_navigator.dart';
import 'package:kupod_musicdisk/core/layout/covered_navigation.dart';
import 'package:kupod_musicdisk/core/layout/floating_chrome_drop.dart';
import 'package:kupod_musicdisk/core/layout/floating_nav_bar.dart';
import 'package:kupod_musicdisk/core/layout/ime_collapse.dart';
import 'package:kupod_musicdisk/core/layout/responsive_layout.dart';
import 'package:kupod_musicdisk/core/layout/responsive_shell.dart';
import 'package:kupod_musicdisk/core/services/desktop_lyric_service.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/modules/player/full_player_route.dart';
import 'package:kupod_musicdisk/modules/player/player_bar_progress_painter.dart';
import 'package:kupod_musicdisk/modules/player/secondary_mini_player.dart';
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/providers/tab_config_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/back_gesture.dart';

class _FakePlayer extends PlayerProvider {
  @override
  Song? get currentSong => Song(
    id: 's',
    title: '標題',
    artist: '歌手',
    album: '專輯',
    duration: const Duration(seconds: 60),
  );

  @override
  bool get isPlaying => false;

  @override
  Duration? get duration => const Duration(seconds: 60);
}

/// 手機直向、開著「二級頁隱藏底欄」：底欄屬於一級頁，被二級頁直接蓋住；播放器
/// 跟著同一條轉場進度縮成圓形。
void main() {
  Zone.root.run<void>(() => DesktopLyricService.instance);

  const phone = Size(400, 860);
  const gestureBar = 24.0;
  const statusBar = 30.0;

  late _FakePlayer player;
  late GlobalKey<ResponsiveShellState> shellKey;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    playerExpansion.value = 0;
    kSecondaryCoverProgress.value = 0;
    kHideNavBarOnSecondaryPages.value = true;
    kSecondaryPlayerDock.value = SecondaryPlayerDockSide.center;
    kLiquidGlassEnabled.value = false;
    player = _FakePlayer();
    shellKey = GlobalKey<ResponsiveShellState>();
  });

  tearDown(() {
    player.dispose();
    kLiquidGlassEnabled.value = false;
    kSecondaryCoverProgress.value = 0;
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    Size size = phone,
    Widget Function()? second,
    bool twoPane = false,
    bool list = false,
    NavigationDestinationLabelBehavior? labels,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.view.padding = const FakeViewPadding(
      top: statusBar,
      bottom: gestureBar,
    );
    tester.view.viewPadding = const FakeViewPadding(
      top: statusBar,
      bottom: gestureBar,
    );
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ChangeNotifierProvider(create: (_) => CarModeProvider()),
          ChangeNotifierProvider(create: (_) => DeviceProvider()),
          ChangeNotifierProvider(create: (_) => TabConfigProvider()),
        ],
        child: MaterialApp(
          theme: ThemeData(
            navigationBarTheme: NavigationBarThemeData(labelBehavior: labels),
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {
                TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
              },
            ),
          ),
          home: _Host(
            shellKey: shellKey,
            second: second,
            twoPane: twoPane,
            list: list,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder disc() => find.byType(SecondaryMiniPlayer);
  final navBar = find.byType(FloatingNavBar);

  /// 底欄看得見的那塊（完整一條或圓形）。
  Rect navRect(WidgetTester tester) => tester.getRect(
    find.descendant(of: navBar, matching: find.byType(Material)).first,
  );
  const restBottom = 860.0 - gestureBar - 12;

  Rect discRect(WidgetTester tester) => tester.getRect(
    find
        .descendant(of: disc(), matching: find.byType(Material))
        .first,
  );

  void expectClose(Rect a, Rect b, double tolerance) {
    expect(a.left, closeTo(b.left, tolerance));
    expect(a.top, closeTo(b.top, tolerance));
    expect(a.width, closeTo(b.width, tolerance));
    expect(a.height, closeTo(b.height, tolerance));
  }

  testWidgets('底欄懸浮在一級頁上：推入時位置不變，由二級頁蓋住', (tester) async {
    await pumpApp(tester);
    final before = navRect(tester);
    expect(before.height, 64);
    expect(before.bottom, restBottom);
    expect(before.center.dx, closeTo(phone.width / 2, 0.1));
    expect(before.left, greaterThanOrEqualTo(16));
    expect(discRect(tester).bottom, closeTo(before.top - 12, 0.5));

    await tester.tap(find.text('push'));
    await tester.pump();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (navBar.evaluate().isEmpty) continue;
      expect(navRect(tester).size, before.size, reason: '底欄本身不收縮');
    }
    await tester.pumpAndSettle();
    expect(navBar, findsNothing, reason: '蓋滿後一級頁不再顯示');
    expect(
      tester.getRect(find.byKey(const Key('second'))).bottom,
      phone.height,
      reason: '二級頁鋪滿到螢幕底',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('底欄不吃狀態列高度，圖示完整留在底欄內', (tester) async {
    await pumpApp(tester);
    final bar = navRect(tester);
    final icon = tester.getRect(find.byIcon(Icons.home));
    expect(icon.top, greaterThan(bar.top));
    expect(icon.bottom, lessThan(bar.bottom));
  });

  testWidgets('往下滑：底欄跟手滑出、播放器縮成圓形、加號落到同一排，往回滑還原', (tester) async {
    await pumpApp(tester, list: true);
    final nav0 = navRect(tester);
    final player0 = discRect(tester);
    final fab = find.byKey(const Key('fab'));
    final fab0 = tester.getRect(fab);
    expect(fab0.bottom, lessThan(player0.top), reason: '展開時在播放器上方');

    final drag = await tester.startGesture(const Offset(200, 400));
    await drag.moveBy(const Offset(0, -20));
    await tester.pump();
    var nav = navRect(tester);
    var player = discRect(tester);
    var button = tester.getRect(fab);
    for (var i = 0; i < 10; i++) {
      await drag.moveBy(const Offset(0, -10));
      await tester.pump();
      expect(navRect(tester).top, greaterThanOrEqualTo(nav.top));
      expect(discRect(tester).width, lessThanOrEqualTo(player.width));
      expect(tester.getRect(fab).top, greaterThanOrEqualTo(button.top));
      nav = navRect(tester);
      player = discRect(tester);
      button = tester.getRect(fab);
      expect(nav.overlaps(player), isFalse);
      expect(button.overlaps(player), isFalse);
    }
    // 手指往回，也跟著往回。
    await drag.moveBy(const Offset(0, 50));
    await tester.pump();
    expect(navRect(tester).top, lessThan(nav.top));
    expect(discRect(tester).width, greaterThan(player.width));
    expect(tester.getRect(fab).top, lessThan(button.top));

    await drag.moveBy(const Offset(0, -120));
    await drag.up();
    await tester.pumpAndSettle();
    expect(
      navRect(tester).top,
      greaterThanOrEqualTo(phone.height + kFloatingNavShadowExtent - 0.01),
      reason: '陰影也要離開畫面',
    );
    expect(discRect(tester).size, const Size(64, 64));
    expect(discRect(tester).bottom, closeTo(restBottom, 0.5));
    expect(
      tester.getCenter(fab).dy,
      closeTo(discRect(tester).center.dy, 0.5),
    );

    await tester.drag(find.byKey(const Key('root')), const Offset(0, 140));
    await tester.pumpAndSettle();
    expectClose(navRect(tester), nav0, 0.5);
    expectClose(discRect(tester), player0, 0.5);
    expectClose(tester.getRect(fab), fab0, 0.5);
    expect(tester.takeException(), isNull);
  });

  testWidgets('收起後點播放器的圓，底欄一起回來', (tester) async {
    await pumpApp(tester, list: true);
    final nav0 = navRect(tester);
    await tester.drag(find.byKey(const Key('root')), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(navRect(tester).top, greaterThanOrEqualTo(phone.height));
    await tester.tapAt(discRect(tester).center);
    await tester.pumpAndSettle();
    expectClose(navRect(tester), nav0, 0.5);
    expect(discRect(tester).width, phone.width - 32);
  });

  testWidgets('播放器停在右邊時，加號留在它上方', (tester) async {
    kSecondaryPlayerDock.value = SecondaryPlayerDockSide.right;
    await pumpApp(tester, list: true);
    await tester.drag(find.byKey(const Key('root')), const Offset(0, -200));
    await tester.pumpAndSettle();
    final fab = tester.getRect(find.byKey(const Key('fab')));
    expect(fab.bottom, lessThan(discRect(tester).top));
    expect(fab.bottom, greaterThan(discRect(tester).top - 40));
  });

  testWidgets('二級頁上加號與圓形同一排，點開膠囊時讓開', (tester) async {
    await pumpApp(tester, second: () => const _ListPage(key: Key('second')));
    await tester.tap(find.text('push'));
    await tester.pumpAndSettle();
    final fab = find.byKey(const Key('fab'));
    expect(
      tester.getCenter(fab).dy,
      closeTo(discRect(tester).center.dy, 0.5),
    );
    await tester.tapAt(discRect(tester).center);
    await tester.pumpAndSettle();
    expect(tester.getRect(fab).bottom, lessThan(discRect(tester).top));
  });

  testWidgets('播放器隨轉場縮成圓形並下沉', (tester) async {
    await pumpApp(tester);
    var last = discRect(tester);
    await tester.tap(find.text('push'));
    await tester.pump();
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final rect = discRect(tester);
      expect(rect.width, lessThanOrEqualTo(last.width + 0.01));
      expect(rect.bottom, greaterThanOrEqualTo(last.bottom - 0.01));
      last = rect;
    }
    await tester.pumpAndSettle();
    final settled = discRect(tester);
    expect(settled.size, const Size(64, 64));
    expect(settled.center.dx, closeTo(phone.width / 2, 0.5));
    expect(settled.bottom, closeTo(restBottom, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('返回手勢：形狀跟手，取消回到圓形，提交接著展開不回跳', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('push'));
    await tester.pumpAndSettle();
    final gesture = BackGestureSimulator();

    await gesture.start();
    await tester.pump();
    var last = 64.0;
    for (final p in [0.25, 0.5, 0.75, 1.0]) {
      await gesture.update(progress: p);
      await tester.pump();
      await tester.pump();
      final width = discRect(tester).width;
      expect(width, greaterThan(last));
      last = width;
    }
    expect(kSecondaryCoverProgress.value, closeTo(1 - kCoverGestureShare, 0.02));

    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(kSecondaryCoverProgress.value, 1);
    expect(discRect(tester).size, const Size(64, 64));

    await gesture.start();
    await tester.pump();
    await gesture.update(progress: 1);
    await tester.pump();
    await tester.pump();
    last = discRect(tester).width;
    await gesture.commit();
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final width = discRect(tester).width;
      expect(width, greaterThanOrEqualTo(last - 0.01));
      last = width;
    }
    await tester.pumpAndSettle();
    expect(kSecondaryCoverProgress.value, 0);
    expect(discRect(tester).width, phone.width - 32);
    expect(navBar, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('點圓形展開成膠囊，往下看又收回圓形', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('push'));
    await tester.pumpAndSettle();
    await tester.tapAt(discRect(tester).center);
    await tester.pumpAndSettle();
    expect(discRect(tester).width, phone.width - 32);

    await tester.drag(find.byKey(const Key('second')), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(discRect(tester).width, 64);
  });

  testWidgets('一級頁是膠囊時，同一顆膠囊跟著進度收成圓形', (tester) async {
    await pumpApp(tester);
    final nav = navRect(tester);
    final start = discRect(tester);
    expect(start.width, phone.width - 32);
    expect(start.bottom, closeTo(nav.top - 12, 0.5));

    await tester.tap(find.text('push'));
    await tester.pumpAndSettle();
    expect(discRect(tester).size, const Size(64, 64));
    expect(
      discRect(tester).bottom,
      closeTo(phone.height - gestureBar - 12, 0.5),
    );

    final gesture = BackGestureSimulator();
    await gesture.start();
    await tester.pump();
    await gesture.update(progress: 1);
    await tester.pump();
    await tester.pump();
    final pulled = discRect(tester);
    expect(pulled.width, greaterThan(64));
    expect(pulled.bottom, lessThan(phone.height - gestureBar - 12));
    await gesture.commit();
    await tester.pumpAndSettle();
    expectClose(discRect(tester), start, 0.5);
  });

  testWidgets('設定類頁面不放播放器，隨頁面進場沉到螢幕外', (tester) async {
    await pumpApp(
      tester,
      second: () => const ResidentBarSuppressor(child: _SecondPage()),
    );
    await tester.tap(find.text('push'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(disc(), findsNothing);
  });

  for (final hide in [true, false]) {
    testWidgets('長按底欄項目：名稱浮在播放器上面，不被蓋住 hide=$hide', (tester) async {
      kHideNavBarOnSecondaryPages.value = hide;
      await pumpApp(
        tester,
        labels: NavigationDestinationLabelBehavior.onlyShowSelected,
      );
      // 目前頁的名稱已經在底欄上，長按不再重複提示。
      await tester.longPress(
        find.descendant(of: navBar, matching: find.byIcon(Icons.home)),
      );
      await tester.pump();
      expect(find.text('甲'), findsOneWidget);

      final item = find.descendant(
        of: navBar,
        matching: find.byIcon(Icons.search),
      );
      await tester.longPress(item);
      await tester.pump();

      final tip = find.text('乙');
      expect(tip, findsOneWidget);
      double opacity() => tester
          .widget<FadeTransition>(
            find.ancestor(of: tip, matching: find.byType(FadeTransition)).first,
          )
          .opacity
          .value;
      expect(opacity(), 0);
      await tester.pump(const Duration(milliseconds: 75));
      expect(opacity(), inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 100));
      expect(opacity(), 1);
      // 提示畫在根 Overlay：與播放器重疊也在它上面。
      final theater = _theaterOf(tester.renderObject(tip));
      expect(theater, isNotNull);
      expect(theater, same(_theaterOf(tester.renderObject(disc()))));
      expect(tester.getRect(tip).bottom, lessThan(navRect(tester).top + 8));

      // 放開 1.5 秒後淡出，播完才移除。
      await tester.pump(const Duration(milliseconds: 1500));
      await tester.pump(const Duration(milliseconds: 50));
      expect(opacity(), inExclusiveRange(0, 1));
      await tester.pumpAndSettle();
      expect(tip, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('切換 tab 時底欄搬到新分頁，只有一份', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('乙'));
    await tester.pumpAndSettle();
    expect(find.byType(FloatingNavBar), findsOneWidget);
    expect(navRect(tester).bottom, restBottom);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('push').hitTestable());
    await tester.pumpAndSettle();
    expect(kSecondaryCoverProgress.value, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('液態玻璃：底欄同樣被蓋住，膠囊收成圓形', (tester) async {
    if (!kLiquidGlassSupported) return;
    kLiquidGlassEnabled.value = true;
    await pumpApp(tester);
    await tester.tap(find.text('push'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(kSecondaryCoverProgress.value, 1);
    expect(disc(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final glass in [false, if (kLiquidGlassSupported) true]) {
    testWidgets('鍵盤彈出：播放器留在原位由鍵盤蓋住，收起後還在 glass=$glass', (tester) async {
      kLiquidGlassEnabled.value = glass;
      await pumpApp(tester);
      Rect player() => tester.getRect(disc());
      final before = player();
      Future<void> keyboard(double height) async {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        tester.view.padding = FakeViewPadding(
          top: statusBar,
          bottom: height > gestureBar ? 0 : gestureBar - height,
        );
        await tester.pump();
      }

      for (final height in [10.0, 60.0, 160.0, 300.0]) {
        await keyboard(height);
        kTextInputFocused.value = true;
        await tester.pump(const Duration(milliseconds: 600));
        expectClose(player(), before, 0.01);
      }
      // 焦點沒放掉也要看得到播放器。
      await keyboard(0);
      await tester.pump(const Duration(milliseconds: 600));
      expectClose(player(), before, 0.01);
      expect(tester.takeException(), isNull);
      kTextInputFocused.value = false;
    });
  }

  testWidgets('帶著輸入焦點切換 tab：放掉焦點，播放器照常顯示', (tester) async {
    kHideNavBarOnSecondaryPages.value = false;
    await pumpApp(
      tester,
      second: () => const Scaffold(
        body: SafeArea(child: TextField(autofocus: true)),
      ),
    );
    await tester.tap(find.text('push'));
    await tester.pumpAndSettle();
    expect(kTextInputFocused.value, isTrue);
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    expect(kTextInputFocused.value, isFalse);
    expect(disc(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('收藏等雙欄頁在手機上：詳情頁同樣蓋住底欄並縮成圓形', (tester) async {
    await pumpApp(tester, twoPane: true);
    await tester.tap(find.text('detail'));
    await tester.pumpAndSettle();
    expect(kSecondaryCoverProgress.value, 1);
    expect(discRect(tester).size, const Size(64, 64));
    expect(
      tester.getRect(find.byKey(const Key('second'))).bottom,
      phone.height,
    );

    final gesture = BackGestureSimulator();
    await gesture.start();
    await tester.pump();
    await gesture.update(progress: 1);
    await tester.pump();
    await tester.pump();
    expect(kSecondaryCoverProgress.value, lessThan(1));
    await gesture.commit();
    await tester.pumpAndSettle();
    expect(kSecondaryCoverProgress.value, 0);
    expect(find.byType(FloatingNavBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('在二級頁轉成橫向再轉回來，底欄與播放器都正常', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('push'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = Size(phone.height, phone.width);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = phone;
    await tester.pumpAndSettle();
    expect(discRect(tester).size, const Size(64, 64));
    Navigator.of(tester.element(find.byKey(const Key('second')))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(FloatingNavBar), findsOneWidget);
    expect(discRect(tester).width, phone.width - 32);
    expect(tester.takeException(), isNull);
  });

  test('進度環：直線端等於整條頂邊，圓形端兩側都有間隙、順時針從頂端開始', () {
    const size = Size(64, 64);
    final metric = playerRingPath(
      size,
      inset: 1.5,
      radius: 32,
    ).computeMetrics().first;
    final start = metric.getTangentForOffset(0)!.position;
    final quarter = metric.getTangentForOffset(metric.length / 4)!.position;
    expect(start.dx, closeTo(32, 0.1));
    expect(start.dy, closeTo(1.5, 0.1));
    expect(quarter.dx, greaterThan(60));

    final ring = resolvePlayerRingSegments(
      length: 200,
      lineLength: 62,
      wrap: 1,
      progress: 0.5,
      stroke: 3,
    );
    expect(ring.activeEnd, 100);
    expect(ring.trackStart, 107);
    expect(ring.trackEnd, 193);

    final line = resolvePlayerRingSegments(
      length: 900,
      lineLength: 400,
      wrap: 0,
      progress: 0.5,
      stroke: 2,
    );
    expect(line.activeEnd, 200);
    expect(line.trackEnd, 399);
  });

  group('關閉「二級頁隱藏底欄」：底欄浮在所有頁面上', () {
    setUp(() => kHideNavBarOnSecondaryPages.value = false);

    testWidgets('進出二級頁時底欄與播放器都不動，內容讓出底部', (tester) async {
      await pumpApp(tester, second: () => const _ListPage(key: Key('second')));
      final nav = navRect(tester);
      final player = discRect(tester);
      expect(nav.bottom, restBottom);
      expect(player.bottom, closeTo(nav.top - 12, 0.5));

      await tester.tap(find.text('push'));
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(navBar, findsOneWidget);
        expect(navRect(tester), nav);
        expect(discRect(tester), player);
      }
      await tester.pumpAndSettle();
      expect(navRect(tester), nav);
      expect(
        tester.getRect(find.byKey(const Key('second'))).bottom,
        phone.height,
        reason: '頁面鋪滿，底欄浮在上面',
      );
      expect(
        tester.getRect(find.byKey(const Key('fab'))).bottom,
        lessThan(player.top),
      );
      final list = tester.element(find.byType(ListView));
      expect(
        MediaQuery.paddingOf(list).bottom,
        closeTo(phone.height - player.top, 0.5),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('二級頁上往下滑：同樣滑出、縮成圓形，加號落下，往回滑還原', (tester) async {
      await pumpApp(tester, second: () => const _ListPage(key: Key('second')));
      await tester.tap(find.text('push'));
      await tester.pumpAndSettle();
      final nav = navRect(tester);
      final fab = find.byKey(const Key('fab'));
      await tester.drag(find.byKey(const Key('root')), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(navRect(tester).top, greaterThanOrEqualTo(phone.height));
      expect(discRect(tester).size, const Size(64, 64));
      expect(
        tester.getCenter(fab).dy,
        closeTo(discRect(tester).center.dy, 0.5),
      );
      await tester.drag(find.byKey(const Key('root')), const Offset(0, 140));
      await tester.pumpAndSettle();
      expectClose(navRect(tester), nav, 0.5);
    });

    testWidgets('底欄滑走後返回上一頁，底欄自動回來', (tester) async {
      await pumpApp(tester, second: () => const _ListPage(key: Key('second')));
      final nav = navRect(tester);
      await tester.tap(find.text('push'));
      await tester.pumpAndSettle();
      await tester.drag(find.byKey(const Key('root')), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(navRect(tester).top, greaterThanOrEqualTo(phone.height));
      Navigator.of(tester.element(find.byKey(const Key('second')))).pop();
      await tester.pumpAndSettle();
      expectClose(navRect(tester), nav, 0.5);
    });

    testWidgets('停在二級頁時切換開關，兩種版面互換且頁面不重建', (tester) async {
      await pumpApp(tester, second: () => const _ListPage(key: Key('second')));
      await tester.tap(find.text('push'));
      await tester.pumpAndSettle();
      final scroll = tester.state(find.byType(Scrollable).last);
      kHideNavBarOnSecondaryPages.value = true;
      await tester.pumpAndSettle();
      expect(navBar, findsNothing);
      expect(discRect(tester).size, const Size(64, 64));
      expect(tester.state(find.byType(Scrollable).last), same(scroll));
      kHideNavBarOnSecondaryPages.value = false;
      await tester.pumpAndSettle();
      expect(navBar, findsOneWidget);
      expect(navRect(tester).bottom, restBottom);
      expect(discRect(tester).width, phone.width - 32);
      expect(tester.takeException(), isNull);
    });

    testWidgets('雙欄頁的詳情頁上也看得到底欄', (tester) async {
      await pumpApp(tester, twoPane: true);
      await tester.tap(find.text('detail'));
      await tester.pumpAndSettle();
      expect(navRect(tester).bottom, restBottom);
      expect(discRect(tester).width, phone.width - 32);
      expect(tester.takeException(), isNull);
    });
  });
}

/// [object] 所在的 Overlay 的 render object。
RenderObject? _theaterOf(RenderObject object) {
  RenderObject? parent = object.parent;
  while (parent != null &&
      !parent.runtimeType.toString().contains('RenderTheater')) {
    parent = parent.parent;
  }
  return parent;
}

class _Host extends StatefulWidget {
  const _Host({
    required this.shellKey,
    this.second,
    this.twoPane = false,
    this.list = false,
  });

  final bool twoPane;
  final bool list;

  final GlobalKey<ResponsiveShellState> shellKey;
  final Widget Function()? second;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late final _tabs = [
    TabItem(
      id: widget.twoPane ? 'favorites' : 'a',
      label: '甲',
      pinnedTitle: true,
    ),
    const TabItem(id: 'b', label: '乙', pinnedTitle: true),
  ];
  int _index = 0;
  bool _secondary = false;

  @override
  void initState() {
    super.initState();
    kHideNavBarOnSecondaryPages.addListener(_rebuild);
  }

  @override
  void dispose() {
    kHideNavBarOnSecondaryPages.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() => setState(() {});

  @override
  Widget build(BuildContext context) => ResponsiveScaffold(
    destinations: const [
      NavigationDestination(icon: Icon(Icons.home), label: '甲'),
      NavigationDestination(icon: Icon(Icons.search), label: '乙'),
    ],
    railDestinations: const [
      NavigationRailDestination(icon: Icon(Icons.home), label: Text('甲')),
      NavigationRailDestination(icon: Icon(Icons.search), label: Text('乙')),
    ],
    drawerDestinations: const [],
    selectedIndex: _index,
    onDestinationSelected: (i) => setState(() => _index = i),
    hideNavigation: _secondary && kHideNavBarOnSecondaryPages.value,
    secondaryCover: kSecondaryCoverProgress,
    scrollCollapseEnabled:
        !_secondary || !kHideNavBarOnSecondaryPages.value,
    body: SecondaryMiniPlayerHost(
      ownsBottomBar: true,
      tabId: _tabs[_index].id,
      child: ResponsiveShell(
        key: widget.shellKey,
        visibleTabs: _tabs,
        selectedIndex: _index,
        onSecondaryRouteChanged: (v) => setState(() => _secondary = v),
        pageBuilder: (_, _) => widget.list
            ? const _ListPage()
            : Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => widget.twoPane
                  ? TextButton(
                      onPressed: () => AdaptiveNav.openDetail<void>(
                        context,
                        (_) => const _SecondPage(),
                      ),
                      child: const Text('detail'),
                    )
                  : TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        widget.second?.call() ?? const _SecondPage(),
                  ),
                ),
                child: const Text('push'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _SecondPage extends StatelessWidget {
  const _SecondPage();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: ListView.builder(
      key: const Key('second'),
      itemCount: 60,
      itemBuilder: (_, i) => ListTile(title: Text('第 $i 列')),
    ),
  );
}

/// 和本地音樂頁同樣方式擺放加號的列表頁。
class _ListPage extends StatelessWidget {
  const _ListPage({super.key});

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final inset = mq.padding.bottom - mq.viewPadding.bottom;
    return Scaffold(
      floatingActionButton: FloatingChromeDrop(
        besidePlayer: true,
        reserve: inset,
        gap: 12,
        builder: (context, drop, child) => Padding(
          padding: EdgeInsets.only(bottom: inset + 12 - drop),
          child: child,
        ),
        child: const SizedBox.square(key: Key('fab'), dimension: 56),
      ),
      body: ListView.builder(
        key: const Key('root'),
        itemCount: 60,
        itemBuilder: (_, i) => ListTile(title: Text('第 $i 列')),
      ),
    );
  }
}
