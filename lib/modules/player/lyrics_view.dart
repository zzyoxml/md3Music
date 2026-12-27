import 'dart:async';
import 'dart:ui' as ui;

import 'package:dpad/dpad.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary, ScrollDirection;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/duet_layout.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_aux_scope.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/renderers/emphasize_effect.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/utils/lyric_bg_bloom.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/utils/lyric_line_color.dart';
import 'md3_karaoke_line.dart';
import 'md3_aux_line.dart';
import 'md3_line_stagger.dart';
import 'md3_lyric_blur.dart';
import '../../providers/theme_provider.dart';
import '../../widgets/lyric_text_selection_sheet.dart';
import '../../widgets/md3_lyric_preferences.dart';
import '../../widgets/theme_transition_scope.dart';
import '../../core/build_flags.dart';
import '../../core/remote/tv_hint_bar.dart';
import '../../core/remote/tv_lyrics_focus.dart';
import '../../core/services/windows_default_font.dart';
import '../../core/utils/app_haptics.dart';
import '../../core/utils/lyric_autospace.dart';
import '../../core/utils/lyric_line_balance.dart';
import '../../core/utils/lyric_wrap_plan.dart';
import '../../core/utils/lyric_pronunciation.dart';

class LyricsView extends StatefulWidget {
  final String lyrics;
  /// 已解析的结构化歌词，仅用于补充翻译/罗马音副行。
  final List<LyricLine>? parsedLyrics;
  /// 静态初始位置（未提供 [positionListenable] 时使用）
  final Duration position;
  /// 播放位置 listenable：提供后内部订阅，仅当前行变化时重建歌词，
  /// 不再由外层每 ~200ms 因 position 通知强制重建整棵歌词（性能优化）。
  final ValueListenable<Duration>? positionListenable;
  /// 对 [positionListenable] 的位置做二次校正（如在线歌词时间偏移），可为 null。
  final Duration Function(Duration)? adaptPosition;
  final ValueChanged<Duration> onSeek;
  /// 是否启用双击跳转（开启后单击不跳转，双击才跳转）
  final bool doubleTapToJump;

  /// 封面主色，供「歌词动态颜色」使用；null = 不可用（未提取到，或流光背景
  /// 被写真盖住）。是否生效还取决于动态颜色与流光背景两个开关。
  final Color? accentColor;

  /// 正在播放且音频数据就绪。只影响逐字高亮在两次位置更新之间是否继续推进。
  final bool isPlaying;

  /// 歌曲 BPM（可空），供辉光触发阈值自适应。
  final int? songBpm;

  /// 流光背景的 RepaintBoundary key，供「背景增透」取当前行背后的颜色；
  /// null 或未挂载时改用 [accentColor]。
  final GlobalKey? backgroundSamplerKey;

  const LyricsView({
    super.key,
    required this.lyrics,
    this.parsedLyrics,
    required this.position,
    required this.onSeek,
    this.positionListenable,
    this.adaptPosition,
    this.doubleTapToJump = false,
    this.accentColor,
    this.isPlaying = false,
    this.songBpm,
    this.backgroundSamplerKey,
  });

  @override
  State<LyricsView> createState() => LyricsViewState();
}

