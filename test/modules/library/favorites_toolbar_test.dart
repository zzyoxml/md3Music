// 本地音乐「收藏」页签顶栏按钮的回归钉。
//
// 与 folders_toolbar_test.dart 同一个根因（详见该文件顶部与
// docs/2026-11-25-liquid-glass-adaptation-audit.md §9）：玻璃态
// `extendBodyBehindAppBar` 下 body 顶到栏下，AppBar 画在 body 之后且其
// `Material(type: canvas)` 默认吸收命中 —— body 顶部那一行按钮点不动。
//
// 收藏页签的修法是把随机 / 定位 / 排序提到顶栏 `actions`，与「曲目」页签
// 同一形状。本文件钉四件事：
// 1. 收藏页签 body 里不再有那行工具条（否则又会被吞）；
// 2. 顶栏按钮**真实可点**（点「排序」能展开菜单）；
// 3. **曲目页与收藏页各自持有一份 controller**：两页签共享同一份会让
//    SongsPage 后注册的 onShuffle/onLocate 覆盖前者（这是本次一并修掉的设计坑）；
// 4. 门控：空收藏 / 搜索无匹配时不挂这组按钮。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/data/models/music_folder.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/library/library_page.dart';
import 'package:md3music/modules/library/songs_toolbar.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/favorites_provider.dart';
import 'package:md3music/providers/grid_columns_provider.dart';
import 'package:md3music/providers/library_provider.dart';
import 'package:md3music/providers/listen_together_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';

const String _kFavoritesKey = 'local_favorite_songs';

Song _song(String id) => Song(
  id: id,
  title: id,
  artist: '歌手',
  album: '专辑',
  duration: const Duration(minutes: 3),
  localPath: '/Music/A/$id.mp3',
);

/// 直接给出歌曲列表的 LibraryProvider：收藏页要的是 `allSongs`。
class _Library extends LibraryProvider {
  _Library(this.mutableSongs);

  List<Song> mutableSongs;

  @override
  bool get hasMusic => mutableSongs.isNotEmpty;

  @override
  List<Song> get allSongs => mutableSongs;

  @override
  List<Song> get songs => mutableSongs;

  @override
  List<MusicFolder> get folders => const [
    MusicFolder(path: '/Music/A', name: 'A', songIds: []),
  ];

  @override
  Future<void> loadSavedSongs() async {}

  @override
  Future<void> loadScanFolders() async {}

  @override
  Future<void> loadLocalMusic() async {}
}

class _Player extends ChangeNotifier implements PlayerProvider {
  final List<List<Song>> playedPlaylists = [];

  @override
  Song? get currentSong => null;

  @override
  Future<void> playPlaylist(
    List<Song> songs,
    int index, {
    String? playingSourcePlaylistId,
  }) async {
    playedPlaylists.add(songs);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _host(LibraryProvider library, _Player player, {required bool glass}) {
  kLiquidGlassEnabled.value = glass;
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<LibraryProvider>.value(value: library),
      ChangeNotifierProvider<PlayerProvider>.value(value: player),
      ChangeNotifierProvider(create: (_) => LocalFavoritesProvider()),
      // SongListItem 会读云端 FavoritesProvider（心形图标状态），缺即构建失败。
      ChangeNotifierProvider(
        create: (_) => FavoritesProvider(syncOnStart: false),
      ),
      // 随机播放走 blockedByRoomOwnership，会 read 一起听 Provider。
      ChangeNotifierProvider(create: (_) => ListenTogetherProvider()),
      ChangeNotifierProvider(create: (_) => TabConfigProvider()),
      ChangeNotifierProvider(create: (_) => GridColumnsProvider()),
      ChangeNotifierProvider(create: (_) => DeviceProvider()),
    ],
    child: MaterialApp(
      localizationsDelegates: const [GlassUiLocalizations.delegate],
      builder: (context, child) => ListenableBuilder(
        listenable: kLiquidGlassEnabled,
        builder: (context, _) => GlassLayer(
          enabled: kLiquidGlassEnabled.value,
          tier: GlassTier.standard,
          child: child!,
        ),
      ),
      home: const LibraryPage(),
    ),
  );
}

/// 玻璃件含持续动效，pumpAndSettle 会超时提前返回；用有界帧泵。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 30}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Finder _inAppBar(Finder matching) =>
    find.descendant(of: find.byType(AppBar), matching: matching);

