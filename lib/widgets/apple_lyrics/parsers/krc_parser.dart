/// KRC 明文歌词解析器
///
/// 解析已由 Node 侧解密/解码的 KRC 明文格式：
/// ```
/// [id:$00000000]
/// [ar:トゲナシトゲアリ]
/// [ti:運命の華]
/// [12500,4200]<0,300,0>運<300,400,0>命<700,500,0>の<1200,600,0>華
/// ```
///
/// 行级时间戳格式：`[start_ms,duration_ms]`
/// 字级时间戳格式：`<offset,duration,property>字文本`
/// 字的绝对 startTime = 行 startTime + 字 offset
///
/// KRC 与 LRC 不同：KRC 携带逐字时间戳信息，输出的 [LyricLine.words] 非空
/// （[LyricLine.hasWordTiming] 为 true），渲染层应启用逐字 mask 渲染。
/// 详见 spec.md "Requirement: KRC 解析器"。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show kDebugMode, kProfileMode, debugPrint;

import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';

/// KRC 明文解析器。
///
/// 将 KRC 明文解析为 [LyricLine] 列表（含逐字 [LyricWord]）。
/// 所有解析失败的情况（如格式损坏、抛异常）一律返回空列表，不向外抛异常。
class KrcParser {
  KrcParser._();

  /// 行首时间戳：`[start_ms,duration_ms]` 后接任意内容
  static final RegExp _lineTimestampRegex = RegExp(r'^\[(\d+),(\d+)\](.*)$');

  /// 字级标签：`<offset,duration>` 或 `<offset,duration,property>`
  /// property 字段可选（可能是 0 或其他整数，解析时忽略）
  static final RegExp _wordTagRegex = RegExp(r'<(-?\d+),(-?\d+)(?:,-?\d+)?>');

  /// 通用 KRC 元数据文本头正则：`[字母开头的文本标识符:...]`。
  ///
  /// 覆盖 [id:、[ar:、[manualoffset:] 等全部字母型文本头，避免枚举遗漏。
  /// 以数字开头的行（KRC 时间戳 `[123,456]`）不会命中。
  static final RegExp _metadataHeaderRegex = RegExp(
    r'^\[[A-Za-z][A-Za-z0-9]*:',
  );

  /// P2-1 增强：`[kana:...]` 逐字假名数据（**明文，不是 base64**）。
  ///
  /// 真实样本（Lemon / 紅蓮華 等日语歌）里它长这样：
  /// ```
  /// [kana:1し1きょく1へん1きょく1む1てき1え1がお…ゆ(889,168)め(1057,383)…]
  /// ```
  /// - `1` 是 token 分隔符（不是内容）；
  /// - token 文本是**假名读音**；
  /// - 部分 token 后跟 `(begin,dur)`，单位毫秒，与本文件行时间戳处于
  ///   **同一绝对时间域**（实测 `ゆ@889` 正好落在以 889 开头那一行的「夢」上）；
  /// - 元信息 token（作词/作曲/编曲的假名）没有时间，直接丢弃。
  ///
  /// 已用 4 首真实日语歌验证：357 个带时间的 token **全部**命中对应汉字，
  /// 零未命中。这让 P2-1 的注音从「仅 TTML」扩展到**在线 KRC 主流歌词源**。
  static final RegExp _kanaTagRegex = RegExp(r'\[kana:([^\]]*)\]');

  /// 时间戳括号 `(begin,dur)`：配对解析时先整体剥离，再按 `1` 切 token。
  ///
  /// 两段式而非单个正则的原因：单正则里「假名 + 可选括号」在连续 token
  /// 上容易把上一 token 的 `)` 吃进下一 token 的文本（实测得到 `)め`），
  /// 剥离后文本里只剩 `1` 与假名，切分变得确定。
  static final RegExp _kanaTimingRegex = RegExp(r'\((\d+),(\d+)\)');

  /// KRC 元数据行前缀列表
  ///
  /// 这些前缀匹配的行将被跳过，不进入歌词列表。
  static const List<String> _metadataPrefixes = [
    '[id:',
    '[ar:',
    '[ti:',
    '[by:',
    '[hash:',
    '[al:',
    '[sign:',
    '[qq:',
    '[total:',
    '[offset:',
    '[language:',
    '[kana:',
  ];