class LyricsViewState extends State<LyricsView>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  List<_LyricLine> _parsedLyrics = [];
  bool _hasTranslation = false;
  bool _hasRoma = false;
  int _currentLineIndex = -1;
  bool _forceScroll = false;
  /// 内部生效的当前位置：由 [LyricsView.position] 或 [positionListenable] 提供
  Duration _effPosition = Duration.zero;

  /// [_effPosition] 的毫秒值，供逐字高亮订阅（不触发整表重建）。
  final ValueNotifier<int> _positionMs = ValueNotifier<int>(0);

  /// 逐字单元到展示文本的映射缓存（行索引 → 映射，null = 该行不能逐字高亮）。
  final Map<int, List<KaraokeChar>?> _karaokeChars = {};

  /// 整首歌的辉光触发阈值（ms），按需计算。
  int? _glowThresholdMs;

  /// 用户正在翻看歌词：此时取消模糊，否则看不清要找的行。
  bool _browsing = false;
  Timer? _browseTimer;

  /// 切行错峰（「歌词异步移动」）。
  late final Md3LineStagger _stagger = Md3LineStagger(
    this,
    scrollOffset: () =>
        _scrollController.hasClients ? _scrollController.offset : 0,
    scrollTarget: () => _autoScrollTarget,
  );

  /// 没有错峰时，用位移把行高变化摊到与切行滚动相同的 300ms 里，
  /// 避免副行显隐让下方歌词瞬间跳位。
  late final AnimationController _reflow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    value: 1,
  );
  List<double> _reflowFrom = const <double>[];
  bool _reflowPending = false;

  /// 新位移已算好、动画下一帧才重新计时，这一帧按起点取值。
  bool _reflowRestarting = false;

  double _reflowOffsetOf(int index) {
    if (index >= _reflowFrom.length) return 0;
    final double progress = _reflowRestarting ? 0 : _reflow.value;
    return _reflowFrom[index] * (1 - Curves.easeOut.transform(progress));
  }

  /// 切行滚动正要到达的位置；滚动结束或被用户打断后为 null。
  double? _autoScrollTarget;
  int _autoScrollToken = 0;

  /// 切行前的行位置；非空表示下一次排版后开始错峰。
  List<double>? _topsBeforeSwitch;

  /// 排版或环境变化计数：作为模糊快照的失效依据之一。
  int _blurGeneration = 0;

  /// 「背景增透」取到的背景色（未处理）。
  final ValueNotifier<Color?> _backgroundColor = ValueNotifier<Color?>(null);
  Timer? _backgroundTimer;
  bool _backgroundBusy = false;

  // 首次进入 / 切歌后第一次滚动用 jumpTo 直接定位当前行，
  // 避免每次切到歌词页都从顶部滚 300ms 到当前行
  bool _initialJumpDone = false;

  // 用户是否正在触摸歌词列表（手指按下状态）
  bool _userTouching = false;
  // 用户松手后，延迟恢复自动滚动的定时器
  Timer? _resumeAutoScrollTimer;

  // 长歌词行（如英文整句）换行后行高自适应缓存：
  // 每行高度按实际换行数测量，滚动用累计偏移；避免每帧 TextPainter 重测。
  bool _layoutDirty = true;
  /// 只需按当前「副行范围」重排行高（文本测量结果未变）。
  ///
  /// 与 [_layoutDirty] 分开是为了避免每次切行都重跑 N 次 `TextPainter.layout`：
  /// 行高 = 主行块高 + (该行是否显示副行 ? 副行块高 : 0) + 行间留白，
  /// 三项里只有中间那项随范围/当前行变化，合并只是 O(N) 加法。
  bool _heightsDirty = true;
  double _lastLayoutWidth = -1;
  List<double> _lineHeights = [];
  List<double> _lineTopOffsets = [];

  /// 逐行纯主行块高 / 纯副行块高（含副行顶部 0.25em 间隙），索引与
  /// [_parsedLyrics] 对齐。行高按「副行范围」由两者合成，见 [_recomposeHeights]。
  List<double> _mainHeights = const <double>[];
  List<double> _auxHeights = const <double>[];

  /// 行间留白（把单行行距补足到 `fontSize × lineSpacing`），测量时算一次。
  double _lineSpacingExtra = 0;

  /// 上次测量所用的「平衡行换行」开关（与 AM 共用 [LyricPreferences]）。
  bool _cachedLineBalance = false;

  /// 上次测量所用的「中英文自动间距」开关（与 AM 共用 [LyricPreferences]）。
  bool _cachedAutoSpace = false;

  /// 上次处理歌词所用的「男女对唱歌词优化」开关（与 AM 共用）。
  bool _cachedDuet = false;

  /// 上次构建所用的颜色类偏好，用于识别「只需重建、不必重测」的变化。
  Object? _cachedColorPrefs;

  static Object _colorPrefs() {
    final LyricPreferences prefs = LyricPreferences.instance;
    return (
      prefs.useDynamicLyricColor,
      prefs.useFlowingBackground,
      prefs.useAboveLinesPlayedColor,
      prefs.fillStyle,
      prefs.gradientFillRatio,
      prefs.unplayedOpacity,
      (
        prefs.useLineDistanceOpacity,
        prefs.lineDistanceOpacityStep,
        prefs.lineDistanceOpacityFloor,
      ),
      prefs.useGaussianBlur,
      prefs.blurIntensity,
      prefs.softEdgeAntiAlias,
      (
        prefs.useGlowEffect,
        prefs.useGlowCharScale,
        prefs.glowIntensity,
        prefs.glowThresholdMode,
        prefs.glowThresholdFactor,
        prefs.glowFixedThresholdMs,
      ),
    );
  }

  /// 对唱处理前的歌词行（[_parsedLyrics] 是处理后的可见行）。
  List<_LyricLine> _sourceLines = const <_LyricLine>[];

  /// 逐行对唱对齐，索引与 [_parsedLyrics] 对齐；对唱关闭时为空。
  List<DuetAlignment> _duetAlignments = const <DuetAlignment>[];

  /// 上次参与行高合成的副行范围，用于识别「只有范围变了」的变化。
  LyricAuxScope _cachedAuxScope = LyricAuxScope.currentLine;

  /// 换行计划落成的展示文本（含硬断点 \n），索引与 [_parsedLyrics] 对齐。
  ///
  /// 渲染与测高共用同一字符串，于是「测到的行数 == 显示的行数」由构造保证。
  /// 关闭平衡开关时这里就是原文，行为与改造前完全一致。
  List<String> _displayTexts = const <String>[];
  List<String?> _auxDisplayTexts = const <String?>[];

  // ListView 顶部 padding
  static const double _topPadding = 100.0;

  // tv: 歌词页遥控焦点状态机与逐行 FocusNode 登记表。
  //
  // 只在 `kTvBuild` 分支创建/登记：触屏构建既不创建状态机，也不把行包成
  // 遥控停点，路径逐像素不变（AGENTS §12 惯例：可测状态机不带编译期旗标，
  // 由调用方门控）。状态机本身在 `tv_lyrics_focus.dart`，`flutter test` 可钉。
  TvLyricsFocus? _tvFocus;
  final Map<int, FocusNode> _tvLineNodes = <int, FocusNode>{};

  /// tv: 歌词页的遥控键位提示文案（也用于「只有文案仍属于本页时才清除」——
  /// 焦点移到进度条/传输行等自带提示的控件时不覆盖它们的文案）。
  static const String _tvLyricsHint = '上下键选歌词行 · OK 跳到该行';

  // 当前 MD3 歌词偏好快照（行高 = fontSize * lineSpacing）
  Md3LyricPreferences get _prefs => Md3LyricPreferences.instance;

  void forceScrollToPosition([Duration? target]) {
    _cancelResumeTimer();
    _userTouching = false;
    _forceScroll = true;
    if (target != null) {
      _scrollToTargetPosition(target);
      return;
    }
    _updateCurrentLine();
  }

  void _scrollToTargetPosition(Duration target) {
    if (_parsedLyrics.isEmpty) return;
    final newIndex = _findLineIndex(target);
    _currentLineIndex = newIndex;
    if (mounted) {
      setState(() {});
      _forceScroll = false;
      if (newIndex >= 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToLine(newIndex, jump: true);
        });
      }
    }
  }

  int _findLineIndex(Duration position) {
    int index = -1;
    for (int i = 0; i < _parsedLyrics.length; i++) {
      if (position >= _parsedLyrics[i].timestamp) {
        index = i;
      } else {
        break;
      }
    }
    return index;
  }

  void _cancelResumeTimer() {
    _resumeAutoScrollTimer?.cancel();
    _resumeAutoScrollTimer = null;
  }

  void _onPointerDown(PointerDownEvent _) {
    _topsBeforeSwitch = null;
    _stagger.release();
    _cancelResumeTimer();
    _userTouching = true;
  }

  void _onPointerUp(PointerUpEvent _) {
    _cancelResumeTimer();
    _resumeAutoScrollTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        _userTouching = false;
        _forceScroll = true;
        _updateCurrentLine();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _parseLyrics();
    // 若外层提供 positionListenable（性能优化：内部仅当前行变化才重建），订阅它
    _effPosition = widget.position;
    // 首帧即定位当前行。此前 `_currentLineIndex` 保持 -1 直到下一次
    // didUpdateWidget，导致首帧整页都按「非当前行」渲染——引入「副行范围」
    // 后这个中间态更明显（默认「仅当前行」时首帧一条副行都不显示）。
    _currentLineIndex = _findLineIndex(_effPosition);
    _positionMs.value = _effPosition.inMilliseconds;
    WidgetsBinding.instance.addObserver(this);
    if (widget.positionListenable != null) {
      _onExternalPos();
      widget.positionListenable!.addListener(_onExternalPos);
    }
    // 监听 MD3 歌词偏好变化（字号/行间距/字体），实时刷新视图
    _prefs.addListener(_onPrefsChanged);
    // 「副行范围」「平衡行换行」「中英文自动间距」与 AM 播放页共用同一份偏好（LyricPreferences）
    _cachedAuxScope = LyricPreferences.instance.auxScope;
    _cachedLineBalance = LyricPreferences.instance.lineBalance;
    _cachedAutoSpace = LyricPreferences.instance.autoSpace;
    _cachedColorPrefs = _colorPrefs();
    LyricPreferences.instance.addListener(_onSharedPrefsChanged);
    _syncBackgroundSampling();
  }

  @override
  void didUpdateWidget(covariant LyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 无 listenable（静态模式）时，用外层传的 position 覆盖
    if (widget.positionListenable == null) {
      _effPosition = widget.position;
      _positionMs.value = _effPosition.inMilliseconds;
    }
    if (oldWidget.songBpm != widget.songBpm) _glowThresholdMs = null;
    _syncBackgroundSampling();
    final metadataChanged = !identical(
          oldWidget.parsedLyrics,
          widget.parsedLyrics,
        ) &&
        !listEquals(oldWidget.parsedLyrics, widget.parsedLyrics);
    if (oldWidget.lyrics != widget.lyrics || metadataChanged) {
      _parseLyrics();
      _currentLineIndex = -1;
      _forceScroll = true;
      _initialJumpDone = false; // 切歌后重新定位时直接跳转
    }

    _updateCurrentLine();
  }

  @override
  void dispose() {
    widget.positionListenable?.removeListener(_onExternalPos);
    _prefs.removeListener(_onPrefsChanged);
    LyricPreferences.instance.removeListener(_onSharedPrefsChanged);
    WidgetsBinding.instance.removeObserver(this);
    _browseTimer?.cancel();
    _backgroundTimer?.cancel();
    _backgroundColor.dispose();
    _positionMs.dispose();
    _stagger.dispose();
    _reflow.dispose();
    _cancelResumeTimer();
    // tv: 状态机只持有 4s 恢复跟随的 Timer，页面销毁时必须取消
    // （AGENTS §10.4 第 7 条）；逐行 FocusNode 由各行 State 自行释放。
    _tvFocus?.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// 接收外部 position 变化：仅更新内部当前位置并在行变化时重建，
  /// 行不变时 _updateCurrentLine 的门控会直接跳过，避免每 200ms 全量 build。
  void _onExternalPos() {
    final v = widget.positionListenable?.value;
    if (v != null) {
      _effPosition = widget.adaptPosition?.call(v) ?? v;
      _positionMs.value = _effPosition.inMilliseconds;
    }
    if (mounted) _updateCurrentLine();
  }

  /// 回前台后重新生成模糊快照：后台期间 GPU 资源可能已被系统回收。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      setState(() => _blurGeneration++);
    }
  }

  bool _onUserScroll(UserScrollNotification notification) {
    if (notification.direction == ScrollDirection.idle) return false;
    _browseTimer?.cancel();
    // 与松手后恢复跟随的延迟一致
    _browseTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _browsing = false);
    });
    if (!_browsing) setState(() => _browsing = true);
    return false;
  }

  // ============== 「背景增透」取样 ==============

  bool get _wantsBackgroundSampling {
    final LyricPreferences prefs = LyricPreferences.instance;
    return !kTvBuild &&
        widget.isPlaying &&
        widget.backgroundSamplerKey != null &&
        widget.accentColor != null &&
        prefs.useDynamicLyricColor &&
        prefs.useFlowingBackground &&
        prefs.fillStyle == LyricFillStyle.backgroundBloom &&
        _prefs.customTextColor == null;
  }

  void _syncBackgroundSampling() {
    if (!_wantsBackgroundSampling) {
      _backgroundTimer?.cancel();
      _backgroundTimer = null;
      return;
    }
    // 间隔与 AM 一致：流光是缓动，500ms 一次看不出阶梯
    _backgroundTimer ??= Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => _sampleBackground(),
    );
  }

  /// 取当前行背后那一条背景的平均色。任何一步不可用都保留上次结果。
  Future<void> _sampleBackground() async {
    if (_backgroundBusy || !mounted) return;
    final AppLifecycleState? lifecycle =
        WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null &&
        lifecycle != AppLifecycleState.resumed &&
        lifecycle != AppLifecycleState.inactive) {
      return;
    }
    final int index = _currentLineIndex;
    if (index < 0 ||
        index >= _lineTopOffsets.length ||
        !_scrollController.hasClients ||
        !TickerMode.getValuesNotifier(context).value.enabled) {
      return;
    }
    final RenderObject? background = widget.backgroundSamplerKey?.currentContext
        ?.findRenderObject();
    final RenderObject? view = context.findRenderObject();
    if (background is! RenderRepaintBoundary ||
        view is! RenderBox ||
        !background.hasSize ||
        !view.hasSize ||
        background.size.isEmpty ||
        view.size.isEmpty) {
      return;
    }
    final double top =
        _topPadding + _lineTopOffsets[index] - _scrollController.offset;
    final Rect band = Rect.fromPoints(
      background.globalToLocal(view.localToGlobal(Offset(0, top))),
      background.globalToLocal(
        view.localToGlobal(Offset(view.size.width, top + _lineHeights[index])),
      ),
    );
    final double ratio = 120 / background.size.width;
    _backgroundBusy = true;
    ui.Image? image;
    try {
      image = await background.toImage(pixelRatio: ratio);
      final ByteData? bytes = await image.toByteData();
      if (bytes == null || !mounted) return;
      final average = averageRgbaRegion(
        bytes.buffer.asUint8List(),
        image.width,
        image.height,
        x0: (band.left * ratio).floor(),
        y0: (band.top * ratio).floor(),
        x1: (band.right * ratio).ceil(),
        y1: (band.bottom * ratio).ceil(),
      );
      if (average == null) return;
      _backgroundColor.value = Color.fromARGB(
        255,
        average.r,
        average.g,
        average.b,
      );
    } catch (e) {
      debugPrint('[LyricsView] 背景取样失败: $e');
    } finally {
      image?.dispose();
      _backgroundBusy = false;
    }
  }

  void _onPrefsChanged() {
    _syncBackgroundSampling();
    _layoutDirty = true;
    _heightsDirty = true;
    if (mounted) setState(() {});
  }

  /// 与 AM 共用的偏好变化：换行 / 自动间距开关变化需全量重测；副行范围变化只需重排
  /// 行高（文本测量结果不变），不重跑 TextPainter。
  ///
  /// 与 [_onPrefsChanged] 分开是因为 LyricPreferences 还承载几十项其它偏好
  /// （模糊强度、辉光、级联延迟…），那些与 MD3 页无关，逐次全量重测没有意义。
  void _onSharedPrefsChanged() {
    final LyricAuxScope scope = LyricPreferences.instance.auxScope;
    final bool lineBalance = LyricPreferences.instance.lineBalance;
    final bool autoSpace = LyricPreferences.instance.autoSpace;
    final bool wrapChanged =
        lineBalance != _cachedLineBalance || autoSpace != _cachedAutoSpace;
    final bool duetChanged =
        LyricPreferences.instance.useDuetLayout != _cachedDuet;
    if (!LyricPreferences.instance.lineStagger) _stagger.release();
    final Object colorPrefs = _colorPrefs();
    final bool colorChanged = colorPrefs != _cachedColorPrefs;
    _cachedColorPrefs = colorPrefs;
    if (scope == _cachedAuxScope && !wrapChanged && !duetChanged) {
      if (colorChanged && mounted) {
        _glowThresholdMs = null;
        _syncBackgroundSampling();
        setState(() {});
      }
      return;
    }
    if (duetChanged) {
      // 标记行增减会改变行索引：重新派生可见行并定位当前行
      _applyDuet();
      _currentLineIndex = _findLineIndex(_effPosition);
      _layoutDirty = true;
      final int target = _currentLineIndex;
      if (target >= 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToLine(target, jump: true);
        });
      }
    }
    if (wrapChanged) _layoutDirty = true;
    _cachedAuxScope = scope;
    _cachedLineBalance = lineBalance;
    _cachedAutoSpace = autoSpace;
    _heightsDirty = true;
    if (mounted) setState(() {});
  }

  void _parseLyrics() {
    _layoutDirty = true;
    _parsedLyrics = [];
    _karaokeChars.clear();
    _glowThresholdMs = null;
    _sourceLines = const <_LyricLine>[];
    _duetAlignments = const <DuetAlignment>[];
    _cachedDuet = LyricPreferences.instance.useDuetLayout;
    _hasTranslation = false;
    _hasRoma = false;
    if (widget.lyrics.isEmpty) return;

    final lines = widget.lyrics.split('\n');
    // LRC 格式: [mm:ss.fff]text
    final lrcRegex = RegExp(r'\[(\d{2}):(\d{2})\.(\d{2,3})\](.*)');
    // 逐字 LRC 时间戳（用于检测一行内多个时间戳）
    final lrcTimestampRegex = RegExp(r'\[(\d{2}):(\d{2})\.(\d{2,3})\]');
    // KRC 行首: [start_ms,duration_ms]  后跟 <offset,duration[,property]>word
    final krcLineRegex = RegExp(r'^\[(\d+),(\d+)\](.*)$');
    // KRC 词时间标签：<offset,duration[,property...]>。
    // 兼容本地文件中出现的多字段扩展标签，避免标签原样显示。
    final krcWordTag = RegExp(r'<-?\d+(?:,-?\d+)+>');
    // 增强型 LRC 逐字标签：<mm:ss.xx>。MD3 只显示普通行文本，
    // 因此在保留行首时间戳的同时剥离内层逐字标签。
    final inlineLyricTag = RegExp(
      r'<(?:\d{1,3}:\d{2}\.\d{2,3}|-?\d+(?:,-?\d+)+)>',
    );
    // LRC offset 标签: [offset:+/-xxx]
    final offsetRegex = RegExp(r'^\[offset:([+-]?\d+)\]');

    // 先提取 offset（毫秒偏移量）
    int offsetMs = 0;
    for (final raw in lines) {
      final offsetMatch = offsetRegex.firstMatch(raw.trim());
      if (offsetMatch != null) {
        offsetMs = int.tryParse(offsetMatch.group(1)!) ?? 0;
        break;
      }
    }

    for (final raw in lines) {
      final line = raw.trim();
      if (line.isEmpty) continue;

      // 检测逐字 LRC：一行内有多个时间戳且时间戳之间有文本
      final allTimestamps = lrcTimestampRegex.allMatches(line).toList();
      if (allTimestamps.length > 1) {
        // 检查是否为逐字 LRC（时间戳之间有非空白文本）
        bool isWordLevel = false;
        for (int i = 0; i < allTimestamps.length - 1; i++) {
          final between = line.substring(
            allTimestamps[i].end,
            allTimestamps[i + 1].start,
          );
          if (between.trim().isNotEmpty) {
            isWordLevel = true;
            break;
          }
        }

        if (isWordLevel) {
          // 逐字 LRC：提取第一个时间戳，剥离所有时间戳后拼接文本
          final firstMatch = allTimestamps.first;
          final minutes = int.parse(firstMatch.group(1)!);
          final seconds = int.parse(firstMatch.group(2)!);
          final millisStr = firstMatch.group(3)!;
          final millis = millisStr.length == 2
              ? int.parse(millisStr) * 10
              : int.parse(millisStr);
          // 剥离所有时间戳，只保留文本
          final text = line.replaceAll(lrcTimestampRegex, '').trim();
          if (text.isNotEmpty) {
            _parsedLyrics.add(
              _LyricLine(
                timestamp: Duration(
                  milliseconds: minutes * 60000 + seconds * 1000 + millis - offsetMs,
                ),
                text: text,
              ),
            );
          }
          continue;
        }
      }

      final lrcMatch = lrcRegex.firstMatch(line);
      if (lrcMatch != null) {
        final minutes = int.parse(lrcMatch.group(1)!);
        final seconds = int.parse(lrcMatch.group(2)!);
        final millisStr = lrcMatch.group(3)!;
        final millis = millisStr.length == 2
            ? int.parse(millisStr) * 10
            : int.parse(millisStr);
        final text =
            lrcMatch.group(4)?.replaceAll(inlineLyricTag, '').trim() ?? '';
        _parsedLyrics.add(
          _LyricLine(
            timestamp: Duration(
              milliseconds: minutes * 60000 + seconds * 1000 + millis - offsetMs,
            ),
            text: text,
          ),
        );
        continue;
      }

      final krcMatch = krcLineRegex.firstMatch(line);
      if (krcMatch != null) {
        final startMs = int.parse(krcMatch.group(1)!);
        final body = krcMatch.group(3) ?? '';
        final text = body.replaceAll(krcWordTag, '').trim();
        if (text.isEmpty) continue;
        _parsedLyrics.add(
          _LyricLine(
            timestamp: Duration(milliseconds: startMs - offsetMs),
            text: text,
          ),
        );
        continue;
      }

      // KRC 孤立 word tag 行（无行级时间戳）：剥离标签后追加到上一行
      if (krcWordTag.hasMatch(line)) {
        final stripped = line.replaceAll(krcWordTag, '').trim();
        if (stripped.isNotEmpty && _parsedLyrics.isNotEmpty) {
          _parsedLyrics.last = _LyricLine(
            timestamp: _parsedLyrics.last.timestamp,
            text: '${_parsedLyrics.last.text}$stripped',
            translation: _parsedLyrics.last.translation,
            roma: _parsedLyrics.last.roma,
          );
        }
      }
    }

    _collapseDuplicateTimestampLines();
    _parsedLyrics.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    _mergeParsedMetadata();
    _hasTranslation = _parsedLyrics.any(
      (line) => line.translation != null && line.translation!.isNotEmpty,
    );
    _hasRoma = _parsedLyrics.any(
      (line) => line.roma != null && line.roma!.isNotEmpty,
    );
    _sourceLines = _parsedLyrics;
    _applyDuet();
  }

  /// 由 [_sourceLines] 派生可见行与逐行对齐，规则与 AM 完全相同（[DuetLayout]）：
  /// 剔除「男：」「歌手名：」等标记，按性别 / 歌手 / TTML 演唱者分左右中。
  void _applyDuet() {
    _cachedDuet = LyricPreferences.instance.useDuetLayout;
    if (!_cachedDuet) {
      _parsedLyrics = _sourceLines;
      _duetAlignments = const <DuetAlignment>[];
      return;
    }
    final DuetResult result = DuetLayout.process(<LyricLine>[
      for (final line in _sourceLines)
        LyricLine(
          startTime: line.timestamp.inMilliseconds,
          duration: 0,
          text: line.text,
          words: line.words,
          translation: line.translation,
          roma: line.roma,
          agentId: line.agentId,
        ),
    ], true);
    _parsedLyrics = <_LyricLine>[
      for (final line in result.cleanedLines)
        _LyricLine(
          timestamp: Duration(milliseconds: line.startTime),
          text: line.text,
          translation: line.translation,
          roma: line.roma,
        )
          ..agentId = line.agentId
          // 前缀边界对不齐逐字单元时，单元仍带着标记：弃用，按纯文本换行
          ..words = line.words.map((w) => w.text).join().trim() ==
                  line.text.trim()
              ? line.words
              : const <LyricWord>[],
    ];
    _duetAlignments = result.alignments;
  }

  /// 该行的水平位置：对唱开启时逐行对齐接管（未标注的行置左，与 AM 一致），
  /// 否则取 MD3 自己的「歌词位置」。
  LyricPosition _positionOf(int index) {
    if (!_cachedDuet) return _prefs.position;
    if (index >= _duetAlignments.length) return LyricPosition.left;
    return switch (_duetAlignments[index]) {
      DuetAlignment.right => LyricPosition.right,
      DuetAlignment.center => LyricPosition.center,
      DuetAlignment.left || DuetAlignment.defaultAlign => LyricPosition.left,
    };
  }

  /// 「歌词动态颜色」的当前行颜色；null = 不生效。
  ///
  /// 与播放键同色：该选项开启时播放页主题由封面生成（见 PlayerCoverTheme），
  /// 主题主色即封面取色，深浅切换也随主题过渡。
  Color? _dynamicColor(ColorScheme colorScheme) =>
      LyricPreferences.instance.useDynamicLyricColor
      ? colorScheme.primary
      : null;

  int get _glowThreshold =>
      _glowThresholdMs ??= EmphasizeEffect.resolveThresholdMs(
        songBpm: widget.songBpm,
        lines: <LyricLine>[
          for (final line in _parsedLyrics)
            LyricLine(
              startTime: line.timestamp.inMilliseconds,
              duration: 0,
              text: line.text,
              words: line.words,
            ),
        ],
      );

  /// 该行的逐字映射；null = 没有逐字时间，或文本对不上，按整行高亮。
  List<KaraokeChar>? _karaokeCharsOf(int index) {
    final _LyricLine line = _parsedLyrics[index];
    if (line.words.isEmpty || index >= _displayTexts.length) return null;
    return _karaokeChars.putIfAbsent(
      index,
      () => mapKaraokeChars(_displayTexts[index], line.words),
    );
  }

  /// 逐字高亮配色。[highlight] 为当前行高亮色，[inactive] 为普通行颜色。
  KaraokeColors _karaokeColors(
    int index,
    Color highlight,
    Color inactive,
    double darkness,
  ) {
    final LyricPreferences prefs = LyricPreferences.instance;
    final Color? custom = _prefs.customTextColor;
    final bool dynamicColor =
        custom == null && prefs.useDynamicLyricColor;
    Color? accent;
    final Color? cover = widget.accentColor;
    if (dynamicColor &&
        cover != null &&
        prefs.fillStyle != LyricFillStyle.lineUniform) {
      final bool bloom = prefs.fillStyle == LyricFillStyle.backgroundBloom;
      final Color source =
          (bloom ? _backgroundColor.value : null) ?? cover;
      const Color white = Color(0xFFFFFFFF);
      final Color raw = bloom
          ? Color(
              0xFF000000 | processBgBloomColor(source.toARGB32() & 0xFFFFFF),
            )
          : source;
      accent = Color.lerp(
        gradientAccentOnLight(source),
        Color.lerp(white, raw, prefs.gradientFillRatio.clamp(0.0, 1.0)),
        darkness,
      );
    }
    final bool glows =
        prefs.useGlowEffect &&
        !MediaQuery.disableAnimationsOf(context) &&
        !EmphasizeEffect.shouldSkipEmphasizeForLine(
          LyricLine(startTime: 0, duration: 0, text: _parsedLyrics[index].text),
        );
    return KaraokeColors(
      sung: highlight,
      // 单独设色 / 动态颜色时整行同色系，未唱部分减淡；主题色时与其他行同色
      unsung: custom != null || dynamicColor
          ? highlight.withValues(alpha: highlight.a * 0.5)
          : inactive,
      accent: accent,
      glow: glows ? (accent ?? highlight) : null,
    );
  }

  /// 该行的模糊半径：离当前行越远越模糊，分级与 AM 一致。
  double _blurSigmaOf(int index, {required bool isCurrent}) {
    final LyricPreferences prefs = LyricPreferences.instance;
    final double soft = prefs.softEdgeAntiAlias
        ? LyricLayout.softEdgeSigma(_prefs.fontSize)
        : 0;
    if (!prefs.useGaussianBlur ||
        isCurrent ||
        _browsing ||
        _currentLineIndex < 0 ||
        MediaQuery.disableAnimationsOf(context)) {
      return soft;
    }
    final int level = (1 + (index - _currentLineIndex).abs()).clamp(0, 5);
    return (level * prefs.blurIntensity).clamp(0.5, 10.0);
  }

  /// 该行的按行距渐隐倍率，与 AM 共用开关、系数与下限；用户滚动查看时不渐隐。
  double _distanceOpacityOf(int index, {required bool isCurrent}) {
    if (isCurrent || _browsing) return 1;
    final int anchor = _currentLineIndex < 0 ? 0 : _currentLineIndex;
    return LyricLayout.lineDistanceOpacityScale((index - anchor).abs());
  }

  /// 合并相邻且时间戳完全相同的行：第一行为主歌词，第二行为翻译，第三行为
  /// 罗马音，其余丢弃。
  ///
  /// 与 [LrcParser] 的同名规则保持一致（详见 `lrc_parser.dart`）。LyricsView
  /// 自带一套 LRC/KRC 正则解析，若不在这里合并，双行 LRC 的副行会被当成独立
  /// 主歌词行渲染，与 AppleLyricsView 的表现不一致。
  ///
  /// 必须在排序前执行：合并依赖源码相邻顺序（`List.sort` 不稳定）。
  void _collapseDuplicateTimestampLines() {
    if (_parsedLyrics.length < 2) return;
    final out = <_LyricLine>[];
    for (final line in _parsedLyrics) {
      final prev = out.isEmpty ? null : out.last;
      if (prev != null &&
          prev.timestamp == line.timestamp &&
          line.text.isNotEmpty &&
          line.text != '\u00A0') {
        if (prev.translation == null || prev.translation!.isEmpty) {
          out[out.length - 1] = _LyricLine(
            timestamp: prev.timestamp,
            text: prev.text,
            translation: line.text,
            roma: prev.roma,
          );
        } else if (prev.roma == null || prev.roma!.isEmpty) {
          out[out.length - 1] = _LyricLine(
            timestamp: prev.timestamp,
            text: prev.text,
            translation: prev.translation,
            roma: line.text,
          );
        }
        // 第 4 行及以后无槽位，直接丢弃
        continue;
      }
      out.add(line);
    }
    _parsedLyrics = out;
  }

  /// 将统一歌词模型中的翻译/罗马音合并到原有 MD3 主行。
  ///
  /// 主行仍由本文件原有的 LRC/KRC 解析器生成；结构化模型只按时间戳补充
  /// 副行。相同时间戳按出现顺序匹配，轻微精度差异允许 500ms 容差。
  void _mergeParsedMetadata() {
    final metadata = widget.parsedLyrics;
    if (metadata == null || metadata.isEmpty || _parsedLyrics.isEmpty) return;

    final used = <int>{};
    for (final line in _parsedLyrics) {
      var bestIndex = -1;
      var bestDelta = 501;
      for (var i = 0; i < metadata.length; i++) {
        if (used.contains(i)) continue;
        final delta =
            (metadata[i].startTime - line.timestamp.inMilliseconds).abs();
        if (delta <= 500 && delta < bestDelta) {
          bestIndex = i;
          bestDelta = delta;
        }
      }
      if (bestIndex < 0) continue;
      used.add(bestIndex);
      final source = metadata[bestIndex];
      // 逐字歌词的换行单元（见 [_wrapMainText]）。两套解析器偶有出入，
      // 只有拼接后与主行文本一致才采用，绝不因换行改变显示内容。
      if (source.words.map((w) => w.text).join().trim() == line.text) {
        line.words = source.words;
      }
      // 保留本文件解析出的副行：metadata 对应字段为 null 时不要覆盖。
      // （_parsedLyrics 每次重建，原本即为 null，该判断不改变既有行为）
      if (source.translation != null) line.translation = source.translation;
      // 音译取「整行读音」而非直接读 roma：逐字音译歌的 roma 已被解析层
      // 置空（去重），直接读会让 MD3 罗马音模式整行空白。
      final reading = LyricPronunciation.lineReading(source);
      if (reading.isNotEmpty) line.roma = reading;
      line.agentId = source.agentId;
    }
  }

  void _updateCurrentLine() {
    if (_parsedLyrics.isEmpty) return;

    final newIndex = _findLineIndex(_effPosition);
    final lineChanged = newIndex != _currentLineIndex;
    final scrollNeeded = _forceScroll || lineChanged;
    final int previousIndex = _currentLineIndex;
    // P0 优化：父组件经 positionNotifier 每 ~200ms 以新 position 重建本 Widget，
    // 行未变化时跳过 setState，避免播放中每 200ms 重建 ListView 可见行；
    // 仅在行切换或显式强制滚动（切歌定位/松手回弹）时才刷新。
    if (!lineChanged && !_forceScroll) return;
    if (lineChanged) {
      // 当前行变化 → 「仅当前行 / 已播行除外」下行高要跟着变（副行显隐）。
      // 只置脏标记，真正合成发生在下一次 build 的 [_ensureLayout]。
      _heightsDirty = true;
      _reflowPending =
          _initialJumpDone && !MediaQuery.disableAnimationsOf(context);
    }
    _currentLineIndex = newIndex;

    if (mounted) {
      setState(() {});
      // tv: 遥控期间互斥——用户刚移行就被「按播放进度回滚」拉回去会看不清自己
      // 在哪一行，故判据取「未进入遥控（_tvFocus == null）或状态机仍在跟随」。
      // following == false 期间只更新高亮，不回滚视图。
      final bool followPlayback = _tvFocus == null || _tvFocus!.following;
      if (scrollNeeded && !_userTouching && followPlayback && newIndex >= 0) {
        // 只有顺着唱到下一行才错峰；跳转、回弹仍整体移动
        if (_initialJumpDone &&
            newIndex == previousIndex + 1 &&
            previousIndex >= 0 &&
            LyricPreferences.instance.lineStagger &&
            !MediaQuery.disableAnimationsOf(context)) {
          _topsBeforeSwitch = _lineTopOffsets;
          _reflowPending = false;
        }
        _forceScroll = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToLine(newIndex, jump: !_initialJumpDone);
        });
      } else {
        _forceScroll = false;
      }
    }
  }

  /// 用直接偏移量计算滚动，不依赖 Scrollable.ensureVisible
  /// （ensureVisible 会冒泡到 TabBarView 的 PageView，破坏滚动状态）
  void _scrollToLine(int index, {bool jump = false}) {
    if (!_scrollController.hasClients) return;
    if (index < 0 || index >= _lineTopOffsets.length) return;
    final viewportHeight = _scrollController.position.viewportDimension;
    if (viewportHeight <= 0) return;

    // 行高自适应后各行高度不同，用累计偏移定位当前行顶部
    final targetOffset =
        _topPadding + _lineTopOffsets[index] - viewportHeight * 0.4;
    final clampedOffset =
        targetOffset.clamp(0.0, _scrollController.position.maxScrollExtent);

    if (jump) {
      _stagger.reset();
      _autoScrollTarget = null;
      _scrollController.jumpTo(clampedOffset);
    } else {
      _autoScrollTarget = clampedOffset;
      final int token = ++_autoScrollToken;
      _scrollController
          .animateTo(
            clampedOffset,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
          )
          .whenComplete(() {
            if (token == _autoScrollToken) _autoScrollTarget = null;
          });
    }
    // 首次定位已完成，后续行进中的行切换保持 300ms 平滑滚动
    _initialJumpDone = true;
  }

  /// 计算每行容器高度与累计偏移（缓存，仅在歌词/偏好/宽度变化时重测）。
  ///
  /// 行高 = 实际文本块高（按当前字号 TextPainter 完整测量，英文原词+翻译
  /// 超长行可换 2 行及以上，不截断）+ 行间留白。
  ///
  /// 换行自适应间距：一行歌词换行后的**内部**视觉行距不再固定 1.4，而是跟随
  /// 用户的行间距设置按 0.8× 缩放（[_wrapLineHeight]，与 Apple Music 风格歌词
  /// 的 `wrapLineHeightFactor` 一致）——换行块因此和整体行距成比例，不会在大
  /// 行间距下显得挤成一团。行与行之间的留白补足到 `fontSize * lineSpacing`，
  /// 单行歌词的行距与改动前完全一致。
  ///
  /// 行距下限取 1.4：英文 ascenders/descenders（g/y/p/j/l/h）需要更宽松的行距，
  /// 否则长英文行换行后字形会被上下行重叠/截断；lineSpacing 可低至 0.8，
  /// 以 1.4 为下限保证容器高度不低于文本块。
  void _ensureLayout(double width, double fontSize, String? fontFamily) {
    final bool needMeasure = _layoutDirty || _lastLayoutWidth != width;
    if (!needMeasure && !_heightsDirty) return;
    final List<double>? before = _topsBeforeSwitch;
    _topsBeforeSwitch = null;
    if (needMeasure) {
      _layoutDirty = false;
      _lastLayoutWidth = width;
      _measureLayout(width, fontSize, fontFamily);
    }
    final List<double> oldTops = _lineTopOffsets;
    _recomposeHeights();
    final bool reflow = _reflowPending;
    _reflowPending = false;
    if (needMeasure || oldTops.length != _lineTopOffsets.length) {
      _reflowFrom = const <double>[];
    } else {
      // 错峰已接手时只留上一段未走完的位移
      _reflowFrom = <double>[
        for (int i = 0; i < oldTops.length; i++)
          _reflowOffsetOf(i) + (reflow ? oldTops[i] - _lineTopOffsets[i] : 0),
      ];
      // 正在排版，不能同步通知监听者重建
      if (_reflowFrom.every((offset) => offset == 0)) {
        _reflowFrom = const <double>[];
      } else {
        _reflowRestarting = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _reflowRestarting = false;
          if (mounted) _reflow.forward(from: 0);
        });
      }
    }
    if (needMeasure) {
      _stagger.reset();
    } else if (before != null && before.length == _lineTopOffsets.length) {
      _beginStagger(before);
    }
  }

  void _beginStagger(List<double> before) {
    final int anchor = _currentLineIndex;
    if (anchor < 0 || !_scrollController.hasClients) return;
    final double viewport = _scrollController.position.viewportDimension;
    final double target = _lineTopOffsets[anchor] - viewport * 0.4;
    int first = anchor;
    while (first > 0 && _lineTopOffsets[first] > target) {
      first--;
    }
    int end = anchor + 1;
    final double bottom =
        _lineTopOffsets[anchor] + viewport + _lineHeights[anchor];
    while (end < _lineTopOffsets.length && _lineTopOffsets[end] < bottom) {
      end++;
    }
    _stagger.begin(
      anchor: anchor,
      firstVisible: first,
      end: end,
      layoutShift: (line) => before[line] - _lineTopOffsets[line],
    );
  }

  /// 全量重测：换行文本 + 逐行主行块高 + 逐行副行块高（不含范围判定）。
  void _measureLayout(double width, double fontSize, String? fontFamily) {
    _karaokeChars.clear();
    _blurGeneration++;
    final n = _parsedLyrics.length;
    final wrapHeight = _wrapLineHeight;
    // 行间留白：把单行行距补足到 fontSize * lineSpacing（不足则为 0）
    final spacingExtra = fontSize * (_prefs.lineSpacing - wrapHeight);
    _lineSpacingExtra = spacingExtra > 0 ? spacingExtra : 0.0;
    final bool balanced = LyricPreferences.instance.lineBalance;
    _cachedLineBalance = balanced;
    _cachedAutoSpace = LyricPreferences.instance.autoSpace;
    // Windows 使用内置字体（单档 Medium 500）时，请求字重高于 500 一律回落，
    // 避免假粗体合成（见 WindowsDefaultFont.bundledAwareFontWeight）。
    final FontWeight clampedWeight =
        WindowsDefaultFont.bundledAwareFontWeight(_prefs.fontWeight);
    final FontWeight clampedOther =
        WindowsDefaultFont.bundledAwareFontWeight(_prefs.otherFontWeight);
    final TextStyle mainStyle = TextStyle(
      fontSize: fontSize,
      height: wrapHeight,
      // 用当前行字重测量（当前行字重 >= 非当前行，可保证所有行不截断）
      fontWeight: clampedWeight,
      fontFamily: fontFamily,
    );
    final TextStyle auxStyle = TextStyle(
      fontSize: _auxiliaryFontSize(fontSize),
      height: _auxiliaryLineHeight,
      fontWeight: clampedOther,
      fontFamily: fontFamily,
    );
    // 换行与 AppleLyricsView 同一套计划（LyricWrapPlanner），断点落成硬换行。
    _displayTexts = List<String>.generate(
      n,
      (i) => _wrapMainText(_parsedLyrics[i], mainStyle, width, balanced),
    );
    _auxDisplayTexts = List<String?>.generate(n, (i) {
      final String? aux = _selectedAuxiliaryText(_parsedLyrics[i]);
      if (aux == null) return null;
      return _wrapPlainText(aux, auxStyle, width, balanced);
    });
    // 主行 / 副行块高分开存：行高按「副行范围」合成（[_recomposeHeights]），
    // 于是切行 / 切范围时无需重跑 TextPainter，只做 O(N) 加法。
    final List<double> mainHeights = List<double>.filled(n, 0);
    final List<double> auxHeights = List<double>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      final painter = TextPainter(
        text: _lyricSpan(_displayTexts[i], fontSize, style: mainStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: width);
      mainHeights[i] = painter.computeLineMetrics().fold<double>(
        0,
        (sum, m) => sum + m.height,
      );
      final auxiliaryText = _auxDisplayTexts[i];
      if (auxiliaryText == null) continue;
      final auxiliaryPainter = TextPainter(
        text: _lyricSpan(
          auxiliaryText,
          _auxiliaryFontSize(fontSize),
          style: auxStyle,
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: width);
      auxHeights[i] =
          auxiliaryPainter.computeLineMetrics().fold<double>(
            0,
            (sum, m) => sum + m.height,
          ) +
          // 上方间隙（与渲染侧 Padding.top 一致）+ 下方呼吸余量：
          // 行容器首尾相接，副行底边不补余量就会严丝合缝顶到下一行歌词，
          // 与 AppleLyricsView 侧修复前的「压行」同源。
          _auxiliaryFontSize(fontSize) * (0.25 + 0.35);
    }
    _mainHeights = mainHeights;
    _auxHeights = auxHeights;
    _heightsDirty = true;
  }

  /// 主行换行，与 AppleLyricsView 同口径：逐字歌词以 word 为单元（不会从词中间
  /// 断开），无逐字信息的行走文本分段 / 自动换行。
  String _wrapMainText(
    _LyricLine line,
    TextStyle style,
    double width,
    bool balanced,
  ) {
    if (line.text.isEmpty) return '...';
    if (line.words.isEmpty) {
      return _wrapPlainText(line.text, style, width, balanced);
    }
    return _planText(
      line.text,
      LyricWrapPlanner.forUnits(
        line.words.map((w) => w.text).toList(growable: false),
        style,
        width,
        balanced: balanced,
        space: LyricUnitSpace.words,
        autoSpace: _cachedAutoSpace,
        gapInUnitWidth: true,
      ),
    );
  }

  /// 无逐字信息的文本换行。关闭平衡时保持原文，交给 [Text] 自动换行。
  ///
  /// 间距只计入单元宽度（`gapInUnitWidth`），不往文本里插占位字符：
  /// 实际间距由 [_lyricSpan] 用字距画出。
  String _wrapPlainText(
    String text,
    TextStyle style,
    double width,
    bool balanced,
  ) {
    if (!balanced) return text;
    return _planText(
      text,
      LyricWrapPlanner.forUnits(
        segmentLyricUnits(text),
        style,
        width,
        balanced: true,
        space: LyricUnitSpace.segments,
        autoSpace: _cachedAutoSpace,
        gapInUnitWidth: true,
      ),
    );
  }

  /// 展示文本 → 带「中英文自动间距」的 span；**测量与渲染共用**，保证行高一致。
  ///
  /// 在需要间距的边界，给前一个字符加 0.125em 字距（与 AM 同宽），源文本不变。
  /// 换行处两侧隔着 `\n`，自然不会产生行尾间距。
  TextSpan _lyricSpan(String text, double fontSize, {TextStyle? style}) {
    if (!_cachedAutoSpace) return TextSpan(text: text, style: style);
    final AutospaceResult spaced = applyAutospace(text);
    if (!spaced.hasGaps) return TextSpan(text: text, style: style);
    final TextStyle gapStyle = TextStyle(
      letterSpacing: fontSize * kAutospaceGapScaleX,
    );
    final List<TextSpan> children = <TextSpan>[];
    int start = 0;
    for (int i = 1; i < text.length; i++) {
      if (!spaced.hasGapBefore(i)) continue;
      // 参与间距的字符都在 BMP 内，前一个字符恒为 1 个 UTF-16 单元
      if (i - 1 > start) {
        children.add(TextSpan(text: text.substring(start, i - 1)));
      }
      children.add(TextSpan(text: text.substring(i - 1, i), style: gapStyle));
      start = i;
    }
    children.add(TextSpan(text: text.substring(start)));
    return TextSpan(style: style, children: children);
  }

  /// 换行计划 → 展示文本（断点落成硬换行；单行保持原文）。
  static String _planText(String raw, LyricWrapPlan plan) {
    if (!plan.isMultiLine) return raw;
    return plan.rowTexts.join('\n').trim();
  }

  /// 该行此刻是否应当显示副行（按「副行范围」+ 副行开关 + 副行文本）。
  bool _shouldShowAux(int index) {
    if (index < 0 || index >= _parsedLyrics.length) return false;
    if (index >= _auxDisplayTexts.length) return false;
    if (_auxDisplayTexts[index] == null) return false;
    final double target = resolveAuxTarget(
      scope: LyricPreferences.instance.auxScope,
      enabled: _prefs.showAuxiliary,
      hasAuxText: true,
      lineIndex: index,
      currentLineIndex: _currentLineIndex,
    );
    return target > 0.5;
  }

  /// 按当前副行范围合成每行高度与累计偏移（O(N) 加法）。
  ///
  /// MD3 播放页是滚动视图而非自定义绘制，行高必须与渲染一致（否则点击跳行 /
  /// 自动滚动会命中错行），所以高度一次到位；切行时的高度变化由错峰或 [_reflow]
  /// 用位移抵消，不逐帧重排。
  void _recomposeHeights() {
    _heightsDirty = false;
    final n = _parsedLyrics.length;
    if (_mainHeights.length != n || _auxHeights.length != n) return;
    _cachedAuxScope = LyricPreferences.instance.auxScope;
    final List<double> heights = List<double>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      heights[i] =
          _mainHeights[i] +
          (_shouldShowAux(i) ? _auxHeights[i] : 0.0) +
          _lineSpacingExtra;
    }
    _lineHeights = heights;
    final List<double> tops = List<double>.filled(n, 0);
    for (var i = 1; i < n; i++) {
      tops[i] = tops[i - 1] + heights[i - 1];
    }
    _lineTopOffsets = tops;
  }

  /// 换行后的内部视觉行距系数：行间距设置的 0.8×，下限 1.4。
  ///
  /// 必须与渲染用的 `TextStyle.height` 保持一致，否则测量出的容器高度与实际
  /// 文本块高不符，长歌词会被裁切或多出空白。
  double get _wrapLineHeight {
    final scaled = _prefs.lineSpacing * _wrapLineHeightFactor;
    return scaled > _minWrapLineHeight ? scaled : _minWrapLineHeight;
  }

  /// 换行内部行距相对整体行间距的比例
  static const double _wrapLineHeightFactor = 0.8;

  /// 换行内部行距下限（避免英文 descenders 被裁切）
  static const double _minWrapLineHeight = 1.4;

  double _auxiliaryFontSize(double fontSize) {
    final scaled = fontSize * 0.7;
    return scaled > 12 ? scaled : 12;
  }

  static const double _auxiliaryLineHeight = 1.4;

  String? _selectedAuxiliaryText(_LyricLine line) {
    if (!_prefs.showAuxiliary) return null;
    final preferred = _prefs.displayMode;
    final mode = preferred == Md3LyricDisplayMode.translation
        ? (_hasTranslation
              ? Md3LyricDisplayMode.translation
              : Md3LyricDisplayMode.roma)
        : (_hasRoma
              ? Md3LyricDisplayMode.roma
              : Md3LyricDisplayMode.translation);
    final text = mode == Md3LyricDisplayMode.translation
        ? line.translation
        : line.roma;
    return text == null || text.isEmpty ? null : text;
  }

  /// 长按歌词：把整首文字交给共用的选取面板。
  void _onLineLongPress(int index) {
    if (index >= _parsedLyrics.length) return;
    if (_parsedLyrics[index].text.trim().isEmpty) return;
    AppHaptics.longPress(HapticCategory.gesture);
    showLyricTextSelectionSheet(
      context,
      lines: <SelectableLyricLine>[
        for (final line in _parsedLyrics)
          (text: line.text, aux: _selectedAuxiliaryText(line)),
      ],
      index: index,
    );
  }

  void _onLineTap(int index) {
    if (index < _parsedLyrics.length) {
      widget.onSeek(_parsedLyrics[index].timestamp);
      _cancelResumeTimer();
      _userTouching = false;
    }
  }

  /// tv: 惰性创建遥控焦点状态机。
  ///
  /// OK 提交出口是 [widget.onSeek]——与触屏 [_onLineTap] **同一条** seek 出口
  /// （行时间戳在该页就是 `_parsedLyrics[i].timestamp`，字段名照旧），
  /// 不新增第二套 seek 路径。
  TvLyricsFocus _ensureTvFocus() {
    return _tvFocus ??= TvLyricsFocus(
      lineCount: () => _parsedLyrics.length,
      onSeek: (ms) => widget.onSeek(Duration(milliseconds: ms)),
    );
  }

  /// tv: 行上/下键 → 状态机移行，再对目标行 `requestFocus`；左右放行（返回
  /// false）让焦点出得去（AGENTS §12.4 规则：只吃本控件真正消费的方向键）。
  bool _tvHandleDirection(TraversalDirection direction) {
    final TvLyricsFocus? focus = _tvFocus;
    if (focus == null || !focus.move(direction)) return false;
    final int? target = focus.focusedIndex;
    if (target == null) return true;
    final FocusNode? node = _tvLineNodes[target];
    if (node != null && node.canRequestFocus) {
      node.requestFocus();
    } else {
      // 目标行还没进 ListView 的构建窗口（视口外）：先把列表滚到那一行，等它
      // 建出来后再落焦。少了这一步，长按上下键越过已构建范围就再也移不动
      // （节点不在 `_tvLineNodes` 里，requestFocus 无处可发）。
      _scrollToLine(target, jump: true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _tvLineNodes[target]?.requestFocus();
      });
    }
    if (mounted) setState(() {});
    return true;
  }

  /// tv: OK → 焦点行跳到它的时间戳（状态机的 [TvLyricsFocus.commit]）。
  void _tvCommitFocusedLine() {
    _ensureTvFocus().commit(
      timeMsOfLine: (i) => _parsedLyrics[i].timestamp.inMilliseconds,
    );
  }

  /// tv: 行获得焦点 → 焦点行落到该行（即屏幕上看得见的那一行，红框与高亮
  /// 始终一致），并暂停按播放进度回滚；失焦 → 下一帧再判定是「行间移动」还是
  /// 「真的离开了歌词区」，后者清空状态机与提示。
  void _tvLineFocusChanged(int index, bool focused) {
    final TvLyricsFocus focus = _ensureTvFocus();
    if (focused) {
      focus.enter(currentIndex: index);
      TvHintBarScope.show(_tvLyricsHint);
      if (mounted) setState(() {});
      return;
    }
    // 失焦回调可能先于目标行的获焦回调触发，此刻判「是否已离开歌词区」会误判；
    // 延到下一帧按 primaryFocus 判定。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final FocusNode? primary = FocusManager.instance.primaryFocus;
      if (primary != null && _tvLineNodes.containsValue(primary)) return;
      _tvFocus?.exit();
      // 只在本页文案还在时清除：焦点落到了自带提示的控件（进度条等）时不覆盖。
      if (TvHintBarScope.current.value == _tvLyricsHint) {
        TvHintBarScope.clear();
      }
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final prefs = _prefs;
    final lyricTextColor = prefs.customTextColor;
    final double darkness = ThemeTransitionScope.darknessOf(context);
    // 「歌词动态颜色」与流光背景都没开时跟随外观主题；否则与 AM 同一口径：
    // 黑白，开了动态颜色时当前行取封面色。
    final LyricPreferences shared = LyricPreferences.instance;
    final Color? monochrome =
        shared.useFlowingBackground || shared.useDynamicLyricColor
        ? Color.lerp(Colors.black, Colors.white, darkness)
        : null;
    final themeProvider = context.read<ThemeProvider?>();
    // 全局界面文字颜色不得改变未单独设色的歌词；还原主题原本的副文字色。
    final defaultInactiveColor = monochrome != null
        ? monochrome.withValues(alpha: LyricLayout.unplayedOpacity)
        : themeProvider?.customTextColor == null
        ? colorScheme.onSurfaceVariant
        : ColorScheme.fromSeed(
            seedColor: themeProvider!.effectiveSeedColor,
            brightness: Theme.of(context).brightness,
          ).onSurfaceVariant;
    // 高亮色：自定义歌词色 > 封面动态色 > 黑白 > 主题主色
    final highlightColor =
        lyricTextColor ??
        _dynamicColor(colorScheme) ??
        monochrome ??
        colorScheme.primary;
    final inactiveColor =
        lyricTextColor?.withValues(alpha: 0.7) ?? defaultInactiveColor;
    final bool playedAbove = LyricPreferences.instance.useAboveLinesPlayedColor;
    final bool useBlur =
        LyricPreferences.instance.useGaussianBlur ||
        LyricPreferences.instance.softEdgeAntiAlias;
    final fontSize = prefs.fontSize;
    // 非当前行仍是歌词内容，下限取 12（与 LyricLayout 的可读下限一致）
    final otherFontSize = (fontSize - 3).clamp(12.0, fontSize);
    final fontFamily = prefs.effectiveFontFamily;

    // 排除全局 UI 缩放，歌词保持原始大小
    Widget content;
    if (_parsedLyrics.isEmpty) {
      content = Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.lyrics_outlined,
              size: 48,
              color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 12),
            Text(
              '暂无歌词',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    } else {
      // LayoutBuilder 提供实际宽度，用于测量每行是否换行（长英文歌词自适应行高）
      content = LayoutBuilder(
        builder: (context, constraints) {
          final availableWidth = constraints.maxWidth - 48; // 水平 padding 24*2
          _ensureLayout(availableWidth, fontSize, fontFamily);
          return Listener(
            onPointerDown: _onPointerDown,
            onPointerUp: _onPointerUp,
            onPointerCancel: (_) => _onPointerUp(PointerUpEvent()),
            child: NotificationListener<UserScrollNotification>(
              onNotification: _onUserScroll,
              child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.symmetric(
                vertical: _topPadding,
                horizontal: 24,
              ),
              itemCount: _parsedLyrics.length,
              itemBuilder: (context, index) {
                // tv: 焦点行沿用本页既有的「当前行 / 非当前行」配色体系
                // （见下方 AnimatedDefaultTextStyle 的 isCurrent 分支），
                // 不新增第二套视觉。
                final int? tvFocusedIndex =
                    kTvBuild ? _tvFocus?.focusedIndex : null;
                final isCurrent =
                    index == _currentLineIndex || index == tvFocusedIndex;
                // 「上方行使用已播颜色」：唱过的行沿用高亮色，字号字重仍按非当前行
                final bool highlighted =
                    isCurrent || (playedAbove && index < _currentLineIndex);
                final LyricPosition position = _positionOf(index);
                final TextAlign textAlign = switch (position) {
                  LyricPosition.left => TextAlign.left,
                  LyricPosition.center => TextAlign.center,
                  LyricPosition.right => TextAlign.right,
                };
                final line = _parsedLyrics[index];
                // 副行按「副行范围」显隐。行高已在 [_recomposeHeights] 里
                // 用同一判定合成，两处必须一致——否则会出现「预留了高度但
                // 不显示副行」的空白，或副行压到下一行。
                final bool showAux = _shouldShowAux(index);
                final auxiliaryText = _selectedAuxiliaryText(line);
                final auxiliaryFontSize = _auxiliaryFontSize(fontSize);
                // 只有正在唱的行逐字高亮（遥控焦点行仍是整行高亮）
                final List<KaraokeChar>? karaoke = index == _currentLineIndex
                    ? _karaokeCharsOf(index)
                    : null;
                final Widget mainText = Text.rich(
                  _lyricSpan(
                    index < _displayTexts.length
                        ? _displayTexts[index]
                        : (line.text.isEmpty ? '...' : line.text),
                    isCurrent ? fontSize : otherFontSize,
                  ),
                  textAlign: textAlign,
                  // 不截断：英文原词+翻译超长时完整换行显示
                );

                final Widget lineBody = Align(
                    alignment: switch (position) {
                      LyricPosition.left => Alignment.centerLeft,
                      LyricPosition.center => Alignment.center,
                      LyricPosition.right => Alignment.centerRight,
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: switch (position) {
                        LyricPosition.left => CrossAxisAlignment.start,
                        LyricPosition.center => CrossAxisAlignment.center,
                        LyricPosition.right => CrossAxisAlignment.end,
                      },
                      children: [
                        AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 200),
                          curve: Curves.easeInOut,
                          style: DefaultTextStyle.of(context).style.copyWith(
                            fontSize: isCurrent ? fontSize : otherFontSize,
                            fontWeight: isCurrent
                                ? WindowsDefaultFont.bundledAwareFontWeight(
                                    prefs.fontWeight)
                                : WindowsDefaultFont.bundledAwareFontWeight(
                                    prefs.otherFontWeight),
                            fontFamily: fontFamily,
                            // 逐字高亮时只取字形，透明度由配色决定
                            color: karaoke != null
                                ? highlightColor.withValues(alpha: 1)
                                : (highlighted
                                      ? highlightColor
                                      : inactiveColor),
                            // 与 _ensureLayout 的测量保持一致（换行内部行距）
                            height: _wrapLineHeight,
                          ),
                          child: karaoke == null
                              ? mainText
                              : ValueListenableBuilder<Color?>(
                                  valueListenable: _backgroundColor,
                                  child: mainText,
                                  builder: (context, _, child) =>
                                      Md3KaraokeLine(
                                        key: ValueKey<int>(index),
                                        words: line.words,
                                        chars: karaoke,
                                        colors: _karaokeColors(
                                          index,
                                          highlightColor,
                                          inactiveColor,
                                          darkness,
                                        ),
                                        positionMs: _positionMs,
                                        playing: widget.isPlaying,
                                        fontSize: fontSize,
                                        glowThresholdMs: _glowThreshold,
                                        child: child!,
                                      ),
                                ),
                        ),
                        if (auxiliaryText != null)
                          Md3AuxLine(
                            // 换歌或切换翻译 / 罗马音时直接换字，不播动画
                            key: ValueKey<String>(auxiliaryText),
                            visible: showAux,
                            anim: shared.auxAnim,
                            gap: auxiliaryFontSize * 0.25,
                            child: Text.rich(
                              _lyricSpan(
                                index < _auxDisplayTexts.length &&
                                        _auxDisplayTexts[index] != null
                                    ? _auxDisplayTexts[index]!
                                    : auxiliaryText,
                                auxiliaryFontSize,
                              ),
                              textAlign: textAlign,
                              style: TextStyle(
                                fontSize: auxiliaryFontSize,
                                height: _auxiliaryLineHeight,
                                fontWeight:
                                    WindowsDefaultFont.bundledAwareFontWeight(
                                  prefs.otherFontWeight),
                                fontFamily: fontFamily,
                                color: highlighted
                                    ? highlightColor.withValues(alpha: 0.7)
                                    : (lyricTextColor?.withValues(alpha: 0.5) ??
                                        defaultInactiveColor.withValues(
                                          alpha: defaultInactiveColor.a * 0.7,
                                        )),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                final Widget row = GestureDetector(
                  onTap: widget.doubleTapToJump
                      ? null
                      : () => _onLineTap(index),
                  onDoubleTap: widget.doubleTapToJump
                      ? () => _onLineTap(index)
                      : null,
                  onLongPress: kTvBuild ? null : () => _onLineLongPress(index),
                  child: Container(
                    // 行高随换行自适应（1 行或 2 行），不再裁切长歌词
                    height: _lineHeights[index],
                    child: AnimatedOpacity(
                      opacity: _distanceOpacityOf(index, isCurrent: isCurrent),
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 200),
                      curve: Curves.easeInOut,
                      child: useBlur
                          ? Md3LyricBlur(
                              sigma: _blurSigmaOf(index, isCurrent: isCurrent),
                              signature: (
                                _blurGeneration,
                                isCurrent,
                                highlighted ? highlightColor : inactiveColor,
                                showAux ? auxiliaryText : null,
                                position,
                              ),
                              live: karaoke != null,
                              child: lineBody,
                            )
                          : lineBody,
                    ),
                  ),
                );

                // tv: 每行一个遥控停点（上/下移行、OK 跳到该行时间戳）。
                // 非 TV 构建原样返回上面那棵树，触屏路径逐像素不变。
                final Widget shifted = AnimatedBuilder(
                  animation: Listenable.merge([_stagger, _reflow]),
                  child: row,
                  builder: (context, child) => Transform.translate(
                    offset: Offset(
                      0,
                      _stagger.offsetOf(index) + _reflowOffsetOf(index),
                    ),
                    child: child,
                  ),
                );
                if (!kTvBuild) return shifted;
                return _TvLyricLineRow(
                  key: ValueKey<int>(index),
                  index: index,
                  host: this,
                  child: shifted,
                );
              },
              ),
            ),
          );
        },
      );
    }

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
      child: content,
    );
  }
}

