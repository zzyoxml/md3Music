// 发现页三个二级详情页（每日推荐 / 刷歌推荐 / 新歌速递）的液态玻璃适配回归钉。
//
// 钉四件事：
// 1. 玻璃开 → 顶栏换 alpha 渐变遮罩、返回键走正圆玻璃钮、播放全部走右上角玻璃圆钮；
// 2. 玻璃关 → 逐像素回落原 Material 形态（无玻璃件）；
// 3. 播放全部在 AppBar.actions 内（右上角），body 不再有满宽文字按钮；
// 4. 点击播放全部确实触达 PlayerProvider.playOnlinePlaylist，空数据时不渲染按钮。
//
// 宿主与 app.dart 同构：GlassLayer + GlassUiLocalizations.delegate + Provider 全集；
// 页面经 push 进入（canPop 为真），返回键才会渲染。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/discover/discover_page.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/favorites_provider.dart';
import 'package:md3music/providers/grid_columns_provider.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:md3music/widgets/scroll_aware_app_bar.dart';
import 'package:md3music/widgets/song_list_item.dart';

/// 内存版 KugouProvider：三个列表由构造参数提供，网络方法一律 no-op，
/// 避免详情页 initState 拉数据时的真实请求 / 未决 Timer。
class _FakeKugou extends KugouProvider {
  _FakeKugou({
    List<KugouSongDetail> recommend = const [],
    List<KugouSongDetail> homeDiscover = const [],
    List<KugouSongDetail> newSongs = const [],
  })  : _recommend = recommend,
        _homeDiscover = homeDiscover,
        _new = newSongs,
        super(registerDeviceOnStart: false);

  final List<KugouSongDetail> _recommend;
  final List<KugouSongDetail> _homeDiscover;
  final List<KugouSongDetail> _new;

  @override
  List<KugouSongDetail> get recommendSongs => _recommend;

  @override
  List<KugouSongDetail> get homeDiscoverSongs => _homeDiscover;

  @override
  List<KugouSongDetail> get newSongs => _new;

  @override
  List<Song> get homeDiscoverSongsAsSongs =>
      _homeDiscover.map((e) => e.toSong()).toList();

  @override
  Future<void> getRecommendDaily({bool forceRefresh = false}) async {}

  @override
  Future<void> getHomeDiscover({bool forceRefresh = false}) async {}

  @override
  Future<void> getNewSongs({bool forceRefresh = false}) async {}

  @override
  Future<List<KugouSongDetail>> fetchMoreHomeDiscover({
    int minCount = KugouProvider.homeDiscoverBatchSize,
    int maxAttempts = KugouProvider.homeDiscoverMaxAttempts,
  }) async =>
      const [];

  @override
  Future<List<KugouSongDetail>> fetchMoreNewSongs() async => const [];
}

/// 记录播放调用的 PlayerProvider：不真起 audio_service。
class _FakePlayer extends PlayerProvider {
  final List<List<Song>> playCalls = [];

  @override
  Song? get currentSong => null;

  @override
  Future<void> playOnlinePlaylist(
    List<Song> songs,
    int startIndex, {
    String? playingSourcePlaylistId,
  }) async {
    playCalls.add(songs);
  }
}

const List<KugouSongDetail> _songs = [
  KugouSongDetail(hash: 'd1', songName: '日推一', artistName: '甲'),
  KugouSongDetail(hash: 'd2', songName: '日推二', artistName: '乙'),
];

