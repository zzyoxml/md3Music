import 'dart:math' as math;

import '../layout/lyric_preferences.dart';
import 'spring.dart';

/// 切行错峰（各行先后跟上滚动）的共用算法，AM 与 MD3 两套歌词视图同源。
///
/// 两边的滚动与绘制方式不同，因此这里只放「第几行等多久」和「松开后怎么追上」。

/// 错峰起点在视口顶部且没有提前滚动时，当前行最多滞后这么多个步长；
/// 当前行以上的行等比压进同一窗口，保持自上而下的顺序。
const int kStaggerCompWindowSteps = 3;

/// 逐行偏移弹簧。
Spring createLineStaggerSpring() =>
    Spring(mass: 1.0, damping: 15.0, stiffness: 100.0, initialPosition: 0);

/// 等待期开始：该行不再跟随滚动，但要把上一段没走完的路走完。
///
/// 连续快速切行时，下方的行往往还在路上；就地按住会让它们突然停住，等轮到
/// 自己再起步（观感一顿一顿）。因此把上一段剩余的滚动距离 [remaining]
/// （当前滚动位置 − 上一段目标）与滚动速度交给弹簧，等待期内弹簧照常推进，
/// 抵消量以上一段目标为基准。本来就静止的行两者都为 0，保持不动。
void holdStaggeredLine(Spring spring, double remaining, double scrollVel) {
  spring.setPosition(
    spring.position + remaining,
    spring.velocity + scrollVel,
  );
  spring.setTarget(0);
}

/// 等待期结束：从当前抵消量接着弹回 0。
///
/// 等待期内该行不随滚动移动，注入 `-滚动速度` 才能让屏幕速度连续过渡。
void releaseStaggeredLine(Spring spring, double holdOffset, double scrollVel) {
  spring.setPosition(
    spring.position + holdOffset,
    spring.velocity - scrollVel,
  );
  spring.setTarget(0);
}

/// 从视口顶部开始错峰时，锚行以上延迟的压缩比：锚行恰好在 [desiredMs] 后释放。
double staggerScale(double rawNeedMs, double desiredMs) =>
    rawNeedMs > 0.01 ? (desiredMs / rawNeedMs).clamp(0.0, 1.0) : 1.0;

/// 自上而下逐行累加错峰延迟。每行依次调用 [enter] → [delayOf] → [leave]。
///
/// 锚行以上的延迟按 [scale] 压缩；越过锚行后步长逐行衰减，先密后疏。
class LineStaggerCursor {
  LineStaggerCursor({
    required this.anchorLine,
    required this.accumulateFrom,
    required int startLine,
    this.scale = 1.0,
  }) : _compMs = scale == 1.0
           ? 0.0
           : math.max(
               0.0,
               (anchorLine - startLine) *
                   LyricPreferences.instance.cascadeBaseStepMs *
                   (1 - scale),
             );

  /// 本轮必须对齐的行（通常是新的当前行）。
  final int anchorLine;

  /// 从该行开始累加延迟，之前的行不等待。
  final int accumulateFrom;
  final double scale;
  final double _compMs;

  final double _maxDelayMs = LyricPreferences.instance.cascadeMaxDelayMs;
  final double _decay = LyricPreferences.instance.cascadeStepDecay;
  double _stepMs = LyricPreferences.instance.cascadeBaseStepMs;
  double _delayMs = 0;

  void enter(int line) {
    if (line == anchorLine) _delayMs -= _compMs;
  }

  double delayOf(int line) => math.min(
    scale != 1.0 && line < anchorLine ? _delayMs * scale : _delayMs,
    _maxDelayMs,
  );

  void leave(int line) {
    if (line >= accumulateFrom) _delayMs += _stepMs;
    if (line >= anchorLine) _stepMs *= _decay;
  }
}
