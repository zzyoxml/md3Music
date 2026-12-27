import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/utils/lyric_wrap_plan.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/duet_layout.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/renderers/line_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// LineRenderer 单元测试
///
/// 覆盖：初始状态、setLineState、tick 指数衰减、变亮比变暗快、reset、paintLine 不崩溃、
/// 整行模式无 mask 渐变（与 WordRenderer 区分）。
///
/// 主要验证状态逻辑（alpha 计算与 tick 推进），不验证绘制像素。
/// paintLine 涉及 Canvas 绘制，构造一个写入 PictureRecorder 的 canvas
/// 以触发内部 TextPainter 调用，但不验证像素。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LineRenderer renderer;
  late LyricLine line;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'lyric_line_balance': true});
    await LyricPreferences.instance.load();
    renderer = LineRenderer();
    line = const LyricLine(
      startTime: 0,
      duration: 4000,
      text: '这是一行 LRC 歌词',
      words: [], // 整行模式：无 word 时间戳
    );
  });

  /// 构造一个可绘制的 Canvas（写入 PictureRecorder，不实际显示）。
  /// 用 ui 前缀访问 dart:ui 的 Canvas / PictureRecorder / Offset，
  /// 避免与 flutter/widgets.dart 重导出的同名类冲突。
  ui.Canvas makeCanvas() {
    final recorder = ui.PictureRecorder();
    return ui.Canvas(recorder);
  }

  // ==================== 1. 初始状态 ====================
  group('初始状态', () {
    test('currentAlpha 初始值为 0.2（SOLID 非当前行暗态）', () {
      expect(renderer.currentAlpha, closeTo(0.2, 1e-9));
    });

    test('isActive 初始为 false', () {
      expect(renderer.isActive, isFalse);
    });

    test('targetAlpha 初始为 0.2', () {
      expect(renderer.targetAlpha, closeTo(0.2, 1e-9));
    });

    test('hasWordTiming=false 的行确实没有逐字时间戳', () {
      expect(line.hasWordTiming, isFalse);
    });
  });

  // ==================== 2. setLineState(isActive=true) ====================
  group('setLineState(isActive=true)', () {
    test('targetAlpha 变为 1.0', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      expect(renderer.targetAlpha, closeTo(1.0, 1e-9));
      expect(renderer.isActive, isTrue);
    });

    test('tick 后 currentAlpha 趋向 1.0', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 100; i++) {
        renderer.tick(0.016);
      }
      expect(renderer.currentAlpha, closeTo(1.0, 0.01));
    });
  });

  // ==================== 3. setLineState(isActive=false) ====================
  group('setLineState(isActive=false)', () {
    test('targetAlpha 变为 0.2', () {
      // 先设为 active 让 targetAlpha=1.0
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      // 再切回 inactive
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      expect(renderer.targetAlpha, closeTo(0.2, 1e-9));
      expect(renderer.isActive, isFalse);
    });

    test('tick 后 currentAlpha 趋向 0.2', () {
      // 先 active 并 tick 让 currentAlpha 接近 1.0
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 100; i++) {
        renderer.tick(0.016);
      }
      // 切回 inactive 并 tick（RELEASE 速度较慢，多 tick 一些）
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      for (int i = 0; i < 300; i++) {
        renderer.tick(0.016);
      }
      expect(renderer.currentAlpha, closeTo(0.2, 0.01));
    });
  });

  // ==================== 4. 指数衰减 ====================
  group('指数衰减', () {
    test('连续 tick 后 currentAlpha 接近目标值（误差 < 0.01）', () {
      // 变亮到 1.0
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 200; i++) {
        renderer.tick(0.016);
      }
      expect(renderer.currentAlpha, closeTo(1.0, 0.01));

      // 变暗到 0.2
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      for (int i = 0; i < 500; i++) {
        renderer.tick(0.016);
      }
      expect(renderer.currentAlpha, closeTo(0.2, 0.01));
    });

    test('阈值收敛：alphaEpsilon=0.001 内直接吸附到目标', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      // 大量 tick 让 alpha 充分收敛
      for (int i = 0; i < 500; i++) {
        renderer.tick(0.016);
      }
      // 应完全等于目标 1.0（无残差）
      expect(renderer.currentAlpha, equals(1.0));
    });

    test('tick(0) 不推进', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      final alphaBefore = renderer.currentAlpha;
      renderer.tick(0);
      expect(renderer.currentAlpha, equals(alphaBefore));
    });

    test('tick(负值) 不推进', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      final alphaBefore = renderer.currentAlpha;
      renderer.tick(-0.1);
      expect(renderer.currentAlpha, equals(alphaBefore));
    });

    test('单次大 dt 推进也能逼近目标', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      // 一次大步长 tick（模拟长时间未刷新），decay 趋近 1，alpha 几乎到目标
      renderer.tick(1.0);
      expect(renderer.currentAlpha, closeTo(1.0, 0.01));
    });
  });

  // ==================== 5. 变亮比变暗快 ====================
  group('变亮比变暗快', () {
    test('从 0.2 到 1.0 的过渡时间 < 从 1.0 到 0.2 的过渡时间', () {
      // 测量变亮所需 tick 数：从初始 0.2 到 closeTo(1.0, 0.01)
      final upRenderer = LineRenderer();
      upRenderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      int upTicks = 0;
      while ((upRenderer.currentAlpha - 1.0).abs() >= 0.01) {
        upRenderer.tick(0.016);
        upTicks++;
        if (upTicks > 10000) break; // 安全保护
      }

      // 测量变暗所需 tick 数：从 1.0 到 closeTo(0.2, 0.01)
      final downRenderer = LineRenderer();
      downRenderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      // 先让 alpha 充分变亮到 1.0
      for (int i = 0; i < 500; i++) {
        downRenderer.tick(0.016);
      }
      // 切到 inactive 开始计时
      downRenderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      int downTicks = 0;
      while ((downRenderer.currentAlpha - 0.2).abs() >= 0.01) {
        downRenderer.tick(0.016);
        downTicks++;
        if (downTicks > 10000) break; // 安全保护
      }

      // 变亮 tick 数应远小于变暗 tick 数（ATTACK=50 vs RELEASE=7）
      expect(upTicks, lessThan(downTicks));
    });

    test('相同帧数下变亮残差小于变暗残差', () {
      // 变亮：5 帧
      final upRenderer = LineRenderer();
      upRenderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 5; i++) {
        upRenderer.tick(0.016);
      }
      final double upAlpha = upRenderer.currentAlpha;
      // 变亮残差：距 1.0 的差
      final double upResidual = 1.0 - upAlpha;

      // 变暗：5 帧（从充分变亮的 1.0 开始）
      final downRenderer = LineRenderer();
      downRenderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 500; i++) {
        downRenderer.tick(0.016);
      }
      downRenderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      for (int i = 0; i < 5; i++) {
        downRenderer.tick(0.016);
      }
      final double downAlpha = downRenderer.currentAlpha;
      // 变暗残差：距 0.2 的差
      final double downResidual = downAlpha - 0.2;

      // 5 帧内变亮残差应小于变暗残差（ATTACK 比 RELEASE 快）
      expect(upResidual, lessThan(downResidual));
    });
  });

  // ==================== 6. reset ====================
  group('reset', () {
    test('reset 后 currentAlpha 回到初始值 0.2', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 100; i++) {
        renderer.tick(0.016);
      }
      // 确认 alpha 已偏离初始值
      expect(renderer.currentAlpha, closeTo(1.0, 0.01));

      renderer.reset();
      expect(renderer.currentAlpha, closeTo(0.2, 1e-9));
      expect(renderer.isActive, isFalse);
      expect(renderer.targetAlpha, closeTo(0.2, 1e-9));
    });

    test('reset 后重新 setLineState 与 tick 仍正常工作', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 50; i++) {
        renderer.tick(0.016);
      }
      renderer.reset();

      // 重新激活
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 100; i++) {
        renderer.tick(0.016);
      }
      expect(renderer.currentAlpha, closeTo(1.0, 0.01));
    });
  });

  // ==================== 7. paintLine 不崩溃 ====================
  group('paintLine', () {
    test('正常整行绘制不崩溃', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      renderer.paintLine(makeCanvas(), ui.Offset.zero, line, 24);
    });

    test('非当前行绘制不崩溃', () {
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      renderer.paintLine(makeCanvas(), ui.Offset.zero, line, 24);
    });

    test('空文本不崩溃', () {
      const emptyLine = LyricLine(
        startTime: 0,
        duration: 1000,
        text: '',
        words: [],
      );
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      renderer.paintLine(makeCanvas(), ui.Offset.zero, emptyLine, 24);
    });

    test('tick 推进后再绘制不崩溃', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 50; i++) {
        renderer.tick(0.016);
      }
      renderer.paintLine(makeCanvas(), ui.Offset.zero, line, 24);
    });

    test('使用非零 offset 绘制不崩溃', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      renderer.paintLine(makeCanvas(), const ui.Offset(100, 200), line, 24);
    });
  });

  // ==================== 附加：整行模式无 mask 渐变 ====================
  group('整行模式无 mask 渐变（与 WordRenderer 区分）', () {
    test('整行 alpha 在 active 时趋向 1.0（高亮）', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 200; i++) {
        renderer.tick(0.016);
      }
      // 整行模式 active 目标是 1.0，不是 WordRenderer 的 dynamicBrightAlpha=0.4~1.0
      expect(renderer.currentAlpha, closeTo(1.0, 0.01));
    });

    test('整行 alpha 在 inactive 时保持 0.2（SOLID 暗态）', () {
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      // 即使 tick，alpha 仍保持 0.2（目标也是 0.2，无变化）
      for (int i = 0; i < 100; i++) {
        renderer.tick(0.016);
      }
      expect(renderer.currentAlpha, closeTo(0.2, 1e-9));
    });

    test('scale 参数影响 alpha 计算（与 WordRenderer 公式一致）', () {
      // isActive=true，scale 不同 → dynamicBrightAlpha 不同
      // factor = clamp01((scale - inactiveScale) / (activeScale - inactiveScale))
      // dynamicBrightAlpha = factor * 0.8 + 0.2
      final r1 = LineRenderer()
        ..setLineState(
          isActive: true,
          scale: LyricLayout.activeScale,
        ); // factor=1 → 1.0
      final r2 = LineRenderer()
        ..setLineState(
          isActive: true,
          scale: LyricLayout.inactiveScale,
        ); // factor=0 → 0.2
      final midScale =
          (LyricLayout.inactiveScale + LyricLayout.activeScale) / 2;
      final r3 = LineRenderer()
        ..setLineState(isActive: true, scale: midScale); // factor=0.5 → 0.6

      for (int i = 0; i < 100; i++) {
        r1.tick(0.016);
        r2.tick(0.016);
        r3.tick(0.016);
      }
      // r1: scale=1.0 → dynamicBright=1.0
      expect(r1.currentAlpha, closeTo(1.0, 0.01));
      // r2: inactiveScale → dynamicBright=0.2
      expect(r2.currentAlpha, closeTo(0.2, 0.01));
      // r3: 两档 scale 中点 → dynamicBright=0.6
      expect(r3.currentAlpha, closeTo(0.6, 0.01));
    });
  });

  // ==================== 8. 多行自动换行 ====================
  group('多行自动换行', () {
    test('换行行从主行底开始且用 0.8x 行高（不重叠）', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      // 窄视口强制换行成多行：Ahem 测试字体每字符宽 = fontSize = 15，
      // maxWidth=60 → 每视觉行 4 字，14 字 → 4 行
      const longLine = LyricLine(
        startTime: 0,
        duration: 4000,
        text: '这是一段足够长的中文歌词用于测试自动换行',
        words: [],
      );
      final canvas = RecordingCanvas();
      renderer.paintLine(canvas, ui.Offset.zero, longLine, 15, maxWidth: 60);
      final ys = canvas.drawParagraphOffsets.map((o) => o.dy).toList();
      // 确认确实换行成多行
      expect(ys.length, greaterThanOrEqualTo(3), reason: '长文本在窄视口下应自动换行为多行');
      final double mainLineHeight = 15 * LyricLayout.lineHeight;
      final double wrapLineHeight =
          mainLineHeight * LyricLayout.wrapLineHeightFactor;
      // 第 1 行（主行）：完整行高，从 offset.dy=0 开始
      expect(ys[0], closeTo(0, 1e-6));
      // 第 2 行：从主行底开始（不再是 0.8x 处，避免与主行行盒重叠）
      expect(ys[1], closeTo(mainLineHeight, 1e-6), reason: '第 2 行应从主行底部开始');
      // 第 3 行：再 +0.8x 行高（换行行之间紧凑但不重叠）
      if (ys.length > 2) {
        expect(
          ys[2],
          closeTo(mainLineHeight + wrapLineHeight, 1e-6),
          reason: '第 3 行应在第 2 行基础上加 0.8x 行高',
        );
      }
    });

    test('KRC 行按 word 累加换行（与当前行行数一致）', () {
      // 构造含英文/空格的 KRC 行：Ahem 下每字符宽 = fontSize = 15，
      // maxWidth=90 时逐字 6 字/行；该行 18 字符 → word 累加与 TextPainter 均 3 行
      // （用单词更宽的中英混合验证 word 累加路径生效）。
      const krcLine = LyricLine(
        startTime: 0,
        duration: 4000,
        text: 'I love you forever and always my dear',
        words: [
          LyricWord(startTime: 0, duration: 100, text: 'I '),
          LyricWord(startTime: 100, duration: 100, text: 'love'),
          LyricWord(startTime: 200, duration: 100, text: ' you'),
          LyricWord(startTime: 300, duration: 100, text: ' forever'),
          LyricWord(startTime: 400, duration: 100, text: ' and'),
          LyricWord(startTime: 500, duration: 100, text: ' always'),
          LyricWord(startTime: 600, duration: 100, text: ' my'),
          LyricWord(startTime: 700, duration: 100, text: ' dear'),
        ],
      );
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      // maxWidth=90：word 累加与 TextPainter 在空格/多词场景行数可能不同，
      // LineRenderer 必须与 measureLineHeight（word 累加）一致。
      final canvas = RecordingCanvas();
      renderer.paintLine(canvas, ui.Offset.zero, krcLine, 15, maxWidth: 90);
      final ys = canvas.drawParagraphOffsets.map((o) => o.dy).toList();
      // 逐 word 拼接行（word 累加），与 _wordAccumulateRowStarts 相同的逻辑：
      // 每行文本在窄宽度下拆行，断言行数 >= 2 且第 2 行从主行底开始
      expect(ys.length, greaterThanOrEqualTo(2), reason: 'KRC 长行应自动换行为多行');
      final double mainLineHeight = 15 * LyricLayout.lineHeight;
      expect(
        ys[1],
        closeTo(mainLineHeight, 1e-6),
        reason: 'KRC 行第 2 行也应从主行底开始',
      );
      // 关键断言：渲染行数必须等于「换行计划」行数——测量与绘制同源，
      // 不再复刻任何一份贪心公式（换行算法变更时这里不需要跟着改）。
      final int planRows = LyricWrapPlanner.forLine(
        krcLine,
        LyricLayout.mainStyle(15),
        90,
        balanced: LyricPreferences.instance.lineBalance,
      ).rowCount;
      expect(
        ys.length,
        planRows,
        reason: 'LineRenderer 非当前行行数必须等于换行计划行数（当前行/测量同源）',
      );
    });

    test('整行绘制的分组与对齐宽度必须等于换行计划', () {
      // 7 个单字 word，Ahem 15/字，maxWidth=55 → DP 分组 [2,2,3]（rowStarts [0,2,4]），贪心 [3,3,1]
      const seven = LyricLine(
        startTime: 0,
        duration: 4000,
        text: '一二三四五六七',
        words: [
          LyricWord(startTime: 0, duration: 100, text: '一'),
          LyricWord(startTime: 100, duration: 100, text: '二'),
          LyricWord(startTime: 200, duration: 100, text: '三'),
          LyricWord(startTime: 300, duration: 100, text: '四'),
          LyricWord(startTime: 400, duration: 100, text: '五'),
          LyricWord(startTime: 500, duration: 100, text: '六'),
          LyricWord(startTime: 600, duration: 100, text: '七'),
        ],
      );
      const fontSize = 15.0;
      const maxWidth = 55.0;
      const viewportWidth = 200.0;
      final plan = LyricWrapPlanner.forLine(
        seven,
        LyricLayout.mainStyle(fontSize),
        maxWidth,
        balanced: true,
      );
      expect(plan.rowStarts, <int>[0, 2, 4]);

      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      final canvas = RecordingCanvas();
      renderer.paintLine(
        canvas,
        ui.Offset.zero,
        seven,
        fontSize,
        maxWidth: maxWidth,
        alignment: DuetAlignment.center,
        viewportWidth: viewportWidth,
      );

      // 每视觉行一个 drawParagraph：行数与绘制起点都要跟计划走
      final ys = canvas.drawParagraphOffsets.map((o) => o.dy).toList();
      final xs = canvas.drawParagraphOffsets.map((o) => o.dx).toList();
      expect(ys.length, plan.rowCount);
      final mainLineHeight = fontSize * LyricLayout.lineHeight;
      final wrapLineHeight = mainLineHeight * LyricLayout.wrapLineHeightFactor;
      expect(ys[0], closeTo(0, 1e-6));
      expect(ys[1], closeTo(mainLineHeight, 1e-6));
      expect(ys[2], closeTo(mainLineHeight + wrapLineHeight, 1e-6));
      // 居中锚点用「计划里的行宽」算：分组错一行，x 就对不上
      for (int r = 0; r < plan.rowCount; r++) {
        expect(
          xs[r],
          closeTo((viewportWidth - plan.rowWidths[r]) / 2, 0.5),
          reason: '第 $r 行应按计划行宽居中，实际行宽来自贪心残留',
        );
      }
    });
  });

  // ==================== 10. 行退场淡出交接 ====================

  group('beginExitFadeFrom（行退场清晰层淡出，消除硬切）', () {
    LineRenderer createConvergedHidden() {
      final r = LineRenderer()
        ..setLineState(
          isActive: false,
          scale: LyricLayout.inactiveScale,
          blurFade: 1.0,
          blurActive: true,
        );
      // 收敛到"非当前行 + 高斯模糊全开"的不可见稳态（alpha 目标 0）
      for (int i = 0; i < 300; i++) {
        r.tick(0.016);
      }
      return r;
    }

    test('播种 alpha 并置位 isExitFading', () {
      final r = createConvergedHidden();
      expect(r.currentAlpha, closeTo(0, 1e-3));
      r.beginExitFadeFrom(0.8);
      expect(r.currentAlpha, 0.8);
      expect(r.isExitFading, isTrue);
      expect(r.isConverged, isFalse);
    });

    test('作废 setLineState 输入缓存，目标重算为 0 而非构造初值 0.2', () {
      final r = createConvergedHidden();
      r.beginExitFadeFrom(0.8);
      // 同样的输入：若输入缓存未作废会早退，_targetAlpha 停在 0.2
      r.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurFade: 1.0,
        blurActive: true,
      );
      expect(r.targetAlpha, closeTo(0, 1e-9));
    });

    test('退场时长约 1s：0.3s 时仍明显可见', () {
      final r = createConvergedHidden();
      r.beginExitFadeFrom(0.8);
      r.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurFade: 1.0,
        blurActive: true,
      );
      // 0.3s ≈ 19 帧：rate=6.7 → 0.8×e^-2.01 ≈ 0.108
      // 旧值 rate=18 时同一时刻只剩 0.0037，会被本断言挡住
      for (int i = 0; i < 19; i++) {
        r.tick(0.016);
      }
      expect(r.currentAlpha, greaterThan(0.05));
      expect(r.isExitFading, isTrue);
    });

    test('退场时长约 1s：1.0s 内衰减到吸附阈值并清除标志', () {
      final r = createConvergedHidden();
      r.beginExitFadeFrom(0.8);
      r.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurFade: 1.0,
        blurActive: true,
      );
      // 1.0s ≈ 63 帧：rate=6.7 → 0.8×e^-6.7 ≈ 0.00094 < alphaEpsilon(0.001)
      // → 吸附到 0、_isExitFading 清除
      for (int i = 0; i < 63; i++) {
        r.tick(0.016);
      }
      expect(r.currentAlpha, lessThan(0.002));
      expect(r.isExitFading, isFalse);
      // _isConverged 基于"本帧位移 < 1e-6"判定，吸附帧的位移仍是吸附前的量级，
      // 需再走一帧才置真（此时 alpha 已恒为 0）
      r.tick(0.016);
      expect(r.currentAlpha, 0);
      expect(r.isConverged, isTrue);
    });

    test('收敛到目标后自动清除 isExitFading', () {
      final r = createConvergedHidden();
      r.beginExitFadeFrom(0.8);
      r.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurFade: 1.0,
        blurActive: true,
      );
      for (int i = 0; i < 400; i++) {
        r.tick(0.016);
      }
      expect(r.currentAlpha, closeTo(0, 1e-3));
      expect(r.isExitFading, isFalse);
      expect(r.isConverged, isTrue);
    });
  });

  // ==================== 9. 翻译副行日历式翻转 ====================
  group('翻译副行翻转', () {
    // 副行文本 2 字，Ahem 下宽 2×14=28px < 200 → 恒为 1 个视觉行
    const lineWithTrans = LyricLine(
      startTime: 0,
      duration: 4000,
      text: '短句',
      words: [],
      translation: '译文',
    );

    /// 副行文字块高度 = 视觉行数 × 副行字号 × 副行行高（与渲染器口径一致）。
    double sublineHeight() {
      const double fontSize = 20;
      final int rows = LyricLayout.measureAuxRows('译文', fontSize, 200);
      return rows *
          LyricLayout.translationFontSize(fontSize) *
          LyricLayout.translationLineHeight;
    }

    test('副行就位（expand=1）时不施加画布变换，但副行照常绘制', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      renderer.translationExpand = 1.0;
      renderer.translationFade = 1.0;
      renderer.translationExiting = false;
      final canvas = RecordingCanvas();
      renderer.paintLine(
        canvas,
        ui.Offset.zero,
        lineWithTrans,
        20,
        maxWidth: 200,
        viewportWidth: 200,
      );
      expect(canvas.transforms, isEmpty, reason: '就位副行走直绘路径，零变换开销');
      expect(canvas.drawParagraphOffsets.length, 2, reason: '主行 1 次 + 副行 1 次');
    });

    test('入场中途绕副行底边翻转（锚线不动、方向为负）', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      renderer.translationExpand = 0.5;
      renderer.translationFade = 0.5;
      renderer.translationExiting = false;
      final canvas = RecordingCanvas();
      renderer.paintLine(
        canvas,
        ui.Offset.zero,
        lineWithTrans,
        20,
        maxWidth: 200,
        viewportWidth: 200,
      );
      expect(canvas.transforms, hasLength(1), reason: '翻转中恰好施加 1 次变换');

      final ui.Offset subOffset = canvas.drawParagraphOffsets.last;
      final Matrix4 m = Matrix4.fromFloat64List(canvas.transforms.single);
      // sublineWidth 传 0：本用例只校验锚线 y；锚点 x（透视投影中心）由
      // lyric_layout_subline_flip_test 的锚点与左右对称用例覆盖。
      final ui.Offset anchor = LyricLayout.sublineFlipAnchor(
        transX: subOffset.dx,
        sublineWidth: 0,
        transY: subOffset.dy,
        sublineHeight: sublineHeight(),
        exiting: false,
      );
      final double anchorY = anchor.dy;
      expect(
        anchorY,
        closeTo(subOffset.dy + sublineHeight(), 1e-6),
        reason: '入场锚线 = 副行底边',
      );
      final ui.Offset fixed = MatrixUtils.transformPoint(
        m,
        ui.Offset(123, anchorY),
      );
      expect(fixed.dx, closeTo(123, 1e-6));
      expect(fixed.dy, closeTo(anchorY, 1e-6), reason: '锚线是不动点');
    });

    test('淡入模式：中途无翻转变换，文字仍在槽位展开路径上', () {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      renderer.translationReveal = true;
      renderer.translationExiting = false;

      renderer.translationExpand = 0.5;
      renderer.translationFade = 0.5;
      final half = RecordingCanvas();
      renderer.paintLine(
        half,
        ui.Offset.zero,
        lineWithTrans,
        20,
        maxWidth: 200,
        viewportWidth: 200,
      );
      expect(half.transforms, isEmpty, reason: '淡入不做 3D 翻转');
      expect(half.drawParagraphOffsets.length, 2, reason: '主行 + 副行均应绘制');
      final double halfY = half.drawParagraphOffsets.last.dy;

      renderer.translationExpand = 1.0;
      renderer.translationFade = 1.0;
      final full = RecordingCanvas();
      renderer.paintLine(
        full,
        ui.Offset.zero,
        lineWithTrans,
        20,
        maxWidth: 200,
        viewportWidth: 200,
      );
      expect(full.transforms, isEmpty, reason: '就位态同样无画布变换');
      final double fullY = full.drawParagraphOffsets.last.dy;
      final double subH = LyricLayout.auxSubHeight(
        20,
        LyricLayout.measureAuxRows('译文', 20, 200),
      );
      expect(
        fullY - halfY,
        closeTo(subH * 0.5, 1e-6),
        reason: '中途位置必须由槽位展开进度决定（subH × (expand-1)）',
      );
    });

    test('出场绕副行顶边翻转，且压缩方向与入场相反', () {
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      renderer.translationExpand = 0.5;
      renderer.translationFade = 0.5;
      renderer.translationExiting = true;
      final canvas = RecordingCanvas();
      renderer.paintLine(
        canvas,
        ui.Offset.zero,
        lineWithTrans,
        20,
        maxWidth: 200,
        viewportWidth: 200,
      );
      expect(canvas.transforms, hasLength(1));

      final ui.Offset subOffset = canvas.drawParagraphOffsets.last;
      final Matrix4 m = Matrix4.fromFloat64List(canvas.transforms.single);
      final ui.Offset anchor = LyricLayout.sublineFlipAnchor(
        transX: subOffset.dx,
        sublineWidth: 0,
        transY: subOffset.dy,
        sublineHeight: sublineHeight(),
        exiting: true,
      );
      final double anchorY = anchor.dy;
      expect(anchorY, closeTo(subOffset.dy, 1e-6), reason: '出场锚线 = 副行顶边');
      final ui.Offset fixed = MatrixUtils.transformPoint(
        m,
        ui.Offset(0, anchorY),
      );
      expect(fixed.dy, closeTo(anchorY, 1e-6));

      // 锚线下方 d 处的点必须向锚线（上方）压缩：expand=0.5 的出场转角为
      // 63.6°（cos 0.44），12px 离轴点压缩约 6.7px，取 0.5px 下限即可区分
      // 「向锚线压缩」与「不动 / 外扩」。
      const double d = 12;
      final ui.Offset below = MatrixUtils.transformPoint(
        m,
        ui.Offset(0, anchorY + d),
      );
      expect(
        anchorY + d - below.dy,
        greaterThan(0.5),
        reason: '出场副行向顶边压缩（向上翻走）',
      );
    });
  });

  // ==================== 11. 折行布局缓存（折行掉帧修复） ====================
  group('折行布局缓存', () {
    // Ahem 测试字体每字符宽 = fontSize = 15，maxWidth=60 → 每视觉行 4 字，多行
    const longLine = LyricLine(
      startTime: 0,
      duration: 4000,
      text: '这是一段足够长的中文歌词用于测试自动换行',
      words: [],
    );
    const otherLongLine = LyricLine(
      startTime: 0,
      duration: 4000,
      text: '另一段同样足够长的中文歌词内容用于验证重排',
      words: [],
    );
    const double fontSize = 15;
    const double maxWidth = 60;

    int planRows(LyricLine l) => LyricWrapPlanner.forLine(
      l,
      LyricLayout.mainStyle(fontSize),
      maxWidth,
      balanced: LyricPreferences.instance.lineBalance,
    ).rowCount;

    /// 收敛到稳态 alpha（当前行），让 alpha 守卫不再逐帧翻转。
    void settle() {
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      for (int i = 0; i < 200; i++) {
        renderer.tick(0.016);
      }
    }

    test('首帧按视觉行数布局，同态第二帧零重排（缓存命中）', () {
      settle();
      final int rows = planRows(longLine);
      expect(rows, greaterThan(1), reason: '该文本在窄视口下必须折行');

      renderer.paintLine(
        RecordingCanvas(),
        ui.Offset.zero,
        longLine,
        fontSize,
        maxWidth: maxWidth,
      );
      final int afterFirst = renderer.debugRowLayoutCount;
      expect(afterFirst, rows, reason: '首帧每个视觉行各布局一次');

      renderer.paintLine(
        RecordingCanvas(),
        ui.Offset.zero,
        longLine,
        fontSize,
        maxWidth: maxWidth,
      );
      expect(
        renderer.debugRowLayoutCount,
        afterFirst,
        reason: '同态第二帧必须全部命中槽位缓存，零重排（折行掉帧根因修复）',
      );
    });

    test('alpha 变化后重新布局（颜色烘焙在 TextStyle 内）', () {
      settle();
      renderer.paintLine(
        RecordingCanvas(),
        ui.Offset.zero,
        longLine,
        fontSize,
        maxWidth: maxWidth,
      );
      final int afterFirst = renderer.debugRowLayoutCount;

      // 切到非当前行并 tick 让 alpha 明显偏离，颜色变化必须触发重排
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      for (int i = 0; i < 20; i++) {
        renderer.tick(0.016);
      }
      renderer.paintLine(
        RecordingCanvas(),
        ui.Offset.zero,
        longLine,
        fontSize,
        maxWidth: maxWidth,
      );
      expect(
        renderer.debugRowLayoutCount,
        greaterThan(afterFirst),
        reason: 'alpha 变化必须重排（颜色随 alpha 变化）',
      );
    });

    test('换到不同折行行后重新布局，且行数等于各自计划', () {
      settle();
      renderer.paintLine(
        RecordingCanvas(),
        ui.Offset.zero,
        longLine,
        fontSize,
        maxWidth: maxWidth,
      );
      final int afterFirst = renderer.debugRowLayoutCount;
      expect(afterFirst, planRows(longLine));

      renderer.paintLine(
        RecordingCanvas(),
        ui.Offset.zero,
        otherLongLine,
        fontSize,
        maxWidth: maxWidth,
      );
      expect(
        renderer.debugRowLayoutCount - afterFirst,
        planRows(otherLongLine),
        reason: '换行（不同 rowTexts）应重排，且重排次数 = 新行视觉行数',
      );
    });
  });

  // ==================== 行级颜色覆盖（当前行 / 上方已播行） ====================
  group('行级颜色覆盖', () {
    test('非当前行也使用调用方传入的覆盖色（不再按 isActive 门控）', () {
      // 「上方行使用已播颜色」开启时上方已播行 isActive=false，
      // 但仍必须用当前行的高亮色绘制。
      const int override = 0xFF3366CC;
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        activeColorValue: override,
      );
      renderer.paintLine(makeCanvas(), ui.Offset.zero, line, 20);
      expect(renderer.lastPaintedTextColorValue, equals(override));
    });

    test('未传覆盖色时回退主题歌词色', () {
      LyricLayout.textColorValue = 0xFF112233;
      addTearDown(() => LyricLayout.textColorValue = 0xFFFFFFFF);
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
      );
      renderer.paintLine(makeCanvas(), ui.Offset.zero, line, 20);
      expect(renderer.lastPaintedTextColorValue, equals(0xFF112233));
    });
  });
}

/// 记录 [ui.Canvas.drawParagraph] 位置与画布变换的测试画布（其余方法走 noSuchMethod 兜底）。
///
/// - [drawParagraphOffsets] 用于断言自动换行时每个视觉行的绘制 y 位置，
///   以及副行（翻译）的绘制原点；
/// - [transforms] 用于断言副行翻转施加了正确的画布变换（只记录 `transform`，
///   不记录 translate/scale，避免被主行的对齐变换干扰）。
class RecordingCanvas implements ui.Canvas {
  final List<ui.Offset> drawParagraphOffsets = <ui.Offset>[];

  /// 按调用顺序记录 `canvas.transform` 传入的 4x4 矩阵（column-major 副本）。
  final List<Float64List> transforms = <Float64List>[];

  @override
  void drawParagraph(ui.Paragraph paragraph, ui.Offset offset) {
    drawParagraphOffsets.add(offset);
  }

  @override
  void transform(Float64List matrix4) =>
      transforms.add(Float64List.fromList(matrix4));

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
