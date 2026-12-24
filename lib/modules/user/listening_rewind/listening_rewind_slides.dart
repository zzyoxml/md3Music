part of 'listening_rewind_page.dart';

/// 手机横屏等矮视口：宽而矮，需要横向布局与更紧凑的留白。
bool _isCompactLandscape(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width > size.height && size.height < 520;
}

/// 单页幻灯片的配色：Material 主题在色调容器之间轮换。
class _RewindPalette {
  const _RewindPalette(this.background, this.foreground, this.accent);

  factory _RewindPalette.of(
    BuildContext context,
    int index,
    ListeningRewind rewind,
  ) {
    final c = Theme.of(context).colorScheme;
    final pairs = [
      (c.primaryContainer, c.onPrimaryContainer, c.primary),
      (c.tertiaryContainer, c.onTertiaryContainer, c.tertiary),
      (c.secondaryContainer, c.onSecondaryContainer, c.secondary),
      (c.primary, c.onPrimary, c.primaryContainer),
      (c.tertiary, c.onTertiary, c.tertiaryContainer),
      (c.surfaceContainerHighest, c.onSurface, c.primary),
    ];
    final (background, foreground, accent) = pairs[index % pairs.length];
    return _RewindPalette(background, foreground, accent);
  }

  final Color background;
  final Color foreground;
  final Color accent;
}

class _RewindSlide extends StatelessWidget {
  const _RewindSlide({
    super.key,
    required this.slide,
    required this.rewind,
    required this.period,
    required this.palette,
  });

  final _Slide slide;
  final ListeningRewind rewind;
  final ListeningRewindPeriod period;
  final _RewindPalette palette;

  @override
  Widget build(BuildContext context) {
    final compact = _isCompactLandscape(context);
    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: compact ? 920 : 520),
          child: Padding(
            // 给顶部进度条和底部分享按钮留出空间。
            padding: compact
                ? const EdgeInsets.fromLTRB(40, 48, 40, 52)
                : const EdgeInsets.fromLTRB(28, 64, 28, 88),
            child: LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                primary: false,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: constraints.maxHeight,
                  ),
                  child: DefaultTextStyle.merge(
                    style: TextStyle(color: palette.foreground),
                    child: IconTheme.merge(
                      data: IconThemeData(color: palette.foreground),
                      child: _content(context, compact: compact),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, {required bool compact}) {
    final minutes = rewind.minutes;
    final tracks = rewind.summary.tracks;
    final artwork = rewind.summary.artistArtwork;
    final yearDetails = rewind.year;
    final yearLabel = '${rewind.range.start.year}';
    String tracksLabel(int count) => count == 1 ? '1首曲目' : '$count 首曲目';
    String daysLabel(int count) => count == 1 ? '1天活跃' : '$count 天活跃';
    String hoursLabel(int hours) =>
        hours == 1 ? '大约1小时的音乐' : '大约 $hours 小时的音乐';
    String newArtistsBody(int count) =>
        count == 1 ? '你发现了1位新艺术家' : '你发现了 $count 位新艺术家';
    String loyalBody(int days) => days == 1 ? '有1天陪伴你' : '有 $days 天陪伴你';

    /// 单封面人物/歌曲页：竖屏保持居中上下排；矮横屏改为封面在左、
    /// 文案在右，避免大封面把内容顶出首屏。
    Widget feature({
      required Widget eyebrow,
      required Widget artwork,
      required List<Widget> details,
    }) {
      if (!compact) {
        return _Column(center: true, children: [eyebrow, artwork, ...details]);
      }
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          artwork,
          const SizedBox(width: 32),
          Flexible(
            child: _Column(
              center: false,
              children: [eyebrow, ...details],
            ),
          ),
        ],
      );
    }

