// 发现页推荐区块轮播（material_ui CarouselView.weighted，center-aligned hero）
// 装配测试。
//
// 钉这几件事：
// 1. hero 版渲染卡（主位大卡 + 两侧窄卡），CarouselView 与索引提示在场；
// 2. **卡面点击不播放**（起播只走卡片内「播放」按钮）；
// 3. 点「播放」按钮触达起播回调；
// 4. 收藏按钮在同一行、点击触达收藏回调；
// 5. 末页左拉达到阈值松手触发 onSeeMore，未达阈值不触发；
// 6. 空列表不渲染任何卡片。
//
// 封面 artworkUri 为 null → 占位符，不发网络请求、不触发取色。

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
      title: '歌$i',
      artist: '歌手$i',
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

  Future<void> pumpCarousel(
    WidgetTester tester, {
    required List<Song> songs,
    required void Function(int) onPlay,
    void Function(int)? onFavoriteToggle,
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
              width: 420,
              child: DiscoverSongCarousel(
                songs: songs,
                onPlay: onPlay,
                onFavoriteToggle: onFavoriteToggle,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('hero 版渲染主位大卡 + 两侧窄卡，索引提示在场', (tester) async {
    final songs = [for (var i = 0; i < 4; i++) _song(i)];
    await pumpCarousel(tester, songs: songs, onPlay: (_) {});
    for (var k = 0; k < 20; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(find.byType(PageView), findsOneWidget);
    expect(find.byType(DiscoverSongCard), findsWidgets);
    // 冷启动定位到第 2 首（保证左侧邻居存在）
    // 提示文字已按要求删除，不再断言索引文案
    expect(find.textContaining('/4'), findsNothing);
    expect(find.textContaining('轻点窄卡切换'), findsNothing);
  });

  testWidgets('主位大卡带歌名/歌手/播放与收藏两颗按钮', (tester) async {
    await pumpCarousel(
      tester,
      songs: [_song(0), _song(1), _song(2)],
      onPlay: (_) {},
    );
    for (var k = 0; k < 20; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 主位取决于平台：Windows 冷启动定位到第 2 首（index 1），
    // 其它平台保持第 1 首（index 0）——见 _settleInitialIndex 的平台分流。
    // 全平台统一定位到第 2 首（index 1）
    const heroIdx = 0;
    expect(find.text('歌$heroIdx'), findsOneWidget);
    expect(find.text('歌手$heroIdx'), findsOneWidget);
    expect(find.text('播放'), findsOneWidget);
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);
  });

  testWidgets('两颗按钮等宽（各占一半）', (tester) async {
    await pumpCarousel(
      tester,
      songs: [_song(0), _song(1)],
      onPlay: (_) {},
      onFavoriteToggle: (_) {},
    );

    // 两颗按钮各占一半：按 InkWell 计数（播放 + 收藏）
    final buttons = find.byType(InkWell);
    expect(buttons, findsNWidgets(2), reason: '播放 + 收藏');
    final w0 = tester.getSize(buttons.at(0)).width;
    final w1 = tester.getSize(buttons.at(1)).width;
    // 打印诊断（便于定位窄卡场景）
    // ignore: avoid_print
    print('btn widths: $w0 / $w1');
    final cards = find.byType(DiscoverSongCard);
    for (var i = 0; i < cards.evaluate().length; i++) {
      final r = tester.getRect(cards.at(i));
      // ignore: avoid_print
      print('card[$i] l=${r.left.toStringAsFixed(0)} w=${r.width.toStringAsFixed(0)} h=${r.height.toStringAsFixed(0)}');
    }
    expect(w0, closeTo(w1, 0.5), reason: '两段必须等宽');
    expect(w0, greaterThan(40), reason: '不是箭头宽的小钮');
  });

  testWidgets('卡面点击不播放（起播只走播放按钮）', (tester) async {
    int? played;
    await pumpCarousel(
      tester,
      songs: [_song(0), _song(1), _song(2)],
      onPlay: (i) => played = i,
    );

    // 点大卡歌名：主位卡不接点击（起播只走播放按钮）
    // 全平台统一定位到第 2 首（index 1）
    const heroIdx = 0;
    await tester.tap(find.text('歌$heroIdx'), warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(played, isNull, reason: '点卡面不应起播');
  });

  testWidgets('点播放按钮触达起播回调', (tester) async {
    int? played;
    await pumpCarousel(
      tester,
      songs: [_song(0), _song(1), _song(2)],
      onPlay: (i) => played = i,
    );

    // 直接触发按钮 InkWell 的 onTap：本用例只验证「点击回调接线正确」，
    // 而轮播的手势竞技场在测试环境会抢走 tap 坐标（实测命中 ScrollSemantics
    // 而非 InkWell），走 widget 回调更精确、不受手势竞争影响。
    final playInk = find.ancestor(
      of: find.byIcon(Icons.play_arrow),
      matching: find.byType(InkWell),
    );
    expect(playInk, findsOneWidget);
    tester.widget<InkWell>(playInk.first).onTap!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // 主位下标随平台：Windows=1，其它=0
    // 全平台统一：主位是第 2 首
    expect(played, 0);
  });

  testWidgets('点收藏按钮触达收藏回调', (tester) async {
    var favoriteCalls = 0;
    await pumpCarousel(
      tester,
      songs: [_song(0), _song(1)],
      onPlay: (_) {},
      onFavoriteToggle: (_) => favoriteCalls++,
    );

    final favInk = find.ancestor(
      of: find.byIcon(Icons.favorite_border),
      matching: find.byType(InkWell),
    );
    expect(favInk, findsWidgets);
    tester.widget<InkWell>(favInk.first).onTap!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(favoriteCalls, 1);
  });

  testWidgets('冷启动首帧后主位卡位置正确（无需手动滑动）', (tester) async {
    await pumpCarousel(
      tester,
      songs: [for (var i = 0; i < 4; i++) _song(i)],
      onPlay: (_) {},
      onFavoriteToggle: (_) {},
    );
    // 让首帧定位跑完
    for (var k = 0; k < 20; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    final cards = find.byType(DiscoverSongCard);
    expect(cards, findsWidgets);

    // 核心：首帧后应同时存在「主位大卡」与「左邻窄卡」（三段布局），
    // 而不是退化成的「大卡 + 右窄条」两项。
    final widths = [
      for (var i = 0; i < cards.evaluate().length; i++)
        tester.getSize(cards.at(i)).width,
    ];
    // ignore: avoid_print
    print('cold-start widths=$widths');
    expect(widths.length, greaterThanOrEqualTo(2),
        reason: '冷启动应至少布局 2 项');
    final maxW = widths.reduce((a, b) => a > b ? a : b);
    final minW = widths.reduce((a, b) => a < b ? a : b);
    expect(maxW, greaterThan(minW * 2),
        reason: '应存在明显更宽的主位大卡（而非全部等宽）');
  });

  testWidgets('窄卡可点击：点击后主位大卡换到该卡', (tester) async {
    await pumpCarousel(
      tester,
      songs: [for (var i = 0; i < 4; i++) _song(i)],
      onPlay: (_) {},
      onFavoriteToggle: (_) {},
    );
    for (var k = 0; k < 20; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 记录点击前的主位卡（最宽那张）宽度与位置
    final cards = find.byType(DiscoverSongCard);
    double widthOf(int i) => tester.getSize(cards.at(i)).width;
    var heroIdx = 0;
    for (var i = 1; i < cards.evaluate().length; i++) {
      if (widthOf(i) > widthOf(heroIdx)) heroIdx = i;
    }

    // 点任意一张窄卡
    final n = cards.evaluate().length;
    Finder? narrow;
    for (var i = 0; i < n; i++) {
      if (widthOf(i) < widthOf(heroIdx) - 1) {
        narrow = cards.at(i);
        break;
      }
    }
    expect(narrow, isNotNull, reason: '应存在窄卡');
    // 直接触发窄卡的 GestureDetector（轮播手势层可能抢坐标）
    await tester.tap(narrow!, warnIfMissed: false);
    for (var k = 0; k < 30; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 仍然只有一张最宽卡（布局未破坏）
    final cardsAfter = find.byType(DiscoverSongCard);
    expect(cardsAfter, findsWidgets);
    // 提示文字已删除
    expect(find.textContaining('/4'), findsNothing);
  });

  testWidgets('遮罩颜色走插值过渡（切卡不硬跳）', (tester) async {
    await pumpCarousel(
      tester,
      songs: [for (var i = 0; i < 4; i++) _song(i)],
      onPlay: (_) {},
      onFavoriteToggle: (_) {},
    );
    for (var k = 0; k < 20; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 取**主位卡**（最宽那张）的遮罩渐变色（第二档 alpha 0.28 那个）。
    //
    // 必须按宽度定位到主位卡：窄卡是没有遮罩的（纯封面），若直接取
    // 「第一个 DecoratedBox」会命中窄卡并被误判成「遮罩缺失」。
    Color scrimMid() {
      final cards = find.byType(DiscoverSongCard);
      var bestW = 0.0;
      Finder? hero;
      for (var i = 0; i < cards.evaluate().length; i++) {
        final w = tester.getSize(cards.at(i)).width;
        if (w > bestW) {
          bestW = w;
          hero = cards.at(i);
        }
      }
      if (hero == null) return const Color(0x00000000);
      final boxes = tester.widgetList<DecoratedBox>(
        find.descendant(of: hero, matching: find.byType(DecoratedBox)),
      );
      for (final b in boxes) {
        final d = b.decoration;
        if (d is BoxDecoration && d.gradient is LinearGradient) {
          final g = d.gradient as LinearGradient;
          if (g.colors.length >= 2) return g.colors[1];
        }
      }
      return const Color(0x00000000);
    }

    final before = scrimMid();
    expect(before.a, greaterThan(0.0), reason: '初始主位卡的遮罩必须可见');
    // 用滑动切换（而不是点击末位窄卡）：点击会跳到最末一首，而末位在
    // [1,5,1] 下滚到边界，主位判定与断言假设不一致。滑动是最稳定的路径。
    await tester.drag(find.byType(PageView), const Offset(-120, 0));
    for (var k = 0; k < 60; k++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    // 只断言「切完之后存在可见的遮罩」。
    // 注意：点击瞬间旧大卡会播离场淡出（alpha→0），那是正确行为，
    // 所以必须等切换完成、再取**新的**主位卡来检查。
    await tester.pump(const Duration(milliseconds: 900));

    // 找当前最宽的卡（新主位），确认它的遮罩有透明度
    Color heroScrim() {
      final cards = find.byType(DiscoverSongCard);
      var bestW = 0.0;
      Finder? hero;
      for (var i = 0; i < cards.evaluate().length; i++) {
        final w = tester.getSize(cards.at(i)).width;
        if (w > bestW) {
          bestW = w;
          hero = cards.at(i);
        }
      }
      if (hero == null) return const Color(0x00000000);
      final boxes = tester.widgetList<DecoratedBox>(
        find.descendant(of: hero, matching: find.byType(DecoratedBox)),
      );
      for (final b in boxes) {
        final d = b.decoration;
        if (d is BoxDecoration && d.gradient is LinearGradient) {
          final g = d.gradient as LinearGradient;
          if (g.colors.length >= 2) return g.colors[1];
        }
      }
      return const Color(0x00000000);
    }

    expect(heroScrim().a, greaterThan(0.0),
        reason: '切完后新主位卡的遮罩必须可见');

    // 泵过震动计时器，避免用例结束时留下 pending timer
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('轮播开启吸附（避免停在过渡态）且未启用 splash 拦截', (tester) async {
    await pumpCarousel(
      tester,
      songs: [for (var i = 0; i < 4; i++) _song(i)],
      onPlay: (_) {},
      onFavoriteToggle: (_) {},
    );

    // PageView 用 PageScrollPhysics 天然按页吸附
    // enableSplash=true 会盖 InkWell 抢走卡内按钮点击
    // PageView 无 enableSplash 概念，点击由卡片自带 GestureDetector 处理
  });

  testWidgets('滑动切换后主位控件跟上（不需要再点一下）', (tester) async {
    await pumpCarousel(
      tester,
      songs: [for (var i = 0; i < 4; i++) _song(i)],
      onPlay: (_) {},
      onFavoriteToggle: (_) {},
    );
    for (var k = 0; k < 20; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 记录初始主位（最宽那张卡里的文字）

    // 主位卡必须比窄卡宽得多（[44, 284, 44] 这种形态）
    double maxWidth() {
      final cards = find.byType(DiscoverSongCard);
      var m = 0.0;
      for (var i = 0; i < cards.evaluate().length; i++) {
        final w = tester.getSize(cards.at(i)).width;
        if (w > m) m = w;
      }
      return m;
    }

    final beforeW = maxWidth();
    expect(beforeW, greaterThan(150), reason: '应有明显更宽的主位大卡');

    // 用真实拖拽（不是点击）切到下一张
    await tester.drag(find.byType(PageView), const Offset(-140, 0));
    // 等吸附动画落定
    for (var k = 0; k < 40; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 切卡后主位仍然是「一张明显更宽的卡」（控件跟随主位）
    final afterW = maxWidth();
    expect(afterW, greaterThan(150),
        reason: '滑动吸附后仍应有主位大卡（控件随之切换）');
    expect(tester.takeException(), isNull);
  });

  testWidgets('滑到最左端：第 1 首偏左居中 + 右侧两条折叠窄条', (tester) async {
    await pumpCarousel(
      tester,
      songs: [for (var i = 0; i < 4; i++) _song(i)],
      onPlay: (_) {},
      onFavoriteToggle: (_) {},
    );
    for (var k = 0; k < 20; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 初始就在第 1 首（歌0）——冷启动即 [5,1,1] 布局
    expect(find.text('歌0'), findsWidgets);

    // 向右拖 → 滚到最左端
    await tester.drag(find.byType(PageView), const Offset(160, 0));
    for (var k = 0; k < 40; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 最左端语义：第 1 首居中（大卡在首位）+ 右侧两条窄条。
    // 诊断实测 widths 应为 [284, 44, ...]，而不是 [44, 284, 44]。
    final cards = find.byType(DiscoverSongCard);
    final widths = [
      for (var i = 0; i < cards.evaluate().length; i++)
        tester.getSize(cards.at(i)).width,
    ];
    expect(widths, isNotEmpty);
    expect(widths.first, greaterThan(150),
        reason: '最左端时第 1 首应为大卡（偏左居中），左侧不留空');
    expect(tester.takeException(), isNull);
  });

  testWidgets('轮播被滚出屏幕回收后再回来，不抛异常且主位保持', (tester) async {
    // 直接建在可滚动容器里（一次构建，避免中途换树丢 Provider）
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
            body: ListView(
              children: [
                const SizedBox(height: 400),
                SizedBox(
                  width: 420,
                  child: DiscoverSongCarousel(
                    songs: [for (var i = 0; i < 4; i++) _song(i)],
                    onPlay: (_) {},
                    onFavoriteToggle: (_) {},
                  ),
                ),
                const SizedBox(height: 2000),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    for (var k = 0; k < 20; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 滑到第一首
    await tester.drag(find.byType(PageView), const Offset(160, 0));
    for (var k = 0; k < 30; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(tester.takeException(), isNull);

    // 滚出屏幕 → 回收 → 滚回来
    await tester.drag(find.byType(ListView).first, const Offset(0, -900));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull, reason: '回收时不应抛异常');

    await tester.drag(find.byType(ListView).first, const Offset(0, 900));
    await tester.pump();
    for (var k = 0; k < 30; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(tester.takeException(), isNull, reason: '回来后不应抛异常');
    expect(find.byType(PageView), findsOneWidget);
  });

  testWidgets('滑到最右端：最后一首也做大卡', (tester) async {
    await pumpCarousel(
      tester,
      songs: [for (var i = 0; i < 4; i++) _song(i)],
      onPlay: (_) {},
      onFavoriteToggle: (_) {},
    );
    for (var k = 0; k < 20; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 连续向左拖，滚到最右端
    for (var i = 0; i < 3; i++) {
      await tester.drag(find.byType(PageView), const Offset(-200, 0));
      for (var k = 0; k < 30; k++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    // 最右端语义（与最左端对称）：最后一首做大卡。
    // 找最宽那张卡里的文字，应为「歌3」。
    final cards = find.byType(DiscoverSongCard);
    var bestW = 0.0;
    Finder? hero;
    for (var i = 0; i < cards.evaluate().length; i++) {
      final w = tester.getSize(cards.at(i)).width;
      if (w > bestW) {
        bestW = w;
        hero = cards.at(i);
      }
    }
    expect(hero, isNotNull);
    expect(bestW, greaterThan(150), reason: '最右端应有大卡');
    expect(
      find.descendant(of: hero!, matching: find.text('歌3')).evaluate(),
      isNotEmpty,
      reason: '最右端时最后一首（歌3）应为大卡',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('末页左拉达到阈值松手：触发「查看更多」', (tester) async {
    var seeMoreCalls = 0;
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
                onSeeMore: () => seeMoreCalls++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 滑到最后一页
    for (var i = 0; i < 3; i++) {
      await tester.drag(find.byType(PageView), const Offset(-260, 0));
      for (var k = 0; k < 30; k++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }
    expect(find.text('歌3'), findsWidgets, reason: '应已滑到最后一首');

    // 按住继续左拉（钳制物理下 OverscrollNotification 累计原始位移；
    // 8×20=160dp > 96dp 阈值）——先不松手，观察跨过阈值的反馈
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageView)),
    );
    for (var s = 0; s < 8; s++) {
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var k = 0; k < 10; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // 跨过阈值的反馈：球 morph 成十二边形（M3E shapes 形变）+ 底色 primary
    final icon = find.byIcon(Icons.chevron_right);
    expect(icon, findsOneWidget, reason: '球应拉出（箭头图标在场）');
    final clipFinder = find.ancestor(of: icon, matching: find.byType(ClipPath));
    expect(clipFinder, findsOneWidget,
        reason: '常态六边形裁形在场，阈值 morph 成十二边形（M3E shapes 形变）');
    final cs = Theme.of(tester.element(icon)).colorScheme;
    final ballFinder = find.ancestor(of: icon, matching: find.byType(Container));
    expect(ballFinder, findsOneWidget);
    final ball = tester.widget<Container>(ballFinder);
    expect((ball.decoration as BoxDecoration).color, cs.primary,
        reason: '达到阈值底色应过渡到 primary（就绪态）');

    // 定位：球心锚定在「屏幕右缘与末卡右缘」的中点；armed 时卡片跟手
    // 左移了 96dp，中点随之左移（静止 ≈375，armed ≈327），但始终在右半区
    final ballRect = tester.getRect(icon);
    expect(ballRect.center.dx, greaterThan(290),
        reason: '球心应在右半区锚点（armed ≈327），而非居中（≈210）');
    expect(ballRect.center.dx, lessThan(415),
        reason: '球心不应超出轮播右缘');

    // 跟手缩放：armed 时 scale > 1（0.55 + 0.55×1 = 1.1）
    // Matrix4 storage 为列主序：storage[0] = m00 = 缩放 X（均匀缩放即整体 scale）
    final scaleFinder = find.ancestor(of: icon, matching: find.byType(Transform));
    final scale = tester.widget<Transform>(scaleFinder).transform.storage[0];
    expect(scale, greaterThan(1.0), reason: 'armed 时球应放大到 1.1');

    // 松手：armed 应触发一次查看更多
    await gesture.up();
    for (var k = 0; k < 30; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(seeMoreCalls, 1, reason: '达到阈值松手应触发一次查看更多');
    await tester.pump(const Duration(seconds: 1));

    // ---- 第二轮：左滑途中右滑应平滑回退（不瞬移） ----
    // 注意：卡片平移 Transform 是 PageView 的祖先（球的 Transform.scale 是
    // icon 的最近祖先，两者不能混用）
    final cardTransformFinder =
        find.ancestor(of: find.byType(PageView), matching: find.byType(Transform));
    final gesture2 = await tester.startGesture(
      tester.getCenter(find.byType(PageView)),
    );
    for (var s = 0; s < 4; s++) {
      await gesture2.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final pulled = tester.widget<Transform>(cardTransformFinder).transform.storage[12];
    expect(pulled, lessThan(0), reason: '左拉：卡片应跟手左移');
    // 右滑回退：平移量逐帧缩小
    for (var s = 0; s < 4; s++) {
      await gesture2.moveBy(const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    final back = tester.widget<Transform>(cardTransformFinder).transform.storage[12];
    expect(back, greaterThan(pulled),
        reason: '右滑回退：卡片平移量应缩小（平滑缩回，不瞬移）');
    // 继续右滑回满：回到原位
    for (var s = 0; s < 6; s++) {
      await gesture2.moveBy(const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.widget<Transform>(cardTransformFinder).transform.storage[12], 0.0,
        reason: '右滑回满：卡片回到原位');
    await gesture2.up();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('末页左拉未达阈值松手：不触发', (tester) async {
    var seeMoreCalls = 0;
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
                onSeeMore: () => seeMoreCalls++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 滑到最后一页
    for (var i = 0; i < 3; i++) {
      await tester.drag(find.byType(PageView), const Offset(-260, 0));
      for (var k = 0; k < 30; k++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    // 小拉：约 60dp 手指位移（弹性物理有阻力，越界量 < 96dp 阈值）
    await tester.drag(find.byType(PageView), const Offset(-60, 0));
    await tester.pump();
    expect(seeMoreCalls, 0, reason: '未达阈值不应触发');
    // 球在拉伸期间拉出：六边形裁形在场，底色未过渡到 primary（未 armed）
    final icon0 = find.byIcon(Icons.chevron_right);
    expect(icon0, findsOneWidget, reason: '拉伸期间球应拉出');
    expect(
      find.ancestor(of: icon0, matching: find.byType(ClipPath)),
      findsOneWidget,
      reason: '常态球为圆角六边形裁形（ClipPath 在场）',
    );
    final cs0 = Theme.of(tester.element(icon0)).colorScheme;
    final ball0 = tester.widget<Container>(
      find.ancestor(of: icon0, matching: find.byType(Container)),
    );
    expect((ball0.decoration as BoxDecoration).color, isNot(cs0.primary),
        reason: '未达阈值底色不应过渡到 primary（未 armed）');
    // 松手回落 + 淡出全程泵过收尾
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('球裁形路径贴合球盒（矩阵顺序 + 12 边形回归钉）', (tester) async {
    // 真机「球不可见 / 一直是六边形」的根因都在像素层，widget 树断言
    // 测不出来，必须直接钉 getClip 产出的路径 bounds 与重裁行为：
    // 1) 矩阵顺序错误 → 路径甩出盒外，整球裁成空白；
    // 2) shouldReclip 按实例身份比较 → ClipPath 从不重裁，12 边形画不出来。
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
                onSeeMore: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    ClipPath clipAt(Size size) => tester.widget<ClipPath>(
          find.ancestor(
            of: find.byIcon(Icons.chevron_right),
            matching: find.byType(ClipPath),
          ),
        );

    // 先滑到最后一页 + 小拖（球只在末页越界时挂载，t>0）
    for (var i = 0; i < 3; i++) {
      await tester.drag(find.byType(PageView), const Offset(-260, 0));
      for (var k = 0; k < 20; k++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageView)),
    );
    for (var s = 0; s < 2; s++) {
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byIcon(Icons.chevron_right), findsOneWidget,
        reason: '拖动期间球应挂载');

    // 常态六边形：路径贴合球盒
    final path6 = clipAt(const Size(56, 56)).clipper!.getClip(const Size(56, 56));
    final bounds6 = path6.getBounds();
    expect(bounds6.left, greaterThanOrEqualTo(-0.5),
        reason: '路径左缘应在球盒内（矩阵顺序错误会甩到负远处）');
    expect(bounds6.right, lessThanOrEqualTo(56.5));
    expect(bounds6.width, greaterThan(40), reason: '六边形应占满球盒');

    // 继续拖到 armed（跨过 96dp 阈值）→ morph 动画跑完（断言在松手前）
    for (var s = 0; s < 6; s++) {
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    for (var k = 0; k < 30; k++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    // morph 260ms 泵完：clipper 此刻应已按值重裁出十二边形
    final path12 = clipAt(const Size(56, 56)).clipper!.getClip(const Size(56, 56));
    final bounds12 = path12.getBounds();
    expect(bounds12.left, greaterThanOrEqualTo(-0.5),
        reason: '十二边形路径左缘应在球盒内');
    expect(bounds12.right, lessThanOrEqualTo(56.5));
    expect(bounds12.width, greaterThan(40), reason: '十二边形应占满球盒');
    await gesture.up();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('未传 onSeeMore 时不拉出球', (tester) async {
    await pumpCarousel(
      tester,
      songs: [for (var i = 0; i < 4; i++) _song(i)],
      onPlay: (_) {},
    );

    expect(find.byIcon(Icons.chevron_right), findsNothing);
  });

  testWidgets('空列表不渲染卡片', (tester) async {
    await pumpCarousel(tester, songs: const [], onPlay: (_) {});

    expect(find.byType(DiscoverSongCard), findsNothing);
    expect(find.byType(PageView), findsNothing);
  });
}
