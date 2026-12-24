/// 歌词分享卡片渲染（参考 Mornye 与 lyric-card-generator 的视觉与排版）。
library;

import 'dart:math' as math;
import 'dart:ui' show ImageFilter, TileMode;

import 'package:material_ui/material_ui.dart';

import '../../../widgets/player_artwork_image.dart';
import '../../share/share_card_visuals.dart';
import 'lyrics_share_lines.dart';
import 'lyrics_share_models.dart';
import 'lyrics_share_palette.dart';
import 'lyrics_share_sweep.dart';
import 'lyrics_share_text.dart';

/// `_quote` 的排版缓存：实况导出逐帧重建时输入不变，复用字号与折行结果，
/// 避免每帧重跑 `wrapLyrics`（内部多次 TextPainter 测量）与缩字号二分。
class _QuoteLayoutCache {
  String? key;
  double fontSize = 0;
  final Map<int, List<String>> mainRows = <int, List<String>>{};
  final Map<int, List<String>> translationRows = <int, List<String>>{};
}

final _QuoteLayoutCache _quoteLayoutCache = _QuoteLayoutCache();

/// 分享出去的歌词卡片图，逻辑尺寸固定，不随设备字号/屏幕缩放变化。
class LyricsShareCard extends StatelessWidget {
  const LyricsShareCard({
    super.key,
    required this.title,
    required this.artist,
    required this.artUri,
    required this.lines,
    required this.background,
    this.backgroundBlur = LyricsCardBlur.mid,
    this.depthFocus = LyricsCardStyle.defaultDepthFocus,
    this.shape = LyricsCardShape.story,
    this.textScale = LyricsCardStyle.defaultTextScale,
    this.align = LyricsCardAlign.start,
    this.textOpacity = 1.0,
    this.textWeight = 500,
    this.lineGap = LyricsCardLineGap.normal,
    this.showTranslation = false,
    this.fontFamily,
    this.coverColor,
    this.palette,
    this.keyLineIndex,
    this.onLineTap,
    this.placeholder,
    this.animationTimeMs,
  });

  final String title;
  final String artist;
  final String? artUri;
  final List<LyricsShareLine> lines;
  final LyricsCardBackground background;

  /// 封面背景的模糊强度。
  final LyricsCardBlur backgroundBlur;

  /// 景深背景的横向取景位置 0–1。
  final double depthFocus;

  final LyricsCardShape shape;

  /// 歌词文字大小倍率（无级）。
  final double textScale;

  final LyricsCardAlign align;

  /// 歌词文字透明度（0–1）。
  final double textOpacity;

  /// 歌词文字字重（FontWeight.value，300–900）。
  final int textWeight;

  /// 歌词行距档位。
  final LyricsCardLineGap lineGap;

  /// 是否显示译文。
  final bool showTranslation;

  /// 歌词自定义字体 family；null 时跟随应用当前字体。
  final String? fontFamily;

  /// 封面平均色，未提供 [palette] 时的取色种子。
  final Color? coverColor;

  /// 由封面聚类结果生成的动态配色；null 时按主题/封面平均色兜底。
  final LyricsCardPalette? palette;

  /// 重点句下标（[lines] 内）；null 时所有句同等显示。
  final int? keyLineIndex;

  /// 点击预览中某句歌词（用于切换重点句）；导出时不影响画面。
  final ValueChanged<int>? onLineTap;

  /// 未选择歌词时在预览卡片里显示的淡色提示。
  final String? placeholder;

  /// 实况动效的绝对歌曲时间（毫秒）；null 时完全走原有静态渲染（PNG 导出路径）。
  ///
  /// 非 null 时歌词行按 [LyricsShareLine.words] 的逐字时间戳做 AM 逐字扫光：
  /// 未唱的行暗态、正在唱的行逐字点亮、唱完恢复静态样式。
  final int? animationTimeMs;

