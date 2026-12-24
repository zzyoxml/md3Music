import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 逐字罗马音与间奏占位的几何回归（2026-12-14 真机反馈）。
///
/// 现象：开启逐字罗马音后，间奏三点整体偏下、相邻行间距变大。
/// 根因：音译带挂在行盒底之外，并把整条带高当作额外高度追加到当前行下方；
/// 间奏占位与圆点锚点同样叠加这一项，于是圆点被同量顶下去。
/// 修复后带住进行盒空白、只借用下一行无墨区，额外高度 ≈ 0——本用例钉住
/// 「开关前后间奏占位 / 圆点锚点 / 行距逐值不变」。
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LyricPreferences.instance.reset();
    // 音译带只在罗马音显示模式展开（翻译模式收起）。本文件对比的是
    // 「有/无逐字罗马音」两种几何，故固定在罗马音模式。
    await LyricPreferences.instance.setDisplayMode(LyricDisplayMode.roma);
  });

  tearDown(() => LyricPreferences.instance.reset());

  /// 第 0 行带（或不带）逐字音译；第 1 行在 6.5s 开始，与第 0 行形成间奏窗口
  /// （间隔 4.5s >= LyricLayout.interludeThresholdMs）。
  List<LyricLine> lyrics({required bool withPronunciation}) => <LyricLine>[
        LyricLine(
          startTime: 0,
          duration: 2000,
          text: '花鳥',
          words: <LyricWord>[
            LyricWord(
              startTime: 0,
              duration: 1000,
              text: '花',
              pronunciation: withPronunciation ? 'hana' : '',
            ),
            LyricWord(
              startTime: 1000,
              duration: 1000,
              text: '鳥',
              pronunciation: withPronunciation ? 'tori' : '',
            ),
          ],
        ),
        const LyricLine(startTime: 6500, duration: 2000, text: '第二行'),
      ];

  Future<dynamic> pumpView(
    WidgetTester tester, {
    required bool withPronunciation,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: AppleLyricsView(
              lines: lyrics(withPronunciation: withPronunciation),
              currentTimeMs: 0,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // 把当前行的副行/音译带展开动画推到稳态（进度 → 1），否则让位量按
    // 进度缩放到 0，测到的只是初始帧
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump(const Duration(milliseconds: 800));
    return tester.state(find.byType(AppleLyricsView));
  }

  testWidgets('间奏锚点与行距不随逐字罗马音开关变化', (tester) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dynamic withPron =
        await pumpView(tester, withPronunciation: true);
    final double slotTopOn = withPron.interludeSlotTopForTest(0) as double;
    final double placeholderOn =
        withPron.interludePlaceholderHeightForTest as double;
    final double extraOn = withPron.pronSubHeightForTest(0) as double;
    final double protrusionOn = withPron.pronProtrusionForTest(0) as double;
    final double clearanceOn =
        withPron.interludePronClearanceForTest(0) as double;
    final double lineHeightOn = withPron.lineHeightForTest(0) as double;
    expect(extraOn, lessThan(1.0),
        reason: '默认行距下音译带不应为后续行额外预留高度（行距不被撑大）');
    expect(protrusionOn, greaterThan(1.0),
        reason: '音译带末尾会伸出行盒底一点（可见内容），占位必须让开');

    final dynamic without =
        await pumpView(tester, withPronunciation: false);
    final double slotTopOff = without.interludeSlotTopForTest(0) as double;
    final double placeholderOff =
        without.interludePlaceholderHeightForTest as double;
    final double lineHeightOff = without.lineHeightForTest(0) as double;

    // 占位整体下移「带伸出行盒底的那一截」：于是「带底 → 圆点」的间距恒等于
    // 「关闭逐字音译时行盒底 → 圆点」的间距——圆点既不被罗马音顶住（偏上），
    // 也不会被整条带高整段推下去（偏下）。
    expect(clearanceOn, closeTo(protrusionOn - extraOn, 1e-9),
        reason: '让位量 = 伸出量 − 已进行高的 advance（同一截不重复计）');
    expect(slotTopOn, closeTo(slotTopOff + clearanceOn, 1e-6),
        reason: '占位锚点相对无逐字音译时正好下移让位量');
    expect(placeholderOn, closeTo(placeholderOff, 1e-9),
        reason: '占位行高只由主行高决定，不受音译带影响');
    expect(lineHeightOn, closeTo(lineHeightOff, 1e-9),
        reason: '静态行高不随音译带变化（带只在当前行动画展开）');
  });

  testWidgets('行距偏紧时音译带仍会自占不足的一截（不重叠）', (tester) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 紧行距：行盒只比正文略大，带装不下 → 行高照实补，且不让位量重复计
    await LyricPreferences.instance.setLineSpacing(0.4);
    final dynamic state = await pumpView(tester, withPronunciation: true);
    final double extra = state.pronSubHeightForTest(0) as double;
    final double protrusion = state.pronProtrusionForTest(0) as double;
    final double clearance = state.interludePronClearanceForTest(0) as double;
    expect(extra, greaterThan(0.5),
        reason: '装不下时应补足差额，否则带的可见部分会压到下一行');
    expect(LyricLayout.lineHeight, lessThan(1.5),
        reason: '前置条件：行盒约 1.33em');
    expect(clearance, lessThan(0.5),
        reason: 'advance 已经把伸出量补进行高，占位不再重复下移'
            '（否则同一截被算两遍、圆点又被顶低）');
    expect(extra, closeTo(protrusion, 0.1),
        reason: '紧行距下 advance 与伸出量相等（下一行无墨区吃掉全部）');
    expect(state.interludeSlotTopForTest(0), greaterThan(0),
        reason: '前置条件：间奏锚点可计算');
  });
}
