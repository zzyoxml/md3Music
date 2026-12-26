import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:kupod_musicdisk/core/glass/glass_mode.dart';
import 'package:kupod_musicdisk/data/models/music_folder.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/data/repositories/local_music_repository.dart';
import 'package:kupod_musicdisk/modules/library/folders_page.dart';
import 'package:kupod_musicdisk/modules/player/secondary_mini_player.dart';
import 'package:kupod_musicdisk/providers/car_mode_provider.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/favorites_provider.dart';
import 'package:kupod_musicdisk/providers/library_provider.dart';
import 'package:kupod_musicdisk/providers/local_favorites_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/services/kugou_api/kugou_api_client.dart';
import 'package:kupod_musicdisk/widgets/glass/glass_top_mask.dart';
import 'package:kupod_musicdisk/widgets/glass_floating_header.dart';

class _Player extends ChangeNotifier implements PlayerProvider {
  @override
  Song? get currentSong => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Song _song(String id, String path, {String? folder}) => Song(
  id: id,
  title: id,
  artist: '歌手',
  album: '专辑',
  duration: const Duration(minutes: 3),
  localPath: path,
  folderPath: folder,
);

const _folderPath = '/storage/emulated/0/Music/AlbumA';

/// 取文件夹页用的 MusicFolder（与本地音乐页分类口径一致）。
Future<MusicFolder> _loadFolder() async {
  await LocalMusicRepository().saveSongs([
    _song('a', '$_folderPath/a.mp3', folder: _folderPath),
    _song('b', '$_folderPath/b.mp3', folder: _folderPath),
  ]);
  final library = LibraryProvider();
  addTearDown(library.dispose);
  await library.loadSavedSongs();
  return library.folders.first;
}

Future<void> _pump(
  WidgetTester tester,
  MusicFolder folder, {
  required bool glass,
}) async {
  kLiquidGlassEnabled.value = glass;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(900, 1000);
  addTearDown(tester.view.reset);

  final player = _Player();
  addTearDown(player.dispose);
  final library = LibraryProvider();
  addTearDown(library.dispose);
  await library.loadSavedSongs();

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<LibraryProvider>.value(value: library),
        ChangeNotifierProvider<PlayerProvider>.value(value: player),
        ChangeNotifierProvider(create: (_) => CarModeProvider()),
        ChangeNotifierProvider(create: (_) => DeviceProvider()),
        ChangeNotifierProvider(create: (_) => FavoritesProvider()),
        ChangeNotifierProvider(create: (_) => LocalFavoritesProvider()),
      ],
      child: MaterialApp(
        home: SecondaryMiniPlayerHost(
          child: FolderSongsPage(folder: folder),
        ),
      ),
    ),
  );
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // 页面依赖的 Provider（Favorites / SecondaryMiniPlayer）会经
    // KugouApiClient 拦截器挂 8s 就绪等待定时器；标记已就绪避免残留 pending timer。
    KugouApiClient.markServerReady();
  });
  tearDown(() => kLiquidGlassEnabled.value = false);

  testWidgets('玻璃开：body 在栏下 + 栏底遮罩 + 计数行走浮层', (tester) async {
    final folder = await _loadFolder();
    await _pump(tester, folder, glass: true);

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
    expect(scaffold.extendBodyBehindAppBar, isTrue,
        reason: 'body 不在栏下，玻璃顶栏背后就没有内容可透出');
    expect(find.byType(GlassTopMask), findsWidgets,
        reason: '缺栏底 alpha 遮罩，栏底与内容会硬切');

    // 计数行必须浮在列表上：列表视口铺到 y=0，内容才能滚到它背后。
    final listTop = tester.getRect(find.byType(ListView).first).top;
    expect(listTop, 0,
        reason: '计数行若是占位结构，列表会从它下方开始（实测 $listTop）');

    // 计数行本身仍在（浮层形式），且「随机播放」入口没丢。
    expect(find.text('2 首歌曲'), findsOneWidget);
    expect(find.byTooltip('随机播放'), findsOneWidget);
  });

  testWidgets('运行时翻转：浮层与占位两态互换', (tester) async {
    final folder = await _loadFolder();
    await _pump(tester, folder, glass: false);

    // 非玻璃态：无遮罩、body 不在栏下、计数行是普通占位。
    expect(find.byType(GlassTopMask), findsNothing);
    expect(find.byType(GlassFloatingHeader), findsNothing);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
      isFalse,
    );
    expect(find.text('2 首歌曲'), findsOneWidget);

    // 翻转开：同帧换成浮层结构（页面必须订阅 kLiquidGlassEnabled）。
    kLiquidGlassEnabled.value = true;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(GlassTopMask), findsWidgets,
        reason: '页面未订阅 kLiquidGlassEnabled，缓存的子树不会重跑 build');
    expect(find.byType(GlassFloatingHeader), findsOneWidget);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
      isTrue,
    );
  });
}