  /// 短句用大字号，长句逐档收小，让选中的歌词尽量撑满卡片。
  static double fontSizeFor(List<LyricsShareLine> lines) {
    final length = lines.fold<int>(0, (sum, line) => sum + line.text.length);
    if (length <= 40) return 36;
    if (length <= 90) return 31;
    if (length <= 160) return 26;
    return 22;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final seed = palette?.seed ?? coverColor ?? scheme.primary;
    final autoDark =
        palette?.isDark ?? (relativeLuminance(seed) < 0.5);
    final bool darkByBackground = switch (background) {
      LyricsCardBackground.artwork ||
      LyricsCardBackground.depth ||
      LyricsCardBackground.dark ||
      LyricsCardBackground.shapes => true,
      LyricsCardBackground.light => false,
      LyricsCardBackground.color ||
      LyricsCardBackground.classic ||
      LyricsCardBackground.quiet => autoDark,
    };
    final usesDynamicPalette =
        background == LyricsCardBackground.color ||
        background == LyricsCardBackground.classic ||
        background == LyricsCardBackground.quiet;
    final effective = usesDynamicPalette && palette != null
        ? palette!
        : LyricsCardPalette.fallback(dark: darkByBackground, seed: seed);
    final cardDirection =
        lines
            .map((line) => strongTextDirection(line.text))
            .nonNulls
            .firstOrNull ??
        Directionality.of(context);
    return MediaQuery.withNoTextScaling(
      child: SizedBox(
        width: shape.width,
        height: shape.height,
        child: switch (background) {
          LyricsCardBackground.classic => _buildClassic(
            context,
            theme,
            effective,
            cardDirection,
          ),
          LyricsCardBackground.depth => _buildDepth(
            context,
            theme,
            effective,
            cardDirection,
          ),
          LyricsCardBackground.quiet => _buildQuiet(
            context,
            theme,
            effective,
            cardDirection,
          ),
          _ => _buildPanel(context, theme, effective, cardDirection),
        },
      ),
    );
  }

