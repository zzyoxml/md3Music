import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/layout/responsive_layout.dart';
import '../../core/platform_capabilities.dart';
import '../../core/services/artwork_quality_gate.dart';
import '../../providers/car_mode_provider.dart';
import '../../providers/player_provider.dart';
import '../../utils/landscape_immersive.dart';
import '../../widgets/player_artwork_image.dart';
import 'full_player_route.dart';
import 'player_cover_morph.dart';
import 'player_wide_pane.dart';

/// 估算 mini→full 形变落地时播放页真实封面槽位的**布局逻辑宽度**（dp）。
///
/// 用途：冷启动从未进过播放页时登记簿里没有 `settledRect` 可量，而飞行封面纹理
/// 预热必须提前知道「落地后真实封面按多宽解码」，才能选对缓存档位（档位错一档
/// 就等于白预热）。本函数把 `full_player` 的布局几何复算一遍，只求档位正确，
/// 不要求逐像素一致；但公式必须与 [PlayerWidePane] 同源，否则估出相邻档位。
///
/// 对应关系（与 `full_player.dart` 的 `ResponsiveLayout` 分支一致）：
/// - compact：SafeArea → 顶栏 → 封面 tab 外层 `Padding(h16, v8)` → 给
///   `PlayerWidePane.compactCoverSide` 的 LayoutBuilder 约束；
/// - 宽屏（landscape / expanded）：挖孔对称补偿 → 顶栏 → 左栏占比取栏宽 →
///   比例内衬 gutter → `PlayerWidePane.wideCoverSide`（Zen 进度按 0）。
///
/// 不建模的项（对档位无影响或影响可忽略）：写真背景隐藏封面（槽位尺寸仍在）、
/// 车机面板（宿主在车机模式下直接不预热）、TV 安全区（仅影响视觉边距）。
double estimateMorphCoverLogicalWidth(MediaQueryData mq) {
  final size = mq.size;
  final padding = mq.padding;
  if (!size.width.isFinite || !size.height.isFinite || size.width <= 0) {
    return 200.0;
  }
  final compact = getScreenType(size.width) == ScreenType.compact;
  // 顶栏 = 48dp 命中盒 + 上下内缩 4+4（Windows 顶栏即窗口标题栏，纵向不内缩）。
  final double topBar = isWindowsDesktop ? 48.0 : 56.0;
  if (compact) {
    final pageWidth = math.max(0.0, size.width - padding.left - padding.right);
    final pagerHeight = math.max(0.0, size.height - padding.top - topBar);
    // 封面 tab 外层 Padding(h16, v8) 之后 LayoutBuilder 拿到的约束。
    return PlayerWidePane.compactCoverSide(
      maxWidth: math.max(0.0, pageWidth - 32),
      maxHeight: math.max(0.0, pagerHeight - 16),
    );
  }
  final cutoutInset =
      (kWidePaneMarginOverride.value != null &&
          kWidePaneIgnoreCutoutEnabled.value)
      ? 0.0
      : PlayerWidePane.cutoutSymmetricInset(mq);
  final contentWidth = math.max(0.0, size.width - cutoutInset * 2);
  // SafeArea(bottom: false)：扣顶部安全区 + 顶栏，底部不扣。
  final contentHeight = math.max(0.0, size.height - padding.top - topBar);
  final paneWidth = contentWidth *
      PlayerWidePane.leftPaneFraction(kSymmetricWidePaneEnabled.value);
  final gutter = PlayerWidePane.gutter(
    paneWidth,
    override: kWidePaneMarginOverride.value,
  );
  final innerWidth = math.max(0.0, paneWidth - gutter * 2);
  final innerHeight = math.max(0.0, contentHeight - gutter * 2);
  final detached = kLandscapeDetachedControlsEnabled.value;
  final bandInLeftPane =
      !detached && PlayerWidePane.bandFits(innerHeight: innerHeight);
  return PlayerWidePane.wideCoverSide(
    innerWidth: innerWidth,
    innerHeight: innerHeight,
    bandInLeftPane: bandInLeftPane,
    detachedControls: detached,
  );
}

