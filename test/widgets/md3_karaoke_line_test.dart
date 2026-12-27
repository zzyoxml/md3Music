import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/modules/player/lyrics_view.dart';
import 'package:kupod_musicdisk/modules/player/md3_karaoke_line.dart';
import 'package:kupod_musicdisk/modules/player/md3_lyric_blur.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:kupod_musicdisk/widgets/md3_lyric_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// M3E 逐字高亮，以及依赖它的赋色方式、辉光、字符缩放、省电模式与高斯模糊。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final shared = LyricPreferences.instance;
  final md3 = Md3LyricPreferences.instance;
  const accent = Color(0xFF2E7D32);

  List<LyricWord> wordsOf(String text, int start, int step) => <LyricWord>[
    for (int i = 0; i < text.length; i++)
      LyricWord(startTime: start + i * step, duration: step, text: text[i]),
  ];

  // 第一行四字各 1s；第二行同样；第三行无逐字信息
  final parsed = <LyricLine>[
    LyricLine(
      startTime: 0,
      duration: 4000,
      text: 'abcd',
      words: wordsOf('abcd', 0, 1000),
    ),
    LyricLine(
      startTime: 5000,
      duration: 4000,
      text: 'efgh',
      words: wordsOf('efgh', 5000, 1000),
    ),
    const LyricLine(startTime: 10000, duration: 2000, text: 'ijkl'),
  ];
  const lyrics = '[00:00.00]abcd\n[00:05.00]efgh\n[00:10.00]ijkl';

  late ValueNotifier<Duration> position;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await shared.reset();
    await md3.reset();
    position = ValueNotifier<Duration>(Duration.zero);
  });
  tearDown(() async {
    await shared.reset();
    await md3.reset();
  });

  final boundary = GlobalKey();

  Future<void> pumpView(
    WidgetTester tester, {
    int ms = 0,
    bool playing = false,
    Color? accentColor,
    Brightness brightness = Brightness.dark,
    bool disableAnimations = false,
  }) async {
    position.value = Duration(milliseconds: ms);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(brightness: brightness),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: disableAnimations),
            child: Scaffold(
              body: RepaintBoundary(
                key: boundary,
                child: LyricsView(
                  lyrics: lyrics,
                  parsedLyrics: parsed,
                  position: Duration.zero,
                  positionListenable: position,
                  onSeek: (_) {},
                  isPlaying: playing,
                  accentColor: accentColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 16));
  }

  Finder karaoke() => find.byType(Md3KaraokeLine);
  Md3KaraokeLineState stateOf(WidgetTester tester) =>
      tester.state<Md3KaraokeLineState>(karaoke());

  /// 截取整个歌词区的像素。
  Future<(ByteData, int)> pixels(WidgetTester tester) async {
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    return (await tester.runAsync(() async {
      final ui.Image image = await render.toImage();
      final ByteData data = (await image.toByteData())!;
      final int width = image.width;
      image.dispose();
      return (data, width);
    }))!;
  }

  /// 第 [i] 个字中心的颜色（测试字体为ASCII 为实心方块，中心必在字形内；中文是空心框，故用字母）。
  Future<Color> charColor(WidgetTester tester, String text, int i) async {
    final (data, width) = await pixels(tester);
    final Rect rect = tester.getRect(find.text(text));
    final Offset at = Offset(
      rect.left + rect.width * (i + 0.5) / text.length,
      rect.center.dy,
    );
    final int o = (at.dy.floor() * width + at.dx.floor()) * 4;
    return Color.fromARGB(
      data.getUint8(o + 3),
      data.getUint8(o),
      data.getUint8(o + 1),
      data.getUint8(o + 2),
    );
  }

  Matcher near(Color color) => predicate<Color>(
    (c) =>
        (c.r - color.r).abs() < 0.03 &&
        (c.g - color.g).abs() < 0.03 &&
        (c.b - color.b).abs() < 0.03 &&
        (c.a - color.a).abs() < 0.03,
    '接近 $color',
  );

  ColorScheme scheme(WidgetTester tester) =>
      Theme.of(tester.element(find.byType(LyricsView))).colorScheme;

  group('逐字映射', () {
    test('跳过换行与空格，英文整词一个单元', () {
      final chars = mapKaraokeChars('I love\nyou', const <LyricWord>[
        LyricWord(startTime: 0, duration: 1, text: 'I '),
        LyricWord(startTime: 1, duration: 1, text: 'love '),
        LyricWord(startTime: 2, duration: 1, text: 'you'),
      ])!;
      expect(chars.map((c) => c.wordIndex), [0, 1, 1, 1, 1, 2, 2, 2]);
      expect(chars.last.end, 'I love\nyou'.length);
    });

    test('文本对不上或含 emoji 时放弃，由整行高亮兜底', () {
      const word = LyricWord(startTime: 0, duration: 1, text: '你好');
      expect(mapKaraokeChars('你坏', const [word]), isNull);
      expect(mapKaraokeChars('你好吗', const [word]), isNull);
      expect(
        mapKaraokeChars('好🎵', const [
          LyricWord(startTime: 0, duration: 1, text: '好🎵'),
        ]),
        isNull,
      );
    });
  });

  test('光前沿：字间停顿时停住，首尾完整进出，且只进不退', () {
    const spans = [
      (x0: 0.0, x1: 20.0, t0: 0.0, t1: 100.0),
      (x0: 20.0, x1: 40.0, t0: 500.0, t1: 600.0),
    ];
    expect(karaokeFront(spans, -1, 10), -5);
    expect(karaokeFront(spans, 100, 10), karaokeFront(spans, 499, 10));
    expect(karaokeFront(spans, 600, 10), 45);
    double last = double.negativeInfinity;
    for (double t = -50; t < 700; t += 7) {
      final double x = karaokeFront(spans, t, 10);
      expect(x, greaterThanOrEqualTo(last));
      last = x;
    }
  });

  test('时钟：更新间隔内平滑推进、忽略小幅回退、跳转直接对齐、缓冲时封顶', () {
    final clock = KaraokeClock(1000)..advance(0.1, 1000, playing: true);
    expect(clock.ms, closeTo(1100, 0.01));
    clock.advance(0.016, 1050, playing: true);
    expect(clock.ms, greaterThan(1100));
    // 权威位置按 200ms 粒度跳动且带偏差：每帧步幅始终接近帧长，不停顿不倒退
    final steady = KaraokeClock(0);
    int authority = 0;
    for (int i = 1; i <= 120; i++) {
      if (i % 12 == 0) authority = i * 16 - (i % 24 == 0 ? 60 : 0);
      final double before = steady.ms;
      steady.advance(0.016, authority, playing: true);
      expect(steady.ms - before, inInclusiveRange(12, 20));
    }
    clock.advance(0.016, 9000, playing: true);
    expect(clock.ms, 9000);
    for (int i = 0; i < 100; i++) {
      clock.advance(0.1, 9000, playing: true);
    }
    expect(clock.ms, closeTo(9400, 101));
    clock.advance(1, 9000, playing: false);
    expect(clock.ms, closeTo(9400, 101));
  });

  testWidgets('唱过的字用高亮色，未唱的字与其他行同色；无逐字信息时整行高亮', (tester) async {
    await pumpView(tester, ms: 2500);
    expect(await charColor(tester, 'abcd', 0), near(scheme(tester).primary));
    expect(
      await charColor(tester, 'abcd', 3),
      near(scheme(tester).onSurfaceVariant),
    );

    position.value = const Duration(milliseconds: 4500);
    await tester.pump();
    expect(await charColor(tester, 'abcd', 3), near(scheme(tester).primary));

    position.value = const Duration(milliseconds: 10500);
    await tester.pumpAndSettle();
    expect(karaoke(), findsNothing);
    expect(await charColor(tester, 'ijkl', 3), near(scheme(tester).primary));
  });

  testWidgets('逐字高亮不改变排版：与整行高亮的文字盒完全一致', (tester) async {
    await pumpView(tester, ms: 2500);
    final Rect withKaraoke = tester.getRect(find.text('abcd'));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: Scaffold(
          body: LyricsView(
            lyrics: lyrics,
            position: const Duration(milliseconds: 2500),
            onSeek: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(karaoke(), findsNothing);
    expect(tester.getRect(find.text('abcd')), withKaraoke);
  });

  testWidgets('驱动源：暂停不产帧，省电走共享 60fps，关闭省电走满帧，唱完停止', (tester) async {
    await pumpView(tester, ms: 500);
    expect(stateOf(tester).drivenForTest, isFalse);

    await pumpView(tester, ms: 500, playing: true);
    expect(stateOf(tester).drivenForTest, isTrue);
    expect(stateOf(tester).ecoDrivenForTest, isFalse);

    await shared.setEcoMode(true);
    await tester.pump();
    expect(stateOf(tester).ecoDrivenForTest, isTrue);

    position.value = const Duration(milliseconds: 4800);
    await tester.pump();
    expect(stateOf(tester).drivenForTest, isFalse);

    // 同一行往回跳：恢复推进
    position.value = const Duration(milliseconds: 1000);
    await tester.pump();
    expect(stateOf(tester).drivenForTest, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('歌词取色：默认跟主题，流光背景用黑白，开动态颜色取封面色', (tester) async {
    KaraokeColors colors() => tester.widget<Md3KaraokeLine>(karaoke()).colors;
    for (final (brightness, mono) in [
      (Brightness.dark, Colors.white),
      (Brightness.light, Colors.black),
    ]) {
      Future<void> show() => pumpView(
        tester,
        ms: 2500,
        accentColor: accent,
        brightness: brightness,
      );
      for (final flowing in [false, true]) {
        await shared.setUseFlowingBackground(flowing);
        await shared.setUseDynamicLyricColor(false);
        await show();
        final Color sung = flowing ? mono : scheme(tester).primary;
        expect(colors().sung, near(sung));
        expect(
          colors().unsung,
          near(
            flowing
                ? mono.withValues(alpha: shared.unplayedOpacity)
                : scheme(tester).onSurfaceVariant,
          ),
        );
        expect(await charColor(tester, 'abcd', 0), near(sung));

        await shared.setUseDynamicLyricColor(true);
        await show();
        expect(colors().sung, near(scheme(tester).primary));
      }
    }
  });

  testWidgets('动态赋色：整行赋色整行同色系；渐变赋色唱过后为主题主色', (tester) async {
    await shared.setUseDynamicLyricColor(true);
    await shared.setUseFlowingBackground(true);
    await pumpView(tester, ms: 2500, accentColor: accent);
    KaraokeColors colors() => tester.widget<Md3KaraokeLine>(karaoke()).colors;
    expect(colors().accent, isNull);
    expect(colors().unsung.withValues(alpha: 1), colors().sung);

    await shared.setFillStyle(LyricFillStyle.wordGradient);
    await tester.pump();
    expect(colors().accent, isNotNull);
    expect(
      await charColor(tester, 'abcd', 0),
      near(scheme(tester).primary),
    );

    await shared.setFillStyle(LyricFillStyle.backgroundBloom);
    await tester.pump();
    // 没有可取样的背景层：退回封面色
    expect(colors().accent, isNotNull);

    await pumpView(
      tester,
      ms: 2500,
      accentColor: accent,
      brightness: Brightness.light,
    );
    await tester.pump(const Duration(milliseconds: 300));
    final Color sung = await charColor(tester, 'abcd', 0);
    expect(sung.computeLuminance(), lessThan(0.12));
  });

  testWidgets('渐变赋色：行唱完后行末字也过渡到已播色', (tester) async {
    await shared.setUseDynamicLyricColor(true);
    await shared.setUseFlowingBackground(true);
    await shared.setFillStyle(LyricFillStyle.wordGradient);
    await pumpView(tester, ms: 4600, accentColor: accent);
    expect(
      await charColor(tester, 'abcd', 3),
      near(scheme(tester).primary),
    );
  });

  testWidgets('背景增透：取当前行背后的背景色，而不是封面色', (tester) async {
    await shared.setUseDynamicLyricColor(true);
    await shared.setUseFlowingBackground(true);
    await shared.setFillStyle(LyricFillStyle.backgroundBloom);
    final GlobalKey background = GlobalKey();
    position.value = const Duration(milliseconds: 1500);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                key: background,
                child: const ColoredBox(color: Color(0xFF1030C0)),
              ),
              LyricsView(
                lyrics: lyrics,
                parsedLyrics: parsed,
                position: Duration.zero,
                positionListenable: position,
                onSeek: (_) {},
                isPlaying: true,
                accentColor: const Color(0xFFC02010),
                backgroundSamplerKey: background,
              ),
            ],
          ),
        ),
      ),
    );
    Color accentNow() =>
        tester.widget<Md3KaraokeLine>(karaoke()).colors.accent!;
    expect(accentNow().r, greaterThan(accentNow().b));
    await tester.pump(const Duration(milliseconds: 550));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    expect(accentNow().b, greaterThan(accentNow().r));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('辉光：字外出现光晕；字符缩放可单独关闭；减弱动态效果时不发光', (tester) async {
    Future<int> litOutside() async {
      final (data, width) = await pixels(tester);
      final Rect rect = tester.getRect(find.text('abcd'));
      // 字形上缘外侧一条
      final double em = md3.fontSize;
      final double top = rect.center.dy - em * 0.72;
      int lit = 0;
      for (double x = rect.left; x < rect.right; x++) {
        final int o = (top.floor() * width + x.floor()) * 4;
        if (data.getUint8(o + 3) > 4) lit++;
      }
      return lit;
    }

    await shared.setGlowFixedThresholdMs(800);
    await pumpView(tester, ms: 1500);
    expect(await litOutside(), 0);

    await shared.setUseGlowEffect(true);
    await tester.pump();
    expect(await litOutside(), greaterThan(5));

    final (scaled, _) = await pixels(tester);
    await shared.setUseGlowCharScale(false);
    await tester.pump();
    expect(await litOutside(), greaterThan(5));
    final (plain, _) = await pixels(tester);
    expect(
      listEquals(scaled.buffer.asUint8List(), plain.buffer.asUint8List()),
      isFalse,
    );

    await pumpView(tester, ms: 1500, disableAnimations: true);
    expect(await litOutside(), 0);
  });

  testWidgets('辉光：上浮与缩放逐帧连续，不贴齐像素跳动；未唱时字形位置不变', (tester) async {
    await shared.setGlowFixedThresholdMs(800);
    await shared.setUseGlowEffect(true);

    /// 第一个字的上下边缘（按覆盖率取亚像素位置）。
    Future<(double, double)> edges() async {
      final (data, width) = await pixels(tester);
      final Rect rect = tester.getRect(find.text('abcd'));
      final int x = (rect.left + rect.width / 8).floor();
      double alphaAt(int y) => data.getUint8((y * width + x) * 4 + 3) / 255;
      final int mid = rect.center.dy.floor();
      final double inside = alphaAt(mid);
      double up = 0;
      double down = 0;
      for (int k = 0; k < 40; k++) {
        up += alphaAt(mid - k) / inside;
        down += alphaAt(mid + k) / inside;
      }
      return (mid - up, mid + down);
    }

    await shared.setGlowIntensity(0);
    await pumpView(tester);
    final (idleTop, idleBottom) = await edges();
    await shared.setUseGlowEffect(false);
    await tester.pump();
    final (plainTop, plainBottom) = await edges();
    expect(idleTop, closeTo(plainTop, 0.6));
    expect(idleBottom, closeTo(plainBottom, 0.6));

    await shared.setUseGlowEffect(true);
    await tester.pump();
    final List<double> tops = [];
    for (int ms = 100; ms <= 900; ms += 16) {
      position.value = Duration(milliseconds: ms);
      await tester.pump(const Duration(milliseconds: 16));
      tops.add((await edges()).$1);
    }
    expect(tops.first - tops.reduce((a, b) => a < b ? a : b), greaterThan(0.5));
    for (int i = 2; i < tops.length; i++) {
      final double jerk = tops[i] - 2 * tops[i - 1] + tops[i - 2];
      expect(jerk.abs(), lessThan(0.35), reason: 'frame $i: $tops');
    }
  });

  testWidgets('辉光：切行加粗与改字重后，长音字与同行其它字一样粗', (tester) async {
    await shared.setGlowFixedThresholdMs(800);
    await shared.setUseGlowEffect(true);
    await pumpView(tester, ms: 500);
    RenderKaraokeLine line() => tester.renderObject<RenderKaraokeLine>(
      find.byType(KaraokePaint),
    );
    expect(md3.otherFontWeight, isNot(md3.fontWeight));

    // 切行后「efgh」从其他行的细体逐渐加粗，每一帧都要跟上
    position.value = const Duration(milliseconds: 5100);
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: karaoke(), matching: find.byType(RichText)),
      );
      expect(
        line().spriteWeightForTest,
        anyOf(isNull, paragraph.text.style!.fontWeight),
      );
    }
    expect(line().spriteWeightForTest, md3.fontWeight);

    await md3.setFontWeight(900);
    await tester.pumpAndSettle();
    expect(line().spriteWeightForTest, const FontWeight(900));
  });

  testWidgets('高斯模糊：越远越模糊，稳定后用缓存；翻看歌词时变清晰，之后恢复', (tester) async {
    // 视口压矮，让列表可滚动
    tester.view.physicalSize = const Size(2400, 750);
    addTearDown(tester.view.reset);
    await pumpView(tester, ms: 500);
    expect(find.byType(Md3LyricBlur), findsNothing);
    final Rect before = tester.getRect(find.text('ijkl'));

    await shared.setUseGaussianBlur(true);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('ijkl')), before);

    Finder blurOf(String text) =>
        find.ancestor(of: find.text(text), matching: find.byType(Md3LyricBlur));
    double sigma(String text) =>
        tester.widget<Md3LyricBlur>(blurOf(text)).sigma;
    bool cached(String text) =>
        tester.state<Md3LyricBlurState>(blurOf(text)).cachedForTest;

    expect(sigma('abcd'), 0);
    expect(sigma('efgh'), greaterThan(0));
    expect(sigma('ijkl'), greaterThan(sigma('efgh')));
    expect(cached('ijkl'), isTrue);
    expect(cached('abcd'), isFalse);

    // 切行：新的当前行变清晰并实时绘制
    position.value = const Duration(milliseconds: 6500);
    await tester.pumpAndSettle();
    expect(sigma('efgh'), 0);
    expect(cached('abcd'), isTrue);
    expect(await charColor(tester, 'efgh', 0), near(scheme(tester).primary));

    await tester.drag(find.byType(LyricsView), const Offset(0, 60));
    await tester.pumpAndSettle();
    expect(sigma('ijkl'), 0);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(sigma('ijkl'), greaterThan(0));
  });

  testWidgets('模糊的行点击后仍能跳转', (tester) async {
    await shared.setUseGaussianBlur(true);
    Duration? seeked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LyricsView(
            lyrics: lyrics,
            parsedLyrics: parsed,
            position: Duration.zero,
            onSeek: (d) => seeked = d,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('efgh'));
    expect(seeked, const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('字体柔边：开启后当前行也做轻微柔化', (tester) async {
    await shared.setSoftEdgeAntiAlias(true);
    await pumpView(tester, ms: 500);
    final blur = tester.widget<Md3LyricBlur>(
      find.ancestor(
        of: find.text('abcd'),
        matching: find.byType(Md3LyricBlur),
      ),
    );
    expect(blur.sigma, inInclusiveRange(0.35, 1.0));
    expect(blur.live, isTrue);
  });

  group('按行距渐隐', () {
    double opacityOf(WidgetTester tester, String text) => tester
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: find.text(text),
            matching: find.byType(AnimatedOpacity),
          ).first,
        )
        .opacity;

    testWidgets('离当前行越远越淡，切行后重新计算', (tester) async {
      await shared.setLineDistanceOpacityStep(0.7);
      await pumpView(tester);
      expect(opacityOf(tester, 'abcd'), 1);
      expect(opacityOf(tester, 'efgh'), closeTo(0.7, 1e-6));
      expect(opacityOf(tester, 'ijkl'), closeTo(0.49, 1e-6));

      position.value = const Duration(milliseconds: 5500);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(opacityOf(tester, 'efgh'), 1);
      expect(opacityOf(tester, 'abcd'), closeTo(0.7, 1e-6));
    });

    testWidgets('画面上远处的行确实变暗，关闭后恢复', (tester) async {
      await shared.setUseLineDistanceOpacity(false);
      await pumpView(tester);
      final Color plain = await charColor(tester, 'ijkl', 0);

      await shared.setLineDistanceOpacityStep(0.5);
      await shared.setUseLineDistanceOpacity(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      final Color faded = await charColor(tester, 'ijkl', 0);
      expect(faded.computeLuminance(), lessThan(plain.computeLuminance()));
    });

    testWidgets('用户滚动查看歌词时不渐隐', (tester) async {
      // 视口压矮，让列表可滚动
      tester.view.physicalSize = const Size(2400, 750);
      addTearDown(tester.view.reset);
      await pumpView(tester);
      expect(opacityOf(tester, 'ijkl'), lessThan(1));
      await tester.drag(find.byType(LyricsView), const Offset(0, 60));
      await tester.pump();
      expect(opacityOf(tester, 'ijkl'), 1);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 600));
      expect(opacityOf(tester, 'ijkl'), lessThan(1));
    });
  });
}
