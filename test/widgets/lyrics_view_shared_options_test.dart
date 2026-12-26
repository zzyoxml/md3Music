import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/modules/player/lyrics_view.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/utils/lyric_line_color.dart';
import 'package:kupod_musicdisk/widgets/flowing_background_palette.dart';
import 'package:kupod_musicdisk/widgets/md3_lyric_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// M3E 歌词接入的四个选项：歌词位置、男女对唱、上方行已播颜色、动态颜色。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final shared = LyricPreferences.instance;
  final md3 = Md3LyricPreferences.instance;
  const accent = Color(0xFF2E7D32);

  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
  tearDown(() async {
    await shared.reset();
    await md3.reset();
  });

  Future<void> pumpView(
    WidgetTester tester, {
    String lyrics = '[00:00.00]第一句\n[00:05.00]第二句\n[00:10.00]第三句',
    List<LyricLine>? parsed,
    Duration position = Duration.zero,
    Color? accentColor,
    Brightness brightness = Brightness.light,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: Scaffold(
          body: LyricsView(
            lyrics: lyrics,
            parsedLyrics: parsed,
            position: position,
            onSeek: (_) {},
            accentColor: accentColor,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 文本中心相对屏幕中线：-1 左、0 中、1 右。
  int side(WidgetTester tester, String text) {
    final double dx = tester.getCenter(find.text(text)).dx - 400;
    return dx.abs() < 1 ? 0 : dx.sign.toInt();
  }

  Color colorOf(WidgetTester tester, String text) =>
      DefaultTextStyle.of(tester.element(find.text(text))).style.color!;

  ColorScheme scheme(WidgetTester tester) =>
      Theme.of(tester.element(find.byType(LyricsView))).colorScheme;

  testWidgets('歌词位置：默认居中，与 AM 分开保存，切换即时生效', (tester) async {
    await pumpView(tester);
    expect(side(tester, '第一句'), 0);

    // AM 的位置不影响 M3E
    await shared.setLyricPosition(LyricPosition.right);
    await tester.pumpAndSettle();
    expect(side(tester, '第一句'), 0);

    await md3.setPosition(LyricPosition.left);
    await tester.pumpAndSettle();
    expect(side(tester, '第一句'), -1);
    expect(side(tester, '第二句'), -1);

    await md3.setPosition(LyricPosition.right);
    await tester.pumpAndSettle();
    expect(side(tester, '第一句'), 1);
    final stored = await SharedPreferences.getInstance();
    expect(stored.getString('md3_lyric_position'), 'right');
  });

  testWidgets('对唱：移除标记并分左右中，关闭后还原', (tester) async {
    const lyrics =
        '[00:00.00]男：你好\n[00:05.00]女：\n[00:06.00]我在\n[00:10.00]合：一起唱';
    await pumpView(
      tester,
      lyrics: lyrics,
      position: const Duration(seconds: 7),
    );
    expect(find.text('男：你好'), findsOneWidget);
    expect(find.text('女：'), findsOneWidget);
    expect(colorOf(tester, '我在'), scheme(tester).primary);

    await shared.setUseDuetLayout(true);
    await tester.pumpAndSettle();
    expect(find.text('女：'), findsNothing);
    expect(side(tester, '你好'), -1);
    expect(side(tester, '我在'), 1);
    expect(side(tester, '一起唱'), 0);
    // 标记行移除后索引前移，当前行仍是同一句
    expect(colorOf(tester, '我在'), scheme(tester).primary);

    await shared.setUseDuetLayout(false);
    await tester.pumpAndSettle();
    expect(find.text('男：你好'), findsOneWidget);
    expect(side(tester, '男：你好'), 0);
  });

  testWidgets('对唱：TTML 演唱者信息带进 M3E 歌词', (tester) async {
    await shared.setUseDuetLayout(true);
    await pumpView(
      tester,
      parsed: const <LyricLine>[
        LyricLine(startTime: 0, duration: 1, text: '第一句', agentId: 'v1'),
        LyricLine(startTime: 5000, duration: 1, text: '第二句', agentId: 'v2'),
        LyricLine(startTime: 10000, duration: 1, text: '第三句', agentId: 'v3'),
      ],
    );
    expect(side(tester, '第一句'), -1);
    expect(side(tester, '第二句'), 1);
    expect(side(tester, '第三句'), 0);
  });

  testWidgets('上方行使用已播颜色：只影响唱过的行', (tester) async {
    await pumpView(tester, position: const Duration(seconds: 6));
    final played = scheme(tester).primary;
    expect(colorOf(tester, '第一句'), isNot(played));

    await shared.setUseAboveLinesPlayedColor(true);
    await tester.pumpAndSettle();
    expect(colorOf(tester, '第一句'), played);
    expect(colorOf(tester, '第二句'), played);
    expect(colorOf(tester, '第三句'), isNot(played));
  });

  testWidgets('动态颜色：不要求流光背景，自定义歌词色优先', (tester) async {
    await shared.setUseDynamicLyricColor(true);
    await pumpView(tester, accentColor: accent);
    expect(colorOf(tester, '第一句'), activeLineColorOnLight(accent));

    await md3.setCustomTextColor(const Color(0xFF123456));
    await tester.pumpAndSettle();
    expect(colorOf(tester, '第一句'), const Color(0xFF123456));
    await md3.setCustomTextColor(null);

    // 封面色还没取到：先用黑白
    await pumpView(tester);
    expect(colorOf(tester, '第一句'), Colors.black);

    await pumpView(tester, accentColor: accent, brightness: Brightness.dark);
    expect(
      colorOf(tester, '第一句'),
      activeLineColorOnDark(accent),
    );
  });

  test('深色主题动态颜色：保留封面色相与饱和度，且对深底保持可读', () {
    for (var hue = 0; hue < 360; hue += 15) {
      for (final double lightness in [0.1, 0.3, 0.5, 0.8]) {
        final HSLColor cover = HSLColor.fromAHSL(
          1,
          hue.toDouble(),
          0.7,
          lightness,
        );
        final Color color = activeLineColorOnDark(cover.toColor());
        final HSLColor hsl = HSLColor.fromColor(color);
        expect(hsl.saturation, closeTo(0.7, 0.06), reason: '$cover');
        expect(color.computeLuminance(), greaterThanOrEqualTo(0.31));
      }
    }
    // 近灰封面：接近白色，不发灰
    expect(
      activeLineColorOnDark(const Color(0xFF404040)).computeLuminance(),
      greaterThan(0.7),
    );
  });

  test('浅色主题动态颜色对浅色流光调色板保持 4.5:1', () {
    double contrast(Color a, Color b) {
      final la = a.computeLuminance() + 0.05;
      final lb = b.computeLuminance() + 0.05;
      return la > lb ? la / lb : lb / la;
    }

    for (var hue = 0; hue < 360; hue += 15) {
      for (final lightness in <double>[0.1, 0.5, 0.9]) {
        final c = HSLColor.fromAHSL(1, hue.toDouble(), 1, lightness).toColor();
        final text = activeLineColorOnLight(c);
        final palette = buildLightFlowingPalette(
          FlowingPalette(
            pigments: List<Color>.filled(5, c),
            baseColor: c,
            motionColors: List<Color>.filled(
              4 * fluidMotionColourCount,
              c,
            ),
          ),
        );
        for (final bg in [...palette.pigments, palette.baseColor]) {
          expect(contrast(text, bg), greaterThanOrEqualTo(4.5),
              reason: 'hue=$hue l=$lightness');
        }
      }
    }
  });
}
