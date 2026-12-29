import 'package:flutter/widgets.dart';
import 'package:md3music/widgets/apple_lyrics/animation/spring.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';

/// 歌词滚动控制器
///
/// 参照 spec.md "Requirement: 弹簧物理动画引擎" 与 tasks.md Task 11 实现。
/// 用 [Spring] 驱动 `posY`（垂直滚动偏移），使当前行的中心始终位于
/// 视口高度 [LyricLayout.alignPosition]=0.35 处（不是 0.5）。
///
/// 设计要点：
/// - `tick(dt)` 由外部驱动（外部 Widget 用 `AnimationController` + `addListener`
///   调用 `tick`），因此构造函数不需要 `vsync` 参数。
/// - 普通播放模式下，弹簧参数由相邻行间隔动态决定（间隔越短，弹簧越灵敏）。
/// - seeking/间奏模式下使用固定参数（stiffness=90, damping=15），更稳定。
/// - 用户手动滚动后 5000ms 自动回弹到当前行。
class LyricScrollController {
  LyricScrollController() {
    _posYSpring = Spring(
      mass: 1,
      stiffness: LyricLayout.posYSeekingStiffness,
      damping: LyricLayout.posYSeekingDamping,
      initialPosition: 0,
    );
  }

  /// posY 弹簧
  late final Spring _posYSpring;

  /// 视口高度（像素）
  double _viewportHeight = 0;

  /// 当前行索引，-1 表示未设置
  int _currentLineIndex = -1;

  /// 当前行高度（用于自动回弹时计算 targetY）
  double _currentLineHeight = 0;

  /// 当前行顶部 y（累加偏移，支持非均匀行高）
  ///
  /// 之前 `targetYForLine` 用 `lineTop = lineIndex * lineHeight` 线性假设，
  /// 启用自动换行后每行高度不同，需传入实际累加 lineTop。
  double _currentLineTop = 0;

  /// 用户是否正在拖动
  bool _isUserScrolling = false;

  /// 歌词选择模式期间抑制自动跟随与自动回弹。
  ///
  /// 置 true 时立即停住弹簧残余运动、保持当前画面位置不动，[setCurrentLine]
  /// 不再夺取滚动目标，[tick] 不再推进 5s 自动回弹倒计时——选择模式画面
  /// 静止供逐行选择；退出选择模式后置回 false 并清掉拖动标记。
  bool _suppressFollow = false;
  bool get suppressFollow => _suppressFollow;
  set suppressFollow(bool value) {
    if (_suppressFollow == value) return;
    _suppressFollow = value;
    if (value) {
      _posYSpring.setPosition(_posYSpring.position, 0);
    } else {
      // 选择期边缘自动滚动走 onUserScroll（置 _isUserScrolling），而长按松手
      // 不走垂直拖拽的 onUserScrollEnd；退出时必须清掉，否则后续 setCurrentLine
      // 会一直以为用户在拖动而拒绝跟随。
      _isUserScrolling = false;
    }
  }

  /// 自动回弹剩余倒计时（毫秒），<=0 且 _autoReturned=false 时表示等待回弹
  double _autoReturnRemainingMs = 0;

  /// 是否已自动回弹（避免在倒计时结束后重复 setTarget）
  bool _autoReturned = true;

  /// 自动回弹触发回调：5s 倒计时结束、弹簧开始回弹时调用。
  ///
  /// 外部（AppleLyricsView）可监听此回调来恢复歌词模糊效果。
  VoidCallback? onAutoReturn;

  /// 是否已完成"首次定位瞬移"。
  ///
  /// 新建控制器（重新进入歌词页 / 切歌）时弹簧位置从 0（歌词顶部）出发，
  /// 若直接 setTarget 会看到"从顶部一路滚动到当前行"的长动画。
  /// 首次 setCurrentLine 且视口已就绪时用 setPosition 瞬移到位，避免该动画。
  bool _initialJumpDone = false;

  /// 当前弹簧 stiffness（用于测试与外部诊断）
  double _currentStiffness = LyricLayout.posYSeekingStiffness;

