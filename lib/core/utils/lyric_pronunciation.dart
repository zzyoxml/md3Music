/// P2-2：逐字音译（pronunciation）的**去重与可用性判定唯一来源**。
///
/// 为什么要这个文件：音译来源有两类，能力完全不同，必须分开对待——
///
/// 1. **真正逐字**：TTML 的 `x-romanization` 里嵌了带 `begin/end` 的
///    `<span>` 时，每个读音片段自带时间，可逐字对齐（本文件只做判重，
///    配对在解析层按 span 直接完成，不需要猜）。
/// 2. **只有整行**：在线 KRC/LRC 的 `romaContent` 走
///    `LyricParserChain._mergeField` 合并进 `LyricLine.roma`，只有整行文本。
///
/// **刻意不做「整行音译按字数强行切分」**：日语罗马字的音节数与汉字数
/// 普遍不等（`運命の華` 4 字 vs `unmei no hana` 5 段），任何按字数/分段数
/// 的猜测都会给出错位读音，进而让第二条扫光在中途断开。宁可让整行音译
/// 继续走副行显示（现状），也不给用户一份假装逐字的错数据。
///
/// 因此本文件只提供两个可靠动作：
/// - [shouldDropAsDuplicate]：音译与原文实质相同 → 丢弃（否则副行重复正文）；
/// - [availableReading]：决定「该用什么音译文本」，供解析/渲染统一调用。
library;

import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';

/// 音译文本的去重与取舍。
class LyricPronunciation {
  LyricPronunciation._();

  /// 一行歌词**可显示的整行读音**（空串 = 没有音译可显示）。
  ///
  /// **逐字音译优先按词拼接**：逐字音译配对成功时解析层会把 [LyricLine.roma]
  /// 置空（避免同一读音显示两遍），于是只读 `roma` 的出口（MD3 播放页、
  /// 锁屏 / 桌面歌词、媒体通知）会拿到空串——真机表现为「罗马音模式空白」。
  /// 这里统一给出一个可显示文本：有逐字读音就按词拼（词内自带空格即分隔，
  /// 不做二次分词，避免 `kokorokarada` 这类黏连），否则回退整行 [roma]。
  ///
  /// AM 播放页的音译带**不走本函数**：它是逐字绘制的第二条带子，由
  /// `AppleLyricsView` 直接消费 `LyricWord.pronunciation`。
  static String lineReading(LyricLine line) {
    if (line.hasWordPronunciation) {
      final StringBuffer buf = StringBuffer();
      for (final LyricWord word in line.words) {
        if (word.pronunciation.isEmpty) continue;
        buf.write(word.pronunciation);
      }
      final String joined = collapseSpace(buf.toString());
      if (joined.isNotEmpty) return joined;
    }
    return line.roma ?? '';
  }

  /// 判断音译是否与原文重复，重复则应丢弃。
  ///
  /// 触发条件（任一）：
  /// - 两侧折叠空白后完全相同（忽略大小写）；
  /// - 去掉所有空白后相同，且**两侧都只含拉丁字母**——`Good night` 与
  ///   `Goodnight` 这类仅分词不同的英文歌词，罗马字栏没有信息量。
  ///
  /// 中文/日文原文配罗马字**永远不算重复**：那是真正的音译，必须保留。
  static bool shouldDropAsDuplicate(String original, String reading) {
    if (reading.isEmpty) return false;
    final String source = collapseSpace(original).toLowerCase();
    final String annotation = collapseSpace(reading).toLowerCase();
    if (annotation.isEmpty) return false;
    if (source == annotation) return true;
    if (source.replaceAll(' ', '') != annotation.replaceAll(' ', '')) {
      return false;
    }
    return isAllLatin(source) && isAllLatin(annotation);
  }

  /// 该行最终应当展示的音译文本（空串 = 不该展示）。
  ///
  /// [wordLevel] 优先：任一字带逐字音译时，整行音译应置空，
  /// 避免同一读音在「逐字层」与「副行」重复显示两遍。
  static String availableReading({
    required String original,
    required String lineReading,
    required bool wordLevel,
  }) {
    if (wordLevel) return '';
    if (lineReading.isEmpty) return '';
    if (shouldDropAsDuplicate(original, lineReading)) return '';
    return lineReading;
  }

  /// 折叠所有空白为单空格并去首尾。
  static String collapseSpace(String text) =>
      text.replaceAll(RegExp(r'\s+'), ' ').trim();

  /// 是否只含拉丁字母与空白（数字/标点视为非拉丁，宁可保守）。
  static bool isAllLatin(String text) {
    for (final int rune in text.runes) {
      if (rune == 0x20) continue;
      final bool isLatinLetter =
          (rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A);
      if (!isLatinLetter) return false;
    }
    return true;
  }
}
