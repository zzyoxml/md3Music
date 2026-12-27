import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' as services;
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/core/theme/app_theme_builder.dart';
import 'package:kupod_musicdisk/core/services/desktop_lyric_service.dart';
import 'package:kupod_musicdisk/modules/player/full_player.dart';
import 'package:kupod_musicdisk/modules/player/full_player_am.dart';
import 'package:kupod_musicdisk/modules/player/player_cover_morph_layer.dart';
import 'package:kupod_musicdisk/widgets/player_tab_strip.dart';
import 'package:kupod_musicdisk/modules/player/player_cover_theme.dart';
import 'package:kupod_musicdisk/providers/comment_display_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/favorites_provider.dart';
import 'package:kupod_musicdisk/providers/kugou_provider.dart';
import 'package:kupod_musicdisk/providers/listen_together_provider.dart';
import 'package:kupod_musicdisk/providers/local_favorites_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:kupod_musicdisk/services/kugou_api/kugou_models.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/flowing_background.dart';
import 'package:kupod_musicdisk/widgets/player_seek_bar.dart';
import 'package:kupod_musicdisk/widgets/player_volume_bar.dart';
import 'package:kupod_musicdisk/widgets/theme_transition_scope.dart';
import 'package:kupod_musicdisk/utils/landscape_immersive.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/controlled_audio_service.dart';

Song _song({
  String? artworkUri,
  String id = 'narrow-page-target',
  String? albumAudioId,
}) => Song(
  id: id,
  title: id == 'narrow-page-target'
      ? 'Narrow Layout Playback Target'
      : 'Narrow Layout Playback Target $id',
  artist: 'Layout Artist',
  album: 'Layout Album',
  duration: const Duration(minutes: 3),
  url: 'https://audio.invalid/track.mp3',
  artworkUri: artworkUri,
  albumAudioId: albumAudioId,
  isOnline: true,
);

void _mockPlatformChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockStreamHandler(
    const services.EventChannel(
      'dev.fluttercommunity.plus/connectivity_status',
    ),
    MockStreamHandler.inline(
      onListen: (_, events) => events.success(<String>['wifi']),
    ),
  );
  messenger.setMockMethodCallHandler(
    const services.MethodChannel('com.kupod.musicdisk/home_widget'),
    (_) async => null,
  );
  messenger.setMockMethodCallHandler(
    services.SystemChannels.platform,
    (_) async => null,
  );
  messenger.setMockMethodCallHandler(
    const services.MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => switch (call.method) {
      'getTemporaryDirectory' ||
      'getApplicationSupportDirectory' ||
      'getApplicationDocumentsDirectory' ||
      'getDownloadsDirectory' => Directory.systemTemp.path,
      _ => null,
    },
  );
}

