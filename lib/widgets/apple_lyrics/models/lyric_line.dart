/// 统一歌词模型。
///
/// 定义 [LyricWord]（字级时间戳）与 [LyricLine]（行级时间戳 + 字列表）
/// 两个不可变值对象，供所有歌词解析器（KRC / LRC / 纯文本）输出统一结构，
/// 渲染层只认模型不关心来源。详见 spec.md "Requirement: 统一歌词模型"。
library;

import 'package:flutter/foundation.dart';

/// 单个注音（Ruby）片段。
///
/// 日语歌词的振假名：悬在该字上方的小字注音。一个 [LyricWord] 可以有多个
/// 片段（如 `別々` 对应 `べつ` + `べつ`），片段顺序即书写顺序。
///
/// [startTime] / [endTime] 为**可空**的独立时间（相对歌曲起点，毫秒）：
/// TTML 的 `s:ruby="text"` 可以带自己的 `begin/end`，没有时为空——空不代表
/// 时间 0，而是「跟随所属字」。渲染层当前只消费文本，时间留作后续逐注音扫光。
class LyricRuby {
  /// 注音文本（假名 / 罗马字等）。
  final String text;

  /// 独立起始时间（毫秒）；null 表示跟随所属字。
  final int? startTime;

  /// 独立结束时间（毫秒）；null 表示跟随所属字。
  final int? endTime;

  /// 常量构造函数。
  const LyricRuby(this.text, {this.startTime, this.endTime});

  /// 是否带独立时间（两端都已知且区间非负）。
  bool get hasTiming =>
      startTime != null && endTime != null && endTime! >= startTime!;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LyricRuby &&
          runtimeType == other.runtimeType &&
          text == other.text &&
          startTime == other.startTime &&
          endTime == other.endTime;

  @override
  int get hashCode => Object.hash(text, startTime, endTime);

  @override
  String toString() =>
      'LyricRuby(\'$text\', startTime: $startTime, endTime: $endTime)';
}

/// 单个歌词字（逐字时间戳）。
///
/// 用于 KRC 逐字渲染：每个字携带独立的起止时间，渲染器据此计算
/// mask alpha 渐变（已播字亮 / 未播字暗）。LRC 与纯文本不产生 [LyricWord]。
class LyricWord {
  /// 起始时间，毫秒，绝对时间（相对歌曲起点）。
  final int startTime;

  /// 持续时长，毫秒。
  final int duration;

  /// 歌词字面文本。
  final String text;

  /// 该字的注音片段（日语 Ruby）；空列表表示无注音。默认空常量列表。
  ///
  /// 注音**不计入** [text]：正文与注音是两条独立的文本层，正文排版口径
  /// 不因注音存在而改变（注音只在其上方增加一条窄带）。
  final List<LyricRuby> ruby;

  /// 该字的**逐字音译**（罗马字 / 粤拼等）；空串表示该字无音译。
  ///
  /// 与 [LyricLine.roma]（整行音译）的区别：本字段是「这一个字」的读音，
  /// 可与该字的演唱时间一起驱动第二条扫光（P2-2）。逐字音译配对成功时，
  /// 调用方应把整行的 [LyricLine.roma] 置空，避免同一信息显示两遍。
  final String pronunciation;

  /// 常量构造函数。
  const LyricWord({
    required this.startTime,
    required this.duration,
    required this.text,
    this.ruby = const [],
    this.pronunciation = '',
  });

  /// 该字是否带注音。
  bool get hasRuby => ruby.isNotEmpty;

  /// 该字是否带逐字音译。
  bool get hasPronunciation => pronunciation.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LyricWord &&
          runtimeType == other.runtimeType &&
          startTime == other.startTime &&
          duration == other.duration &&
          text == other.text &&
          pronunciation == other.pronunciation &&
          listEquals(ruby, other.ruby);

  @override
  int get hashCode => Object.hash(
        startTime,
        duration,
        text,
        pronunciation,
        Object.hashAll(ruby),
      );

