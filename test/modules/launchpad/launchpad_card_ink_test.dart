import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:md3music/modules/launchpad/launchpad_page.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/widgets/ink/long_press_ripple.dart';

/// LaunchPad 卡片按压反馈的回归测试（2026-11-25 由自绘扭曲波改为 MD3 ink，
/// 同日后半段再把 ink 扩散节奏拉长到长按总时长，让波纹读作进度条）：
///
/// 历史缺陷：旧实现按下时往**根 Overlay** 插一层铺满全屏的 `CustomPaint`，
/// `RenderCustomPaint.hitTestSelf` 在 painter 未覆写 `hitTest` 时默认 true →
/// 全屏吞触摸。点击"已固定"板块走切 tab，`ResponsiveShell` 的 `IndexedStack`
/// 会关掉被切走 tab 的 `TickerMode`，回缩动画的 ticker 静音、永远到不了
/// `dismissed`，撤层永不执行 → 新页面"看得见、点不动"。
///
/// 现行契约：
/// 1. 卡片是 `Material` → `Listener` → `InkWell`，**不产生任何覆盖层**；
/// 2. 水波纹就是长按进度：扩散总时长 = 长按总时长（[kLongPressRippleTotal]），
///    铺满的那一刻动作落地；
/// 3. 单击只是波纹快速收尾，**不留长尾**、不触发长按动作；
/// 4. 长按中途松手 → 动作不触发；
/// 5. 切走 tab 后不得有残留触摸拦截层。
///
/// 时间推进一律用**小步长多次 pump**：本机 flutter_test 里「活跃手势 +
/// 单发大 pump」不会推进 AnimationController（假时钟与手势的已知交互，
/// 对照实验验证过），小步长则稳定推进。
void main() {
  /// 按住 [ms] 毫秒：小步长泵推进模拟时间（每步 25ms）。
  Future<void> holdFor(WidgetTester tester, int ms) async {
    for (var i = 0; i < (ms / 25).ceil(); i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  Widget buildPage(LaunchPadPage page) => MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => TabConfigProvider()),
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ],
        child: MaterialApp(
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
            scaffoldBackgroundColor: Colors.blueGrey.shade100,
          ),
          home: page,
        ),
      );

  // 卡片根是 Material，其直接子恒为 Listener（只监听抬手/取消），再下一层是
  // 承载 ink 的 InkWell。finder 不预设颜色，两种配色模式通用。
  Finder cards() => find.byWidgetPredicate(
        (w) => w is Material && w.child is Listener,
      );

  testWidgets('卡片用 InkWell 承载按压反馈，不往 Overlay 插全屏层', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildPage(LaunchPadPage(
      onTabSelected: (_) {},
      onTabEnabled: (_) {},
      onTabUnpinned: (_) {},
      onTabOpened: (_) {},
    )));
    await tester.pumpAndSettle();

    expect(cards(), findsWidgets);
    // 每张卡片内部都有 InkWell（水波纹宿主）。
    expect(
      find.descendant(of: cards().first, matching: find.byType(InkWell)),
      findsOneWidget,
    );

    // 按下 → 抬手：全程不新增任何 CustomPaint（旧实现会在根 Overlay 挂一层）。
    final baseline =
        tester.widgetList<CustomPaint>(find.byType(CustomPaint)).length;
    final gesture = await tester.startGesture(tester.getCenter(cards().first));
    await holdFor(tester, 75);
    expect(
      tester.widgetList<CustomPaint>(find.byType(CustomPaint)).length,
      baseline,
      reason: '按压反馈改走 Material ink，不应再出现自绘浮层',
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      tester.widgetList<CustomPaint>(find.byType(CustomPaint)).length,
      baseline,
    );
  });

  testWidgets('单击分流：已固定 → onTabSelected，未固定 → onTabOpened', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final selected = <String>[];
    final opened = <String>[];
    final enabled = <String>[];
    final unpinned = <String>[];

    await tester.pumpWidget(buildPage(LaunchPadPage(
      onTabSelected: selected.add,
      onTabEnabled: enabled.add,
      onTabUnpinned: unpinned.add,
      onTabOpened: opened.add,
    )));
    await tester.pumpAndSettle();

    // 「已固定」分区的卡片（默认可见 tab：发现 / 收藏 / 本地音乐 —— LaunchPad
    // 与「我的」在页面里被排除）：点击切换主 tab。
    final pinnedCard = find.ancestor(
      of: find.text('发现'),
      matching: cards(),
    );
    expect(pinnedCard, findsOneWidget);
    await tester.tap(pinnedCard);
    await tester.pumpAndSettle();
    expect(selected, hasLength(1));
    expect(selected.single, isNotEmpty);
    expect(opened, isEmpty, reason: '已固定板块不应走「打开为页面」');

    // 「未固定」分区的卡片：点击 push 页面。
    final unpinnedCard = cards().first;
    await tester.tap(unpinnedCard);
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
    expect(selected, hasLength(1), reason: '未固定板块不应切主 tab');

    // —— 按住仅 300ms 就松手：长按动作不触发 ——
    final gesture = await tester.startGesture(tester.getCenter(unpinnedCard));
    await holdFor(tester, 300);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(enabled, isEmpty);
    expect(unpinned, isEmpty);
  });

  testWidgets('长按约 2s 走完全程并触发动作', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final enabled = <String>[];

    await tester.pumpWidget(buildPage(LaunchPadPage(
      onTabSelected: (_) {},
      onTabEnabled: enabled.add,
      onTabUnpinned: (_) {},
      onTabOpened: (_) {},
    )));
    await tester.pumpAndSettle();

    final gesture = await tester.startGesture(tester.getCenter(cards().first));

    // —— 走完全程：长按识别（约 500ms）+ 父级定时器（1500ms）= 总计约 2s ——
    await holdFor(tester, 2100);
    await gesture.up();

    // —— 断言：动作已触发（隐藏 tab 被启用，id 必非空）——
    expect(enabled, hasLength(1));
    expect(enabled.single, isNotEmpty);

    await tester.pumpAndSettle();
  });

  testWidgets('切走 tab 后没有残留的触摸拦截层（历史卡死缺陷回归）', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 模拟壳层：IndexedStack 保活 + 逐 tab 的 TickerMode 门控（与
    // ResponsiveShell 实际结构同源）。第 2 页放一个探针按钮。
    var tab = 0;
    var probeTaps = 0;
    late StateSetter setHostState;

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => TabConfigProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        ),
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return IndexedStack(
              index: tab,
              children: [
                TickerMode(
                  enabled: tab == 0,
                  child: LaunchPadPage(
                    onTabSelected: (_) {},
                    onTabEnabled: (_) {},
                    onTabUnpinned: (_) {},
                    onTabOpened: (_) {},
                  ),
                ),
                TickerMode(
                  enabled: tab == 1,
                  child: Scaffold(
                    body: Center(
                      child: ElevatedButton(
                        onPressed: () => probeTaps++,
                        child: const Text('probe'),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // 按下卡片后立刻切 tab —— 复现「已固定板块 → onTabSelected → 切 tab」，
    // 旧实现在这一刻把回缩 ticker 静音，全屏 CustomPaint 永久残留。
    final gesture = await tester.startGesture(tester.getCenter(cards().first));
    await holdFor(tester, 75);
    setHostState(() => tab = 1);
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();

    // —— 关键断言：新页面必须真的收得到触摸 ——
    await tester.tap(find.text('probe'));
    await tester.pumpAndSettle();
    expect(probeTaps, 1,
        reason: '切 tab 后若仍有全屏浮层拦截，探针收不到点击（历史缺陷）');
  });

  testWidgets('切走 tab 后长按定时器不越界执行', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final enabled = <String>[];
    final unpinned = <String>[];
    var tab = 0;
    late StateSetter setHostState;

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => TabConfigProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        ),
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return IndexedStack(
              index: tab,
              children: [
                TickerMode(
                  enabled: tab == 0,
                  child: LaunchPadPage(
                    onTabSelected: (_) {},
                    onTabEnabled: enabled.add,
                    onTabUnpinned: unpinned.add,
                    onTabOpened: (_) {},
                  ),
                ),
                const TickerMode(
                  enabled: true,
                  child: Scaffold(body: SizedBox.expand()),
                ),
              ],
            );
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // 长按已识别后立刻切走，再推进超过 1500ms 的定时器时长。
    final gesture = await tester.startGesture(tester.getCenter(cards().first));
    await holdFor(tester, 700);
    setHostState(() => tab = 1);
    await holdFor(tester, 2500);
    await gesture.up();
    await tester.pumpAndSettle();

    expect(enabled, isEmpty,
        reason: '不可见页面的长按定时器到点不得执行「启用并切换」');
    expect(unpinned, isEmpty,
        reason: '不可见页面的长按定时器到点不得执行「取消固定」');
  });

  testWidgets('卡片必须用长按进度波纹，而不是主题默认的瞬时扩散', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildPage(LaunchPadPage(
      onTabSelected: (_) {},
      onTabEnabled: (_) {},
      onTabUnpinned: (_) {},
      onTabOpened: (_) {},
    )));
    await tester.pumpAndSettle();

    final inkWell = tester.widget<InkWell>(
      find.descendant(of: cards().first, matching: find.byType(InkWell)).first,
    );
    // 丢了这层接线，波纹会退回主题的 InkSparkle（225ms 内扩散完），
    // 长按全程看不到任何进度 —— 本用例锁住这条语义。
    expect(
      inkWell.splashFactory,
      isA<LongPressRippleFactory>(),
      reason: '长按进度完全由这层 splashFactory 承担，不能回退到主题默认',
    );
    expect((inkWell.splashFactory! as LongPressRippleFactory).growDuration,
        kLongPressRippleTotal);
  });

  testWidgets('长按进度：未按满不动作，按满 2s 恰好动作一次', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final enabled = <String>[];
    final unpinned = <String>[];

    await tester.pumpWidget(buildPage(LaunchPadPage(
      onTabSelected: (_) {},
      onTabEnabled: enabled.add,
      onTabUnpinned: unpinned.add,
      onTabOpened: (_) {},
    )));
    await tester.pumpAndSettle();

    // —— 按 1200ms 就松手：波纹还没铺满，动作必须没发生 ——
    var gesture = await tester.startGesture(tester.getCenter(cards().first));
    await holdFor(tester, 1200);
    expect(enabled, isEmpty, reason: '波纹未铺满就松手，不应执行动作');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(enabled, isEmpty);

    // —— 按满 2100ms（≥ 2s 总时长）：波纹铺满，动作落地且只一次 ——
    gesture = await tester.startGesture(tester.getCenter(cards().first));
    await holdFor(tester, 2100);
    expect(enabled, hasLength(1), reason: '波纹铺满的那一刻动作应已落地');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(enabled, hasLength(1), reason: '松手不得重复触发');
    expect(unpinned, isEmpty);
  });

  testWidgets('单击后波纹快速收尾，不留下持续扩散的长尾', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final opened = <String>[];

    await tester.pumpWidget(buildPage(LaunchPadPage(
      onTabSelected: (_) {},
      onTabEnabled: (_) {},
      onTabUnpinned: (_) {},
      onTabOpened: opened.add,
    )));
    await tester.pumpAndSettle();

    await tester.tap(cards().first);
    // pumpAndSettle 超时会直接失败：若单击后波纹仍按 2s 在扩散，
    // 这里就会挂着等满整段动画。
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(opened, hasLength(1));
    // 单击落定后不应再有任何在跑的动画（长尾会让 settle 永远等不到）。
    expect(tester.binding.hasScheduledFrame, isFalse,
        reason: '单击后波纹必须已收尾，不能留下仍在扩散的圈');
  });

  testWidgets('长按不再触发系统震动', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 拦截平台通道，记录 HapticFeedback.vibrate 的调用。
    final haptics = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final enabled = <String>[];
    await tester.pumpWidget(buildPage(LaunchPadPage(
      onTabSelected: (_) {},
      onTabEnabled: enabled.add,
      onTabUnpinned: (_) {},
      onTabOpened: (_) {},
    )));
    await tester.pumpAndSettle();
    haptics.clear();

    final gesture = await tester.startGesture(tester.getCenter(cards().first));
    await holdFor(tester, 2100);
    await gesture.up();
    await tester.pumpAndSettle();

    // 动作照常触发，但长按识别点（约 500ms）不得再震动。
    expect(enabled, hasLength(1));
    expect(haptics, isEmpty,
        reason: 'InkWell 的 enableFeedback 会调 Feedback.forLongPress → '
            'HapticFeedback.vibrate；卡片必须关掉它');
  });

  testWidgets('长按识别点不打断波纹扩散（半径必须继续增长）', (tester) async {
    // 真判据是「波纹半径在长按识别点之后还在长大」，而不是回调序：
    // 只断言 cancel 被调用过，撤回修复后照样通过，等于没测。
    //
    // 必须走**真实卡片**（`LaunchPadPage`），因为波纹靠卡片维护的
    // `kLaunchPadCardPressed` 区分「长按识别」与「真的松手」；
    // 裸 InkWell 没有这层信息，测不到真实路径。
    final radii = <double>[];
    probeLongPressRippleRadii = radii.add;
    addTearDown(() => probeLongPressRippleRadii = null);

    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildPage(LaunchPadPage(
      onTabSelected: (_) {},
      onTabEnabled: (_) {},
      onTabUnpinned: (_) {},
      onTabOpened: (_) {},
    )));
    await tester.pumpAndSettle();

    final gesture = await tester.startGesture(tester.getCenter(cards().first));
    await holdFor(tester, 2200);
    await gesture.up();
    await tester.pumpAndSettle();

    expect(radii.length, greaterThan(10), reason: '应记录了多帧半径');
    // 长按阈值 500ms 落在 2000ms 总长的 1/4 处：取该点之后的样本，
    // 要求半径仍在继续增长。
    final int quarter = radii.length ~/ 4;
    final double nearLongPress = radii[quarter];
    final double maxRadius = radii.reduce((a, b) => a > b ? a : b);
    expect(maxRadius, greaterThan(nearLongPress + 5.0),
        reason: '长按识别（tap 判负 → splash.cancel()）之后波纹必须继续扩散；'
            '若 cancel 把扩散停住，半径会凝结在识别点不再变化');

    // 波纹必须真的铺到接近满格（而不是在半途停住）。
    // 满格半径 = 卡片对角线的一半（与实现的 `_resolveTargetRadius` 同式），
    // 所以这里量真实卡片矩形，不能拿估算值。取 85% 作为「确实走完」的下限。
    final Rect cardRect = tester.getRect(cards().first);
    final double fullRadius =
        math.sqrt(cardRect.width * cardRect.width +
                cardRect.height * cardRect.height) /
            2;
    expect(maxRadius, greaterThan(fullRadius * 0.85),
        reason: '波纹要铺满卡片才算走完进度（满格半径 ${fullRadius.toStringAsFixed(1)}）；'
            '长按识别点若把扩散停住，半径会明显小于此值');
  });

  testWidgets('松手后波纹立即回缩，不再继续外扩', (tester) async {
    // 回归的是真机反馈：「松手了水波纹还在继续外扩」。
    //
    // 成因：长按识别时 ink 宿主会把 `_currentSplash` 置空，松手时**不会再**
    // 回调 splash.cancel()，于是没人叫停，波纹一路跑满 2s。修法是波纹自己
    // 监听 `kLaunchPadCardPressed`，指针一抬就 animateBack 回缩。
    final radii = <double>[];
    probeLongPressRippleRadii = radii.add;
    addTearDown(() => probeLongPressRippleRadii = null);

    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final unpinned = <String>[];
    await tester.pumpWidget(buildPage(LaunchPadPage(
      onTabSelected: (_) {},
      onTabEnabled: (_) {},
      onTabUnpinned: unpinned.add,
      onTabOpened: (_) {},
    )));
    await tester.pumpAndSettle();

    // 长按已固定卡片到 900ms：已过 500ms 识别点，但还没到 2s 动作点。
    final pinned = find.ancestor(of: find.text('发现'), matching: cards());
    final gesture = await tester.startGesture(tester.getCenter(pinned));
    await holdFor(tester, 900);
    final double atRelease = radii.last;

    await gesture.up();
    // 松手后推进 400ms（远超 180ms 回缩时长），记录半径走向。
    final afterRelease = <double>[];
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      if (radii.isNotEmpty) afterRelease.add(radii.last);
    }
    await tester.pumpAndSettle();

    expect(afterRelease, isNotEmpty);
    final double peakAfterRelease =
        afterRelease.reduce((a, b) => a > b ? a : b);
    // 1) 不得继续外扩：松手后的最大值不能超过松手瞬间。
    expect(peakAfterRelease, lessThanOrEqualTo(atRelease + 0.5),
        reason: '松手后波纹不得继续外扩');
    // 2) 必须明显回缩：末端半径应远小于松手瞬间。
    expect(afterRelease.last, lessThan(atRelease * 0.5),
        reason: '松手后波纹要快速回缩到触点附近，而不是停在原地淡出');
    // 3) 未满 2s 松手，动作不触发。
    expect(unpinned, isEmpty, reason: '900ms 松手不该执行固定动作');
  });
}