  /// 解析 KRC 明文为 LyricLine 列表，失败返回空列表
  ///
  /// 输入为已解密的 KRC 明文（含元数据头与逐字行）。
  /// 任何解析失败（包括格式损坏）都不抛异常，返回空列表或部分解析结果。
  static List<LyricLine> parse(String krcText) {
    try {
      final List<LyricLine> lines = [];
      if (krcText.isEmpty) return lines;

      // 按行拆分，兼容 \n 与 \r\n
      final rawLines = krcText.split(RegExp(r'\r?\n'));
      for (final rawLine in rawLines) {
        final line = rawLine.trim();

        // 空行跳过
        if (line.isEmpty) continue;

        // 元数据行跳过
        if (_isMetadata(line)) continue;

        // 行首时间戳匹配
        final lineMatch = _lineTimestampRegex.firstMatch(line);
        if (lineMatch == null) {
          // KRC 孤立 word tag 行（无行级时间戳）：剥离标签后追加到上一行
          if (_wordTagRegex.hasMatch(line) && lines.isNotEmpty) {
            final stripped = line.replaceAll(_wordTagRegex, '').trim();
            if (stripped.isNotEmpty) {
              final lastLine = lines.last;
              // text 与 words 必须同源：只拼 text 不补 words 时，换行计划按
              // words 计算、绘制也只覆盖 words 的部分，真机上表现为该行只
              // 显示前半句（居中/对唱时更明显）。
              final extraWords = _parseWords(line, lastLine.startTime);
              lines[lines.length - 1] = lastLine.copyWith(
                text: '${lastLine.text}$stripped',
                words: extraWords.isEmpty
                    ? lastLine.words
                    : <LyricWord>[...lastLine.words, ...extraWords],
              );
            }
          }
          continue;
        }

        // 解析行 startTime / duration（损坏时跳过此行）
        final int lineStart;
        final int lineDuration;
        try {
          lineStart = int.parse(lineMatch.group(1)!);
          lineDuration = int.parse(lineMatch.group(2)!);
        } catch (_) {
          continue;
        }

        // 剩余部分解析字级标签
        final rest = lineMatch.group(3) ?? '';
        final words = _parseWords(rest, lineStart);

        // 有合法行时间但没有文字/word tag 时保留不可见占位。它用于间奏和显式
        // 留白槽；直接丢弃会让下一句提前顶上，锁屏滚动节奏和几何都错位。
        if (words.isEmpty) {
          final plainText = rest.replaceAll(_wordTagRegex, '').trim();
          lines.add(
            LyricLine(
              startTime: lineStart,
              duration: lineDuration,
              text: plainText.isEmpty ? '\u00A0' : plainText,
            ),
          );
          continue;
        }

        // 整行文本由所有字文本拼接
        final text = words.map((w) => w.text).join();

        lines.add(
          LyricLine(
            startTime: lineStart,
            duration: lineDuration,
            text: text,
            words: words,
          ),
        );
      }

      // 按 startTime 升序排序，保证多行场景输出有序
      lines.sort((a, b) => a.startTime.compareTo(b.startTime));

      // === 日语 vs 粤语：两条读音通道必须区别开（实测数据差异很大）===
      //
      // | 歌                | [kana:] 假名 | [language:] 罗马字 |
      // |-------------------|-------------|--------------------|
      // | adrenaline(日语)  | 无          | 逐字罗马字 19/19   |
      // | Lemon(日语)       | 有（带时间） | 只有翻译           |
      // | 任我行(粤语)      | 无          | 逐字罗马字 59/59   |
      //
      // 语义上这是两种东西：
      // - 假名注音（P2-1，悬在字上方的小字）→ ruby；
      // - 罗马字音译（P2-2，正文下方的第二轨扫光）→ pronunciation。
      //
      // **同一首歌两者都有时只保留假名**（Lemon 属于此类）：假名是母语读音，
      // 罗马字只是它的拉丁转写，同时显示会让同一个字叠两层读音。
      final String? kanaRaw = _kanaTagRegex.firstMatch(krcText)?.group(1);
      final bool hasKana = kanaRaw != null && kanaRaw.trim().isNotEmpty;

      List<LyricLine> out = lines;
      if (!hasKana) {
        // 只有罗马字（adrenaline / 粤语歌）→ 走逐字音译
        out = _attachWordPronunciations(lines, krcText);
      }
      if (hasKana) {
        // 有假名 → 走注音（此时不叠加罗马字，避免一层字两种读音）
        out = _attachKanaRuby(out, kanaRaw);
      }
      return out;
    } catch (_) {
      // 整个解析失败时返回空列表，不抛异常
      return [];
    }
  }

