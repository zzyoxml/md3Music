import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 逐字音译带不进静态几何：非当前行不占位，行距保持紧凑。
///
/// 真机反馈「非当前行的逐字罗马音仍占位，导致行间距扩大」：修复前音译带
/// 高度写入 _lineHeights（静态几何），所有行都预留。修复后静态几何恒按纯主行
/// 测量，带高只在当前行（渲染焦点）随展开进度动画叠加——与翻译副行同款模型。
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LyricPreferences.instance.reset();
    // 音译带只在「罗马音」显示模式下展开（翻译模式收起，避免译文与音译
    // 同时显示）。本文件钉的是带的几何，故显式声明罗马音模式。
    await LyricPreferences.instance.setDisplayMode(LyricDisplayMode.roma);
  });

  testWidgets('非当前行音译带不占位：静态行高不随开关变化', (tester) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final lines = <LyricLine>[
      LyricLine(
        startTime: 0,
        duration: 4000,
        text: '花鳥',
        words: const [
          LyricWord(startTime: 0, duration: 2000, text: '花', pronunciation: 'hana'),
          LyricWord(startTime: 2000, duration: 2000, text: '鳥', pronunciation: 'tori'),
        ],
      ),
      const LyricLine(startTime: 4000, duration: 2000, text: '第二行'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: AppleLyricsView(lines: lines, currentTimeMs: 0),
          ),
        ),
      ),
    );
    await tester.pump();

    final state = tester.state(find.byType(AppleLyricsView)) as dynamic;
    final double band =
        LyricRubyLayout.pronunciationBandHeightForLine(lines[0], 40);
    expect(band, greaterThan(0));

    // 静态行高不含带高（第 0、1 行都不预留）
    final double h0 = state.lineHeightForTest(0);
    final double h1 = state.lineHeightForTest(1);
    expect(
      h0,
      lessThan(40 * LyricLayout.lineHeight + band),
      reason: '静态行高必须不含音译带预留',
    );
    // 带住进正文行盒自带的空白 + 借用下一行行盒顶部的无墨区：默认行距下
    // 额外预留为 0（这正是「开启逐字罗马音后行距偏大 / 间奏点偏下」的修复口径）。
    final double onExtra = state.pronSubHeightForTest(0) as double;
    expect(
      onExtra,
      lessThan(1.0),
      reason: '默认行距下音译带不应为后续行额外预留高度',
    );
    // 关闭总开关：静态行高与额外预留必须**逐值不变**（非当前行不占位 + 预算
    // 保留、高度随进度动画收起——渲染器不读 showTranslation 短路）。
    await LyricPreferences.instance.setShowTranslation(false);
    await tester.pump();
    expect(state.lineHeightForTest(0), closeTo(h0, 0.01));
    expect(state.lineHeightForTest(1), closeTo(h1, 0.01));
    expect(
      state.pronSubHeightForTest(0),
      closeTo(onExtra, 1e-9),
      reason: '关闭后带高预算保留（高度随进度动画收起，不瞬间塌缩）',
    );

    // 重开：静态行高仍不变，额外预留恢复
    await LyricPreferences.instance.setShowTranslation(true);
    await tester.pump();
    expect(state.lineHeightForTest(0), closeTo(h0, 0.01));
    expect(state.lineHeightForTest(1), closeTo(h1, 0.01));
    expect(
      state.pronSubHeightForTest(0),
      closeTo(onExtra, 1e-9),
      reason: '重开后带高预算恢复',
    );
  });

  testWidgets('关闭开关：音译带平滑收起（有动画）且与打开同速', (tester) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final lines = <LyricLine>[
      LyricLine(
        startTime: 0,
        duration: 4000,
        text: '花鳥',
        words: const [
          LyricWord(startTime: 0, duration: 2000, text: '花', pronunciation: 'hana'),
          LyricWord(startTime: 2000, duration: 2000, text: '鳥', pronunciation: 'tori'),
        ],
      ),
      const LyricLine(startTime: 4000, duration: 2000, text: '第二行'),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: AppleLyricsView(lines: lines, currentTimeMs: 0),
          ),
        ),
      ),
    );
    // 让目标收敛到 1（当前行展开）
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final state = tester.state(find.byType(AppleLyricsView)) as dynamic;
    expect(
      state.pronProgressForTest(0),
      greaterThan(0.99),
      reason: '当前行音译带应已展开',
    );
    final double startProgress = state.pronProgressForTest(0);

    // 关闭开关：目标 0 —— 收起必须有动画（2 帧后应已开始衰减，不得直接消失）
    await LyricPreferences.instance.setShowTranslation(false);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    final double midProgress = state.pronProgressForTest(0);
    expect(
      midProgress,
      lessThan(startProgress),
      reason: '收起已开始衰减（有动画，不得直接消失）',
    );

    // 快速档：远短于副行的 400ms —— 足够多帧内必须收敛到 0
    //（帧推进依赖墙钟节奏，多泵一些帧保证收敛）
    for (int i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      state.pronProgressForTest(0),
      lessThan(0.001),
      reason: '与副行同速档（400ms）内应收起到 0',
    );
  });

  testWidgets('自动切行：逐字罗马音带逐帧收起与展开', (tester) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 长音译强制断成多条带行（真机「带自动换行时没有收起动画」场景）。
    final String longPron = 'hana ' * 20;
    final lines = <LyricLine>[
      LyricLine(
        startTime: 0,
        duration: 1000,
        text: '第一行',
        words: [
          LyricWord(startTime: 0, duration: 1000, text: '第一行', pronunciation: longPron),
        ],
      ),
      LyricLine(
        startTime: 1000,
        duration: 1000,
        text: '第二行',
        words: [
          LyricWord(startTime: 1000, duration: 1000, text: '第二行', pronunciation: longPron),
        ],
      ),
    ];

    // 时间经 positionListenable 注入（静态 currentTimeMs 不随 didUpdateWidget
    // 更新权威时间）；isPlaying 保证 Ticker 持续产帧推进逐行进度。
    final pos = ValueNotifier<Duration>(Duration.zero);
    addTearDown(pos.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: AppleLyricsView(
              lines: lines,
              currentTimeMs: 0,
              isPlaying: true,
              forceDarkBackground: true,
              accentColor: const Color(0xFF3366CC),
              positionListenable: pos,
            ),
          ),
        ),
      ),
    );
    // 当前行 0 收敛到展开。
    for (int i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final state = tester.state(find.byType(AppleLyricsView)) as dynamic;
    expect(state.pronProgressForTest(0), greaterThan(0.99));

    // 自动切到第 1 行：经 notifier 推进权威时间，走真实切行链路。
    pos.value = const Duration(milliseconds: 1100);
    // 切行后首帧：旧行带仍接近全展开，未直接消失。
    await tester.pump(const Duration(milliseconds: 16));
    final double outgoingStart = state.pronProgressForTest(0);
    final double incomingStart = state.pronProgressForTest(1);
    expect(outgoingStart, greaterThan(0.5),
        reason: '切行首帧旧行罗马音带不得直接消失');
    expect(incomingStart, lessThan(0.5),
        reason: '切行首帧新行罗马音带不得瞬间展开');

    // 过渡中段：旧行单调收起、新行单调展开（多帧可见动画，而非一帧吸附）。
    final List<double> outgoingFrames = <double>[];
    final List<double> incomingFrames = <double>[];
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      outgoingFrames.add(state.pronProgressForTest(0));
      incomingFrames.add(state.pronProgressForTest(1));
    }
    for (int i = 1; i < outgoingFrames.length; i++) {
      expect(outgoingFrames[i], lessThanOrEqualTo(outgoingFrames[i - 1]),
          reason: '旧行罗马音带必须单调收起（有收起动画）');
      expect(incomingFrames[i], greaterThanOrEqualTo(incomingFrames[i - 1]),
          reason: '新行罗马音带必须单调展开（有展开动画）');
    }
    expect(outgoingFrames.last, lessThan(outgoingStart),
        reason: '旧行罗马音带确实在收起');
    expect(incomingFrames.last, greaterThan(incomingStart),
        reason: '新行罗马音带确实在展开');
  });
}
