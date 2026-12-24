// 轮播自动切换归属与 CD 重置回归测试。
//
// 钉住：
// 1. 同一时刻只有当前视口内第一个可见轮播自动切卡，其余轮播不动；
// 2. 纵向滚动使另一个轮播成为第一个可见后，自动切换归属随之切换；
// 3. 用户横向划卡松手后重新计满 10 秒；点击窄卡同样重置；
// 4. 自动切换动画完成后再计下一个 10 秒；
// 5. 轮播完全不可见时不计时，恢复可见后重新计满 10 秒。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/data/models/song.dart';
import 'package:md3music/providers/favorites_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/widgets/discover_carousel_autoplay.dart';
import 'package:md3music/widgets/discover_song_card.dart';

Song _song(int i, {String prefix = 's'}) => Song(
      id: '$prefix$i',
      title: '$prefix 歌$i',
      artist: '$prefix 歌手$i',
      album: '专辑$i',
      duration: const Duration(minutes: 3),
      isOnline: true,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late PlayerProvider player;
  late FavoritesProvider favorites;
  late LocalFavoritesProvider localFavorites;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    player = PlayerProvider();
    favorites = FavoritesProvider();
    localFavorites = LocalFavoritesProvider();
  });

  tearDown(() {
    player.dispose();
    favorites.dispose();
    localFavorites.dispose();
  });

  void usePhoneView(WidgetTester tester) {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<void> pumpTwoCarousels(
    WidgetTester tester, {
    required DiscoverCarouselAutoPlayCoordinator coordinator,
    double viewportHeight = 700,
  }) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider<FavoritesProvider>.value(value: favorites),
          ChangeNotifierProvider<LocalFavoritesProvider>.value(
            value: localFavorites,
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: viewportHeight,
              child: NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  coordinator.handleScroll(n);
                  return false;
                },
                child: SingleChildScrollView(
                  key: coordinator.viewportKey,
                  child: Column(
                  children: [
                    SizedBox(
                      height: DiscoverCarouselMetrics.heroHeight,
                      child: DiscoverSongCarousel(
                        key: const ValueKey('first'),
                        songs: [
                          for (var i = 0; i < 3; i++) _song(i, prefix: 'a')
                        ],
                        onPlay: (_) {},
                        onFavoriteToggle: (_) {},
                        autoPlayCoordinator: coordinator,
                      ),
                    ),
                    SizedBox(
                      height: DiscoverCarouselMetrics.heroHeight,
                      child: DiscoverSongCarousel(
                        key: const ValueKey('second'),
                        songs: [
                          for (var i = 0; i < 3; i++) _song(i, prefix: 'b')
                        ],
                        onPlay: (_) {},
                        onFavoriteToggle: (_) {},
                        autoPlayCoordinator: coordinator,
                      ),
                    ),
                    const SizedBox(height: 100),
                  ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  Finder carouselByKey(String key) => find.byKey(ValueKey(key));

  Finder pageViewIn(String key) => find.descendant(
        of: carouselByKey(key),
        matching: find.byType(PageView),
      );

  double currentPage(WidgetTester tester, String key) {
    final pageView = tester.widget<PageView>(pageViewIn(key));
    return pageView.controller!.page ?? 0.0;
  }

  /// 让到点的自动切换动画走完：第一拍让定时器触发并启动动画，第二拍让
  /// 500ms 动画结束，第三拍给 whenComplete 续计时留一拍。
  Future<void> finishAutoSwitch(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 10));
  }

  testWidgets('只有视口内第一个可见轮播自动切换', (tester) async {
    usePhoneView(tester);
    final coordinator = DiscoverCarouselAutoPlayCoordinator();
    addTearDown(coordinator.dispose);
    await pumpTwoCarousels(tester, coordinator: coordinator);

    expect(currentPage(tester, 'first'), 0.0);
    expect(currentPage(tester, 'second'), 0.0);

    // 9.5 秒：两个轮播都还没切
    await tester.pump(const Duration(milliseconds: 9500));
    await tester.pump(const Duration(milliseconds: 100));
    expect(currentPage(tester, 'first'), 0.0);
    expect(currentPage(tester, 'second'), 0.0);

    // 10 秒到点：第一个切到第 2 张
    await finishAutoSwitch(tester);
    expect(currentPage(tester, 'first'), 1.0);
    expect(currentPage(tester, 'second'), 0.0, reason: '第二个轮播不应自动切换');

    // 再等 10 秒：第一个切到第 3 张，第二个始终不动
    await tester.pump(const Duration(seconds: 10));
    await finishAutoSwitch(tester);
    expect(currentPage(tester, 'first'), 2.0);
    expect(currentPage(tester, 'second'), 0.0);

    // 清理 pending timer
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('滚动使第二个成为第一个可见后，自动切换归属切换', (tester) async {
    usePhoneView(tester);
    final coordinator = DiscoverCarouselAutoPlayCoordinator();
    addTearDown(coordinator.dispose);
    await pumpTwoCarousels(
      tester,
      coordinator: coordinator,
      viewportHeight: 100,
    );

    // 初始：第一个轮播在视口内（top=0），第二个在视口下方
    await tester.pump(const Duration(milliseconds: 50));
    // 向上滚，使第二个轮播成为视口内第一个可见轮播
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 新归属应从 0 重新计满 10 秒：9.5 秒时仍未切
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(milliseconds: 500));
    expect(currentPage(tester, 'second'), 0.0,
        reason: '切换归属后应从 0 重新计满 10 秒');
    expect(currentPage(tester, 'first'), 0.0,
        reason: '第一个轮播已不可见，不应自动切换');

    // 满 10 秒后第二个切卡
    await tester.pump(const Duration(milliseconds: 600));
    await finishAutoSwitch(tester);
    expect(currentPage(tester, 'second'), 1.0);
    expect(currentPage(tester, 'first'), 0.0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('用户横滑松手后重新计满 10 秒', (tester) async {
    usePhoneView(tester);
    final coordinator = DiscoverCarouselAutoPlayCoordinator();
    addTearDown(coordinator.dispose);
    await pumpTwoCarousels(tester, coordinator: coordinator);

    // 7 秒时用户横滑
    await tester.pump(const Duration(seconds: 7));
    await tester.drag(pageViewIn('first'), const Offset(-240, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(currentPage(tester, 'first'), 1.0, reason: '横滑应切到下一张');

    // 松手后 9 秒：仍未自动切换
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(milliseconds: 100));
    expect(currentPage(tester, 'first'), 1.0,
        reason: '用户划卡后未满 10 秒不应自动切换');

    // 满 10 秒：自动切到下一张
    await tester.pump(const Duration(seconds: 1));
    await finishAutoSwitch(tester);
    expect(currentPage(tester, 'first'), 2.0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('点击窄卡同样重置 10 秒 CD', (tester) async {
    usePhoneView(tester);
    final coordinator = DiscoverCarouselAutoPlayCoordinator();
    addTearDown(coordinator.dispose);
    await pumpTwoCarousels(tester, coordinator: coordinator);

    // 初始主位是 a0；点右侧窄卡 a1 切到第 2 张。
    final rightSide = find.descendant(
      of: carouselByKey('first'),
      matching: find.byWidgetPredicate(
        (w) => w is DiscoverSongCard && !w.isHero && w.song.id == 'a1',
      ),
    );
    expect(rightSide, findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    final sideTap = tester.widget<GestureDetector>(
      find.ancestor(of: rightSide, matching: find.byType(GestureDetector)).first,
    );
    sideTap.onTap!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(currentPage(tester, 'first'), 1.0);

    // 点击后 9 秒仍不自动切换
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(milliseconds: 100));
    expect(currentPage(tester, 'first'), 1.0);

    // 满 10 秒自动切到下一张
    await tester.pump(const Duration(seconds: 1));
    await finishAutoSwitch(tester);
    expect(currentPage(tester, 'first'), 2.0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('自动切换动画完成后才重新计下一个 10 秒', (tester) async {
    usePhoneView(tester);
    final coordinator = DiscoverCarouselAutoPlayCoordinator();
    addTearDown(coordinator.dispose);
    await pumpTwoCarousels(tester, coordinator: coordinator);

    // 10 秒到点：定时器触发，动画第一拍才开始
    await tester.pump(const Duration(seconds: 10));
    expect(currentPage(tester, 'first'), 0.0);
    await tester.pump(const Duration(milliseconds: 100));
    expect(currentPage(tester, 'first'), greaterThan(0.0));
    expect(currentPage(tester, 'first'), lessThan(1.0),
        reason: '10 秒到点后应处于 500ms 动画中');

    // 动画完成（这一刻起续计下一个 10 秒）
    await tester.pump(const Duration(milliseconds: 600));
    expect(currentPage(tester, 'first'), 1.0);

    // 从动画完成起再等 9.5 秒：仍未切
    await tester.pump(const Duration(milliseconds: 9500));
    expect(currentPage(tester, 'first'), 1.0);

    // 满 10 秒：切到第 3 张
    await finishAutoSwitch(tester);
    expect(currentPage(tester, 'first'), 2.0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('轮播滚出视口后停表，恢复可见后重新计满 10 秒', (tester) async {
    usePhoneView(tester);
    final coordinator = DiscoverCarouselAutoPlayCoordinator();
    addTearDown(coordinator.dispose);
    await pumpTwoCarousels(
      tester,
      coordinator: coordinator,
      viewportHeight: 100,
    );

    // 先让第一个轮播跑 5 秒
    await tester.pump(const Duration(seconds: 5));
    // 向下滚到底：视口只剩底部留白，两个轮播都不可见
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -900),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(currentPage(tester, 'first'), 0.0);

    // 再等 10 秒：无可见轮播，谁都不切
    await tester.pump(const Duration(seconds: 10));
    await finishAutoSwitch(tester);
    expect(currentPage(tester, 'first'), 0.0);
    expect(currentPage(tester, 'second'), 0.0);

    // 滚回顶部：第一个重新可见，应从 0 重新计满 10 秒
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, 900),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 9));
    await tester.pump(const Duration(milliseconds: 100));
    expect(currentPage(tester, 'first'), 0.0,
        reason: '恢复可见后未满 10 秒不应自动切换');
    await tester.pump(const Duration(seconds: 1));
    await finishAutoSwitch(tester);
    expect(currentPage(tester, 'first'), 1.0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('独立轮播（未传协调器）保持原有自动切换行为', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider<FavoritesProvider>.value(value: favorites),
          ChangeNotifierProvider<LocalFavoritesProvider>.value(
            value: localFavorites,
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 420,
              child: DiscoverSongCarousel(
                songs: [for (var i = 0; i < 3; i++) _song(i)],
                onPlay: (_) {},
                onFavoriteToggle: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final pageView = tester.widget<PageView>(find.byType(PageView));
    expect(pageView.controller!.page, 0.0);

    await tester.pump(const Duration(seconds: 10));
    await finishAutoSwitch(tester);
    expect(pageView.controller!.page, 1.0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