/// 玻璃件含持续动效，pumpAndSettle 会超时提前返回；用有界帧泵。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 30}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  tearDown(() => kLiquidGlassEnabled.value = false);

  /// 把 [page] 作为二级路由 push 进去（返回键才会出现）。
  Future<_FakePlayer> pumpDetail(
    WidgetTester tester, {
    required Widget page,
    required bool glass,
    List<KugouSongDetail> recommend = const [],
    List<KugouSongDetail> homeDiscover = const [],
    List<KugouSongDetail> newSongs = const [],
  }) async {
    kLiquidGlassEnabled.value = glass;
    final kugou = _FakeKugou(
      recommend: recommend,
      homeDiscover: homeDiscover,
      newSongs: newSongs,
    );
    final player = _FakePlayer();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>.value(value: kugou),
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider<CarModeProvider>(
            create: (_) => CarModeProvider(),
          ),
          ChangeNotifierProvider<FavoritesProvider>(
            create: (_) => FavoritesProvider(syncOnStart: false),
          ),
          ChangeNotifierProvider<LocalFavoritesProvider>(
            create: (_) => LocalFavoritesProvider(),
          ),
          ChangeNotifierProvider<DeviceProvider>(
            create: (_) => DeviceProvider(),
          ),
          ChangeNotifierProvider<GridColumnsProvider>(
            create: (_) => GridColumnsProvider(),
          ),
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ChangeNotifierProvider<TabConfigProvider>(
            create: (_) => TabConfigProvider(),
          ),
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
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => page),
                  ),
                  child: const Text('进入详情'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入详情'));
    await _pumpFrames(tester);
    return player;
  }

  /// 三个页面共有的断言：播放按钮必须在 AppBar 内（右上角），
  /// body 里不再有旧的满宽「播放全部」文字按钮。
  void expectPlayAllInTopBar(WidgetTester tester) {
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byTooltip('播放全部'),
      ),
      findsOneWidget,
      reason: '播放全部必须位于顶栏 actions（右上角）',
    );
    expect(find.text('播放全部'), findsNothing);
  }

  for (final entry in [
    (
      name: '每日推荐',
      page: const DailyRecommendDetailPage(),
      which: 'recommend',
    ),
    (
      name: '刷歌推荐',
      page: const HomeDiscoverDetailPage(),
      which: 'home',
    ),
    (
      name: '新歌速递',
      page: const NewSongDetailPage(),
      which: 'new',
    ),
  ]) {
    testWidgets('${entry.name}：玻璃关回落 Material，无遮罩/玻璃件', (tester) async {
      final args = <String, List<KugouSongDetail>>{
        'recommend': _songs,
        'home': _songs,
        'new': _songs,
      };
      await pumpDetail(
        tester,
        page: entry.page,
        glass: false,
        recommend: args['recommend']!,
        homeDiscover: args['home']!,
        newSongs: args['new']!,
      );

      expect(find.byType(GlassTopMask), findsNothing);
      expect(find.byType(AppBackButton), findsNothing);
      expect(find.byType(prism.LiquidGlass), findsNothing);
      expectPlayAllInTopBar(tester);
    });

    testWidgets('${entry.name}：玻璃开走遮罩 + 玻璃返回键 + 右上角玻璃播放钮',
        (tester) async {
      await pumpDetail(
        tester,
        page: entry.page,
        glass: true,
        recommend: _songs,
        homeDiscover: _songs,
        newSongs: _songs,
      );

      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(find.byType(AppBackButton), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(AppIconButton),
        ),
        findsWidgets,
      );
      expectPlayAllInTopBar(tester);
      // 播放按钮本体是玻璃圆钮。
      final play = find.descendant(
        of: find.byType(AppBar),
        matching: find.byTooltip('播放全部'),
      );
      expect(
        find.descendant(of: play, matching: find.byType(prism.LiquidGlass)),
        findsOneWidget,
      );
    });

    testWidgets('${entry.name}：空数据时播放全部不渲染', (tester) async {
      await pumpDetail(tester, page: entry.page, glass: true);

      expect(find.byTooltip('播放全部'), findsNothing);
    });
  }

  testWidgets('每日推荐：玻璃开走听书同款 ScrollAwareAppBar，首行留出遮罩 overhang',
      (tester) async {
    await pumpDetail(
      tester,
      page: const DailyRecommendDetailPage(),
      glass: true,
      recommend: _songs,
    );

    // 顶栏必须与听书页同款：ScrollAwareAppBar 内部关掉 elevation 边界、
    // 用 GlassTopMask 平滑渐隐；裸 AppBar 会在滚动时画分割线造成遮罩断层。
    expect(find.byType(ScrollAwareAppBar), findsWidgets);
    expect(
      find.descendant(
        of: find.byType(ScrollAwareAppBar),
        matching: find.byType(GlassTopMask),
      ),
      findsOneWidget,
    );

    // 首行必须留出「顶栏高 + 2 × 遮罩 overhang」的净空：光留到栏底会被
    // 半透明渐隐区压暗，留两倍 overhang 给渐隐区外再加一段呼吸。
    final appBarBottom = tester.getRect(find.byType(AppBar)).bottom;
    final firstRowTop = tester.getRect(find.byType(SongListItem).first).top;
    final gap = firstRowTop - appBarBottom;
    expect(
      gap,
      inInclusiveRange(38, 46),
      reason: '首行距栏底应约等于两倍遮罩 overhang(40dp)，实测 $gap',
    );
  });

  testWidgets('每日推荐：点播放全部按第一首起播整份列表', (tester) async {
    final player = await pumpDetail(
      tester,
      page: const DailyRecommendDetailPage(),
      glass: true,
      recommend: _songs,
    );

    await tester.tap(find.byTooltip('播放全部'));
    await _pumpFrames(tester, frames: 5);

    expect(player.playCalls, hasLength(1));
    expect(player.playCalls.first.length, _songs.length);
  });

  testWidgets('新歌速递：点播放全部按第一首起播整份列表', (tester) async {
    final player = await pumpDetail(
      tester,
      page: const NewSongDetailPage(),
      glass: true,
      newSongs: _songs,
    );

    await tester.tap(find.byTooltip('播放全部'));
    await _pumpFrames(tester, frames: 5);

    expect(player.playCalls, hasLength(1));
    expect(player.playCalls.first.length, _songs.length);
  });
}
