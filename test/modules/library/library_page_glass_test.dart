// 「本地音乐」页可折叠 header（搜索胶囊 + 分类页签）的液态玻璃浮层回归钉。
//
// **背景**（2026-12-02 用户反馈）：「我的收藏页面和本地音乐顶部页签底下无法透过
// 内容」。搜索框与分类行为了「上滑收起」被从 `AppBar.bottom` 搬进了 body 的
// `Column` 里**占位** —— 列表只能从它下方才开始，分类页签背后永远是空白页面底，
// 玻璃读起来就是一块实色（见 docs/agents/glass-pages.md §5.2）。
//
// 钉四件事：
// 1. 玻璃开：header 是浮层，列表视口顶在 y=0，首个曲目不被页签压住；
// 2. 玻璃关：无浮层、无遮罩，回落「占位 header + 列表」；
// 3. 运行时翻转：两态同帧互换；
// 4. 搜索框在玻璃态外套 prism 玻璃胶囊且填充透明（否则是块实色补丁）。

import 'package:flutter_test/flutter_test.dart';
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
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/favorites_provider.dart';
import 'package:md3music/providers/grid_columns_provider.dart';
import 'package:md3music/providers/library_provider.dart';
import 'package:md3music/providers/listen_together_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/widgets/glass/glass_tab_bar.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:md3music/widgets/glass_floating_header.dart';

// 本项目 Scaffold 给 body 包的是 material_ui 自家的 Material 类，与其他地方
// 的 flutter/material 同名不同型；统一从这里取组件与 Theme。
import 'package:material_ui/material_ui.dart';

Song _song(String id) => Song(
  id: id,
  title: '曲目 $id',
  artist: '歌手',
  album: '专辑',
  duration: const Duration(minutes: 3),
  localPath: '/Music/A/$id.mp3',
);

/// 直接给出歌曲列表的 LibraryProvider：页面只关心「有内容可滚」。
class _Library extends LibraryProvider {
  _Library(this.mutableSongs);

  final List<Song> mutableSongs;

  @override
  bool get hasMusic => mutableSongs.isNotEmpty;

  @override
  List<Song> get songs => mutableSongs;