  /// 当前弹簧 damping（用于测试与外部诊断）
  double _currentDamping = LyricLayout.posYSeekingDamping;

  // P1-D：弹簧参数计算缓存。
  // _applySpringParams 由 _onTick 每帧调用，而普通模式的 stiffness 计算
  // 依赖 math.pow（posYNormalStiffness），intervalMs 只在当前行切换时变化。
  // 三个输入未变时直接早退，跳过 pow 与 setParams，每帧省一次 pow + 若干比较。
  bool _cachedIsSeeking = false;
  int _cachedIntervalMs = -1;
  bool _cachedIsInterludeActive = false;
  bool _cachedIsEndOfSong = false;

  /// 视口高度
  double get viewportHeight => _viewportHeight;

  /// 当前行索引
  int get currentLineIndex => _currentLineIndex;

  /// 用户是否正在手动拖动歌词
  bool get isUserScrolling => _isUserScrolling;

  /// 是否在等待自动回弹（用户松手后、倒计时结束前）。
  ///
  /// 选择模式（suppressFollow）下倒计时被 tick 冻结，若不在此排除，
  /// 该值恒 true → isConverged 恒 false → 视图 Ticker 满帧空转。
  bool get isWaitingForAutoReturn =>
      !_isUserScrolling &&
      !_autoReturned &&
      !suppressFollow &&
      _autoReturnRemainingMs > 0;

  /// v3 优化：scroll controller 是否已收敛
  /// （无用户滚动、无等待回弹、posY 弹簧已稳定）。
  /// 用于 AppleLyricsView 判断是否可以停止 Ticker。
  bool get isConverged =>
      !isUserScrolling && !isWaitingForAutoReturn && _posYSpring.isSettled;

  /// posY 弹簧是否已静止。
  ///
  /// 供省电模式区分"松手后仍在惯性滑行"（弹簧未静止，需保持 120Hz 顺滑）
  /// 与"惯性已停、仅等待自动回弹倒计时"（弹簧静止，画面不动，可锁 60fps）。
  bool get isPosYSpringSettled => _posYSpring.isSettled;

  /// 当前 posY（用于绘制时偏移）
  double get posY => _posYSpring.position;

  /// 当前弹簧目标（用于测试与外部诊断）
  double get currentTarget => _posYSpring.target;

  /// 当前弹簧 stiffness（用于测试）
  double get currentStiffness => _currentStiffness;

  /// 当前弹簧 damping（用于测试）
  double get currentDamping => _currentDamping;

  /// 设置视口尺寸
  void setViewportSize(Size size) {
    _viewportHeight = size.height;
  }

