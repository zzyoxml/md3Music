// 歌曲行尾部操作策略（SongTrailingActions）渲染校验。
//
// 关注点：每个策略下到底出现了哪些行尾元素，尤其是
// favoriteOnly（只有收藏）与 favoriteAndMore（收藏 + 三点菜单）的差别
// ——发现页每日推荐 / 刷歌推荐详情页就靠后者拿回三点菜单。
import 'package:flutter/services.dart' as services;
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:just_audio/just_audio.dart' as just_audio;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/data/models/song.dart';
import 'package:md3music/providers/blacklist_provider.dart';
import 'package:md3music/providers/favorites_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/widgets/m3e_heart_pop.dart';
import 'package:md3music/widgets/song_list_item.dart';
import 'package:md3music/widgets/playlist_track_order_list.dart';
import '../support/controlled_audio_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final song = Song(
    id: 'trailing-actions-target',
    title: '测试曲目',
    artist: '歌手',
    album: '专辑',
    duration: const Duration(minutes: 3),
    url: 'https://audio.invalid/trailing-actions-target.mp3',
    isOnline: true,
  );

  /// 起一套可用的 provider 环境。
  ///
  /// 结构照抄 `test/widgets/song_list_item_selector_test.dart`：`SongListItem`
  /// 只依赖 PlayerProvider.currentSong/isPlaying 与两个收藏 provider，用
  /// `_TestPlayerProvider` 把前两个覆盖成常量即可，不必真的起播放器。
  Future<_Env> boot() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          const services.EventChannel(
            'dev.fluttercommunity.plus/connectivity_status',
          ),
          MockStreamHandler.inline(
            onListen: (_, events) => events.success(<String>['wifi']),
          ),
        );
    final audio = _ImmediateAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = _TestPlayerProvider();
    await player.audioReady.timeout(const Duration(seconds: 10));
    return _Env(
      player: player,
      favorites: FavoritesProvider(syncOnStart: false),
      localFavorites: LocalFavoritesProvider(),
      audio: audio,
    );
  }

  testWidgets('favoriteAndMore：收藏 + 三点，且不显示时长', (tester) async {
    final env = (await tester.runAsync(boot))!;
    try {
      await tester.pumpWidget(env.host(SongListItem(
        song: song,
        trailingActions: SongTrailingActions.favoriteAndMore,
      )));
      await tester.pump();

      expect(find.byIcon(Icons.favorite_border), findsOneWidget);
      expect(find.byIcon(Icons.more_vert), findsOneWidget);
      expect(find.text(song.displayDuration), findsNothing);
    } finally {
      await env.dispose(tester);
    }
  });

  testWidgets('favoriteOnly：只有收藏，没有三点', (tester) async {
    final env = (await tester.runAsync(boot))!;
    try {
      await tester.pumpWidget(env.host(SongListItem(
        song: song,
        trailingActions: SongTrailingActions.favoriteOnly,
      )));
      await tester.pump();

      expect(find.byIcon(Icons.favorite_border), findsOneWidget);
      expect(find.byIcon(Icons.more_vert), findsNothing);
    } finally {
      await env.dispose(tester);
    }
  });

  testWidgets('full：时长 + 收藏 + 三点', (tester) async {
    final env = (await tester.runAsync(boot))!;
    try {
      await tester.pumpWidget(env.host(SongListItem(song: song)));
      await tester.pump();

      expect(find.text(song.displayDuration), findsOneWidget);
      expect(find.byIcon(Icons.favorite_border), findsOneWidget);
      expect(find.byIcon(Icons.more_vert), findsOneWidget);
    } finally {
      await env.dispose(tester);
    }
  });

  testWidgets('列表内收藏爱心：点按变 error 色并播同款 1.0→1.32→1.0 弹簧 pop', (tester) async {
    final env = (await tester.runAsync(boot))!;
    try {
      final localSong = Song(
        id: 'list-heart-local',
        title: '本地测试曲',
        artist: '歌手',
        album: '专辑',
        duration: const Duration(minutes: 3),
      );
      await tester.pumpWidget(env.host(SongListItem(song: localSong)));
      await tester.pump();

      final ColorScheme cs =
          Theme.of(tester.element(find.byType(SongListItem))).colorScheme;
      expect(find.byIcon(Icons.favorite_border), findsOneWidget);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.favorite_border)).color,
        cs.onSurfaceVariant,
      );

      await tester.tap(find.byIcon(Icons.favorite_border));
      await tester.pump();
      // 收藏态：实心红心，与播放页同款 error 色。
      expect(find.byIcon(Icons.favorite), findsOneWidget);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.favorite)).color,
        cs.error,
      );

      double scaleNow() => tester
          .widget<ScaleTransition>(
            find.descendant(
              of: find.byType(M3EHeartPop),
              matching: find.byType(ScaleTransition),
            ),
          )
          .scale
          .value;
      double peak = scaleNow();
      for (int i = 1; i <= 39; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        final double s = scaleNow();
        if (s > peak) peak = s;
      }
      expect(peak, closeTo(1.32, 0.02));
      expect(scaleNow(), closeTo(1.0, 0.002));
      expect(tester.takeException(), isNull);
    } finally {
      await env.dispose(tester);
    }
  });

  // 云盘歌曲（isCloud）的 id 是云盘文件 hash，写不进「我喜欢」也刷不出歌单
  // 记录，属无效写入：红心与「添加到歌单」两个入口都不给（Song.supportsLibraryWrite）。
  group('云盘歌曲不提供无效写入入口', () {
    final cloudSong = song.copyWith(
      id: 'cloud-hash-target',
      title: '云盘曲目',
      isCloud: true,
    );

    testWidgets('full 档：没有红心，时长与三点保留', (tester) async {
      final env = (await tester.runAsync(boot))!;
      try {
        await tester.pumpWidget(env.host(SongListItem(song: cloudSong)));
        await tester.pump();

        expect(find.byIcon(Icons.favorite_border), findsNothing);
        expect(find.text(cloudSong.displayDuration), findsOneWidget);
        expect(find.byIcon(Icons.more_vert), findsOneWidget);
      } finally {
        await env.dispose(tester);
      }
    });

    testWidgets('favoriteOnly 档：只剩行本体，无红心无三点', (tester) async {
      final env = (await tester.runAsync(boot))!;
      try {
        await tester.pumpWidget(
          env.host(
            SongListItem(
              song: cloudSong,
              trailingActions: SongTrailingActions.favoriteOnly,
            ),
          ),
        );
        await tester.pump();

        expect(find.byIcon(Icons.favorite_border), findsNothing);
        expect(find.byIcon(Icons.more_vert), findsNothing);
      } finally {
        await env.dispose(tester);
      }
    });

    testWidgets('更多菜单：无收藏项、无添加到歌单，下一首播放仍在', (tester) async {
      final env = (await tester.runAsync(boot))!;
      try {
        await tester.pumpWidget(env.host(SongListItem(song: cloudSong)));
        await tester.pump();
        await tester.tap(find.byIcon(Icons.more_vert));
        await tester.pumpAndSettle();

        expect(find.text('收藏'), findsNothing);
        expect(find.text('取消收藏'), findsNothing);
        expect(find.text('添加到歌单'), findsNothing);
        // 云盘歌曲仍可“下一首播放”（纯本地队列操作，与云端写入无关）
        expect(find.text('下一首播放'), findsOneWidget);
        // 云盘专属的“匹配在线”入口不受影响
        expect(find.text('匹配在线'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await env.dispose(tester);
      }
    });

    testWidgets('在线非云盘歌曲仍保留两条入口（对照）', (tester) async {
      final env = (await tester.runAsync(boot))!;
      try {
        await tester.pumpWidget(env.host(SongListItem(song: song)));
        await tester.pump();
        await tester.tap(find.byIcon(Icons.more_vert));
        await tester.pumpAndSettle();

        expect(find.text('收藏'), findsOneWidget);
        expect(find.text('添加到歌单'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await env.dispose(tester);
      }
    });
  });

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('自由排序整行长按可拖动，右侧仅显示六点手柄：$kind', (tester) async {
      final env = (await tester.runAsync(boot))!;
      final songs = [
        song.copyWith(id: 'first', title: '第一首', fileId: 1),
        song.copyWith(id: 'second', title: '第二首', fileId: 2),
      ];
      final moves = <(int, int)>[];
      try {
        await tester.pumpWidget(env.host(StatefulBuilder(
          builder: (context, setState) => CustomScrollView(slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 80, child: Text('当前歌单'))),
            PlaylistTrackOrderList(
              songs: songs,
              onReorder: (from, to) => setState(() {
                moves.add((from, to));
                songs.insert(to, songs.removeAt(from));
              }),
            ),
          ]),
        )));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.drag_indicator), findsNWidgets(2));
        expect(find.byIcon(Icons.favorite_border), findsNothing);
        expect(find.byIcon(Icons.more_vert), findsNothing);
        expect(find.text(song.displayDuration), findsNothing);
        final from = tester.getCenter(find.text('第一首'));
        final to = tester.getCenter(find.text('第二首')) + const Offset(0, 24);
        final gesture = await tester.startGesture(from, kind: kind);
        await tester.pump(const Duration(milliseconds: 199));
        await tester.pump(const Duration(milliseconds: 2));
        // 连续移动，覆盖拖拽跨过相邻行的过程。
        for (var step = 1; step <= 8; step++) {
          await gesture.moveTo(Offset.lerp(from, to, step / 8)!);
          await tester.pump(const Duration(milliseconds: 80));
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(moves, [(0, 1)]);
        expect(songs.map((song) => song.fileId), [2, 1]);
        expect(find.text('当前歌单'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await env.dispose(tester);
      }
    });
  }

  testWidgets('favoriteAndMore 的三点能拉起更多菜单面板', (tester) async {
    final env = (await tester.runAsync(boot))!;
    try {
      await tester.pumpWidget(env.host(SongListItem(
        song: song,
        trailingActions: SongTrailingActions.favoriteAndMore,
      )));
      await tester.pump();

      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();

      expect(find.text('下一首播放'), findsOneWidget);
      expect(find.text('添加到歌单'), findsOneWidget);
    } finally {
      // 先把 widget 树拆掉再释放 provider，避免 provider 在树里被通知。
      await tester.pumpWidget(const SizedBox.shrink());
      await env.dispose(tester);
    }
  });
}