  @override
  List<Song> get allSongs => mutableSongs;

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
  @override
  Song? get currentSong => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
  });

  /// 玻璃件含持续动效，pumpAndSettle 会超时；有界帧泵代替。
  Future<void> pumpFrames(WidgetTester tester, {int frames = 40}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> pumpPage(WidgetTester tester, {required bool glass}) async {
    kLiquidGlassEnabled.value = glass;
    // 状态栏 24 → 玻璃态内衬 = 24 + 56 = 80。DPR=1：padding 是物理像素。
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.padding = FakeViewPadding.zero;
      tester.view.viewPadding = FakeViewPadding.zero;
    });

    final library = _Library([for (var i = 0; i < 8; i++) _song('s$i')]);
    final player = _Player();
    addTearDown(() {
      library.dispose();
      player.dispose();
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryProvider>.value(value: library),
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider(create: (_) => LocalFavoritesProvider()),
          // SongListItem 读云端收藏集合（心形状态），缺即构建失败。
          ChangeNotifierProvider(
            create: (_) => FavoritesProvider(syncOnStart: false),
          ),
          // 随机播放走 blockedByRoomOwnership，会 read 一起听 Provider。
          ChangeNotifierProvider(create: (_) => ListenTogetherProvider()),
          ChangeNotifierProvider(create: (_) => TabConfigProvider()),
          ChangeNotifierProvider(create: (_) => GridColumnsProvider()),
          ChangeNotifierProvider(create: (_) => DeviceProvider()),
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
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
      ),
    );
    await pumpFrames(tester);
  }

  double appBarBottomOf(WidgetTester tester) =>
      tester.getRect(find.byType(AppBar)).bottom;

  testWidgets('玻璃开：分类页签是浮层，曲目列表顶到 y=0 从它背后滚过', (tester) async {
    await pumpPage(tester, glass: true);

    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
      isTrue,
      reason: 'body 不在栏下，玻璃顶栏背后就没有内容可透出',
    );
    expect(find.byType(GlassTopMask), findsOneWidget);
    expect(
      find.byType(GlassFloatingHeader),
      findsOneWidget,
      reason: 'header 在 Column 里占位时，分类页签背后永远是空白页面底',
    );
    // 分类页签走 prism Dock（玻璃态的正确形态）
    expect(find.byType(GlassTabBar), findsOneWidget);
    expect(find.byType(prism.NavigationDock), findsOneWidget);

    // 列表视口必须铺满整个 body：页签背后才有内容经过。
    final listTop = tester.getRect(find.byType(ListView).first).top;
    expect(listTop, 0, reason: 'header 若是占位结构，列表会从它下方开始（实测 $listTop）');

    // 首个曲目行必须让出浮层 header 的真实高度，不被页签压住。
    final double stripBottom = tester.getRect(find.byType(GlassTabBar)).bottom;
    final double firstRow = tester.getRect(find.text('曲目 s0')).top;
    expect(
      firstRow,
      greaterThanOrEqualTo(stripBottom),
      reason: '首个曲目被分类页签压住了：行顶 $firstRow < 页签底 $stripBottom',
    );
    // header 本身也要让开浮顶栏（状态栏 24 + 工具栏 56 = 80）。
    expect(
      tester.getRect(find.byType(GlassTabBar)).top,
      greaterThanOrEqualTo(appBarBottomOf(tester)),
      reason: '分类页签被顶进顶栏，说明内衬少算了状态栏高度',
    );
  });

  testWidgets('玻璃关：逐像素回落（无浮层 / 无遮罩 / body 不在栏下）', (tester) async {
    await pumpPage(tester, glass: false);

    expect(find.byType(GlassTopMask), findsNothing);
    expect(find.byType(GlassFloatingHeader), findsNothing);
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
      isFalse,
    );
    // 非玻璃态仍是「占位 header + 列表」，列表不在 y=0。
    expect(
      tester.getRect(find.byType(ListView).first).top,
      greaterThan(appBarBottomOf(tester)),
    );
    expect(find.byType(prism.NavigationDock), findsNothing);
    // 内容照常渲染
    expect(find.text('曲目 s0'), findsOneWidget);
  });

  testWidgets('运行时翻转开关：两态即时互换', (tester) async {
    await pumpPage(tester, glass: false);
    expect(find.byType(GlassFloatingHeader), findsNothing);

    kLiquidGlassEnabled.value = true;
    await pumpFrames(tester);
    expect(
      find.byType(GlassFloatingHeader),
      findsOneWidget,
      reason: '页面必须订阅 kLiquidGlassEnabled，否则缓存的子树不会重跑 build',
    );
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).last).extendBodyBehindAppBar,
      isTrue,
    );
    expect(tester.getRect(find.byType(ListView).first).top, 0);

    kLiquidGlassEnabled.value = false;
    await pumpFrames(tester);
    expect(find.byType(GlassFloatingHeader), findsNothing);
  });

  testWidgets('玻璃开：搜索框外套 prism 玻璃胶囊且填充透明', (tester) async {
    await pumpPage(tester, glass: true);

    final searchBox = find.widgetWithText(TextField, '搜索本地音乐');
    expect(searchBox, findsOneWidget);
    expect(
      find.ancestor(of: searchBox, matching: find.byType(prism.LiquidGlass)),
      findsWidgets,
      reason: '玻璃态搜索框不换玻璃就会在页面上留一块实色矩形',
    );
    final field = tester.widget<TextField>(searchBox);
    expect(
      field.decoration?.fillColor,
      Colors.transparent,
      reason: '不透明填充会盖掉外层玻璃的折射',
    );
  });

  testWidgets('一级横滑让位：子页签不横滑切分类，点击顶部分类按钮切换', (tester) async {
    await pumpPage(tester, glass: true);

    int? selectedTab() =>
        tester.widget<GlassTabBar>(find.byType(GlassTabBar)).selectedIndex;
    expect(selectedTab(), 0);

    await tester.fling(find.text('曲目 s0'), const Offset(-300, 0), 1200);
    await pumpFrames(tester);
    expect(selectedTab(), 0, reason: '向左横滑不应切到专辑页（让位外层一级切页）');
    await tester.fling(find.byType(PageView).first, const Offset(300, 0), 1200);
    await pumpFrames(tester);
    expect(selectedTab(), 0, reason: '向右横滑也不应切子分类页');

    final albumTab = find.descendant(
      of: find.byType(GlassTabBar),
      matching: find.text('专辑'),
    );
    expect(albumTab, findsOneWidget);
    await tester.tap(albumTab);
    await pumpFrames(tester);
    expect(selectedTab(), 1, reason: '点击顶部分类按钮应切到专辑页');
  });
}
