import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/selection/lyric_selection_state.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_aux_scope.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// AppleLyricsView 长按选择模式 widget 测试
///
/// 覆盖：长按进入选择模式、拖动扩展选中区间、点按切换选中、
/// 切歌（lines 变化）自动退出。复制/操作栏见 Task 5（同文件追加）。
void main() {
  final lines = <LyricLine>[
    for (int i = 0; i < 12; i++)
      LyricLine(startTime: i * 1000, duration: 1000, text: '第${i + 1}行歌词'),
  ];

  /// 泵出 400x600 的歌词视图并等首次定位收敛（initState 即启动驱动源，
  /// eco Timer / Ticker 都由 pump 的 fake time 推进，isPlaying=false 也可）。
  Future<void> pumpView(
    WidgetTester tester, {
    List<LyricLine> testLines = const [],
    bool doubleTapToJump = false,
    ValueChanged<List<LyricLine>>? onShareSelection,
    int currentTimeMs = 0,
    bool isPlaying = false,
    ValueListenable<Duration>? positionListenable,
  }) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 400,
              height: 600,
              child: AppleLyricsView(
                lines: testLines.isEmpty ? lines : testLines,
                currentTimeMs: currentTimeMs,
                isPlaying: isPlaying,
                positionListenable: positionListenable,
                doubleTapToJump: doubleTapToJump,
                onShareSelection: onShareSelection,
              ),
            ),
          ),
        ),
      ),
    );
    // 等弹簧首次定位收敛（当前行 0 的中心停在 35% 视口高度处）
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  /// 当前行（行 0）中心：初始定位后落在视口 35% 高度处（与字号无关，
  /// 恒命中行 0，长按/点按定位都用它，避免依赖具体行高）
  Offset lineZeroCenter(WidgetTester tester) {
    final viewTop = tester.getTopLeft(find.byType(AppleLyricsView)).dy;
    return Offset(
      tester.getCenter(find.byType(AppleLyricsView)).dx,
      viewTop + 600 * 0.35,
    );
  }

  LyricSelectionState selectionOf(WidgetTester tester) =>
      (tester.state(find.byType(AppleLyricsView)) as dynamic)
          .selectionStateForTest as LyricSelectionState;

  testWidgets('长按歌词行进入选择模式并选中该行', (tester) async {
    await pumpView(tester);
    expect(selectionOf(tester).isActive, isFalse);

    await tester.longPressAt(lineZeroCenter(tester));
    await tester.pump(const Duration(milliseconds: 16));

    final s = selectionOf(tester);
    expect(s.isActive, isTrue, reason: '长按应进入选择模式');
    expect(s.anchorIndex, 0);
    expect(s.selected, {0});

    // AppHaptics 每次触感挂一个 300ms watchdog Timer，测试结束前必须让它
    // 触发，否则 flutter_test 报 pending Timer（同 apple_lyrics_view_test 惯例）。
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('长按拖动向下扩展连续选中区间', (tester) async {
    await pumpView(tester);
    final start = lineZeroCenter(tester);

    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600)); // 超过长按时限
    await gesture.moveBy(const Offset(0, 70));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 16));

    final s = selectionOf(tester);
    expect(s.isActive, isTrue);
    expect(s.anchorIndex, 0);
    expect(s.selected.contains(0), isTrue);
    expect(s.selected.length, greaterThan(1),
        reason: '下拖 70px 应至少跨过 1 行，选中连续区间');

    // AppHaptics 300ms watchdog Timer 触发后再结束，避免 pending Timer 断言。
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('选择模式下点按切换单行选中', (tester) async {
    await pumpView(tester);
    await tester.longPressAt(lineZeroCenter(tester));
    await tester.pump(const Duration(milliseconds: 16));
    final before = selectionOf(tester).selected.length; // 行 0，=1

    // 点按行 0 中心下方 110px：测试环境行高 76.8、行 0 顶部约在中心上方
    // 约 10px 处，64px 仍落在行 0 内（会把行 0 移出选择）；110px 必越过
    // 行 0 底部落到下一个未选中行，且两次点按落同一行。
    final center = lineZeroCenter(tester);
    await tester.tapAt(Offset(center.dx, center.dy + 110));
    await tester.pump(const Duration(milliseconds: 16));
    expect(selectionOf(tester).selected.length, before + 1,
        reason: '点按未选中行应加入选择');

    await tester.tapAt(Offset(center.dx, center.dy + 110));
    await tester.pump(const Duration(milliseconds: 16));
    expect(selectionOf(tester).selected.length, before,
        reason: '再次点按同一行应移出选择');

    // AppHaptics 300ms watchdog Timer 触发后再结束，避免 pending Timer 断言。
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('切歌（lines 引用变化）自动退出选择模式', (tester) async {
    await pumpView(tester);
    await tester.longPressAt(lineZeroCenter(tester));
    await tester.pump(const Duration(milliseconds: 16));
    expect(selectionOf(tester).isActive, isTrue);

    await pumpView(
      tester,
      testLines: [
        ...lines,
        const LyricLine(startTime: 12000, duration: 1000, text: '新行'),
      ],
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(selectionOf(tester).isActive, isFalse, reason: '切歌应退出选择模式');
  });

  group('选择模式渲染与边缘滚动', () {
    testWidgets('进入选择模式后行块层渲染不崩溃', (tester) async {
      await pumpView(tester);
      // 长按行 0（恒命中）进入选择模式
      await tester.longPressAt(lineZeroCenter(tester));
      await tester.pump(const Duration(milliseconds: 16));
      // 行块 painter 渲染若干帧不抛异常
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
      expect(selectionOf(tester).isActive, isTrue);

      // AppHaptics 300ms watchdog Timer 与行块过渡 Timer 触发后再结束，
      // 避免 pending Timer 断言（同上方既有用例惯例）。
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('点按切换选中后过渡渲染不崩溃', (tester) async {
      await pumpView(tester);
      await tester.longPressAt(lineZeroCenter(tester));
      await tester.pump(const Duration(milliseconds: 16));
      // 点按另一行（toggle 加入选择）→ 触发 220ms 填充过渡，渲染若干帧
      // （+110 必越过行 0 底部落到下一个未选中行，口径同上方既有用例）
      final center = lineZeroCenter(tester);
      await tester.tapAt(Offset(center.dx, center.dy + 110));
      for (int i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
      expect(selectionOf(tester).selected.length, 2);
    });

    testWidgets('双击跳转开启时选择模式点按仍可 toggle 选中', (tester) async {
      // 回归：双击跳转设置曾把单击吞掉（onTap* 未注册），真机上表现为
      // "点击不选择"。选择模式下必须动态注册 onTap* 并暂停双击识别。
      await pumpView(tester, doubleTapToJump: true);
      await tester.longPressAt(lineZeroCenter(tester));
      await tester.pump(const Duration(milliseconds: 16));
      expect(selectionOf(tester).isActive, isTrue);

      final center = lineZeroCenter(tester);
      await tester.tapAt(Offset(center.dx, center.dy + 110));
      await tester.pump(const Duration(milliseconds: 400));
      expect(selectionOf(tester).selected.length, 2,
          reason: '双击跳转开启时单击仍应加入选择');
    });

    test('selectionEdgeScrollDelta 边缘带速度曲线', () {
      // 非法视口
      expect(AppleLyricsView.selectionEdgeScrollDelta(10, 0), 0);
      // 视口内非边缘带
      expect(AppleLyricsView.selectionEdgeScrollDelta(300, 600), 0);
      // 顶部边缘带：越贴边越快，方向为正（看前面的行）
      final top = AppleLyricsView.selectionEdgeScrollDelta(0, 600);
      expect(top, greaterThan(0));
      expect(AppleLyricsView.selectionEdgeScrollDelta(60, 600), lessThan(top));
      // 底部边缘带：方向为负（看后面的行）
      expect(AppleLyricsView.selectionEdgeScrollDelta(599, 600), lessThan(0));
    });
  });

  group('选择模式操作栏与复制', () {
    String? clipboardText;
    String? toastText;

    /// 捕获剪贴板与 Toast（测试环境无插件实现，channel 名以 pubspec.lock
    /// 中 fluttertoast 版本为准，'PonnamKarthik/fluttertoast' 为该插件长期命名）
    void mockClipboardAndToast(WidgetTester tester) {
      clipboardText = null;
      toastText = null;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('PonnamKarthik/fluttertoast'),
        (call) async {
          if (call.method == 'showToast') {
            toastText = (call.arguments as Map)['msg'] as String?;
          }
          return true;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('PonnamKarthik/fluttertoast'),
          null,
        );
      });
    }

    /// 泵出视图并长按行 0 进入选择模式
    Future<void> pumpAndSelect(WidgetTester tester) async {
      await pumpView(tester);
      mockClipboardAndToast(tester);
      await tester.longPressAt(lineZeroCenter(tester));
      await tester.pump(const Duration(milliseconds: 16));
    }

    testWidgets('顶栏显示已选择行数与字数计数', (tester) async {
      await pumpAndSelect(tester);
      expect(find.text('已选择 1 行'), findsOneWidget);
      expect(find.textContaining('个字符'), findsOneWidget);

      // AppHaptics 300ms watchdog Timer 触发后再结束，避免 pending Timer
      // 断言（同上方既有用例惯例）。
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('复制歌词写入剪贴板并退出选择模式', (tester) async {
      await pumpAndSelect(tester);

      await tester.tap(find.text('复制歌词'));
      await tester.pump(const Duration(milliseconds: 16));

      expect(clipboardText, '第1行歌词');
      expect(toastText, '已复制 1 行歌词');
      expect(selectionOf(tester).isActive, isFalse,
          reason: '复制后自动退出选择模式');

      // AppHaptics 300ms watchdog 与 fluttertoast 内部 1s delayed Timer
      // 都触发后再结束，避免 pending Timer 断言（同上方既有用例惯例）。
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('全选/清除切换选中集合', (tester) async {
      await pumpAndSelect(tester);

      await tester.tap(find.text('全选'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(selectionOf(tester).selectedCount, lines.length);
      expect(find.text('清除'), findsOneWidget, reason: '全选后按钮翻转为清除');

      await tester.tap(find.text('清除'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(selectionOf(tester).selectedCount, 0);
      expect(selectionOf(tester).isActive, isTrue,
          reason: '清除只清集合不退出模式');

      // AppHaptics 300ms watchdog Timer 触发后再结束，避免 pending Timer
      // 断言（同上方既有用例惯例）。
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('顶栏关闭按钮退出选择模式', (tester) async {
      // 底栏已移除，复制按钮上移到顶栏；退出走顶栏左上角 X
      await pumpAndSelect(tester);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump(const Duration(milliseconds: 16));
      expect(selectionOf(tester).isActive, isFalse);

      // AppHaptics 300ms watchdog Timer 触发后再结束，避免 pending Timer
      // 断言（同上方既有用例惯例）。
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('顶栏复制按钮随选中状态可用并写入剪贴板', (tester) async {
      await pumpAndSelect(tester);

      // 顶栏复制按钮：进入选择模式即选中 1 行 → 可用
      await tester.tap(find.byIcon(Icons.copy_rounded));
      await tester.pump(const Duration(milliseconds: 1000));

      expect(clipboardText, '第1行歌词');
      expect(selectionOf(tester).isActive, isFalse);
    });

    testWidgets('复制带翻译的行时翻译一并写入剪贴板', (tester) async {
      await pumpView(
        tester,
        testLines: [
          const LyricLine(
            startTime: 0,
            duration: 1000,
            text: 'Main line',
            translation: '主行翻译',
          ),
        ],
      );
      mockClipboardAndToast(tester);
      await tester.longPressAt(lineZeroCenter(tester));
      await tester.pump(const Duration(milliseconds: 16));

      await tester.tap(find.text('复制歌词'));
      await tester.pump(const Duration(milliseconds: 1000));

      expect(clipboardText, 'Main line\n主行翻译');
    });

    testWidgets('开启翻译且播放中长按复制：选择期预启动不得改写回弹目标行', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await LyricPreferences.instance.setShowTranslation(true);
      await LyricPreferences.instance.setStaggerFromCurrentLine(false);
      addTearDown(() => LyricPreferences.instance.reset());

      final transLines = <LyricLine>[
        for (int i = 0; i < 12; i++)
          LyricLine(
            startTime: i * 2000,
            duration: 2000,
            text: '第${i + 1}行',
            translation: '第${i + 1}行翻译',
          ),
      ];
      final pos = ValueNotifier<Duration>(const Duration(milliseconds: 1400));
      addTearDown(() => pos.dispose());
      await pumpView(
        tester,
        testLines: transLines,
        currentTimeMs: 1400,
        isPlaying: true,
        positionListenable: pos,
      );
      mockClipboardAndToast(tester);

      final dynamic state = tester.state(find.byType(AppleLyricsView));
      expect(state.currentLineIndexForTest, 0);
      final settledTarget = state.scrollTargetForTest as double;

      // 长按行 0 进入选择模式后，播放推进到下一行（startTime=2000）的预启动窗口内，
      // 但未真正切行（currentLineIndex 仍为 0）。
      await tester.longPressAt(lineZeroCenter(tester));
      await tester.pump(const Duration(milliseconds: 16));
      expect(selectionOf(tester).isActive, isTrue);
      expect(state.currentLineIndexForTest, 0);

      pos.value = const Duration(milliseconds: 1800);
      for (int i = 0; i < 20; i++) {
        pos.value = Duration(milliseconds: 1800 + i * 3);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(state.currentLineIndexForTest, 0, reason: '播放位置尚未跨到下一行');

      await tester.tap(find.text('复制歌词'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(selectionOf(tester).isActive, isFalse);
      expect(
        state.scrollTargetForTest as double,
        closeTo(settledTarget, 2.0),
        reason: '退出复制界面必须回到当前行目标，不能被选择期的下一行预启动改写',
      );

      for (int i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(state.scrollPosYForTest as double, closeTo(settledTarget, 2.0));

      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('长按识别期间歌词滚动/行高变化：仍选中按下瞬间那行，选择期画面静止', (tester) async {
      SharedPreferences.setMockInitialValues({});
      await LyricPreferences.instance.setShowTranslation(true);
      addTearDown(() => LyricPreferences.instance.reset());

      final transLines = <LyricLine>[
        for (int i = 0; i < 16; i++)
          LyricLine(
            startTime: i * 2000,
            duration: 2000,
            text: 'Line ${i + 1}',
            translation: '翻译 ${i + 1}',
          ),
      ];
      final pos = ValueNotifier<Duration>(const Duration(milliseconds: 4000));
      addTearDown(() => pos.dispose());
      await pumpView(
        tester,
        testLines: transLines,
        currentTimeMs: 4000,
        isPlaying: true,
        positionListenable: pos,
      );
      mockClipboardAndToast(tester);

      final dynamic state = tester.state(find.byType(AppleLyricsView));
      expect(state.currentLineIndexForTest, 2);

      // 手指按下行 2 中心（此时长按识别还没触发，处于 500ms 时限内）。
      final viewTop = tester.getTopLeft(find.byType(AppleLyricsView)).dy;
      final line2Top = state.lineScreenYForTest(2) as double;
      final line2H = state.lineHeightForTest(2) as double;
      final pressGlobal = Offset(
        tester.getCenter(find.byType(AppleLyricsView)).dx,
        viewTop + line2Top + line2H / 2,
      );
      final gesture = await tester.startGesture(pressGlobal);

      // 按住不放期间播放推进一行 + 弹簧尚未到位，行 2 在 500ms 内向上移开原位。
      pos.value = const Duration(milliseconds: 6050);
      for (int i = 0; i < 40; i++) {
        pos.value = Duration(milliseconds: 6050 + i * 2);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 16));

      expect(selectionOf(tester).isActive, isTrue);
      expect(selectionOf(tester).anchorIndex, 2,
          reason: '应选中手指刚按下时的第 3 行，而不是按旧屏幕坐标命中到的偏下行');

      // 选择期间滚动位置保持静止（既有契约：画面冻结供逐行选择）
      final frozenPosY = state.scrollPosYForTest as double;
      for (int i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(state.scrollPosYForTest as double, closeTo(frozenPosY, 0.01));

      // 退出选择回到真实当前行的标准锚点（35% 视口高度），不残留预启动/切行污染
      final exitLineIndex = state.currentLineIndexForTest as int;
      expect(exitLineIndex, 3);
      await tester.tap(find.byIcon(Icons.close));
      await tester.pump(const Duration(milliseconds: 16));
      expect(selectionOf(tester).isActive, isFalse);
      for (int i = 0; i < 90; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(
        state.scrollPosYForTest as double,
        closeTo(state.scrollTargetForTest as double, 0.5),
        reason: '退出选择后滚动应收敛到当前行目标位置',
      );
      expect(state.scrollControllerForTest.isUserScrolling, isFalse);
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('仅当前行展开翻译时进选择：全部翻译行槽位完整预留、不重叠且按下顶位不动',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await LyricPreferences.instance.setShowTranslation(true);
      await LyricPreferences.instance.setAuxScope(LyricAuxScope.currentLine);
      addTearDown(() => LyricPreferences.instance.reset());

      final transLines = <LyricLine>[
        for (int i = 0; i < 20; i++)
          LyricLine(
            startTime: i * 2000,
            duration: 2000,
            text: 'Lyric line ${i + 1}',
            translation: '第 ${i + 1} 行翻译文本',
          ),
      ];
      final pos = ValueNotifier<Duration>(const Duration(milliseconds: 4000));
      addTearDown(() => pos.dispose());
      await pumpView(
        tester,
        testLines: transLines,
        currentTimeMs: 4000,
        isPlaying: true,
        positionListenable: pos,
      );

      final dynamic state = tester.state(find.byType(AppleLyricsView));
      // 长按行 3（非当前行，普通模式下翻译收起、槽位里没有翻译空间）
      final viewTop = tester.getTopLeft(find.byType(AppleLyricsView)).dy;
      final line3TopBefore = state.lineScreenYForTest(3) as double;
      final line3NormalH = state.lineHeightForTest(3) as double;
      await tester.longPressAt(Offset(
        tester.getCenter(find.byType(AppleLyricsView)).dx,
        viewTop + line3TopBefore + line3NormalH / 2,
      ));
      await tester.pump(const Duration(milliseconds: 16));
      expect(selectionOf(tester).isActive, isTrue);
      expect(selectionOf(tester).anchorIndex, 3);

      // 关键：在「仅当前行」副行尚未通过动画展开的第一帧就校验槽位，
      // 不能依赖强制 allLines 动画跑完才腾位置（过渡期内盒子和副行已按全高绘制）。
      void expectSlotsConsistent() {
        for (int i = 1; i <= 6; i++) {
          final selH = state.selectionSlotHeightForTest(i) as double;
          final mainH = state.lineHeightForTest(i) as double;
          expect(selH, greaterThan(mainH + 20),
              reason: '行 $i 带翻译，选择态槽位必须含完整翻译高度（不依赖普通态展开进度）');
          final nextTop = state.lineScreenYForTest(i + 1) as double;
          final curTop = state.lineScreenYForTest(i) as double;
          expect(nextTop - curTop, greaterThanOrEqualTo(selH - 0.5),
              reason: '行 $i 与行 ${i + 1} 的槽位区间不得重叠');
        }
      }

      expectSlotsConsistent();
      expect(state.lineScreenYForTest(3) as double, closeTo(line3TopBefore, 2.0),
          reason: '进入选择后按下行顶位置不得跳动');

      // 动画展开结束后仍保持一致
      for (int i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expectSlotsConsistent();

      // 命中测试与选择槽位一致：每行槽内多点都命中本行，不串到相邻行
      for (int i = 1; i <= 6; i++) {
        final localTop = state.lineScreenYForTest(i) as double;
        final selH = state.selectionSlotHeightForTest(i) as double;
        expect(state.hitTestLineAtForTest(localTop + selH * 0.25), i);
        expect(state.hitTestLineAtForTest(localTop + selH * 0.75), i);
      }

      // 找一个中心落在视口中段（避开顶栏/底栏覆盖）的非锚点行做一次真实点选
      var tapLine = -1;
      for (int i = 1; i <= 8; i++) {
        if (i == 3) continue;
        final top = state.lineScreenYForTest(i) as double;
        final h = state.selectionSlotHeightForTest(i) as double;
        final centerLocal = top + h / 2;
        if (centerLocal > 120 && centerLocal < 480) {
          tapLine = i;
          break;
        }
      }
      expect(tapLine, greaterThan(0), reason: '应存在位于视口中段的可见翻译行供点选');
      final tapTop = state.lineScreenYForTest(tapLine) as double;
      final tapH = state.selectionSlotHeightForTest(tapLine) as double;
      await tester.tapAt(Offset(
        tester.getCenter(find.byType(AppleLyricsView)).dx,
        viewTop + tapTop + tapH / 2,
      ));
      for (int i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(selectionOf(tester).selected.contains(tapLine), isTrue,
          reason: '点击选择态 index $tapLine 中心应准确命中并选中它');

      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('副行显示范围不影响复制（仅当前行下仍复制所有行翻译）', (tester) async {
      // 用户诉求：「副行显示范围=仅当前行」只是渲染展开范围，复制仍带上
      // 所有选中行的翻译（复制口径不跟随渲染展开范围）。
      SharedPreferences.setMockInitialValues({});
      await LyricPreferences.instance.setAuxScope(LyricAuxScope.currentLine);
      addTearDown(() => LyricPreferences.instance.reset());

      final translatedLines = [
        const LyricLine(
          startTime: 0,
          duration: 1000,
          text: 'First',
          translation: '第一行翻译',
        ),
        const LyricLine(
          startTime: 1000,
          duration: 1000,
          text: 'Second',
          translation: '第二行翻译',
        ),
      ];
      await pumpView(tester, testLines: translatedLines);
      mockClipboardAndToast(tester);
      await tester.longPressAt(lineZeroCenter(tester));
      await tester.pump(const Duration(milliseconds: 16));

      // 全选两行（含非当前行的翻译）再复制
      await tester.tap(find.text('全选'));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tap(find.text('复制歌词'));
      await tester.pump(const Duration(milliseconds: 1000));

      expect(clipboardText, 'First\n第一行翻译\nSecond\n第二行翻译');
    });

    testWidgets('副行显示关闭时不显示也不复制翻译', (tester) async {
      // 用户诉求：右下角按钮关闭副行显示 = 「不显示、不复制翻译」的模式——
      // 选择模式行块不再画翻译副行，复制内容只有主行。
      SharedPreferences.setMockInitialValues({});
      await LyricPreferences.instance.setShowTranslation(false);
      addTearDown(() => LyricPreferences.instance.reset());

      await pumpView(
        tester,
        testLines: [
          const LyricLine(
            startTime: 0,
            duration: 1000,
            text: 'Main line',
            translation: '主行翻译',
          ),
        ],
      );
      mockClipboardAndToast(tester);
      await tester.longPressAt(lineZeroCenter(tester));
      await tester.pump(const Duration(milliseconds: 16));
      // 渲染若干帧（副行绘制路径关闭态）不崩溃
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('复制歌词'));
      await tester.pump(const Duration(milliseconds: 1000));

      expect(clipboardText, 'Main line');
    });
  });

  group('选择模式分享歌词', () {
    String? toastText;

    Future<void> pumpWithShare(
      WidgetTester tester,
      void Function(List<LyricLine>) onShare, {
      List<LyricLine> testLines = const [],
    }) async {
      toastText = null;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('PonnamKarthik/fluttertoast'),
        (call) async {
          if (call.method == 'showToast') {
            toastText = (call.arguments as Map)['msg'] as String?;
          }
          return true;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('PonnamKarthik/fluttertoast'),
          null,
        );
      });
      await pumpView(
        tester,
        testLines: testLines,
        onShareSelection: onShare,
      );
    }

    testWidgets('未传回调时不显示分享按钮', (tester) async {
      await pumpView(tester);
      expect(
        find.byKey(const ValueKey<String>('lyrics_selection_share')),
        findsNothing,
      );
    });

    testWidgets('1–5 行：回调收到按行序排列的可见行且保持选择模式', (tester) async {
      List<LyricLine>? shared;
      await pumpWithShare(tester, (lines) => shared = lines);

      await tester.longPressAt(lineZeroCenter(tester));
      await tester.pump(const Duration(milliseconds: 16));
      expect(selectionOf(tester).isActive, isTrue);

      await tester.tap(
        find.byKey(const ValueKey<String>('lyrics_selection_share')),
      );
      await tester.pump(const Duration(milliseconds: 16));

      expect(shared, isNotNull);
      expect(shared!.length, 1);
      expect(shared!.single.startTime, 0);
      expect(shared!.single.text, '第1行歌词');
      expect(selectionOf(tester).isActive, isTrue,
          reason: '分享入口只回调，不主动退出选择模式');

      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('超过 5 行：Toast 提示且不回调，保持选择模式', (tester) async {
      List<LyricLine>? shared;
      await pumpWithShare(tester, (lines) => shared = lines);

      await tester.longPressAt(lineZeroCenter(tester));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tap(find.text('全选'));
      await tester.pump(const Duration(milliseconds: 16));
      expect(selectionOf(tester).selectedCount, lines.length);

      await tester.tap(
        find.byKey(const ValueKey<String>('lyrics_selection_share')),
      );
      await tester.pump(const Duration(milliseconds: 16));

      expect(shared, isNull);
      expect(toastText, '最多可分享 5 行歌词');
      expect(selectionOf(tester).isActive, isTrue);
      expect(selectionOf(tester).selectedCount, lines.length);

      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(seconds: 1));
    });
  });

  testWidgets('选择模式下系统返回先退出选择模式，路由不弹出', (tester) async {
    // 模拟宿主页面栈：首页 push 一个承载歌词视图的路由（真机手势返回走
    // 的是宿主路由的返回链路，缺拦截时会直接退出宿主页面）
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => Scaffold(
                    body: Align(
                      alignment: Alignment.topCenter,
                      child: SizedBox(
                        width: 400,
                        height: 600,
                        child: AppleLyricsView(
                          lines: lines,
                          currentTimeMs: 0,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    // 长按进入选择（复制）模式
    await tester.longPressAt(lineZeroCenter(tester));
    await tester.pump(const Duration(milliseconds: 16));
    expect(selectionOf(tester).isActive, isTrue);

    // 第一次返回：只退出选择模式，路由仍在栈上（不退出宿主页面）。
    // 系统返回手势 / 返回键走 maybePop（程序化 pop 会绕过 PopScope 拦截）
    await tester
        .state<NavigatorState>(find.byType(Navigator))
        .maybePop();
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      selectionOf(tester).isActive,
      isFalse,
      reason: '手势返回应先退出歌词复制界面，而不是直接退出宿主页面',
    );

    // 第二次返回：路由才正常弹出回首页
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.text('open'), findsOneWidget);

    // AppHaptics 300ms watchdog Timer 触发后再结束，避免 pending Timer
    await tester.pump(const Duration(milliseconds: 400));
  });
}
