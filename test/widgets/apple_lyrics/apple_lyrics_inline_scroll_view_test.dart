/// AppleLyricsView 行内滚动接线测试：
/// 验证 view 把视口高 / 当前行锚点 y / 用户滚动冻结标志注入 WordRenderer。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LyricPreferences.instance.reset();
    // 0.3 × 600 = 180，显式锁定锚点（默认 0.35 会算出 210）。
    await LyricPreferences.instance.setAlignPosition(0.3);
    addTearDown(() => LyricPreferences.instance.reset());
  });

  testWidgets('WordRenderer 收到 viewportHeight / anchorY / 冻结标志', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 8 行逐字歌词（hasWordTiming=true），每行 4 个字。
    final lines = <LyricLine>[
      for (int i = 0; i < 8; i++)
        LyricLine(
          startTime: i * 1000,
          duration: 1000,
          text: '行$i 字字字字',
          words: [
            for (int j = 0; j < 4; j++)
              LyricWord(
                startTime: i * 1000 + j * 250,
                duration: 250,
                text: '字',
              ),
          ],
        ),
    ];

    final position = ValueNotifier<Duration>(
      const Duration(milliseconds: 2500),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AppleLyricsView(
          lines: lines,
          currentTimeMs: 2500,
          positionListenable: position,
          isPlaying: true,
        ),
      ),
    );
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    final state = tester.state(find.byType(AppleLyricsView)) as dynamic;
    final int idx = state.currentLineIndexForTest as int;
    // 用注入值快照断言（state 未直接暴露 renderer 对象，故加 @visibleForTesting
    // getter，见报告）：viewportHeight / anchorY / 冻结标志。
    final List<double>? injection =
        (state.inlineScrollInjectionForTest(idx) as List<dynamic>?)?.cast<double>();

    expect(injection, isNotNull);
    expect(injection![0], 600);
    expect(injection[1], closeTo(180, 0.001));
    expect(injection[2], 0);
    expect(state.inlineScrollOffsetForTest(idx), isA<double>());
    expect(LyricLayout.alignPosition, 0.3);

    // 用户滚动期间冻结行内滚动（只动清晰层当前行，不新增 Ticker/Timer）。
    (state.scrollControllerForTest as dynamic).onUserScroll(20.0);
    await tester.pump(const Duration(milliseconds: 16));
    final List<double>? afterScroll =
        (state.inlineScrollInjectionForTest(idx) as List<dynamic>?)?.cast<double>();
    expect(afterScroll![2], 1);

    // 松手后仍处于自动回弹倒计时窗口：冻结必须延续——否则行内滚动会按
    // 用户手动滚到的位置重新上推，把超长行拽回（浏览歌词时抢画面）。
    (state.scrollControllerForTest as dynamic).onUserScrollEnd();
    await tester.pump(const Duration(milliseconds: 16));
    final List<double>? afterRelease =
        (state.inlineScrollInjectionForTest(idx) as List<dynamic>?)?.cast<double>();
    expect(afterRelease![2], 1);

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    position.dispose();
  });

  testWidgets('超长行：滚动目标钳到行顶安全上沿，行内滚动锚点随实际中心下移', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 大字号 + 极小行距 + 80 个短字强制多行换行，行高远超视口。
    await LyricPreferences.instance.setFontSize(50);
    await LyricPreferences.instance.setLineSpacing(0.8);
    addTearDown(() async {
      await LyricPreferences.instance.setFontSize(
          LyricPreferences.defaultFontSizeForCurrentPlatform);
      await LyricPreferences.instance.setLineSpacing(
          LyricPreferences.defaultLineSpacingForCurrentPlatform);
    });

    final lines = <LyricLine>[
      LyricLine(
        startTime: 0,
        duration: 8000,
        text: List<String>.filled(80, '字').join(),
        words: [
          for (int j = 0; j < 80; j++)
            LyricWord(startTime: j * 100, duration: 100, text: '字'),
        ],
      ),
      LyricLine(startTime: 8000, duration: 1000, text: '尾行'),
    ];
    final position = ValueNotifier<Duration>(const Duration(milliseconds: 1000));
    await tester.pumpWidget(
      MaterialApp(
        home: AppleLyricsView(
          lines: lines,
          currentTimeMs: 1000,
          positionListenable: position,
          isPlaying: true,
        ),
      ),
    );
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    final state = tester.state(find.byType(AppleLyricsView)) as dynamic;
    // 超长行首行顶部应被钳到 24px：targetYForLine 钳制后 = 24 - lineTop(0) = 24
    expect(state.scrollTargetForTest as double,
        closeTo(LyricLayout.tallLineSafeTopPx, 0.5));
    // 行内滚动锚点 = 实际屏幕中心 = 24 + lineHeight/2，远大于名义 180
    final inj = (state.inlineScrollInjectionForTest(0) as List<dynamic>?)?.cast<double>();
    expect(inj, isNotNull);
    expect(inj![1], greaterThan(600 * LyricLayout.alignPosition + 100));

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    position.dispose();
  });
}