    Widget rankedColumns(Widget headline, List<Widget> rows) {
      if (!compact) return _Column(children: [headline, ...rows]);
      final half = (rows.length / 2).ceil();
      Widget column(List<Widget> items) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < items.length; i++)
            Padding(
              padding: EdgeInsets.only(bottom: i == items.length - 1 ? 0 : 6),
              child: items[i],
            ),
        ],
      );
      return _Column(
        children: [
          headline,
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: column(rows.take(half).toList())),
              const SizedBox(width: 20),
              Expanded(child: column(rows.skip(half).toList())),
            ],
          ),
        ],
      );
    }

    switch (slide) {
      case _Slide.intro:
        if (yearDetails != null) {
          return _Column(
            center: true,
            children: [
              const _Eyebrow('年度回顾'),
              _Headline('你的 $yearLabel 音乐年鉴', size: _Size.huge),
              const _Body('你今年播放的一切，从第一首歌到收听最多的月份。'),
            ],
          );
        }
        return _Column(
          center: true,
          children: [
            _Eyebrow(listeningRewindPeriodLabel(period)),
            const _Headline('你的回顾', size: _Size.huge),
            _Body(
              '回顾从 ${_shortDate(rewind.range.start)} 到 '
              '${_shortDate(rewind.range.lastDay)} 你播放的内容。',
            ),
          ],
        );
      case _Slide.yearNumbers:
        return _Column(
          children: [
            const _Headline('你的年度数据'),
            _StatGrid(
              stats: [
                (tracks.length, '歌曲'),
                (rewind.topArtists.length, '艺术家'),
                (rewind.topAlbums.length, '专辑'),
                (rewind.activeDays, '有音乐的天数'),
              ],
              format: _formatNumber,
            ),
            // 占比不足 1% 会读成「0%」，不展示。
            if (rewind.activeDayShare >= 1)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: _Pill(
                  '你有 ${rewind.activeDayShare}% 的日子在听音乐',
                  color: palette.foreground,
                ),
              ),
          ],
        );
      case _Slide.months:
        final biggest = rewind.biggestMonth!;
        return _Column(
          children: [
            const _Headline('逐月回顾'),
            _MonthChart(
              milliseconds: rewind.monthlyMilliseconds,
              highlight: biggest,
              accent: palette.foreground,
            ),
            _Body('你收听最多的月份是 ${_monthName(biggest)}'),
          ],
        );
      case _Slide.monthlyArtists:
        final months = yearDetails!.monthlyTopArtists.keys.toList()..sort();
        return _Column(
          children: [
            const _Headline('月度艺术家'),
            _MonthArtists(
              months: [
                for (final month in months)
                  (_monthShort(month), yearDetails.monthlyTopArtists[month]!),
              ],
              artwork: artwork,
            ),
          ],
        );
      case _Slide.loyal:
        final name = yearDetails!.loyalArtist!;
        return feature(
          eyebrow: const _Eyebrow('始终在你身边'),
          artwork: _Artwork(
            uri: artwork[name],
            size: compact ? 132 : 200,
            artist: true,
          ),
          details: [
            _Headline(name, size: _Size.large),
            _Pill(
              loyalBody(yearDetails.loyalArtistDays),
              color: palette.foreground,
            ),
          ],
        );
      case _Slide.firstSong:
        final first = yearDetails!.firstPlay!;
        return feature(
          eyebrow: const _Eyebrow('你的一年从这里开始'),
          artwork: _Artwork(
            uri: first.track.artwork,
            size: compact ? 132 : 220,
          ),
          details: [
            _Headline(first.track.title, size: _Size.large),
            _Body(first.track.artist),
            _Pill(
              '你第一个收听日 ${_shortDate(first.day)} 播放最多的歌曲',
              color: palette.foreground,
            ),
          ],
        );
      case _Slide.minutes:
        final change = rewind.changePercent;
        return _Column(
          center: true,
          children: [
            const _Eyebrow('你收听了'),
            _CountUp(
              value: minutes,
              format: _formatNumber,
              fontSize: compact ? 56 : null,
            ),
            const _Headline('分钟'),
            if (minutes >= 60)
              _Body(hoursLabel((minutes / 60).round())),
            if (change != null)
              _Pill(
                change.abs() < 5
                    ? '与上一时间段大致相同'
                    : change > 0
                    ? '比上一时间段多 $change%'
                    : '比上一时间段少 ${change.abs()}%',
                color: palette.foreground,
              ),
            _Body(
              '${_playsLabel(rewind.summary.plays)} · '
              '${tracksLabel(tracks.length)} · '
              '${daysLabel(rewind.summary.days.length)}',
            ),
          ],
        );
      case _Slide.topArtist:
        final top = rewind.topArtists.first;
        return feature(
          eyebrow: const _Eyebrow('你最爱的艺术家'),
          artwork: _Artwork(
            uri: artwork[top.key],
            size: compact ? 132 : 220,
            artist: true,
          ),
          details: [
            _Headline(top.key, size: _Size.large),
            _Body(
              '${_minutesLabel(top.value)} · '
              '占你收听时间的 ${rewind.topArtistShare}%',
            ),
          ],
        );
      case _Slide.artists:
        return rankedColumns(
          const _Headline('循环收听的艺术家'),
          [
            for (final (index, artist) in rewind.topArtists.take(5).indexed)
              _RankedRow(
                rank: index + 1,
                artwork: _Artwork(
                  uri: artwork[artist.key],
                  size: compact ? 40 : 56,
                  artist: true,
                ),
                title: artist.key,
                subtitle: _minutesLabel(artist.value),
              ),
          ],
        );
      case _Slide.topTrack:
        final top = tracks.first;
        return feature(
          eyebrow: const _Eyebrow('你最爱的歌曲'),
          artwork: _Artwork(
            uri: top.track.artwork,
            size: compact ? 136 : 240,
          ),
          details: [
            _Headline(top.track.title, size: _Size.large),
            _Body(top.track.artist),
            _Pill(
              '${_playsLabel(top.plays)} · ${_minutesLabel(top.milliseconds)}',
              color: palette.foreground,
            ),
          ],
        );
      case _Slide.tracks:
        return rankedColumns(
          const _Headline('循环播放的歌曲'),
          [
            for (final (index, total) in tracks.take(5).indexed)
              _RankedRow(
                rank: index + 1,
                artwork: _Artwork(
                  uri: total.track.artwork,
                  size: compact ? 40 : 56,
                ),
                title: total.track.title,
                subtitle: total.track.artist,
              ),
          ],
        );
      case _Slide.album:
        final album = rewind.topAlbums.first;
        return feature(
          eyebrow: const _Eyebrow('你反复聆听的专辑'),
          artwork: _Artwork(
            uri: album.artwork,
            size: compact ? 136 : 240,
          ),
          details: [
            _Headline(album.album, size: _Size.large),
            _Body('${album.artist} · ${_minutesLabel(album.milliseconds)}'),
          ],
        );
      case _Slide.discoveries:
        final count = rewind.newArtists.length;
        if (compact) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: _Column(
                  center: false,
                  children: [
                    const _Eyebrow('新发现'),
                    _CountUp(
                      value: count,
                      format: _formatNumber,
                      fontSize: 64,
                    ),
                    _Body(newArtistsBody(count)),
                  ],
                ),
              ),
              const SizedBox(width: 32),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final name in rewind.newArtists.take(3))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _RankedRow(
                          artwork: _Artwork(
                            uri: artwork[name],
                            size: 40,
                            artist: true,
                          ),
                          title: name,
                          subtitle: _minutesLabel(
                            rewind.summary.artists[name] ?? 0,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        }
        return _Column(
          center: true,
          children: [
            const _Eyebrow('新发现'),
            _CountUp(value: count, format: _formatNumber),
            _Body(newArtistsBody(count)),
            for (final name in rewind.newArtists.take(3))
              _RankedRow(
                artwork: _Artwork(uri: artwork[name], size: 48, artist: true),
                title: name,
                subtitle: _minutesLabel(rewind.summary.artists[name] ?? 0),
              ),
          ],
        );
      case _Slide.rhythm:
        final weekday = rewind.favoriteWeekday;
        return _Column(
          children: [
            const _Headline('你的收听节奏'),
            _Fact(
              label: '收听最多的一天',
              value: _shortDate(rewind.peakDay!),
              detail: _minutesLabel(rewind.peakDayMilliseconds),
            ),
            if (weekday != null)
              _Fact(label: '最喜欢的日子', value: _weekdayName(weekday)),
            _Fact(
              label: '最长连续天数',
              value: _streakLabel(rewind.longestStreak),
            ),
          ],
        );
      case _Slide.replay:
        final replay = rewind.replay!;
        return feature(
          eyebrow: const _Eyebrow('单曲循环'),
          artwork: _Artwork(
            uri: replay.track.artwork,
            size: compact ? 132 : 220,
          ),
          details: [
            _Headline(replay.track.title, size: _Size.large),
            _Body(replay.track.artist),
            _Pill(
              '你在 ${_shortDate(replay.day)} 播放了 ${replay.plays} 次',
              color: palette.foreground,
            ),
          ],
        );
      case _Slide.outro:
        final biggestMonth = rewind.biggestMonth;
        final headline = _Headline(
          yearDetails != null ? '这就是你的 $yearLabel' : '这就是你的回顾',
          size: _Size.large,
        );
        final body = _Body(
          yearDetails != null
              ? '为又一年的好音乐干杯。'
              : '继续收听。你的下一次回顾已经在形成中。',
        );
        final facts = <Widget>[
          _Fact(
            label: '你收听了',
            value: '${_formatNumber(minutes)} 分钟',
          ),
          if (rewind.topArtists.isNotEmpty)
            _Fact(
              label: '你最爱的艺术家',
              value: rewind.topArtists.first.key,
            ),
          if (tracks.isNotEmpty)
            _Fact(
              label: '你最爱的歌曲',
              value: tracks.first.track.title,
            ),
          if (yearDetails != null && biggestMonth != null)
            _Fact(
              label: '最多的月份',
              value: _monthName(biggestMonth),
            ),
          if (rewind.longestStreak > 1)
            _Fact(
              label: '最长连续天数',
              value: _streakLabel(rewind.longestStreak),
            ),
        ];
        if (!compact) {
          return _Column(children: [headline, body, ...facts]);
        }
        // 5 项事实在矮横屏用三列（2/2/1），避免纵向超出首屏被裁断。
        final columns = facts.length >= 5 ? 3 : 2;
        final perColumn = (facts.length / columns).ceil();
        Widget factsColumn(List<Widget> items) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < items.length; i++)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
                child: items[i],
              ),
          ],
        );
        return _Column(
          children: [
            headline,
            body,
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var column = 0; column < columns; column++) ...[
                  if (column > 0) const SizedBox(width: 20),
                  Expanded(
                    child: factsColumn(
                      facts
                          .skip(column * perColumn)
                          .take(perColumn)
                          .toList(growable: false),
                    ),
                  ),
                ],
              ],
            ),
          ],
        );
    }
  }
}

