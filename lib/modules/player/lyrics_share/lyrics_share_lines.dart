/// 把播放器歌词转换为分享候选项，并计算当前行/已选行。
library;

import '../../../widgets/apple_lyrics/models/lyric_line.dart';

/// 实况照片最长时长（毫秒）；超过时从尾部截断。
const int lyricsShareLiveMaxDurationMs = 10000;

class LyricsShareLine {
  const LyricsShareLine({
    required this.text,
    required this.startTimeMs,
    required this.durationMs,
    this.translation,
    this.words = const [],
  });

  final String text;
  final int startTimeMs;
  final int durationMs;

  /// 对应译文（已 trim，空则 null）；卡片开启「显示译文」时才渲染。
  final String? translation;

  /// 逐字时间戳（KRC / TTML 来源）；空列表表示无逐字信息，实况动效退化为
  /// 整行按 [startTimeMs] / [durationMs] 均摊。
  final List<LyricWord> words;
}

/// 过滤空行并 trim；保留主行文本、可选译文与逐字时间戳（不拼音译）。
List<LyricsShareLine> prepareLyricsShareLines(Iterable<LyricLine> lines) {
  final result = <LyricsShareLine>[];
  for (final line in lines) {
    final text = line.text.trim();
    if (text.isEmpty) continue;
    final translation = line.translation?.trim();
    result.add(
      LyricsShareLine(
        text: text,
        startTimeMs: line.startTime,
        durationMs: line.duration,
        translation:
            translation == null || translation.isEmpty ? null : translation,
        words: line.words,
      ),
    );
  }
  return result;
}

/// 返回 [positionMs] 对应的歌词行下标；行间伴奏空隙或早于首行返回 -1。
///
/// 传入的 [positionMs] 应已完成播放器歌词偏移/延迟补偿。LRC 行 duration 为 0
/// 时沿用「持续到下一行」；有明确 duration 时，结束到下一行之间视为空隙。
int lyricsShareCurrentIndex(
  List<LyricsShareLine> lines,
  int positionMs,
) {
  if (lines.isEmpty || positionMs < lines.first.startTimeMs) return -1;
  var index = -1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].startTimeMs <= positionMs) {
      index = i;
    } else {
      break;
    }
  }
  if (index < 0) return -1;
  final line = lines[index];
  final bool hasNext = index + 1 < lines.length;
  final int effectiveEnd;
  if (line.durationMs > 0) {
    effectiveEnd = line.startTimeMs + line.durationMs;
  } else if (hasNext) {
    effectiveEnd = lines[index + 1].startTimeMs;
  } else {
    return index;
  }
  if (positionMs <= effectiveEnd) return index;
  if (!hasNext || line.durationMs <= 0) return index;
  return -1;
}

/// 实况照片的时间窗（绝对歌曲时间，毫秒）。
class LyricsShareLiveWindow {
  const LyricsShareLiveWindow({
    required this.startMs,
    required this.durationMs,
    required this.truncated,
  });

  /// 窗口起点（最早选中行的开始时间）。
  final int startMs;

  /// 窗口时长，≤ [lyricsShareLiveMaxDurationMs]。
  final int durationMs;

  /// 是否因超过时长上限被尾部截断。
  final bool truncated;

  /// 窗口终点（不含）。
  int get endMs => startMs + durationMs;
}

/// 计算选中歌词行对应的实况照片时间窗。
///
/// 规则：起点 = 最早选中行的 [LyricsShareLine.startTimeMs]；终点 = 各选中行
/// 中最大的结束时间（[LyricsShareLine.durationMs] 为 0 时退化为下一候选行的
/// 开始时间，没有下一行则按 3000ms 兜底）。总时长超过
/// [lyricsShareLiveMaxDurationMs] 时从尾部截断。不连续选择时，中间未选中的
/// 行也会包含在窗口内。
LyricsShareLiveWindow? lyricsShareLiveWindow(
  List<LyricsShareLine> lines,
  Iterable<int> selected,
) {
  final indices = <int>[
    for (final i in selected)
      if (i >= 0 && i < lines.length) i,
  ]..sort();
  if (indices.isEmpty) return null;

  final startMs = lines[indices.first].startTimeMs;

  int lineEnd(int index) {
    final line = lines[index];
    if (line.durationMs > 0) return line.startTimeMs + line.durationMs;
    if (index + 1 < lines.length) {
      final next = lines[index + 1].startTimeMs;
      if (next > line.startTimeMs) return next;
    }
    return line.startTimeMs + 3000;
  }

  var endMs = startMs;
  for (final i in indices) {
    final lineEndMs = lineEnd(i);
    if (lineEndMs > endMs) endMs = lineEndMs;
  }
  if (endMs <= startMs) endMs = startMs + 3000;

  final rawDuration = endMs - startMs;
  final truncated = rawDuration > lyricsShareLiveMaxDurationMs;
  return LyricsShareLiveWindow(
    startMs: startMs,
    durationMs:
        truncated ? lyricsShareLiveMaxDurationMs : rawDuration,
    truncated: truncated,
  );
}

/// 把长按选择栏传出的可见行映射回分享候选项下标。
List<int> lyricsShareIndicesForSelection(
  List<LyricsShareLine> candidates,
  Iterable<LyricLine> selected,
) {
  final used = <int>{};
  final result = <int>[];
  for (final source in selected) {
    final text = source.text.trim();
    if (text.isEmpty) continue;
    var matched = -1;
    for (var i = 0; i < candidates.length; i++) {
      if (used.contains(i)) continue;
      if (candidates[i].startTimeMs == source.startTime &&
          candidates[i].text == text) {
        matched = i;
        break;
      }
    }
    if (matched < 0) {
      for (var i = 0; i < candidates.length; i++) {
        if (used.contains(i)) continue;
        if (candidates[i].startTimeMs == source.startTime) {
          matched = i;
          break;
        }
      }
    }
    if (matched >= 0) {
      used.add(matched);
      result.add(matched);
    }
  }
  result.sort();
  return result;
}