/// 预热驱动：与 [prewarmPlayerArtworkTexture] 同签名，可注入用于单测。
typedef CoverMorphPrewarmDriver = Future<String> Function({
  required String? artworkUri,
  required double settledLogicalWidth,
  required double devicePixelRatio,
  required bool lowResPlaceholder,
});

class _PrewarmJob {
  const _PrewarmJob({required this.key, required this.lowResPlaceholder});

  final String key;
  final bool lowResPlaceholder;

  @override
  bool operator ==(Object other) =>
      other is _PrewarmJob &&
      other.key == key &&
      other.lowResPlaceholder == lowResPlaceholder;

  @override
  int get hashCode => Object.hash(key, lowResPlaceholder);
}

/// 封面形变飞行层的**全局纹理预热协调器**（进程单例 [instance]）。
///
/// 预热什么：飞行层 `PlayerArtworkImage` 落地时要用的那一档解码结果 + 它第一次
/// 进 display list 的 GPU 纹理上传（走 [prewarmPlayerArtworkTexture] 离屏画一次）。
/// Android 高清生效时还顺带预热 400 占位键（组件高清装载期间
/// `_originalNetworkCover` 画的那一份，同 URL 同档位）。
///
/// 什么时候预热（低开销约束）：
/// - 首次（冷启动）延后 [firstDelay]（约 600ms），不跟启动期抢主线程/带宽；
/// - 后续切歌 / 视口变化防抖 [debounce]（约 250ms），快速连切只预热最后一首；
/// - 互动入口（按下迷你条 / 点开播放页）调 [nudge] 立即催一次，取消防抖；
/// - 转场 / 拖拽中（`playerDragActive` 或 `0 < playerExpansion`）绝不启动新预热，
///   回到端点后再补跑；播放页打开（expansion == 1）期间也不做（页面自己在用图）；
/// - 同一缓存键本次会话只成功预热一次（LRU 记 [warmedCapacity] 个）；`skip:` 是
///   终态不重试；`fail:` 至多重试 1 次（[maxAttempts] = 2，间隔 [retryDelay]）；
/// - 单飞：同一时刻只有一个离屏解码/上传任务在跑。
///
/// 缓存键判据全部来自 [coverPrewarmKeyFor]，与组件渲染同源（门控 + 宽度 + dpr）；
/// 音频 ready 门控翻转（400 → 1440）会通过监听自动重算目标并补预热 1440。
class CoverMorphPrewarmController {
  CoverMorphPrewarmController({
    CoverMorphPrewarmDriver? driver,
    this.debounce = const Duration(milliseconds: 250),
    this.firstDelay = const Duration(milliseconds: 600),
    this.retryDelay = const Duration(milliseconds: 1500),
    this.motionSettleDelay = const Duration(milliseconds: 32),
  }) : _driver = driver ?? _defaultDriver;

  /// 进程级单例：宿主喂输入，交互入口（mini / 悬浮胶囊 / openFullPlayer）催 [nudge]。
  static final CoverMorphPrewarmController instance =
      CoverMorphPrewarmController();

  static Future<String> _defaultDriver({
    required String? artworkUri,
    required double settledLogicalWidth,
    required double devicePixelRatio,
    required bool lowResPlaceholder,
  }) {
    return prewarmPlayerArtworkTexture(
      artworkUri: artworkUri,
      settledLogicalWidth: settledLogicalWidth,
      devicePixelRatio: devicePixelRatio,
      lowResPlaceholder: lowResPlaceholder,
    );
  }

  /// 切歌 / 视口变化后的防抖时长（首次启动用 [firstDelay]）。
  final Duration debounce;

  /// 冷启动首曲的延迟：避开启动期主线程与带宽高峰。
  final Duration firstDelay;

  /// 失败重试间隔（每键最多 [maxAttempts] 次尝试）。
  final Duration retryDelay;

