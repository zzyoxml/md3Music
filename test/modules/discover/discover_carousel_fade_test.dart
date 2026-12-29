// 划卡时文字不重排、只做透明度变化的回归测试。
//
// 钉住：横向拖动导致卡片宽度插值变化时，主位卡的文字保持主位时的布局尺寸
// （不随当前卡片宽度重新折行/省略），内容层透明度随离中心距离线性变化。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/data/models/song.dart';
import 'package:md3music/providers/favorites_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/widgets/discover_song_card.dart';

Song _song(int i) => Song(
      id: 's$i',
      title: '一首名字比较长的歌曲用于验证划卡时文字是否发生重新排版 $i',
      artist: '歌手名字也比较长用于验证单行省略 $i',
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

  testWidgets('划卡过程中主位文字尺寸不随卡片宽度变化，透明度随拖动减小', (tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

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
                songs: [for (var i = 0; i < 4; i++) _song(i)],
                onPlay: (_) {},
                onFavoriteToggle: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final titleText = find.textContaining('一首名字比较长的歌曲');
    expect(titleText, findsWidgets);
    final titleBefore = tester.getSize(titleText.first);
    final cardBefore = tester.getSize(find.byType(DiscoverSongCard).first);

    // 找到主位卡内容层的 Opacity。
    double heroOpacity() {
      final opacityFinder = find.descendant(
        of: find.byType(DiscoverSongCard),
        matching: find.byType(Opacity),
      );
      var maxOpacity = 0.0;
      for (final element in opacityFinder.evaluate()) {
        final widget = element.widget as Opacity;
        if (widget.opacity > maxOpacity) maxOpacity = widget.opacity;
      }
      return maxOpacity;
    }

    expect(heroOpacity(), closeTo(1.0, 0.001));

    // 部分拖动：卡片宽度明显变窄但仍处于主位（t >= 0.5）。
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageView)),
    );
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump();

    final cardDuring = tester.getSize(find.byType(DiscoverSongCard).first);
    expect(cardDuring.width, lessThan(cardBefore.width),
        reason: '拖动时卡片宽度应在插值变小');

    // 标题仍按主位时的固定宽度布局，不随卡片宽度重新折行。
    final titleDuring = tester.getSize(titleText.first);
    expect(titleDuring.width, closeTo(titleBefore.width, 0.01),
        reason: '拖动过程中标题布局宽度应保持不变');
    expect(titleDuring.height, closeTo(titleBefore.height, 0.01),
        reason: '拖动过程中标题不应重新折行');

    final opacityDuring = heroOpacity();
    expect(opacityDuring, lessThan(1.0),
        reason: '离开中心时内容层透明度应开始下降');
    expect(opacityDuring, greaterThan(0.0),
        reason: '尚未离开主位时透明度不应归零');

    // 松手后让吸附动画完成并清理。
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
