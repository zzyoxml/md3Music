/// TTML 歌词解析器。
///
/// 解析 Apple Music 风格 TTML（Timed Text Markup Language）XML 歌词，
/// 输出统一的 [LyricLine] 列表。逻辑参考 Lyrico-master 的 TtmlParser 移植。
///
/// 支持的 TTML 特性：
/// - `<p begin end>` 行级时间戳；
/// - 嵌套 `<span begin end>` 逐字时间戳 → [LyricWord]；
/// - `ttm:role="x-translation"` / `"x-romanization"` 内联翻译/罗马音；
/// - `<iTunesMetadata><translations><text for=...>` 头部翻译（按 itunes:key 关联）；
/// - `s:ruby` 注音（P2-1，见 [LyricRuby]）：`container` / `baseContainer` /
///   `base` / `text` / `textContainer` / `delimiter` 六种角色；
/// - `ttm:role="x-bg"` 背景歌词（渲染层无背景轨，忽略）。
///
/// 所有解析失败（非法 XML / 非 XML 文本）一律返回空列表，不抛异常。
library;

import 'package:md3music/core/utils/lyric_pronunciation.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:xml/xml.dart';

/// 私有中间结构：解析后的行（含翻译/罗马音，供合并阶段使用）。
class _TtmlLine {
  final int? startTime;
  final int? endTime;
  final String text;
  final List<LyricWord> words;
  final String? linkKey;
  final String? agentId;
  final String translation;
  final String roma;

  const _TtmlLine({
    this.startTime,
    this.endTime,
    this.text = '',
    this.words = const [],
    this.linkKey,
    this.agentId,
    this.translation = '',
    this.roma = '',
  });
}

/// 私有结构：单个 <p> 的解析结果。
class _ParsedP {
  final String originalText;
  final String translationText;
  final String romanizationText;
  final List<LyricWord> words;

  const _ParsedP({
    this.originalText = '',
    this.translationText = '',
    this.romanizationText = '',
    this.words = const [],
  });
}

/// P2-2：带时间的音译片段（`x-romanization` 内部 `<span begin end>`）。
class _ReadingSpan {
  const _ReadingSpan({
    required this.text,
    required this.begin,
    required this.end,
  });

  final String text;
  final int begin;
  final int end;

  @override
  String toString() => '_ReadingSpan(\'$text\', $begin..$end)';
}

/// TTML 歌词解析器。
class TtmlParser {
  TtmlParser._();

  static const String _nsTtm = 'http://www.w3.org/ns/ttml#metadata';
  static const String _nsItunesInternal = 'http://music.apple.com/lyric-ttml-internal';
  static const String _nsItunesLegacy = 'http://music.apple.com/itunes/ttml';

  /// TTML 样式命名空间（`s:ruby` 等属性所在命名空间）。
  static const String _nsStyling = 'http://www.w3.org/ns/ttml#styling';