  /// 设置当前行
  ///
  /// [isSeeking] 为 true 时使用固定弹簧参数（stiffness=90, damping=15）；
  /// 为 false 时使用动态参数（基于 [intervalMs]）。
  ///
  /// [isInterludeActive] 为 true 时使用更柔和的弹簧参数（stiffness=40, damping=10），
  /// 让间奏结束时歌词跟随占位收起更柔软（约 500ms 到位而非瞬移）。
  /// 优先级：isSeeking > isInterludeActive > 普通模式。
  ///
  /// [intervalMs] 为下一行 startTime - 当前行 endTime，仅 [isSeeking]=false
  /// 时用于计算动态 stiffness。会被 clamp 到 [100, 800]。
  ///
  /// [lineHeight] 为当前行的总高度（含 padding 与自动换行高度），
  /// 用于计算 targetY。
  ///
  /// [lineTop] 为当前行顶部 y（前面所有行高度的累加），用于自动换行场景。
  /// 默认 -1 表示用线性假设 `lineTop = lineIndex * lineHeight`。
  ///
  /// [snap] 为 true 时跳过弹簧过渡，直接瞬移到目标位置（快速连切兜底）。
  /// 与首次定位一样只在视口就绪且用户未拖动时生效。
  ///
  /// **重要**：用户正在拖动歌词时（[onUserScroll] 后到 5000ms 回弹前），
  /// 不调用 `setTarget`，避免覆盖用户手动滚动位置导致瞬间回弹。
  /// 仅更新 `_currentLineIndex` 和 `_currentLineHeight`，等用户松手 5s 后
  /// 由 [_returnToCurrentLine] 自动对齐到最新行。
  void setCurrentLine(
    int index, {
    required bool isSeeking,
    required double lineHeight,
    int intervalMs = 0,
    double lineTop = -1,
    bool isInterludeActive = false,
    bool isEndOfSong = false,
    bool snap = false,
  }) {
    _currentLineIndex = index;
    _currentLineHeight = lineHeight;
    _currentLineTop = lineTop >= 0 ? lineTop : index * lineHeight;
    _applySpringParams(isSeeking, intervalMs, isInterludeActive, isEndOfSong);
    // 用户滚动期间不强制 setTarget，等 5s 倒计时结束后自动回弹到最新行
    if (!_isUserScrolling && _autoReturned && !suppressFollow) {
      final double targetY = targetYForLine(index, lineHeight, lineTop: lineTop);
      if (snap && _viewportHeight > 0) {
        // 快速连切兜底：直接切行，不产生弹簧过渡
        _initialJumpDone = true;
        _posYSpring.setPosition(targetY, 0);
      } else if (!_initialJumpDone && _viewportHeight > 0) {
        // 首次定位：直接瞬移到当前行（setPosition 会把 target 同步为当前位置），
        // 避免弹簧从顶部 0 一路滚动到当前行的动画
        _initialJumpDone = true;
        _posYSpring.setPosition(targetY, 0);
      } else {
        _posYSpring.setTarget(targetY);
      }
    }
  }

  /// 切歌（lines 变化）后复位"首次定位"状态，让新歌的首次定位直接瞬移。
  void resetInitialJump() {
    _initialJumpDone = false;
  }

  /// 应用弹簧参数
  ///
  /// - 曲终模式（P2-4）：固定 stiffness=140, damping=22（LyricKt `medium`）
  /// - seeking 模式：固定 stiffness=90, damping=15
  /// - 间奏模式：固定 stiffness=40, damping=10（更柔和，跟随占位收起）
  /// - 普通模式：stiffness = LyricLayout.posYNormalStiffness(intervalMs)，
  ///   damping = LyricLayout.posYNormalDamping(stiffness)
  ///
  /// 优先级：曲终 > seeking > 间奏 > 普通。曲终最高，因为它是明确的终态，
  /// 不该被暂停态的 seeking 参数覆盖。
  void _applySpringParams(bool isSeeking, int intervalMs,
      [bool isInterludeActive = false, bool isEndOfSong = false]) {
    // P1-D: 输入未变时直接早退（_onTick 每帧调用，intervalMs 只在行切换时变）。
    // 跳过 math.pow（posYNormalStiffness）与 setParams；参数未变时 setParams
    // 本就无效果（运动中才重新初始化求解器），早退不改变弹簧行为。
    if (isSeeking == _cachedIsSeeking &&
        intervalMs == _cachedIntervalMs &&
        isInterludeActive == _cachedIsInterludeActive &&
        isEndOfSong == _cachedIsEndOfSong) {
      return;
    }
    _cachedIsSeeking = isSeeking;
    _cachedIntervalMs = intervalMs;
    _cachedIsInterludeActive = isInterludeActive;
    _cachedIsEndOfSong = isEndOfSong;

    if (isEndOfSong) {
      // 曲终优先级最高：无论播放/暂停，末行都用同一套稳定参数收敛停住。
      // 若让 seeking 抢先，暂停态（isSeeking=true）会把曲终参数覆盖成 90/15，
      // 末行在收尾处会继续微动。
      _currentStiffness = LyricLayout.posYEndOfSongStiffness;
      _currentDamping = LyricLayout.posYEndOfSongDamping;
    } else if (isSeeking) {
      _currentStiffness = LyricLayout.posYSeekingStiffness;
      _currentDamping = LyricLayout.posYSeekingDamping;
    } else if (isInterludeActive) {
      _currentStiffness = 40;
      _currentDamping = 10;
    } else {
      _currentStiffness = LyricLayout.posYNormalStiffness(intervalMs);
      _currentDamping = LyricLayout.posYNormalDamping(_currentStiffness);
    }
    _posYSpring.setParams(
      mass: 1,
      stiffness: _currentStiffness,
      damping: _currentDamping,
    );
  }