  // ============== P2-2：[language:] 逐字罗马字 ==============

  /// `[language:<base64>]` 标签（JSON：`{"content":[{language, lyricContent}]}`）。
  static final RegExp _languageTagRegex = RegExp(r'\[language:([^\]]*)\]');

  /// 从 `[language:]` 提取**逐字罗马字**并写入 [LyricWord.pronunciation]。
  ///
  /// 为什么是粤语歌的主场：实测粤语 KRC 的 `entry[0].lyricContent` 是
  /// **逐字**罗马字，每行元素数与该行 KRC 字数**严格相等**：
  /// ```
  /// KRC : 天 真 得 只 有 你
  /// roma: tin zan da zi yau nei
  /// ```
  /// 4 首粤语歌实测 202 行全部对齐（任我行 59/59、浮夸 51/51、
  /// 葡萄成熟时 42/42、真的爱你 50/50），故可**按位置直接配对**，无需猜。
  ///
  /// **不能用 `language` 字段值判断**：粤语歌这里是 `language=0`，但英文歌的
  /// `language=0` 是中文翻译 —— 字段名不可靠。判据只能是**结构**：
  /// 每行元素数与字数逐行相等才算逐字罗马字。
  ///
  /// 安全阀：任一行数量不等即整体放弃（宁可退回副行整行音译，也不给错位读音）。
  static List<LyricLine> _attachWordPronunciations(
    List<LyricLine> lines,
    String krcText,
  ) {
    final String? raw = _languageTagRegex.firstMatch(krcText)?.group(1);
    if (raw == null || raw.trim().isEmpty || lines.isEmpty) return lines;

    List<dynamic> entries;
    try {
      var b64 = raw;
      b64 += '=' * ((4 - b64.length % 4) % 4);
      final String decoded = utf8.decode(base64.decode(b64));
      entries = (jsonDecode(decoded) as Map<String, dynamic>)['content'] as List;
    } catch (_) {
      return lines;
    }

    for (final dynamic e in entries) {
      if (e is! Map) continue;
      final dynamic lc = e['lyricContent'];
      if (lc is! List || lc.isEmpty) continue;
      // 与 KRC 行按**顺序**对应（两者行数相等才可信）
      if (lc.length != lines.length) continue;
      // 逐行校验：行内元素数必须等于该行字数（跳过空行/占位行）
      bool usable = true;
      int checkedLines = 0;
      for (int i = 0; i < lines.length; i++) {
        final dynamic romaLine = lc[i];
        if (romaLine is! List) {
          usable = false;
          break;
        }
        final int wordCount = lines[i].words.length;
        if (wordCount == 0) continue; // 间奏占位行不参与
        if (romaLine.length != wordCount) {
          // 取证：区分数「按词」还是「按音节」——日语歌音节数常多于词数，
          // 若这里频繁失配就得补一条按词内读音拼接的降级路径（不猜位置）。
          _tracePronMismatch(
            index: i,
            lineText: lines[i].text,
            wordCount: wordCount,
            readingCount: romaLine.length,
            readings: romaLine,
          );
          usable = false;
          break;
        }
        checkedLines++;
      }
      if (!usable || checkedLines == 0) continue;

      final List<LyricLine> result = List<LyricLine>.of(lines);
      bool any = false;
      for (int i = 0; i < lines.length; i++) {
        final List<dynamic> romaLine = (lc[i] as List).cast<dynamic>();
        if (lines[i].words.isEmpty) continue;
        final List<LyricWord> words = List<LyricWord>.of(lines[i].words);
        for (int k = 0; k < words.length; k++) {
          // **保留尾随空格**：酷狗的 roma 形如 `"tin "`（每词尾带一个空格），
          // 它正是词与词之间的分隔。早期 `.trim()` 把它削掉，拼成整条带后
          // 就成了 `lingsanyugwei...` 一团（真机反馈「空格没了」）。
          // 只去首部空白（对齐用），保留尾部。
          final String reading = romaLine[k].toString().trimLeft();
          if (reading.trim().isEmpty) continue;
          // 标点/空格/拉丁原文本身不需要音译（实测 roma 会原样返回标点）。
          // **假名必须保留**：日语逐字罗马音是按**词**给的，假名助词、送假名
          // 也带读音（`越してきたんだよ` 只有 `越` 是汉字，其余全是假名）。
          // 早期只认 CJK 表意区（粤语全汉字口径），日语歌会被削成只剩汉字词
          // 的读音，真机表现为「音译带只显示开头几个音节」。
          if (!_needsReading(words[k].text)) continue;
          words[k] = LyricWord(
            startTime: words[k].startTime,
            duration: words[k].duration,
            text: words[k].text,
            ruby: words[k].ruby,
            pronunciation: reading,
          );
          any = true;
        }
        result[i] = lines[i].copyWith(words: words);
      }
      if (!any) continue;
      _tracePronAttached(result);
      // 逐字音译成功：整行 roma 置空，避免同一读音显示两遍
      return result
          .map((LyricLine l) => l.copyWith(clearRoma: true))
          .toList();
    }
    return lines;
  }