  /// 解析 TTML 文本为 [LyricLine] 列表，失败返回空列表。
  static List<LyricLine> parse(String raw) {
    if (raw.trim().isEmpty) return [];
    try {
      final doc = XmlDocument.parse(raw);
      final root = doc.rootElement;

      // 阶段 1：收集 metadata 翻译（itunes:key → 文本）
      final metadataTranslations = <String, String>{};
      for (final tr in root.descendants
          .whereType<XmlElement>()
          .where((e) => e.localName == 'translation')) {
        for (final textEl in tr.childElements.where((e) => e.localName == 'text')) {
          final key = textEl.getAttribute('for');
          if (key != null && key.isNotEmpty) {
            metadataTranslations[key] =
                _normalizeText(textEl.innerText, trimEdges: true);
          }
        }
      }

      // 阶段 2：解析所有 <p>
      final mainLines = <_TtmlLine>[];
      final translationLines = <_TtmlLine>[];
      final romaLines = <_TtmlLine>[];
      for (final p in root.descendants
          .whereType<XmlElement>()
          .where((e) => e.localName == 'p')) {
        final beginStr = p.getAttribute('begin');
        final endStr = p.getAttribute('end');
        final begin = beginStr != null ? _parseTtmlTimeMs(beginStr) : null;
        final end = endStr != null ? _parseTtmlTimeMs(endStr) : null;
        if (begin == null && end == null) continue;

        final role = _attr(p, 'role', _nsTtm);
        final linkKey = _attr(p, 'key', _nsItunesInternal) ??
            _attr(p, 'key', _nsItunesLegacy) ??
            p.getAttribute('key');
        // 演唱者标识（对唱用）：仅主行携带，翻译/罗马音行不带
        final agentId = _attr(p, 'agent', _nsTtm);

        final parsed = _parseP(p, begin ?? 0, end ?? (begin ?? 0));
        final tml = _TtmlLine(
          startTime: begin,
          endTime: end,
          text: parsed.originalText,
          words: parsed.words,
          linkKey: linkKey,
          agentId: agentId,
          translation: parsed.translationText,
          roma: parsed.romanizationText,
        );
        switch (role) {
          case 'x-translation':
            translationLines.add(tml);
            break;
          case 'x-romanization':
            romaLines.add(tml);
            break;
          default:
            mainLines.add(tml);
        }
      }

      // 阶段 3：合并翻译/罗马音到主行，输出统一 LyricLine
      final result = <LyricLine>[];
      for (final ml in mainLines) {
        var translation = ml.translation;
        if (translation.isEmpty && ml.linkKey != null) {
          translation = metadataTranslations[ml.linkKey] ?? '';
        }
        if (translation.isEmpty) {
          translation = _findByStart(translationLines, ml.startTime) ?? '';
        }

        var roma = ml.roma;
        if (roma.isEmpty) {
          roma = _findByStart(romaLines, ml.startTime) ?? '';
        }
        // P2-2：逐字音译配对成功时整行音译置空，避免同一读音显示两遍；
        // 音译与正文实质相同（罗马字歌）时也丢弃。
        final bool wordLevel = ml.words.any((LyricWord w) => w.hasPronunciation);
        roma = LyricPronunciation.availableReading(
          original: ml.text,
          lineReading: roma,
          wordLevel: wordLevel,
        );

        result.add(LyricLine(
          startTime: ml.startTime ?? 0,
          duration: _lineDurationMs(ml),
          text: ml.text,
          words: ml.words,
          translation: translation.isEmpty ? null : translation,
          roma: roma.isEmpty ? null : roma,
          agentId: ml.agentId,
        ));
      }

      result.sort((a, b) => a.startTime.compareTo(b.startTime));
      return result;
    } catch (_) {
      // 非法 XML / 非 XML 文本兜底
      return [];
    }
  }

  /// 行 duration：优先 <p end - begin>，否则最后字 end - 行 start。
  static int _lineDurationMs(_TtmlLine line) {
    final start = line.startTime ?? 0;
    if (line.endTime != null) {
      final d = line.endTime! - start;
      return d > 0 ? d : 0;
    }
    if (line.words.isNotEmpty) {
      final last = line.words.last;
      final d = (last.startTime + last.duration) - start;
      return d > 0 ? d : 0;
    }
    return 0;
  }

  /// 按 startTime 精确匹配副行（翻译/罗马音）。
  static String? _findByStart(List<_TtmlLine> lines, int? startTime) {
    if (startTime == null) return null;
    for (final l in lines) {
      if (l.startTime == startTime && l.text.isNotEmpty) return l.text;
    }
    return null;
  }

