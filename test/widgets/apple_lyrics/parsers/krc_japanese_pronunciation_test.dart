import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/utils/lyric_pronunciation.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/krc_parser.dart';

/// 日语歌逐字罗马音（P2-2）与「翻译/音译二者只显示其一」的回归锁定。
///
/// 真机问题（《前前前世 (Movie ver.)》）：
/// 1. 音译带只剩每行开头几个音节 —— 假名词被 `_isCjkText` 判成"不需要音译"；
/// 2. 切到翻译模式后音译带仍与中文译文同时显示 —— 音译带进度没看 displayMode。
///
/// 本文件用合成 KRC（不依赖网络/样本）锁住两条口径，另附粤语回归。

/// 造一段带 `[language:]` 的 KRC。
///
/// [lines] 每项是 (逐词文本, 每词读音, 行起始 ms)：逐词标签按等宽时间铺开，
/// 读音数组与词数必须等长（KRC 的逐字音译就是这个结构）。
String buildKrc(
  List<({List<String> words, List<String> readings, int start})> lines,
) {
  final buf = StringBuffer('[id:\$00000000]\n[ti:测试]\n');
  for (final line in lines) {
    const int per = 500;
    buf.write('[${line.start},${line.words.length * per}]');
    for (var i = 0; i < line.words.length; i++) {
      buf.write('<${i * per},$per,0>${line.words[i]}');
    }
    buf.write('\n');
  }
  final lang = <String, Object>{
    'content': [
      {
        'language': 1,
        'lyricContent': [for (final line in lines) line.readings],
      },
    ],
  };
  buf.write('[language:${base64Encode(utf8.encode(jsonEncode(lang)))}]\n');
  return buf.toString();
}

/// 逐字切分（测试里都是 BMP 文字，逐 code unit 切分足够）。
List<String> chars(String text) => text.split('');