Future<void> _openTab(WidgetTester tester, String label) async {
  await tester.tap(find.text(label).first);
  await _pumpFrames(tester);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => kLiquidGlassEnabled.value = false);

  for (final glass in [true, false]) {
    testWidgets('收藏页签随机/定位/排序在顶栏且可点（玻璃=${glass ? '开' : '关'}）',
        (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues(<String, Object>{
        _kFavoritesKey: <String>['s1', 's2'],
      });

      final library = _Library([_song('s1'), _song('s2'), _song('s3')]);
      addTearDown(library.dispose);
      final player = _Player();
      addTearDown(player.dispose);

      await tester.pumpWidget(_host(library, player, glass: glass));
      await _pumpFrames(tester);
      await _openTab(tester, '收藏');

      // 1) body 里那一行已不存在（留着就会被浮顶栏吞掉点击）。
      expect(
        find.text('2 首歌曲'),
        findsNothing,
        reason: '计数行必须让位给顶栏按钮，不能再压在顶栏矩形里',
      );

      // 2) 三枚按钮在顶栏，用不带作用域的 finder 点（就是手指的位置）。
      expect(_inAppBar(find.byTooltip('随机播放')), findsOneWidget);
      expect(_inAppBar(find.byTooltip('排序')), findsOneWidget);

      await tester.tap(find.byTooltip('排序'));
      await _pumpFrames(tester, frames: 40);
      expect(
        find.text('按标题'),
        findsWidgets,
        reason: '点击必须真正展开排序菜单（改造前这一点落在 AppBar 上，点了没反应）',
      );
      // 关闭菜单，避免影响后续断言。
      await tester.tapAt(const Offset(10, 700));
      await _pumpFrames(tester, frames: 40);

      // 3) 随机播放真实触达播放器，且播的是**收藏的三首**（2 首）。
      await tester.tap(find.byTooltip('随机播放'));
      await _pumpFrames(tester);
      expect(player.playedPlaylists, hasLength(1));
      expect(player.playedPlaylists.single, hasLength(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('曲目页与收藏页各持一份 controller：排序状态互不污染', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(<String, Object>{
      _kFavoritesKey: <String>['s1'],
    });

    final library = _Library([_song('s1'), _song('s2'), _song('s3')]);
    addTearDown(library.dispose);
    final player = _Player();
    addTearDown(player.dispose);

    await tester.pumpWidget(_host(library, player, glass: false));
    await _pumpFrames(tester);

    // 在曲目页把方向切成「倒序」（图标会从正序箭头翻成倒序箭头）。
    await tester.tap(find.byTooltip('排序'));
    await _pumpFrames(tester, frames: 40);
    await tester.tap(find.text('倒序').first);
    await _pumpFrames(tester, frames: 40);
    await tester.tapAt(const Offset(10, 700));
    await _pumpFrames(tester, frames: 40);
    expect(
      _inAppBar(find.byIcon(Icons.arrow_downward_rounded)),
      findsOneWidget,
      reason: '曲目页应已是倒序',
    );

    // 收藏页应是自己的默认正序，不被曲目页的选择带走。
    await _openTab(tester, '收藏');
    expect(
      find.byType(SongsToolbarActions),
      findsOneWidget,
      reason: '收藏页顶栏应挂着 SongsToolbarActions',
    );
    expect(
      _inAppBar(find.byIcon(Icons.arrow_upward_rounded)),
      findsOneWidget,
      reason: '收藏页是独立 controller：曲目页切成倒序后，'
          '收藏页排序图标必须仍是正序箭头。若两页共用一份 controller，'
          '这里会变成 arrow_downward。',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('门控：没有收藏时不挂这组按钮', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final library = _Library([_song('s1')]);
    addTearDown(library.dispose);
    final player = _Player();
    addTearDown(player.dispose);

    await tester.pumpWidget(_host(library, player, glass: true));
    await _pumpFrames(tester);
    await _openTab(tester, '收藏');

    expect(find.text('还没有本地收藏'), findsOneWidget);
    expect(_inAppBar(find.byTooltip('随机播放')), findsNothing);
    expect(_inAppBar(find.byTooltip('排序')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('玻璃开时收藏页顶栏按钮是 prism 玻璃', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues(<String, Object>{
      _kFavoritesKey: <String>['s1'],
    });

    final library = _Library([_song('s1')]);
    addTearDown(library.dispose);
    final player = _Player();
    addTearDown(player.dispose);

    await tester.pumpWidget(_host(library, player, glass: true));
    await _pumpFrames(tester);
    await _openTab(tester, '收藏');

    expect(
      _inAppBar(find.byType(prism.LiquidGlass)),
      findsWidgets,
      reason: '顶栏三枚按钮都应是正圆玻璃',
    );
    expect(tester.takeException(), isNull);
  });
}
