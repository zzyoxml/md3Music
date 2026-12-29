part of 'listening_rewind_page.dart';

enum _Slide {
  intro,
  minutes,
  yearNumbers,
  months,
  topArtist,
  artists,
  monthlyArtists,
  loyal,
  topTrack,
  tracks,
  album,
  firstSong,
  discoveries,
  rhythm,
  replay,
  outro,
}

/// 自然年会在常规亮点之间插入年度专属页；数据不足的分项直接省略。
List<_Slide> _slidesFor(ListeningRewind rewind) {
  final year = rewind.year;
  return [
    _Slide.intro,
    _Slide.minutes,
    if (year != null) _Slide.yearNumbers,
    if (year != null && rewind.monthlyMilliseconds.length >= 2) _Slide.months,
    if (rewind.topArtists.isNotEmpty) _Slide.topArtist,
    if (rewind.topArtists.length >= 3) _Slide.artists,
    if (year != null && year.monthlyTopArtists.length >= 2)
      _Slide.monthlyArtists,
    if (year != null && year.loyalArtist != null && year.loyalArtistDays > 1)
      _Slide.loyal,
    if (rewind.summary.tracks.isNotEmpty) _Slide.topTrack,
    if (rewind.summary.tracks.length >= 3) _Slide.tracks,
    if (rewind.topAlbums.isNotEmpty) _Slide.album,
    if (year?.firstPlay != null) _Slide.firstSong,
    if (rewind.newArtists.isNotEmpty) _Slide.discoveries,
    if (rewind.peakDay != null) _Slide.rhythm,
    if (rewind.replay != null) _Slide.replay,
    _Slide.outro,
  ];
}

/// 全屏故事回顾：6 秒自动推进；减弱动效关闭自动推进并直接切页。
/// 点击左右三分之一翻页、长按暂停、滑动翻页；保留 Windows 滚轮、键盘与 TV 焦点。
class _RewindStory extends StatefulWidget {
  const _RewindStory({
    required this.rewind,
    required this.period,
    required this.now,
  });

  final ListeningRewind rewind;
  final ListeningRewindPeriod period;
  final DateTime now;

  @override
  State<_RewindStory> createState() => _RewindStoryState();
}