  /// 原有底部玻璃卡片版式（封面模糊、取色、深色、浅色、多边形）。
  Widget _buildPanel(
    BuildContext context,
    ThemeData theme,
    LyricsCardPalette colors,
    TextDirection cardDirection,
  ) {
    final light =
        background == LyricsCardBackground.light ||
        (background == LyricsCardBackground.color && !colors.isDark);
    final foreground = colors.onBackground;
    final secondary = colors.onBackgroundVariant;
    final accent = colors.accent;
    final song = _song(
      theme.colorScheme,
      foreground,
      secondary,
      cover: shape == LyricsCardShape.story ? 52.0 : 44.0,
    );
    final brand = ShareCardBrand(foreground: foreground, light: light);
    final side = align == LyricsCardAlign.center
        ? Alignment.center
        : AlignmentDirectional.centerStart.resolve(cardDirection);
    return Stack(
      fit: StackFit.expand,
      children: [
        ShareCardBackdrop(
          background: background,
          backgroundBlur: backgroundBlur,
          artUri: artUri,
          coverColor: coverColor,
          palette: colors,
        ),
        if (shape != LyricsCardShape.story)
          Padding(
            padding: EdgeInsets.all(
              shape == LyricsCardShape.wide ? 22 : 26,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: song),
                    if (shape == LyricsCardShape.wide) ...[
                      const SizedBox(width: 12),
                      brand,
                    ],
                  ],
                ),
                const SizedBox(height: 14),
                Expanded(
                  child: Align(
                    alignment: side,
                    child: _quote(
                      context,
                      foreground: foreground,
                      secondary: secondary,
                      accent: accent,
                      cardDirection: cardDirection,
                      width:
                          shape.width -
                          (shape == LyricsCardShape.wide ? 44 : 52),
                      alignment: side,
                    ),
                  ),
                ),
                if (shape == LyricsCardShape.square) ...[
                  const SizedBox(height: 12),
                  Align(alignment: side, child: brand),
                ],
              ],
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 40, 28, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Spacer(),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(22),
                  decoration: BoxDecoration(
                    color: foreground.withValues(
                      alpha: light ? 0.06 : 0.12,
                    ),
                    borderRadius: BorderRadius.circular(28),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      song,
                      const SizedBox(height: 22),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 380),
                        child: _quote(
                          context,
                          foreground: foreground,
                          secondary: secondary,
                          accent: accent,
                          cardDirection: cardDirection,
                          width: shape.width - 100,
                          alignment: align == LyricsCardAlign.center
                              ? Alignment.topCenter
                              : AlignmentDirectional.topStart.resolve(
                                  cardDirection,
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                Center(child: brand),
              ],
            ),
          ),
      ],
    );
  }

  /// 经典模板：顶部封面溶入背景，下方歌名/歌手与歌词。
  Widget _buildClassic(
    BuildContext context,
    ThemeData theme,
    LyricsCardPalette colors,
    TextDirection cardDirection,
  ) {
    final foreground = colors.onBackground;
    final secondary = colors.onBackgroundVariant;
    final accent = colors.accent;
    final brand = ShareCardBrand(foreground: foreground, light: !colors.isDark);
    final side = align == LyricsCardAlign.center
        ? Alignment.center
        : AlignmentDirectional.centerStart.resolve(cardDirection);
    if (shape == LyricsCardShape.wide) {
      const coverWidth = 196.0;
      return Stack(
        fit: StackFit.expand,
        children: [
          ShareCardBackdrop(
            background: background,
            palette: colors,
            coverColor: coverColor,
          ),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: coverWidth,
            child: _coverImage(
              backgroundColor: colors.container,
              iconColor: foreground.withValues(alpha: 0.55),
            ),
          ),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: coverWidth + 44,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      colors.background.withValues(alpha: 0),
                      colors.background,
                    ],
                    stops: const [0.68, 1],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(coverWidth - 20, 20, 22, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _titleBlock(theme, foreground, secondary, titleSize: 20),
                const SizedBox(height: 8),
                Expanded(
                  child: Align(
                    alignment: side,
                    child: _quote(
                      context,
                      foreground: foreground,
                      secondary: secondary,
                      accent: accent,
                      cardDirection: cardDirection,
                      width: shape.width - coverWidth - 22 + 20,
                      alignment: side,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Align(alignment: side, child: brand),
              ],
            ),
          ),
        ],
      );
    }
    final coverHeight = shape.height * (shape == LyricsCardShape.story ? 0.48 : 0.44);
    final fade = coverHeight * 0.5;
    return Stack(
      fit: StackFit.expand,
      children: [
        ShareCardBackdrop(
          background: background,
          palette: colors,
          coverColor: coverColor,
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: coverHeight,
          child: _coverImage(
            backgroundColor: colors.container,
            iconColor: foreground.withValues(alpha: 0.55),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: coverHeight - fade,
          height: fade,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    colors.background.withValues(alpha: 0),
                    colors.background,
                  ],
                ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 0, 28, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: coverHeight * 0.68),
              _titleBlock(
                theme,
                foreground,
                secondary,
                titleSize: shape == LyricsCardShape.story ? 25 : 21,
              ),
              const SizedBox(height: 12),
              Expanded(
                child: Align(
                  alignment: side,
                  child: _quote(
                    context,
                    foreground: foreground,
                    secondary: secondary,
                    accent: accent,
                    cardDirection: cardDirection,
                    width: shape.width - 56,
                    alignment: side,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Align(alignment: side, child: brand),
            ],
          ),
        ),
      ],
    );
  }

  /// 景深模板：封面铺满并按取景位置裁切，上清下柔。
  Widget _buildDepth(
    BuildContext context,
    ThemeData theme,
    LyricsCardPalette colors,
    TextDirection cardDirection,
  ) {
    final foreground = Colors.white;
    final secondary = Colors.white.withValues(alpha: 0.72);
    final accent = colors.accent;
    final brand = ShareCardBrand(foreground: foreground, light: false);
    final side = align == LyricsCardAlign.center
        ? Alignment.center
        : AlignmentDirectional.centerStart.resolve(cardDirection);
    final compact = shape != LyricsCardShape.story;
    final pad = shape == LyricsCardShape.wide ? 20.0 : (compact ? 22.0 : 28.0);
    final song = _song(
      theme.colorScheme,
      foreground,
      secondary,
      cover: compact ? 36.0 : 48.0,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        _DepthBackdrop(
          artUri: artUri,
          focus: LyricsCardStyle.normalizeDepthFocus(depthFocus),
          blur: backgroundBlur,
          fallbackColor: colors.container,
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            pad,
            compact ? 18 : 34,
            pad,
            compact ? 16 : 26,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              song,
              const SizedBox(height: 10),
              Expanded(
                child: Align(
                  alignment: compact ? side : Alignment.bottomLeft,
                  child: _quote(
                    context,
                    foreground: foreground,
                    secondary: secondary,
                    accent: accent,
                    cardDirection: cardDirection,
                    width: shape.width - pad * 2,
                    alignment: compact ? side : Alignment.bottomLeft,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Align(alignment: side, child: brand),
            ],
          ),
        ),
      ],
    );
  }

  /// 留白模板：纸感背景、左上封面、右侧竖排歌名（宽幅为横排）。
  Widget _buildQuiet(
    BuildContext context,
    ThemeData theme,
    LyricsCardPalette colors,
    TextDirection cardDirection,
  ) {
    final foreground = colors.onBackground;
    final secondary = colors.onBackgroundVariant;
    final accent = colors.accent;
    final brand = ShareCardBrand(foreground: foreground, light: !colors.isDark);
    final side = align == LyricsCardAlign.center
        ? Alignment.center
        : AlignmentDirectional.centerStart.resolve(cardDirection);
    if (shape == LyricsCardShape.wide) {
      return Stack(
        fit: StackFit.expand,
        children: [
          ShareCardBackdrop(
            background: background,
            palette: colors,
            coverColor: coverColor,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox.square(
                  dimension: 92,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: _coverImage(
                      backgroundColor: colors.container,
                      iconColor: foreground.withValues(alpha: 0.55),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _titleBlock(theme, foreground, secondary, titleSize: 20),
                      const SizedBox(height: 8),
                      Expanded(
                        child: Align(
                          alignment: side,
                          child: _quote(
                            context,
                            foreground: foreground,
                            secondary: secondary,
                            accent: accent,
                            cardDirection: cardDirection,
                            width: shape.width - 44 - 92 - 16,
                            alignment: side,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Align(alignment: side, child: brand),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }
    final coverSize = shape == LyricsCardShape.story ? 104.0 : 82.0;
    final headerHeight = coverSize * (shape == LyricsCardShape.story ? 1.72 : 1.6);
    return Stack(
      fit: StackFit.expand,
      children: [
        ShareCardBackdrop(
          background: background,
          palette: colors,
          coverColor: coverColor,
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(28, 26, 24, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: headerHeight,
                child: Stack(
                  children: [
                    Positioned(
                      left: 0,
                      top: 0,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox.square(
                          dimension: coverSize,
                          child: _coverImage(
                            backgroundColor: colors.container,
                            iconColor: foreground.withValues(alpha: 0.55),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 0,
                      top: 2,
                      height: headerHeight - 4,
                      width: 74,
                      child: _VerticalTitle(
                        title: title,
                        artist: artist,
                        foreground: foreground,
                        secondary: secondary,
                        titleSize: shape == LyricsCardShape.story ? 19 : 16,
                        artistSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: Align(
                  alignment: side,
                  child: _quote(
                    context,
                    foreground: foreground,
                    secondary: secondary,
                    accent: accent,
                    cardDirection: cardDirection,
                    width: shape.width - 52,
                    alignment: side,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Align(alignment: side, child: brand),
            ],
          ),
        ),
      ],
    );
  }

  Widget _coverImage({
    required Color backgroundColor,
    required Color iconColor,
  }) => PlayerArtworkImage(
    artworkUri: artUri,
    highResolution: true,
    isFill: true,
    fit: BoxFit.cover,
    backgroundColor: backgroundColor,
    iconColor: iconColor,
  );

  /// 封面 + 歌名 + 歌手。
  Widget _song(
    ColorScheme scheme,
    Color foreground,
    Color secondary, {
    required double cover,
  }) {
    return Row(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: SizedBox.square(
            dimension: cover,
            child: PlayerArtworkImage(
              artworkUri: artUri,
              highResolution: false,
              isFill: true,
              iconSize: 24,
              backgroundColor: foreground.withValues(alpha: 0.14),
              iconColor: foreground.withValues(alpha: 0.75),
            ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: foreground,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (artist.isNotEmpty)
                Text(
                  artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: secondary, fontSize: 13),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _titleBlock(
    ThemeData theme,
    Color foreground,
    Color secondary, {
    double titleSize = 23,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: foreground,
            fontSize: titleSize,
            height: 1.18,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (artist.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: secondary, fontSize: 13.5),
          ),
        ],
      ],
    );
  }

  /// 选中的歌词，宽度为 [width]，放不下时二分逐级缩小字号再整体缩放。
  Widget _quote(
    BuildContext context, {
    required Color foreground,
    required Color secondary,
    required Color accent,
    required TextDirection cardDirection,
    required double width,
    required Alignment alignment,
  }) {
    final wanted =
        fontSizeFor(lines) * LyricsCardStyle.normalizeTextScale(textScale);
    final textAlign = align == LyricsCardAlign.center ? TextAlign.center : null;
    final opacity = textOpacity.clamp(0.0, 1.0);
    final weight = ((textWeight / 100).round() * 100).clamp(100, 900);
    final heightFactor = switch (lineGap) {
      LyricsCardLineGap.tight => 1.08,
      LyricsCardLineGap.normal => 1.22,
      LyricsCardLineGap.loose => 1.44,
    };
    final groupSpacing = switch (lineGap) {
      LyricsCardLineGap.tight => 2.0,
      LyricsCardLineGap.normal => 6.0,
      LyricsCardLineGap.loose => 12.0,
    };
    final keyIndex =
        keyLineIndex != null &&
            keyLineIndex! >= 0 &&
            keyLineIndex! < lines.length
        ? keyLineIndex
        : null;
    final base = DefaultTextStyle.of(context).style;

    TextStyle styleFor(int index, double size, {required bool translation}) {
      final isKey = !translation && index == keyIndex;
      final emphasized = keyIndex != null && index != keyIndex;
      final lineWeight = translation
          ? 400
          : (isKey ? (weight + 100).clamp(100, 900) : weight);
      final lineSize = translation
          ? size * 0.64
          : (isKey ? size * 1.06 : size);
      final color = translation
          ? secondary
          : (isKey ? accent : foreground);
      final alpha =
          color.a *
          opacity *
          (translation ? 0.94 : 1.0) *
          (emphasized ? 0.52 : 1.0);
      return TextStyle(
        color: color.withValues(alpha: alpha),
        fontSize: lineSize,
        height: heightFactor,
        fontWeight: FontWeight(lineWeight),
        // 应用主题的 M3E 强调排版自带固定 wght/opsz 字轴，合并时会压过 fontWeight；
        // 这里显式写入与所选字重一致的 wght，并去掉继承的固定字轴。
        fontVariations: [FontVariation('wght', lineWeight.toDouble())],
        fontFamily: fontFamily,
        letterSpacing: translation ? 0 : -0.2,
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final directions = [
          for (final line in lines)
            strongTextDirection(line.text) ?? cardDirection,
        ];
        final widthPainter = TextPainter();
        final heightPainter = TextPainter();

        List<String> wrapped(
          String text,
          TextStyle style,
          TextDirection direction,
        ) {
          if (text.isEmpty) return const [];
          if (direction == TextDirection.rtl) {
            return text.split(RegExp(r'\r\n|\r|\n'));
          }
          final merged = base.merge(style);
          final visual = wrapLyrics(text, width, (candidate) {
            widthPainter
              ..text = TextSpan(text: candidate, style: merged)
              ..textDirection = direction
              ..textAlign = TextAlign.left
              ..layout();
            return widthPainter.width;
          });
          return visual.isEmpty ? [text] : visual;
        }

        void disposePainters() {
          widthPainter.dispose();
          heightPainter.dispose();
        }

        double textHeight(
          String text,
          TextStyle style,
          TextDirection direction,
        ) {
          final visual = wrapped(text, style, direction);
          if (visual.isEmpty) return 0;
          heightPainter
            ..text = TextSpan(
              text: visual.join('\n'),
              style: base.merge(style),
            )
            ..textDirection = direction
            ..layout(maxWidth: width);
          return heightPainter.height;
        }

        double heightAt(double size) {
          var height = 0.0;
          for (var i = 0; i < lines.length; i++) {
            final direction = directions[i];
            final originalStyle = styleFor(i, size, translation: false);
            height += textHeight(lines[i].text, originalStyle, direction);
            final translation = lines[i].translation;
            if (showTranslation && translation != null) {
              final tDir =
                  strongTextDirection(translation) ?? cardDirection;
              final tStyle = styleFor(i, size, translation: true);
              height += 2 + textHeight(translation, tStyle, tDir);
            }
            height += groupSpacing;
          }
          return height;
        }

        try {
          final keyBuffer = StringBuffer()
            ..write(width.toStringAsFixed(2))
            ..write('|')
            ..write(
              constraints.maxHeight.isFinite
                  ? constraints.maxHeight.toStringAsFixed(2)
                  : 'inf',
            )
            ..write('|')
            ..write(wanted)
            ..write('|')
            ..write(weight)
            ..write('|')
            ..write(heightFactor)
            ..write('|')
            ..write(groupSpacing)
            ..write('|')
            ..write(showTranslation)
            ..write('|')
            ..write(keyIndex ?? '-')
            ..write('|')
            ..write(fontFamily ?? '')
            ..write('|')
            ..write(base.hashCode);
          for (final line in lines) {
            keyBuffer
              ..write('|')
              ..write(line.text)
              ..write('\u0001')
              ..write(line.translation ?? '');
          }
          final layoutKey = keyBuffer.toString();
          final cache = _quoteLayoutCache;
          final cacheHit = lines.isNotEmpty && cache.key == layoutKey;

          final rawSteps = (wanted - wanted * 0.5).ceil();
          final maxSteps = rawSteps > 0 ? rawSteps : 0;
          var fontSize = wanted;
          if (lines.isNotEmpty &&
              !cacheHit &&
              maxSteps > 0 &&
              heightAt(wanted) > constraints.maxHeight) {
            var low = 1;
            var high = maxSteps;
            while (low < high) {
              final mid = (low + high) >> 1;
              if (heightAt(wanted - mid) <= constraints.maxHeight) {
                high = mid;
              } else {
                low = mid + 1;
              }
            }
            fontSize = wanted - low;
          }
          if (cacheHit) {
            fontSize = cache.fontSize;
          } else if (lines.isNotEmpty) {
            cache
              ..key = layoutKey
              ..fontSize = fontSize
              ..mainRows.clear()
              ..translationRows.clear();
          }

          if (lines.isEmpty) {
            return FittedBox(
              fit: BoxFit.scaleDown,
              alignment: alignment,
              child: SizedBox(
                width: width,
                child: Text(
                  placeholder ?? '',
                  textAlign: textAlign,
                  textDirection: cardDirection,
                  style: TextStyle(
                    color: foreground.withValues(alpha: 0.4),
                    fontSize: 20,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            );
          }

          final children = <Widget>[];
          for (var i = 0; i < lines.length; i++) {
            final line = lines[i];
            final direction = directions[i];
            final originalStyle = styleFor(i, fontSize, translation: false);
            List<String> visualOriginal;
            if (cacheHit && cache.mainRows.containsKey(i)) {
              visualOriginal = cache.mainRows[i]!;
            } else {
              visualOriginal = wrapped(line.text, originalStyle, direction);
              cache.mainRows[i] = visualOriginal;
            }
            final Widget lineText;
            if (animationTimeMs == null) {
              lineText = Text(
                visualOriginal.isEmpty ? line.text : visualOriginal.join('\n'),
                textAlign: textAlign,
                textDirection: direction,
                style: originalStyle,
              );
            } else {
              lineText = LyricsShareSweepLine(
                line: line,
                rows: visualOriginal.isEmpty ? [line.text] : visualOriginal,
                style: originalStyle,
                textAlign: textAlign,
                textDirection: direction,
                width: width,
                timeMs: animationTimeMs!,
              );
            }
            final group = <Widget>[lineText];
            final translation = line.translation;
            if (showTranslation && translation != null) {
              final tDir = strongTextDirection(translation) ?? cardDirection;
              final tStyle = styleFor(i, fontSize, translation: true);
              List<String> visualTranslation;
              if (cacheHit && cache.translationRows.containsKey(i)) {
                visualTranslation = cache.translationRows[i]!;
              } else {
                visualTranslation = wrapped(translation, tStyle, tDir);
                cache.translationRows[i] = visualTranslation;
              }
              group.add(const SizedBox(height: 2));
              group.add(
                Text(
                  visualTranslation.isEmpty
                      ? translation
                      : visualTranslation.join('\n'),
                  textAlign: textAlign,
                  textDirection: tDir,
                  style: tStyle,
                ),
              );
            }
            final content = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: group,
            );
            children.add(
              Padding(
                padding: EdgeInsets.only(bottom: groupSpacing),
                child: onLineTap == null
                    ? content
                    : GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onLineTap!(i),
                        child: content,
                      ),
              ),
            );
          }
          return FittedBox(
            fit: BoxFit.scaleDown,
            alignment: alignment,
            child: SizedBox(
              width: width,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          );
        } finally {
          disposePainters();
        }
      },
    );
  }
}

/// 卡片底部的品牌胶囊。
class ShareCardBrand extends StatelessWidget {
  const ShareCardBrand({
    super.key,
    required this.foreground,
    required this.light,
  });

  final Color foreground;

  /// 卡片是否使用浅色背景。
  final bool light;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsetsDirectional.fromSTEB(6, 6, 14, 6),
    decoration: ShapeDecoration(
      color: foreground.withValues(alpha: light ? 0.06 : 0.14),
      shape: const StadiumBorder(),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ShareCardAppIcon(size: 26, fallbackColor: foreground),
        const SizedBox(width: 8),
        Text(
          'MD3Music',
          style: TextStyle(
            color: foreground,
            fontSize: 13,
            fontWeight: FontWeight.w500,
            letterSpacing: 0.1,
          ),
        ),
      ],
    ),
  );
}

/// 卡片背景：沉浸封面模糊、封面动态取色、经典、景深、留白、深色、浅色、多边形。
class ShareCardBackdrop extends StatelessWidget {
  const ShareCardBackdrop({
    super.key,
    required this.background,
    this.backgroundBlur = LyricsCardBlur.mid,
    this.artUri,
    this.coverColor,
    this.palette,
  });

  final LyricsCardBackground background;

  /// [LyricsCardBackground.artwork] 的模糊强度。
  final LyricsCardBlur backgroundBlur;

  /// [LyricsCardBackground.artwork] 使用的模糊封面。
  final String? artUri;

  /// 未提供 [palette] 时的封面平均色兜底。
  final Color? coverColor;

  /// 封面动态配色。
  final LyricsCardPalette? palette;

  static const double _farSigma = 40;

  static double _nearSigma(LyricsCardBlur blur) => switch (blur) {
    LyricsCardBlur.light => 6,
    LyricsCardBlur.mid => 14,
    LyricsCardBlur.heavy => 24,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors =
        palette ??
        LyricsCardPalette.fallback(
          dark: background != LyricsCardBackground.light,
          seed: coverColor ?? scheme.primary,
        );
    switch (background) {
      case LyricsCardBackground.artwork:
        return _ImmersiveBackdrop(
          artUri: artUri,
          nearSigma: _nearSigma(backgroundBlur),
          fallbackColor: colors.container,
          iconColor: Colors.white24,
        );
      case LyricsCardBackground.color:
        return Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [colors.gradientStart, colors.gradientEnd],
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.7, -0.82),
                  radius: 1.35,
                  colors: [
                    colors.glow.withValues(alpha: colors.isDark ? 0.32 : 0.38),
                    colors.glow.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ],
        );
      case LyricsCardBackground.classic:
      case LyricsCardBackground.quiet:
        return ColoredBox(color: colors.background);
      case LyricsCardBackground.depth:
        return ColoredBox(color: colors.container);
      case LyricsCardBackground.dark:
        return const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF26262B), Color(0xFF0B0B0D)],
            ),
          ),
        );
      case LyricsCardBackground.light:
        return const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFFFFFFFF), Color(0xFFEDE9E1)],
            ),
          ),
        );
      case LyricsCardBackground.shapes:
        return Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color.lerp(scheme.primary, Colors.black, 0.35)!,
                    Color.lerp(scheme.tertiary, Colors.black, 0.72)!,
                  ],
                ),
              ),
            ),
            ShareCardShapes(
              foreground: Colors.white,
              accent: Color.lerp(scheme.tertiary, Colors.white, 0.55)!,
            ),
          ],
        );
    }
  }
}