Widget _host(PlayerProvider player, KugouProvider kugou, Widget page) =>
    MultiProvider(
      providers: [
        ChangeNotifierProvider<PlayerProvider>.value(value: player),
        ChangeNotifierProvider<KugouProvider>.value(value: kugou),
        ChangeNotifierProvider(create: (_) => DeviceProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(
          create: (_) => FavoritesProvider(syncOnStart: false),
        ),
        ChangeNotifierProvider(create: (_) => LocalFavoritesProvider()),
        ChangeNotifierProvider(create: (_) => CommentDisplayProvider()),
        ChangeNotifierProvider(create: (_) => ListenTogetherProvider()),
      ],
      child: Consumer<ThemeProvider>(
        builder: (context, theme, _) => MaterialApp(
          theme: buildAppTheme(theme, Brightness.light),
          darkTheme: buildAppTheme(theme, Brightness.dark),
          themeMode: theme.themeMode,
          themeAnimationDuration: kAppThemeAnimationDuration,
          themeAnimationCurve: kAppThemeAnimationCurve,
          home: page,
        ),
      ),
    );

const Color _seed = Color(0xFFE0457B);

/// MD3 播放页的封面取色主题与深浅切换。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 进程级单例自带周期定时器：在测试体内首次创建会被判为残留 Timer
  setUpAll(() => DesktopLyricService.instance);

  Future<void> run(
    WidgetTester tester,
    Future<void> Function(ThemeProvider theme) body, {
    Size size = const Size(400, 860),
    bool amStyle = false,
    bool photo = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'use_am_style_player': amStyle,
      'use_artist_photo_background': photo,
    });
    _mockPlatformChannels();
    const lyric = '[00:00.00]alpha line\n[00:30.00]bravo line\n'
        '[00:40.00]charlie line\n[00:50.00]delta line';
    KugouProvider.restoreLyric = (_) async =>
        const KugouLyric(content: lyric, decodedContent: lyric);
    FlowingBackground.debugResetShaderState();
    FlowingBackground.debugMarkShaderUnavailable();
    PlayerCoverSeed.instance.debugReset();
    PlayerCoverSeed.debugExtract = (_) async => _seed;
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final kugou = KugouProvider(registerDeviceOnStart: false);
    late PlayerProvider player;
    await tester.runAsync(() async {
      player = PlayerProvider();
      await player.audioReady.timeout(const Duration(seconds: 10));
      final load = player.playPlaylist([
        _song(artworkUri: 'file:///missing-cover.jpg'),
      ], 0);
      await audio.waitForPlaylistLoads(1);
      await audio.completeSourceLoad(0);
      await load;
    });
    try {
      await tester.pumpWidget(
        _host(
          player,
          kugou,
          amStyle ? const AmStyleFullPlayer() : const FullPlayer(),
        ),
      );
      final theme = Provider.of<ThemeProvider>(
        tester.element(
          find.byType(amStyle ? AmStyleFullPlayer : FullPlayer),
        ),
        listen: false,
      );
      await theme.setThemeMode(ThemeMode.light);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await body(theme);
      expect(tester.takeException(), isNull);
    } finally {
      await LyricPreferences.instance.setUseFlowingBackground(false);
      await LyricPreferences.instance.setUseDynamicLyricColor(false);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 9));
      player.dispose();
      kugou.dispose();
      AudioServiceLoader.setTestOverride(null);
      KugouProvider.restoreLyric = null;
      PlayerCoverSeed.debugExtract = null;
      PlayerCoverSeed.instance.debugReset();
      FlowingBackground.debugResetShaderState();
    }
  }

  BuildContext page(WidgetTester tester) =>
      tester.element(find.byType(Scaffold).first);
  Color primary(WidgetTester tester) =>
      Theme.of(page(tester)).colorScheme.primary;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final (String name, Future<void> Function(bool) toggle) in [
    ('流光背景', LyricPreferences.instance.setUseFlowingBackground),
    ('歌词动态颜色', LyricPreferences.instance.setUseDynamicLyricColor),
  ]) {
  testWidgets('开启$name后整页改用封面取色，关闭后还原，页面不重建', (tester) async {
    await run(tester, (theme) async {
      final Color original = primary(tester);
      expect(
        original,
        buildAppTheme(theme, Brightness.light).colorScheme.primary,
      );
      final state = tester.state(find.byType(Scaffold).first);

      await toggle(true);
      await settle(tester);
      final ThemeData cover = buildAppTheme(
        theme,
        Brightness.light,
        seed: _seed,
      );
      expect(primary(tester), cover.colorScheme.primary);
      expect(primary(tester), isNot(original));

      await toggle(false);
      await settle(tester);
      expect(primary(tester), original);
      expect(tester.state(find.byType(Scaffold).first), same(state));
    });
  });
  }

  for (final Size size in const [Size(400, 860), Size(1280, 800)]) {
    testWidgets('播放页与「更多」弹层里每个元件都取封面色 $size', (tester) async {
      await run(tester, (theme) async {
        final ColorScheme old = Theme.of(page(tester)).colorScheme;
        await LyricPreferences.instance.setUseFlowingBackground(true);
        await settle(tester);
        // 按钮内部还有一段 200ms 的主题过渡
        await settle(tester);
        final ColorScheme cover = buildAppTheme(
          theme,
          Brightness.light,
          seed: _seed,
        ).colorScheme;
        // 两套配色都有的颜色（如纯白）分辨不出来源，排除
        Set<Color> accents(ColorScheme c) => {
          c.primary, c.onPrimary, c.primaryContainer, c.onPrimaryContainer,
          c.secondary, c.secondaryContainer, c.onSecondaryContainer,
          c.tertiary, c.tertiaryContainer, c.surface, c.onSurface,
          c.onSurfaceVariant, c.surfaceContainer, c.surfaceContainerLow,
          c.surfaceContainerHigh, c.surfaceContainerHighest, c.outline,
          c.outlineVariant,
        };
        final Set<Color> stale = accents(old).difference(accents(cover));
        bool isStale(Color? c) =>
            c != null && stale.contains(c.withValues(alpha: 1));

        void check(Finder root) {
          expect(root, findsWidgets);
          final List<String> wrong = [];
          int count = 0;
          void visit(Element e) {
            count++;
            final Widget w = e.widget;
            final Color themed = Theme.of(e).colorScheme.primary;
            final Color? own = switch (w) {
              RichText(:final text) => text.style?.color,
              ColoredBox(:final color) => color,
              Material(:final color) => color,
              DecoratedBox(decoration: BoxDecoration(:final color)) => color,
              _ => null,
            };
            if (themed != cover.primary || isStale(own)) {
              wrong.add('${w.runtimeType} $themed $own');
            }
            e.visitChildren(visit);
          }

          root.evaluate().toList().forEach(visit);
          expect(count, greaterThan(50));
          expect(wrong.toSet().take(20), isEmpty);
        }

        check(find.byType(Scaffold).first);
        await tester.tap(find.byIcon(Icons.more_horiz).first);
        await settle(tester);
        await settle(tester);
        check(find.byType(BottomSheet));
        Navigator.of(page(tester), rootNavigator: true).pop();
        await settle(tester);
      }, size: size);
    });
  }

  for (final bool amStyle in const [false, true]) {
    testWidgets('横屏控制页音量条与进度条同步跟随主题 AM=$amStyle', (tester) async {
      kLandscapeDetachedControlsEnabled.value = true;
      addTearDown(() => kLandscapeDetachedControlsEnabled.value = false);
      await run(tester, (theme) async {
        tester
            .widget<PlayerTabStrip>(find.byType(PlayerTabStrip).first)
            .controller
            .animateTo(1);
        await settle(tester);
        void check(String reason) {
          final seek = tester.widget<PlayerSeekBar>(find.byType(PlayerSeekBar));
          final volume = tester.widget<PlayerVolumeTrackBar>(
            find.byType(PlayerVolumeTrackBar),
          );
          expect(volume.activeColor, seek.activeColor, reason: reason);
          if (!amStyle) {
            final cs = Theme.of(page(tester)).colorScheme;
            expect(volume.activeColor, cs.primary, reason: reason);
            expect(
              volume.inactiveColor,
              Color.lerp(cs.surfaceContainerHighest, cs.outlineVariant, 0.75),
              reason: reason,
            );
          }
        }

        check('浅色');
        await LyricPreferences.instance.setUseFlowingBackground(true);
        await settle(tester);
        await settle(tester);
        check('流光背景浅色');
        await theme.setThemeMode(ThemeMode.dark);
        await settle(tester);
        await settle(tester);
        check('流光背景深色');
        await LyricPreferences.instance.setUseFlowingBackground(false);
        await settle(tester);
        await settle(tester);
        check('深色');
      }, size: const Size(1280, 800), amStyle: amStyle);
    });
  }

  /// AM 播放页上（封面以外）所有文字与图标的颜色。
  Map<String, Color> amInk(WidgetTester tester) {
    final Map<String, Color> out = {};
    for (final Element e in find.byType(RichText).evaluate()) {
      if (find
          .ancestor(
            of: find.byWidget(e.widget),
            matching: find.byType(PlayerCoverSlot),
          )
          .evaluate()
          .isNotEmpty) {
        continue;
      }
      final InlineSpan text = (e.widget as RichText).text;
      final Color? color = text.style?.color;
      if (color != null) out['${text.toPlainText()}#${out.length}'] = color;
    }
    return out;
  }

  bool isInk(Color c, double level) =>
      (c.r - level).abs() < 0.02 &&
      (c.g - level).abs() < 0.02 &&
      (c.b - level).abs() < 0.02;

  for (final Size size in const [Size(400, 860), Size(1280, 800)]) {
    testWidgets('AM 流光跟随深浅模式：浅色全页黑字，深色还原白字 $size', (tester) async {
      await run(tester, (theme) async {
        double darkness() =>
            ThemeTransitionScope.maybeOf(page(tester))!.darkness;
        expect(darkness(), 1, reason: '模糊封面背景恒为深底');
        expect(amInk(tester).values.any((c) => isInk(c, 0)), isFalse);

        await LyricPreferences.instance.setUseFlowingBackground(true);
        await settle(tester);
        await settle(tester);
        expect(darkness(), 0);
        // 逐页检查：封面 / 控制 / 歌词 / 评论 / 列表
        final tabs = tester
            .widget<PlayerTabStrip>(find.byType(PlayerTabStrip).first)
            .controller;
        var sawLyrics = false;
        for (var i = 0; i < tabs.length; i++) {
          tabs.animateTo(i);
          await settle(tester);
          final light = amInk(tester);
          expect(light, isNotEmpty);
          light.removeWhere((_, c) => !isInk(c, 1));
          expect(light, isEmpty, reason: '第 $i 页浅底上不能有白字');
          if (find.byType(AppleLyricsView).evaluate().isNotEmpty) {
            sawLyrics = true;
            expect(LyricLayout.textColorValue, 0xFF000000);
          }
        }
        expect(sawLyrics, isTrue);

        await theme.setThemeMode(ThemeMode.dark);
        await settle(tester);
        await settle(tester);
        expect(darkness(), 1);
        if (find.byType(AppleLyricsView).evaluate().isNotEmpty) {
          expect(LyricLayout.textColorValue, 0xFFFFFFFF);
        }
        expect(amInk(tester).values.any((c) => isInk(c, 0)), isFalse);
      }, size: size, amStyle: true);
    });
  }

  testWidgets('AM 开启歌手写真时，浅色模式仍是深底白字', (tester) async {
    await run(tester, (theme) async {
      await LyricPreferences.instance.setUseFlowingBackground(true);
      await settle(tester);
      expect(ThemeTransitionScope.maybeOf(page(tester))!.darkness, 1);
      expect(
        tester
            .widget<FlowingBackground>(find.byType(FlowingBackground))
            .followTheme,
        isFalse,
      );
    }, amStyle: true, photo: true);
  });

  testWidgets('深浅切换：背景与文字同时开始、同时结束，薄罩不跳变', (tester) async {
    await run(tester, (theme) async {
      await LyricPreferences.instance.setUseFlowingBackground(true);
      await settle(tester);
      Future<void> check(ThemeMode mode) async {
        await theme.setThemeMode(mode);
        final List<double> darkness = [];
        for (var i = 0; i <= 38; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          darkness.add(ThemeTransitionScope.maybeOf(page(tester))!.darkness);
        }
        for (var i = 1; i < darkness.length; i++) {
          expect((darkness[i] - darkness[i - 1]).abs(), lessThan(0.08));
        }
        final Brightness target = mode == ThemeMode.dark
            ? Brightness.dark
            : Brightness.light;
        expect(darkness.last, mode == ThemeMode.dark ? 1 : 0);
        expect(
          primary(tester),
          buildAppTheme(theme, target, seed: _seed).colorScheme.primary,
        );
      }

      await check(ThemeMode.dark);
      await check(ThemeMode.light);
    });
  });

  testWidgets('MD3 只看流光；迷你进度条在 AM 样式或流光任一开启时取封面色', (tester) async {
    SharedPreferences.setMockInitialValues({'use_am_style_player': false});
    PlayerCoverSeed.debugExtract = (_) async => _seed;
    addTearDown(() {
      PlayerCoverSeed.debugExtract = null;
      PlayerCoverSeed.instance.debugReset();
    });
    final theme = ThemeProvider();
    addTearDown(theme.dispose);
    await PlayerCoverSeed.instance.request('cover');
    final key = GlobalKey();
    final miniKey = GlobalKey();
    Color colorNow() => Theme.of(key.currentContext!).colorScheme.primary;
    Color miniNow() => Theme.of(miniKey.currentContext!).colorScheme.primary;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: theme,
        child: MaterialApp(
          theme: buildAppTheme(theme, Brightness.light),
          home: Column(
            children: [
              PlayerCoverTheme(child: SizedBox(key: key)),
              PlayerCoverTheme.miniProgress(child: SizedBox(key: miniKey)),
            ],
          ),
        ),
      ),
    );
    await settle(tester);
    final Color original = colorNow();
    expect(miniNow(), original);
    final Color cover = buildAppTheme(
      theme,
      Brightness.light,
      seed: _seed,
    ).colorScheme.primary;

    await LyricPreferences.instance.setUseFlowingBackground(true);
    await settle(tester);
    expect(
      colorNow(),
      cover,
    );
    expect(miniNow(), cover);

    // 「歌词动态颜色」单独开启即可，不要求流光背景
    await LyricPreferences.instance.setUseFlowingBackground(false);
    await settle(tester);
    expect(colorNow(), original);
    await LyricPreferences.instance.setUseDynamicLyricColor(true);
    addTearDown(
      () => LyricPreferences.instance.setUseDynamicLyricColor(false),
    );
    await settle(tester);
    expect(colorNow(), cover);
    expect(miniNow(), cover);
    await LyricPreferences.instance.setUseDynamicLyricColor(false);
    await LyricPreferences.instance.setUseFlowingBackground(true);

    await theme.setUseAmStylePlayer(true);
    await settle(tester);
    expect(colorNow(), original);
    expect(miniNow(), cover);
    await LyricPreferences.instance.setUseFlowingBackground(false);
    await settle(tester);
    expect(colorNow(), original);
    expect(miniNow(), cover);

    await theme.setUseAmStylePlayer(false);
    await settle(tester);
    expect(miniNow(), original);
  });
}