  /// 转场 / 拖拽结束回到端点后，等一帧再补跑的延迟。
  final Duration motionSettleDelay;

  final CoverMorphPrewarmDriver _driver;

  /// 成功预热过的键上限（LRU）：只用于跳过重复预热，不是缓存本体。
  static const int warmedCapacity = 8;

  /// `skip:` 终态键上限。
  static const int skippedCapacity = 16;

  /// 每个键的最大尝试次数（首跑 + 最多重试 1 次）。
  static const int maxAttempts = 2;

  bool _attached = false;
  String? _artworkUri;
  double _width = 0;
  double _devicePixelRatio = 1;
  bool _allowHighResolution = true;
  Timer? _timer;
  bool _timerIsRetry = false;
  bool _inFlight = false;
  bool _everRan = false;
  int _generation = 0;
  List<_PrewarmJob> _desired = const [];
  final LinkedHashSet<String> _warmed = LinkedHashSet<String>();
  final LinkedHashSet<String> _skipped = LinkedHashSet<String>();
  final Map<String, int> _attempts = <String, int>{};
  final Set<String> _retryPending = <String>{};

  bool get isAttached => _attached;

  @visibleForTesting
  bool get hasPendingTimer => _timer != null;

  @visibleForTesting
  Set<String> get debugWarmedKeys => Set<String>.unmodifiable(_warmed);

  @visibleForTesting
  List<String> get debugDesiredKeys =>
      List<String>.unmodifiable(_desired.map((j) => j.key));

  /// 挂上条件监听（宿主 `initState` 调用一次；重复调用幂等）。
  void attach() {
    if (_attached) return;
    _attached = true;
    artworkHighResolutionAllowed.addListener(_onGateChanged);
    artwork400OnlyEnabled.addListener(_onGateChanged);
    playerExpansion.addListener(_onMotionChanged);
    playerDragActive.addListener(_onMotionChanged);
  }

  /// 摘掉监听并取消定时器（宿主 `dispose` 调用；之后需要重新 `attach`）。
  void detach() {
    if (!_attached) return;
    _attached = false;
    _generation++;
    artworkHighResolutionAllowed.removeListener(_onGateChanged);
    artwork400OnlyEnabled.removeListener(_onGateChanged);
    playerExpansion.removeListener(_onMotionChanged);
    playerDragActive.removeListener(_onMotionChanged);
    _timer?.cancel();
    _timer = null;
    _timerIsRetry = false;
    _desired = const [];
    _artworkUri = null;
    _width = 0;
    _devicePixelRatio = 1;
    _allowHighResolution = true;
    _inFlight = false;
    _everRan = false;
    _warmed.clear();
    _skipped.clear();
    _attempts.clear();
    _retryPending.clear();
  }

  /// 宿主喂入当前输入（歌曲封面 URI / 落地封面布局逻辑宽度 / 设备像素比）。
  ///
  /// 输入不变时直接返回（宿主可能因别的原因重建）；输入变了才重算目标键并按
  /// 首次延迟或防抖排期。
  ///
  /// [allowHighResolution] 为 false 时只预热 400 那一份（组件高清装载期间的占位
  /// 图）：本会话还没进过播放页就别替用户逐首下载 1440 封面，流量与内存都白花；
  /// 首次展开时 400 已就绪，不会出现空白封面。
  void update({
    required String? artworkUri,
    required double settledLogicalWidth,
    required double devicePixelRatio,
    bool allowHighResolution = true,
  }) {
    if (!_attached) return;
    final width = settledLogicalWidth.isFinite && settledLogicalWidth > 0
        ? settledLogicalWidth
        : 200.0;
    final dpr = devicePixelRatio.isFinite && devicePixelRatio > 0
        ? devicePixelRatio
        : 1.0;
    final changed = artworkUri != _artworkUri ||
        (width - _width).abs() > 0.01 ||
        (dpr - _devicePixelRatio).abs() > 0.001 ||
        allowHighResolution != _allowHighResolution;
    if (!changed) return;
    _artworkUri = artworkUri;
    _width = width;
    _devicePixelRatio = dpr;
    _allowHighResolution = allowHighResolution;
    _timer?.cancel();
    _timer = null;
    _timerIsRetry = false;
    _refreshDesired();
    if (_inFlight) return;
    _reschedule(delay: _everRan ? debounce : firstDelay);
  }