class _Env {
  _Env({
    required this.player,
    required this.favorites,
    required this.localFavorites,
    required this.audio,
  });

  final PlayerProvider player;
  final FavoritesProvider favorites;
  final LocalFavoritesProvider localFavorites;
  final _ImmediateAudioService audio;

  Future<void> dispose(WidgetTester tester) async {
    player.dispose();
    await tester.runAsync(audio.dispose);
    AudioServiceLoader.setTestOverride(null);
  }

  Widget host(Widget child) => MultiProvider(
    providers: [
      ChangeNotifierProvider<PlayerProvider>.value(value: player),
      ChangeNotifierProvider<FavoritesProvider>.value(value: favorites),
      ChangeNotifierProvider<LocalFavoritesProvider>.value(
        value: localFavorites,
      ),
      // 更多菜单内的「不感兴趣」tile 读黑名单状态（不拉取、不发请求）
      ChangeNotifierProvider<BlacklistProvider>(
        create: (_) => BlacklistProvider(),
      ),
    ],
    child: MaterialApp(
      // 弹出的更多菜单是 modal bottom sheet，需要有可用的 Scaffold 与 Overlay。
      home: Scaffold(body: child),
    ),
  );
}

class _TestPlayerProvider extends PlayerProvider {
  @override
  Song? get currentSong => null;

  @override
  bool get isPlaying => false;
}

class _ImmediateAudioService extends ControlledAudioService {
  @override
  Future<void> setPlaylist(
    List<just_audio.UriAudioSource> sources, {
    int startIndex = 0,
    Duration? initialPosition,
  }) async {}
}
