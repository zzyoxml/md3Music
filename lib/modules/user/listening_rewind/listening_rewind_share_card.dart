part of 'listening_rewind_page.dart';

/// 汇总分享卡逻辑尺寸：3× 导出为 1080×1920 竖图。
const Size rewindShareCardSize = Size(360, 640);
const double _shareCardPixelRatio = 3.0;
const double _shareCardRowHeight = 40.0;

/// 汇总卡片：收听的分钟数、Top 艺人和 Top 歌曲放在一张图上。
/// 布局忽略设备字号与像素密度，保证手机/桌面产出同一张卡片。
class RewindShareCard extends StatelessWidget {
  const RewindShareCard({
    super.key,
    required this.rewind,
    required this.period,
    this.coverColor,
    this.now,
  });

  final ListeningRewind rewind;
  final ListeningRewindPeriod period;

  /// 第一首歌封面的主色，用来给背景染色。
  final Color? coverColor;

  /// 测试注入的当前时间，用于自然年「至今」标签。
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final artwork = rewind.summary.artistArtwork;
    final artists = rewind.topArtists.take(5).toList(growable: false);
    final tracks = rewind.summary.tracks.take(5).toList(growable: false);
    final tint = coverColor ?? Theme.of(context).colorScheme.primary;
    final label = listeningRewindPeriodLabel(
      period,
      year: rewind.range.start.year,
      now: now,
    );
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        devicePixelRatio: _shareCardPixelRatio,
        textScaler: TextScaler.noScaling,
      ),
      child: SizedBox.fromSize(
        size: rewindShareCardSize,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 两个色标都压到深色，白字在任何封面色上都清楚。
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color.lerp(tint, Colors.black, 0.5)!,
                    Color.lerp(tint, Colors.black, 0.85)!,
                  ],
                ),
              ),
            ),
            ShareCardShapes(
              foreground: Colors.white,
              accent: Color.lerp(tint, Colors.white, 0.55)!,
            ),
            DefaultTextStyle.merge(
              style: const TextStyle(color: Colors.white),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
                child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '你的回顾 · $label',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.labelLarge?.copyWith(
                      color: Colors.white.withValues(alpha: 0.8),
                    ),
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: _formatNumber(rewind.minutes),
                            style: textTheme.displaySmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                          TextSpan(
                            text: ' 分钟',
                            style: textTheme.titleMedium?.copyWith(
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                      maxLines: 1,
                    ),
                  ),
                  if (artists.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const _ShareCardHeading('顶级艺术家'),
                    for (final (index, artist) in artists.indexed)
                      _ShareCardRow(
                        rank: index + 1,
                        artwork: _Artwork(
                          uri: artwork[artist.key],
                          size: 32,
                          artist: true,
                        ),
                        title: artist.key,
                        subtitle: _minutesLabel(artist.value),
                      ),
                  ],
                  if (tracks.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const _ShareCardHeading('顶级曲目'),
                    for (final (index, total) in tracks.indexed)
                      _ShareCardRow(
                        rank: index + 1,
                        artwork: _Artwork(uri: total.track.artwork, size: 32),
                        title: total.track.title,
                        subtitle: total.track.artist,
                      ),
                  ],
                  const Spacer(),
                  Row(
                    children: [
                      const ShareCardAppIcon(
                        size: 22,
                        fallbackColor: Colors.white,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'MD3Music',
                        style: textTheme.labelLarge?.copyWith(
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          ],
        ),
      ),
    );
  }
}

class _ShareCardHeading extends StatelessWidget {
  const _ShareCardHeading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w700,
        color: Colors.white,
      ),
    ),
  );
}

class _ShareCardRow extends StatelessWidget {
  const _ShareCardRow({
    required this.rank,
    required this.artwork,
    required this.title,
    required this.subtitle,
  });

  final int rank;
  final Widget artwork;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = Colors.white.withValues(alpha: 0.75);
    return SizedBox(
      height: _shareCardRowHeight,
      child: Row(
        children: [
          SizedBox(
            width: 20,
            child: Text(
              '$rank',
              style: textTheme.labelLarge?.copyWith(color: muted),
            ),
          ),
          artwork,
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.labelSmall?.copyWith(color: muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 预览汇总卡片并可分享；点「分享此页」时 pop(true)，由故事页自己捕获当前页。
class _RewindShareSheet extends StatefulWidget {
  const _RewindShareSheet({
    required this.rewind,
    required this.period,
    required this.now,
  });

  final ListeningRewind rewind;
  final ListeningRewindPeriod period;
  final DateTime now;

  @override
  State<_RewindShareSheet> createState() => _RewindShareSheetState();
}

class _RewindShareSheetState extends State<_RewindShareSheet> {
  final GlobalKey _cardKey = GlobalKey();
  final GlobalKey _shareButtonKey = GlobalKey();
  bool _busy = false;
  Color? _coverColor;

  String get _label => listeningRewindPeriodLabel(
    widget.period,
    year: widget.rewind.range.start.year,
    now: widget.now,
  );

  @override
  void initState() {
    super.initState();
    unawaited(_extractCoverColor());
  }

  Future<void> _extractCoverColor() async {
    final tracks = widget.rewind.summary.tracks;
    if (tracks.isEmpty) return;
    final color = await ArtworkColorExtractor.extract(
      tracks.first.track.artwork,
      maxDecodeWidth: 480,
    );
    if (!mounted || color == null) return;
    setState(() => _coverColor = color);
  }

  Future<void> _shareSummary() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bytes = await ShareCardExporter.capturePng(
        _cardKey,
        pixelRatio: _shareCardPixelRatio,
      );
      if (!mounted) return;
      final result = await ShareCardExporter.sharePng(
        bytes,
        fileName: 'MD3Music_年度回顾_$_label',
        text: '我的 $_label 收听回顾',
        sharePositionOrigin: _rectOf(_shareButtonKey.currentContext),
      );
      if (mounted) _showShareResult(result);
    } catch (_) {
      if (mounted) showToast('无法分享你的回顾');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final previewHeight = math.min(
      MediaQuery.sizeOf(context).height * 0.6,
      rewindShareCardSize.height,
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: previewHeight,
              width: previewHeight * rewindShareCardSize.aspectRatio,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: FittedBox(
                  child: RepaintBoundary(
                    key: _cardKey,
                    child: RewindShareCard(
                      rewind: widget.rewind,
                      period: widget.period,
                      coverColor: _coverColor,
                      now: widget.now,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: KeyedSubtree(
                key: _shareButtonKey,
                child: FilledButton.icon(
                  key: const ValueKey<String>('rewind_share_summary'),
                  onPressed: _busy ? null : _shareSummary,
                  icon: const Icon(Icons.share),
                  label: const Text('分享汇总卡片'),
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                key: const ValueKey<String>('rewind_share_slide'),
                onPressed: _busy
                    ? null
                    : () => Navigator.of(context).pop(true),
                icon: const Icon(Icons.image_outlined),
                label: const Text('分享此页'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}