  /// 解析单个 <p>：收集主文本、逐字 words、内联翻译/罗马音。
  static _ParsedP _parseP(XmlElement p, int fallbackStart, int fallbackEnd) {
    final words = <LyricWord>[];
    final original = StringBuffer();
    final translation = StringBuffer();
    final romanization = StringBuffer();
    // P2-2：逐字音译片段（带时间的 span）。空 = 该行没有逐字音译。
    final List<_ReadingSpan> readingSpans = <_ReadingSpan>[];

    void appendOriginalText(String text) {
      // 仅由换行/缩进组成的格式化空白：忽略（不进入歌词文本）
      if (text.trim().isEmpty) return;
      final normalized = _normalizeText(text);
      if (normalized.isEmpty) return;
      if (words.isNotEmpty) {
        // 出现字级时间戳后的游离文本：合并到最后一个字（参考 Lyrico）
        final last = words.removeLast();
        words.add(LyricWord(
          startTime: last.startTime,
          duration: last.duration,
          text: last.text + normalized,
        ));
      } else {
        original.write(normalized);
      }
    }

    void visit(XmlNode node) {
      if (node is XmlText || node is XmlCDATA) {
        final value = node.value;
        if (value != null) appendOriginalText(value);
      } else if (node is XmlElement) {
        // P2-1：注音节点（text / textContainer / delimiter）不是正文。
        // 必须在此跳过，否则分隔符 "()" 与假名会污染正文文本。
        if (_isRubyAnnotation(node)) return;
        final role = _attr(node, 'role', _nsTtm);
        final text = _collectVisibleText(node);
        switch (role) {
          case 'x-translation':
            translation.write(_normalizeText(text, trimEdges: true));
            return;
          case 'x-romanization':
            // P2-2：收集内部带 begin/end 的 span 作为逐字音译片段；
            // 整行文本仍照旧写入 romanization（无片段时退化为整行音译）。
            _collectReadingSpans(node, readingSpans);
            romanization.write(_normalizeText(text, trimEdges: true));
            return;
          case 'x-bg':
            return; // 背景歌词：渲染层无背景轨，忽略
          default:
            final beginStr = node.getAttribute('begin');
            final endStr = node.getAttribute('end');
            final begin = beginStr != null ? _parseTtmlTimeMs(beginStr) : null;
            final end = endStr != null ? _parseTtmlTimeMs(endStr) : null;
            // P2-1：Ruby 注音。正文进 word.text，注音进 word.ruby。
            final XmlElement? rubyContainer = _rubyContainerOf(node);
            final List<LyricRuby> ruby = rubyContainer == null
                ? const <LyricRuby>[]
                : _collectRuby(rubyContainer);
            if (ruby.isNotEmpty) {
              final normalized = _normalizeText(text, trimEdges: false);
              final bool isFormattingWhitespace = normalized.isEmpty &&
                  (text.contains('\n') || text.contains('\r'));
              if (normalized.isNotEmpty && !isFormattingWhitespace) {
                final (int, int) span = _rubyWordTime(
                  node: node,
                  container: rubyContainer!,
                  ruby: ruby,
                  begin: begin,
                  end: end,
                  fallbackStart: fallbackStart,
                  fallbackEnd: fallbackEnd,
                );
                words.add(LyricWord(
                  startTime: span.$1,
                  duration: span.$2 > span.$1 ? (span.$2 - span.$1) : 0,
                  text: normalized,
                  ruby: ruby,
                ));
                return;
              }
            }
            if (begin != null) {
              final normalized = _normalizeText(text, trimEdges: false);
              final isFormattingWhitespace = normalized.isEmpty &&
                  (text.contains('\n') || text.contains('\r'));
              if (normalized.isNotEmpty && !isFormattingWhitespace) {
                final endMs = end ?? fallbackEnd;
                words.add(LyricWord(
                  startTime: begin,
                  duration: endMs > begin ? (endMs - begin) : 0,
                  text: normalized,
                ));
              }
            } else {
              node.children.forEach(visit);
            }
        }
      }
    }

    p.children.forEach(visit);

    final finalOriginal = words.isNotEmpty
        ? words.map((w) => w.text).join()
        : _normalizeText(original.toString(), trimEdges: true);

    // P2-2：把带时间的音译片段配对到字上（只做可靠的时间对齐，不做猜字切分）
    final List<LyricWord> resolvedWords = words.isEmpty
        ? (finalOriginal.isEmpty
            ? const []
            : [
                LyricWord(
                  startTime: fallbackStart,
                  duration: fallbackEnd > fallbackStart
                      ? (fallbackEnd - fallbackStart)
                      : 0,
                  text: finalOriginal,
                ),
              ])
        : _attachReadings(words, readingSpans);

    return _ParsedP(
      originalText: finalOriginal,
      translationText: _normalizeText(translation.toString(), trimEdges: true),
      romanizationText: _normalizeText(romanization.toString(), trimEdges: true),
      words: resolvedWords,
    );
  }

  // ============== P2-2 逐字音译 ==============

