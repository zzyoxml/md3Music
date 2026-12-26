import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/modules/player/lyrics_view.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final prefs = LyricPreferences.instance;
  final lyrics = [
    for (int i = 0; i < 30; i++)
      '[00:${(i * 2).toString().padLeft(2, '0')}.00]line$i',
  ].join('\n');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await prefs.setLineStagger(true);
    await prefs.setStaggerFromCurrentLine(true);
  });

  late ValueNotifier<Duration> position;

  Future<void> pumpView(WidgetTester tester, {bool reduce = false}) async {
    tester.view.physicalSize = const Size(2400, 3600);
    addTearDown(tester.view.reset);
    position = ValueNotifier(const Duration(milliseconds: 18500));
    addTearDown(position.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(800, 1200),
            disableAnimations: reduce,
          ),
          child: Scaffold(
            body: LyricsView(
              lyrics: lyrics,
              position: position.value,
              positionListenable: position,
              onSeek: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 首次定位是直接跳转，之后的切行才有动画
    position.value = const Duration(milliseconds: 20500);
    await tester.pumpAndSettle();
  }

  double y(WidgetTester tester, int i) =>
      tester.getCenter(find.text('line$i')).dy;

  /// 切到下一行，逐帧记录各行位置。
  Future<Map<int, List<double>>> track(WidgetTester tester) async {
    position.value = const Duration(milliseconds: 22500);
    final out = {for (int i = 9; i <= 14; i++) i: <double>[]};
    for (int f = 0; f < 150; f++) {
      await tester.pump(const Duration(milliseconds: 16));
      out.forEach((i, list) => list.add(y(tester, i)));
    }
    return out;
  }

  testWidgets('MD3 错峰：各行自上而下依次起步，只向上移动，最终位置与整体移动一致', (tester) async {
    await pumpView(tester);
    final double before = y(tester, 14);
    final staggered = await track(tester);
    int startFrame(int i) =>
        staggered[i]!.indexWhere((v) => (v - staggered[i]!.first).abs() > 2);
    for (int i = 11; i <= 14; i++) {
      expect(startFrame(i), greaterThan(startFrame(i - 1)));
    }
    // 弹簧自身允许极小的回弹，不能有肉眼可见的反向移动
    staggered.forEach((i, list) {
      double lowest = list.first;
      for (final v in list) {
        expect(v - lowest, lessThan(1.5), reason: 'line$i');
        if (v < lowest) lowest = v;
      }
    });

    await prefs.setLineStagger(false);
    await tester.pumpWidget(const SizedBox());
    await pumpView(tester);
    expect(y(tester, 14), before);
    final together = await track(tester);
    for (int f = 0; f < 30; f++) {
      expect(
        together[14]![f] - together[11]![f],
        closeTo(together[14]!.last - together[11]!.last, 1),
      );
    }
    for (int i = 9; i <= 14; i++) {
      expect(staggered[i]!.last, closeTo(together[i]!.last, 0.1));
    }
  });

  testWidgets('MD3 错峰：从视口顶部开始时顶部先动', (tester) async {
    await prefs.setStaggerFromCurrentLine(false);
    await pumpView(tester);
    final moved = await track(tester);
    int startFrame(int i) =>
        moved[i]!.indexWhere((v) => (v - moved[i]!.first).abs() > 2);
    expect(startFrame(9), lessThan(startFrame(14)));
    expect(moved[14]!.last, lessThan(moved[14]!.first));
  });

  testWidgets('MD3 错峰：按住列表后各行跟手；减弱动态效果时整体移动', (tester) async {
    await pumpView(tester);
    position.value = const Duration(milliseconds: 22500);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    final gesture = await tester.startGesture(const Offset(400, 600));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    final gap = y(tester, 14) - y(tester, 9);
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump(const Duration(milliseconds: 16));
    expect(y(tester, 14) - y(tester, 9), closeTo(gap, 0.1));
    await gesture.up();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());

    await pumpView(tester, reduce: true);
    final moved = await track(tester);
    for (int f = 0; f < 30; f++) {
      expect(
        moved[14]![f] - moved[11]![f],
        closeTo(moved[14]!.last - moved[11]!.last, 1),
      );
    }
  });
}
