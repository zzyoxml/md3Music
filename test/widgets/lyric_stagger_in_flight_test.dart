import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/modules/player/lyrics_view.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 连续快速切行时，还在路上的行不能因为新一轮错峰登记而突然停住。
void main() {
  final prefs = LyricPreferences.instance;
  const int gap = 700;
  for (final (bool am, bool fromCurrent) in const [
    (false, true),
    (false, false),
    (true, true),
    (true, false),
  ]) {
    testWidgets('途中的行不会突然停住（AM=$am，从当前行开始=$fromCurrent）', (tester) async {
      SharedPreferences.setMockInitialValues({});
      prefs.reset();
      await prefs.setLineStagger(true);
      await prefs.setStaggerFromCurrentLine(fromCurrent);
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String ts(int ms) =>
          '[${(ms ~/ 60000).toString().padLeft(2, '0')}:${((ms ~/ 1000) % 60).toString().padLeft(2, '0')}.${((ms % 1000) ~/ 10).toString().padLeft(2, '0')}]';
      int ms = 8 * gap + 10;
      final pos = ValueNotifier(Duration(milliseconds: ms));
      final Widget view = am
          ? AppleLyricsView(
              lines: [
                for (int i = 0; i < 40; i++)
                  LyricLine(
                    startTime: i * gap,
                    duration: gap,
                    text: 'line$i',
                    words: [
                      LyricWord(
                        startTime: i * gap,
                        duration: gap,
                        text: 'line$i',
                      ),
                    ],
                  ),
              ],
              currentTimeMs: ms,
              isPlaying: true,
              positionListenable: pos,
            )
          : LyricsView(
              lyrics: [
                for (int i = 0; i < 40; i++) '${ts(i * gap)}line$i',
              ].join('\n'),
              position: pos.value,
              positionListenable: pos,
              isPlaying: true,
              onSeek: (_) {},
            );
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: view)));
      final dynamic state = am
          ? tester.state(find.byType(AppleLyricsView))
          : null;
      double y(int i) => am
          ? state.lineScreenYForTest(i) as double
          : tester.getTopLeft(find.text('line$i')).dy;
      final track = {for (int i = 10; i <= 15; i++) i: <double>[]};
      int f = 0;
      while (ms < 10 * gap - 16) {
        ms += 16;
        if (++f % 12 == 0) pos.value = Duration(milliseconds: ms);
        await tester.pump(const Duration(milliseconds: 16));
      }
      final frames = 1600 ~/ 16;
      for (int k = 0; k < frames; k++) {
        ms += 16;
        if (++f % 12 == 0) pos.value = Duration(milliseconds: ms);
        await tester.pump(const Duration(milliseconds: 16));
        track.forEach((i, l) => l.add(y(i)));
      }
      track.forEach((i, l) {
        for (int k = 2; k < l.length; k++) {
          final double before = l[k - 1] - l[k - 2];
          final double now = l[k] - l[k - 1];
          if (before < -2) {
            expect(now, lessThan(before * 0.5), reason: 'line$i 第 $k 帧');
          }
        }
        expect(l.last, lessThan(l.first - 40), reason: 'line$i 应已上移');
      });
      await tester.pumpWidget(const SizedBox());
      pos.dispose();
    });
  }
}
