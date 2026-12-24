/// P2-1：Ruby 注音（日语振假名）的**度量与绘制唯一来源**。
///
/// 为什么集中一处：注音是悬在正文上方的一条窄带，它同时影响
/// ① 行高预留（多一条带，正文整体下移）② 绘制落点（每条注音对准自己的字）
/// ③ 模糊层 / 静态图的烘焙。本仓铁律是「一次生产、多处消费」——若行高用一套
/// 字号、绘制用另一套，就会出现行盒与字形错位（历史上换行重叠的根因）。
///
/// 口径对齐 LyricKt `LyricInkView.kt`：
/// - 注音字号 = 正文 × 0.5（`rubyPaint = lyricPaint(size * .5f, …)`）；
/// - 注音带高度 = 注音字号 × [LyricRubyLayout.rubyLineHeight]；
/// - 正文行顶 = 该行行顶 + 该行的注音带高度（`mainTop = y + rubyHeight`，
///   LyricKt 逐视觉行取 `row.maxOf { it.ruby?.height ?: 0 }`，本文件同语义）。
///
/// 无注音时所有函数退化为「零高度、零绘制」，下游逐像素保持改造前行为。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import '../renderers/lyric_sweep_fill.dart';
import 'lyric_layout.dart';
import 'lyric_preferences.dart';

/// 注音度量常量与纯函数。
class LyricRubyLayout {
  LyricRubyLayout._();

  /// 注音总开关（用户偏好 `LyricPreferences.showRuby`）。
  ///
  /// **唯一闸口**：所有注音消费者（行高预留、清晰层绘制、模糊层烘焙、
  /// 静态图烘焙）都经过本类的函数，故关闭开关只在这里判一次即可让整条
  /// 链路退化为「零高度、零绘制」。默认开启 → 与引入开关前逐像素一致。
  static bool get enabled => LyricPreferences.instance.showRuby;

  /// 注音字号相对正文的比例（LyricKt `size * .5f`）。
  static const double fontSizeScale = 0.5;

  /// P2-2：逐字音译字号相对正文的比例。
  ///
  /// 取 0.55：音译（罗马字/粤拼）是拉丁字母，笔画比假名细，比注音略大
  /// 才好辨认，但仍明显小于正文，不会与正文抢视线。
  static const double pronunciationFontSizeScale = 0.55;

  /// P2-2：逐字音译行高系数（相对音译字号）。
  ///
  /// 拉丁字母有降部（g/j/p/y），1.3 可容纳；注音（假名）的 rubyLineHeight
  /// 已收紧到 1.1（带内留白更小），两者各自按字形取平衡。
  static const double pronunciationLineHeight = 1.3;

  /// 注音行高系数（相对注音字号）。
  ///
  /// 取 1.0：实测假名墨迹高 ≈ 0.85em，1.0 的行盒装得下；1.3/1.1 时带内
  /// 留白过大（注音与正文间距臃肿，真机两轮反馈）。行盒只用于行高预留，
  /// 不裁剪绘制，故略低于墨迹也无碍。
  static const double rubyLineHeight = 1.0;

  /// 注音墨迹与主行墨迹之间保留的视觉间隙（相对主字号，em）。
  ///
  /// 0.08em：贴近但不贴死，与 Apple Music 歌词注音观感同档。
  static const double rubyMainGapEm = 0.08;

  /// 注音墨迹高的近似系数（相对注音字号）：实测假名墨迹 ≈ 0.85em，
  /// 取 0.9 略保守（宁多留一点间隙，不与正文笔画相碰）。
  static const double rubyInkHeightEm = 0.9;

  /// 主行行盒上留白的经验校正系数。
  ///
  /// 行盒居中的理论模型给出 `(mainLineHeight - 主字号)/2`，但实测
  /// （测试环境 system 字体，字号 40 / 行距 2.67）主行墨迹顶点比模型低
  /// 约 47%：字体 ascent 偏置让墨迹在行盒内偏下。系数按实测标定，
  /// 真机字体不同可再微调（只影响注音与正文的贴近程度）。
  static const double rubyMainPadFactor = 1.45;

  /// 注音墨迹的**绘制下移量**（逻辑 px），按主行行盒几何自适应。
  ///
  /// 感知到的「注音↔正文间距」= 主行行盒上留白 + 带内留白，两项里
  /// 主行留白占大头（行距系数把行盒撑得远大于字形）。故不再用固定 em
  /// 下移，而是把注音墨迹底**锚到主行墨迹顶点上方 [rubyMainGapEm]**：
  /// ```
  /// shift = band - 注音墨迹高 + 主行行盒上留白×校正 - 目标间隙
  /// 主行上留白 = (mainLineHeight - 主字号) / 2 × rubyMainPadFactor
  /// ```
  /// [mainLineHeight] 传 `主字号 × LyricLayout.lineHeight`，与主行
  /// 绘制同源；行距设置变化后自动跟随。测量侧（带高）不动，只挪绘制
  /// 落点，不与行盒/对齐口径岔开。
  static double rubyInkShift({
    required double mainFontSize,
    required double mainLineHeight,
  }) {
    final double band = fontSize(mainFontSize) * rubyLineHeight;
    final double mainPad =
        (mainLineHeight - mainFontSize) / 2 * rubyMainPadFactor;
    final double shift = band -
        fontSize(mainFontSize) * rubyInkHeightEm +
        mainPad -
        mainFontSize * rubyMainGapEm;
    // 下界 0（不越过带顶）、上界 band + mainPad（不探进上一行歌词的
    // 墨迹区）
    return shift.clamp(0.0, band + mainPad).toDouble();
  }

  /// 注音字号。
  ///
  /// 刻意**不**套 [LyricLayout.clampReadableFontSize]：注音是辅助信息，
  /// 钳到 12px 会让正文 15px 的行出现「注音与正文一样大」的畸形观感。
  static double fontSize(double mainFontSize) => mainFontSize * fontSizeScale;

  /// 注音带高度（逻辑 px），无注音 → 0。
  ///
  /// 开关关闭时恒为 0：行高预留因此回缩，正文不会被一条空带顶下去。
  static double bandHeight(double mainFontSize, {required bool hasRuby}) =>
      (enabled && hasRuby) ? fontSize(mainFontSize) * rubyLineHeight : 0;

  /// P2-2：音译带与正文之间的间隙系数（相对音译字号）。
  ///
  /// 取 0.15：拉丁字母升部紧贴正文底部会显得拥挤，留一点呼吸位；
  /// 该间隙**包含在带高之内**（见 [pronunciationBandHeight]），
  /// 故测量与绘制不会因为它而错位。
  static const double pronunciationBandGapEm = 0.15;

  /// P2-2：音译带与正文之间的间隙（逻辑 px）。
  static double pronunciationBandGap(double mainFontSize) =>
      pronunciationFontSize(mainFontSize) * pronunciationBandGapEm;

  /// P2-2：音译字号。
  static double pronunciationFontSize(double mainFontSize) =>
      mainFontSize * pronunciationFontSizeScale;