  /// 收集 `x-romanization` 内部带 `begin`/`end` 的 span 作为逐字音译片段。
  ///
  /// 只有**同时**具备 begin 与 end 的 span 才算片段：缺时间的片段无法逐字
  /// 对齐，宁可整体退回「整行音译」副行，也不做按字数猜测的切分
  /// （日语罗马字音节数与汉字数普遍不等，猜必错）。
  static void _collectReadingSpans(
    XmlElement node,
    List<_ReadingSpan> out,
  ) {
    for (final XmlElement child in node.childElements) {
      final int? begin = _optionalTime(child.getAttribute('begin'));
      final int? end = _optionalTime(child.getAttribute('end'));
      if (begin == null || end == null || end <= begin) {
        // 该 span 自身无时间：继续深入（可能时间在更深一层）
        _collectReadingSpans(child, out);
        continue;
      }
      final String text = _normalizeText(
        _collectVisibleText(child),
        trimEdges: true,
      );
      if (text.isEmpty) continue;
      out.add(_ReadingSpan(text: text, begin: begin, end: end));
    }
  }

  /// 把音译片段按**时间包含关系**配对到字上。
  ///
  /// 判据：片段区间 `[begin, end)` 落在该字区间内（允许首尾相接的边界）。
  /// 同一字命中多个片段时按书写顺序拼接（`別々` → `べつ` + `べつ` 这类）。
  ///
  /// **不修改任何字的时间**：配对只填 [LyricWord.pronunciation]，
  /// 未命中的字保持空串。整行若一个都没配上，返回原 words（调用方据此
  /// 判定「没有逐字音译」，退回整行音译）。
  static List<LyricWord> _attachReadings(
    List<LyricWord> words,
    List<_ReadingSpan> spans,
  ) {
    if (words.isEmpty || spans.isEmpty) return words;
    final List<LyricWord> result = List<LyricWord>.of(words);
    bool anyAttached = false;
    final Map<int, StringBuffer> buffers = <int, StringBuffer>{};
    for (final _ReadingSpan span in spans) {
      final int index = _wordIndexForSpan(words, span);
      if (index < 0) continue;
      (buffers[index] ??= StringBuffer()).write(span.text);
      anyAttached = true;
    }
    if (!anyAttached) return words;
    buffers.forEach((int index, StringBuffer buf) {
      final String reading = buf.toString().trim();
      if (reading.isEmpty) return;
      final LyricWord w = result[index];
      result[index] = LyricWord(
        startTime: w.startTime,
        duration: w.duration,
        text: w.text,
        ruby: w.ruby,
        pronunciation: reading,
      );
    });
    return result;
  }

  /// 找到包含该片段的字下标；找不到返回 -1。
  ///
  /// 优先「片段起点落在字区间内」，其次允许片段与字区间有重叠但起点更早
  /// （TTML 里音译片段的 begin 偶尔比正文 span 早几毫秒）。
  static int _wordIndexForSpan(List<LyricWord> words, _ReadingSpan span) {
    for (int i = 0; i < words.length; i++) {
      final LyricWord w = words[i];
      final int wEnd = w.startTime + w.duration;
      if (span.begin >= w.startTime && span.begin < wEnd) return i;
    }
    for (int i = 0; i < words.length; i++) {
      final LyricWord w = words[i];
      if (span.begin < w.startTime && span.end > w.startTime) return i;
    }
    return -1;
  }

  /// 递归收集元素内所有可见文本（含 CDATA）。
  ///
  /// P2-1 起：只由换行/缩进组成的**格式化空白**一律跳过。ruby 容器在 TTML 里
  /// 常被写成多行缩进结构，若把节点之间的换行空白当正文，正文会带上尾随空格
  ///（`別々` 变成 `別々 `）。单个空格仍保留——逐字歌词里 `" "` 是真实的分隔字
  ///（有独立 begin/end），不能误删。
  static String _collectVisibleText(XmlElement e) {
    final buf = StringBuffer();
    void visit(XmlNode node) {
      if (node is XmlText || node is XmlCDATA) {
        final value = node.value;
        if (value == null) return;
        if (value.trim().isEmpty &&
            (value.contains('\n') || value.contains('\r'))) {
          return; // 格式化空白：不进正文
        }
        buf.write(_normalizeText(value));
      } else if (node is XmlElement) {
        // P2-1：注音节点不属于正文，收集可见文本时同样要跳过。
        if (_isRubyAnnotation(node)) return;
        node.children.forEach(visit);
      }
    }

    e.children.forEach(visit);
    return buf.toString();
  }

