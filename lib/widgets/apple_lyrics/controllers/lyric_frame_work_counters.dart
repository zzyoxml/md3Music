/// 歌词渲染的帧工作量计数器（P1-6）。
///
/// 目的：把「静止帧零工作」从人工真机验证（`dumpsys gfxinfo`）变成**可在测试里
/// 断言的回归护栏**——`apple_lyrics_view.dart` 体量大，任何改动都可能悄悄引入
/// 每帧开销。
///
/// 设计约束（对齐 LyricKt `NativeLyricsView.FrameWorkCounters`）：
/// - **生产零开销**：视图持有一个可空的 `LyricFrameWorkCounters?`，默认 `null`；
///   计数方法全部对 null 早退，不分配、不计算字符串。
/// - **测试可快照**：`snapshot()` 返回不可变快照，`reset()` 清空，
///   断言直接比较两个快照的差值。
///
/// 本文件是纯 Dart，不依赖 Flutter，便于单测。
library;

/// 不可变的计数器快照（一次读取的全部计数值）。
class LyricFrameWorkSnapshot {
  const LyricFrameWorkSnapshot({
    required this.frames,
    required this.geometryRecomputes,
    required this.geometryCacheHits,
    required this.wrapPlanCacheHits,
    required this.wrapPlanCacheMisses,
    required this.blurBakes,
    required this.blurBakeQueuePumps,
    required this.blurBakeSkippedByBudget,
    required this.fadeLayers,
    required this.rendererPrunes,
    required this.hitTestScans,
    required this.cascadeRounds,
    required this.cascadeReleases,
    required this.springTicks,
    required this.saveLayers,
    required this.maxExtraLayoutPixels,
  });

  /// `_onTick` 执行次数。
  final int frames;

  /// `_recomputeLineHeightsIfNeeded` **未命中**（真正重算）次数。
  final int geometryRecomputes;

  /// `_recomputeLineHeightsIfNeeded` **命中**（早退）次数。
  final int geometryCacheHits;

  /// 换行计划缓存命中次数。
  final int wrapPlanCacheHits;

  /// 换行计划缓存未命中次数。
  final int wrapPlanCacheMisses;

  /// 模糊图烘焙完成次数。
  final int blurBakes;

  /// 模糊烘焙队列被驱动泵空的次数。
  final int blurBakeQueuePumps;

  /// 因帧预算/生命周期/不可见而跳过的烘焙次数。
  final int blurBakeSkippedByBudget;

  /// 边界渐隐 `saveLayer` 次数（只对落在渐隐带里的行发生）。
  final int fadeLayers;

  /// 渲染器 / 模糊缓存 prune 次数。
  final int rendererPrunes;

  /// `_hitTestLineAt` 调用次数（当前 O(N)，应监控）。
  final int hitTestScans;

  /// 级联错峰轮次开启次数。
  final int cascadeRounds;

  /// 级联错峰释放次数。
  final int cascadeReleases;

  /// 逐行弹簧 tick 次数（窗口内）。
  final int springTicks;

  /// `canvas.saveLayer` 总次数（含渐隐 / 交叉淡化 / 着色）。
  final int saveLayers;

  /// 单帧最大额外布局像素（LyricKt 用它验证点击跳转的预布局量）。
  final int maxExtraLayoutPixels;

  @override
  String toString() => 'LyricFrameWorkSnapshot(frames: $frames, '
      'geometryRecomputes: $geometryRecomputes, '
      'geometryCacheHits: $geometryCacheHits, '
      'wrapPlan: $wrapPlanCacheHits/$wrapPlanCacheMisses, '
      'blurBakes: $blurBakes, blurPumps: $blurBakeQueuePumps, '
      'blurSkipped: $blurBakeSkippedByBudget, fadeLayers: $fadeLayers, '
      'prunes: $rendererPrunes, hitTestScans: $hitTestScans, '
      'cascade: $cascadeRounds/$cascadeReleases, springTicks: $springTicks, '
      'saveLayers: $saveLayers, maxExtraLayoutPixels: $maxExtraLayoutPixels)';
}

/// 可变的计数器累加器。视图侧默认为 `null`（零开销），测试开一个实例即可。
class LyricFrameWorkCounters {
  LyricFrameWorkCounters();

  int _frames = 0;
  int _geometryRecomputes = 0;
  int _geometryCacheHits = 0;
  int _wrapPlanCacheHits = 0;
  int _wrapPlanCacheMisses = 0;
  int _blurBakes = 0;
  int _blurBakeQueuePumps = 0;
  int _blurBakeSkippedByBudget = 0;
  int _fadeLayers = 0;
  int _rendererPrunes = 0;
  int _hitTestScans = 0;
  int _cascadeRounds = 0;
  int _cascadeReleases = 0;
  int _springTicks = 0;
  int _saveLayers = 0;
  int _maxExtraLayoutPixels = 0;

  void countFrame() => _frames++;

  void countGeometryRecompute() => _geometryRecomputes++;

  void countGeometryCacheHit() => _geometryCacheHits++;

  void countWrapPlanCacheHit() => _wrapPlanCacheHits++;

  void countWrapPlanCacheMiss() => _wrapPlanCacheMisses++;

  void countBlurBake() => _blurBakes++;

  void countBlurBakeQueuePump() => _blurBakeQueuePumps++;

  void countBlurBakeSkippedByBudget() => _blurBakeSkippedByBudget++;

  void countFadeLayer() => _fadeLayers++;

  void countRendererPrune() => _rendererPrunes++;

  void countHitTestScan() => _hitTestScans++;

  void countCascadeRound() => _cascadeRounds++;

  void countCascadeRelease() => _cascadeReleases++;

  void countSpringTick() => _springTicks++;

  void countSaveLayer() => _saveLayers++;

  /// 记录一次额外布局量（取历史最大值）。
  void recordExtraLayoutPixels(int pixels) {
    if (pixels > _maxExtraLayoutPixels) _maxExtraLayoutPixels = pixels;
  }

  /// 当前计数的不可变快照。
  LyricFrameWorkSnapshot snapshot() => LyricFrameWorkSnapshot(
        frames: _frames,
        geometryRecomputes: _geometryRecomputes,
        geometryCacheHits: _geometryCacheHits,
        wrapPlanCacheHits: _wrapPlanCacheHits,
        wrapPlanCacheMisses: _wrapPlanCacheMisses,
        blurBakes: _blurBakes,
        blurBakeQueuePumps: _blurBakeQueuePumps,
        blurBakeSkippedByBudget: _blurBakeSkippedByBudget,
        fadeLayers: _fadeLayers,
        rendererPrunes: _rendererPrunes,
        hitTestScans: _hitTestScans,
        cascadeRounds: _cascadeRounds,
        cascadeReleases: _cascadeReleases,
        springTicks: _springTicks,
        saveLayers: _saveLayers,
        maxExtraLayoutPixels: _maxExtraLayoutPixels,
      );

  /// 清空全部计数（测试用；生产侧靠丢弃实例重置）。
  void reset() {
    _frames = 0;
    _geometryRecomputes = 0;
    _geometryCacheHits = 0;
    _wrapPlanCacheHits = 0;
    _wrapPlanCacheMisses = 0;
    _blurBakes = 0;
    _blurBakeQueuePumps = 0;
    _blurBakeSkippedByBudget = 0;
    _fadeLayers = 0;
    _rendererPrunes = 0;
    _hitTestScans = 0;
    _cascadeRounds = 0;
    _cascadeReleases = 0;
    _springTicks = 0;
    _saveLayers = 0;
    _maxExtraLayoutPixels = 0;
  }
}
