part of 'listening_rewind_page.dart';

/// 数字千分位格式化（不依赖 locale 数据，测试和真机输出一致）。
String _formatNumber(num value) {
  final n = value.round();
  final digits = n.abs().toString();
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return n < 0 ? '-$buffer' : buffer.toString();
}

String _shortDate(DateTime day) => '${day.month}月${day.day}日';

String _monthName(int month) {
  const names = [
    '一月',
    '二月',
    '三月',
    '四月',
    '五月',
    '六月',
    '七月',
    '八月',
    '九月',
    '十月',
    '十一月',
    '十二月',
  ];
  return names[(month - 1).clamp(0, 11)];
}

String _monthShort(int month) => '$month月';

String _weekdayName(int weekday) {
  const names = ['星期一', '星期二', '星期三', '星期四', '星期五', '星期六', '星期日'];
  return names[(weekday - 1).clamp(0, 6)];
}

String _minutesLabel(int milliseconds) =>
    '${(milliseconds / 60000).round()} 分钟';

String _playsLabel(int plays) =>
    plays == 1 ? '1次播放' : '${_formatNumber(plays)} 次播放';

String _streakLabel(int days) => days == 1 ? '1天' : '连续 $days 天';

/// 幻灯片内容，按块依次上浮淡入。
class _Column extends StatelessWidget {
  const _Column({required this.children, this.center = false});

  final List<Widget> children;
  final bool center;

  @override
  Widget build(BuildContext context) {
    final gap = _isCompactLandscape(context) ? 8.0 : 16.0;
    return DefaultTextStyle.merge(
      textAlign: center ? TextAlign.center : TextAlign.start,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: center
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.stretch,
        children: [
          for (final (index, child) in children.indexed)
            _Reveal(
              order: index,
              child: Padding(
                padding: EdgeInsets.only(top: index == 0 ? 0 : gap),
                child: child,
              ),
            ),
        ],
      ),
    );
  }
}

class _Reveal extends StatelessWidget {
  const _Reveal({required this.order, required this.child});

  final int order;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    const rise = Duration(milliseconds: 420);
    const fade = Duration(milliseconds: 320);
    const stagger = Duration(milliseconds: 90);
    final delay = stagger * order;
    final total = delay + rise;
    double progress(double elapsed, Duration length) =>
        (elapsed / length.inMicroseconds).clamp(0.0, 1.0);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: total.inMicroseconds.toDouble()),
      duration: total,
      builder: (context, time, child) {
        final elapsed = time - delay.inMicroseconds;
        final moved = Curves.easeOutBack.transform(progress(elapsed, rise));
        final opacity = Curves.easeOut.transform(progress(elapsed, fade));
        return Opacity(
          opacity: opacity.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, 28 * (1 - moved)),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

class _CountUp extends StatelessWidget {
  const _CountUp({required this.value, required this.format, this.fontSize});

  final int value;
  final String Function(num) format;
  final double? fontSize;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(
        begin: reduced ? value.toDouble() : 0,
        end: value.toDouble(),
      ),
      duration: reduced ? Duration.zero : const Duration(milliseconds: 1400),
      curve: Curves.easeOutCubic,
      builder: (context, current, _) => FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          format(current.round()),
          style: Theme.of(context).textTheme.displayLarge?.copyWith(
            fontSize: fontSize ?? 96,
            height: 1,
            fontWeight: FontWeight.w800,
            color: DefaultTextStyle.of(context).style.color,
          ),
        ),
      ),
    );
  }
}

enum _Size { regular, large, huge }

class _Headline extends StatelessWidget {
  const _Headline(this.text, {this.size = _Size.regular});

  final String text;
  final _Size size;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final style = switch (size) {
      _Size.regular => textTheme.headlineMedium,
      _Size.large => textTheme.headlineLarge,
      _Size.huge => textTheme.displayMedium,
    };
    return Text(
      text,
      style: style?.copyWith(
        fontWeight: FontWeight.w800,
        color: DefaultTextStyle.of(context).style.color,
      ),
    );
  }
}

class _Eyebrow extends StatelessWidget {
  const _Eyebrow(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w600,
      color: DefaultTextStyle.of(context).style.color?.withValues(alpha: 0.8),
    ),
  );
}

class _Body extends StatelessWidget {
  const _Body(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
      color: DefaultTextStyle.of(context).style.color?.withValues(alpha: 0.85),
    ),
  );
}

/// 简短高亮陈述：浅色胶囊而不是卡片。
class _Pill extends StatelessWidget {
  const _Pill(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(
      color: color.withValues(alpha: 0.14),
      shape: const StadiumBorder(),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
          color: DefaultTextStyle.of(context).style.color,
        ),
      ),
    ),
  );
}

class _Artwork extends StatelessWidget {
  const _Artwork({required this.uri, required this.size, this.artist = false});