  /// P2-2：逐字音译带高度（逻辑 px），无逐字音译 → 0。
  ///
  /// 音译带在正文**下方**（与注音的上方带相反），这样「上注音、下音译」
  /// 同时存在时两者不打架。带高 = 间隙 + 音译行盒，**间隙计入带高**，
  /// 于是行高预留与绘制落点由同一个数决定。
  static double pronunciationBandHeight(
    double mainFontSize, {
    required bool hasPronunciation,
  }) {
    if (!hasPronunciation) return 0;
    final double textSize = pronunciationFontSize(mainFontSize);
    return textSize * pronunciationLineHeight +
        textSize * pronunciationBandGapEm;
  }

  /// 主行**基线比例**（基线 / 行盒高），按字体族 + 字重量一次后缓存。
  ///
  /// Flutter 设置了 `TextStyle.height` 时会把字体的 ascent / descent **按比例**
  /// 铺满行盒，故 `基线 / 行盒高 = ascent / (ascent + descent)` 与字号无关，
  /// 换行行（0.8× 行盒）也按同一比例缩放。实测本仓测试字体为 0.75，正文墨迹
  /// 恰落在基线上，行盒底部那截（1 − 比例）才是正文下方的空白。
  static String _baselineRatioKey = '';
  static double _baselineRatioCache = double.nan;

