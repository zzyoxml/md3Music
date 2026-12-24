/// 歌词卡片的中日英混排折行（参考 lyric-card-generator 的 text.js）。
///
/// 纯逻辑模块：宽度测量由调用方传入，便于用真实字体测量或用固定宽度单测。
/// 支持禁则避头尾、按词组断行、超长词按字符拆行与防孤字。
library;

// 不能出现在行首：句读点、闭括号、长音符、省略号、小写假名等。
const String _kNoStartChars =
    '、。，．,.!?！？：；:;・ー…‥」』）)】》〉”’]}〕］｝〗〙〛〜～'
    'ぁぃぅぇぉっゃゅょゎゕゖァィゥェォッャュョヮヵヶ';

// 不能出现在行尾：开括号、开引号。
const String _kNoEndChars = '「『（(【《〈“‘[{〔［｛〖〘〚';

final Set<String> _noStart = _kNoStartChars.runes
    .map(String.fromCharCode)
    .toSet();
final Set<String> _noEnd = _kNoEndChars.runes
    .map(String.fromCharCode)
    .toSet();

const double _eps = 1e-9;
const double _phraseBreakMin = 0.4;

/// 把文本折成不超过 [maxWidth] 的多行；[measure] 返回字符串宽度。
///
/// `\n` 是硬换行；空段落不产生行；每行首尾空白已去掉。
List<String> wrapLyrics(
  String text,
  double maxWidth,
  double Function(String text) measure,
) {
  if (maxWidth <= 0 || text.isEmpty) return const [];
  final result = <String>[];
  for (final paragraph in text.split(RegExp(r'\r\n|\r|\n'))) {
    if (paragraph.isEmpty) continue;
    final tokens = _tokenize(paragraph);
    final lines = _layout(tokens, maxWidth, measure);
    result.addAll(_fixOrphan(tokens, lines, maxWidth, measure));
  }
  return result;
}

class _Token {
  _Token(this.text, {required this.space});

  String text;
  final bool space;
}

bool _isSpace(String ch) => ch.trim().isEmpty;

bool _isExtend(int cp) =>
    (cp >= 0x0300 && cp <= 0x036F) ||
    (cp >= 0x1AB0 && cp <= 0x1AFF) ||
    (cp >= 0x1DC0 && cp <= 0x1DFF) ||
    (cp >= 0x20D0 && cp <= 0x20FF) ||
    (cp >= 0xFE00 && cp <= 0xFE0F) ||
    (cp >= 0xFE20 && cp <= 0xFE2F) ||
    (cp >= 0x1F3FB && cp <= 0x1F3FF) ||
    cp == 0x200D;

bool _isWord(int cp) =>
    (cp >= 0x30 && cp <= 0x39) ||
    (cp >= 0x41 && cp <= 0x5A) ||
    (cp >= 0x61 && cp <= 0x7A) ||
    (cp >= 0xC0 && cp <= 0x024F) ||
    (cp >= 0x1E00 && cp <= 0x1EFF) ||
    cp == 0x27 ||
    cp == 0x2019 ||
    cp == 0x2D;

List<_Token> _tokenize(String text) {
  final tokens = <_Token>[];
  var joinNext = false;
  for (final cp in text.runes) {
    final ch = String.fromCharCode(cp);
    final last = tokens.isEmpty ? null : tokens.last;
    if (tokens.isNotEmpty && !last!.space && (joinNext || _isExtend(cp))) {
      last.text += ch;
    } else if (_isSpace(ch)) {
      tokens.add(_Token(ch, space: true));
    } else if (_isWord(cp)) {
      if (last != null && !last.space && _isWord(last.text.runes.last)) {
        last.text += ch;
      } else {
        tokens.add(_Token(ch, space: false));
      }
    } else {
      tokens.add(_Token(ch, space: false));
    }
    joinNext = cp == 0x200D;
  }
  return tokens;
}

List<String> _layout(
  List<_Token> initialTokens,
  double maxWidth,
  double Function(String) measure,
) {
  final lines = <String>[];
  var line = <_Token>[];
  var str = '';
  bool fits(String s) => measure(s) <= maxWidth + _eps;

  void setLine(List<_Token> toks) {
    var from = 0;
    while (from < toks.length && toks[from].space) {
      from++;
    }
    line = toks.sublist(from);
    str = line.map((t) => t.text).join();
  }

  void emit(List<_Token> toks) {
    final s = toks.map((t) => t.text).join().trim();
    if (s.isNotEmpty) lines.add(s);
  }

  void push(_Token tok) {
    line.add(tok);
    str += tok.text;
  }

  void splitLong(_Token tok) {
    for (final cp in tok.text.runes) {
      final ch = String.fromCharCode(cp);
      if (line.isNotEmpty && !fits(str + ch)) {
        emit(line);
        setLine(const []);
      }
      push(_Token(ch, space: false));
    }
  }

  void breakLine(_Token tok) {
    var trailingSpace = false;
    while (line.isNotEmpty && line.last.space) {
      line.removeLast();
      trailingSpace = true;
    }
    str = line.map((t) => t.text).join();

    if (trailingSpace) {
      emit(line);
      setLine(const []);
      return;
    }

    // 行内有空格且最后一个空格在行宽 40% 之后：按词组断开，空格丢掉。
    var sp = line.length - 1;
    while (sp > 0 && !line[sp].space) {
      sp--;
    }
    if (sp > 0 &&
        measure(line.sublist(0, sp).map((t) => t.text).join()) >
            _phraseBreakMin * measure(str)) {
      emit(line.sublist(0, sp));
      setLine(line.sublist(sp + 1));
      return;
    }

    // 禁则：下一行行首不能是 NO_START，本行行尾不能是 NO_END。
    if (line.length == 1) {
      line = [
        for (final cp in line[0].text.runes)
          _Token(String.fromCharCode(cp), space: false),
      ];
    }
    var i = line.length;
    for (var moved = true; moved;) {
      moved = false;
      final nextFirst = i < line.length ? line[i].text : tok.text;
      if (i > 1 && _noStart.contains(nextFirst)) {
        i--;
        moved = true;
      }
      if (i > 1 && _noEnd.contains(line[i - 1].text)) {
        i--;
        moved = true;
      }
    }
    emit(line.sublist(0, i));
    setLine(line.sublist(i));
  }

  void place(_Token tok) {
    while (true) {
      if (tok.space) {
        if (line.isEmpty) return;
        if (fits(str + tok.text)) {
          push(tok);
        } else {
          emit(line);
          setLine(const []);
        }
        return;
      }
      if (fits(str + tok.text)) {
        push(tok);
        return;
      }
      if (line.isEmpty) {
        splitLong(tok);
        return;
      }
      breakLine(tok);
    }
  }

  for (final tok in initialTokens) {
    place(tok);
  }
  emit(line);
  return lines;
}

List<String> _fixOrphan(
  List<_Token> tokens,
  List<String> lines,
  double maxWidth,
  double Function(String) measure,
) {
  final count = lines.length;
  if (count < 2 || lines.last.runes.length > 2) return lines;
  var lo = maxWidth * 0.5;
  var hi = maxWidth;
  var best = lines;
  for (var i = 0; i < 14; i++) {
    final mid = (lo + hi) / 2;
    final trial = _layout(tokens, mid, measure);
    if (trial.length == count) {
      hi = mid;
      best = trial;
    } else {
      lo = mid;
    }
  }
  return best;
}