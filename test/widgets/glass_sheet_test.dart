import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kupod_musicdisk/core/glass/glass_layer.dart';
import 'package:kupod_musicdisk/core/glass/glass_localizations.dart';
import 'package:kupod_musicdisk/core/glass/glass_mode.dart';
import 'package:kupod_musicdisk/core/glass/glass_style.dart';
import 'package:kupod_musicdisk/core/layout/bottom_chrome_scope.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/main.dart' show appNavigatorKey;
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/widgets/glass/glass_sheet.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';

/// 有歌在播的测试用 PlayerProvider：悬浮胶囊的可见条件之一。
class _PlayerWithSong extends PlayerProvider {
  @override
  Song? get currentSong => Song(
        id: 'test-song',
        title: '测试歌曲',
        artist: '测试歌手',
        album: '测试专辑',
        duration: const Duration(minutes: 3),
        isOnline: false,
      );
}

/// 弹层面板的**底部避让 padding**（`_GlassSheetPane`）：
/// `EdgeInsets.only(bottom: 8 + 系统净空)`。
Finder _paneBottomPadding(double bottom) {
  return find.byWidgetPredicate(
    (w) => w is Padding && w.padding == EdgeInsets.only(bottom: bottom),
  );
}

Widget _host({PlayerProvider? player, double systemInset = 0}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<PlayerProvider>.value(value: player ?? PlayerProvider()),
      ChangeNotifierProvider<CarModeProvider>(create: (_) => CarModeProvider()),
    ],
    child: MaterialApp(
      navigatorKey: appNavigatorKey,
      localizationsDelegates: const [GlassUiLocalizations.delegate],
      builder: (context, child) => ListenableBuilder(
        listenable: kLiquidGlassEnabled,
        builder: (context, _) => GlassLayer(
          enabled: kLiquidGlassEnabled.value,
          tier: GlassTier.standard,
          // 模拟系统净空必须注入在**根导航器之上**：home 子树里的
          // MediaQuery 够不到 push 出来的弹层路由（它们是 home 的兄弟）。
          child: systemInset > 0
              ? MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    padding:
                        MediaQuery.of(context).padding.copyWith(bottom: systemInset),
                    viewPadding: MediaQuery.of(context)
                        .viewPadding
                        .copyWith(bottom: systemInset),
                  ),
                  child: child!,
                )
              : child!,
        ),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => showGlassModalSheet<void>(
                context: context,
                builder: (_) => const SizedBox(
                  height: 200,
                  child: Center(child: Text('托盘内容')),
                ),
              ),
              child: const Text('打开托盘'),
            ),
          ),
        ),
      ),
    ),
  );
}

