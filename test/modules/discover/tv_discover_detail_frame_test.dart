// Widget：TV 发现页详情左栏外框（M3E 形状封面 + 左栏播放全部 / 随机播放）。
import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/discover/tv_discover_detail_frame.dart';

List<Song> _songs(int n) => List.generate(
      n,
      (i) => Song(
        id: 's$i',
        title: 'song $i',
        artist: 'artist $i',
        album: 'album $i',
        duration: Duration(seconds: 60 + i),
      ),
    );

Widget _host({
  required List<Song> songs,
  VoidCallback? onPlayAll,
  VoidCallback? onShuffle,
  Widget? child,
}) {
  return MaterialApp(
    builder: Dpad.wrap(theme: const DpadThemeData()),
    home: Scaffold(
      body: TvDiscoverDetailFrame(
        title: '每日推荐',
        kicker: '发现 · 每日推荐',
        metadata: '每日更新 · ${songs.length} 首',
        songs: songs,
        onPlayAll: onPlayAll,
        onShuffle: onShuffle,
        child: child ?? const SizedBox.shrink(),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('左栏含顶栏返回、形状封面、播放全部与随机播放', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(songs: _songs(5)));
    await tester.pump();

    expect(find.byKey(const ValueKey('tv-discover-detail-hero-rail')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('tv-discover-detail-rail-back')),
        findsOneWidget, reason: '顶栏返回钮放进左栏');
    expect(find.byKey(const ValueKey('tv-discover-detail-rail-artwork')),
        findsOneWidget, reason: '主封面使用 M3E 形状裁切');
    expect(find.byKey(const ValueKey('tv-discover-detail-rail-mini-0')),
        findsOneWidget);
    expect(find.text('播放全部'), findsOneWidget);
    expect(find.text('随机播放'), findsOneWidget);

    // 四个封面（主封面 + 3 小封面）都是 PhysicalShape 形状封面。
    final shapes = tester.widgetList<PhysicalShape>(find.byType(PhysicalShape));
    expect(shapes.length, greaterThanOrEqualTo(4));
    // 左栏不再出现渐变装饰。
    final boxes = tester.widgetList<DecoratedBox>(
      find.descendant(
        of: find.byKey(const ValueKey('tv-discover-detail-hero-rail')),
        matching: find.byType(DecoratedBox),
      ),
    );
    for (final box in boxes) {
      final decoration = box.decoration;
      expect(
        decoration is! BoxDecoration || decoration.gradient == null,
        isTrue,
        reason: '左栏不能用渐变色装饰 / 占位图',
      );
    }
    // 主封面占位为实色 + 音符图标（无封面数据，不应出现图片组件）。
    expect(find.byIcon(Icons.music_note_rounded), findsNWidgets(4));
  });

  testWidgets('左栏「播放全部 / 随机播放」可聚焦、可触发且首焦落播放全部',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var playAll = 0;
    var shuffle = 0;
    await tester.pumpWidget(
      _host(
        songs: _songs(5),
        onPlayAll: () => playAll++,
        onShuffle: () => shuffle++,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(FocusManager.instance.primaryFocus?.debugLabel,
        'tv-discover-detail-play-all');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(playAll, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel,
        'tv-discover-detail-shuffle');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(shuffle, 1);
  });
}