/// P1-3 视觉入场提前量单测。
///
/// 钉住 [AppleLyricsView.computeVisualEntryTimes] 的三条分支与边界：
/// 普通间隔提前 600ms、重叠按 70%/上限 400ms、夹在安全边界与开唱点之间。
/// 数值参照 LyricKt `LyricTimelineTest.kt` 的对应断言。
library;

import 'visual_entry_above_color_cases.dart';
import 'visual_entry_blur_regression_cases.dart';
import 'visual_entry_crossfade_cases.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';

LyricLine line(int start, int duration, [String text = 'x']) =>
    LyricLine(startTime: start, duration: duration, text: text);

void main() {
  group('computeVisualEntryTimes', () {
    test('空列表返回空', () {
      expect(AppleLyricsView.computeVisualEntryTimes(const <LyricLine>[]),
          isEmpty);
    });

    test('单行提前 600ms，不早于 0（LyricKt: begin=800 → entryAt=200）', () {
      expect(
        AppleLyricsView.computeVisualEntryTimes(<LyricLine>[line(800, 500)]),
        <int>[200],
      );
      // 首行起点不足 600ms 时夹到 0
      expect(
        AppleLyricsView.computeVisualEntryTimes(<LyricLine>[line(300, 500)]),
        <int>[0],
      );
    });

    test('普通间隔提前 600ms，且不早于上一行人声结束（LyricKt: [400, 3400]）', () {
      final times = AppleLyricsView.computeVisualEntryTimes(<LyricLine>[
        line(1000, 2000), // 结束 3000
        line(4000, 1000),
      ]);
      expect(times[0], 400); // 1000 - 600
      expect(times[1], 3400); // 4000 - 600，且 >= 上一行结束 3000
    });

    test('普通间隔被上一行人声结束顶住时取边界', () {
      // 上一行结束 3900，下一行 4000 - 600 = 3400 < 3900 → 取 3900
      final times = AppleLyricsView.computeVisualEntryTimes(<LyricLine>[
        line(1000, 2900),
        line(4000, 1000),
      ]);
      expect(times[1], 3900);
    });

    test('重叠按 70% 提前（整数截断）', () {
      // 行0 结束 2000，行1 从 1900 开始 → 重叠 100 → 提前 70 → 1830
      final times = AppleLyricsView.computeVisualEntryTimes(<LyricLine>[
        line(0, 2000),
        line(1900, 1000),
      ]);
      expect(times[1], 1830);
    });

    test('重叠达上限时提前 400ms（LyricKt: overlap 400 → entryAt=1200）', () {
      // 行0 结束 2000，行1 从 1600 开始 → 重叠 400 → 上限 400 → 1200
      final times = AppleLyricsView.computeVisualEntryTimes(<LyricLine>[
        line(0, 2000),
        line(1600, 1000),
      ]);
      expect(times[1], 1200);
    });

    test('入场时刻恒在 [0, startTime]，绝不晚于开唱点', () {
      final lines = <LyricLine>[
        line(0, 1000),
        line(900, 1000), // 重叠 100
        line(1500, 3000),
        line(4400, 500),
      ];
      final times = AppleLyricsView.computeVisualEntryTimes(lines);
      for (int i = 0; i < lines.length; i++) {
        expect(times[i], greaterThanOrEqualTo(0));
        expect(times[i], lessThanOrEqualTo(lines[i].startTime));
      }
    });

    test('逐字行按「最后一字结束」收窄边界（不被行级 duration 拖长）', () {
      // 行0 行级 duration 到 5000，但最后一字结束在 1200
      final times = AppleLyricsView.computeVisualEntryTimes(<LyricLine>[
        LyricLine(
          startTime: 0,
          duration: 5000,
          text: 'ab',
          words: const <LyricWord>[
            LyricWord(startTime: 0, duration: 600, text: 'a'),
            LyricWord(startTime: 600, duration: 600, text: 'b'),
          ],
        ),
        line(2000, 1000),
      ]);
      // 行1：2000 - 600 = 1400 > 人声结束 1200 → 1400
      expect(times[1], 1400);
    });
  });

  group('视图级视觉入场回归', () {
    registerVisualEntryBlurRegressionTests();
    registerVisualEntryCrossfadeTests();
    registerVisualEntryAboveColorTests();
  });
}