  /// 交互入口（按下迷你条 / 点开播放页）立刻催一次：取消防抖、首次延迟与
  /// 未到点的重试等待，马上跑下一个未预热目标。转场 / 拖拽中为空操作。
  void nudge() {
    if (!_attached) return;
    if (!_isIdleMotion()) return;
    _timer?.cancel();
    _timer = null;
    _timerIsRetry = false;
    _retryPending.clear();
    if (_nextRunnableJob() == null) return;
    unawaited(_pump());
  }

  bool _isIdleMotion() =>
      !playerDragActive.value && playerExpansion.value <= 0.0;

  void _refreshDesired() {
    _desired = _computeDesiredJobs();
    final keys = _desired.map((j) => j.key).toSet();
    _retryPending.removeWhere((k) => !keys.contains(k));
    _attempts.removeWhere((k, _) => !keys.contains(k));
    _skipped.removeWhere((k) => !keys.contains(k));
  }

  List<_PrewarmJob> _computeDesiredJobs() {
    final uri = _artworkUri;
    if (uri == null || uri.isEmpty) return const [];
    final placeholderKey = coverPrewarmKeyFor(
      artworkUri: uri,
      settledLogicalWidth: _width,
      devicePixelRatio: _devicePixelRatio,
      lowResPlaceholder: true,
    );
    final mainKey = coverPrewarmKeyFor(
      artworkUri: uri,
      settledLogicalWidth: _width,
      devicePixelRatio: _devicePixelRatio,
    );
    return <_PrewarmJob>[
      if (placeholderKey != null && placeholderKey != mainKey)
        _PrewarmJob(key: placeholderKey, lowResPlaceholder: true),
      // 主键与占位键不同 = 主键是 1440；没有占位键时主键本身就是 400 档。
      if (mainKey != null && (_allowHighResolution || placeholderKey == null))
        _PrewarmJob(key: mainKey, lowResPlaceholder: false),
    ];
  }

  _PrewarmJob? _nextRunnableJob() {
    for (final job in _desired) {
      if (_warmed.contains(job.key) ||
          _skipped.contains(job.key) ||
          _retryPending.contains(job.key)) {
        continue;
      }
      if ((_attempts[job.key] ?? 0) >= maxAttempts) continue;
      return job;
    }
    return null;
  }

  bool _hasRetryWaiting() {
    if (_retryPending.isEmpty) return false;
    for (final job in _desired) {
      if (_retryPending.contains(job.key) &&
          !_warmed.contains(job.key) &&
          !_skipped.contains(job.key)) {
        return true;
      }
    }
    return false;
  }

  void _schedule({required Duration delay, required bool retry}) {
    if (!_attached) return;
    _timer?.cancel();
    _timerIsRetry = retry;
    _timer = Timer(delay, _onTimer);
  }

  void _reschedule({required Duration delay}) {
    if (!_attached) return;
    if (!_isIdleMotion()) {
      _timer?.cancel();
      _timer = null;
      _timerIsRetry = false;
      return;
    }
    if (_nextRunnableJob() != null) {
      _schedule(delay: delay, retry: false);
    } else if (_hasRetryWaiting()) {
      _schedule(delay: retryDelay, retry: true);
    } else {
      _timer?.cancel();
      _timer = null;
      _timerIsRetry = false;
    }
  }

  void _onTimer() {
    _timer = null;
    if (!_attached) return;
    final wasRetry = _timerIsRetry;
    _timerIsRetry = false;
    if (!_isIdleMotion()) {
      // 转场 / 拖拽中：不在这里抢帧；回到端点时 _onMotionChanged 会重新排期。
      return;
    }
    if (wasRetry) {
      _retryPending.clear();
    }
    if (_nextRunnableJob() == null) {
      if (_hasRetryWaiting()) _schedule(delay: retryDelay, retry: true);
      return;
    }
    unawaited(_pump());
  }