  /// 计算某行的目标 posY
  ///
  /// 公式：`targetY = -(lineTop + lineHeight/2 - viewportHeight * alignPosition)`
  ///
  /// 负号因为滚动是反向偏移（posY 越负，内容越往上）。
  ///
  /// [lineTop] 默认 -1 表示用线性假设 `lineTop = lineIndex * lineHeight`；
  /// 自动换行场景下需传入实际累加 lineTop（前面所有行高度之和）。
  ///
  /// 例：viewport=600, lineHeight=40, lineIndex=0, alignPosition=0.35
  ///   → targetY = -(0 + 20 - 210) = 190
  double targetYForLine(int lineIndex, double lineHeight, {double lineTop = -1}) {
    final double top = lineTop >= 0 ? lineTop : lineIndex * lineHeight;
    final double raw =
        -(top + lineHeight / 2 - _viewportHeight * LyricLayout.alignPosition);
    return LyricLayout.clampTargetYToKeepLineTopVisible(
      targetY: raw,
      lineTop: top,
      viewportHeight: _viewportHeight,
    );
  }

  /// 用户手动滚动（拖动）
  ///
  /// 直接修改 spring 的 position（不通过 setTarget），并重置 5000ms 倒计时。
  /// 在倒计时结束前若用户停止滚动，将自动回弹到当前行的 targetY。
  void onUserScroll(double delta) {
    // setPosition 会把 target 同步设为当前 position，弹簧暂时不会回弹；
    // 等 5000ms 倒计时结束后再 setTarget 触发回弹。
    _posYSpring.setPosition(_posYSpring.position + delta, 0);
    _isUserScrolling = true;
    _autoReturnRemainingMs = LyricLayout.autoReturnMs.toDouble();
    _autoReturned = false;
  }

  /// 鼠标滚轮滚动（桌面端）：滚轮没有跟手过程，直接把滚动量累加进弹簧
  /// 目标，由弹簧平滑滚过去；同样重置 5s 自动回弹倒计时。
  ///
  /// 不置 [_isUserScrolling]：滚轮一格没有按住拖动语义，且倒计时期间
  /// `_autoReturned=false`，[setCurrentLine] 本就不会夺走滚动位置。
  /// delta 为正 = 内容向下滚（看后面的行，posY 减小）。
  void onUserWheelScroll(double delta) {
    _posYSpring.setTarget(_posYSpring.target + delta);
    _autoReturnRemainingMs = LyricLayout.autoReturnMs.toDouble();
    _autoReturned = false;
  }

  /// 用户滚动结束
  ///
  /// 从此时起开始 5000ms 倒计时，到时自动回弹到当前行。
  ///
  /// **惯性滚动（AMLL 标准）**：松手时根据 [velocity] 计算惯性距离，
  /// 让歌词继续滑动一段再停下，营造自然物理感。
  /// - velocity 单位：px/s（来自 DragEndDetails.velocity.pixelsPerSecond.dy）
  /// - 惯性距离 = velocity * 0.3s，clamp 到 [-300, 300] px
  /// - 用 spring 的 velocity 注入 + target 偏移实现衰减
  void onUserScrollEnd({double velocity = 0}) {
    _isUserScrolling = false;

    // 注入惯性：松手时根据速度让歌词继续滑动一段距离
    // 距离 = velocity * 0.3s，clamp 到 ±300px（AMLL 标准 200-400px）
    final double inertiaDistance =
        (velocity * 0.3).clamp(-300.0, 300.0);
    if (!suppressFollow && inertiaDistance.abs() > 5) {
      // 用当前位置 + 惯性距离作为新 target，并注入速度
      // setPosition 会把 target 设为 position，所以先 setPosition 注入速度，
      // 再 setTarget 偏移 target（setTarget 会保留当前 velocity）
      final double currentPos = _posYSpring.position;
      _posYSpring.setPosition(currentPos, velocity);
      _posYSpring.setTarget(currentPos + inertiaDistance);
    }

    // 仅在尚未回弹时重置倒计时
    if (!_autoReturned) {
      _autoReturnRemainingMs = LyricLayout.autoReturnMs.toDouble();
    }
  }