  static double baselineRatio() {
    final String key =
        '${LyricLayout.fontFamily}|${LyricLayout.fontWeight.value}';
    if (!_baselineRatioCache.isNaN && _baselineRatioKey == key) {
      return _baselineRatioCache;
    }
    final TextPainter painter = TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(
        text: 'Ag漢',
        style: TextStyle(
          fontSize: 100,
          height: LyricLayout.lineHeight,
          fontFamily: LyricLayout.fontFamily,
          fontWeight: LyricLayout.fontWeight,
        ),
      ),
    )..layout();
    final double ratio = painter.height <= 0
        ? 0.75
        : (painter.computeLineMetrics().isEmpty
                ? 0.75
                : painter.computeLineMetrics().first.baseline /
                    painter.height)
            .clamp(0.5, 0.95)
            .toDouble();
    painter.dispose();
    _baselineRatioKey = key;
    _baselineRatioCache = ratio;
    return ratio;
  }

  /// 仅测试用：清空基线比例缓存（字体/字重切换后重测）。
  static void clearBaselineRatioCache() {
    _baselineRatioKey = '';
    _baselineRatioCache = double.nan;
  }

  /// 主行基线相对**行盒顶**的偏移（逻辑 px）：[rowHeight] × [baselineRatio]。
  static double baselineOffset(double rowHeight) => rowHeight * baselineRatio();

  /// 基线以下留给降部（g / j / p / y 等下探）的安全余量（em，相对主字号）。
  ///
  /// 取 0.2em：常见西文降部约 0.2em，音译带从基线以下这么多开始，才不会与
  /// 上一行正文的降部笔画贴住。
  static const double pronunciationDescenderEm = 0.2;

  /// 音译带顶相对**行盒顶**的偏移（逻辑 px）= 基线 + 降部余量。
  ///
  /// 与旧实现（从行盒底起画）的区别：带紧贴在自己那行正文的下缘，而不是
  /// 吊在行盒底之外——这正是真机「罗马音离正文太远、行距被撑大」的一半。
  static double pronunciationTopOffset(double mainFontSize, double rowHeight) =>
      baselineOffset(rowHeight) + mainFontSize * pronunciationDescenderEm;

  /// 字形墨迹相对基线最多能升多高（em）：保守取 1.0。
  ///
  /// 用于「借用下一视觉行行盒顶部的无墨区」：下一行基线在行盒 75% 处，
  /// 其上方 1em 之内不可能有墨迹，故音译带伸进这块空白是安全的。
  static const double pronunciationMaxInkAscentEm = 1.0;

  /// 下一视觉行行盒顶部**无墨区**高度（逻辑 px，≥0）。
  static double inkFreeTopOfRow(double mainFontSize, double rowHeight) {
    final double baseline =
        baselineOffset(rowHeight) - mainFontSize * pronunciationMaxInkAscentEm;
    return math.max(0.0, baseline);
  }

  /// 音译带块**伸出本行行盒底**的高度（逻辑 px，≥0）——纯绘制口径。
  ///
  /// 带顶 = [pronunciationTopOffset]、块高 = `bandRows × pronunciationBandHeight`。
  /// 副行（翻译/罗马音）必须让到**这块可见高度**之下，否则会压住音译；
  /// 行高预留则用 [pronunciationAdvance]（它可以借用下一行的无墨区）。
  static double pronunciationProtrusion({
    required double mainFontSize,
    required double rowHeight,
    required int bandRows,
  }) {
    if (bandRows <= 0) return 0;
    final double bottom = pronunciationTopOffset(mainFontSize, rowHeight) +
        bandRows * pronunciationBandHeight(
          mainFontSize,
          hasPronunciation: true,
        );
    return math.max(0.0, bottom - rowHeight);
  }

  /// 音译带为该行**之后的行额外预留**的高度（逻辑 px，≥0）。
  ///
  /// 真机反馈「开启逐字罗马音后间奏点偏下、行间距偏大」的根因：带此前画在
  /// **行盒底之外**，并把整条带高（≈0.8em）当成额外高度追加到该行下方——
  /// 而默认行盒（手机 29px/1.4× = 2.707em，Windows 50px/0.8× = 2.667em）本身
  /// 就有足够空白容纳这条带。于是每次切到新的当前行，该行下方所有行被再推下
  /// 一整个带高，间奏占位与圆点锚点（同用 `_transExtraHeightFor`）也被同量下移。
  ///
  /// 新口径：带先「住进」行盒底部空白，再伸进**下一视觉行行盒顶部的无墨区**
  /// （那里本来就不会画任何字形），只有仍然装不下时才补一截额外高度：
  /// `advance = max(0, 伸出量 − 下一行无墨区)`。
  /// 默认行距下 advance ≈ 0（行距与关闭开关时几乎逐像素一致），只有把行距
  /// 调到很紧时才补不足的部分，绝不重复预留整条带。
  ///
  /// [nextRowHeight] 为下一视觉行行盒高（行内续行用 0.8×；末视觉行传下一
  /// **歌词行**的主行高）。
  static double pronunciationAdvance({
    required double mainFontSize,
    required double rowHeight,
    required double nextRowHeight,
    required int bandRows,
  }) {
    if (bandRows <= 0) return 0;
    final double protrusion = pronunciationProtrusion(
      mainFontSize: mainFontSize,
      rowHeight: rowHeight,
      bandRows: bandRows,
    );
    final double nextRowBlank = inkFreeTopOfRow(mainFontSize, nextRowHeight);
    return math.max(0.0, protrusion - nextRowBlank);
  }

  /// P2-2：把一个视觉行的读音按可用宽度**词级贪心断成多条带行**。
  ///
  /// 为什么需要：罗马音通常比原文长（`運命の華` 4 字 vs `unmei no hana`
  /// 5 段），单行排布会超出屏幕右缘。断行单位是「字」（读音随字走），
  /// 字间空格已含在各词读音里（酷狗 roma 形如 `"tin "`），故按读音宽度
  /// 累加即可，无需另加分隔。
  ///
  /// [availableWidth] 必须与行高预留侧同口径（主行可用宽度），保证
  /// 「预留的行数 == 画出的行数」。无读音的字不占带宽（不进任何段）。
  static List<List<LyricWord>> wrapPronunciationWords({
    required List<LyricWord> rowWords,
    required double mainFontSize,
    required double availableWidth,
  }) {
    if (rowWords.isEmpty || availableWidth <= 0) return const <List<LyricWord>>[];
    final TextStyle style = pronunciationStyle(mainFontSize);
    final List<List<LyricWord>> lines = <List<LyricWord>>[];
    List<LyricWord> current = <LyricWord>[];
    double used = 0;
    for (final LyricWord w in rowWords) {
      if (!w.hasPronunciation) continue;
      final double wordWidth = RubyWidthCache.of(w.pronunciation, style);
      if (current.isNotEmpty && used + wordWidth > availableWidth) {
        lines.add(current);
        current = <LyricWord>[];
        used = 0;
      }
      current.add(w);
      used += wordWidth;
    }
    if (current.isNotEmpty) lines.add(current);
    return lines;
  }

  /// P2-2：该视觉行**换行后**的音译带总高（带行数 × 单带高；无读音 → 0）。
  ///
  /// 堆叠的带行之间不再加间隙（单带高的 1.3 行盒自带行距），只有最
  /// 上方那条与正文之间留 `pronunciationBandGapEm`——多预留一点、
  /// 绝不重叠，与行盒「只增不减」口径一致。
  static double wrappedPronunciationBandHeightForRow({
    required List<LyricWord> rowWords,
    required double mainFontSize,
    required double availableWidth,
  }) {
    final List<List<LyricWord>> lines = wrapPronunciationWords(
      rowWords: rowWords,
      mainFontSize: mainFontSize,
      availableWidth: availableWidth,
    );
    if (lines.isEmpty) return 0;
    return lines.length *
        pronunciationBandHeight(
          mainFontSize,
          hasPronunciation: true,
        );
  }

  /// P2-2：逐视觉行的**换行后**音译带高度（行高预留与绘制落点同源）。
  ///
  /// 与 [pronunciationBandsPerRow] 的区别：后者每行恒一档高度，本函数按
  /// [availableWidth] 贪心换行后随行数增长——罗马音过长的行预留更多，
  /// 下一视觉行正文才不会压到堆叠的读音上。
  static List<double> wrappedPronunciationBandsPerRow({
    required List<LyricWord> words,
    required List<int> rowStarts,
    required int rowCount,
    required double mainFontSize,
    required double availableWidth,
  }) {
    if (rowCount <= 0) return const <double>[];
    final List<double> bands = List<double>.filled(rowCount, 0);
    if (rowStarts.isEmpty) return bands;
    for (int r = 0; r < rowCount; r++) {
      final int start = r < rowStarts.length ? rowStarts[r] : words.length;
      final int end = r + 1 < rowStarts.length ? rowStarts[r + 1] : words.length;
      if (start < 0 || start >= words.length || end <= start) continue;
      bands[r] = wrappedPronunciationBandHeightForRow(
        rowWords: words.sublist(start, end > words.length ? words.length : end),
        mainFontSize: mainFontSize,
        availableWidth: availableWidth,
      );
    }
    return bands;
  }

  /// P2-2：逐视觉行**换行后**音译带高度之和（行高预留用）。
  ///
  /// 换行行可能在第二行才有读音，或读音过长断成多行，故必须逐行累加
  /// [wrappedPronunciationBandsPerRow] 而不是「有一档算一档」。
  static double wrappedPronunciationBandHeightForPlan({
    required List<LyricWord> words,
    required List<int> rowStarts,
    required int rowCount,
    required double mainFontSize,
    required double availableWidth,
  }) {
    final List<double> bands = wrappedPronunciationBandsPerRow(
      words: words,
      rowStarts: rowStarts,
      rowCount: rowCount,
      mainFontSize: mainFontSize,
      availableWidth: availableWidth,
    );
    double sum = 0;
    for (final double b in bands) {
      sum += b;
    }
    return sum;
  }

  /// 逐视觉行的**额外预留高度**（音译带超出本行行盒尾随留白的那截）。
  ///
  /// 与 [wrappedPronunciationBandsPerRow]（带自身高度）并列：那一个给绘制
  /// 取带块高，本函数给行高预算 / 续行让位用。主行与换行行的行盒高不同，
  /// 故逐行按各自行盒高求 `max(0, 带块 − 留白)`。
  static List<double> wrappedPronunciationAdvancesPerRow({
    required List<LyricWord> words,
    required List<int> rowStarts,
    required int rowCount,
    required double mainFontSize,
    required double mainLineHeight,
    required double availableWidth,
  }) {
    if (rowCount <= 0) return const <double>[];
    final List<double> advances = List<double>.filled(rowCount, 0);
    if (rowStarts.isEmpty) return advances;
    final double wrapLineHeight =
        mainLineHeight * LyricLayout.wrapLineHeightFactor;
    for (int r = 0; r < rowCount; r++) {
      final int start = r < rowStarts.length ? rowStarts[r] : words.length;
      final int end = r + 1 < rowStarts.length ? rowStarts[r + 1] : words.length;
      if (start < 0 || start >= words.length || end <= start) continue;
      final List<List<LyricWord>> bandLines = wrapPronunciationWords(
        rowWords: words.sublist(start, end > words.length ? words.length : end),
        mainFontSize: mainFontSize,
        availableWidth: availableWidth,
      );
      if (bandLines.isEmpty) continue;
      advances[r] = pronunciationAdvance(
        mainFontSize: mainFontSize,
        rowHeight: r == 0 ? mainLineHeight : wrapLineHeight,
        // 末视觉行之后是下一**歌词行**（主行高），行内续行则是换行行高
        nextRowHeight: r + 1 < rowCount ? wrapLineHeight : mainLineHeight,
        bandRows: bandLines.length,
      );
    }
    return advances;
  }

  /// 逐视觉行的额外预留高度之和（行高预算用；口径同
  /// [wrappedPronunciationBandHeightForPlan]，只是取「溢出量」而非「带高」）。
  static double wrappedPronunciationAdvanceForPlan({
    required List<LyricWord> words,
    required List<int> rowStarts,
    required int rowCount,
    required double mainFontSize,
    required double mainLineHeight,
    required double availableWidth,
  }) {
    final List<double> advances = wrappedPronunciationAdvancesPerRow(
      words: words,
      rowStarts: rowStarts,
      rowCount: rowCount,
      mainFontSize: mainFontSize,
      mainLineHeight: mainLineHeight,
      availableWidth: availableWidth,
    );
    double sum = 0;
    for (final double a in advances) {
      sum += a;
    }
    return sum;
  }

  /// 该行**末视觉行**的音译带伸出量（逻辑 px，≥0）——间奏占位让位用。
  ///
  /// 与 [wrappedPronunciationAdvanceForPlan]（行高预算）的区别：那个会扣掉
  /// 「下一行行盒顶部的无墨区」，因为下一行正文本来就不占那块；而**间奏占位
  /// 行**是一整块会画圆点的区域，带只要伸出行盒底就会压在上面，必须整截让开。
  ///
  /// 真机 2026-12-14 第二轮反馈：「开启逐字罗马音后间奏点偏上」——上一轮把
  /// 让位量改成 advance（≈0）后，圆点连同下方行一起回到无逐字音译的位置，
  /// 罗马音紧贴在圆点上方，视觉上圆点被「顶上去」了。正确口径：占位整体下移
  /// 带的可见伸出量，于是「带底 → 圆点」的间距与「关闭逐字音译时行盒底 →
  /// 圆点」的间距逐像素一致。
  static double wrappedPronunciationProtrusionForPlan({
    required List<LyricWord> words,
    required List<int> rowStarts,
    required int rowCount,
    required double mainFontSize,
    required double mainLineHeight,
    required double availableWidth,
  }) {
    if (rowCount <= 0 || rowStarts.isEmpty) return 0;
    final double wrapLineHeight =
        mainLineHeight * LyricLayout.wrapLineHeightFactor;
    // 从末视觉行往前找第一条真正有读音的带行（读音可能只出现在续行）
    for (int r = rowCount - 1; r >= 0; r--) {
      final int start = r < rowStarts.length ? rowStarts[r] : words.length;
      final int end = r + 1 < rowStarts.length ? rowStarts[r + 1] : words.length;
      if (start < 0 || start >= words.length || end <= start) continue;
      final List<List<LyricWord>> bandLines = wrapPronunciationWords(
        rowWords: words.sublist(start, end > words.length ? words.length : end),
        mainFontSize: mainFontSize,
        availableWidth: availableWidth,
      );
      if (bandLines.isEmpty) continue;
      return pronunciationProtrusion(
        mainFontSize: mainFontSize,
        rowHeight: r == 0 ? mainLineHeight : wrapLineHeight,
        bandRows: bandLines.length,
      );
    }
    return 0;
  }

  /// 该行是否含逐字音译。
  static bool lineHasPronunciation(LyricLine line) {
    for (final LyricWord w in line.words) {
      if (w.hasPronunciation) return true;
    }
    return false;
  }

  /// 该行的逐字音译带高度（单视觉行口径，无 → 0）。
  static double pronunciationBandHeightForLine(
    LyricLine line,
    double mainFontSize,
  ) =>
      pronunciationBandHeight(
        mainFontSize,
        hasPronunciation: lineHasPronunciation(line),
      );

  /// P2-2：逐视觉行的音译带高度（换行行各自可能带音译，需累加）。
  static List<double> pronunciationBandsPerRow({
    required List<LyricWord> words,
    required List<int> rowStarts,
    required int rowCount,
    required double mainFontSize,
  }) {
    if (rowCount <= 0) return const <double>[];
    final List<double> bands = List<double>.filled(rowCount, 0);
    if (rowStarts.isEmpty) return bands;
    final double band =
        pronunciationFontSize(mainFontSize) * pronunciationLineHeight +
            pronunciationFontSize(mainFontSize) * pronunciationBandGapEm;
    for (int r = 0; r < rowCount; r++) {
      final int start = r < rowStarts.length ? rowStarts[r] : words.length;
      final int end = r + 1 < rowStarts.length ? rowStarts[r + 1] : words.length;
      for (int i = start; i < end && i < words.length; i++) {
        if (words[i].hasPronunciation) {
          bands[r] = band;
          break;
        }
      }
    }
    return bands;
  }

  /// P2-2：逐视觉行音译带高度之和（行高预留用）。
  static double totalPronunciationBandForPlan({
    required List<LyricWord> words,
    required List<int> rowStarts,
    required int rowCount,
    required double mainFontSize,
  }) {
    final List<double> bands = pronunciationBandsPerRow(
      words: words,
      rowStarts: rowStarts,
      rowCount: rowCount,
      mainFontSize: mainFontSize,
    );
    double sum = 0;
    for (final double b in bands) {
      sum += b;
    }
    return sum;
  }

  /// P2-2：逐字音译的**时间合理性校验**——UGC/劣质 KRC 的字时间提前跑完时，
  /// 音译进度改按行时长**均摊**（每字等分），避免扫光快于真实演唱。
  ///
  /// 背景：实测部分粤语歌（UGC 上传歌词）的字级时间覆盖远小于行级 duration
  /// （如 10 字的行只覆盖前 40%），罗马音轨道逐字继承这些时间，扫光提前
  /// 跑完、明显快于歌声（真机「逐字罗马音时间太快」）。主文本同样继承，
  /// 但用户以第二条扫光轨道最先察觉。
  ///
  /// 判据：字累积覆盖比行时长短超过 25% → 返回 true（音译按行均摊）；
  /// 否则 false（进度按字时间原样，零改动）。只影响罗马音轨道。
  static bool pronTimingUnreliable(LyricLine line) {
    final words = line.words;
    if (words.isEmpty || line.duration <= 0) return false;
    final covered = words.last.startTime + words.last.duration - line.startTime;
    return covered < line.duration * 0.75;
  }

  /// P2-2：音译的测量 / 绘制样式（必须与绘制侧逐字段一致）。
  ///
  /// **字距是负值**（对齐 LyricKt `mainAnnotationTrackingEm = -46/2048`）：
  /// 拉丁字母自带较宽的 side bearing，注音/音译这种小字号若用默认字距，
  /// 会显得比正文松垮。取略收缩的字距让整条读音更紧凑、更像一个词。
  static TextStyle pronunciationStyle(double mainFontSize, {Color? color}) {
    return TextStyle(
      fontSize: pronunciationFontSize(mainFontSize),
      height: pronunciationLineHeight,
      fontFamily: LyricLayout.fontFamily,
      fontWeight: LyricLayout.fontWeight,
      letterSpacing: _trackingEm(pronunciationTrackingEm, mainFontSize),
      color: color,
    );
  }

  /// 音译字距（em）。负值 = 紧凑，对齐 LyricKt 的 `-46/2048`。
  static const double pronunciationTrackingEm = -46 / 2048;

  /// 把 em 字距换算成该字号下的逻辑 px（`em × fontSize`）。
  static double _trackingEm(double em, double mainFontSize) {
    if (em == 0) return 0;
    return em * pronunciationFontSize(mainFontSize);
  }

  /// 该行是否含注音。开关关闭时恒为 false（行高预留与绘制一并跳过）。
  static bool lineHasRuby(LyricLine line) {
    if (!enabled) return false;
    for (final LyricWord w in line.words) {
      if (w.hasRuby) return true;
    }
    return false;
  }

  /// 该行的注音带高度：只要有任一字带注音即为整档高度，否则 0。
  ///
  /// 单视觉行行（含全部 LRC / 纯文本 / 未换行的 KRC 行）用它；换行行请用
  /// [bandsPerRow] 取逐行高度。
  static double bandHeightForLine(LyricLine line, double mainFontSize) =>
      bandHeight(mainFontSize, hasRuby: lineHasRuby(line));

  /// 注音的测量 / 绘制样式。
  ///
  /// **必须**与绘制侧逐字段一致（字号 / 字族 / 字重 / 行高），否则测出的宽度
  /// 与画出的宽度不等，居中落点会偏移。
  static TextStyle style(double mainFontSize, {Color? color}) {
    return TextStyle(
      fontSize: fontSize(mainFontSize),
      height: rubyLineHeight,
      fontFamily: LyricLayout.fontFamily,
      fontWeight: LyricLayout.fontWeight,
      color: color,
    );
  }

  /// 把一个字的多个注音片段拼成一条（绘制按一条带画）。
  static String join(List<LyricRuby> ruby) {
    if (ruby.isEmpty) return '';
    if (ruby.length == 1) return ruby.first.text;
    final StringBuffer sb = StringBuffer();
    for (final LyricRuby r in ruby) {
      sb.write(r.text);
    }
    return sb.toString();
  }

  /// 逐视觉行的注音带高度。
  ///
  /// 与 LyricKt 同语义：**每个视觉行各自**取本行注音的最大高度（注音字号
  /// 统一，故有注音即整档高度）。视觉行数取 [rowCount]，每行的字区间由
  /// [rowStarts] 给出。
  static List<double> bandsPerRow({
    required List<LyricWord> words,
    required List<int> rowStarts,
    required int rowCount,
    required double mainFontSize,
  }) {
    if (!enabled || rowCount <= 0) {
      return rowCount <= 0 ? const <double>[] : List<double>.filled(rowCount, 0);
    }
    final List<double> bands = List<double>.filled(rowCount, 0);
    if (rowStarts.isEmpty) return bands;
    final double band = fontSize(mainFontSize) * rubyLineHeight;
    for (int r = 0; r < rowCount; r++) {
      final int start = r < rowStarts.length ? rowStarts[r] : words.length;
      final int end = r + 1 < rowStarts.length ? rowStarts[r + 1] : words.length;
      for (int i = start; i < end && i < words.length; i++) {
        if (words[i].hasRuby) {
          bands[r] = band;
          break;
        }
      }
    }
    return bands;
  }

  /// 逐视觉行**正文**顶部相对行顶的偏移（已含本行注音带）。
  ///
  /// 行盒模型：每个视觉行盒 = 本行注音带 + 本行正文行高，依次向下堆叠。
  /// - 第 0 行正文顶 = `bands[0]`；
  /// - 第 r 行正文顶 = 第 r 行盒顶 + `bands[r]`。
  ///
  /// [mainLineHeight] 为第 0 行的正文行高，[wrapLineHeight] 为换行行行高
  /// （调用方传 `mainLineHeight × wrapLineHeightFactor`，与本仓既有换行模型一致）。
  /// 全部 [bands] 为 0 时返回值与改造前逐像素一致。
  static List<double> rowBodyTops({
    required double mainLineHeight,
    required double wrapLineHeight,
    required List<double> bands,
    List<double> pronBands = const <double>[],
  }) {
    final int n = bands.length;
    if (n == 0) return const <double>[];
    final List<double> tops = List<double>.filled(n, 0);
    double y = 0;
    for (int r = 0; r < n; r++) {
      // 上方注音带：把正文顶往下推
      y += bands[r];
      tops[r] = y;
      y += r == 0 ? mainLineHeight : wrapLineHeight;
      // P2-2：该视觉行下方的**音译带**同样占垂直空间。
      // 不累加它，下一视觉行的正文就会压在本行音译带上（真机「换行时
      // 字体重叠」的根因）。音译带只影响后续行，故加在正文之后。
      if (r < pronBands.length) y += pronBands[r];
    }
    return tops;
  }

  /// 整行总高度 = 各视觉行注音带之和 + 换行压缩后的正文高度。
  static double totalHeight({
    required double mainLineHeight,
    required int rowCount,
    required List<double> bands,
  }) {
    final double body =
        LyricLayout.lineHeightForRows(mainLineHeight, rowCount);
    double bandSum = 0;
    for (final double b in bands) {
      bandSum += b;
    }
    return body + bandSum;
  }

  /// 该行**所有**视觉行的注音带高度之和（行高预留用）。
  ///
  /// 换行行可能在第二行才有注音，故必须逐行累加而不是「有一档算一档」：
  /// 少算一条带就会让下文压住注音或与下一行歌词重叠。
  static double totalBandForPlan({
    required List<LyricWord> words,
    required List<int> rowStarts,
    required int rowCount,
    required double mainFontSize,
  }) {
    if (rowCount <= 0) return 0;
    final List<double> bands = bandsPerRow(
      words: words,
      rowStarts: rowStarts,
      rowCount: rowCount,
      mainFontSize: mainFontSize,
    );
    double sum = 0;
    for (final double b in bands) {
      sum += b;
    }
    return sum;
  }
}