/// 沉浸封面：底层全幅重度模糊补满，上层方形轻模糊封面上下渐隐。
class _ImmersiveBackdrop extends StatelessWidget {
  const _ImmersiveBackdrop({
    required this.artUri,
    required this.nearSigma,
    required this.fallbackColor,
    required this.iconColor,
  });

  final String? artUri;
  final double nearSigma;
  final Color fallbackColor;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    final hasArt = artUri != null && artUri!.isNotEmpty;
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: const Color(0xFF1B1B1F)),
          if (hasArt) ...[
            ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: ShareCardBackdrop._farSigma,
                sigmaY: ShareCardBackdrop._farSigma,
                tileMode: TileMode.clamp,
              ),
              child: Transform.scale(
                scale: 1.25,
                child: PlayerArtworkImage(
                  artworkUri: artUri,
                  highResolution: true,
                  isFill: true,
                  fit: BoxFit.cover,
                  backgroundColor: fallbackColor,
                  iconColor: iconColor,
                ),
              ),
            ),
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final w = constraints.maxWidth;
                  final h = constraints.maxHeight;
                  final near = w;
                  final y0 = h > near ? (h - near) / 2 : 0.0;
                  final fade = math.min(h * 0.2, near * 0.45);
                  // 遮罩覆盖整张卡片，而不是只包住方形盒：ShaderMask 的
                  // 着色器只在 maskRect 内生效，而 ImageFiltered 的模糊输出
                  // 会溢出子组件盒子约 3σ；只包盒子会让盒外的模糊带不受遮罩
                  // 直接盖在底层上，在方形盒上下沿露出两条未渐隐的横缝。
                  // stops 按整卡高度归一化：盒外透明 → 可见区上下渐入/渐出
                  // → 盒外透明，两端精确归零。
                  final visibleTop = math.max(0.0, y0);
                  final visibleBottom = math.min(h, y0 + near);
                  final stops = <double>[
                    0.0,
                    visibleTop / h,
                    (visibleTop + fade) / h,
                    (visibleBottom - fade) / h,
                    visibleBottom / h,
                    1.0,
                  ];
                  return IgnorePointer(
                    child: ShaderMask(
                      key: const ValueKey<String>(
                        'lyrics_share_backdrop_mask',
                      ),
                      blendMode: BlendMode.dstIn,
                      shaderCallback: (rect) => LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: const [
                          Color(0x00000000),
                          Color(0x00000000),
                          Color(0xFF000000),
                          Color(0xFF000000),
                          Color(0x00000000),
                          Color(0x00000000),
                        ],
                        stops: stops,
                      ).createShader(rect),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Positioned(
                            left: 0,
                            top: y0,
                            width: w,
                            height: near,
                            child: ImageFiltered(
                              imageFilter: ImageFilter.blur(
                                sigmaX: nearSigma,
                                sigmaY: nearSigma,
                                tileMode: TileMode.clamp,
                              ),
                              child: PlayerArtworkImage(
                                artworkUri: artUri,
                                highResolution: true,
                                isFill: true,
                                fit: BoxFit.cover,
                                backgroundColor: fallbackColor,
                                iconColor: iconColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
          const ColoredBox(color: Color(0x3D000000)),
        ],
      ),
    );
  }
}