void main() {
  group('日语 KRC 逐字音译：假名也要读音', () {
    test('汉字 + 假名词全部挂上读音，拼接等于完整罗马音', () {
      // 逐词结构（酷狗的日语 [language:] 按词给，不是按音节）
      const readings = <String>[
        'ko ko ro ', 'ga ', 'ka ', 'ra da ', 'o ', 'o ', 'i ',
        'ko ', 'shi ', 'te ', 'ki ', 'ta ', 'n ', 'da ', 'yo ',
      ];
      final krc = buildKrc([
        (
          words: chars('心が身体を追い'),
          readings: readings.sublist(0, 7),
          start: 0,
        ),
        (
          words: chars('越してきたんだよ'),
          readings: readings.sublist(7),
          start: 4000,
        ),
      ]);
      final lines = KrcParser.parse(krc);
      expect(lines, hasLength(2));

      // 每个字（含假名）都要有读音，缺一个就是「显示不全」
      for (final line in lines) {
        expect(
          line.words.every((w) => w.hasPronunciation),
          isTrue,
          reason: '「${line.text}」有字没挂上读音：'
              '${line.words.where((w) => !w.hasPronunciation).map((w) => w.text).toList()}',
        );
      }
      expect(
        LyricPronunciation.lineReading(lines[0]),
        'ko ko ro ga ka ra da o o i',
      );
      expect(
        LyricPronunciation.lineReading(lines[1]),
        'ko shi te ki ta n da yo',
        reason: '只有「越」是汉字的行，其余假名读音不能被丢掉',
      );
      // 逐字音译已覆盖 → 整行 roma 置空（不与副行重复）
      expect(lines.every((l) => l.roma == null), isTrue);
    });

    test('拉丁原文与标点不挂读音，汉字/假名照挂', () {
      final krc = buildKrc([
        (
          words: <String>['Love', ' ', '心'],
          readings: <String>['Love ', ' ', 'ko ko ro '],
          start: 0,
        ),
      ]);
      final lines = KrcParser.parse(krc);
      expect(lines, hasLength(1));
      final byText = <String, String>{
        for (final w in lines.first.words) w.text: w.pronunciation,
      };
      expect(byText['Love'], isEmpty, reason: '拉丁原文不挂读音（否则正文抄一遍）');
      expect(byText['心']?.trim(), 'ko ko ro');
    });

    test('粤语口径不变：汉字照挂、整行 roma 置空', () {
      final krc = buildKrc([
        (
          words: chars('天真得只有你'),
          readings: <String>['tin ', 'zan ', 'da ', 'zi ', 'yau ', 'nei '],
          start: 0,
        ),
      ]);
      final lines = KrcParser.parse(krc);
      expect(
        LyricPronunciation.lineReading(lines.first),
        'tin zan da zi yau nei',
      );
      expect(lines.first.roma, isNull);
    });

    test('行数/字数不匹配时整体放弃（不给错位读音）', () {
      final krc = buildKrc([
        (
          words: chars('心が'),
          readings: <String>['ko ko ro '],
          start: 0,
        ),
      ]);
      final lines = KrcParser.parse(krc);
      expect(lines, hasLength(1));
      expect(lines.first.hasWordPronunciation, isFalse);
    });
  });

  group('LyricPronunciation.lineReading 回退', () {
    test('逐字读音优先，按词拼接（词内空格即分隔）', () {
      const line = LyricLine(
        startTime: 0,
        duration: 1000,
        text: '花鳥',
        words: <LyricWord>[
          LyricWord(startTime: 0, duration: 500, text: '花', pronunciation: 'hana '),
          LyricWord(startTime: 500, duration: 500, text: '鳥', pronunciation: 'tori '),
        ],
      );
      expect(LyricPronunciation.lineReading(line), 'hana tori');
    });

    test('无逐字读音时回退整行 roma', () {
      const line = LyricLine(
        startTime: 0,
        duration: 1000,
        text: '花鳥',
        roma: 'hana tori',
      );
      expect(LyricPronunciation.lineReading(line), 'hana tori');
    });

    test('两者皆空返回空串', () {
      const line = LyricLine(startTime: 0, duration: 1000, text: '花鳥');
      expect(LyricPronunciation.lineReading(line), isEmpty);
    });
  });

  group('音译带按显示模式门控（翻译/音译只显示其一）', () {
    Future<void> pumpView(WidgetTester tester, List<LyricLine> lines) async {
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SizedBox(
          width: 400,
          height: 600,
          child: AppleLyricsView(lines: lines, currentTimeMs: 0),
        ))),
      );
      await tester.pump();
    }

    testWidgets('翻译模式不展开音译带，切到罗马音才展开', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await LyricPreferences.instance.reset();
      addTearDown(() => LyricPreferences.instance.reset());
      await LyricPreferences.instance.setShowTranslation(true);
      await LyricPreferences.instance.setDisplayMode(
        LyricDisplayMode.translation,
      );

      const lines = <LyricLine>[
        LyricLine(
          startTime: 0,
          duration: 4000,
          text: '心が身体を追い',
          translation: '心甚至比身体先一步抵达了这里',
          words: <LyricWord>[
            LyricWord(startTime: 0, duration: 500, text: '心', pronunciation: 'ko ko ro '),
            LyricWord(startTime: 500, duration: 500, text: 'が', pronunciation: 'ga '),
            LyricWord(startTime: 1000, duration: 500, text: '身', pronunciation: 'ka '),
            LyricWord(startTime: 1500, duration: 500, text: '体', pronunciation: 'ra da '),
            LyricWord(startTime: 2000, duration: 500, text: 'を', pronunciation: 'o '),
            LyricWord(startTime: 2500, duration: 500, text: '追', pronunciation: 'o '),
            LyricWord(startTime: 3000, duration: 500, text: 'い', pronunciation: 'i '),
          ],
        ),
        const LyricLine(startTime: 4000, duration: 2000, text: '第二行'),
      ];

      await pumpView(tester, lines);
      final state = tester.state(find.byType(AppleLyricsView)) as dynamic;

      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(
        state.pronProgressForTest(0) as double,
        lessThan(0.01),
        reason: '翻译模式音译带必须收起，否则与译文同时显示',
      );

      await LyricPreferences.instance.setDisplayMode(LyricDisplayMode.roma);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(
        state.pronProgressForTest(0) as double,
        greaterThan(0.5),
        reason: '罗马音模式应展开音译带',
      );

      // 切回翻译：带随同一套过渡收起
      await LyricPreferences.instance.setDisplayMode(
        LyricDisplayMode.translation,
      );
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(state.pronProgressForTest(0) as double, lessThan(0.01));
    });

    testWidgets('副行总开关关闭时带子同样收起', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await LyricPreferences.instance.reset();
      addTearDown(() => LyricPreferences.instance.reset());
      await LyricPreferences.instance.setDisplayMode(LyricDisplayMode.roma);
      await LyricPreferences.instance.setShowTranslation(false);

      const lines = <LyricLine>[
        LyricLine(
          startTime: 0,
          duration: 4000,
          text: '花鳥',
          words: <LyricWord>[
            LyricWord(startTime: 0, duration: 2000, text: '花', pronunciation: 'hana '),
            LyricWord(startTime: 2000, duration: 2000, text: '鳥', pronunciation: 'tori '),
          ],
        ),
        LyricLine(startTime: 4000, duration: 2000, text: '第二行'),
      ];

      await pumpView(tester, lines);
      final state = tester.state(find.byType(AppleLyricsView)) as dynamic;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(state.pronProgressForTest(0) as double, lessThan(0.01));
    });
  });
}