  /// 推进动画，返回是否需要重绘
  ///
  /// 返回 true 表示 spring 仍在运动或即将开始运动，需要重绘；false 表示已稳定。
  /// 同时负责推进自动回弹倒计时（用户停止滚动后 5000ms）。
  bool tick(double dt) {
    // 推进自动回弹倒计时（仅在用户停止滚动且尚未回弹时）
    if (!_isUserScrolling &&
        !_autoReturned &&
        _autoReturnRemainingMs > 0 &&
        !suppressFollow) {
      _autoReturnRemainingMs -= dt * 1000;
      if (_autoReturnRemainingMs <= 0) {
        _autoReturnRemainingMs = 0;
        _returnToCurrentLine();
      }
    }

    _posYSpring.tick(dt);
    return !_posYSpring.isSettled;
  }

  /// 自动回弹到当前行的 targetY
  void _returnToCurrentLine() {
    _autoReturned = true;
    onAutoReturn?.call();
    if (_currentLineIndex < 0 || _currentLineHeight <= 0) return;
    final double targetY = targetYForLine(
      _currentLineIndex,
      _currentLineHeight,
      lineTop: _currentLineTop,
    );
    _posYSpring.setTarget(targetY);
  }

  /// 立即回弹到当前行（不等剩余的自动回弹倒计时）。
  ///
  /// 退出歌词选择模式时使用：选择期间画面静止（[suppressFollow] 冻结了
  /// 跟随与回弹），关闭后应立即回到当前行而非等倒计时到期。弹簧平滑滚回
  /// （setTarget，非瞬移）；[onAutoReturn] 照常触发（模糊恢复等挂此回调）。
  /// 选择模式切层重排行位时整体平移滚动位置（保持按下行在屏幕上原位不动），
  /// 仅在抑制跟随期间生效，平移后目标同步为当前位置。
  void shiftPosition(double delta) {
    if (!_suppressFollow || delta == 0) return;
    _posYSpring.setPosition(_posYSpring.position + delta, 0);
  }

  void returnToCurrentLineNow() {
    _returnToCurrentLine();
    _autoReturnRemainingMs = 0;
  }

  /// 判断手势是否为点击
  ///
  /// 移动总距离 < [LyricLayout.clickThresholdPx]=10px 视为点击。
  bool isClickGesture(double totalDelta) {
    return totalDelta.abs() < LyricLayout.clickThresholdPx;
  }

  /// 设置普通/seeking 模式
  ///
  /// 切换模式时会立即应用对应的弹簧参数。
  /// [isSeeking]=true 使用固定参数（90, 15）；
  /// false 使用普通模式默认参数（intervalMs=0 → clamp 到 100，stiffness=220）。
  void setSeekingMode(bool isSeeking) {
    _applySpringParams(isSeeking, 0, false);
  }

  /// 释放资源
  ///
  /// Spring 是纯 Dart 对象，无需显式释放，但保留 dispose 以便未来扩展
  /// （如内部添加 Ticker/AnimationController 时在此释放）。
  void dispose() {
    _currentLineIndex = -1;
    _viewportHeight = 0;
    _currentLineHeight = 0;
    _currentLineTop = 0;
    _autoReturned = true;
    suppressFollow = false;
    _autoReturnRemainingMs = 0;
    _initialJumpDone = false;
    _suppressFollow = false;
  }
}
