import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/services/cache/offline_cache_store.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/modules/settings/offline_cache_songs_page.dart';
import 'package:kupod_musicdisk/providers/favorites_provider.dart';
import 'package:kupod_musicdisk/providers/local_favorites_provider.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/widgets/smart_artwork_image.dart';
import 'package:kupod_musicdisk/widgets/song_list_item.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeStore extends OfflineCacheStore {
  final songs = [
    for (final (id, bytes, played) in [
      ('甲', 1000000, 9),
      ('乙', 3000000, 1),
      ('丙', 9000000, 5),
    ])
      OfflineCachedSongSummary(
        songId: id,
        song: Song(
          id: id,
          title: id,
          artist: '歌手',
          album: '專輯',
          duration: const Duration(minutes: 3),
        ),
        quality: 'flac',
        completeAudioBytes: id == '丙' ? 0 : bytes,
        artworkBytes: 0,
        lyricBytes: 0,
        tempCacheBytes: id == '丙' ? bytes : 0,
        lastPlayedAt: played,
        hasComplete: id != '丙',
        isActive: false,
      ),
  ];

  @override
  Future<OfflineCacheStats> getStats() async => const OfflineCacheStats(
    completeAudioBytes: 4000000,
    tempCacheBytes: 9000000,
    artworkBytes: 0,
    lyricBytes: 0,
    completeSongCount: 2,
    tempEntryCount: 0,
    dataLimitBytes: 1000000000,
    tempLimitBytes: 1000000000,
  );

  @override
  Future<List<OfflineCachedSongSummary>> listCachedSongSummaries() async =>
      songs.toList();

  @override
  Future<bool> deleteSongData(String songId) async {
    songs.removeWhere((song) => song.songId == songId);
    return true;
  }

  @override
  Future<void> clearTempCache() async =>
      songs.removeWhere((song) => !song.hasComplete);
}

void main() {
  late _FakeStore store;

  Future<void> pumpPage(WidgetTester tester, OfflineCacheSongsPage page) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => PlayerProvider()),
          ChangeNotifierProvider(create: (_) => FavoritesProvider()),
          ChangeNotifierProvider(create: (_) => LocalFavoritesProvider()),
        ],
        child: MaterialApp(home: page),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  setUp(() => store = _FakeStore());

  double y(WidgetTester tester, String id) =>
      tester.getCenter(find.text(id)).dy;

  testWidgets('固化頁：只列已固化的歌，封面與列高同其他列表，可排序與刪除', (tester) async {
    await pumpPage(tester, OfflineCacheSongsPage.finalized(store: store));
    expect(find.text('丙'), findsNothing, reason: '快取歌曲在另一頁');
    expect(find.byType(SmartArtworkImage), findsNWidgets(2));
    // 封面 52 + 上下各 6。
    expect(tester.getSize(find.byType(SongListItem).first).height, 64);
    // 大小前面不加標籤。
    expect(find.text('歌手 · 無損 FLAC · 3 MB'), findsOneWidget);
    expect(y(tester, '乙'), lessThan(y(tester, '甲')), reason: '預設按大小');

    await tester.tap(find.text('最近播放').hitTestable());
    await tester.pumpAndSettle();
    expect(y(tester, '甲'), lessThan(y(tester, '乙')));

    await tester.tap(find.byTooltip('删除').first);
    await tester.pumpAndSettle();
    expect(find.text('甲'), findsNothing);
    expect(find.text('乙'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('固化頁清空：取消不刪，確認後只刪固化的歌', (tester) async {
    await pumpPage(tester, OfflineCacheSongsPage.finalized(store: store));
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(store.songs, hasLength(3));

    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空').last);
    await tester.pumpAndSettle();
    expect(store.songs.map((song) => song.songId), ['丙']);
    expect(find.text('暂无已固化的歌曲'), findsOneWidget);
  });

  testWidgets('快取頁：只列快取的歌，清空不動固化的歌', (tester) async {
    await pumpPage(tester, OfflineCacheSongsPage.temporary(store: store));
    expect(find.text('甲'), findsNothing);
    expect(find.text('歌手 · 無損 FLAC · 9 MB'), findsOneWidget);
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空').last);
    await tester.pumpAndSettle();
    expect(store.songs.map((song) => song.songId), ['甲', '乙']);
    expect(find.text('暂无临时缓存'), findsOneWidget);
  });

  testWidgets('排序按鈕按住會變寬', (tester) async {
    await pumpPage(tester, OfflineCacheSongsPage.finalized(store: store));
    final recent = find.text('最近播放').hitTestable();
    final button = find.ancestor(
      of: recent,
      matching: find.byType(M3EToggleButton),
    );
    final idle = tester.getSize(button).width;
    final gesture = await tester.startGesture(tester.getCenter(recent));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getSize(button).width, greaterThan(idle + 2));
    await gesture.up();
    await tester.pumpAndSettle();
  });
}