/// 景深封面背景：清晰封面 → 中层模糊 → 底部重度模糊。
class _DepthBackdrop extends StatelessWidget {
  const _DepthBackdrop({
    required this.artUri,
    required this.focus,
    required this.blur,
    required this.fallbackColor,
  });

  final String? artUri;
  final double focus;
  final LyricsCardBlur blur;
  final Color fallbackColor;

  double get _farSigma => switch (blur) {
    LyricsCardBlur.light => 18,
    LyricsCardBlur.mid => 30,
    LyricsCardBlur.heavy => 44,
  };

  @override
  Widget build(BuildContext context) {
    final hasArt = artUri != null && artUri!.isNotEmpty;
    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final h = constraints.maxHeight;
          final side = math.max(w, h) * 1.1;
          final left = -(side - w) * (1 - focus.clamp(0.0, 1.0));
          final top = -(side - h) / 2;
          Widget cover({double? sigma}) {
            final Widget image = hasArt
                ? PlayerArtworkImage(
                    artworkUri: artUri,
                    highResolution: true,
                    isFill: true,
                    fit: BoxFit.cover,
                    backgroundColor: fallbackColor,
                    iconColor: Colors.white24,
                  )
                : ColoredBox(color: fallbackColor);
            if (sigma == null) return image;
            return ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: sigma,
                sigmaY: sigma,
                // 与仓库其它模糊一致用 clamp：mirror 会在图层边缘形成
                // 镜像缝，Impeller 下也有精度问题。
                tileMode: TileMode.clamp,
              ),
              child: image,
            );
          }

          Widget layer(double? sigma, List<double> stops, List<double> alphas) {
            final child = Positioned(
              left: left,
              top: top,
              width: side,
              height: side,
              child: cover(sigma: sigma),
            );
            if (stops.isEmpty) return child;
            return Positioned.fill(
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (rect) => LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    for (final a in alphas) Colors.black.withValues(alpha: a),
                  ],
                  stops: stops,
                ).createShader(rect),
                child: Stack(
                  fit: StackFit.expand,
                  children: [child],
                ),
              ),
            );
          }

          return Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: fallbackColor),
              layer(_farSigma, const [], const []),
              layer(
                _farSigma / 3,
                const [0, 0.55, 0.78, 1],
                const [1, 1, 0, 0],
              ),
              layer(
                null,
                const [0, 0.32, 0.55, 1],
                const [1, 1, 0, 0],
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0x33000000),
                      Color(0x14000000),
                      Color(0x99000000),
                    ],
                    stops: [0, 0.45, 1],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 竖排歌名 + 歌手（留白模板使用），空间不足时整体等比缩小。