/// 一条注音的落点（相对该视觉行正文起始 x）。
class RubyRun {
  const RubyRun({required this.text, required this.left, required this.width});

  /// 拼接后的注音文本；空串表示该字无注音。
  final String text;

  /// 注音带内左边缘（相对行起始 x，可为负 = 向字左侧溢出）。
  final double left;

  /// 注音文本自然宽度。
  final double width;

  @override
  String toString() => 'RubyRun(\'$text\', left: $left, width: $width)';
}

/// 逐字宽度 memo（键 = 文本 + 字号 + 字族 + 字重 + 行高）。
///
/// 非当前行每帧重绘但文本与字号不变，测量只在首次发生；与
/// `LyricWrapPlanner._unitWidthCache` 同款 LRU 逐出策略。
class RubyWidthCache {
  RubyWidthCache._();

  static final Map<String, double> _cache = <String, double>{};
  static const int _maxEntries = 2048;

  /// 取宽度（未命中则测量并缓存）。
  static double of(String text, TextStyle style) {
    final String key = '$text\u0002${style.fontSize}|${style.fontFamily}|'
        '${style.fontWeight?.value}|${style.height}';
    final double? hit = _cache[key];
    if (hit != null) return hit;
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    final double width = painter.width;
    painter.dispose();
    if (_cache.length >= _maxEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = width;
    return width;
  }

  /// 仅测试用：清空。
  static void clear() => _cache.clear();
}

/// 计算**单个视觉行**的注音落点（测量与绘制共用）。
///
/// [words] 为该视觉行包含的字；[wordLefts] / [wordWidths] 与之等长，是该行
/// 正文逐字的左偏移与列宽——正文绘制就按这两个数组落字，注音用同一份才能
/// 对准自己的字（本仓「一次生产、多处消费」铁律）。
///
/// 每条注音在自己的字上方**水平居中**；注音比字宽时向两侧对称溢出
/// （Ruby 的常规观感），不参与换行列宽。
List<RubyRun> rubyRunsForRow({
  required List<LyricWord> words,
  required List<double> wordLefts,
  required List<double> wordWidths,
  required double mainFontSize,
}) {
  if (words.isEmpty || !LyricRubyLayout.enabled) return const <RubyRun>[];
  final TextStyle rubyStyle = LyricRubyLayout.style(mainFontSize);
  final List<RubyRun> runs = <RubyRun>[];
  for (int i = 0; i < words.length; i++) {
    final String text = LyricRubyLayout.join(words[i].ruby);
    if (text.isEmpty) {
      runs.add(const RubyRun(text: '', left: 0, width: 0));
      continue;
    }
    final double left = i < wordLefts.length ? wordLefts[i] : 0;
    final double colW = i < wordWidths.length ? wordWidths[i] : 0;
    final double width = RubyWidthCache.of(text, rubyStyle);
    runs.add(RubyRun(
      text: text,
      left: left + (colW - width) / 2,
      width: width,
    ));
  }
  return runs;
}

/// 按**自有字宽**顺序累加计算落点（调用方没有现成列宽时用）。
///
/// 供非当前行（`LineRenderer`）与模糊层 / 静态图使用：这些路径本来就把
/// 正文逐字（或逐段）自行排版，故这里用同一套 advance 口径重建左偏移。
List<RubyRun> rubyRunsForRowMeasured({
  required List<LyricWord> words,
  required double mainFontSize,
  List<bool>? gapsAfter,
  double gapPx = 0,
}) {
  if (words.isEmpty) return const <RubyRun>[];
  final TextStyle mainStyle = TextStyle(
    fontSize: mainFontSize,
    height: LyricLayout.lineHeight,
    fontFamily: LyricLayout.fontFamily,
    fontWeight: LyricLayout.fontWeight,
  );
  final List<double> lefts = List<double>.filled(words.length, 0);
  final List<double> widths = List<double>.filled(words.length, 0);
  double x = 0;
  for (int i = 0; i < words.length; i++) {
    final double w = RubyWidthCache.of(words[i].text, mainStyle);
    lefts[i] = x;
    widths[i] = w;
    x += w;
    if (gapsAfter != null && i < gapsAfter.length && gapsAfter[i]) {
      x += gapPx;
    }
  }
  return rubyRunsForRow(
    words: words,
    wordLefts: lefts,
    wordWidths: widths,
    mainFontSize: mainFontSize,
  );
}

/// 取某视觉行的字切片（[rowStarts] 为 word 空间计划的视觉行起始下标）。
///
/// 越界或空计划返回空列表（调用方据此跳过绘制）。
List<LyricWord> rubyWordsForRow({
  required List<LyricWord> words,
  required List<int> rowStarts,
  required int rowIndex,
}) {
  if (rowStarts.isEmpty || rowIndex < 0 || rowIndex >= rowStarts.length) {
    return const <LyricWord>[];
  }
  final int start = rowStarts[rowIndex];
  final int end =
      rowIndex + 1 < rowStarts.length ? rowStarts[rowIndex + 1] : words.length;
  if (start < 0 || start >= words.length || end <= start) {
    return const <LyricWord>[];
  }
  return words.sublist(start, end > words.length ? words.length : end);
}

/// 注音绘制器：跨帧复用 TextPainter，供清晰层 / 静态图 / 模糊层共用。
///
/// 一个视觉行有多条注音，单实例会在条与条之间反复重排，故按
/// 「文本 + 字号 + 颜色」缓存 painter。条数上限很小（一行最多几十字），无需 LRU。
class RubyBandPainter {
  final Map<String, TextPainter> _painters = <String, TextPainter>{};

