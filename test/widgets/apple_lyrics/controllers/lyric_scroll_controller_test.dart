import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/controllers/lyric_scroll_controller.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';

/// LyricScrollController 单元测试
///
/// 覆盖 spec.md "Requirement: 弹簧物理动画引擎" 与 tasks.md Task 11 的全部子任务：
/// 1. 初始状态
/// 2. setCurrentLine 后 spring target 改变且收敛
/// 3. targetYForLine 公式
/// 4. seeking 模式切换为固定参数 (90, 15)
/// 5. 普通模式动态参数（interval 100ms→140, 800ms→110）
/// 6. onUserScroll 直接修改 posY
/// 7. onUserScrollEnd 后 autoReturnMs 自动回弹（fakeAsync）
/// 8. isClickGesture 阈值判定
/// 9. tick 在稳定后返回 false
/// 10. dispose 不崩溃
void main() {
  group('LyricScrollController', () {
    test('1. 初始状态：posY = 0，currentLineIndex = -1', () {
      final controller = LyricScrollController();
      expect(controller.posY, equals(0));
      expect(controller.currentLineIndex, equals(-1));
      expect(controller.viewportHeight, equals(0));
      controller.dispose();
    });

    test('2. setCurrentLine 首次定位直接瞬移到目标（不再从顶部滚动）', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      // 第 0 行，行高 40，对齐位置 0.35
      // targetY = -(0 + 20 - 600*0.35) = -(0 + 20 - 210) = 190
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );

      // 新建控制器（相当于重新进入歌词页）：首次定位应瞬移，不产生滚动动画
      expect(controller.currentTarget, closeTo(190, 1e-9));
      expect(controller.posY, closeTo(190, 1e-9),
          reason: '首次定位应瞬移到目标，避免"从顶部滚动到当前行"的动画');
      // 弹簧已稳定，无需重绘
      expect(controller.tick(0.016), isFalse);
      expect(controller.posY, closeTo(190, 0.5));
      controller.dispose();
    });

    test('3. targetYForLine：viewport=600, lineHeight=40, lineIndex=0 → 190', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      // lineIndex=0: -(0 + 20 - 210) = 190
      expect(controller.targetYForLine(0, 40), closeTo(190, 1e-9));
      // lineIndex=1: -(40 + 20 - 210) = 150
      expect(controller.targetYForLine(1, 40), closeTo(150, 1e-9));
      // lineIndex=5: -(200 + 20 - 210) = -10
      expect(controller.targetYForLine(5, 40), closeTo(-10, 1e-9));
      controller.dispose();
    });

    test('超长行：targetYForLine 钳到行顶安全上沿（正常行公式不变）', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      // 原公式：anchor=600*0.35=210；行高 h=1000 → raw=-(0+500-210)=-290，行顶=-290<24
      // 钳制后应为 24 - lineTop = 24
      final double h = 1000;
      expect(
        controller.targetYForLine(0, h),
        closeTo(LyricLayout.tallLineSafeTopPx, 1e-9),
      );
      // 非首行（lineTop=3000）：钳制后 = 24 - 3000 = -2976
      expect(
        controller.targetYForLine(0, h, lineTop: 3000),
        closeTo(LyricLayout.tallLineSafeTopPx - 3000, 1e-9),
      );
      // 正常行仍走原公式（Test 3 已覆盖，这里再锁一次零回归）
      expect(controller.targetYForLine(1, 40), closeTo(150, 1e-9));
      controller.dispose();
    });

    test('4. setSeekingMode(true) 后弹簧参数为 stiffness=90, damping=15', () {
      final controller = LyricScrollController();
      // 初始默认为 seeking 参数
      expect(controller.currentStiffness, equals(LyricLayout.posYSeekingStiffness));
      expect(controller.currentDamping, equals(LyricLayout.posYSeekingDamping));

      // 切换到普通模式（intervalMs=500，中间值）
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      // 普通模式 stiffness 在 [110, 140] 之间
      expect(controller.currentStiffness,
          allOf(greaterThanOrEqualTo(110), lessThanOrEqualTo(140)));
      expect(controller.currentStiffness, isNot(equals(90)));

      // 切换到 seeking 模式
      controller.setSeekingMode(true);
      expect(controller.currentStiffness, equals(90));
      expect(controller.currentDamping, equals(15));
      controller.dispose();
    });

    test('5. 普通模式动态参数：interval 100ms→stiffness=140，800ms→stiffness=110', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));

      // 间隔 100ms（密集）→ stiffness=140（最灵敏）
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 100,
      );
      expect(controller.currentStiffness, closeTo(140, 1e-3));
      // damping = sqrt(140) * 2.2
      expect(controller.currentDamping,
          closeTo(LyricLayout.posYNormalDamping(140), 1e-9));

      // 间隔 800ms（稀疏）→ stiffness=110（最迟缓）
      controller.setCurrentLine(
        1,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 800,
      );
      expect(controller.currentStiffness, closeTo(110, 1e-3));
      expect(controller.currentDamping,
          closeTo(LyricLayout.posYNormalDamping(110), 1e-9));

      // 超出 clamp 范围：50ms 应等价于 100ms（→ 140）
      controller.setCurrentLine(
        2,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 50,
      );
      expect(controller.currentStiffness, closeTo(140, 1e-3));

      // 超出 clamp 范围：2000ms 应等价于 800ms（→ 110）
      controller.setCurrentLine(
        3,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 2000,
      );
      expect(controller.currentStiffness, closeTo(110, 1e-3));
      controller.dispose();
    });

    test('6. onUserScroll 直接修改 posY：拖动 50px 后 posY 变化', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      // 先设置当前行让 posY 有一个基准
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      // 推进到稳定
      for (int i = 0; i < 300; i++) {
        controller.tick(0.016);
      }
      final double stableY = controller.posY;
      expect(stableY, closeTo(190, 0.5));

      // 用户向下拖动 50px（posY 增大）
      controller.onUserScroll(50);
      expect(controller.posY, closeTo(stableY + 50, 1e-9));

      // 继续拖动 -30px
      controller.onUserScroll(-30);
      expect(controller.posY, closeTo(stableY + 20, 1e-9));
      controller.dispose();
    });

    test('7. onUserScrollEnd 后 autoReturnMs 自动回弹（fakeAsync 模拟时间）', () {
      fakeAsync((async) {
        final controller = LyricScrollController();
        controller.setViewportSize(const Size(400, 600));
        controller.setCurrentLine(
          0,
          isSeeking: false,
          lineHeight: 40,
          intervalMs: 500,
        );
        // 推进到稳定
        for (int i = 0; i < 300; i++) {
          controller.tick(0.016);
        }
        final double stableY = controller.posY;
        expect(stableY, closeTo(190, 0.5));

        // 用户拖动 80px
        controller.onUserScroll(80);
        expect(controller.posY, closeTo(stableY + 80, 1e-9));

        // 手势结束，开始 autoReturnMs 倒计时
        controller.onUserScrollEnd();

        // 每个 tick 推进 16ms
        const int dtMs = 16;
        // 未回弹窗口：严格小于 autoReturnMs，不应触发回弹
        final int belowReturnTicks =
            (((LyricLayout.autoReturnMs - 1) / dtMs).floor());
        for (int i = 0; i < belowReturnTicks; i++) {
          controller.tick(0.016);
          async.elapse(const Duration(milliseconds: 16));
        }
        // 尚在等待期内，未回弹
        expect(controller.isWaitingForAutoReturn, isTrue,
            reason: '未到 autoReturnMs 之前不应回弹');
        expect(controller.posY, closeTo(stableY + 80, 1.0),
            reason: '等待期内位移不应改变');

        // 继续推进超过 autoReturnMs，应触发回弹并收敛
        for (int i = 0; i < 600; i++) {
          controller.tick(0.016);
          async.elapse(const Duration(milliseconds: 16));
        }
        expect(controller.isWaitingForAutoReturn, isFalse,
            reason: '超过 autoReturnMs 后应已回弹');
        // 回弹后应收敛回 stableY
        expect(controller.posY, closeTo(stableY, 1.0));
        controller.dispose();
      });
    });

    test('8. isClickGesture：5px→true，15px→false', () {
      final controller = LyricScrollController();
      // 阈值 10px：< 10 视为点击
      expect(controller.isClickGesture(5), isTrue);
      expect(controller.isClickGesture(-5), isTrue); // 绝对值判定
      expect(controller.isClickGesture(0), isTrue);
      expect(controller.isClickGesture(15), isFalse);
      expect(controller.isClickGesture(-15), isFalse);
      // 边界：10px 不视为点击（< 10 才是）
      expect(controller.isClickGesture(10), isFalse);
      expect(controller.isClickGesture(9.99), isTrue);
      controller.dispose();
    });

    test('9. tick 在稳定后返回 false（无需重绘）', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      // 首次定位瞬移，立即稳定
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      expect(controller.tick(0.016), isFalse);

      // 行切换（index 0 → 1）：弹簧重新运动，需要重绘
      controller.setCurrentLine(
        1,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      bool needsRepaint = controller.tick(0.016);
      expect(needsRepaint, isTrue, reason: '行切换后弹簧运动，需要重绘');

      // 推进到稳定
      for (int i = 0; i < 500; i++) {
        needsRepaint = controller.tick(0.016);
      }
      // 稳定后应返回 false
      expect(needsRepaint, isFalse);
      controller.dispose();
    });

    test('10. dispose 释放资源不崩溃', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      controller.onUserScroll(30);
      controller.tick(0.016);

      // dispose 应不抛异常
      controller.dispose();

      // 多次 dispose 也不应崩溃
      controller.dispose();
    });

    test('11. 相同参数重复 setCurrentLine 不重算弹簧参数（P1-D 缓存）', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      // seeking 模式固定参数 (90, 15)
      controller.setCurrentLine(0, isSeeking: true, lineHeight: 40);
      expect(controller.currentStiffness, closeTo(90, 1e-9));
      expect(controller.currentDamping, closeTo(15, 1e-9));

      // 相同输入重复调用：缓存命中，参数保持不变（不重算 pow）
      controller.setCurrentLine(0, isSeeking: true, lineHeight: 40);
      expect(controller.currentStiffness, closeTo(90, 1e-9));
      expect(controller.currentDamping, closeTo(15, 1e-9));

      // 切换普通模式（intervalMs 变化）→ 触发重算并更新缓存
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 200,
      );
      final double stiffness = controller.currentStiffness;
      expect(stiffness,
          closeTo(LyricLayout.posYNormalStiffness(200), 1e-9));
      // 再次相同：缓存命中，值保持
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 200,
      );
      expect(controller.currentStiffness, closeTo(stiffness, 1e-9));
      controller.dispose();
    });

    test('12. 拖动被取消（未调 onUserScrollEnd）会卡死 isUserScrolling / 永不收敛', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      // 推进到稳定
      for (int i = 0; i < 300; i++) {
        controller.tick(0.016);
      }
      // 用户开始拖动（对应 onVerticalDragUpdate）
      controller.onUserScroll(80);
      expect(controller.isUserScrolling, isTrue);

      // 模拟拖动被取消：GestureDetector 只回调 onVerticalDragCancel、
      // 不再回调 onUserScrollEnd。若漏处理，isUserScrolling 永远为 true。
      for (int i = 0; i < 1000; i++) {
        controller.tick(0.016);
      }
      expect(controller.isUserScrolling, isTrue,
          reason: '取消拖动后 isUserScrolling 不得卡死为 true');
      expect(controller.isConverged, isFalse,
          reason: '取消拖动后不得永不收敛（否则省电模式无法锁回 60fps）');
      controller.dispose();
    });

    test('13. 拖动取消后以 0 速度结束（onUserScrollEnd）→ 恢复收敛', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      for (int i = 0; i < 300; i++) {
        controller.tick(0.016);
      }
      final double stableY = controller.posY;

      controller.onUserScroll(80);
      expect(controller.isUserScrolling, isTrue);

      // 取消处理：等价于以 0 速度松手，启动 5s 自动回弹倒计时
      controller.onUserScrollEnd(velocity: 0);
      expect(controller.isUserScrolling, isFalse);
      expect(controller.isWaitingForAutoReturn, isTrue);

      // 推进 6s（5s 回弹 + 收敛），应回弹回当前行并收敛
      for (int i = 0; i < 400; i++) {
        controller.tick(0.016);
      }
      expect(controller.isWaitingForAutoReturn, isFalse);
      expect(controller.isConverged, isTrue,
          reason: '取消后恢复结束应能重新收敛（省电模式可锁回 60fps）');
      expect(controller.posY, closeTo(stableY, 1.0),
          reason: '取消后应自动回弹到当前行');
      controller.dispose();
    });

    test('14. 回弹后位移先于严格收敛进入 0.5px（省电模式可提前锁回 60fps）', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      // 推进到稳定
      for (int i = 0; i < 300; i++) {
        controller.tick(0.016);
      }
      // 拖动 + 松手，进入 3s 自动回弹
      controller.onUserScroll(80);
      controller.onUserScrollEnd(velocity: 0);

      // 记录两个时点（跳过 3s 等待期，此时位移为 0 不代表收敛）：
      //  - visualTick：回弹开始后，posY 距 target < 0.5px（省电模式"视觉收敛"阈值）
      //  - strictTick：isConverged（Spring.isSettled，需位移收敛到 ~0.0001px）
      int visualTick = -1;
      int strictTick = -1;
      for (int i = 0; i < 2000; i++) {
        controller.tick(0.016);
        if (controller.isWaitingForAutoReturn) continue; // 等待期不计入
        if (visualTick < 0 &&
            (controller.posY - controller.currentTarget).abs() < 0.5) {
          visualTick = i;
        }
        if (strictTick < 0 && controller.isConverged) {
          strictTick = i;
        }
      }
      expect(visualTick, greaterThan(0), reason: '回弹后位移应进入 0.5px');
      expect(strictTick, greaterThan(0), reason: '回弹后最终应严格收敛');
      // 修复依据：省电模式用 <0.5px 判定收敛，比严格 Spring.isSettled 提前
      // 数百毫秒，避免弹簧"肉眼到目标后"仍长时间不锁回 60fps。
      expect(strictTick, greaterThan(visualTick),
          reason: '位移进入 0.5px 应先于严格收敛，省电模式才能及时锁回 60fps');
      controller.dispose();
    });

    test('15. resetInitialJump 后再次 setCurrentLine 重新瞬移（切歌场景）', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      // 首次定位瞬移到第 0 行（targetY=190）
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      expect(controller.posY, closeTo(190, 1e-9), reason: '首次定位应瞬移');

      // 切歌：复位首次定位状态后，新歌的首次定位也直接瞬移
      controller.resetInitialJump();
      controller.setCurrentLine(
        5,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      // 第 5 行 targetY = -(200 + 20 - 210) = -10（见测试 3 targetYForLine）
      expect(controller.posY, closeTo(-10, 1e-9),
          reason: 'resetInitialJump 后应重新瞬移到位');
      controller.dispose();
    });

    test('16. snap=true 直接瞬移到目标，不产生弹簧动画', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      // 行 0 → 行 2：targetY = -(80 + 20 - 210) = 110
      controller.setCurrentLine(
        2,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 120,
        snap: true,
      );
      expect(controller.posY, closeTo(110, 1e-9),
          reason: '快速连切兜底应直接到位');
      expect(controller.currentTarget, closeTo(110, 1e-9));
      expect(controller.tick(0.016), isFalse, reason: '瞬移后无需弹簧推进');
      expect(controller.isConverged, isTrue);
      controller.dispose();
    });

    test('17. 用户拖动中 snap=true 不抢走滚动位置', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(
        0,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 500,
      );
      controller.onUserScroll(50);
      final double draggedY = controller.posY;

      controller.setCurrentLine(
        2,
        isSeeking: false,
        lineHeight: 40,
        intervalMs: 120,
        snap: true,
      );
      expect(controller.posY, closeTo(draggedY, 1e-9),
          reason: '拖动期间不应被快速切行兜底抢回');
      controller.dispose();
    });

    test('18. suppressFollow=true 时 setCurrentLine 不夺取滚动位置', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(0, isSeeking: false, lineHeight: 40);
      // 用户手动滚到别处：190 - 80 = 110
      controller.onUserScroll(-80);
      expect(controller.posY, closeTo(110, 0.5));

      controller.suppressFollow = true;
      // 播放推进到下一行：选择模式不跟随（若跟随 target 会变成 150）
      controller.setCurrentLine(1, isSeeking: false, lineHeight: 40, lineTop: 40);
      expect(controller.currentTarget, closeTo(110, 0.5));

      // 恢复后仍不立刻夺取（用户滚动后等待回弹的语义不变）
      controller.suppressFollow = false;
      controller.setCurrentLine(2, isSeeking: false, lineHeight: 40, lineTop: 80);
      expect(controller.currentTarget, closeTo(110, 0.5));
      controller.dispose();
    });

    test('19. suppressFollow=true 时自动回弹倒计时冻结，恢复后照常回弹', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(0, isSeeking: false, lineHeight: 40);
      controller.onUserScroll(-80);
      // 松手进入等待回弹状态（不松手 isWaitingForAutoReturn 恒为 false）
      controller.onUserScrollEnd();
      controller.suppressFollow = true;
      // 累计 10s，远超 autoReturnMs；倒计时不推进，永不触发回弹
      for (int i = 0; i < 100; i++) {
        controller.tick(0.1);
      }
      expect(controller.isWaitingForAutoReturn, isFalse,
          reason: '抑制期间不算等待回弹，否则视图 Ticker 会满帧空转');
      expect(controller.isConverged, isTrue,
          reason: '选择模式画面应静止，满足停 Ticker 判定');
      expect(controller.currentTarget, closeTo(110, 0.5));

      controller.suppressFollow = false;
      // 12s > 5s 倒计时 + 弹簧收敛时间
      for (int i = 0; i < 120; i++) {
        controller.tick(0.1);
      }
      expect(controller.currentTarget, closeTo(190, 0.5),
          reason: '恢复后倒计时到期，回弹到当前行 targetY');
      controller.dispose();
    });

    test('20. returnToCurrentLineNow 立即回弹到当前行', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(0, isSeeking: false, lineHeight: 40);
      controller.onUserScroll(-80);
      controller.onUserScrollEnd();
      controller.suppressFollow = true;
      for (int i = 0; i < 10; i++) {
        controller.tick(0.1); // 抑制期间倒计时冻结
      }
      expect(controller.currentTarget, closeTo(110, 0.5));

      controller.suppressFollow = false;
      // 不等倒计时：立即回弹到当前行 targetY（= 190）
      controller.returnToCurrentLineNow();
      expect(controller.isWaitingForAutoReturn, isFalse,
          reason: '立即回弹后不再处于等待态');
      for (int i = 0; i < 120; i++) {
        controller.tick(0.1);
      }
      expect(controller.currentTarget, closeTo(190, 0.5),
          reason: 'target 立即指向当前行，弹簧平滑滚回');
      controller.dispose();
    });

    test('21. suppressFollow 进入冻结当前位置且不被后续切行改写目标', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(0, isSeeking: false, lineHeight: 60);
      for (int i = 0; i < 60; i++) {
        controller.tick(0.016);
      }
      // 滚轮制造一个尚未收敛的旧弹簧目标（模拟长按瞬间还在滚动）
      controller.onUserWheelScroll(-220);
      for (int i = 0; i < 4; i++) {
        controller.tick(0.016);
      }

      controller.suppressFollow = true;
      final frozenPos = controller.posY;
      for (int i = 0; i < 30; i++) {
        controller.tick(0.016);
      }
      expect(controller.posY, closeTo(frozenPos, 1e-6),
          reason: '选择模式进入后保持当前画面位置，弹簧惯性立即停住');
      expect(controller.currentTarget, closeTo(frozenPos, 1e-6));

      // 选择期间播放切到下一行：控制器当前行元数据更新，但滚动目标不动
      controller.setCurrentLine(1, isSeeking: false, lineHeight: 60, lineTop: 60);
      for (int i = 0; i < 30; i++) {
        controller.tick(0.016);
      }
      expect(controller.currentTarget, closeTo(frozenPos, 1e-6),
          reason: '选择期目标不得被切行拉走');

      controller.suppressFollow = false;
      controller.returnToCurrentLineNow();
      expect(controller.currentTarget,
          closeTo(controller.targetYForLine(1, 60, lineTop: 60), 0.01),
          reason: '退出选择后立即回到最新当前行');
      controller.dispose();
    });

    test('22. 抑制期边缘自动滚动后退出回弹，不残留 _isUserScrolling 阻断后续跟随', () {
      final controller = LyricScrollController();
      controller.setViewportSize(const Size(400, 600));
      controller.setCurrentLine(0, isSeeking: false, lineHeight: 60);
      for (int i = 0; i < 60; i++) {
        controller.tick(0.016);
      }

      controller.suppressFollow = true;
      // 长按拖动到视口边缘触发自动滚动：onUserScroll 会把 _isUserScrolling 置 true，
      // 而长按松手不会走垂直拖拽的 onUserScrollEnd。
      controller.onUserScroll(-40);
      controller.suppressFollow = false;
      controller.returnToCurrentLineNow();

      expect(controller.isUserScrolling, isFalse,
          reason: '退出选择模式后不得残留用户拖动标记');
      for (int i = 0; i < 120; i++) {
        controller.tick(0.016);
      }
      expect(controller.posY, closeTo(controller.targetYForLine(0, 60), 0.5),
          reason: '退出后立即回到当前行');
      controller.dispose();
    });
  });
}