class _RewindStoryState extends State<_RewindStory>
    with WidgetsBindingObserver {
  static const int _slideDurationMs = 6000;
  static const int _tickMs = 250;

  late final List<_Slide> _slides = _slidesFor(widget.rewind);
  final PageController _pages = PageController();
  final FocusNode _storyFocus = FocusNode(debugLabel: 'rewind/story');
  final GlobalKey _captureKey = GlobalKey();
  final GlobalKey _shareButtonKey = GlobalKey();

  int _index = 0;
  int _elapsedMs = 0;
  Timer? _progressTimer;
  Timer? _wheelIdleTimer;
  double? _wheelTargetPage;
  double _wheelAccum = 0;
  bool _pausedByGesture = false;
  bool _animatingPage = false;
  bool _sharing = false;
  bool _reduceMotion = false;
  bool _tickerEnabled = true;
  bool _depsInitialized = false;
  AppLifecycleState _lifecycle = AppLifecycleState.resumed;

  String get _rangeLabel => listeningRewindPeriodLabel(
    widget.period,
    year: widget.rewind.range.start.year,
    now: widget.now,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    final changed =
        !_depsInitialized ||
        reduceMotion != _reduceMotion ||
        tickerEnabled != _tickerEnabled;
    _depsInitialized = true;
    _reduceMotion = reduceMotion;
    _tickerEnabled = tickerEnabled;
    if (changed) _restartProgressTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    _restartProgressTimer();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _progressTimer?.cancel();
    _wheelIdleTimer?.cancel();
    _pages.dispose();
    _storyFocus.dispose();
    super.dispose();
  }

  bool get _shouldAutoAdvance {
    if (!mounted ||
        _reduceMotion ||
        !_tickerEnabled ||
        _pausedByGesture ||
        _lifecycle != AppLifecycleState.resumed) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (_slides.length <= 1) return false;
    return _index < _slides.length - 1;
  }

  void _restartProgressTimer() {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (!_shouldAutoAdvance) return;
    _progressTimer = Timer.periodic(
      const Duration(milliseconds: _tickMs),
      _onProgressTick,
    );
  }

  void _onProgressTick(Timer timer) {
    if (!mounted || !_shouldAutoAdvance) {
      timer.cancel();
      return;
    }
    if (_animatingPage) return;
    final next = _elapsedMs + _tickMs;
    if (next >= _slideDurationMs) {
      setState(() => _elapsedMs = _slideDurationMs);
      _go(_index + 1);
      return;
    }
    setState(() => _elapsedMs = next);
  }

  void _onPageChanged(int index) {
    if (index < 0 || index >= _slides.length) return;
    setState(() {
      _index = index;
      _elapsedMs = 0;
      _animatingPage = false;
    });
    _resetWheelTarget();
    _restartProgressTimer();
  }

  void _go(int index, {bool animate = true}) {
    if (_animatingPage || !_pages.hasClients) return;
    final clamped = index.clamp(0, _slides.length - 1);
    if (clamped == _index) return;
    _resetWheelTarget();
    _pausedByGesture = false;
    _animatingPage = true;
    final reduced = _reduceMotion || MediaQuery.disableAnimationsOf(context);
    if (animate && !reduced) {
      unawaited(
        _pages
            .animateToPage(
              clamped,
              duration: const Duration(milliseconds: 320),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              if (mounted) _animatingPage = false;
            }),
      );
    } else {
      _pages.jumpToPage(clamped);
      _animatingPage = false;
    }
  }

  void _flipStoryPage(int delta) {
    if (_slides.isEmpty) return;
    _go(_index + delta);
  }

  void _onStoryTap(TapUpDetails details, double width) {
    if (_slides.isEmpty) return;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final back = rtl
        ? details.localPosition.dx > width * 2 / 3
        : details.localPosition.dx < width / 3;
    _flipStoryPage(back ? -1 : 1);
  }

  void _onPauseChanged(bool paused) {
    if (_pausedByGesture == paused) return;
    setState(() => _pausedByGesture = paused);
    _restartProgressTimer();
  }

  KeyEventResult _handleStoryKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight) {
      _flipStoryPage(key == LogicalKeyboardKey.arrowLeft ? -1 : 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter) {
      _flipStoryPage(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _resetWheelTarget() {
    _wheelTargetPage = null;
    _wheelAccum = 0;
  }

  void _onWheelSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (HardwareKeyboard.instance.logicalKeysPressed.contains(
      LogicalKeyboardKey.shiftLeft,
    )) {
      return;
    }
    _handleWheelDelta(event.scrollDelta.dy);
  }

  void _handleWheelDelta(double dy) {
    if (_slides.isEmpty) return;
    _wheelAccum += dy;
    const notch = 100.0;
    final steps = (_wheelAccum / notch).truncate();
    if (steps == 0) return;
    _wheelAccum -= steps * notch;
    final base = _wheelTargetPage ?? _pages.page?.round().toDouble();
    if (base == null) return;
    final target = (base + steps).clamp(0.0, (_slides.length - 1).toDouble());
    _wheelTargetPage = target;
    if (_pages.hasClients && target != _pages.page) {
      _go(target.round());
    }
    _wheelIdleTimer?.cancel();
    _wheelIdleTimer = Timer(const Duration(milliseconds: 120), () {
      _wheelTargetPage = null;
      _wheelAccum = 0;
    });
  }

  /// 末页分享：先弹出汇总卡预览，或选择分享当前页。
  Future<void> _chooseShare() async {
    if (_sharing) return;
    _progressTimer?.cancel();
    final shareSlide = await showGlassM3EModalSheet<bool>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _RewindShareSheet(
        rewind: widget.rewind,
        period: widget.period,
        now: widget.now,
      ),
    );
    if (!mounted) return;
    if (shareSlide == true) {
      await _shareCurrentSlide();
    } else {
      _restartProgressTimer();
    }
  }

  /// 分享当前可见页（含故事背景，不含进度条/关闭/分享控制条）。
  Future<void> _shareCurrentSlide() async {
    if (_sharing) return;
    setState(() => _sharing = true);
    try {
      final pixelRatio = MediaQuery.devicePixelRatioOf(
        context,
      ).clamp(1.0, 4.0);
      final bytes = await ShareCardExporter.capturePng(
        _captureKey,
        pixelRatio: pixelRatio,
      );
      if (!mounted) return;
      final result = await ShareCardExporter.sharePng(
        bytes,
        fileName: 'MD3Music_年度回顾_${_rangeLabel}_当前页',
        text: '我的 $_rangeLabel 收听回顾',
        sharePositionOrigin: _rectOf(_shareButtonKey.currentContext),
      );
      if (mounted) _showShareResult(result);
    } catch (_) {
      if (mounted) showToast('无法分享你的回顾');
    } finally {
      if (mounted) {
        setState(() => _sharing = false);
        _restartProgressTimer();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palettes = [
      for (var i = 0; i < _slides.length; i++)
        _RewindPalette.of(context, i, widget.rewind),
    ];
    final palette = palettes[_index];
    final lastSlide = _index == _slides.length - 1;
    final compact = _isCompactLandscape(context);
    final autoAdvance = !_reduceMotion;
    final progress = autoAdvance
        ? (_elapsedMs / _slideDurationMs).clamp(0.0, 1.0)
        : 1.0;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value:
          ThemeData.estimateBrightnessForColor(palette.background) ==
              Brightness.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: Semantics(
        container: true,
        customSemanticsActions: {
          CustomSemanticsAction(label: '下一页'): () => _go(_index + 1),
          CustomSemanticsAction(label: '上一页'): () => _go(_index - 1),
        },
        child: Focus(
          focusNode: _storyFocus,
          autofocus: true,
          onKeyEvent: _handleStoryKey,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => _resetWheelTarget(),
            onPointerSignal: _onWheelSignal,
            child: LayoutBuilder(
              builder: (context, constraints) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (details) =>
                    _onStoryTap(details, constraints.maxWidth),
                onLongPressStart: (_) => _onPauseChanged(true),
                onLongPressEnd: (_) => _onPauseChanged(false),
                onLongPressCancel: () => _onPauseChanged(false),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(
                      key: _captureKey,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Positioned.fill(
                            child: _RewindBackdrop(
                              pages: _pages,
                              palettes: palettes,
                            ),
                          ),
                          PageView.builder(
                            controller: _pages,
                            itemCount: _slides.length,
                            onPageChanged: _onPageChanged,
                            itemBuilder: (context, index) => Semantics(
                              container: true,
                              label: '第 ${index + 1} 页，共 ${_slides.length} 页',
                              child: _RewindSlide(
                                key: ValueKey<String>(
                                  'rewind_slide_${_slides[index].name}',
                                ),
                                slide: _slides[index],
                                rewind: widget.rewind,
                                period: widget.period,
                                palette: palettes[index],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (lastSlide)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: SafeArea(
                          child: Padding(
                            padding: EdgeInsets.only(bottom: compact ? 10 : 20),
                            child: Center(
                              child: _Reveal(
                                order: 4,
                                child: KeyedSubtree(
                                  key: _shareButtonKey,
                                  child: FilledButton.icon(
                                    key: const ValueKey<String>('rewind_share'),
                                    style: compact
                                        ? FilledButton.styleFrom(
                                            minimumSize: const Size(72, 36),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 16,
                                            ),
                                            visualDensity:
                                                VisualDensity.compact,
                                            tapTargetSize:
                                                MaterialTapTargetSize.shrinkWrap,
                                          )
                                        : null,
                                    onPressed: _sharing ? null : _chooseShare,
                                    icon: const Icon(Icons.share),
                                    label: const Text('分享'),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: SafeArea(
                        child: Padding(
                          padding: compact
                              ? const EdgeInsetsDirectional.fromSTEB(20, 4, 4, 0)
                              : const EdgeInsetsDirectional.fromSTEB(
                                  16,
                                  8,
                                  4,
                                  0,
                                ),
                          child: Row(
                            children: [
                              Expanded(
                                child: _StoryProgress(
                                  count: _slides.length,
                                  index: _index,
                                  value: autoAdvance ? progress : 1,
                                  color: palette.foreground,
                                ),
                              ),
                              _CloseButton(color: palette.foreground),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StoryProgress extends StatelessWidget {
  const _StoryProgress({
    required this.count,
    required this.index,
    required this.value,
    required this.color,
  });

  final int count;
  final int index;
  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      children: [
        for (var i = 0; i < count; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          Expanded(
            child: Container(
              height: 4,
              decoration: ShapeDecoration(
                color: color.withValues(alpha: 0.28),
                shape: const StadiumBorder(),
              ),
              alignment: AlignmentDirectional.centerStart,
              child: FractionallySizedBox(
                heightFactor: 1,
                widthFactor: i < index
                    ? 1
                    : i == index
                    ? value.clamp(0.0, 1.0)
                    : 0,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: color,
                    shape: const StadiumBorder(),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}