  void _onMotionChanged() {
    if (!_attached) return;
    if (!_isIdleMotion()) {
      _timer?.cancel();
      _timer = null;
      _timerIsRetry = false;
      return;
    }
    if (_inFlight) return; // 完成后 _pumpNextOrScheduleRetry 会衔接
    _reschedule(delay: motionSettleDelay);
  }

  void _onGateChanged() {
    if (!_attached) return;
    // 门控翻转会改变目标键（Android 400 ↔ 1440）：重算目标并按常规防抖排期。
    _timer?.cancel();
    _timer = null;
    _timerIsRetry = false;
    _refreshDesired();
    if (_inFlight) return;
    _reschedule(delay: _everRan ? debounce : firstDelay);
  }

  Future<void> _pump() async {
    if (!_attached || _inFlight) return;
    if (!_isIdleMotion()) return;
    final job = _nextRunnableJob();
    if (job == null) return;
    final uri = _artworkUri;
    final width = _width;
    final dpr = _devicePixelRatio;
    final gen = _generation;
    _inFlight = true;
    _everRan = true;
    _timer?.cancel();
    _timer = null;
    _timerIsRetry = false;
    String status;
    try {
      status = await _driver(
        artworkUri: uri,
        settledLogicalWidth: width,
        devicePixelRatio: dpr,
        lowResPlaceholder: job.lowResPlaceholder,
      );
    } catch (e) {
      if (gen != _generation) return;
      _inFlight = false;
      _recordFailure(job.key);
      _pumpNextOrScheduleRetry();
      return;
    }
    if (gen != _generation) return;
    _inFlight = false;
    if (status.startsWith('ok')) {
      _warmed.remove(job.key);
      _warmed.add(job.key);
      while (_warmed.length > warmedCapacity) {
        _warmed.remove(_warmed.first);
      }
      _skipped.remove(job.key);
      _attempts.remove(job.key);
      _retryPending.remove(job.key);
    } else if (status.startsWith('skip:')) {
      // 终态（内嵌封面 / 文件缺失 / 占位不需要）：本次会话不再重试。
      _skipped.remove(job.key);
      _skipped.add(job.key);
      while (_skipped.length > skippedCapacity) {
        _skipped.remove(_skipped.first);
      }
      _attempts.remove(job.key);
      _retryPending.remove(job.key);
    } else {
      _recordFailure(job.key);
    }
    if (coverMorphPerfLogEnabled) {
      // ignore: avoid_print
      print(
        '[CoverMorphPerf] prewarm $status key=${job.key}'
        '${job.lowResPlaceholder ? ' (placeholder)' : ''}',
      );
    }
    if (!_attached) return;
    _pumpNextOrScheduleRetry();
  }

  void _recordFailure(String key) {
    final attempts = (_attempts[key] ?? 0) + 1;
    _attempts[key] = attempts;
    if (attempts < maxAttempts) {
      _retryPending.add(key);
    } else {
      // 重试用尽：本会话放弃该键（键随切歌/视口变化被移出目标后重新计）。
      _retryPending.remove(key);
    }
  }

  void _pumpNextOrScheduleRetry() {
    if (!_attached) return;
    if (!_isIdleMotion()) return;
    if (_nextRunnableJob() != null) {
      // 下一个任务（如高清占位之后的主档）立即接力，不再等防抖。
      _timer?.cancel();
      _timer = null;
      _timerIsRetry = false;
      unawaited(_pump());
      return;
    }
    if (_hasRetryWaiting()) {
      _schedule(delay: retryDelay, retry: true);
    }
  }
}