  /// 取证日志：逐字音译挂载结果（真机 `adb logcat -s flutter` 可读）。
  ///
  /// 只打印前两行与前若干词，够判断「日语是按词还是按音节」「假名是否挂上」，
  /// 又不至于把整首歌词刷进日志。
  static void _tracePronAttached(List<LyricLine> lines) {
    if (!(kDebugMode || kProfileMode)) return;
    int printed = 0;
    for (final LyricLine l in lines) {
      if (printed >= 2) break;
      if (l.words.isEmpty || !l.hasWordPronunciation) continue;
      final String sample = l.words
          .where((LyricWord w) => w.hasPronunciation)
          .take(10)
          .map((LyricWord w) => '${w.text}→${w.pronunciation.trim()}')
          .join(' | ');
      debugPrint(
        '[PronAttach] "${l.text}" words=${l.words.length} '
        'withPron=${l.words.where((LyricWord w) => w.hasPronunciation).length} '
        '«$sample»',
      );
      printed++;
    }
  }

  /// 取证日志：逐行元素数与词数失配（放弃逐字音译的那一行）。
  static void _tracePronMismatch({
    required int index,
    required String lineText,
    required int wordCount,
    required int readingCount,
    required List<dynamic> readings,
  }) {
    if (!(kDebugMode || kProfileMode)) return;
    final String sample = readings
        .take(10)
        .map((dynamic e) => e.toString().trim())
        .join(' | ');
    debugPrint(
      '[PronMismatch] line#$index "$lineText" words=$wordCount '
      'readings=$readingCount «$sample»',
    );
  }

  /// 该词是否需要挂音译（**唯一判据**：只有"读得出来"的文字才挂）。
  ///
  /// 排除项：拉丁原文、数字、标点、空白、emoji —— 实测 roma 对这些会原样
  /// 回声（`Love` → `Love`），挂上去等于把正文抄一遍。
  ///
  /// 纳入项：
  /// - CJK 表意文字（汉字）：粤语/日语/国语的实词都靠它；
  /// - **平假名 / 片假名 / 半角片假名 / 片假名语音扩展**：日语逐字罗马音按
  ///   词给，假名助词与送假名同样带读音，漏掉它们会让日语歌的音译带只剩
  ///   汉字词那一截（用户反馈「逐字罗马音显示不全」的根因就在这）。
  static bool _needsReading(String text) {
    for (final int rune in text.runes) {
      final bool isIdeograph =
          (rune >= 0x3400 && rune <= 0x4DBF) ||
          (rune >= 0x4E00 && rune <= 0x9FFF) ||
          (rune >= 0xF900 && rune <= 0xFAFF);
      if (isIdeograph) return true;
      final bool isKana =
          (rune >= 0x3040 && rune <= 0x309F) || // 平假名
          (rune >= 0x30A0 && rune <= 0x30FF) || // 片假名
          (rune >= 0x31F0 && rune <= 0x31FF) || // 片假名语音扩展
          (rune >= 0xFF66 && rune <= 0xFF9D); // 半角片假名
      if (isKana) return true;
    }
    return false;
  }

