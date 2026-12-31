import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:md3music/core/remote/tv_hint_bar.dart';
import 'package:md3music/core/remote/tv_key_repeat.dart';
import 'package:md3music/core/remote/tv_player_back_focus.dart';
import 'package:md3music/modules/player/tv_player_edge_gestures.dart';
import 'package:md3music/modules/player/tv_player_stage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TvHintBarScope.clear();
  });

  tearDown(() {
    TvHintBarScope.clear();
  });

  Future<void> pumpEdgeShell(
    WidgetTester tester, {
    required FocusNode left,
    required FocusNode right,
    required FocusNode bottom,
    bool zenMode = false,
    VoidCallback? onEnterZen,
    VoidCallback? onExitZen,
    VoidCallback? onEnterMv,
    VoidCallback? onOpenPlaylist,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: Dpad.wrap(theme: const DpadThemeData()),
        home: Scaffold(
          body: TvKeyRepeatLayer(
            child: TvPlayerEdgeGestures(
              zenMode: zenMode,
              onEnterZen: onEnterZen ?? () {},
              onExitZen: onExitZen ?? () {},
              onEnterMv: onEnterMv ?? () {},
              onOpenPlaylist: onOpenPlaylist ?? () {},
              child: TvPlayerChromeScope(
                child: Stack(
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TvPlayerPill(
                        icon: Icons.translate,
                        label: '左',
                        focusNode: left,
                        autofocus: true,
                        onSelect: () {},
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TvPlayerPill(
                        icon: Icons.more_horiz,
                        label: '右',
                        focusNode: right,
                        onSelect: () {},
                      ),
                    ),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: TvPlayerPill(
                        icon: Icons.queue_music,
                        label: '底',
                        focusNode: bottom,
                        onSelect: () {},
                      ),
                    ),
                    // 与生产播放页一致：外层 Stack 同时挂全局底部提示条。
                    const TvHintBar(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> pressKey(
    WidgetTester tester,
    LogicalKeyboardKey key,
  ) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump();
  }

  testWidgets('左缘：第一次按左出胶囊，2.5s 自动收起，第二次按左进入 Zen',
      (tester) async {
    final left = FocusNode();
    final right = FocusNode();
    final bottom = FocusNode();
    addTearDown(left.dispose);
    addTearDown(right.dispose);
    addTearDown(bottom.dispose);
    var zen = 0;
    await pumpEdgeShell(
      tester,
      left: left,
      right: right,
      bottom: bottom,
      onEnterZen: () => zen++,
    );
    expect(left.hasFocus, isTrue);

    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-left')),
        findsOneWidget);
    expect(find.text('再按左键进入 Zen'), findsOneWidget);
    expect(TvHintBarScope.current.value, isEmpty,
        reason: '边缘胶囊自绘单份，不写入全局底部提示条');
    expect(zen, 0, reason: '第一次只提示，不直接进入 Zen');

    await tester.pump(const Duration(milliseconds: 2400));
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-left')),
        findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-left')),
        findsNothing, reason: '2.5s 自动收起');
    expect(TvHintBarScope.current.value, isEmpty);

    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(zen, 0);
    expect(left.hasFocus, isTrue, reason: '自动收起后焦点仍在左缘');
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-left')),
        findsOneWidget, reason: '收起后再次按左会重新提示');
    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(zen, 1, reason: '第二次按左进入 Zen');
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-left')),
        findsNothing);
  });

  testWidgets('右缘：第二次按右键进入 MV；焦点移走会 disarm', (tester) async {
    final left = FocusNode();
    final right = FocusNode();
    final bottom = FocusNode();
    addTearDown(left.dispose);
    addTearDown(right.dispose);
    addTearDown(bottom.dispose);
    var mv = 0;
    await pumpEdgeShell(
      tester,
      left: left,
      right: right,
      bottom: bottom,
      onEnterMv: () => mv++,
    );
    right.requestFocus();
    await tester.pump();
    expect(right.hasFocus, isTrue);

    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-right')),
        findsOneWidget);
    // 同时挂载 TvHintBar 时也只出现一份，右侧显示，不叠底部播放键。
    expect(find.text('再按右键进入 MV'), findsOneWidget);
    expect(TvHintBarScope.current.value, isEmpty);

    left.requestFocus();
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-right')),
        findsNothing, reason: '移动焦点即收起胶囊');

    right.requestFocus();
    await tester.pump();
    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(mv, 1, reason: '右缘二次确认后进入 MV');
  });

  testWidgets('下缘：按一次↓直接进入播放列表并短暂显示胶囊', (tester) async {
    final left = FocusNode();
    final right = FocusNode();
    final bottom = FocusNode();
    addTearDown(left.dispose);
    addTearDown(right.dispose);
    addTearDown(bottom.dispose);
    var playlist = 0;
    await pumpEdgeShell(
      tester,
      left: left,
      right: right,
      bottom: bottom,
      onOpenPlaylist: () => playlist++,
    );
    bottom.requestFocus();
    await tester.pump();

    await pressKey(tester, LogicalKeyboardKey.arrowDown);
    expect(playlist, 1, reason: '下缘无二次确认，直接打开播放列表');
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-bottom')),
        findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-bottom')),
        findsNothing);
  });

  testWidgets('Zen 模式：按 ← 退出 Zen，其余方向键不移动焦点', (tester) async {
    final left = FocusNode();
    final right = FocusNode();
    final bottom = FocusNode();
    addTearDown(left.dispose);
    addTearDown(right.dispose);
    addTearDown(bottom.dispose);
    var exited = 0;
    await pumpEdgeShell(
      tester,
      left: left,
      right: right,
      bottom: bottom,
      zenMode: true,
      onExitZen: () => exited++,
    );
    expect(left.hasFocus, isTrue);

    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(left.hasFocus, isTrue, reason: 'Zen 内方向键不移动隐藏焦点');

    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(exited, 1);
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-left')),
        findsNothing);
  });

  testWidgets('长按重复事件不会触发二次确认', (tester) async {
    final left = FocusNode();
    final right = FocusNode();
    final bottom = FocusNode();
    addTearDown(left.dispose);
    addTearDown(right.dispose);
    addTearDown(bottom.dispose);
    var zen = 0;
    await pumpEdgeShell(
      tester,
      left: left,
      right: right,
      bottom: bottom,
      onEnterZen: () => zen++,
    );

    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-left')),
        findsOneWidget);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    await tester.pump();
    expect(zen, 0, reason: 'KeyRepeatEvent 不触发第二次确认');
    expect(find.byKey(const ValueKey('tv-player-edge-capsule-left')),
        findsOneWidget, reason: '胶囊仍在，等待一次新的按键');
  });

  testWidgets('底部控制行按↓直接打开播放列表，不会被下方歌词抢走焦点',
      (tester) async {
    final bottom = FocusNode();
    final lyric = FocusNode();
    addTearDown(bottom.dispose);
    addTearDown(lyric.dispose);
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        builder: Dpad.wrap(theme: const DpadThemeData()),
        home: Scaffold(
          body: TvKeyRepeatLayer(
            child: TvPlayerEdgeGestures(
              zenMode: false,
              onEnterZen: () {},
              onExitZen: () {},
              onEnterMv: () {},
              onOpenPlaylist: () => opened++,
              child: TvPlayerChromeScope(
                child: Stack(
                  children: [
                    Align(
                      alignment: Alignment.topCenter,
                      child: TvPlayerBottomRowScope(
                        child: TvPlayerPill(
                          icon: Icons.queue_music,
                          label: '底行',
                          focusNode: bottom,
                          autofocus: true,
                          onSelect: () {},
                        ),
                      ),
                    ),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: TvPlayerPill(
                        icon: Icons.lyrics,
                        label: '歌词',
                        focusNode: lyric,
                        onSelect: () {},
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(bottom.hasFocus, isTrue);

    await pressKey(tester, LogicalKeyboardKey.arrowDown);
    expect(opened, 1, reason: '底部控制行按下键直接进入播放列表');
    expect(bottom.hasFocus, isTrue, reason: '焦点不得被下方歌词行抢走');
    expect(lyric.hasFocus, isFalse);
  });
}