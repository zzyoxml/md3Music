/// P1-6 视图级「静止帧零工作」回归护栏。
///
/// 钉住三条性能契约（对齐 LyricKt 的 FrameWorkCounters 断言思路）：
/// 1. 非逐字歌词画面收敛后，几何重算与模糊烘焙不再增长；
/// 2. 静止期间点击类操作不产生几何重算；
/// 3. 计数器默认关闭（null）时视图行为不变。
library;

import 'frame_work_counter_cases.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/controllers/lyric_frame_work_counters.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 无逐字时间戳行（LRC 逐行）：画面收敛后 Ticker 会停，适合验证静止帧。
  final lines = <LyricLine>[
    for (int i = 0; i < 20; i++)
      LyricLine(startTime: i * 4000, duration: 4000, text: '第 $i 行歌词'),
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LyricPreferences.instance.reset();
    await LyricPreferences.instance.setEcoMode(false);
  });

  tearDown(() async {
    await LyricPreferences.instance.reset();
    AppleLyricsView.timelineTracing = false;
  });

  Future<dynamic> mount(WidgetTester tester, LyricFrameWorkCounters? counters) async {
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
              currentTimeMs: 8000,
              isPlaying: false,
            ),
          ),
        ),
      ),
    );
    final dynamic state = tester.state(find.byType(AppleLyricsView));
    state.frameWorkCounters = counters;
    return state;
  }

  testWidgets('画面收敛后：几何重算与模糊烘焙不再增长', (tester) async {
    final counters = LyricFrameWorkCounters();
    final state = await mount(tester, counters);

    // 先泵若干帧让布局/模糊/弹簧全部收敛
    for (int i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    final LyricFrameWorkSnapshot before =
        state.frameWorkSnapshotForTest() as LyricFrameWorkSnapshot;

    // 再泵 60 帧（约 1s）：静止画面不应产生新的几何重算 / 模糊烘焙
    for (int i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final LyricFrameWorkSnapshot after =
        state.frameWorkSnapshotForTest() as LyricFrameWorkSnapshot;

    expect(
      after.geometryRecomputes - before.geometryRecomputes,
      0,
      reason: '静止帧不得重算行高几何（只应在字号/视口/歌词变化时增长）',
    );
    expect(
      after.blurBakes - before.blurBakes,
      0,
      reason: '静止帧不得重新烘焙模糊图',
    );
    expect(
      after.geometryCacheHits,
      greaterThan(0),
      reason: '前置：几何查询应走缓存命中路径',
    );
  });

  testWidgets('静止期间点击不触发几何重算', (tester) async {
    final counters = LyricFrameWorkCounters();
    final state = await mount(tester, counters);
    for (int i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final int before =
        (state.frameWorkSnapshotForTest() as LyricFrameWorkSnapshot)
            .geometryRecomputes;

    // 点击视口中部（命中测试会运行，但几何不应重算）
    await tester.tapAt(const Offset(250, 400));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    final LyricFrameWorkSnapshot after =
        state.frameWorkSnapshotForTest() as LyricFrameWorkSnapshot;
    expect(after.hitTestScans, greaterThan(0), reason: '前置：点击应触发命中测试');
    expect(
      after.geometryRecomputes - before,
      0,
      reason: '点击跳转不得触发行高几何重算（应有预布局量上限）',
    );

    // 收尾：让模糊烘焙 Timer 自然停止，避免测试框架报「Timer 仍挂起」
    for (int i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  });

  testWidgets('计数器未开启（null）时视图正常工作', (tester) async {
    await mount(tester, null);
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(AppleLyricsView), findsOneWidget);
  });

  testWidgets('Timeline 埋点开关默认关闭，开启后不影响渲染', (tester) async {
    expect(AppleLyricsView.timelineTracing, isFalse,
        reason: 'Timeline 埋点默认必须关闭（避免污染时间线与微小开销）');
    AppleLyricsView.timelineTracing = true;
    final counters = LyricFrameWorkCounters();
    final state = await mount(tester, counters);
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      (state.frameWorkSnapshotForTest() as LyricFrameWorkSnapshot).frames,
      greaterThan(0),
      reason: '前置：应产生若干帧',
    );
    expect(find.byType(AppleLyricsView), findsOneWidget);
  });

  registerFrameWorkCounterTests();
}
