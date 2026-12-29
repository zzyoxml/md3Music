/// P1-3 视觉入场提前量的视图级回归：刚唱完的行不得「整行消失」。
///
/// 背景（真机实测）：焦点提前 600ms 前进后，刚唱完的行立即从"当前行"变成
/// "距离 1 的模糊行"。若 `_syncBlurLevels` 只以 `_currentLineIndex` 作缓存
/// 失效条件，该行会停留在"无模糊等级"的旧缓存里 —— 清晰文字已隐藏、模糊图
/// 又从未烘焙，表现为**整行直接消失**。
///
/// 本文件钉住：焦点前进后，被让出的行必须出现在模糊等级集合里。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

void registerVisualEntryBlurRegressionTests() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LyricPreferences.instance.reset();
    await LyricPreferences.instance.setUseGaussianBlur(true);
  });

  tearDown(() async {
    await LyricPreferences.instance.reset();
  });

  testWidgets('焦点提前到下一行后，刚唱完的行进入模糊等级集合', (tester) async {
    // 行 0: [0,1000)，行 1: [4000,1000)，行 2: [8000,1000)
    // 行 1 的视觉入场 = 3400；行 0 人声结束 1000 → 1000 之后焦点可让出。
    final lines = <LyricLine>[
      const LyricLine(startTime: 0, duration: 1000, text: '第一行'),
      const LyricLine(startTime: 4000, duration: 1000, text: '第二行'),
      const LyricLine(startTime: 8000, duration: 1000, text: '第三行'),
    ];
    final pos = ValueNotifier<Duration>(Duration.zero);
    addTearDown(pos.dispose);

    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: AppleLyricsView(
              lines: lines,
              currentTimeMs: 0,
              positionListenable: pos,
              isPlaying: true,
            ),
          ),
        ),
      ),
    );
    final dynamic state = tester.state(find.byType(AppleLyricsView));

    // 推进到 3500ms：已越过行 1 的视觉入场点（3400），且行 0 早已唱完。
    for (int t = 200; t <= 3500; t += 100) {
      pos.value = Duration(milliseconds: t);
      await tester.pump(const Duration(milliseconds: 16));
    }

    // 焦点应已提前到行 1
    expect(state.focusLineIndexForTest, 1,
        reason: '视觉入场：焦点应在开唱前提前到下一行');

    // 行 0 必须作为模糊行参与绘制（等级 > 0），否则它既无清晰文字也无模糊图
    final Map<int, int> levels = state.blurLevelsForTest as Map<int, int>;
    expect(levels.containsKey(0), isTrue,
        reason: '刚唱完的行必须进入模糊等级集合，否则整行消失');
    expect(levels[0]!, greaterThan(0));
  });
}
