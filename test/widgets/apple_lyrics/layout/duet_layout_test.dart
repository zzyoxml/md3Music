import 'duet_marker_view_cases.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/duet_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';

/// DuetLayout 的标记清理、对齐继承与纯标记行移除契约。
void main() {
  test('歌手标记决定左右与合唱居中，无标记行继承最近对齐', () {
    final lines = <LyricLine>[
      const LyricLine(startTime: 0, duration: 1000, text: '男：你好'),
      const LyricLine(startTime: 1000, duration: 1000, text: '女：你好啊'),
      const LyricLine(startTime: 2000, duration: 1000, text: '合：一起唱'),
      const LyricLine(startTime: 3000, duration: 1000, text: '无标记行'),
    ];

    final result = DuetLayout.process(lines, true);


    expect(result.alignments[0], DuetAlignment.left);
    expect(result.alignments[1], DuetAlignment.right);
    expect(result.alignments[2], DuetAlignment.center);
    // 无标记行继承最近一次标记的对齐（上一行「合：」→ center）
    expect(result.alignments[3], DuetAlignment.center);
    expect(result.cleanedLines[0].text, '你好');
    expect(result.cleanedLines[1].text, '你好啊');
    expect(result.cleanedLines[2].text, '一起唱');
  });

  test('全角冒号与半角冒号使用相同对齐规则', () {
    final lines = <LyricLine>[
      const LyricLine(startTime: 0, duration: 1000, text: '男:半角'),
      const LyricLine(startTime: 1000, duration: 1000, text: '女：全角'),
    ];
    final result = DuetLayout.process(lines, true);
    expect(result.alignments[0], DuetAlignment.left);
    expect(result.alignments[1], DuetAlignment.right);
  });

  test('关闭开关时全部使用 defaultAlign', () {
    final lines = <LyricLine>[
      const LyricLine(startTime: 0, duration: 1000, text: '男：你好'),
      const LyricLine(startTime: 1000, duration: 1000, text: '女：你好啊'),
    ];
    final result = DuetLayout.process(lines, false);
    expect(result.alignments[0], DuetAlignment.defaultAlign);
    expect(result.alignments[1], DuetAlignment.defaultAlign);
  });

  test('中文纯标记行整行移除，正文行继承对齐且时间戳不变', () {
    final lines = <LyricLine>[
      const LyricLine(startTime: 0, duration: 1000, text: '男：第一句'),
      const LyricLine(startTime: 1000, duration: 500, text: '女：'),
      const LyricLine(startTime: 2000, duration: 1000, text: '女：第二句'),
      const LyricLine(startTime: 3000, duration: 500, text: '合：'),
      const LyricLine(startTime: 4000, duration: 1000, text: '一起唱'),
    ];

    final result = DuetLayout.process(lines, true);

    expect(result.cleanedLines.map((l) => l.text).toList(), ['第一句', '第二句', '一起唱']);
    expect(result.cleanedLines.map((l) => l.startTime).toList(), [0, 2000, 4000]);
    expect(result.alignments, <DuetAlignment>[
      DuetAlignment.left,
      DuetAlignment.right,
      DuetAlignment.center,
    ]);
    expect(result.cleanedLines.length, result.alignments.length);
  });

  test('合唱与歌手名纯标记行同样整行移除', () {
    final lines = <LyricLine>[
      const LyricLine(startTime: 0, duration: 1000, text: '男：第一句'),
      const LyricLine(startTime: 1000, duration: 500, text: '合唱：'),
      const LyricLine(startTime: 1500, duration: 1000, text: '一起唱'),
      const LyricLine(startTime: 2500, duration: 500, text: 'Taylor Swift：'),
      const LyricLine(startTime: 3000, duration: 1000, text: '末句'),
    ];

    final result = DuetLayout.process(lines, true);

    expect(result.cleanedLines.map((l) => l.text).toList(), ['第一句', '一起唱', '末句']);
    expect(result.alignments, hasLength(3));
  });

  test('关闭对唱时保留纯标记行和原始文本', () {
    final lines = <LyricLine>[
      const LyricLine(startTime: 0, duration: 500, text: '女：'),
      const LyricLine(startTime: 500, duration: 1000, text: '女：第二句'),
    ];

    final result = DuetLayout.process(lines, false);

    expect(result.cleanedLines, hasLength(2));
    expect(result.cleanedLines.first.text, '女：');
    expect(result.alignments, List.filled(2, DuetAlignment.defaultAlign));
  });

  group('对唱标记行的视图行为', registerDuetMarkerViewTests);
}
