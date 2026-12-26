import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

const int _lineMs = 1200;

/// 从第 10 行开唱前 160ms 起逐帧记录第 8~11 行的屏幕位置（切行发生在途中）。
/// [drag] 时手指同时向上拖动，返回值已扣除滚动本身。
Future<Map<int, List<double>>> _track(
  WidgetTester tester, {
  required bool translation,
  bool drag = false,
}) async {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final lines = List.generate(
    40,
    (i) => LyricLine(
      startTime: i * _lineMs,
      duration: _lineMs,
      text: 'line $i',
      translation: translation ? 'tr $i' : null,
      words: [
        LyricWord(startTime: i * _lineMs, duration: _lineMs, text: 'line $i'),
      ],
    ),
  );
  int ms = 8 * _lineMs + 10;
  final pos = ValueNotifier(Duration(milliseconds: ms));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: AppleLyricsView(
          lines: lines,
          currentTimeMs: ms,
          isPlaying: true,
          positionListenable: pos,
        ),
      ),
    ),
  );
  final dynamic state = tester.state(find.byType(AppleLyricsView));
  int frames = 0;
  Future<void> frame() async {
    ms += 16;
    if (++frames % 12 == 0) pos.value = Duration(milliseconds: ms);
    await tester.pump(const Duration(milliseconds: 16));
  }

  while (ms < 10 * _lineMs - 160) {
    await frame();
  }
  final gesture = drag
      ? await tester.startGesture(const Offset(200, 600))
      : null;
  final out = {for (int i = 8; i <= 11; i++) i: <double>[]};
  for (int k = 0; k < 70; k++) {
    if (k < 40) await gesture?.moveBy(const Offset(0, -8));
    if (k == 40) await gesture?.up();
    await frame();
    final double scroll = drag ? state.scrollPosYForTest as double : 0;
    out.forEach(
      (i, ys) => ys.add((state.lineScreenYForTest(i) as double) - scroll),
    );
  }
  await tester.pumpWidget(const SizedBox());
  pos.dispose();
  return out;
}

double _downward(List<double> ys) {
  double sum = 0;
  for (int k = 1; k < ys.length; k++) {
    if (ys[k] > ys[k - 1]) sum += ys[k] - ys[k - 1];
  }
  return sum;
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    LyricPreferences.instance.reset();
    await LyricPreferences.instance.setFontSize(26);
  });

  for (final fromCurrent in [true, false]) {
    for (final translation in [false, true]) {
      testWidgets('切行时各行只向上移动（从当前行开始=$fromCurrent，翻译=$translation）', (
        tester,
      ) async {
        await LyricPreferences.instance.setStaggerFromCurrentLine(fromCurrent);
        for (final drag in [false, true]) {
          final ys = await _track(tester, translation: translation, drag: drag);
          ys.forEach(
            (i, list) => expect(
              _downward(list),
              lessThan(2),
              reason: 'line $i, drag=$drag',
            ),
          );
        }
      });
    }
  }

  testWidgets('关闭「歌词异步移动」后各行同步移动', (tester) async {
    double drift(Map<int, List<double>> ys) {
      double worst = 0;
      for (int k = 0; k < ys[9]!.length; k++) {
        final double gap = ys[11]![k] - ys[9]![k];
        final double first = ys[11]!.first - ys[9]!.first;
        if ((gap - first).abs() > worst) worst = (gap - first).abs();
      }
      return worst;
    }

    expect(drift(await _track(tester, translation: false)), greaterThan(3));
    await LyricPreferences.instance.setLineStagger(false);
    expect(drift(await _track(tester, translation: false)), lessThan(0.6));
  });
}
