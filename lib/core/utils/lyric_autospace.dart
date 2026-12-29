/// 中英文自动间距（P2-3）：AMLL 的 render-only CJK/Latin autospace。
///
/// 语义（移植自 LyricKt `LyricTextAutospace.kt`）：
/// - CJK ↔ 拉丁、CJK ↔ 数字、数字 ↔ 波浪号 之间插入一个**全角空格**
///   （`\u3000`，视觉上再压缩到 0.125em）；
/// - **不修改源文本**：返回结果带 `sourceOffset → displayOffset` 映射，
///   让上层能把源偏移翻译到显示偏移；
/// - 无 gap 时零开销：直接返回原串，不分配映射表。
///
/// 本仓用法（一次生产、多处消费 —— 本仓铁律）：
/// 只在**行文本生成**这一层插入（`LyricWrapPlanner` 的单元/行文本），
/// 测宽与绘制都从同一份行文本出发，天然同源，不会出现"测宽不带间距、
/// 绘制带间距"导致的行数不一致。
///
/// 本文件是纯 Dart，不依赖 Flutter，便于单测。
library;

/// CJK 与拉丁/数字之间插入的间隔字符（全角空格）。
const String kAutospaceGapChar = '\u3000';

/// 间隔的视觉压缩比（AMLL 用 `ScaleXSpan(.125f)` → 0.125em）。
///
/// Canvas 绘制无法直接对单个字符做 X 缩放，本仓改为**按比例缩短**该间距的
/// 占位宽度：测宽与绘制两侧都用同一个 `全角空格实测宽 × 该比例`，
/// 保持同源。
const double kAutospaceGapScaleX = 0.125;

/// 取文本**首个**参与分类的码点类别（跳过空白）。
AutospaceKind classifyUnitHead(String text) {
  for (final int rune in text.runes) {
    if (rune == 0x20 || rune == 0x09) continue;
    return classifyRune(rune);
  }
  return AutospaceKind.other;
}

/// 取文本**末个**参与分类的码点类别（跳过空白）。
AutospaceKind classifyUnitTail(String text) {
  final List<int> runes = text.runes.toList();
  for (int i = runes.length - 1; i >= 0; i--) {
    if (runes[i] == 0x20 || runes[i] == 0x09) continue;
    return classifyRune(runes[i]);
  }
  return AutospaceKind.other;
}

/// 字素簇类别（决定是否需要在两者之间插间距）。
enum AutospaceKind {
  /// 汉字 / 假名 / 韩文音节 / 长音符。
  cjk,

  /// 拉丁字母（排除全角字母）。
  latin,

  /// ASCII 数字。
  number,

  /// 波浪号（`~` / `〜` / `～`）。
  wave,

  /// 其它（标点、空白、emoji 等）——不参与间距。
  other,
}

/// 自动间距处理结果。
class AutospaceResult {
  const AutospaceResult._(this.text, this._sourceOffsets);

  /// 处理后的显示文本（未发生插入时与源文本 identical）。
  final String text;

  /// 源偏移 → 显示偏移映射；无插入时为 null。
  final List<int>? _sourceOffsets;

  /// 是否发生了插入（无插入时调用方可跳过映射换算）。
  bool get hasGaps => _sourceOffsets != null;

  /// 源偏移 → 显示偏移。
  int displayOffset(int sourceOffset) {
    final List<int>? map = _sourceOffsets;
    if (map == null) return sourceOffset;
    if (sourceOffset < 0) return sourceOffset;
    if (sourceOffset >= map.length) return sourceOffset;
    return map[sourceOffset];
  }

  /// 源区间终点 → 显示偏移（若该位置前有插入的间距，则回退 1）。
  int displayEndOffset(int sourceOffset) {
    final int at = displayOffset(sourceOffset);
    return at - (hasGapBefore(sourceOffset) ? 1 : 0);
  }

  /// 源偏移 [sourceOffset] 之前是否插入过间距。
  bool hasGapBefore(int sourceOffset) {
    final List<int>? map = _sourceOffsets;
    if (map == null || sourceOffset <= 0 || sourceOffset >= map.length) {
      return false;
    }
    return map[sourceOffset] > map[sourceOffset - 1] + 1;
  }
}