  /// 最近一次绘制产生的注音文本数量（供测试断言「确实画了」）。
  int lastPaintedRunCount = 0;

  /// 画一条注音带（该视觉行全部注音）——**均匀色**路径。
  ///
  /// [rowBodyTop] 为该视觉行**正文**的顶部 y（不是行盒顶）：注音带贴着正文
  /// 上方，即带底 = `rowBodyTop`、带顶 = `rowBodyTop - 带高`（墨迹再按
  /// [LyricRubyLayout.rubyInkShift] 锚到主行墨迹顶点上方收紧间距）。
  /// [baseX] 为该视觉行正文的对齐起始 x。
  /// [mainLineHeight] 为**该视觉行**的行盒高（主行 = `主字号 × LyricLayout.lineHeight`，
  /// 换行行 × 0.8）——必须与该行正文绘制同源，否则注音会压进换行行正文。
  /// [color] 已含目标 alpha。供非当前行 / 退场行使用（主行在这些路径同样
  /// 均匀，故注音保持均匀）；当前演唱行的逐字效果走 [paintSweep]。
  void paint(
    ui.Canvas canvas, {
    required List<LyricWord> rowWords,
    required List<double> wordLefts,
    required List<double> wordWidths,
    required double baseX,
    required double rowBodyTop,
    required double mainFontSize,
    required double mainLineHeight,
    required Color color,
  }) {
    lastPaintedRunCount = 0;
    if (rowWords.isEmpty) return;
    final List<RubyRun> runs = rubyRunsForRow(
      words: rowWords,
      wordLefts: wordLefts,
      wordWidths: wordWidths,
      mainFontSize: mainFontSize,
    );
    if (runs.isEmpty) return;
    final double band =
        LyricRubyLayout.fontSize(mainFontSize) * LyricRubyLayout.rubyLineHeight;
    final double bandTop = rowBodyTop -
        band +
        LyricRubyLayout.rubyInkShift(
          mainFontSize: mainFontSize,
          mainLineHeight: mainLineHeight,
        );
    final String colorKey =
        '${color.r.toStringAsFixed(3)}|${color.g.toStringAsFixed(3)}|'
        '${color.b.toStringAsFixed(3)}|${color.a.toStringAsFixed(3)}';
    for (final RubyRun run in runs) {
      if (run.text.isEmpty) continue;
      final String key =
          '${run.text}\u0002${LyricRubyLayout.fontSize(mainFontSize)}\u0002$colorKey';
      TextPainter? painter = _painters[key];
      if (painter == null) {
        painter = TextPainter(textDirection: TextDirection.ltr)
          ..text = TextSpan(
            text: run.text,
            style: LyricRubyLayout.style(mainFontSize, color: color),
          )
          ..layout();
        _painters[key] = painter;
      }
      painter.paint(canvas, Offset(baseX + run.left, bandTop));
      lastPaintedRunCount++;
    }
  }

