/// 歌词无障碍语义标签生成（P3-3）。
///
/// 背景：歌词是纯 `CustomPaint` 绘制，屏幕阅读器读不到任何内容。本文件提供
/// **纯函数**把当前播放状态翻译成可朗读的文本，供 `AppleLyricsView` 的
/// `Semantics` 消费。
///
/// 设计取舍（对齐 LyricKt `updateContentDescription` 的思路，但更省）：
/// - **只暴露"当前行 + 下一行"**，不为每行建 Semantics 节点。理由：一屏可有
///   10+ 行，逐行建节点会让读屏软件在多行歌词里迷失；而用户真正关心的是
///   "现在唱到哪一句、下一句是什么"。
/// - 副行（翻译 / 罗马音）附在主语之后，用括号区分，不单独成句。
/// - 纯文本歌词（无时间轴）不朗读"下一行"（没有意义）。
///
/// 本文件是纯 Dart，不依赖 Flutter，便于单测。
library;

import '../models/lyric_line.dart';
import '../layout/lyric_preferences.dart';

/// 生成当前播放位置的语义标签。
///
/// [lines] 为可见歌词行（已做对唱过滤）；
/// [currentIndex] 为当前行下标（-1 表示尚未开唱 / 头部占位）；
/// [showAux] 是否朗读副行（翻译 / 罗马音）；
/// [displayMode] 决定副行取 [LyricLine.translation] 还是 [LyricLine.roma]。
String buildLyricSemanticsLabel({
  required List<LyricLine> lines,
  required int currentIndex,
  bool showAux = true,
  LyricDisplayMode displayMode = LyricDisplayMode.translation,
}) {
  if (lines.isEmpty) return '暂无歌词';

  // 尚未开唱（头部间奏 / 未到首行）：朗读首行作为预告
  if (currentIndex < 0) {
    final String first = _lineText(lines.first, showAux, displayMode);
    return first.isEmpty ? '暂无歌词' : '即将开始：$first';
  }

  final int idx = currentIndex >= lines.length ? lines.length - 1 : currentIndex;
  final String current = _lineText(lines[idx], showAux, displayMode);
  if (current.isEmpty) return '暂无歌词';

  final StringBuffer buffer = StringBuffer('当前：$current');
  // 下一行作为预告（纯文本歌词无时间轴时不预览）
  if (idx + 1 < lines.length) {
    final String next = _lineText(lines[idx + 1], showAux, displayMode);
    if (next.isNotEmpty) buffer.write('；下一句：$next');
  }
  return buffer.toString();
}

/// 单行文本（主行 + 可选副行）。
String _lineText(
  LyricLine line,
  bool showAux,
  LyricDisplayMode displayMode,
) {
  final String main = line.text.trim();
  if (!showAux) return main;
  final String? aux = displayMode == LyricDisplayMode.roma
      ? line.roma
      : line.translation;
  final String auxText = (aux ?? '').trim();
  if (auxText.isEmpty) return main;
  if (main.isEmpty) return auxText;
  return '$main（$auxText）';
}
