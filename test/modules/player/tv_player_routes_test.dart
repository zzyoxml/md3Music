import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/player/tv_player_routes.dart';

void main() {
  test('TV 推入路由时长契约：MV 整页右推、播放列表固定背景入场', () {
    final song = Song(
      id: 's1',
      title: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      duration: const Duration(minutes: 4),
    );
    final mv = buildTvMvPushRoute(song: song);
    final playlist = buildTvPlaylistPushRoute();
    expect(mv.transitionDuration, const Duration(milliseconds: 400));
    expect(mv.reverseTransitionDuration, const Duration(milliseconds: 300));
    expect(playlist.transitionDuration, const Duration(milliseconds: 400));
    expect(
      playlist.reverseTransitionDuration,
      const Duration(milliseconds: 300),
    );
    expect(playlist.opaque, isTrue, reason: '播放列表页自身铺满固定背景层');
  });

  testWidgets('从右推入：入场前 SlideTransition dx>0，退场回到右侧', (tester) async {
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        home: const Scaffold(body: Text('首页')),
      ),
    );
    final route = tvPlayerPushRoute<void>(
      direction: TvPlayerPushDirection.fromRight,
      builder: (_) => const Scaffold(body: Text('目标页')),
    );
    navKey.currentState!.push(route);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final mid = tester
        .widgetList<SlideTransition>(find.byType(SlideTransition))
        .map((e) => e.position.value)
        .where((v) => v.dx > 0.05)
        .toList();
    expect(mid, isNotEmpty, reason: '从右侧位移推入（dx>0）');
    expect(mid.every((v) => v.dy.abs() < 0.001), isTrue);

    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('目标页'), findsOneWidget);

    navKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final popping = tester
        .widgetList<SlideTransition>(find.byType(SlideTransition))
        .map((e) => e.position.value)
        .where((v) => v.dx > 0.05)
        .toList();
    expect(popping, isNotEmpty, reason: '退场向右位移');
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('目标页'), findsNothing);
  });

  testWidgets('从下推入：入场前 SlideTransition dy>0，退场回到底部', (tester) async {
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        home: const Scaffold(body: Text('首页')),
      ),
    );
    final route = tvPlayerPushRoute<void>(
      direction: TvPlayerPushDirection.fromBottom,
      builder: (_) => const Scaffold(body: Text('播放列表页')),
    );
    navKey.currentState!.push(route);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final mid = tester
        .widgetList<SlideTransition>(find.byType(SlideTransition))
        .map((e) => e.position.value)
        .where((v) => v.dy > 0.05)
        .toList();
    expect(mid, isNotEmpty, reason: '从底部位移推入（dy>0）');
    expect(mid.every((v) => v.dx.abs() < 0.001), isTrue);

    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('播放列表页'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 50));
  });
}