  /// 画一条注音带（该视觉行全部注音）——**逐字扫光**路径（当前演唱行）。
  ///
  /// **一比一复刻主歌词的 sweep 机制**（与 [paintPronunciation] 同源）：
  /// 1. 落点仍由 [rubyRunsForRow] 逐字居中给出（对准自己的字）；
  /// 2. 每个 run 独立过 `sweepRampFor` 生成 **4 停羽化渐变**——前沿扫到
  ///    哪个字，哪个字的注音就在字内线性亮暗过渡，与主行扫光同步推进；
  /// 3. 白字 + `saveLayer` + [BlendMode.modulate] 叠加渐变（与
  ///    `WordRenderer._paintSweepWord` 完全同款）；
  /// 4. 宽 run 走 [splitGradientStops] 拆段，规避 Impeller fp16 溢出。
  ///
  /// [front] 为光前沿的 **canvas 坐标**（调用方传 `baseX + 行内前沿`），
  /// [feather] 与主歌词同源（sweep 取该字 sweepFeather、classic 取过渡带
  /// 全宽）。[mainLineHeight] 为**该视觉行**的行盒高（主行全高、换行行 × 0.8），
  /// 与该行正文绘制同源。整 run 落在前沿一侧时 `sweepRampFor` 返回 null，
  /// 走缓存 painter 的均匀色直绘（已播 = playedColor、未播 = unplayedColor）。
  void paintSweep(
    ui.Canvas canvas, {
    required List<LyricWord> rowWords,
    required List<double> wordLefts,
    required List<double> wordWidths,
    required double baseX,
    required double rowBodyTop,
    required double mainFontSize,
    required double mainLineHeight,
    required Color playedColor,
    required Color unplayedColor,
    required double front,
    required double feather,
  }) {
    lastPaintedRunCount = 0;
    if (rowWords.isEmpty) return;
    final List<RubyRun> runs = rubyRunsForRow(
      words: rowWords,
      wordLefts: wordLefts,
      wordWidths: wordWidths,
      mainFontSize: mainFontSize,
    );
    if (runs.isEmpty) return;
    final double band =
        LyricRubyLayout.fontSize(mainFontSize) * LyricRubyLayout.rubyLineHeight;
    final double bandTop = rowBodyTop -
        band +
        LyricRubyLayout.rubyInkShift(
          mainFontSize: mainFontSize,
          mainLineHeight: mainLineHeight,
        );
    for (final RubyRun run in runs) {
      if (run.text.isEmpty) continue;
      final double runLeft = baseX + run.left;
      final Rect runRect = Rect.fromLTWH(runLeft, bandTop, run.width, band);
      final ({List<double> stops, List<Color> colors})? ramp = sweepRampFor(
        rect: runRect,
        front: front,
        feather: feather,
        active: playedColor,
        inactive: unplayedColor,
        rtl: false,
      );
      if (ramp == null) {
        // 退化（整条已在已播/未播一侧）：缓存 painter 单色直绘
        final bool played = front >= runLeft;
        final TextPainter? lit =
            _rubyPainterFor(run.text, mainFontSize, played ? playedColor : unplayedColor);
        if (lit == null) return;
        lit.paint(canvas, Offset(runLeft, bandTop));
        lastPaintedRunCount++;
        continue;
      }
      // 白字 + saveLayer + modulate 叠 4 停渐变（与主歌词逐字路径同款）
      final TextPainter? whitePainter = _whiteRubyPainterFor(run.text, mainFontSize);
      if (whitePainter == null) return;
      canvas.saveLayer(runRect, Paint());
      whitePainter.paint(canvas, Offset(runLeft, bandTop));
      final Paint paint = Paint()..blendMode = BlendMode.modulate;
      final List<List<double>> segmentStops = splitGradientStops(
        width: run.width,
        stops: ramp.stops,
      );
      final int segments = segmentStops.length;
      final double segWidth = run.width / segments;
      for (int s = 0; s < segments; s++) {
        final Rect segRect = Rect.fromLTWH(
          runLeft + s * segWidth,
          bandTop,
          segWidth,
          band,
        );
        paint.shader = ui.Gradient.linear(
          segRect.topLeft,
          segRect.topRight,
          ramp.colors,
          segmentStops[s],
        );
        canvas.drawRect(segRect, paint);
      }
      canvas.restore();
      lastPaintedRunCount++;
    }
  }