/// 壳层形态宿主：内层 Navigator + 疊在其上的懸浮播放器，
/// 對應主界面上打開彈窗的真實層級。
Widget _shellHost({
  required PlayerProvider player,
  required VoidCallback onCapsuleTap,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<PlayerProvider>.value(value: player),
      ChangeNotifierProvider<CarModeProvider>(create: (_) => CarModeProvider()),
    ],
    child: MaterialApp(
      navigatorKey: appNavigatorKey,
      localizationsDelegates: const [GlassUiLocalizations.delegate],
      builder: (context, child) => ListenableBuilder(
        listenable: kLiquidGlassEnabled,
        builder: (context, _) => GlassLayer(
          enabled: kLiquidGlassEnabled.value,
          tier: GlassTier.standard,
          child: child!,
        ),
      ),
      home: BottomChromeScope(
        hasBottomChrome: true,
        bottomChromeCollapse: 0,
        child: Stack(
          children: [
            Navigator(
              onGenerateRoute: (settings) => MaterialPageRoute<dynamic>(
                builder: (_) => Builder(
                  builder: (context) => Center(
                    child: TextButton(
                      onPressed: () => showGlassModalSheet<void>(
                        context: context,
                        builder: (_) => const SizedBox(
                          height: 200,
                          child: Center(child: Text('托盘内容')),
                        ),
                      ),
                      child: const Text('打开托盘'),
                    ),
                  ),
                ),
              ),
            ),
            // 模擬外殼的懸浮播放器：疊在內層 Navigator 之上。
            Positioned(
              left: 16,
              right: 16,
              bottom: 12,
              height: 64,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onCapsuleTap,
                child: const Center(child: Text('播放器')),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// 固定竖屏视口：默认 800×600 是横屏，会被宽屏同排判据命中而恒返 0。
Future<void> usePortrait(WidgetTester tester) async {
  tester.view.devicePixelRatio = 3.0;
  tester.view.physicalSize = const Size(400 * 3, 869 * 3);
  addTearDown(tester.view.reset);
}

/// 玻璃开 + 打开托盘后的有界帧泵（玻璃件含持续动效）。
Future<void> openSheet(WidgetTester tester) async {
  await tester.tap(find.text('打开托盘'));
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  tearDown(() {
    kLiquidGlassEnabled.value = false;
  });

  testWidgets('玻璃关：回落原生 showModalBottomSheet', (tester) async {
    kLiquidGlassEnabled.value = false;
    await tester.pumpWidget(_host());
    await tester.tap(find.text('打开托盘'));
    await tester.pumpAndSettle();

    expect(find.text('托盘内容'), findsOneWidget);
    // 原生底板是 Material，玻璃面板不存在。
    expect(find.byType(Material), findsWidgets);
  });

  testWidgets('玻璃开：托盘内容正常显示且可关闭', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host());
    await tester.tap(find.text('打开托盘'));
    // 玻璃件含持续动效，用有界帧泵。
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(find.text('托盘内容'), findsOneWidget);

    // 点遮罩关闭（barrierDismissible 默认 true）。
    await tester.tapAt(const Offset(10, 10));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('托盘内容'), findsNothing);
  });

  testWidgets('玻璃开：builder 内含 ListView 不因无界高度报错', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<PlayerProvider>(create: (_) => PlayerProvider()),
          ChangeNotifierProvider<CarModeProvider>(create: (_) => CarModeProvider()),
        ],
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          localizationsDelegates: const [GlassUiLocalizations.delegate],
          builder: (context, child) => ListenableBuilder(
            listenable: kLiquidGlassEnabled,
            builder: (context, _) => GlassLayer(
              enabled: kLiquidGlassEnabled.value,
              tier: GlassTier.standard,
              child: child!,
            ),
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => showGlassModalSheet<void>(
                    context: context,
                    builder: (_) => ListView(
                      shrinkWrap: true,
                      children: [
                        for (var i = 0; i < 12; i++)
                          ListTile(title: Text('行 $i')),
                      ],
                    ),
                  ),
                  child: const Text('打开长列表托盘'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开长列表托盘'));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 无 RenderFlex/unbounded 异常即为通过；首行可见。
    expect(tester.takeException(), isNull);
    expect(find.text('行 0'), findsOneWidget);
  });

  testWidgets('极致档：弹层面板样式恒为标准档（haze/dispersion 剥离）',
      (tester) async {
    final prevTier = kGlassTier.value;
    addTearDown(() => kGlassTier.value = prevTier);
    kGlassTier.value = GlassTier.ultra;
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host());
    await tester.tap(find.text('打开托盘'));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // pill 预设：blur 0 / haze 0.72 / hazeBlur 15.6。标准档渲染 = 剥离
    // haze/dispersion 后的 pill，故面板样式 blur 恒为 15.6，不随极致档。
    final pane =
        tester.widget<prism.LiquidGlass>(find.byType(prism.LiquidGlass));
    expect(pane.style.haze, 0);
    expect(pane.style.dispersion, 0);
    expect(pane.style.blur, 15.6);
  });

  testWidgets('自定义档：弹层忽略自定义参数，恒为标准档', (tester) async {
    final prevTier = kGlassTier.value;
    final prevOverrides = kGlassStyleOverrides.value;
    addTearDown(() {
      kGlassTier.value = prevTier;
      kGlassStyleOverrides.value = prevOverrides;
    });
    kGlassTier.value = GlassTier.custom;
    kGlassStyleOverrides.value = const GlassStyleOverrides(
      haze: 1,
      dispersion: 8,
      blur: 3,
    );
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host());
    await tester.tap(find.text('打开托盘'));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    final pane =
        tester.widget<prism.LiquidGlass>(find.byType(prism.LiquidGlass));
    expect(pane.style.haze, 0);
    expect(pane.style.dispersion, 0);
    expect(pane.style.blur, 15.6);
  });

  testWidgets('自定义档仅设色散：弹层同样忽略，恒为标准档', (tester) async {
    final prevTier = kGlassTier.value;
    final prevOverrides = kGlassStyleOverrides.value;
    addTearDown(() {
      kGlassTier.value = prevTier;
      kGlassStyleOverrides.value = prevOverrides;
    });
    kGlassTier.value = GlassTier.custom;
    kGlassStyleOverrides.value = const GlassStyleOverrides(
      haze: 0,
      dispersion: 8,
    );
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host());
    await tester.tap(find.text('打开托盘'));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 弹层子树完全绕过自定义覆盖：样式固定取 pill 预设再标准化。
    final pane =
        tester.widget<prism.LiquidGlass>(find.byType(prism.LiquidGlass));
    expect(pane.style.haze, 0);
    expect(pane.style.dispersion, 0);
    expect(pane.style.blur, 15.6);
  });

  testWidgets('玻璃开 + 根导航器弹层（播放页口径）：不让出胶囊高度',
      (tester) async {
    await usePortrait(tester);
    kLiquidGlassEnabled.value = true;
    // 有歌在播：胶囊项若未被导航器身份门控，这里会多出 76dp。
    await tester.pumpWidget(_host(player: _PlayerWithSong()));
    await openSheet(tester);

    expect(find.text('托盘内容'), findsOneWidget);
    // 根导航器上的弹层连壳层一起盖住，胶囊不在场 —— 不避让
    // （2026-11-29 报障：播放页弹层底部多出一段胶囊高度的空带）。
    expect(_paneBottomPadding(8), findsOneWidget);
    expect(_paneBottomPadding(8 + 76), findsNothing);
  });

  for (final glass in [false, true]) {
    testWidgets('玻璃${glass ? '开' : '关'}：從分頁內層打開的彈窗蓋住懸浮播放器',
        (tester) async {
      await usePortrait(tester);
      kLiquidGlassEnabled.value = glass;
      var taps = 0;
      await tester.pumpWidget(
        _shellHost(player: _PlayerWithSong(), onCapsuleTap: () => taps++),
      );
      final capsule = tester.getCenter(find.text('播放器'));
      await openSheet(tester);

      expect(find.text('托盘内容'), findsOneWidget);
      expect(
        Navigator.of(tester.element(find.text('托盘内容'))),
        same(appNavigatorKey.currentState),
      );
      await tester.tapAt(capsule);
      await tester.pump();
      expect(taps, 0, reason: '播放器不得疊在彈窗上面');
      if (glass) {
        expect(_paneBottomPadding(8), findsOneWidget);
        expect(_paneBottomPadding(8 + 76), findsNothing);
      }
    });
  }

  testWidgets('玻璃开 + 系统手势条净空：显式计入且不与避让双份', (tester) async {
    await usePortrait(tester);
    kLiquidGlassEnabled.value = true;
    // 有歌 + 根导航器：胶囊项已归零，但手势条净空仍要显式计入。
    await tester.pumpWidget(
      _host(player: _PlayerWithSong(), systemInset: 24),
    );
    await openSheet(tester);

    expect(find.text('托盘内容'), findsOneWidget);
    // 底距 = 8 + 净空 24。旧实现里这段由 SafeArea 吃 padding.bottom 提供，
    // 此处锁住显式口径不回归。
    expect(_paneBottomPadding(8 + 24), findsOneWidget);
    expect(_paneBottomPadding(8 + 24 + 76), findsNothing);
  });
}
