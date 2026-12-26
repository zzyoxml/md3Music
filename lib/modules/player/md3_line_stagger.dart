import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../../widgets/apple_lyrics/animation/line_stagger.dart';
import '../../widgets/apple_lyrics/animation/spring.dart';
import '../../widgets/apple_lyrics/layout/lyric_preferences.dart';

/// MD3 歌词的切行错峰：滚动仍由列表负责，这里只给每行叠加一个位移。
///
/// 位移 = 弹簧残留 + 等待期内的滚动抵消量（该行停在切行前的位置）。
class Md3LineStagger extends ChangeNotifier {
  Md3LineStagger(
    TickerProvider vsync, {
    required this.scrollOffset,
    required this.scrollTarget,
  }) {
    _ticker = vsync.createTicker(_onTick);
  }

  /// 列表当前滚动位置。
  final double Function() scrollOffset;

  /// 自动滚动正要到达的位置；没有在自动滚动时为 null。
  final double? Function() scrollTarget;

  late final Ticker _ticker;
  final Map<int, Spring> _springs = <int, Spring>{};
  final Set<int> _held = <int>{};
  int _startLine = 0;
  int _anchorLine = 0;
  double _scale = 1;
  double _holdScroll = 0;
  double _lastScroll = 0;
  double _velocity = 0;

  /// 上一次推进所在帧的时间戳。
  Duration _lastStamp = Duration.zero;

  /// 每次开始 / 归位 / 销毁递增，作废尚未执行的启动。
  int _generation = 0;

  double offsetOf(int line) {
    final double base = _springs[line]?.position ?? 0;
    return _held.contains(line) ? base + scrollOffset() - _holdScroll : base;
  }

  /// 切到 [anchor] 行。[firstVisible] 为切行后视口顶部的行，[layoutShift] 为
  /// 行高变化造成的位移（旧位置 − 新位置），一并交给错峰消化。
  void begin({
    required int anchor,
    required int firstVisible,
    required int end,
    required double Function(int line) layoutShift,
  }) {
    final bool fromCurrent = LyricPreferences.instance.staggerFromCurrentLine;
    if (!_ticker.isActive) _velocity = 0;
    _releaseHeld(-_velocity);
    _anchorLine = anchor;
    _startLine = fromCurrent
        ? math.max(0, anchor - 1)
        : math.min(anchor, firstVisible);
    final double step = LyricPreferences.instance.cascadeBaseStepMs;
    final double rawNeed = (anchor - _startLine) * step;
    _scale = fromCurrent
        ? 1
        : staggerScale(
            rawNeed,
            math.min(rawNeed, kStaggerCompWindowSteps * step),
          );
    final double scroll = scrollOffset();
    // 抵消基准是上一段滚动的终点：还没走完的部分由各行弹簧接着走完
    _holdScroll = scrollTarget() ?? scroll;
    _lastScroll = scroll;
    _springs.removeWhere((line, spring) => spring.isSettled || line >= end);
    final LineStaggerCursor cursor = _cursor();
    for (int i = _startLine; i < end; i++) {
      final double shift = layoutShift(i);
      if (shift != 0) {
        final Spring spring = _springOf(i);
        spring.setPosition(spring.position + shift, spring.velocity);
        spring.setTarget(0);
      }
      cursor.enter(i);
      // 不用等的行直接随列表滚动，按住一帧再放会凭空弹一下
      if (cursor.delayOf(i) > 0.01) {
        holdStaggeredLine(_springOf(i), _holdScroll - scroll, -_velocity);
        _held.add(i);
      }
      cursor.leave(i);
    }
    // 重启计时不能丢掉一帧，否则还在移动的行会停顿一下
    _lastStamp = SchedulerBinding.instance.currentFrameTimeStamp;
    if (_ticker.isActive) _ticker.stop();
    // 必须排在列表滚动动画之后启动：每帧先滚动、再推进位移，松开的那一帧
    // 才不会少算一帧滚动量（表现为顿一下）。滚动动画在本帧末启动。
    final int generation = ++_generation;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (generation == _generation && !_ticker.isActive) _ticker.start();
    });
  }

  /// 松开所有等待中的行，从当前位置平顺归位（用户按住列表、跳转时）。
  void release() => _releaseHeld(0);

  void _releaseHeld(double scrollVel) {
    if (_held.isEmpty) return;
    final double hold = scrollOffset() - _holdScroll;
    for (final int line in _held) {
      releaseStaggeredLine(_springOf(line), hold, scrollVel);
    }
    _held.clear();
  }

  /// 立即归位。
  void reset() {
    _generation++;
    if (_ticker.isActive) _ticker.stop();
    if (_held.isEmpty && _springs.isEmpty) return;
    _held.clear();
    _springs.clear();
    notifyListeners();
  }

  LineStaggerCursor _cursor() => LineStaggerCursor(
    anchorLine: _anchorLine,
    startLine: _startLine,
    accumulateFrom: _startLine,
    scale: _scale,
  );

  Spring _springOf(int line) =>
      _springs.putIfAbsent(line, createLineStaggerSpring);

  void _onTick(Duration elapsed) {
    final Duration stamp = SchedulerBinding.instance.currentFrameTimeStamp;
    final double dt = (stamp - _lastStamp).inMicroseconds / 1e6;
    _lastStamp = stamp;
    final double scroll = scrollOffset();
    _velocity = dt <= 0
        ? 0
        : ((scroll - _lastScroll) / dt).clamp(-4000.0, 4000.0);
    _lastScroll = scroll;

    for (final Spring spring in _springs.values) {
      spring.tick(dt);
    }
    if (_held.isNotEmpty && dt > 0) {
      final double elapsedMs = elapsed.inMicroseconds / 1000;
      final LineStaggerCursor cursor = _cursor();
      final int last = _held.reduce(math.max);
      for (int i = _startLine; i <= last; i++) {
        cursor.enter(i);
        if (_held.contains(i) && elapsedMs >= cursor.delayOf(i)) {
          releaseStaggeredLine(_springOf(i), scroll - _holdScroll, -_velocity);
          _held.remove(i);
        }
        cursor.leave(i);
      }
    }
    notifyListeners();
    if (_held.isEmpty && _springs.values.every((s) => s.isSettled)) {
      _springs.clear();
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    _generation++;
    _ticker.dispose();
    super.dispose();
  }
}
