import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' as services;
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/modules/player/artist_photo_background.dart';
import 'package:kupod_musicdisk/modules/player/artist_photo_service.dart';
import 'package:kupod_musicdisk/modules/player/full_player.dart';
import 'package:kupod_musicdisk/providers/comment_display_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/favorites_provider.dart';
import 'package:kupod_musicdisk/providers/kugou_provider.dart';
import 'package:kupod_musicdisk/providers/listen_together_provider.dart';
import 'package:kupod_musicdisk/providers/local_favorites_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:kupod_musicdisk/services/kugou_api/kugou_models.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/flowing_background.dart';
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
      child: MaterialApp(home: page),
    );

/// MD3 播放页的动态流光背景接线（与 AM 页共用 [LyricPreferences] 开关）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> runMd3(
    WidgetTester tester, {
    required bool photo,
    required Future<void> Function() body,
  }) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'use_am_style_player': false,
      'use_artist_photo_background': photo,
    });
    _mockPlatformChannels();
    KugouProvider.restoreLyric = (_) async => const KugouLyric(
      content: '[00:00.00]test lyric',
      decodedContent: '[00:00.00]test lyric',
    );
    final previousService = ArtistPhotoService.instance;
    ArtistPhotoService.instance = ArtistPhotoService(
      fetcher: (_) async =>
          '{"status":1,"data":[[{"imgs":{"320":['
          '{"sizable_portrait":"https://photo.invalid/a.jpg"}]}}]]}',
    );
    FlowingBackground.debugResetShaderState();
    FlowingBackground.debugMarkShaderUnavailable();
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final kugou = KugouProvider(registerDeviceOnStart: false);
    late PlayerProvider player;
    await tester.runAsync(() async {
      player = PlayerProvider();
      await player.audioReady.timeout(const Duration(seconds: 10));
      final load = player.playPlaylist([_song()], 0);
      await audio.waitForPlaylistLoads(1);
      await audio.completeSourceLoad(0);
      await load;
    });
    try {
      await tester.pumpWidget(
        _host(player, kugou, const FullPlayer(dockMode: false)),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await body();
      expect(tester.takeException(), isNull);
    } finally {
      await LyricPreferences.instance.setUseFlowingBackground(false);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 9));
      player.dispose();
      kugou.dispose();
      AudioServiceLoader.setTestOverride(null);
      KugouProvider.restoreLyric = null;
      ArtistPhotoService.instance = previousService;
      FlowingBackground.debugResetShaderState();
    }
  }

  testWidgets('开关即时生效，且流光跟随主题', (tester) async {
    await runMd3(
      tester,
      photo: false,
      body: () async {
        expect(find.byType(FlowingBackground), findsNothing);

        await LyricPreferences.instance.setUseFlowingBackground(true);
        await tester.pump();
        expect(
          tester
              .widget<FlowingBackground>(find.byType(FlowingBackground))
              .followTheme,
          isTrue,
        );
        expect(
          tester.getSize(find.byType(FlowingBackground)),
          const Size(360, 800),
        );

        await LyricPreferences.instance.setUseFlowingBackground(false);
        await tester.pump();
        expect(find.byType(FlowingBackground), findsNothing);
      },
    );
  });

  testWidgets('写真已铺满时不渲染流光', (tester) async {
    await runMd3(
      tester,
      photo: true,
      body: () async {
        await LyricPreferences.instance.setUseFlowingBackground(true);
        await tester.pump();
        expect(find.byType(ArtistPhotoBackground), findsOneWidget);
        expect(find.byType(FlowingBackground), findsNothing);
      },
    );
  });
}