class _VerticalTitle extends StatelessWidget {
  const _VerticalTitle({
    required this.title,
    required this.artist,
    required this.foreground,
    required this.secondary,
    required this.titleSize,
    required this.artistSize,
  });

  final String title;
  final String artist;
  final Color foreground;
  final Color secondary;
  final double titleSize;
  final double artistSize;

  Widget _column(String text, Color color, double size, double factor) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final rune in text.runes)
          Text(
            String.fromCharCode(rune),
            style: TextStyle(
              color: color,
              fontSize: size,
              height: factor,
              fontWeight: FontWeight.w500,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.topRight,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            _column(title, foreground, titleSize, 1.14),
          if (artist.isNotEmpty) ...[
            if (title.isNotEmpty) const SizedBox(width: 6),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _column(artist, secondary, artistSize, 1.12),
            ),
          ],
        ],
      ),
    );
  }
}

/// 首个强方向字符的方向；数字、符号、空白返回 null，由调用方决定默认方向。
TextDirection? strongTextDirection(String text) {
  for (final rune in text.runes) {
    if (rune < 0x80) {
      if ((rune | 0x20) >= 0x61 && (rune | 0x20) <= 0x7A) {
        return TextDirection.ltr;
      }
      continue;
    }
    if (rune >= 0x0590 && rune <= 0x08FF) return TextDirection.rtl;
    if ((rune >= 0xFB1D && rune <= 0xFDFF) ||
        (rune >= 0xFE70 && rune <= 0xFEFF)) {
      return TextDirection.rtl;
    }
    if ((rune >= 0x00C0 && rune <= 0x02AF) ||
        (rune >= 0x0370 && rune <= 0x058F) ||
        (rune >= 0x0900 && rune <= 0x1FFF) ||
        (rune >= 0x2E80 && rune <= 0x9FFF) ||
        (rune >= 0xAC00 && rune <= 0xD7AF)) {
      return TextDirection.ltr;
    }
  }
  return null;
}

/// 以首个强方向字符判断行内文字方向；无明显方向字符默认 LTR。
TextDirection lyricsTextDirection(String text) =>
    strongTextDirection(text) ?? TextDirection.ltr;