  // ============== P2-1 Ruby 注音 ==============

  /// 该元素的 `s:ruby` 角色值；无此属性返回 null。
  static String? _rubyRole(XmlElement e) => _attr(e, 'ruby', _nsStyling);

  /// 是否为**注音内容**节点（只承载读音，不是正文）。
  ///
  /// `text` / `textContainer` / `delimiter` 三种角色一律不进正文：
  /// 前两者是假名，后者是排版用的括号分隔符（`()`），若混进正文会污染歌词。
  static bool _isRubyAnnotation(XmlElement e) {
    final String? role = _rubyRole(e);
    return role == 'text' || role == 'textContainer' || role == 'delimiter';
  }

  /// 找出该 word span 对应的 Ruby 容器；不是注音 word 返回 null。
  ///
  /// 两种书写形式都要支持：
  /// 1. 自身就是 `ruby="container"`；
  /// 2. 自身是普通 span，唯一子元素是 `container`（TTML 常见的多包一层）。
  static XmlElement? _rubyContainerOf(XmlElement e) {
    if (_rubyRole(e) == 'container') return e;
    final List<XmlElement> elements = e.childElements.toList();
    // 空白文本节点不算「有意义子节点」：TTML 里 span 内部常有缩进换行。
    final List<XmlNode> meaningful = e.children
        .where((XmlNode c) =>
            c is XmlElement ||
            (c is XmlText && c.value.trim().isNotEmpty))
        .toList();
    if (meaningful.length != 1 || elements.length != 1) return null;
    final XmlElement only = elements.first;
    if (_rubyRole(only) != 'container') return null;
    return only;
  }

  /// 递归收集容器内的注音片段（只认 [LyricRuby] 的文本与可选时间）。
  ///
  /// `text` 直接产出片段；`textContainer` 递归其子元素。`delimiter` 与
  /// `base` / `baseContainer` 都不产生片段。
  static List<LyricRuby> _collectRuby(XmlElement container) {
    final List<LyricRuby> out = <LyricRuby>[];
    void collect(XmlElement e) {
      switch (_rubyRole(e)) {
        case 'text':
          final String text = _normalizeText(
            _collectRubyText(e),
            trimEdges: true,
          );
          if (text.isEmpty) return;
          out.add(LyricRuby(
            text,
            startTime: _optionalTime(e.getAttribute('begin')),
            endTime: _optionalTime(e.getAttribute('end')),
          ));
          return;
        case 'textContainer':
          for (final XmlElement child in e.childElements) {
            collect(child);
          }
          return;
        default:
          return;
      }
    }

    for (final XmlElement child in container.childElements) {
      collect(child);
    }
    return out;
  }

  /// 注音文本收集：与 [_collectVisibleText] 同款但有两点不同——
  /// ① 不跳过 `text` 子节点（它们本身就是内容）；② 跳过 `delimiter`。
  static String _collectRubyText(XmlElement e) {
    final buf = StringBuffer();
    void visit(XmlNode node) {
      if (node is XmlText || node is XmlCDATA) {
        final value = node.value;
        if (value != null) buf.write(_normalizeText(value));
      } else if (node is XmlElement) {
        if (_rubyRole(node) == 'delimiter') return;
        node.children.forEach(visit);
      }
    }

    e.children.forEach(visit);
    return buf.toString();
  }

  /// 解析可选时间属性（缺失 / 非法 → null）。
  static int? _optionalTime(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    return _parseTtmlTimeMs(value);
  }

