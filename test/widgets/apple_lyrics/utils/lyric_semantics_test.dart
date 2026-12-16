/// P3-3「歌词无障碍语义」单测。
///
/// 钉住四条契约：
/// 1. 朗读「当前行 + 下一句」，不逐行暴露（避免读屏在多行歌词里迷失）；
/// 2. 副行（翻译 / 罗马音）按 displayMode 附着，不与主行混淆；
/// 3. 边界安全：空歌词、未开唱、末行、越界下标；
/// 4. 纯文本 / 无副行时不产生多余符号。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/utils/lyric_semantics.dart';

void main() {
  final lines = <LyricLine>[
    const LyricLine(
      startTime: 0,
      duration: 2000,
      text: '第一句',
      translation: 'First line',
    ),
    const LyricLine(
      startTime: 2000,
      duration: 2000,
      text: '第二句',
      translation: 'Second line',
      roma: 'dai ni ku',
    ),
    const LyricLine(startTime: 4000, duration: 2000, text: '第三句'),
  ];

  group('朗读结构', () {
    test('正常播放：当前行 + 下一句', () {
      final label = buildLyricSemanticsLabel(lines: lines, currentIndex: 0);
      expect(label, contains('当前：第一句'));
      expect(label, contains('下一句：第二句'));
      // 只暴露两行，不含第三句
      expect(label, isNot(contains('第三句')));
    });

    test('末行：只有当前行，无下一句', () {
      final label = buildLyricSemanticsLabel(lines: lines, currentIndex: 2);
      expect(label, contains('当前：第三句'));
      expect(label, isNot(contains('下一句')));
    });

    test('未开唱（index = -1）：朗读首行作为预告', () {
      final label = buildLyricSemanticsLabel(lines: lines, currentIndex: -1);
      expect(label, contains('即将开始'));
      expect(label, contains('第一句'));
    });

    test('空歌词：返回可朗读提示', () {
      expect(
        buildLyricSemanticsLabel(lines: const <LyricLine>[], currentIndex: 0),
        '暂无歌词',
      );
    });

    test('越界下标被夹到末行（不崩溃）', () {
      final label = buildLyricSemanticsLabel(lines: lines, currentIndex: 99);
      expect(label, contains('第三句'));
    });
  });

  group('副行处理', () {
    test('showAux=true（翻译模式）：主行后附翻译', () {
      final label = buildLyricSemanticsLabel(
        lines: lines,
        currentIndex: 0,
        displayMode: LyricDisplayMode.translation,
      );
      expect(label, contains('第一句（First line）'));
    });

    test('showAux=true（罗马音模式）：主行后附罗马音', () {
      final label = buildLyricSemanticsLabel(
        lines: lines,
        currentIndex: 1,
        displayMode: LyricDisplayMode.roma,
      );
      expect(label, contains('第二句（dai ni ku）'));
      // 不该混入翻译
      expect(label, isNot(contains('Second line')));
    });

    test('showAux=false：只有主行', () {
      final label = buildLyricSemanticsLabel(
        lines: lines,
        currentIndex: 0,
        showAux: false,
      );
      expect(label, contains('当前：第一句'));
      expect(label, isNot(contains('First line')));
    });

    test('无副行的行不产生空括号', () {
      final label = buildLyricSemanticsLabel(lines: lines, currentIndex: 2);
      expect(label, isNot(contains('（）')));
      expect(label, isNot(contains('()')));
    });
  });

  group('不逐行暴露（设计取舍）', () {
    test('标签里最多出现 2 行文本', () {
      final many = <LyricLine>[
        for (int i = 0; i < 20; i++)
          LyricLine(startTime: i * 1000, duration: 1000, text: '第$i句'),
      ];
      final label = buildLyricSemanticsLabel(lines: many, currentIndex: 5);
      // 只应包含索引 5 与 6
      expect(label, contains('第5句'));
      expect(label, contains('第6句'));
      for (final i in <int>[0, 1, 2, 3, 4, 7, 8, 19]) {
        expect(label, isNot(contains('第$i句')),
            reason: '不应暴露第$i句（只朗读当前行与下一句）');
      }
    });
  });
}