/// 对 [source] 应用自动间距规则，返回显示文本与偏移映射。
///
/// 无任何插入时直接返回源串（零分配）。
AutospaceResult applyAutospace(String source) {
  if (source.isEmpty) {
    return AutospaceResult._(source, null);
  }

  final List<int> runes = source.runes.toList();
  // 每个码点的源 UTF-16 起始偏移
  final List<int> runeSourceOffsets = <int>[];
  int utf16 = 0;
  for (final int rune in runes) {
    runeSourceOffsets.add(utf16);
    utf16 += String.fromCharCode(rune).length;
  }
  final List<AutospaceKind> kinds = <AutospaceKind>[];
  for (int i = 0; i < runes.length; i++) {
    kinds.add(classifyRune(runes[i]));
  }

  // 先判定哪些位置需要插入，无插入则零开销直接返回。
  final List<bool> gapBefore = List<bool>.filled(runes.length, false);
  bool anyGap = false;
  for (int i = 1; i < runes.length; i++) {
    if (needsAutospaceGap(kinds[i - 1], kinds[i])) {
      gapBefore[i] = true;
      anyGap = true;
    }
  }
  if (!anyGap) return AutospaceResult._(source, null);

  // 构建显示文本 + 源偏移映射。
  final List<int> map = List<int>.filled(source.length + 1, 0);
  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < runes.length; i++) {
    if (gapBefore[i]) buffer.write(kAutospaceGapChar);
    final int displayStart = buffer.length;
    // 该码点覆盖的每个 UTF-16 偏移都映射到对应显示位置
    final int srcStart = runeSourceOffsets[i];
    final int srcLen = String.fromCharCode(runes[i]).length;
    for (int k = 0; k < srcLen; k++) {
      map[srcStart + k] = displayStart + k;
    }
    buffer.writeCharCode(runes[i]);
  }
  map[source.length] = buffer.length;

  return AutospaceResult._(buffer.toString(), map);
}

/// 单个码点的类别判定。
///
/// 组合符号（变体选择符 / ZWJ / 键帽 / 区域指示符 / 肤色修饰符 / 标签字符）
/// 一律归 `other`，保护 emoji 序列不被插入间距打断。
AutospaceKind classifyRune(int rune) {
  // 组合符号 / 变体选择符 / ZWJ / 键帽 / 区域指示符 / 肤色修饰符 / 标签字符：
  // 视为 other，保护 emoji 序列不被插入间距打断。
  if (rune == 0x200D ||
      rune == 0x20E3 ||
      rune == 0xFE0E ||
      rune == 0xFE0F ||
      (rune >= 0x1F1E6 && rune <= 0x1F1FF) ||
      (rune >= 0x1F3FB && rune <= 0x1F3FF) ||
      (rune >= 0xE0020 && rune <= 0xE007F) ||
      (rune >= 0x0300 && rune <= 0x036F)) {
    return AutospaceKind.other;
  }
  // CJK：汉字 / 平假名 / 片假名 / 韩文音节 / 长音符
  if (_isCjkRune(rune)) return AutospaceKind.cjk;
  // 拉丁（排除全角字母）
  if (_isLatinLetter(rune)) return AutospaceKind.latin;
  // ASCII 数字
  if (rune >= 0x30 && rune <= 0x39) return AutospaceKind.number;
  // 波浪号
  if (rune == 0x7E || rune == 0x301C || rune == 0xFF5E) {
    return AutospaceKind.wave;
  }
  return AutospaceKind.other;
}

bool _isCjkRune(int rune) =>
    (rune >= 0x3040 && rune <= 0x30FF) || // 平假名 + 片假名
    (rune >= 0x3400 && rune <= 0x4DBF) || // 汉字扩展 A
    (rune >= 0x4E00 && rune <= 0x9FFF) || // 汉字基本区
    (rune >= 0xAC00 && rune <= 0xD7AF) || // 韩文音节
    (rune >= 0xF900 && rune <= 0xFAFF) || // 兼容汉字
    rune == 0x30FC || // 长音符 ー
    rune == 0xFF70; // 半角长音符 ｰ

bool _isLatinLetter(int rune) {
  // ASCII 字母 + 拉丁扩展区（含重音字母）
  if ((rune >= 0x41 && rune <= 0x5A) || (rune >= 0x61 && rune <= 0x7A)) {
    return true;
  }
  if (rune >= 0xC0 && rune <= 0x24F) return true;
  // 排除全角拉丁字母（FF21~FF3A / FF41~FF5A）
  return false;
}

/// 两个相邻类别之间是否需要插入间距。
bool needsAutospaceGap(AutospaceKind previous, AutospaceKind next) {
  final bool prevIsCjk = previous == AutospaceKind.cjk;
  final bool nextIsCjk = next == AutospaceKind.cjk;
  final bool prevIsLatinOrNumber = previous == AutospaceKind.latin ||
      previous == AutospaceKind.number;
  final bool nextIsLatinOrNumber = next == AutospaceKind.latin ||
      next == AutospaceKind.number;
  if (prevIsCjk && nextIsLatinOrNumber) return true;
  if (nextIsCjk && prevIsLatinOrNumber) return true;
  if (previous == AutospaceKind.number && next == AutospaceKind.wave) {
    return true;
  }
  if (previous == AutospaceKind.wave && next == AutospaceKind.number) {
    return true;
  }
  return false;
}