/// 预热宿主：挂在 `app.dart` 顶层悬浮层 Stack（`PlayerCoverMorphLayer` 旁），
/// 不绘制、不占布局。
///
/// 职责：
/// 1. 把当前歌曲封面 URI、落地封面布局宽度（实测 `settledRect` 或冷启动估算）、
///    devicePixelRatio 喂给 [CoverMorphPrewarmController]；
/// 2. 把门控 / 转场 / 拖拽的监听生命周期交给 controller（`attach` / `detach`）；
/// 3. 宽屏布局设置（分栏 / 边距 / 挖孔 / 独立控制）变化时重算估算宽度。
///
/// 宽度取实测还是估算：`settledRect` 是播放页上次 build 上报的布局宽，若它是在
/// **当前视口**下记录的就直接用（精确）；视口变了而 `settledRect` 没跟着变（旧值
/// 过期，如迷你条态转屏）则退回 [estimateMorphCoverLogicalWidth]。两者只要落到
/// 同一解码档位，缓存键就一致。
class CoverMorphPrewarmHost extends StatefulWidget {
  const CoverMorphPrewarmHost({super.key, this.controller});

  /// 仅测试注入用；生产走 [CoverMorphPrewarmController.instance]。
  @visibleForTesting
  final CoverMorphPrewarmController? controller;

  @override
  State<CoverMorphPrewarmHost> createState() => _CoverMorphPrewarmHostState();
}

class _CoverMorphPrewarmHostState extends State<CoverMorphPrewarmHost> {
  CoverMorphPrewarmController get _controller =>
      widget.controller ?? CoverMorphPrewarmController.instance;

  /// `settledRect` 的实测宽度是在哪个视口下取得的（视口签名一致才新鲜）。
  Object? _freshSettledViewport;
  Rect? _lastSeenSettled;

  @override
  void initState() {
    super.initState();
    _controller.attach();
  }

  @override
  void didUpdateWidget(covariant CoverMorphPrewarmHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? CoverMorphPrewarmController.instance).detach();
      _freshSettledViewport = null;
      _lastSeenSettled = null;
      _controller.attach();
    }
  }

  @override
  void dispose() {
    _controller.detach();
    super.dispose();
  }

  void _sync(BuildContext context) {
    final mq = MediaQuery.of(context);
    final viewportKey = (
      mq.size.width,
      mq.size.height,
      mq.padding.left,
      mq.padding.top,
      mq.padding.right,
      mq.padding.bottom,
      mq.devicePixelRatio,
    );
    final settled = PlayerCoverMorphBus.instance.settledRect;
    final double estimated = estimateMorphCoverLogicalWidth(mq);
    double width = estimated;
    if (settled != null && settled.width.isFinite && settled.width > 0) {
      if (_freshSettledViewport == viewportKey) {
        width = settled.width;
      } else if (_lastSeenSettled != settled) {
        // settledRect 在视口变化的同时被重新上报 → 是新布局，可信。
        _freshSettledViewport = viewportKey;
        width = settled.width;
      }
    }
    _lastSeenSettled = settled;

    final carModeActive = context.watch<CarModeProvider>().active;
    final song = context.watch<PlayerProvider>().currentSong;
    final String? uri =
        (carModeActive || song == null) ? null : song.artworkUri;
    _controller.update(
      artworkUri: uri,
      settledLogicalWidth: width,
      devicePixelRatio: mq.devicePixelRatio,
      // settledRect 只有播放页真正布局过才有值 = 本会话确实进过播放页。
      allowHighResolution: settled != null,
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      // 影响估算宽度的四个设置源 + 形变登记簿（播放页上报/刷新 settledRect 时
      // revision 自增）：任一变化都要让 [CoverMorphPrewarmHost] 重算宽度。
      animation: Listenable.merge(<Listenable?>[
        kLandscapeDetachedControlsEnabled,
        kSymmetricWidePaneEnabled,
        kWidePaneMarginOverride,
        kWidePaneIgnoreCutoutEnabled,
        PlayerCoverMorphBus.instance.revision,
      ]),
      builder: (context, _) {
        _sync(context);
        return const SizedBox.shrink();
      },
    );
  }
}
