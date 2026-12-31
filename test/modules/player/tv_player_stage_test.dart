import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/remote/tv_hint_bar.dart';
import 'package:md3music/modules/player/tv_player_stage.dart';

Widget _stage({
  required FocusNode stageFocus,
  required FocusNode playFocus,
  required VoidCallback onPlay,
}) {
  final cs = ThemeData.dark().colorScheme;
  return MaterialApp(
    builder: Dpad.wrap(theme: const DpadThemeData()),
    home: Scaffold(
      body: TvPlayerStage(
        colorScheme: cs,
        topBar: const SizedBox(height: 40),
        coverColumn: const SizedBox.shrink(),
        lyrics: Focus(
          focusNode: stageFocus,
          child: const SizedBox.expand(child: ColoredBox(color: Colors.black)),
        ),
        seekBar: const SizedBox(height: 40),
        leftControls: const SizedBox.shrink(),
        transport: TvPlayerPill(
          icon: Icons.play_arrow,
          label: '播放',
          focusNode: playFocus,
          autofocus: true,
          onSelect: onPlay,
        ),
        rightControls: const SizedBox.shrink(),
      ),
    ),
  );
}

void main() {
  testWidgets('焦点在 chrome 内恒显；离开静置 8 秒淡出，回 chrome 恢复',
      (tester) async {
    final stageFocus = FocusNode();
    final playFocus = FocusNode();
    addTearDown(stageFocus.dispose);
    addTearDown(playFocus.dispose);
    var plays = 0;
    await tester.pumpWidget(
      _stage(
        stageFocus: stageFocus,
        playFocus: playFocus,
        onPlay: () => plays++,
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
          .every((w) => w.opacity == 1),
      isTrue,
      reason: '首焦落在播放键（chrome 内），控制条与顶栏恒显',
    );

    await tester.tap(find.byType(TvPlayerPill));
    expect(plays, 1);

    TvHintBarScope.show('测试提示');
    stageFocus.requestFocus();
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
          .every((w) => w.opacity == 1),
      isTrue,
      reason: '刚离开 chrome 的 8 秒窗口内仍显示',
    );

    await tester.pump(const Duration(seconds: 7));
    expect(
      tester
          .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
          .every((w) => w.opacity == 1),
      isTrue,
    );

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
          .every((w) => w.opacity == 0),
      isTrue,
      reason: '离开 chrome 静置 8 秒后淡出',
    );
    expect(TvHintBarScope.current.value, isEmpty);

    // 焦点回到 chrome（播放键）立即恢复显示。
    playFocus.requestFocus();
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
          .every((w) => w.opacity == 1),
      isTrue,
    );
  });
}