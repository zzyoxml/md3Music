// 跨层 Widget：PlayerProvider + TvPlaylistPage（封面流播放列表页）。
// 验证初始居中当前播放曲、TV 左右键翻页更新元信息、菜单键进入操作面板、返回键回封面流。
import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/remote/tv_key_repeat.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/player/tv_playlist_page.dart';
import 'package:md3music/providers/player_provider.dart';

List<Song> _makeSongs(int n) => List.generate(
      n,
      (i) => Song(
        id: 's$i',
        title: 'song $i',
        artist: 'artist $i',
        album: 'album $i',
        duration: Duration(seconds: 60 + i),
      ),
    );

Future<void> _pumpFrames(WidgetTester tester, {int frames = 30}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Widget _testPlaylistBackdrop(BuildContext context) => const ColoredBox(
      key: ValueKey('tv-playlist-test-backdrop'),
      color: Colors.black,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('封面流播放列表：初始居中当前曲，左右翻页更新计数，菜单进操作面板',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final player = PlayerProvider();
    addTearDown(() async {
      player.dispose();
      await tester.pump(const Duration(seconds: 5));
    });
    await player.playPlaylist(_makeSongs(3), 1);

    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerProvider>.value(
        value: player,
        child: MaterialApp(
          builder: Dpad.wrap(theme: const DpadThemeData()),
          home: const TvKeyRepeatLayer(
            child: TvPlaylistPage(
              backgroundBuilder: _testPlaylistBackdrop,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await _pumpFrames(tester, frames: 5);

    expect(find.text('播放列表'), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-playlist-test-backdrop')),
        findsOneWidget, reason: '背景层必须跟随播放页注入的 MD/AM 背景');
    expect(find.textContaining('2 / 3'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel,
        'tv/playlist-coverflow');

    // 上键必须能离开封面流焦点，进入顶栏按钮；左右键可在顶栏按钮间移动，
    // 下键再回到封面流。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await _pumpFrames(tester, frames: 10);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv/playlist-back',
        reason: '封面流按上键应落到顶栏返回钮');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await _pumpFrames(tester, frames: 10);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      anyOf(
        'tv/playlist-mode-shuffle',
        'tv/playlist-mode-loop',
        'tv/playlist-mode-heartbeat',
        'tv/playlist-manage',
      ),
      reason: '顶栏按钮之间应可用左右键移动',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await _pumpFrames(tester, frames: 10);
    expect(FocusManager.instance.primaryFocus?.debugLabel,
        'tv/playlist-coverflow');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await _pumpFrames(tester, frames: 30);
    expect(find.textContaining('1 / 3'), findsOneWidget,
        reason: '左键翻到上一首并更新居中元信息');

    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('歌曲操作 · song 0'), findsOneWidget,
        reason: '菜单键打开居中曲的操作面板');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('播放列表'), findsOneWidget,
        reason: '返回键从操作面板回到封面流');

    // 播放会调度历史仓库 5s 防抖落盘，测试结束前用假时钟走完。
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
  });

  testWidgets('空队列：显示播放队列为空与返回按钮', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final player = PlayerProvider();
    addTearDown(() async {
      player.dispose();
      await tester.pump(const Duration(seconds: 5));
    });

    await tester.pumpWidget(
      ChangeNotifierProvider<PlayerProvider>.value(
        value: player,
        child: MaterialApp(
          builder: Dpad.wrap(theme: const DpadThemeData()),
          home: const TvPlaylistPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('播放队列为空'), findsOneWidget);
    expect(find.text('返回'), findsOneWidget);
  });
}