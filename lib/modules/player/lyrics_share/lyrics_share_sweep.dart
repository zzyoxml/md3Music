/// 歌词分享卡片的实况逐字扫光（AM 逐字动效）。
///
/// 只负责「一行歌词（已折行）→ 按时间绘制」：折行结果、字号、字重、颜色、
/// 对齐全部由 [LyricsShareCard] 传入（与静态卡片同一套排版），这里只叠加
/// 基于 `LyricLine.words` 逐字时间戳的扫光状态。
///
/// 扫光数学直接复用 `widgets/apple_lyrics/renderers/lyric_sweep_fill.dart`
/// 的 [sweepFeather] 与 [sweepRampInto]（羽化宽度、4 停渐变、停点裁剪），不依赖
/// AppleLyricsView 的视口 / 滚动 / 全局 LyricPreferences。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../../widgets/apple_lyrics/renderers/lyric_sweep_fill.dart';
import 'lyrics_share_lines.dart';

/// 未唱到的字相对静态样式的透明度系数（AM 暗态用 0.2，卡片文字较小取 0.3）。
const double lyricsShareSweepDimFactor = 0.30;

/// 单个字符的演唱起止时间（毫秒，绝对歌曲时间）。
class LyricsShareCharTiming {
  const LyricsShareCharTiming(this.startMs, this.endMs);

  final int startMs;
  final int endMs;
}

/// 按 `line.words` 逐字时间戳拆出 [LyricsShareLine.text] 每个字符的起止时间。
///
/// `words` 为空（LRC / 纯文本）或与 `text` 对齐失败时，按行时间在整行字符上
/// 均摊（`durationMs` 为 0 时按 3000ms 兜底）。多字符的 word 在字内均分时长。
List<LyricsShareCharTiming> lyricsShareCharTimings(LyricsShareLine line) {
  final text = line.text;
  if (text.isEmpty) return const [];

  List<LyricsShareCharTiming> uniform(int startMs, int durationMs) {
    final total = durationMs > 0 ? durationMs : 3000;
    final length = text.length;
    return [
      for (var i = 0; i < length; i++)
        LyricsShareCharTiming(
          startMs + (total * i) ~/ length,
          startMs + (total * (i + 1)) ~/ length,
        ),
    ];
  }

  final fallback = uniform(line.startTimeMs, line.durationMs);
  if (line.words.isEmpty) return fallback;

  final timings = List<LyricsShareCharTiming?>.filled(text.length, null);
  var cursor = 0;
  for (final word in line.words) {
    final units = word.text.codeUnits;
    final count = units.length;
    if (count == 0) continue;
    for (var k = 0; k < count; k++) {
      final code = units[k];
      // words 与 text 的空白可能因为 trim / 合并而不一致：允许跳过 text 里的空白。
      while (cursor < text.length && text.codeUnitAt(cursor) != code) {
        final current = text.codeUnitAt(cursor);
        final isSpace = current == 0x20 || current == 0x09 ||
            current == 0x3000 || current == 0x0A || current == 0x0D;
        if (!isSpace) break;
        cursor++;
      }
      if (cursor >= text.length || text.codeUnitAt(cursor) != code) {
        // 对齐失败：整行退回按行时间均摊，避免逐字状态错位到别的字上。
        return fallback;
      }
      final start = word.startTime + (word.duration * k) ~/ count;
      final rawEnd = word.startTime + (word.duration * (k + 1)) ~/ count;
      timings[cursor] = LyricsShareCharTiming(
        start,
        rawEnd < start ? start : rawEnd,
      );
      cursor++;
    }
  }
  return [
    for (var i = 0; i < timings.length; i++) timings[i] ?? fallback[i],
  ];
}

/// 一个视觉行的文本与逐字时间（与 [text] 下标一一对应）。
class _SweepRow {
  const _SweepRow(this.text, this.timings);

  final String text;
  final List<LyricsShareCharTiming?> timings;

  int? get startMs {
    for (final timing in timings) {
      if (timing != null) return timing.startMs;
    }
    return null;
  }

  int? get endMs {
    for (var i = timings.length - 1; i >= 0; i--) {
      final timing = timings[i];
      if (timing != null) return timing.endMs;
    }
    return null;
  }
}

/// 把折行后的视觉行字符串对齐回原文的字符时间下标。
///
/// 折行只会去掉行首尾空白并把长词按字符拆开，字符顺序不变，因此顺序扫描
/// 原文匹配即可。
List<_SweepRow> _bindRows(
  List<String> rows,
  List<LyricsShareCharTiming> timings,
  String fullText,
) {
  final result = <_SweepRow>[];
  var cursor = 0;
  for (final row in rows) {
    final rowTimings = List<LyricsShareCharTiming?>.filled(row.length, null);
    for (var i = 0; i < row.length; i++) {
      final code = row.codeUnitAt(i);
      while (cursor < fullText.length && fullText.codeUnitAt(cursor) != code) {
        cursor++;
      }
      if (cursor >= fullText.length) break;
      rowTimings[i] = timings[cursor];
      cursor++;
    }
    result.add(_SweepRow(row, rowTimings));
  }
  return result;
}