/// 所有幻灯片共用一层背景：大块 Expressive 形状缓慢漂浮、旋转，并跟随翻页滑动。
///
/// 挂共享 60fps [PlayerFrameDriver]，整层用单个 CustomPainter 直接绘制路径，
/// 每帧只重绘这一层（不逐帧 rebuild 形状 widget），也不会在 120Hz 屏上额外
/// 拉高整页帧率；减弱动效、页面不可见时自动摘掉驱动。
class _RewindBackdrop extends StatefulWidget {
  const _RewindBackdrop({required this.pages, required this.palettes});

  final PageController pages;
  final List<_RewindPalette> palettes;

  @override
  State<_RewindBackdrop> createState() => _RewindBackdropState();
}

class _RewindBackdropState extends State<_RewindBackdrop> {
  static const double _cycleSeconds = 24;

  final ValueNotifier<double> _phase = ValueNotifier<double>(0);
  late final Listenable _repaint;
  bool _driverBound = false;
  bool _shouldAnimate = false;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _repaint = Listenable.merge([widget.pages, _phase]);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shouldAnimate =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!_initialized || shouldAnimate != _shouldAnimate) {
      _initialized = true;
      _shouldAnimate = shouldAnimate;
      _syncDriver();
    }
  }

  void _syncDriver() {
    if (_shouldAnimate == _driverBound) return;
    if (_shouldAnimate) {
      PlayerFrameDriver.instance.addListener(_onTick);
    } else {
      PlayerFrameDriver.instance.removeListener(_onTick);
    }
    _driverBound = _shouldAnimate;
  }

  void _onTick() {
    _phase.value =
        (_phase.value +
            PlayerFrameDriver.step.inMilliseconds / (_cycleSeconds * 1000)) %
        1.0;
  }

  @override
  void dispose() {
    if (_driverBound) {
      PlayerFrameDriver.instance.removeListener(_onTick);
      _driverBound = false;
    }
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: CustomPaint(
        painter: _RewindBackdropPainter(
          pages: widget.pages,
          palettes: widget.palettes,
          phase: _phase,
          repaint: _repaint,
        ),
        child: const SizedBox.expand(),
      ),
    ),
  );
}