  /// 解析 `[kana:]` 明文为 (假名, begin, dur) 列表（只保留带时间的 token）。
  ///
  /// 两段式：先按顺序抽出所有 `(begin,dur)`，再把文本按 `1` 切成 token，
  /// 最后按**在原串中的先后**把两者的数量对齐：
  /// - 无时间的 token（作词/作曲等元信息假名）直接丢弃；
  /// - 带时间的 token 与时间戳一一对应（实测两者数量严格相等）。
  static List<({String kana, int begin, int dur})> _parseKanaTokens(
    String raw,
  ) {
    // 1) 时间戳的 begin/dur 与它前面那段假名/数字串的「文本片段」
    final List<({int begin, int dur})> timings = <({int begin, int dur})>[];
    for (final Match m in _kanaTimingRegex.allMatches(raw)) {
      final int? begin = int.tryParse(m.group(1) ?? '');
      final int? dur = int.tryParse(m.group(2) ?? '');
      if (begin == null || dur == null) continue;
      timings.add((begin: begin, dur: dur));
    }
    if (timings.isEmpty) return const <({String kana, int begin, int dur})>[];

    // 2) 逐段扫描：遇到 `(b,d)` 就把「上一个 1 之后、括号之前」的文本作为
    //    该时间戳的假名。这样括号绝不会渗入文本。
    final List<({String kana, int begin, int dur})> out =
        <({String kana, int begin, int dur})>[];
    int segmentStart = 0; // 当前 token 的起点
    for (final Match m in _kanaTimingRegex.allMatches(raw)) {
      final String segment = raw.substring(segmentStart, m.start);
      // 段内以 `1` 分隔，最后一段才是这个时间戳对应的假名
      final List<String> parts = segment.split('1');
      final String kana = (parts.isEmpty ? '' : parts.last).trim();
      if (kana.isNotEmpty) {
        final int? begin = int.tryParse(m.group(1) ?? '');
        final int? dur = int.tryParse(m.group(2) ?? '');
        if (begin != null && dur != null) {
          out.add((kana: kana, begin: begin, dur: dur));
        }
      }
      segmentStart = m.end;
    }
    return out;
  }

  /// 把逐字假名按**时间包含关系**配对到字上，写入 [LyricWord.ruby]。
  ///
  /// 判据与实测一致：假名 token 的 `begin` 落在该字的
  /// `[startTime, startTime + duration)` 区间内。同一个字命中多个 token 时
  /// 按出现顺序拼接（`夢` ← `ゆ` + `め`），生成单个 [LyricRuby]。
  ///
  /// 刻意**不改字的时间与文本**：注音只是附加层，正文行为逐像素不变。
  static List<LyricLine> _attachKanaRuby(
    List<LyricLine> lines,
    String kanaRaw,
  ) {
    final List<({String kana, int begin, int dur})> tokens =
        _parseKanaTokens(kanaRaw);
    if (tokens.isEmpty) return lines;

    // 时间 → 假名的累加器：(行下标, 字下标) → StringBuffer
    final Map<int, Map<int, StringBuffer>> buffers =
        <int, Map<int, StringBuffer>>{};
    bool any = false;
    for (final token in tokens) {
      for (int li = 0; li < lines.length; li++) {
        final LyricLine line = lines[li];
        if (token.begin < line.startTime ||
            token.begin >= line.startTime + line.duration) {
          continue;
        }
        for (int wi = 0; wi < line.words.length; wi++) {
          final LyricWord w = line.words[wi];
          if (token.begin < w.startTime ||
              token.begin >= w.startTime + w.duration) {
            continue;
          }
          final Map<int, StringBuffer> row =
              buffers.putIfAbsent(li, () => <int, StringBuffer>{});
          (row[wi] ??= StringBuffer()).write(token.kana);
          any = true;
          break;
        }
      }
    }
    if (!any) return lines;

    final List<LyricLine> result = List<LyricLine>.of(lines);
    buffers.forEach((int li, Map<int, StringBuffer> row) {
      final LyricLine line = result[li];
      final List<LyricWord> words = List<LyricWord>.of(line.words);
      row.forEach((int wi, StringBuffer buf) {
        final String ruby = buf.toString().trim();
        if (ruby.isEmpty) return;
        final LyricWord w = words[wi];
        words[wi] = LyricWord(
          startTime: w.startTime,
          duration: w.duration,
          text: w.text,
          ruby: <LyricRuby>[LyricRuby(ruby)],
          pronunciation: w.pronunciation,
        );
      });
      result[li] = line.copyWith(words: words);
    });
    return result;
  }

