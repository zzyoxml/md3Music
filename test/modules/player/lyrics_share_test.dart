import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/a11y/a11y_slider.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/player/lyrics_share/lyrics_share_card.dart';
import 'package:md3music/modules/player/lyrics_share/lyrics_share_lines.dart';
import 'package:md3music/modules/player/lyrics_share/lyrics_share_models.dart';
import 'package:md3music/modules/player/lyrics_share/lyrics_share_page.dart';
import 'package:md3music/modules/player/lyrics_share/lyrics_share_palette.dart';
import 'package:md3music/modules/player/lyrics_share/lyrics_share_live_export.dart';
import 'package:md3music/modules/player/lyrics_share/lyrics_share_sweep.dart';
import 'package:md3music/modules/player/lyrics_share/lyrics_share_text.dart';
import 'package:md3music/modules/share/share_card_visuals.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:palette_generator/palette_generator.dart';

/// 按逻辑文本查找歌词 Text（忽略主动折行插入的换行与断行处空白差异）。
Finder findTextIgnoringLineBreaks(String text) {
  String normalize(String value) => value.replaceAll(RegExp(r'\s+'), '');
  final expected = normalize(text);
  return find.byWidgetPredicate(
    (widget) =>
        widget is Text &&
        widget.data != null &&
        normalize(widget.data!) == expected,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('LyricsCardStyle', () {
    test('默认样式与 copyWith / JSON 编解码', () {
      const style = LyricsCardStyle();
      expect(style.background, LyricsCardBackground.artwork);
      expect(style.backgroundBlur, LyricsCardBlur.mid);
      expect(style.depthFocus, 0.5);
      expect(style.shape, LyricsCardShape.story);
      expect(style.textScale, 1.0);
      expect(style.align, LyricsCardAlign.start);
      expect(style.opacity, 1.0);
      expect(style.fontWeight, 500);
      expect(style.lineGap, LyricsCardLineGap.normal);
      expect(style.showTranslation, isFalse);
      expect(style.fontPath, isNull);
      expect(style.hasCustomFont, isFalse);

      final changed = style.copyWith(
        background: LyricsCardBackground.light,
        backgroundBlur: LyricsCardBlur.heavy,
        depthFocus: 0.72,
        shape: LyricsCardShape.wide,
        textScale: 1.35,
        align: LyricsCardAlign.center,
        opacity: 0.65,
        fontWeight: 800,
        lineGap: LyricsCardLineGap.loose,
        showTranslation: true,
        fontPath: '/fonts/custom.ttf',
      );
      expect(LyricsCardStyle.decode(changed.encode()), changed);
      expect(changed.hasCustomFont, isTrue);
      expect(
        changed.copyWith(clearFontPath: true).hasCustomFont,
        isFalse,
      );
      expect(
        changed.copyWith(opacity: 5).opacity,
        LyricsCardStyle.maxOpacity,
      );
      expect(
        changed.copyWith(fontWeight: 950).fontWeight,
        LyricsCardStyle.maxFontWeight,
      );
      expect(
        changed.copyWith(textScale: 3).textScale,
        LyricsCardStyle.maxTextScale,
      );
      expect(
        changed.copyWith(depthFocus: 5).depthFocus,
        1.0,
      );
      expect(
        changed.copyWith(depthFocus: -2).depthFocus,
        0.0,
      );
      expect(changed.copyWith(shape: LyricsCardShape.square).shape,
          LyricsCardShape.square);
      expect(changed.copyWith(shape: LyricsCardShape.square).background,
          LyricsCardBackground.light);
    });

    test('None 值、损坏 JSON 与未知枚举回退默认样式', () {
      expect(LyricsCardStyle.decode(null), const LyricsCardStyle());
      expect(LyricsCardStyle.decode(''), const LyricsCardStyle());
      expect(LyricsCardStyle.decode('{bad'), const LyricsCardStyle());
      expect(LyricsCardStyle.decode('[]'), const LyricsCardStyle());
      expect(
        LyricsCardStyle.decode(
          '{"background":"unknown","shape":"wide","textSize":"large","align":"bad"}',
        ),
        const LyricsCardStyle(
          shape: LyricsCardShape.wide,
          textScale: 1.22,
        ),
      );
      expect(
        LyricsCardStyle.decode('{"textSize":"small"}').textScale,
        0.82,
      );
      expect(
        LyricsCardStyle.decode('{"textSize":"auto"}').textScale,
        1.0,
      );
      final legacy = LyricsCardStyle.decode('{"shape":"square"}');
      expect(legacy.backgroundBlur, LyricsCardBlur.mid);
      expect(legacy.depthFocus, 0.5);
      expect(legacy.lineGap, LyricsCardLineGap.normal);
      expect(legacy.showTranslation, isFalse);
      expect(
        LyricsCardStyle.decode(
          '{"backgroundBlur":"heavy","depthFocus":0.3,"lineGap":"tight","showTranslation":true}',
        ),
        const LyricsCardStyle(
          backgroundBlur: LyricsCardBlur.heavy,
          depthFocus: 0.3,
          lineGap: LyricsCardLineGap.tight,
          showTranslation: true,
        ),
      );
    });

    test('save / load 使用固定 prefs key 持久化', () async {
      SharedPreferences.setMockInitialValues({});
      await const LyricsCardStyle(
        background: LyricsCardBackground.color,
        shape: LyricsCardShape.square,
        textScale: 0.88,
        align: LyricsCardAlign.center,
      ).save();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(LyricsCardStyle.prefsKey), isNotNull);
      expect(
        await LyricsCardStyle.load(),
        const LyricsCardStyle(
          background: LyricsCardBackground.color,
          shape: LyricsCardShape.square,
          textScale: 0.88,
          align: LyricsCardAlign.center,
        ),
      );

      await prefs.setString(LyricsCardStyle.prefsKey, 'not-json');
      expect(await LyricsCardStyle.load(), const LyricsCardStyle());
    });

    test('三种卡片形状尺寸与导出像素倍率', () {
      expect(
        (LyricsCardShape.story.width, LyricsCardShape.story.height),
        (360, 640),
      );
      expect(LyricsCardShape.story.pixelRatio, 3);
      expect(
        (LyricsCardShape.square.width, LyricsCardShape.square.height),
        (360, 360),
      );
      expect(LyricsCardShape.square.pixelRatio, 3);
      expect(
        (LyricsCardShape.wide.width, LyricsCardShape.wide.height),
        (480, 270),
      );
      expect(LyricsCardShape.wide.pixelRatio, 4);
    });
  });

  group('lyrics_share_lines', () {
    test('过滤空行并 trim，保留主行文本与译文', () {
      final lines = prepareLyricsShareLines(const [
        LyricLine(
          startTime: 1000,
          duration: 500,
          text: '  第一行  ',
          translation: ' 翻译 ',
          roma: 'roma',
        ),
        LyricLine(startTime: 2000, duration: 500, text: '   ', translation: ' '),
        LyricLine(startTime: 3000, duration: 0, text: '第二行', translation: ''),
      ]);
      expect(lines.map((l) => l.text), ['第一行', '第二行']);
      expect(lines.map((l) => l.translation), ['翻译', null]);
      expect(lines.first.startTimeMs, 1000);
      expect(lines.first.durationMs, 500);
      expect(lines.last.durationMs, 0);
    });

    test('保留逐字时间戳（words）供实况动效使用', () {
      const words = [
        LyricWord(startTime: 1000, duration: 200, text: '第'),
        LyricWord(startTime: 1200, duration: 300, text: '一'),
      ];
      final lines = prepareLyricsShareLines(const [
        LyricLine(
          startTime: 1000,
          duration: 500,
          text: ' 第一 ',
          words: words,
        ),
      ]);
      expect(lines.single.text, '第一');
      expect(lines.single.words, words);
    });

    test('实况时间窗：首选中行起点到末选中行结束，超 10s 尾部截断', () {
      const lines = <LyricsShareLine>[
        LyricsShareLine(text: 'a', startTimeMs: 1000, durationMs: 1500),
        LyricsShareLine(text: 'b', startTimeMs: 3000, durationMs: 2000),
        LyricsShareLine(text: 'c', startTimeMs: 6000, durationMs: 4000),
        LyricsShareLine(text: 'd', startTimeMs: 12000, durationMs: 5000),
        LyricsShareLine(text: 'e', startTimeMs: 20000, durationMs: 0),
      ];

      final single = lyricsShareLiveWindow(lines, {1})!;
      expect(single.startMs, 3000);
      expect(single.durationMs, 2000);
      expect(single.truncated, isFalse);

      final contiguous = lyricsShareLiveWindow(lines, {0, 1})!;
      expect(contiguous.startMs, 1000);
      expect(contiguous.durationMs, 4000);
      expect(contiguous.endMs, 5000);

      // 不连续选择：中间行也包含在窗口内
      final skipped = lyricsShareLiveWindow(lines, {0, 3})!;
      expect(skipped.startMs, 1000);
      expect(skipped.durationMs, lyricsShareLiveMaxDurationMs);
      expect(skipped.truncated, isTrue);

      final clamped = lyricsShareLiveWindow(lines, {2, 3})!;
      expect(clamped.startMs, 6000);
      expect(clamped.durationMs, lyricsShareLiveMaxDurationMs);
      expect(clamped.truncated, isTrue);

      // 末行 duration=0：按 3000ms 兜底
      final tail = lyricsShareLiveWindow(lines, {4})!;
      expect(tail.startMs, 20000);
      expect(tail.durationMs, 3000);

      // duration=0 且存在下一候选行：延续到下一行开始
      const carryLines = <LyricsShareLine>[
        LyricsShareLine(text: 'x', startTimeMs: 1000, durationMs: 0),
        LyricsShareLine(text: 'y', startTimeMs: 2500, durationMs: 1000),
      ];
      final carried = lyricsShareLiveWindow(carryLines, {0})!;
      expect(carried.startMs, 1000);
      expect(carried.durationMs, 1500);

      expect(lyricsShareLiveWindow(lines, const <int>{}), isNull);
      expect(lyricsShareLiveWindow(lines, {-1, 99}), isNull);
    });

    test('当前行定位：明确 duration 的空隙返回 -1，duration=0 持续到下一行', () {
      const lines = <LyricsShareLine>[
        LyricsShareLine(text: 'a', startTimeMs: 0, durationMs: 1000),
        LyricsShareLine(text: 'b', startTimeMs: 2000, durationMs: 1000),
        LyricsShareLine(text: 'c', startTimeMs: 5000, durationMs: 0),
        LyricsShareLine(text: 'd', startTimeMs: 8000, durationMs: 1000),
        LyricsShareLine(text: 'e', startTimeMs: 10000, durationMs: 0),
      ];
      expect(lyricsShareCurrentIndex(lines, -1), -1);
      expect(lyricsShareCurrentIndex(lines, 0), 0);
      expect(lyricsShareCurrentIndex(lines, 1000), 0);
      expect(lyricsShareCurrentIndex(lines, 1500), -1);
      expect(lyricsShareCurrentIndex(lines, 2000), 1);
      expect(lyricsShareCurrentIndex(lines, 3000), 1);
      expect(lyricsShareCurrentIndex(lines, 3500), -1);
      expect(lyricsShareCurrentIndex(lines, 5000), 2);
      expect(lyricsShareCurrentIndex(lines, 7999), 2);
      expect(lyricsShareCurrentIndex(lines, 8500), 3);
      expect(lyricsShareCurrentIndex(lines, 9500), -1);
      expect(lyricsShareCurrentIndex(lines, 10000), 4);
      expect(lyricsShareCurrentIndex(lines, 99999), 4);
      expect(lyricsShareCurrentIndex(const [], 1000), -1);
    });

    test('长按选择映射：startTime + 文本优先，重复时间戳按序消耗', () {
      const candidates = <LyricsShareLine>[
        LyricsShareLine(text: '同时间A', startTimeMs: 1000, durationMs: 100),
        LyricsShareLine(text: '同时间B', startTimeMs: 1000, durationMs: 100),
        LyricsShareLine(text: '第三行', startTimeMs: 2000, durationMs: 100),
      ];
      final indices = lyricsShareIndicesForSelection(candidates, const [
        LyricLine(startTime: 2000, duration: 999, text: '第三行'),
        LyricLine(startTime: 1000, duration: 0, text: '同时间B'),
        LyricLine(startTime: 1000, duration: 0, text: ' '),
        LyricLine(startTime: 9000, duration: 0, text: '不存在'),
      ]);
      expect(indices, [1, 2]);

      final fallback = lyricsShareIndicesForSelection(candidates, const [
        LyricLine(startTime: 1000, duration: 0, text: '文本被改写'),
        LyricLine(startTime: 1000, duration: 0, text: '另一个改写'),
      ]);
      expect(fallback, [0, 1]);
    });
  });

  group('lyrics_share_sweep', () {
    test('按 words 拆出每个字符的起止时间，多字 word 内均分', () {
      const line = LyricsShareLine(
        text: '你好ab',
        startTimeMs: 1000,
        durationMs: 1000,
        words: [
          LyricWord(startTime: 1000, duration: 200, text: '你'),
          LyricWord(startTime: 1200, duration: 200, text: '好'),
          LyricWord(startTime: 1400, duration: 400, text: 'ab'),
        ],
      );
      final timings = lyricsShareCharTimings(line);
      expect(timings.length, 4);
      expect([timings[0].startMs, timings[0].endMs], [1000, 1200]);
      expect([timings[1].startMs, timings[1].endMs], [1200, 1400]);
      expect([timings[2].startMs, timings[2].endMs], [1400, 1600]);
      expect([timings[3].startMs, timings[3].endMs], [1600, 1800]);
    });

    test('无 words 或对齐失败时按行时间均摊，duration=0 兜底 3000ms', () {
      const noWords = LyricsShareLine(
        text: '一二',
        startTimeMs: 500,
        durationMs: 1000,
      );
      final t = lyricsShareCharTimings(noWords);
      expect([t[0].startMs, t[0].endMs], [500, 1000]);
      expect([t[1].startMs, t[1].endMs], [1000, 1500]);

      const zero = LyricsShareLine(text: '一', startTimeMs: 0, durationMs: 0);
      expect(lyricsShareCharTimings(zero).single.endMs, 3000);

      const mismatch = LyricsShareLine(
        text: '甲乙',
        startTimeMs: 0,
        durationMs: 2000,
        words: [LyricWord(startTime: 0, duration: 1000, text: '丙')],
      );
      final m = lyricsShareCharTimings(mismatch);
      expect([m[0].startMs, m[0].endMs], [0, 1000]);
      expect([m[1].startMs, m[1].endMs], [1000, 2000]);
    });
  });

  group('lyrics_share_live_export', () {
    test('XMP 包含 Motion Photo 1.0 字段与 Container 目录', () {
      final xmp = buildLivePhotoXmp(videoLength: 12345, stillTimeUs: 3200000);
      expect(xmp, contains('GCamera:MotionPhoto="1"'));
      expect(xmp, contains('GCamera:MotionPhotoVersion="1"'));
      expect(
        xmp,
        contains('GCamera:MotionPhotoPresentationTimestampUs="3200000"'),
      );
      expect(xmp, contains('Item:Semantic="Primary"'));
      expect(xmp, contains('Item:Semantic="MotionPhoto"'));
      expect(xmp, contains('Item:Length="12345"'));
    });

    test('组装 Motion Photo：APP0 之后插 APP1 XMP，尾部追加 mp4', () {
      final jpeg = Uint8List.fromList(<int>[
        0xFF, 0xD8, // SOI
        0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00, // APP0（长度 4 = 2 字节长度 + 2 字节内容）
        0xFF, 0xD9, // EOI
      ]);
      final mp4 = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);
      final out = buildMotionPhotoBytes(
        jpeg: jpeg,
        mp4: mp4,
        stillTimeUs: 3000000,
      );

      expect(out.sublist(0, 8), jpeg.sublist(0, 8));
      expect(out[8], 0xFF);
      expect(out[9], 0xE1);
      final segLen = (out[10] << 8) | out[11];
      expect(segLen, greaterThan(2));
      final segEnd = 8 + 2 + segLen;
      expect(out.sublist(segEnd, segEnd + 2), <int>[0xFF, 0xD9]);
      expect(out.sublist(segEnd + 2), mp4);
      expect(out.length, jpeg.length + segLen + 2 + mp4.length);

      final text = latin1.decode(out.sublist(0, segEnd));
      expect(text, contains('http://ns.adobe.com/xap/1.0/'));
      expect(text, contains('GCamera:MotionPhoto="1"'));
      expect(text, contains('Item:Length="5"'));

      expect(
        () => buildMotionPhotoBytes(
          jpeg: Uint8List.fromList([0, 1]),
          mp4: mp4,
          stillTimeUs: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => buildMotionPhotoBytes(
          jpeg: jpeg,
          mp4: Uint8List(0),
          stillTimeUs: 0,
        ),
        throwsArgumentError,
      );
    });

    test('实况文件名以 _MP.jpg 结尾且不超 60 字符，静态卡片 RGBA 可转 JPEG 封面', () {
      final name = livePhotoFileName('晴天');
      expect(name, endsWith('_MP.jpg'));
      expect(name, contains('晴天'));
      final longName = livePhotoFileName('很长的歌名' * 20);
      expect(longName, endsWith('_MP.jpg'));
      expect(longName.length, lessThanOrEqualTo(60));

      final image = img.Image(width: 4, height: 4);
      final rgba = Uint8List.fromList(image.getBytes(order: img.ChannelOrder.rgba));
      final jpg = livePhotoCoverJpegFromRgba(rgba, width: 4, height: 4);
      expect(jpg.length, greaterThan(2));
      expect(jpg[0], 0xFF);
      expect(jpg[1], 0xD8);
      expect(
        () => livePhotoCoverJpegFromRgba(Uint8List(4), width: 4, height: 4),
        throwsArgumentError,
      );
    });
  });

  group('lyrics_share_text', () {
    double measure(String text) => text.runes.length * 10.0;

    test('禁则：句读/闭括号不落行首，开括号不落行尾', () {
      final lines = wrapLyrics('天地玄黄宇。宙洪荒日月星', 50, measure);
      expect(lines.first, '天地玄黄');
      expect(lines[1].startsWith('宇。'), isTrue);

      final bracketLines = wrapLyrics('甲乙丙丁「戊己庚辛」壬癸子丑寅卯', 50, measure);
      for (final line in bracketLines) {
        expect(line.startsWith('」'), isFalse, reason: '闭括号不能落行首: $line');
        expect(line.endsWith('「'), isFalse, reason: '开括号不能落行尾: $line');
      }
      expect(bracketLines.join(), '甲乙丙丁「戊己庚辛」壬癸子丑寅卯');
    });

    test('连续英文单词保持完整，超长单词按字符拆行', () {
      expect(
        wrapLyrics('hello world again', 60, measure),
        ['hello', 'world', 'again'],
      );
      final split = wrapLyrics('abcdefghijklmno', 50, measure);
      expect(split.length, 3);
      expect(split.every((line) => line.runes.length <= 5), isTrue);
      expect(split.join(), 'abcdefghijklmno');
    });

    test('防孤字：末行不超过 2 字时收窄排版宽度重排', () {
      final lines = wrapLyrics('一二三四五六七八九十一', 100, measure);
      expect(lines.length, 2);
      expect(lines.last.runes.length, greaterThanOrEqualTo(3));
      expect(lines.join(), '一二三四五六七八九十一');
    });

    test('硬换行分段与空文本', () {
      expect(
        wrapLyrics('第一行\n第二行', 100, measure),
        ['第一行', '第二行'],
      );
      expect(wrapLyrics('', 100, measure), isEmpty);
      expect(wrapLyrics('文字', 0, measure), isEmpty);
    });
  });

  group('lyrics_share_palette', () {
    test('深浅配色正文、副文字与强调色对比度达标', () {
      final seeds = [
        const Color(0xFFB3261E),
        const Color(0xFF1B6E3C),
        const Color(0xFF1F5FBF),
        const Color(0xFFFFFFFF),
        const Color(0xFF000000),
        const Color(0xFFF4C430),
        const Color(0xFF607D8B),
        const Color(0xFF6A3FB5),
      ];
      for (final seed in seeds) {
        for (final dark in [true, false]) {
          final palette = LyricsCardPalette.fallback(dark: dark, seed: seed);
          expect(palette.isDark, dark);
          expect(
            contrastRatio(palette.onBackground, palette.background),
            greaterThanOrEqualTo(6.99),
            reason: '正文对比度 $seed dark=$dark',
          );
          expect(
            contrastRatio(palette.onBackgroundVariant, palette.background),
            greaterThanOrEqualTo(4.49),
            reason: '副文字对比度 $seed dark=$dark',
          );
          expect(
            contrastRatio(palette.accent, palette.background),
            greaterThanOrEqualTo(4.49),
            reason: '强调色对比度 $seed dark=$dark',
          );
          expect(
            contrastRatio(palette.onBackground, palette.gradientStart),
            greaterThanOrEqualTo(4.49),
            reason: '渐变起点正文对比度 $seed dark=$dark',
          );
          expect(
            contrastRatio(palette.onBackground, palette.gradientEnd),
            greaterThanOrEqualTo(4.49),
            reason: '渐变终点正文对比度 $seed dark=$dark',
          );
        }
      }
    });

    test('封面聚类自动判明暗并选出强调色', () {
      final darkCover = PaletteGenerator.fromColors([
        PaletteColor(const Color(0xFF101826), 80),
        PaletteColor(const Color(0xFF3FA9F5), 20),
      ]);
      final darkPalette = LyricsCardPalette.fromCover(
        darkCover,
        darkFallback: false,
        fallbackSeed: const Color(0xFFFFFFFF),
      );
      expect(darkPalette.isDark, isTrue);
      expect(
        contrastRatio(darkPalette.accent, darkPalette.background),
        greaterThanOrEqualTo(4.49),
      );

      final lightCover = PaletteGenerator.fromColors([
        PaletteColor(const Color(0xFFF3EFE6), 82),
        PaletteColor(const Color(0xFFD9544D), 18),
      ]);
      final lightPalette = LyricsCardPalette.fromCover(
        lightCover,
        darkFallback: true,
        fallbackSeed: const Color(0xFF000000),
      );
      expect(lightPalette.isDark, isFalse);
      expect(
        contrastRatio(lightPalette.onBackground, lightPalette.background),
        greaterThanOrEqualTo(6.99),
      );
    });
  });

  group('LyricsShareCard', () {
    Future<void> pumpCard(
      WidgetTester tester,
      LyricsCardStyle style, {
      List<LyricsShareLine> lines = const [
        LyricsShareLine(text: '故事的小黄花', startTimeMs: 0, durationMs: 1000),
        LyricsShareLine(text: '从出生那年就飘着', startTimeMs: 1000, durationMs: 1000),
      ],
      String? fontFamily,
      LyricsCardPalette? palette,
      int? keyLineIndex,
      ValueChanged<int>? onLineTap,
      int? animationTimeMs,
      String? artUri,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SingleChildScrollView(
                child: LyricsShareCard(
                  title: '晴天',
                  artist: '周杰伦',
                  artUri: artUri,
                  lines: lines,
                  background: style.background,
                  backgroundBlur: style.backgroundBlur,
                  depthFocus: style.depthFocus,
                  shape: style.shape,
                  textScale: style.textScale,
                  align: style.align,
                  textOpacity: style.opacity,
                  textWeight: style.fontWeight,
                  lineGap: style.lineGap,
                  showTranslation: style.showTranslation,
                  fontFamily: fontFamily,
                  coverColor: const Color(0xFF3F6FD8),
                  palette: palette,
                  keyLineIndex: keyLineIndex,
                  onLineTap: onLineTap,
                  placeholder: '最多选择 5 行',
                  animationTimeMs: animationTimeMs,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('实况模式：未唱行暗态、当前行扫光、唱完恢复静态，无布局异常', (tester) async {
      const lines = <LyricsShareLine>[
        LyricsShareLine(
          text: '故事的小黄花',
          startTimeMs: 0,
          durationMs: 1000,
          words: [
            LyricWord(startTime: 0, duration: 200, text: '故'),
            LyricWord(startTime: 200, duration: 200, text: '事'),
            LyricWord(startTime: 400, duration: 600, text: '的小黄花'),
          ],
        ),
        LyricsShareLine(
          text: '从出生那年就飘着',
          startTimeMs: 1000,
          durationMs: 1000,
        ),
      ];

      await pumpCard(
        tester,
        const LyricsCardStyle(),
        lines: lines,
        animationTimeMs: 500,
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(ShaderMask), findsWidgets);

      await pumpCard(
        tester,
        const LyricsCardStyle(),
        lines: lines,
        animationTimeMs: 1500,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('故事的小黄花'), findsOneWidget);
      expect(find.byType(ShaderMask), findsWidgets);

      await pumpCard(
        tester,
        const LyricsCardStyle(),
        lines: lines,
        animationTimeMs: 2000,
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(ShaderMask), findsNothing);
    });

    testWidgets('竖版卡片渲染歌曲信息、歌词与品牌，无布局异常', (tester) async {
      await pumpCard(tester, const LyricsCardStyle());
      expect(tester.takeException(), isNull);
      expect(find.text('晴天'), findsOneWidget);
      expect(find.text('周杰伦'), findsOneWidget);
      expect(find.text('故事的小黄花'), findsOneWidget);
      expect(findTextIgnoringLineBreaks('从出生那年就飘着'), findsOneWidget);
      expect(find.text('MD3Music'), findsOneWidget);
      expect(find.byType(ShareCardAppIcon), findsOneWidget);
      expect(find.byType(ShareCardShapes), findsNothing);
      expect(
        tester.getSize(find.byType(LyricsShareCard)),
        const Size(360, 640),
      );
    });

    testWidgets('多边形背景渲染年度回顾底纹与应用图标', (tester) async {
      await pumpCard(
        tester,
        const LyricsCardStyle(background: LyricsCardBackground.shapes),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(ShareCardAppIcon), findsOneWidget);
      expect(find.byType(ShareCardShapes), findsOneWidget);
      expect(find.text('故事的小黄花'), findsOneWidget);
      expect(
        LyricsCardStyle.decode(
          const LyricsCardStyle(
            background: LyricsCardBackground.shapes,
          ).encode(),
        ).background,
        LyricsCardBackground.shapes,
      );
    });

    testWidgets('歌词文字应用透明度、字重与自定义字体', (tester) async {
      await pumpCard(
        tester,
        const LyricsCardStyle(opacity: 0.5, fontWeight: 800),
        fontFamily: 'CustomLyricFamily',
      );
      expect(tester.takeException(), isNull);
      final lyric = tester.widget<Text>(find.text('故事的小黄花'));
      expect(lyric.style?.fontWeight, FontWeight.w800);
      expect(lyric.style?.fontFamily, 'CustomLyricFamily');
      expect(lyric.style?.color?.a, closeTo(0.5, 0.01));
      expect(
        lyric.style?.fontVariations,
        contains(const FontVariation('wght', 800)),
      );
    });

    testWidgets('继承主题固定字轴时仍以卡片字重为准', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DefaultTextStyle(
              style: const TextStyle(
                fontVariations: [
                  FontVariation('wght', 500),
                  FontVariation('opsz', 14),
                ],
              ),
              child: const LyricsShareCard(
                title: '晴天',
                artist: '周杰伦',
                artUri: null,
                lines: [
                  LyricsShareLine(
                    text: '故事的小黄花',
                    startTimeMs: 0,
                    durationMs: 1000,
                  ),
                ],
                background: LyricsCardBackground.artwork,
                textWeight: 800,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final rich = tester.widget<RichText>(
        find.descendant(
          of: find.byType(LyricsShareCard),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is RichText &&
                widget.text.toPlainText() == '故事的小黄花',
          ),
        ),
      );
      final style = rich.text.style;
      expect(style?.fontWeight, FontWeight.w800);
      final variations = style?.fontVariations ?? const <FontVariation>[];
      expect(variations, contains(const FontVariation('wght', 800)));
      expect(
        variations.where((item) => item.axis == 'opsz'),
        isEmpty,
      );
    });

    testWidgets('方形横版、居中、浅色/取色/深色背景均可渲染', (tester) async {
      const styles = [
        LyricsCardStyle(
          background: LyricsCardBackground.light,
          shape: LyricsCardShape.square,
          align: LyricsCardAlign.center,
        ),
        LyricsCardStyle(
          background: LyricsCardBackground.color,
          shape: LyricsCardShape.wide,
          textScale: 1.35,
          align: LyricsCardAlign.center,
        ),
        LyricsCardStyle(background: LyricsCardBackground.dark),
      ];
      for (final style in styles) {
        await pumpCard(tester, style);
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byType(LyricsShareCard)),
          Size(style.shape.width, style.shape.height),
        );
        expect(find.text('故事的小黄花'), findsOneWidget);
        expect(findTextIgnoringLineBreaks('从出生那年就飘着'), findsOneWidget);
      }
    });

    testWidgets('未选择歌词时显示占位文案，不崩溃', (tester) async {
      await pumpCard(tester, const LyricsCardStyle(), lines: const []);
      expect(tester.takeException(), isNull);
      expect(find.text('最多选择 5 行'), findsOneWidget);
    });

    testWidgets('全部背景模板在三种形状下无溢出并显示品牌', (tester) async {
      for (final background in LyricsCardBackground.values) {
        for (final shape in LyricsCardShape.values) {
          await pumpCard(
            tester,
            LyricsCardStyle(background: background, shape: shape),
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '$background $shape 渲染异常',
          );
          expect(
            tester.getSize(find.byType(LyricsShareCard)),
            Size(shape.width, shape.height),
            reason: '$background $shape 尺寸异常',
          );
          expect(
            find.text('故事的小黄花'),
            findsOneWidget,
            reason: '$background $shape 缺少歌词',
          );
          expect(
            find.text('MD3Music'),
            findsOneWidget,
            reason: '$background $shape 缺少品牌胶囊',
          );
        }
      }
    });

    testWidgets('封面模糊背景遮罩覆盖整卡，模糊统一 clamp', (tester) async {
      // 遮罩只包方形盒时，ImageFiltered 溢出的模糊带不受遮罩，会在上下
      // 沿露出横缝；mirror 还会在盒沿形成镜像缝。这里钉住两个前提。
      for (final shape in LyricsCardShape.values) {
        await pumpCard(
          tester,
          LyricsCardStyle(
            background: LyricsCardBackground.artwork,
            shape: shape,
          ),
          // file:// 指向不存在文件：走本地占位分支，不触网、不读盘。
          artUri: 'file:///nonexistent-cover.jpg',
        );
        expect(tester.takeException(), isNull, reason: '$shape 渲染异常');
        final mask = find.byKey(
          const ValueKey<String>('lyrics_share_backdrop_mask'),
        );
        expect(mask, findsOneWidget, reason: '$shape 缺少整卡遮罩');
        expect(
          tester.getSize(mask),
          Size(shape.width, shape.height),
          reason: '$shape 遮罩未覆盖整卡，滤镜溢出会露出横缝',
        );
        final filters = tester
            .widgetList<ImageFiltered>(
              find.descendant(
                of: find.byType(ShareCardBackdrop),
                matching: find.byType(ImageFiltered),
              ),
            )
            .map((widget) => widget.imageFilter.toString())
            .toList();
        expect(filters, isNotEmpty, reason: '$shape 缺少模糊图层');
        for (final filter in filters) {
          expect(filter, contains('clamp'), reason: '$shape 模糊应使用 clamp');
          expect(
            filter,
            isNot(contains('mirror')),
            reason: '$shape 模糊不应使用 mirror',
          );
        }
      }
    });

    testWidgets('景深取景位置改变封面图层偏移', (tester) async {
      Future<List<double?>> leftsAt(double focus) async {
        await pumpCard(
          tester,
          LyricsCardStyle(
            background: LyricsCardBackground.depth,
            depthFocus: focus,
          ),
        );
        expect(tester.takeException(), isNull);
        return tester
            .widgetList<Positioned>(find.byType(Positioned))
            .map((widget) => widget.left)
            .whereType<double>()
            .toList();
      }

      final left = await leftsAt(0);
      final right = await leftsAt(1);
      expect(left, isNotEmpty);
      expect(right, isNotEmpty);
      expect(left, isNot(equals(right)));
    });

    testWidgets('译文开关控制译文渲染，行距切换改变文字样式', (tester) async {
      const translated = [
        LyricsShareLine(
          text: '故事的小黄花',
          startTimeMs: 0,
          durationMs: 1000,
          translation: 'The little yellow flower',
        ),
        LyricsShareLine(
          text: '从出生那年就飘着',
          startTimeMs: 1000,
          durationMs: 1000,
          translation: 'Has been floating since the year I was born',
        ),
      ];
      await pumpCard(
        tester,
        const LyricsCardStyle(showTranslation: true),
        lines: translated,
      );
      expect(findTextIgnoringLineBreaks('The little yellow flower'), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('故事的小黄花')).style?.height,
        1.22,
      );

      await pumpCard(
        tester,
        const LyricsCardStyle(showTranslation: false),
        lines: translated,
      );
      expect(findTextIgnoringLineBreaks('The little yellow flower'), findsNothing);

      await pumpCard(
        tester,
        const LyricsCardStyle(lineGap: LyricsCardLineGap.loose),
        lines: translated,
      );
      expect(
        tester.widget<Text>(find.text('故事的小黄花')).style?.height,
        1.44,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('重点句强调，其余句弱化，点击歌词行回调', (tester) async {
      int? tapped;
      await pumpCard(
        tester,
        const LyricsCardStyle(),
        keyLineIndex: 1,
        onLineTap: (index) => tapped = index,
      );
      expect(tester.takeException(), isNull);
      final keyStyle = tester
          .widget<Text>(findTextIgnoringLineBreaks('从出生那年就飘着'))
          .style;
      final otherStyle = tester.widget<Text>(find.text('故事的小黄花')).style;
      expect(keyStyle?.color?.a, closeTo(1.0, 0.01));
      expect(keyStyle?.fontWeight, FontWeight.w600);
      expect(otherStyle?.color?.a, closeTo(0.52, 0.02));
      await tester.tap(find.text('故事的小黄花'));
      expect(tapped, 0);
    });
  });

  group('LyricsSharePage', () {
    Song song() => Song(
          id: 's1',
          title: '晴天',
          artist: '周杰伦',
          album: '叶惠美',
          duration: const Duration(minutes: 4),
        );

    List<LyricsShareLine> candidates() => prepareLyricsShareLines([
          for (var i = 1; i <= 6; i++)
            LyricLine(startTime: i * 1000, duration: 900, text: '第$i行歌词'),
        ]);

    Future<void> pumpPage(
      WidgetTester tester, {
      List<int> initialSelection = const [0],
      List<LyricsShareLine>? lines,
      LyricsCardStyle initialStyle = const LyricsCardStyle(),
    }) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        MaterialApp(
          home: LyricsSharePage(
            song: song(),
            candidates: lines ?? candidates(),
            initialSelection: initialSelection,
            initialStyle: initialStyle,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('标题、预选行、计数与按钮可用状态', (tester) async {
      await pumpPage(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('分享歌词'), findsOneWidget);
      expect(find.text('1/5'), findsOneWidget);
      expect(find.text('第1行歌词'), findsWidgets);
      final save = tester.widget<FilledButton>(
        find.byKey(const ValueKey<String>('lyrics_share_save')),
      );
      final submit = tester.widget<FilledButton>(
        find.byKey(const ValueKey<String>('lyrics_share_submit')),
      );
      expect(save.onPressed, isNotNull);
      expect(submit.onPressed, isNotNull);
    });

    testWidgets('实况入口：打开实况面板显示时长与保存/分享按钮', (tester) async {
      await pumpPage(tester);
      final live = find.byKey(const ValueKey<String>('lyrics_share_live'));
      expect(live, findsOneWidget);
      await tester.tap(live);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('实况照片'), findsOneWidget);
      expect(find.textContaining('秒实况照片'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('lyrics_share_live_save')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('lyrics_share_live_share')),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(find.text('实况照片'), findsNothing);
    });

    testWidgets('选择多边形背景后样式持久化，卡片显示底纹', (tester) async {
      await pumpPage(tester);
      await tester.tap(find.text('样式'));
      await tester.pump();
      final shapes = find.byKey(
        const ValueKey<String>('lyrics_share_bg_shapes'),
      );
      expect(shapes, findsOneWidget);
      await tester.ensureVisible(shapes);
      await tester.pump();
      await tester.tap(shapes);
      await tester.pump();
      expect(find.byType(ShareCardShapes), findsOneWidget);
      expect(find.byType(ShareCardAppIcon), findsOneWidget);
      expect(tester.takeException(), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(
        LyricsCardStyle.decode(prefs.getString(LyricsCardStyle.prefsKey))
            .background,
        LyricsCardBackground.shapes,
      );
    });

    testWidgets('调节歌词透明度与字重，实时更新卡片并持久化', (tester) async {
      await pumpPage(tester);
      await tester.tap(find.text('样式'));
      await tester.pump();
      final list = find.byKey(
        const ValueKey<String>('lyrics_share_style_list'),
      );
      final scrollable = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      final opacityFinder = find.byKey(
        const ValueKey<String>('lyrics_share_opacity'),
      );
      await tester.scrollUntilVisible(
        opacityFinder,
        80,
        scrollable: scrollable,
      );
      tester.widget<A11ySlider>(opacityFinder).onChanged!(0.6);
      await tester.pump();
      final weightFinder = find.byKey(
        const ValueKey<String>('lyrics_share_weight'),
      );
      await tester.scrollUntilVisible(
        weightFinder,
        80,
        scrollable: scrollable,
      );
      tester.widget<A11ySlider>(weightFinder).onChanged!(800);
      await tester.pump();

      final prefs = await SharedPreferences.getInstance();
      final saved = LyricsCardStyle.decode(
        prefs.getString(LyricsCardStyle.prefsKey),
      );
      expect(saved.opacity, closeTo(0.6, 0.001));
      expect(saved.fontWeight, 800);
      final lyric = tester.widget<Text>(
        find.descendant(
          of: find.byType(LyricsShareCard),
          matching: find.text('第1行歌词'),
        ),
      );
      expect(lyric.style?.fontWeight, FontWeight.w800);
      expect(lyric.style?.color?.a, closeTo(0.6, 0.01));
      expect(tester.takeException(), isNull);
    });

    testWidgets('已选自定义字体可恢复跟随应用字体', (tester) async {
      await pumpPage(
        tester,
        initialStyle: const LyricsCardStyle(
          fontPath: '/missing/lyrics_share_font.ttf',
        ),
      );
      await tester.tap(find.text('样式'));
      await tester.pump();
      final pick = find.byKey(
        const ValueKey<String>('lyrics_share_font_pick'),
      );
      await tester.scrollUntilVisible(
        pick,
        80,
        scrollable: find.descendant(
          of: find.byKey(
            const ValueKey<String>('lyrics_share_style_list'),
          ),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump();
      expect(find.text('更换自定义字体'), findsOneWidget);
      final reset = find.byKey(
        const ValueKey<String>('lyrics_share_font_reset'),
      );
      expect(reset, findsOneWidget);
      await tester.tap(reset);
      await tester.pump();
      expect(find.text('选择自定义字体'), findsOneWidget);
      expect(reset, findsNothing);
      final prefs = await SharedPreferences.getInstance();
      final saved = LyricsCardStyle.decode(
        prefs.getString(LyricsCardStyle.prefsKey),
      );
      expect(saved.hasCustomFont, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('文字大小滑杆支持无级调节并持久化', (tester) async {
      await pumpPage(tester);
      await tester.tap(find.text('样式'));
      await tester.pump();
      final finder = find.byKey(
        const ValueKey<String>('lyrics_share_text_size'),
      );
      await tester.ensureVisible(finder);
      await tester.pump();
      final slider = tester.widget<A11ySlider>(finder);
      expect(slider.divisions, isNull);
      expect(slider.min, LyricsCardStyle.minTextScale);
      expect(slider.max, LyricsCardStyle.maxTextScale);
      slider.onChanged!(1.37);
      await tester.pump();
      final prefs = await SharedPreferences.getInstance();
      final saved = LyricsCardStyle.decode(
        prefs.getString(LyricsCardStyle.prefsKey),
      );
      expect(saved.textScale, closeTo(1.37, 0.001));
      expect(find.text('137%'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未选择歌词时保存与分享按钮禁用', (tester) async {
      await pumpPage(tester, initialSelection: const []);
      expect(find.text('0/5'), findsOneWidget);
      expect(find.text('最多选择 5 行'), findsOneWidget);
      final save = tester.widget<FilledButton>(
        find.byKey(const ValueKey<String>('lyrics_share_save')),
      );
      final submit = tester.widget<FilledButton>(
        find.byKey(const ValueKey<String>('lyrics_share_submit')),
      );
      expect(save.onPressed, isNull);
      expect(submit.onPressed, isNull);
    });

    testWidgets('切到样式面板后切换比例与背景，样式持久化', (tester) async {
      await pumpPage(tester);
      expect(
        tester.getSize(find.byType(LyricsShareCard)),
        const Size(360, 640),
      );
      // 默认是歌词页，样式藏在第二页签里。
      expect(find.text('背景'), findsNothing);
      await tester.tap(find.text('样式'));
      await tester.pump();
      expect(find.text('背景'), findsOneWidget);
      expect(find.text('形状'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('lyrics_share_bg_light')),
      );
      await tester.pump();

      await tester.ensureVisible(find.text('方形'));
      await tester.pump();
      await tester.tap(find.text('方形'));
      await tester.pump();
      expect(
        tester.getSize(find.byType(LyricsShareCard)),
        const Size(360, 360),
      );

      await tester.ensureVisible(find.text('宽幅'));
      await tester.pump();
      await tester.tap(find.text('宽幅'));
      await tester.pump();
      expect(
        tester.getSize(find.byType(LyricsShareCard)),
        const Size(480, 270),
      );

      final styleList = find.byKey(
        const ValueKey<String>('lyrics_share_style_list'),
      );
      await tester.scrollUntilVisible(
        find.text('对齐方式'),
        80,
        scrollable: find.descendant(
          of: styleList,
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.text('文字大小'), findsOneWidget);
      expect(find.text('对齐方式'), findsOneWidget);
      await tester.ensureVisible(find.text('居中'));
      await tester.pump();
      await tester.tap(find.text('居中'));
      await tester.pump();
      expect(tester.takeException(), isNull);

      final prefs = await SharedPreferences.getInstance();
      final saved = LyricsCardStyle.decode(
        prefs.getString(LyricsCardStyle.prefsKey),
      );
      expect(saved.shape, LyricsCardShape.wide);
      expect(saved.background, LyricsCardBackground.light);
      expect(saved.align, LyricsCardAlign.center);
    });

    testWidgets('勾选第 2 行加入卡片，超过 5 行提示且不再增加', (tester) async {
      await pumpPage(
        tester,
        initialSelection: const [0, 1, 2, 3, 4],
      );
      expect(find.text('5/5'), findsOneWidget);
      final list = find.byKey(
        const ValueKey<String>('lyrics_share_lines_list'),
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('lyrics_share_line_5')),
        100,
        scrollable: find.descendant(
          of: list,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('lyrics_share_line_5')),
      );
      await tester.pump();
      expect(find.text('5/5'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('手机宽度 360 下卡片、页签与样式面板无布局溢出', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpPage(tester);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('样式'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey<String>('lyrics_share_shape')),
          findsOneWidget);
    });

    testWidgets('横屏 869x400（含系统内边距）左右分栏，样式分组完整可见无裁断', (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(869, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: const EdgeInsets.only(top: 32, bottom: 16),
              viewPadding: const EdgeInsets.only(top: 32, bottom: 16),
            ),
            child: child!,
          ),
          home: LyricsSharePage(
            song: song(),
            candidates: candidates(),
            initialSelection: const [0],
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(find.byType(AppBar), findsNothing);

      final card = tester.getRect(find.byType(LyricsShareCard));
      final tabs = tester.getRect(
        find.byKey(const ValueKey<String>('lyrics_share_pane_tabs')),
      );
      expect(card.right, lessThanOrEqualTo(tabs.left));

      await tester.tap(find.text('样式'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      final styleList = find.byKey(
        const ValueKey<String>('lyrics_share_style_list'),
      );
      final listRect = tester.getRect(styleList);
      for (final label in ['背景', '形状', '文字大小', '对齐方式']) {
        final rect = tester.getRect(find.text(label));
        expect(
          rect.top >= listRect.top && rect.bottom <= listRect.bottom,
          isTrue,
          reason: '$label 未被列表底边裁断',
        );
      }
      final shapeRect = tester.getRect(
        find.byKey(const ValueKey<String>('lyrics_share_shape')),
      );
      final shapeLabel = tester.getRect(find.text('限时动态'));
      expect(shapeLabel.left >= shapeRect.left, isTrue);
      expect(shapeLabel.right <= shapeRect.right, isTrue);

      await tester.tap(find.text('方形'));
      await tester.pump();
      expect(
        tester.getSize(find.byType(LyricsShareCard)),
        const Size(360, 360),
      );
      final save = tester.getRect(
        find.byKey(const ValueKey<String>('lyrics_share_save')),
      );
      expect(save.bottom, lessThanOrEqualTo(400));
      expect(tester.takeException(), isNull);
    });

    testWidgets('封面模糊、景深取景、行距与译文开关持久化', (tester) async {
      final translated = prepareLyricsShareLines(const [
        LyricLine(
          startTime: 1000,
          duration: 900,
          text: '第1行歌词',
          translation: 'First line',
        ),
        LyricLine(startTime: 2000, duration: 900, text: '第2行歌词'),
      ]);
      await pumpPage(tester, lines: translated);
      await tester.tap(find.text('样式'));
      await tester.pump();
      final list = find.byKey(
        const ValueKey<String>('lyrics_share_style_list'),
      );
      final scrollable = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      final blurFinder = find.byKey(
        const ValueKey<String>('lyrics_share_blur'),
      );
      await tester.ensureVisible(blurFinder);
      await tester.pump();
      await tester.tap(find.text('重'));
      await tester.pump();
      var saved = LyricsCardStyle.decode(
        (await SharedPreferences.getInstance()).getString(
          LyricsCardStyle.prefsKey,
        ),
      );
      expect(saved.backgroundBlur, LyricsCardBlur.heavy);

      final depthBg = find.byKey(
        const ValueKey<String>('lyrics_share_bg_depth'),
      );
      await tester.scrollUntilVisible(
        depthBg,
        -80,
        scrollable: scrollable,
      );
      await tester.pump();
      await tester.tap(depthBg);
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('lyrics_share_blur')),
        findsNothing,
      );
      final focusFinder = find.byKey(
        const ValueKey<String>('lyrics_share_depth_focus'),
      );
      await tester.ensureVisible(focusFinder);
      await tester.pump();
      tester.widget<A11ySlider>(focusFinder).onChanged!(0.3);
      await tester.pump();
      saved = LyricsCardStyle.decode(
        (await SharedPreferences.getInstance()).getString(
          LyricsCardStyle.prefsKey,
        ),
      );
      expect(saved.depthFocus, closeTo(0.3, 0.001));

      await tester.drag(find.byType(LyricsShareCard), const Offset(80, 0));
      await tester.pump();
      saved = LyricsCardStyle.decode(
        (await SharedPreferences.getInstance()).getString(
          LyricsCardStyle.prefsKey,
        ),
      );
      expect(saved.depthFocus, greaterThan(0.3));

      final lineGapFinder = find.byKey(
        const ValueKey<String>('lyrics_share_line_gap'),
      );
      await tester.scrollUntilVisible(
        lineGapFinder,
        80,
        scrollable: scrollable,
      );
      await tester.tap(find.text('宽松'));
      await tester.pump();
      saved = LyricsCardStyle.decode(
        (await SharedPreferences.getInstance()).getString(
          LyricsCardStyle.prefsKey,
        ),
      );
      expect(saved.lineGap, LyricsCardLineGap.loose);

      final translationFinder = find.byKey(
        const ValueKey<String>('lyrics_share_translation'),
      );
      await tester.scrollUntilVisible(
        translationFinder,
        80,
        scrollable: scrollable,
      );
      final translationSwitch =
          tester.widget<SwitchListTile>(translationFinder);
      expect(translationSwitch.onChanged, isNotNull);
      translationSwitch.onChanged!(true);
      await tester.pump();
      saved = LyricsCardStyle.decode(
        (await SharedPreferences.getInstance()).getString(
          LyricsCardStyle.prefsKey,
        ),
      );
      expect(saved.showTranslation, isTrue);
      expect(find.text('First line'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('重点句星标与预览点击切换，取消选中行清除重点句', (tester) async {
      await pumpPage(tester, initialSelection: const [0, 1]);
      final star1 = find.byKey(
        const ValueKey<String>('lyrics_share_key_1'),
      );
      expect(star1, findsOneWidget);
      await tester.tap(star1);
      await tester.pump();
      Text cardLine(String text) => tester.widget<Text>(
        find.descendant(
          of: find.byType(LyricsShareCard),
          matching: find.text(text),
        ),
      );
      expect(cardLine('第2行歌词').style?.fontWeight, FontWeight.w600);
      expect(cardLine('第1行歌词').style?.color?.a, closeTo(0.52, 0.02));

      final cardFirst = find.descendant(
        of: find.byType(LyricsShareCard),
        matching: find.text('第1行歌词'),
      );
      await tester.tap(cardFirst);
      await tester.pump();
      expect(cardLine('第1行歌词').style?.fontWeight, FontWeight.w600);
      expect(cardLine('第2行歌词').style?.color?.a, closeTo(0.52, 0.02));

      final star0 = find.byKey(
        const ValueKey<String>('lyrics_share_key_0'),
      );
      await tester.tap(star0);
      await tester.pump();
      expect(cardLine('第1行歌词').style?.color?.a, closeTo(1.0, 0.01));
      expect(cardLine('第2行歌词').style?.color?.a, closeTo(1.0, 0.01));

      await tester.tap(star1);
      await tester.pump();
      expect(cardLine('第2行歌词').style?.fontWeight, FontWeight.w600);
      await tester.tap(
        find.byKey(const ValueKey<String>('lyrics_share_line_1')),
      );
      await tester.pump();
      expect(cardLine('第1行歌词').style?.color?.a, closeTo(1.0, 0.01));
      expect(find.text('1/5'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}