  final String? uri;
  final double size;
  final bool artist;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final image = SizedBox.square(
      dimension: size,
      child: PlayerArtworkImage(
        artworkUri: uri,
        highResolution: false,
        isFill: true,
        iconSize: size * 0.4,
        backgroundColor: colors.surfaceContainerHighest,
        iconColor: colors.onSurfaceVariant,
      ),
    );
    if (artist) {
      return ClipPath(
        clipper: M3EClipper(Shapes.c9SidedCookie),
        child: image,
      );
    }
    final radius = size >= 120 ? 28.0 : 12.0;
    return ClipRRect(borderRadius: BorderRadius.circular(radius), child: image);
  }
}

class _RankedRow extends StatelessWidget {
  const _RankedRow({
    required this.artwork,
    required this.title,
    required this.subtitle,
    this.rank,
  });

  final int? rank;
  final Widget artwork;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final color = DefaultTextStyle.of(context).style.color;
    final compact = _isCompactLandscape(context);
    return Row(
      children: [
        if (rank case final rank?)
          SizedBox(
            width: compact ? 28 : 40,
            child: Text(
              '$rank',
              style: textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w800,
                color: color?.withValues(alpha: 0.55),
              ),
            ),
          ),
        artwork,
        SizedBox(width: compact ? 10 : 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
              Text(
                subtitle,
                maxLines: compact ? 2 : 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodyMedium?.copyWith(
                  color: color?.withValues(alpha: 0.8),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 两列大数字统计。
class _StatGrid extends StatelessWidget {
  const _StatGrid({required this.stats, required this.format});

  final List<(int, String)> stats;
  final String Function(num) format;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final color = DefaultTextStyle.of(context).style.color;
    Widget stat((int, String) entry) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _CountUp(value: entry.$1, format: format, fontSize: 56),
        Text(
          entry.$2,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
            color: color?.withValues(alpha: 0.8),
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // 横屏宽版（如 844 宽手机）用四列一行，避免年度数据页纵向溢出。
        final columns = constraints.maxWidth >= 560 ? 4 : 2;
        final rows = <Widget>[];
        for (var i = 0; i < stats.length; i += columns) {
          final children = <Widget>[];
          for (var j = 0; j < columns; j++) {
            if (j > 0) children.add(const SizedBox(width: 16));
            final index = i + j;
            children.add(
              Expanded(
                child: index < stats.length
                    ? stat(stats[index])
                    : const SizedBox.shrink(),
              ),
            );
          }
          rows.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: children,
            ),
          );
          if (i + columns < stats.length) rows.add(const SizedBox(height: 20));
        }
        return Column(children: rows);
      },
    );
  }
}

/// 十二个月的收听柱状图，[highlight] 以完整强调色突出。
class _MonthChart extends StatelessWidget {
  const _MonthChart({
    required this.milliseconds,
    required this.highlight,
    required this.accent,
  });

  final Map<int, int> milliseconds;
  final int highlight;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final peak = milliseconds.values.fold(0, math.max);
    final labelStyle = Theme.of(context).textTheme.labelMedium?.copyWith(
      fontWeight: FontWeight.w600,
      color: accent.withValues(alpha: 0.8),
    );
    final reduced = MediaQuery.disableAnimationsOf(context);
    final compact = _isCompactLandscape(context);
    return ExcludeSemantics(
      child: SizedBox(
        height: compact ? 140 : 180,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var month = 1; month <= 12; month++) ...[
              if (month > 1) const SizedBox(width: 6),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: TweenAnimationBuilder<double>(
                          tween: Tween(begin: reduced ? 1 : 0, end: 1),
                          duration: reduced
                              ? Duration.zero
                              : Duration(milliseconds: 300 + month * 45),
                          curve: Curves.easeOutCubic,
                          builder: (context, t, _) => FractionallySizedBox(
                            heightFactor:
                                peak <= 0 || (milliseconds[month] ?? 0) <= 0
                                ? 0
                                : math.max(
                                        0.04,
                                        (milliseconds[month] ?? 0) / peak,
                                      ) *
                                      t,
                            child: DecoratedBox(
                              decoration: ShapeDecoration(
                                color: month == highlight
                                    ? accent
                                    : accent.withValues(alpha: 0.3),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              child: const SizedBox(width: double.infinity),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text('$month', style: labelStyle),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 每个月份旁边显示当月听最久的艺人，两列排列。
class _MonthArtists extends StatelessWidget {
  const _MonthArtists({required this.months, required this.artwork});

  /// 按月历顺序的短月份名和艺人。
  final List<(String, String)> months;
  final Map<String, String?> artwork;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final color = DefaultTextStyle.of(context).style.color;
    Widget row((String, String) entry) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          _Artwork(uri: artwork[entry.$2], size: 36, artist: true),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.$1,
                  style: textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: color?.withValues(alpha: 0.7),
                  ),
                ),
                Text(
                  entry.$2,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    final half = (months.length / 2).ceil();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(children: [for (final e in months.take(half)) row(e)]),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(children: [for (final e in months.skip(half)) row(e)]),
        ),
      ],
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.label, required this.value, this.detail});

  final String label;
  final String value;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final color = DefaultTextStyle.of(context).style.color;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: textTheme.labelLarge?.copyWith(
            color: color?.withValues(alpha: 0.75),
          ),
        ),
        Text(
          detail == null ? value : '$value · $detail',
          style: textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
  }
}