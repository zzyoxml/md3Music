import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/modules/player/lyrics_view.dart';
import 'package:kupod_musicdisk/modules/player/md3_lyric_blur.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_aux_animation.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:kupod_musicdisk/widgets/md3_lyric_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// M3E 歌词翻译副行的进出场动画（与 AM 共用「副行动画」设置）。
void main() {
  final prefs = LyricPreferences.instance;
  const lines = <LyricLine>[
    LyricLine(startTime: 0, duration: 2000, text: '第一句', translation: '译一'),
    LyricLine(startTime: 2000, duration: 2000, text: '第二句', translation: '译二'),
    LyricLine(startTime: 4000, duration: 2000, text: '第三句', translation: '译三'),
  ];
  late ValueNotifier<Duration> position;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await Md3LyricPreferences.instance.reset();
    await prefs.reset();
    position = ValueNotifier<Duration>(Duration.zero);
  });
  tearDown(() => prefs.reset());

  Future<void> pumpView(WidgetTester tester, {bool reduced = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Scaffold(
            body: SizedBox(
              width: 320,
              height: 520,
              child: LyricsView(
                lyrics: '[00:00.00]第一句\n[00:02.00]第二句\n[00:04.00]第三句',
                parsedLyrics: lines,
                position: Duration.zero,
                positionListenable: position,
                onSeek: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 切到第二句并停在进出场中途。
  Future<void> switchHalfway(WidgetTester tester, {int ms = 100}) async {
    position.value = const Duration(milliseconds: 2100);
    await tester.pump();
    await tester.pump(Duration(milliseconds: ms));
  }

  T above<T extends Widget>(WidgetTester tester, String text) =>
      tester.widget<T>(
        find.ancestor(of: find.text(text), matching: find.byType(T)).first,
      );
  bool rotated(WidgetTester tester, String text) =>
      above<Transform>(tester, text).transform.entry(1, 1) < 0.999;

  testWidgets('翻转：进场与离场都带转角，结束后就位', (tester) async {
    await pumpView(tester);
    expect(rotated(tester, '译一'), isFalse);
    await switchHalfway(tester);
    expect(rotated(tester, '译一'), isTrue);
    expect(rotated(tester, '译二'), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('译一'), findsNothing);
    expect(rotated(tester, '译二'), isFalse);
    expect(above<Opacity>(tester, '译二').opacity, 1);
  });

  testWidgets('淡入：只改变透明度，不翻转', (tester) async {
    await prefs.setAuxAnim(LyricAuxAnim.reveal);
    await pumpView(tester);
    await switchHalfway(tester);
    for (final text in ['译一', '译二']) {
      expect(rotated(tester, text), isFalse);
      expect(above<Opacity>(tester, text).opacity, inExclusiveRange(0, 1));
    }
    await tester.pumpAndSettle();
    expect(find.text('译一'), findsNothing);
    expect(above<Opacity>(tester, '译二').opacity, 1);
  });

  testWidgets('系统减少动态效果时直接切换', (tester) async {
    await pumpView(tester, reduced: true);
    position.value = const Duration(milliseconds: 2100);
    await tester.pump();
    expect(find.text('译一'), findsNothing);
    expect(above<Opacity>(tester, '译二').opacity, 1);
  });

  testWidgets('关闭错峰时，副行显隐不会让下方歌词跳位', (tester) async {
    await prefs.setLineStagger(false);
    await pumpView(tester);
    double yOf(String text) => tester.getTopLeft(find.text(text)).dy;
    // 第一次切行是直接定位，从第二次开始才有滚动动画
    position.value = const Duration(milliseconds: 2100);
    await tester.pumpAndSettle();
    double last = yOf('第三句');
    position.value = const Duration(milliseconds: 4100);
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final double now = yOf('第三句');
      expect((now - last).abs(), lessThan(8), reason: '第 $i 帧');
      last = now;
    }
  });

  testWidgets('开启高斯模糊时，动画走完才使用缓存图', (tester) async {
    await prefs.setUseGaussianBlur(true);
    await pumpView(tester);
    // 模糊过渡（220ms）已结束，离场动画（400ms）还没
    await switchHalfway(tester, ms: 300);
    final state = tester.state<Md3LyricBlurState>(
      find.ancestor(of: find.text('译一'), matching: find.byType(Md3LyricBlur)),
    );
    expect(state.cachedForTest, isFalse);
    await tester.pumpAndSettle();
    expect(state.cachedForTest, isTrue);
  });
}