  /// 取（或建）注音的纯白版本 painter —— 白字作 dst，颜色由 modulate 渐变给出。
  TextPainter? _whiteRubyPainterFor(String text, double mainFontSize) {
    final String key = '$text\u0002rubyWhite\u0002'
        '${LyricRubyLayout.fontSize(mainFontSize)}';
    TextPainter? painter = _painters[key];
    if (painter == null) {
      painter = TextPainter(textDirection: TextDirection.ltr)
        ..text = TextSpan(
          text: text,
          style: LyricRubyLayout.style(
            mainFontSize,
            color: const Color.fromRGBO(255, 255, 255, 1.0),
          ),
        )
        ..layout();
      _painters[key] = painter;
    }
    return painter;
  }

  /// 取（或建）注音指定文本+颜色 的 TextPainter（退化分支单色直绘用）。
  ///
  /// **必须用注音样式**（[LyricRubyLayout.style]，0.5 字号、无字距）——
  /// 不可复用音译的 [_painterFor]（那是 0.55 字号 + 负字距），否则
  /// 注音会画成音译的大小。
  TextPainter? _rubyPainterFor(String text, double mainFontSize, Color color) {
    final String key = '$text\u0002ruby\u0002'
        '${LyricRubyLayout.fontSize(mainFontSize)}\u0002'
        '${color.r.toStringAsFixed(3)}|${color.g.toStringAsFixed(3)}|'
        '${color.b.toStringAsFixed(3)}|${color.a.toStringAsFixed(3)}';
    TextPainter? painter = _painters[key];
    if (painter == null) {
      painter = TextPainter(textDirection: TextDirection.ltr)
        ..text = TextSpan(
          text: text,
          style: LyricRubyLayout.style(mainFontSize, color: color),
        )
        ..layout();
      _painters[key] = painter;
    }
    return painter;
  }

  /// 释放全部缓存（行绑定切换 / 样式变化 / dispose 时调用）。
  void clear() {
    for (final TextPainter p in _painters.values) {
      p.dispose();
    }
    _painters.clear();
    lastPaintedRunCount = 0;
  }