class _RewindBackdropPainter extends CustomPainter {
  _RewindBackdropPainter({
    required this.pages,
    required this.palettes,
    required this.phase,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final PageController pages;
  final List<_RewindPalette> palettes;
  final ValueNotifier<double> phase;

  /// SVG 形状归一化到 1×1 路径后缓存，避免每帧重复解析路径。
  static final Map<Shapes, Path> _unitPaths = <Shapes, Path>{};

  static Path _unitPath(Shapes shape) => _unitPaths.putIfAbsent(
    shape,
    () => M3EClipper(shape).getClip(const Size(1, 1)),
  );

  double get _page {
    if (pages.hasClients && pages.position.haveDimensions) {
      return pages.page ?? 0;
    }
    return pages.initialPage.toDouble();
  }

  void _drawShape(
    Canvas canvas,
    Size paintSize, {
    required Shapes kind,
    required double size,
    required Alignment alignment,
    required Offset orbit,
    required double speed,
    required double spin,
    required Color color,
    required double page,
    required double t,
  }) {
    final center = alignment.alongSize(paintSize);
    final dx = center.dx + math.sin(t * speed) * orbit.dx - page * size * 0.12;
    final dy = center.dy + math.cos(t * speed) * orbit.dy;
    final scale = 1 + 0.05 * math.sin(t * speed * 2);
    canvas.save();
    canvas.translate(dx, dy);
    canvas.rotate(t * spin + page * 0.5);
    canvas.scale(size * scale);
    canvas.translate(-0.5, -0.5);
    canvas.drawPath(_unitPath(kind), Paint()..color = color);
    canvas.restore();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (palettes.isEmpty || size.isEmpty) return;
    final last = palettes.length - 1;
    final page = _page.clamp(0.0, last.toDouble());
    final from = page.floor();
    final to = math.min(from + 1, last);
    final blend = page - from;
    final t = phase.value * 2 * math.pi;
    final a = palettes[from];
    final b = palettes[to];
    final foreground = Color.lerp(a.foreground, b.foreground, blend)!;
    final accent = Color.lerp(a.accent, b.accent, blend)!;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = Color.lerp(a.background, b.background, blend)!,
    );
    _drawShape(
      canvas,
      size,
      kind: Shapes.softBurst,
      size: 340,
      alignment: const Alignment(1.6, -1.1),
      orbit: const Offset(18, 14),
      speed: 1,
      spin: 0.25,
      color: foreground.withValues(alpha: 0.07),
      page: page,
      t: t,
    );
    _drawShape(
      canvas,
      size,
      kind: Shapes.c12SidedCookie,
      size: 260,
      alignment: const Alignment(-1.7, 1.15),
      orbit: const Offset(14, 20),
      speed: 1.3,
      spin: -0.2,
      color: foreground.withValues(alpha: 0.07),
      page: page,
      t: t,
    );
    _drawShape(
      canvas,
      size,
      kind: Shapes.c9SidedCookie,
      size: 96,
      alignment: const Alignment(0.95, 0.72),
      orbit: const Offset(10, 16),
      speed: 2,
      spin: 0.6,
      color: accent.withValues(alpha: 0.35),
      page: page,
      t: t,
    );
    _drawShape(
      canvas,
      size,
      kind: Shapes.softBurst,
      size: 56,
      alignment: const Alignment(-0.85, -0.55),
      orbit: const Offset(12, 8),
      speed: 1.7,
      spin: -0.8,
      color: accent.withValues(alpha: 0.3),
      page: page,
      t: t,
    );
  }

  @override
  bool shouldRepaint(covariant _RewindBackdropPainter oldDelegate) {
    if (!identical(oldDelegate.pages, pages)) return true;
    if (oldDelegate.palettes.length != palettes.length) return true;
    for (var i = 0; i < palettes.length; i++) {
      final a = oldDelegate.palettes[i];
      final b = palettes[i];
      if (a.background != b.background ||
          a.foreground != b.foreground ||
          a.accent != b.accent) {
        return true;
      }
    }
    return false;
  }
}