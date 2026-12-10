/// P3-1「gap 保持」单测。
///
/// 钉住核心语义（对齐 AMLL `WebMaskAnimator` 的 gaps hold the previous
/// position）：字间空白期间扫光前端**停在上一字末尾等**，而不是瞬移到下一字。
///
/// 同时保证零回归：无时间信息时 `frontXByTime` 退回原相位域行为。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/renderers/lyric_sweep_fill.dart';

void main() {
  // 三个字：x=[10,30] t=[0,1000]、x=[100,120] t=[2000,3000]、
  //          x=[200,220] t=[3000,4000]
  // 关键：第 1 字与第 2 字之间有 1000ms 的大间隙（1000~2000）。
  final timedPath = LyricSweepPath(<LyricInkSpan>[
    const LyricInkSpan(10, 30, beginMs: 0, endMs: 1000),
    const LyricInkSpan(100, 120, beginMs: 2000, endMs: 3000),
    const LyricInkSpan(200, 220, beginMs: 3000, endMs: 4000),
  ]);

  group('frontXByTime —— gap 保持', () {
    test('有时间信息时 hasTiming 为 true', () {
      expect(timedPath.hasTiming, isTrue);
    });

    test('无时间信息时退回相位域（零回归）', () {
      final untimed = LyricSweepPath(<LyricInkSpan>[
        const LyricInkSpan(10, 30),
        const LyricInkSpan(100, 120),
      ]);
      expect(untimed.hasTiming, isFalse);
      // 相位 1.0 → 行末外扩 feather/2，与 frontX 一致
      expect(
        untimed.frontXByTime(9999, lineStartMs: 0, feather: 8),
        closeTo(untimed.frontX(1.0, feather: 8), 1e-9),
      );
    });

    test('段内按时间线性插值', () {
      // 第 1 字中段（t=500，进度 0.5）→ x = 10 + 20*0.5 = 20
      expect(timedPath.frontXByTime(500, lineStartMs: 0, feather: 0),
          closeTo(20, 1e-9));
    });

    test('间隙期间停在上一字末尾（核心语义）', () {
      // t=1500 落在 1000~2000 的间隙里
      final double x = timedPath.frontXByTime(1500, lineStartMs: 0, feather: 0);
      expect(x, closeTo(30, 1e-9),
          reason: '间隙应保持在第 1 字末尾（x=30），不得瞬移到第 2 字（x=100）');

      // 间隙末尾（t=1999）仍在同一位置
      expect(timedPath.frontXByTime(1999, lineStartMs: 0, feather: 0),
          closeTo(30, 1e-9));
    });

    test('对照：相位域模型在同一时刻会瞬移（证明改动有意义）', () {
      // 相位域下，第 1 字结束后的相位已推进到下一段
      final double phaseDomain = timedPath.frontX(0.5, feather: 0);
      expect(phaseDomain, greaterThan(90),
          reason: '相位域模型在 0.5 相位已跨到第 2 字附近（瞬移）');
    });

    test('第 2 字开始后恢复正常推进', () {
      // t=2500 在第 2 字内，进度 0.5 → x = 100 + 20*0.5 = 110
      expect(timedPath.frontXByTime(2500, lineStartMs: 0, feather: 0),
          closeTo(110, 1e-9));
    });

    test('尚未开始：停在首字起点之前 feather/2', () {
      final double x = timedPath.frontXByTime(-100, lineStartMs: 0, feather: 8);
      expect(x, closeTo(10 - 4, 1e-9));
    });

    test('全部播完：光带完整退出到行末 + feather/2', () {
      final double x = timedPath.frontXByTime(9999, lineStartMs: 0, feather: 8);
      expect(x, closeTo(220 + 4, 1e-9));
    });

    test('间隙内的前端位置单调不回退', () {
      double prev = -1;
      for (int t = 0; t <= 4500; t += 50) {
        final double x = timedPath.frontXByTime(t, lineStartMs: 0, feather: 8);
        expect(x, greaterThanOrEqualTo(prev - 1e-9),
            reason: 't=$t 时前端回退了：$prev -> $x');
        prev = x;
      }
    });
  });

  group('区间合并保留时间包络', () {
    test('重叠区间合并后仍带时间范围（相位域合并不受影响）', () {
      final merged = LyricSweepPath(<LyricInkSpan>[
        const LyricInkSpan(0, 10, beginMs: 0, endMs: 500),
        const LyricInkSpan(5, 20, beginMs: 400, endMs: 900),
      ]);
      expect(merged.spanCount, 1);
      expect(merged.hasTiming, isTrue);
    });
  });

  group('逐字相接必须按字推进（回归：下一个字整体提亮）', () {
    // 三个字**首尾相接**（无墨迹间隙，逐字歌词的常态）：
    // x=[0,20] t=[0,500]、x=[20,40] t=[500,1000]、x=[40,60] t=[1000,1500]
    final adjacent = LyricSweepPath(<LyricInkSpan>[
      const LyricInkSpan(0, 20, beginMs: 0, endMs: 500),
      const LyricInkSpan(20, 40, beginMs: 500, endMs: 1000),
      const LyricInkSpan(40, 60, beginMs: 1000, endMs: 1500),
    ]);

    test('相接区间不会被合并成整段（否则时间包络退化）', () {
      // 相位域仍会合并（墨迹相接），但时间采样用的是未合并的逐字区间
      expect(adjacent.hasTiming, isTrue);
    });

    test('第 1 字内推进到该字中段，不得跑到行尾', () {
      final double x = adjacent.frontXByTime(250, lineStartMs: 0, feather: 0);
      expect(x, closeTo(10, 1e-9),
          reason: 't=250 是第 1 字中点，x 应为 10，而不是被推到行尾');
    });

    test('第 2 字开始瞬间只推进到第 2 字起点，不得整体提亮后续字', () {
      final double x = adjacent.frontXByTime(500, lineStartMs: 0, feather: 0);
      expect(x, closeTo(20, 1e-9),
          reason: 't=500 恰为第 2 字起点，x 应为 20（第 2 字起点），'
              '不能因为合并整段而跳到更后面');
    });

    test('每个字的中点都落在该字内部（逐字推进正确）', () {
      for (final ({int t, double expected}) c in <({int t, double expected})>[
        (t: 250, expected: 10),
        (t: 750, expected: 30),
        (t: 1250, expected: 50),
      ]) {
        expect(adjacent.frontXByTime(c.t, lineStartMs: 0, feather: 0),
            closeTo(c.expected, 1e-9),
            reason: 't=${c.t} 应落在对应字内部');
      }
    });

    test('零时长字不阻塞推进（不会把前端卡在它之前）', () {
      // 中间夹一个零时长字（begin==end）
      final withZero = LyricSweepPath(<LyricInkSpan>[
        const LyricInkSpan(0, 20, beginMs: 0, endMs: 500),
        const LyricInkSpan(20, 30, beginMs: 500, endMs: 500),
        const LyricInkSpan(30, 50, beginMs: 500, endMs: 1000),
      ]);
      // t=600 时零时长字已"完成"，应推进到第 3 字内部，而不是停在 x=20
      final double x =
          withZero.frontXByTime(600, lineStartMs: 0, feather: 0);
      expect(x, greaterThan(20),
          reason: '零时长字不应把前端卡住；实际 x=$x');
    });

    test('非均匀字时长：必须按各自时长推进（合并整段会算错）', () {
      // 三字等宽（20px），但时长差异极大：500 / 2500 / 500 ms
      // 合并整段后时间包络 [0,3500] 按墨迹均摊 → 每字都占 1/3 时间，
      // 与真实时长脱节；逐字推进才能对齐。
      final nonUniform = LyricSweepPath(<LyricInkSpan>[
        const LyricInkSpan(0, 20, beginMs: 0, endMs: 500),
        const LyricInkSpan(20, 40, beginMs: 500, endMs: 3000),
        const LyricInkSpan(40, 60, beginMs: 3000, endMs: 3500),
      ]);
      // t=2000 在第 2 字内部（500~3000），进度 (2000-500)/2500 = 0.6
      // → x = 20 + 20*0.6 = 32
      expect(nonUniform.frontXByTime(2000, lineStartMs: 0, feather: 0),
          closeTo(32, 1e-9),
          reason: '第 2 字很长，t=2000 时前端应停在该字 60% 处（x=32），'
              '若按合并整段均摊会算成 x≈34.3 或更远');
      // 对照：合并整段均摊会得到的值明显不同
      final double mergedWouldBe = 60 * (2000 / 3500);
      expect((mergedWouldBe - 32).abs(), greaterThan(1.0),
          reason: '该用例能区分「逐字推进」与「合并均摊」两种实现');
    });
  });
}