  /// 求带注音 word 的时间区间 `(begin, end)`。
  ///
  /// 优先级（对齐 LyricKt `NativeTtmlParser.rubyToken`）：
  /// 1. word 自身显式 `begin`/`end`；
  /// 2. 容器显式 `begin`/`end`；
  /// 3. 各注音 fragment 的 `begin`/`end` 包络（全部片段都有时间才成立）；
  /// 4. 都没有 → `(0, 0)`（无独立时间，与「跟随所属字」区分：这里拿不到字时间）。
  ///
  /// 例外：word 只有 `begin` 无 `end` 时属 1 的弱形式，回退到注音包络收尾，
  /// 仍拿不到则用行尾兜底，避免把有起点的字降级成「无时间」。
  static (int, int) _rubyWordTime({
    required XmlElement node,
    required XmlElement container,
    required List<LyricRuby> ruby,
    required int? begin,
    required int? end,
    required int fallbackStart,
    required int fallbackEnd,
  }) {
    final int? containerBegin = _optionalTime(container.getAttribute('begin'));
    final int? containerEnd = _optionalTime(container.getAttribute('end'));

    // 1. word 自身显式区间
    if (begin != null && end != null && end > begin) return (begin, end);
    // 2. 容器显式区间
    if (containerBegin != null &&
        containerEnd != null &&
        containerEnd > containerBegin) {
      return (containerBegin, containerEnd);
    }
    // 3. 各 fragment 的包络
    int fragBegin = 0x7FFFFFFF;
    int fragEnd = -0x80000000;
    for (final LyricRuby r in ruby) {
      if (!r.hasTiming) continue;
      if (r.startTime! < fragBegin) fragBegin = r.startTime!;
      if (r.endTime! > fragEnd) fragEnd = r.endTime!;
    }
    final bool hasEnvelope = fragEnd > fragBegin;
    // 弱形式：有起点无终点
    if (begin != null) {
      final int resolvedEnd = end ?? (hasEnvelope ? fragEnd : fallbackEnd);
      final int resolvedBegin = hasEnvelope && fragBegin < begin ? fragBegin : begin;
      return (resolvedBegin, resolvedEnd > resolvedBegin ? resolvedEnd : resolvedBegin);
    }
    // 4. 注音包络可用则用它，否则 (0,0)
    if (hasEnvelope) return (fragBegin, fragEnd);
    return (0, 0);
  }

  /// 属性读取（含命名空间 fallback，参考 Lyrico Element.attr）。
  static String? _attr(XmlElement e, String localName, String? namespace) {
    if (namespace != null) {
      final v = e.getAttribute(localName, namespace: namespace);
      if (v != null && v.isNotEmpty) return v;
    }
    final v = e.getAttribute(localName);
    if (v != null && v.isNotEmpty) return v;
    for (final a in e.attributes) {
      if (a.name.local == localName && a.value.isNotEmpty) return a.value;
    }
    return null;
  }

  /// TTML 文本规范化：换行/多空白折叠为单空格（参考 Lyrico normalizeTtmlText）。
  static String _normalizeText(String text, {bool trimEdges = false}) {
    if (!text.contains('\n') && !text.contains('\r')) {
      return trimEdges ? text.trim() : text;
    }
    final collapsed = text.replaceAll(RegExp(r'\s+'), ' ');
    return trimEdges ? collapsed.trim() : collapsed;
  }

  /// TTML 时间解析（毫秒）。支持：
  /// - `1000ms` / `1s` / `1.000`（裸数字按秒）
  /// - `00:01.000` / `00:00:01.000`
  static int _parseTtmlTimeMs(String value) {
    final text = value.trim();

    Match? m = RegExp(r'^(\d+(?:\.\d+)?)ms$').firstMatch(text);
    if (m != null) return (double.parse(m.group(1)!) * 1).round();

    m = RegExp(r'^(\d+(?:\.\d+)?)s$').firstMatch(text);
    if (m != null) return (double.parse(m.group(1)!) * 1000).round();

    m = RegExp(r'^(\d+(?:\.\d+)?)$').firstMatch(text);
    if (m != null) return (double.parse(m.group(1)!) * 1000).round();

    m = RegExp(r'^(\d+):(\d{2}):(\d{2})(?:\.(\d+))?$').firstMatch(text);
    if (m != null) {
      final frac = m.group(4) ?? '';
      final msPart =
          frac.isEmpty ? 0 : int.parse(frac.padRight(3, '0').substring(0, 3));
      return (int.parse(m.group(1)!) * 3600 +
              int.parse(m.group(2)!) * 60 +
              int.parse(m.group(3)!)) *
              1000 +
          msPart;
    }

    m = RegExp(r'^(\d+):(\d{2})(?:\.(\d+))?$').firstMatch(text);
    if (m != null) {
      final frac = m.group(3) ?? '';
      final msPart =
          frac.isEmpty ? 0 : int.parse(frac.padRight(3, '0').substring(0, 3));
      return (int.parse(m.group(1)!) * 60 + int.parse(m.group(2)!)) * 1000 +
          msPart;
    }

    return 0;
  }
}
