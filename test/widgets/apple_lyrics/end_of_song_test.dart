/// P2-4 曲终态单测。
///
/// 钉住三条契约：
/// 1. 曲终判定用「最后一个字的有效结束时刻」，不是行级 `startTime + duration`
///    （KRC 行 duration 常被拉长，会把曲终推晚）；
/// 2. 越过曲终后焦点固定在末行，不再被视觉入场提前带走；
/// 3. 曲终弹簧参数比普通/间奏更稳（stiffness 更大、damping 更大）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LyricPreferences.instance.reset();
  });

  tearDown(() async {
    await LyricPreferences.instance.reset();
  });

  group('曲终弹簧参数', () {
    test('比普通模式与间奏模式都更稳', () {
      // 间奏：stiffness 40 / damping 10（最小阻尼）
      // 普通：stiffness 110~140
      // 曲终：140 / 22 —— 刚度不低于普通上限，阻尼明显更大
      expect(LyricLayout.posYEndOfSongStiffness,
          greaterThanOrEqualTo(LyricLayout.posYNormalStiffnessMax));
      expect(LyricLayout.posYEndOfSongDamping,
          greaterThan(LyricLayout.posYSeekingDamping));
    });
  });

  group('曲终态：焦点固定末行', () {
    /// 三行歌词，最后一行 [0,1000]；用逐字行让 effectiveLineEndTime 收窄。
    final lines = <LyricLine>[
      const LyricLine(startTime: 0, duration: 2000, text: '第一行'),
      const LyricLine(startTime: 2000, duration: 2000, text: '第二行'),
      LyricLine(
        startTime: 4000,
        // 行级 duration 故意拉长到 9000（模拟 KRC 尾音覆盖），
        // 但最后一个字在 5000 结束 → 曲终应判定为 5000 而不是 13000
        duration: 9000,
        text: '末行',
        words: const <LyricWord>[
          LyricWord(startTime: 4000, duration: 500, text: '末'),
          LyricWord(startTime: 4500, duration: 500, text: '行'),
        ],
      ),
    ];

    Future<dynamic> mountAt(WidgetTester tester, int timeMs) async {
      tester.view.physicalSize = const Size(500, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 500,
              height: 800,
              child: AppleLyricsView(
                lines: lines,
                currentTimeMs: timeMs,
                isPlaying: false,
              ),
            ),
          ),
        ),
      );
      for (int i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      return tester.state(find.byType(AppleLyricsView));
    }

    test('曲终判定取最后一字的结束时刻，不被行级 duration 推晚', () async {
      // effectiveLineEndTime 对逐字行取 min(行级 end, 最后一字 end) = 5000
      final int effective =
          AppleLyricsView.effectiveLineEndTime(lines.last);
      expect(effective, 5000,
          reason: '前置：最后一字结束时刻应为 5000，而非行级 13000');
    });

    testWidgets('越过曲终后弹簧切到曲终参数', (tester) async {
      // 5000 是曲终点；取 6000 确保已越过
      final state = await mountAt(tester, 6000);
      final controller = state.scrollControllerForTest;
      expect(controller.currentStiffness, LyricLayout.posYEndOfSongStiffness,
          reason: '曲终应切到更稳的 stiffness（140），而非普通/间奏参数');
      expect(controller.currentDamping, LyricLayout.posYEndOfSongDamping,
          reason: '曲终应切到更大的 damping（22），让末行一次性收敛');
    });

    testWidgets('未到曲终时弹簧不切曲终参数', (tester) async {
      final state = await mountAt(tester, 2500);
      final controller = state.scrollControllerForTest;
      expect(controller.currentStiffness,
          isNot(LyricLayout.posYEndOfSongStiffness),
          reason: '未越过曲终不得提前切曲终参数');
    });

    testWidgets('越过曲终后焦点固定在末行', (tester) async {
      final state = await mountAt(tester, 6000);
      expect(state.focusLineIndexForTest, lines.length - 1,
          reason: '曲终后焦点应固定在末行');
    });

    testWidgets('未到曲终时焦点正常跟随', (tester) async {
      final state = await mountAt(tester, 2500);
      expect(state.focusLineIndexForTest, 1,
          reason: '前置：2500ms 应在第二行');
    });
  });
}