class _LyricLine {
  final Duration timestamp;
  final String text;
  String? translation;
  String? roma;

  /// 演唱者标识（TTML），供对唱布局分左右。
  String? agentId;

  /// 逐字单元（仅供换行使用）；空 = 无逐字信息。
  List<LyricWord> words = const <LyricWord>[];

  _LyricLine({
    required this.timestamp,
    required this.text,
    this.translation,
    this.roma,
  });
}

/// tv: 歌词行的遥控包装——每行一个停点，FocusNode 与行的挂载生命周期同生共死。
///
/// ## 为什么节点必须随行销毁并从登记表移除
///
/// `ListView.builder` 会把滚出构建窗口的行整棵销毁。若把节点留在
/// [_LyricsViewState._tvLineNodes] 里，之后 `requestFocus` 会点到已 `dispose`
/// 的节点（debug 下直接断言崩），也会让 `_tvLineFocusChanged` 的
/// 「焦点是否仍在歌词区」判定（`_tvLineNodes.containsValue`）被幽灵节点骗过。
/// 因此 [dispose] 必须**同时**移除登记项并释放节点。
///
/// ## 与触屏路径的关系
///
/// 只有调用方在 `kTvBuild` 分支才会构造本组件（见 itemBuilder 里的门控），
/// 非 TV 构建 `ListView` 的行仍是原 `GestureDetector`，逐像素不变。
/// `DpadFocusable` 的 `excludeChildFocus` 保持默认 true：内层
/// `GestureDetector` 不产生第二个停点（AGENTS §12.4 规则 3）。
class _TvLyricLineRow extends StatefulWidget {
  const _TvLyricLineRow({
    super.key,
    required this.index,
    required this.host,
    required this.child,
  });

  final int index;
  final LyricsViewState host;
  final Widget child;

  @override
  State<_TvLyricLineRow> createState() => _TvLyricLineRowState();
}

class _TvLyricLineRowState extends State<_TvLyricLineRow> {
  late final FocusNode _node;

  @override
  void initState() {
    super.initState();
    _node = FocusNode(debugLabel: 'tv/lyric-line-${widget.index}');
    widget.host._tvLineNodes[widget.index] = _node;
  }

  @override
  void dispose() {
    // 顺序要紧：先摘登记表，再释放节点（释放后访问会断言）。
    widget.host._tvLineNodes.remove(widget.index);
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DpadFocusable(
      focusNode: _node,
      onFocusChange: (focused) =>
          widget.host._tvLineFocusChanged(widget.index, focused),
      onSelect: widget.host._tvCommitFocusedLine,
      onDirection: widget.host._tvHandleDirection,
      child: widget.child,
    );
  }
}
