import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 打开播放页时歌词直接定位到当前行：定位是瞬移不是滚动，任何一行都不该动。
/// （曾把瞬移当成滚动速度补给上一行，它会先掉到当前行下方再弹回来。）
void main() {
  final List<LyricLine> lines = List.generate(
    40,
    (i) => LyricLine(
      startTime: i * 1000,
      duration: 1000,
      text: 'line $i',
      words: [LyricWord(startTime: i * 1000, duration: 1000, text: 'line $i')],
    ),
  );

  for (final bool fromCurrent in [true, false]) {
    for (final bool eco in [true, false]) {
      for (final bool playing in [true, false]) {
        for (final String late in ['歌词', '视口', '位置']) {
          testWidgets('$late后到：上方起步=$fromCurrent 省电=$eco 播放=$playing',
              (tester) async {
            SharedPreferences.setMockInitialValues({});
            LyricPreferences.instance.reset();
            await LyricPreferences.instance
                .setStaggerFromCurrentLine(fromCurrent);
            await LyricPreferences.instance.setEcoMode(eco);
            addTearDown(LyricPreferences.instance.reset);
            tester.view.physicalSize = const Size(400, 800);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);

            const int now = 10010;
            Widget app(bool ready) => MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 400,
                    height: late == '视口' && !ready ? 0 : 800,
                    child: AppleLyricsView(
                      lines: late == '歌词' && !ready ? const [] : lines,
                      currentTimeMs: late == '位置' && !ready ? -1 : now,
                      isPlaying: playing,
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpWidget(app(false));
            for (int k = 0; k < 5; k++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            await tester.pumpWidget(app(true));
            await tester.pump(const Duration(milliseconds: 16));

            final dynamic state = tester.state(find.byType(AppleLyricsView));
            final Map<int, List<double>> ys = {
              for (int i = 8; i <= 12; i++) i: <double>[],
            };
            for (int k = 0; k < 40; k++) {
              ys.forEach(
                (i, l) => l.add(state.lineScreenYForTest(i) as double),
              );
              await tester.pump(const Duration(milliseconds: 16));
            }
            ys.forEach((i, l) {
              final double settled = l.last;
              for (final double y in l) {
                expect(y, closeTo(settled, 1),
                    reason: '第 $i 行 ${l.map((e) => e.round()).join(' ')}');
              }
            });
            await tester.pumpWidget(const SizedBox());
          });
        }
      }
    }
  }
}