  /// 判断是否为元数据行
  static bool _isMetadata(String line) {
    // 通用字母文本头（覆盖 [id:/[ar:/[manualoffset: 等全部字母头，防枚举遗漏）
    if (_metadataHeaderRegex.hasMatch(line)) return true;
    for (final prefix in _metadataPrefixes) {
      if (line.startsWith(prefix)) return true;
    }
    return false;
  }

  /// 解析字级时间戳
  ///
  /// 输入是行首时间戳后的剩余部分，形如：
  /// `<0,300,0>運<300,400,0>命<700,500,0>の<1200,600,0>華`
  ///
  /// 每个字的文本是当前 `<...>` 标签结束位置到下一个 `<...>` 标签开始位置
  /// 之间的所有内容。使用 `String.substring` 截取，会完整保留代理对
  /// （emoji 等）与组合字符，无需额外字符迭代处理。
  static List<LyricWord> _parseWords(String rest, int lineStart) {
    final List<LyricWord> words = [];
    if (rest.isEmpty) return words;

    final matches = _wordTagRegex.allMatches(rest).toList();
    if (matches.isEmpty) return words;

    for (int i = 0; i < matches.length; i++) {
      final m = matches[i];

      // 解析 offset / duration（损坏时跳过此字标签）
      final offset = int.tryParse(m.group(1) ?? '');
      final duration = int.tryParse(m.group(2) ?? '');
      if (offset == null || duration == null) continue;

      // 字的文本：当前标签结束 → 下一个标签开始（或字符串末尾）
      final int textEnd = (i + 1 < matches.length)
          ? matches[i + 1].start
          : rest.length;
      final String wordText = rest.substring(m.end, textEnd);

      // 空文本字跳过（避免无意义 word）
      if (wordText.isEmpty) continue;

      // 字的绝对 startTime = 行 startTime + 字 offset
      words.add(
        LyricWord(
          startTime: lineStart + offset,
          duration: duration,
          text: wordText,
        ),
      );
    }

    return words;
  }

  /// 将 KRC 明文转换为字级 LRC 格式文本。
  ///
  /// 输入已解密的 KRC 明文，输出标准 LRC 格式但包含逐字时间戳：
  /// ```
  /// [00:08.467]湘[00:08.803]女[00:09.035]...
  /// [00:12.500]命運の華が咲く
  /// ```
  ///
  /// 解析失败或无逐字数据时返回空字符串，调用方应降级为行级 LRC。
  static String toWordLevelLrc(String krcText) {
    final lines = parse(krcText);
    if (lines.isEmpty) return '';

    final buffer = StringBuffer();
    for (final line in lines) {
      if (line.words.isEmpty) {
        // 无逐字信息，输出行级 LRC
        buffer.writeln('${_formatTimestamp(line.startTime)}${line.text}');
      } else {
        // 逐字 LRC：每个字前加时间戳
        for (final word in line.words) {
          buffer.write('${_formatTimestamp(word.startTime)}${word.text}');
        }
        buffer.writeln();
      }
    }
    return buffer.toString().trimRight();
  }

  /// 毫秒 → LRC 时间戳 `[mm:ss.xxx]`
  static String _formatTimestamp(int ms) {
    final min = (ms ~/ 60000).toString().padLeft(2, '0');
    final sec = ((ms % 60000) ~/ 1000).toString().padLeft(2, '0');
    final millis = (ms % 1000).toString().padLeft(3, '0');
    return '[$min:$sec.$millis]';
  }
}