/// 实况卡片里的一行歌词：按 [timeMs] 渲染逐字扫光。
///
/// - 本行还没开始唱：暗态（同色 × [lyricsShareSweepDimFactor]）；
/// - 正在唱：按扫光前端在该视觉行上做 4 停渐变（复用 [sweepRampInto]）；
/// - 唱完（含整行结束）：与静态卡片同款样式。
class LyricsShareSweepLine extends StatelessWidget {
  const LyricsShareSweepLine({
    super.key,
    required this.line,
    required this.rows,
    required this.style,
    required this.textAlign,
    required this.textDirection,
    required this.width,
    required this.timeMs,
  });

  final LyricsShareLine line;

  /// 与静态卡片同一套 `wrapLyrics` 折行结果；空行时传 `[line.text]`。
  final List<String> rows;

  /// 静态卡片给这一行的样式（含重点句 accent / 透明度 / 字重 / 字体）。
  final TextStyle style;

  final TextAlign? textAlign;
  final TextDirection textDirection;

  /// 引用块可用宽度（与静态 `Text` 的约束一致）。
  final double width;

  /// 绝对歌曲时间（毫秒）。
  final int timeMs;

  @override
  Widget build(BuildContext context) {
    final effective = DefaultTextStyle.of(context).style.merge(style);
    final color = effective.color ?? const Color(0xFFFFFFFF);
    final bound = _bindRows(rows, lyricsShareCharTimings(line), line.text);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final row in bound) _buildRow(effective, color, row),
      ],
    );
  }

  Widget _buildRow(TextStyle effective, Color color, _SweepRow row) {
    final startMs = row.startMs;
    final endMs = row.endMs;
    if (startMs == null || endMs == null || row.text.isEmpty) {
      return _plain(row.text, style);
    }
    if (timeMs >= endMs) return _plain(row.text, style);

    final dimColor = color.withValues(alpha: color.a * lyricsShareSweepDimFactor);
    if (timeMs < startMs) {
      return _plain(row.text, style.copyWith(color: dimColor));
    }

    // 正在唱：量出每个字符边界的 x，找当前扫光前端。
    final measureStyle = effective.copyWith(color: const Color(0xFFFFFFFF));
    final painter = TextPainter(
      text: TextSpan(text: row.text, style: measureStyle),
      textDirection: textDirection,
      maxLines: 1,
    )..layout();
    final length = row.text.length;
    final xs = List<double>.generate(
      length + 1,
      (i) => painter.getOffsetForCaret(TextPosition(offset: i), Rect.zero).dx,
    );
    var front = xs[length];
    LyricsShareCharTiming? current;
    var charWidth = 0.0;
    var active = false;
    for (var i = 0; i < length; i++) {
      final timing = row.timings[i];
      if (timing == null) continue;
      if (timeMs >= timing.endMs) continue;
      active = true;
      if (timeMs < timing.startMs) {
        // 字间空隙：前端停在上一字末尾（gap 保持）。
        front = xs[i];
      } else {
        final duration = timing.endMs - timing.startMs;
        final progress = duration <= 0
            ? 1.0
            : ((timeMs - timing.startMs) / duration).clamp(0.0, 1.0);
        front = xs[i] + (xs[i + 1] - xs[i]) * progress;
        current = timing;
        charWidth = (xs[i + 1] - xs[i]).abs();
      }
      break;
    }
    if (!active) {
      return _plain(row.text, style);
    }

    final alignment = textAlign ?? TextAlign.start;
    final rtl = textDirection == TextDirection.rtl;
    final double offsetX;
    if (alignment == TextAlign.center) {
      offsetX = (width - painter.width) / 2;
    } else if (alignment == TextAlign.right ||
        (alignment == TextAlign.end && !rtl) ||
        (alignment == TextAlign.start && rtl)) {
      offsetX = width - painter.width;
    } else {
      offsetX = 0;
    }

    final fontSize = effective.fontSize ?? 16;
    final rowHeightFactor = effective.height ?? 1.0;
    final feather = current != null
        ? sweepFeather(
            fontSize: fontSize,
            rowHeightFactor: rowHeightFactor,
            wordWidth: charWidth,
            wordDuration: Duration(
              milliseconds: math.max(1, current.endMs - current.startMs),
            ),
          )
        : sweepFeather(
            fontSize: fontSize,
            rowHeightFactor: rowHeightFactor,
            wordWidth: 0,
            wordDuration: Duration.zero,
          );

    final stops = List<double>.filled(4, 0);
    final colors = List<Color>.filled(4, const Color(0x00000000));
    final ok = sweepRampInto(
      rect: Rect.fromLTWH(0, 0, width, painter.height),
      front: offsetX + front,
      feather: feather,
      active: color,
      inactive: dimColor,
      rtl: rtl,
      outStops: stops,
      outColors: colors,
    );
    if (!ok) {
      // 过渡带不在可见范围内：整行仍属未唱区。
      return _plain(row.text, style.copyWith(color: dimColor));
    }

    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (Rect bounds) => ui.Gradient.linear(
        Offset.zero,
        Offset(bounds.width, 0),
        colors,
        stops,
      ),
      child: _plain(row.text, style.copyWith(color: const Color(0xFFFFFFFF))),
    );
  }

  Widget _plain(String text, TextStyle rowStyle) => Text(
        text,
        textAlign: textAlign,
        textDirection: textDirection,
        maxLines: 1,
        softWrap: false,
        style: rowStyle,
      );
}