  @override
  String toString() =>
      'LyricWord(startTime: $startTime, duration: $duration, text: \'$text\', '
      'ruby: ${ruby.length}, pronunciation: \'$pronunciation\')';
}

/// 单行歌词。
///
/// 既能承载逐字时间戳（[words] 非空，KRC 来源），也能承载整行时间戳
/// （[words] 为空，LRC / 纯文本来源）。渲染器通过 [hasWordTiming] 判断
/// 是否启用逐字 mask 渲染或整行降级渲染。
class LyricLine {
  /// 起始时间，毫秒。
  final int startTime;

  /// 持续时长，毫秒。
  final int duration;

  /// 整行纯文本（合并 [words] 的文本或直接来自 LRC 行）。
  final String text;

  /// 逐字时间戳列表，可能为空（LRC / 纯文本）。默认空常量列表。
  final List<LyricWord> words;

  /// 翻译文本，可空（如无翻译数据）。
  final String? translation;

  /// 罗马音/音译文本，可空（如无罗马音数据）。与 [translation] 并列，
  /// 二者可同时存在（如日语歌曲同时有中文翻译和罗马音）。
  final String? roma;

  /// 演唱者标识（TTML 的 `ttm:agent`，如 `v1`/`v2`/`v4`）。
  ///
  /// 供对唱布局按 agentId 区分左/右/中；非 TTML 歌词为 null。
  final String? agentId;

  /// 常量构造函数。[words] 默认空常量列表。
  const LyricLine({
    required this.startTime,
    required this.duration,
    required this.text,
    this.words = const [],
    this.translation,
    this.roma,
    this.agentId,
  });

  /// 该行是否有逐字时间戳。渲染器据此切换逐字 / 整行模式。
  bool get hasWordTiming => words.isNotEmpty;

  /// 该行是否有任一字的注音（P2-1）。无注音时所有注音相关逻辑零开销。
  bool get hasRuby {
    for (final LyricWord w in words) {
      if (w.hasRuby) return true;
    }
    return false;
  }

  /// 该行是否有任一字的逐字音译（P2-2）。无逐字音译时零开销。
  bool get hasWordPronunciation {
    for (final LyricWord w in words) {
      if (w.hasPronunciation) return true;
    }
    return false;
  }

  /// 行结束时间 = [startTime] + [duration]。
  int get endTime => startTime + duration;

  /// 复制并选择性覆盖部分字段。
  ///
  /// 主要供 [LyricParserChain] 合并翻译时使用：保留原行的 startTime / duration /
  /// text / words 不变，仅替换 translation 字段。其余字段如需覆盖也可显式传入。
  LyricLine copyWith({
    int? startTime,
    int? duration,
    String? text,
    List<LyricWord>? words,
    String? translation,
    String? roma,
    String? agentId,
    bool clearTranslation = false,
    bool clearRoma = false,
    bool clearAgentId = false,
  }) {
    return LyricLine(
      startTime: startTime ?? this.startTime,
      duration: duration ?? this.duration,
      text: text ?? this.text,
      words: words ?? this.words,
      translation: clearTranslation ? null : (translation ?? this.translation),
      roma: clearRoma ? null : (roma ?? this.roma),
      agentId: clearAgentId ? null : (agentId ?? this.agentId),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LyricLine &&
          runtimeType == other.runtimeType &&
          startTime == other.startTime &&
          duration == other.duration &&
          text == other.text &&
          translation == other.translation &&
          roma == other.roma &&
          agentId == other.agentId &&
          listEquals(words, other.words);

  @override
  int get hashCode => Object.hash(
        startTime,
        duration,
        text,
        translation,
        roma,
        agentId,
        Object.hashAll(words),
      );

  @override
  String toString() =>
      'LyricLine(startTime: $startTime, duration: $duration, text: \'$text\', '
      'words: ${words.length}, translation: ${translation == null ? 'null' : '\'$translation\''}, '
      'roma: ${roma == null ? 'null' : '\'$roma\''}, '
      'agentId: ${agentId == null ? 'null' : '\'$agentId\''})';
}