  /// P2-2：画一条**逐字扫光的音译带**（正文下方）。
  ///
  /// **一比一复刻主歌词的 sweep 机制**（用户要求，参考计划里的库）：
  /// 1. 整条读音连续排布（每字读音紧跟上一个，字间不留空档）；
  /// 2. 用 [sweepRampFor] 生成 **4 停羽化渐变**——不是硬边界裁剪，
  ///    过渡带宽 = feather，与主歌词同款「带内线性斜坡」；
  /// 3. 白字 + `saveLayer` + [BlendMode.modulate] 叠加渐变（与
  ///    `WordRenderer._paintSweepWord` 完全同款）；
  /// 4. 宽渐变走 [splitGradientStops] 拆段，规避 Impeller mediump/fp16 溢出。
  ///
  /// 前沿位置 = 按逐字进度累积的字宽（已唱完计整段、正在唱按字内比例），
  /// 故与正文扫光同步推进。自动换行时每条带行**各自本地扫光**（行独立
  /// 居中对齐，前沿只按本行字进度推进）。
  void paintPronunciation(
    ui.Canvas canvas, {
    required List<LyricWord> rowWords,
    required List<double> wordWidths,
    required List<double> wordProgress,
    required double baseX,
    required double bandTop,
    required double mainFontSize,
    required Color playedColor,
    required Color unplayedColor,
    required double bandHeight,
    double feather = 0,
  }) {
    lastPaintedRunCount = 0;
    if (rowWords.isEmpty) return;
    final TextStyle style = LyricRubyLayout.pronunciationStyle(mainFontSize);

    // 1) 把每字的读音拼成一条带，同时记录每段在带内的起止 x。
    final StringBuffer sb = StringBuffer();
    final List<({double start, double end})> spans =
        <({double start, double end})>[];
    double cursor = 0;
    for (int i = 0; i < rowWords.length; i++) {
      final String text = rowWords[i].pronunciation;
      if (text.isEmpty) continue;
      final double w = RubyWidthCache.of(text, style);
      sb.write(text);
      spans.add((start: cursor, end: cursor + w));
      cursor += w;
    }
    final String full = sb.toString();
    if (full.isEmpty) return;

    // 2) 已播前沿（带内坐标）：按字序累积并**提前停止**。
    // 已唱完的字贡献整段宽度；正在唱的字前沿在**整个词窗内连续推进**
    // （含字间空隙）——字间不瞬移、下一个字的字形恰好在本字结束时开始
    // 被照亮，整条带观感连贯（真机「罗马音一顿一顿」的成因是前沿在字间
    // 空隙瞬移，每字像独立亮起的色块）。
    double front = 0;
    int spanIndex = 0;
    for (int i = 0; i < rowWords.length; i++) {
      if (rowWords[i].pronunciation.isEmpty) continue;
      if (spanIndex >= spans.length) break;
      final double p = i < wordProgress.length
          ? wordProgress[i].clamp(0.0, 1.0)
          : 0.0;
      final ({double start, double end}) span = spans[spanIndex];
      if (p >= 1.0) {
        front = span.end;
        spanIndex++;
        continue;
      }
      front = span.start + (span.end - span.start) * p;
      spanIndex++;
      break;
    }

    final double totalWidth = cursor;
    // 未播闸口：本带行还没有任何已唱进度（换行后的续行长期处于此状态）时，
    // 前沿恰好落在带首，sweepRampFor 会判「过渡带可见」→ 左端 f/2 宽被画成
    // 常亮的羽化段（真机「换行后罗马音开头一直亮一小截」）。主歌词无此问题：
    // 全局前沿未到该字时 sweepRampFor 直接退化。这里同口径收口——未播即按
    // 未播色均匀直绘，不建 saveLayer、不叠渐变。clamp 为防御：异常进度下
    // 也不允许出现负前沿 / 越界前沿。
    front = front.clamp(0.0, totalWidth);
    if (front <= 0) {
      final TextPainter? dim = _painterFor(full, mainFontSize, unplayedColor);
      if (dim == null) return;
      dim.paint(canvas, Offset(baseX, bandTop));
      lastPaintedRunCount = spans.length;
      return;
    }
    // 前沿 = 本行按逐字进度累积的局部位置（每条带行各自本地扫光）
    final double f = (feather.isFinite && feather > 0)
        ? feather
        : sweepFeather(
            fontSize: mainFontSize,
            rowHeightFactor: LyricRubyLayout.pronunciationLineHeight,
            wordWidth: totalWidth,
            wordDuration: const Duration(milliseconds: 500),
          );
    final Rect rect = Rect.fromLTWH(baseX, bandTop, totalWidth, bandHeight);

    // 3) 4 停羽化渐变（与主歌词 sweepRampFor 同一函数）
    final ({List<double> stops, List<Color> colors})? ramp = sweepRampFor(
      rect: rect,
      front: baseX + front,
      feather: f,
      active: playedColor,
      inactive: unplayedColor,
      rtl: false,
    );

    if (ramp == null) {
      // 退化（整条已在已播/未播一侧，无可见过渡带）：单色直绘
      final bool done = front >= totalWidth - 0.01;
      final TextPainter? lit =
          _painterFor(full, mainFontSize, done ? playedColor : unplayedColor);
      if (lit == null) return;
      lit.paint(canvas, Offset(baseX, bandTop));
      lastPaintedRunCount = spans.length;
      return;
    }

    // 4) 白字 + saveLayer + modulate 叠 4 停渐变（与主歌词逐字路径同款）
    final TextPainter? whitePainter = _whitePainterFor(full, mainFontSize);
    if (whitePainter == null) return;
    canvas.saveLayer(rect, Paint());
    whitePainter.paint(canvas, Offset(baseX, bandTop));
    final Paint paint = Paint()..blendMode = BlendMode.modulate;
    final List<List<double>> segmentStops = splitGradientStops(
      width: totalWidth,
      stops: ramp.stops,
    );
    final int segments = segmentStops.length;
    final double segWidth = totalWidth / segments;
    for (int s = 0; s < segments; s++) {
      final Rect segRect = Rect.fromLTWH(
        baseX + s * segWidth,
        bandTop,
        segWidth,
        bandHeight,
      );
      paint.shader = ui.Gradient.linear(
        segRect.topLeft,
        segRect.topRight,
        ramp.colors,
        segmentStops[s],
      );
      canvas.drawRect(segRect, paint);
    }
    canvas.restore();
    lastPaintedRunCount = spans.length;
  }

  /// 取（或建）纯白版本的 painter —— 白字作 dst，颜色由 modulate 渐变给出。
  TextPainter? _whitePainterFor(String text, double mainFontSize) {
    final String key = '$text\u0002white\u0002'
        '${LyricRubyLayout.pronunciationFontSize(mainFontSize)}';
    TextPainter? painter = _painters[key];
    if (painter == null) {
      painter = TextPainter(textDirection: TextDirection.ltr)
        ..text = TextSpan(
          text: text,
          style: LyricRubyLayout.pronunciationStyle(
            mainFontSize,
            color: const Color.fromRGBO(255, 255, 255, 1.0),
          ),
        )
        ..layout();
      _painters[key] = painter;
    }
    return painter;
  }

  /// 取（或建）指定文本+颜色 的 TextPainter。
  TextPainter? _painterFor(String text, double mainFontSize, Color color) {
    final String key = '$text\u0002${LyricRubyLayout.pronunciationFontSize(mainFontSize)}\u0002'
        '${color.r.toStringAsFixed(3)}|${color.g.toStringAsFixed(3)}|'
        '${color.b.toStringAsFixed(3)}|${color.a.toStringAsFixed(3)}';
    TextPainter? painter = _painters[key];
    if (painter == null) {
      painter = TextPainter(textDirection: TextDirection.ltr)
        ..text = TextSpan(
          text: text,
          style: LyricRubyLayout.pronunciationStyle(
            mainFontSize,
            color: color,
          ),
        )
        ..layout();
      _painters[key] = painter;
    }
    return painter;
  }
}
