/// 歌词分享卡片的封面取色与对比度保障。
///
/// 参考 lyric-card-generator 的 OKLCH 色板思路：把封面聚类色转成 OKLab，
/// 选出主色/强调色与平均亮度，再按 CIELAB 色调生成背景、正文、副文字和
/// 强调色，确保文字在背景上的对比度达标。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:palette_generator/palette_generator.dart';

/// 卡片配色结果。
class LyricsCardPalette {
  const LyricsCardPalette({
    required this.isDark,
    required this.seed,
    required this.background,
    required this.onBackground,
    required this.onBackgroundVariant,
    required this.accent,
    required this.container,
    required this.gradientStart,
    required this.gradientEnd,
    required this.glow,
  });

  /// 是否使用深色底（按封面平均亮度自动判断）。
  final bool isDark;

  /// 主色种子（调试/派生用）。
  final Color seed;

  final Color background;
  final Color onBackground;
  final Color onBackgroundVariant;
  final Color accent;
  final Color container;
  final Color gradientStart;
  final Color gradientEnd;
  final Color glow;

  static const double _minBodyContrast = 4.5;
  static const double _targetBodyContrast = 7.0;
  static const double _minSecondaryContrast = 4.5;

  static final Map<int, LyricsCardPalette> _fallbackCache = {};

  /// 由主题色与明暗兜底构造，无封面或封面解析失败时使用。
  factory LyricsCardPalette.fallback({
    required bool dark,
    required Color seed,
  }) {
    final key = (seed.toARGB32() << 1) | (dark ? 1 : 0);
    return _fallbackCache.putIfAbsent(
      key,
      () => _fromHue(seed, dark: dark, chroma: 0.08),
    );
  }

  /// 从封面聚类结果生成配色；无有效色时返回 [fallback]。
  factory LyricsCardPalette.fromCover(
    PaletteGenerator palette, {
    required bool darkFallback,
    required Color fallbackSeed,
  }) {
    final swatches = <_Swatch>[
      for (final entry in palette.paletteColors)
        if (entry.population > 0)
          _Swatch(entry.color, entry.population.toDouble()),
    ];
    if (swatches.isEmpty) {
      return LyricsCardPalette.fallback(dark: darkFallback, seed: fallbackSeed);
    }
    final total = swatches.fold<double>(0, (sum, item) => sum + item.pop);
    swatches.sort((a, b) => b.pop.compareTo(a.pop));
    final base = swatches.first;
    final meanL = swatches.fold<double>(
          0,
          (sum, item) => sum + _okLch(item.color).l * item.pop,
        ) /
        total;
    final isDark = meanL < 0.5;

    // 强调色：有明显彩度、与主色拉开色相/明度距离，并兼顾面积。
    _Swatch? accent;
    var bestScore = 0.0;
    final baseOklch = _okLch(base.color);
    for (final item in swatches) {
      final lch = _okLch(item.color);
      if (lch.c < 0.025) continue;
      final share = item.pop / total;
      final hueGap = _hueDistance(lch.h, baseOklch.h) / 180;
      final lightGap = (lch.l - baseOklch.l).abs();
      final score = (lch.c * 2.2 + hueGap * 0.5 + lightGap * 0.4) *
          (0.45 + 0.55 * math.sqrt(share));
      if (score > bestScore) {
        bestScore = score;
        accent = item;
      }
    }
    final accentLch = accent == null ? null : _okLch(accent.color);
    // 封面偏灰时把彩度抬到不至于灰扑扑的下限。
    final chroma = math.max(
      accentLch?.c ?? baseOklch.c,
      0.06,
    ).clamp(0.06, 0.36).toDouble();
    final hue = (accentLch != null && accentLch.c >= 0.025)
        ? accentLch.h
        : baseOklch.h;
    return _fromHue(
      _colorFromOklch(hue, chroma, 0.6),
      dark: isDark,
      chroma: chroma,
      neutralHue: baseOklch.h,
    );
  }

  static LyricsCardPalette _fromHue(
    Color seed, {
    required bool dark,
    required double chroma,
    double? neutralHue,
  }) {
    final seedLch = _okLch(seed);
    final h = seedLch.c < 0.015 && neutralHue == null ? 250.0 : seedLch.h;
    final hNeutral = neutralHue ?? h;
    final c = chroma.clamp(0.04, 0.4).toDouble();

    Color tone(double hue, double maxC, double t) =>
        oklchToneColor(hue, maxC, t);

    final bgTone = dark ? 7.5 : 97.0;
    final bgC = dark ? 0.014 : 0.012;
    final background = tone(hNeutral, bgC, bgTone);

    // 正文先取高对比色调；若仍不足目标值，继续向黑白端点调整。
    Color bodyFor(Color bg, double startTone, double startC, double target) {
      final start = tone(hNeutral, startC, startTone);
      if (contrastRatio(start, bg) >= target) return start;
      final dir = dark ? 1.0 : -1.0;
      var t = startTone;
      var best = start;
      while (t <= 100 && t >= 0) {
        final candidate = tone(hNeutral, startC, t);
        if (contrastRatio(candidate, bg) >= target) return candidate;
        if (contrastRatio(candidate, bg) > contrastRatio(best, bg)) {
          best = candidate;
        }
        t += dir * 2;
      }
      final endpoint = dark ? Colors.white : const Color(0xFF000000);
      return contrastRatio(endpoint, bg) >= contrastRatio(best, bg)
          ? endpoint
          : best;
    }

    final onBackground = bodyFor(
      background,
      dark ? 92 : 12,
      dark ? 0.02 : 0.03,
      _targetBodyContrast,
    );
    var onBackgroundVariant = tone(
      hNeutral,
      dark ? 0.03 : 0.03,
      dark ? 76 : 36,
    );
    if (contrastRatio(onBackgroundVariant, background) <
        _minSecondaryContrast) {
      onBackgroundVariant = bodyFor(
        background,
        dark ? 82 : 28,
        0.025,
        _minSecondaryContrast,
      );
    }

    final container = tone(
      hNeutral,
      dark ? 0.045 : 0.035,
      dark ? 17 : 90,
    );

    // 强调色：从 72（深底）/ 38（浅底）出发，用 tone 步进保证 ≥ 4.5:1。
    final accentStartTone = dark ? 76.0 : 36.0;
    final accentC = math.min(c * 0.9, 0.18);
    var accent = tone(h, accentC, accentStartTone);
    if (contrastRatio(accent, background) < _minBodyContrast) {
      accent = bodyFor(background, accentStartTone, accentC, _minBodyContrast);
    }

    // 取色背景的渐变：深色走低亮度同色渐变，浅色走高明度纸感渐变。
    final gradStart = dark
        ? tone(h, math.min(c * 0.65, 0.16), 27)
        : tone(h, math.min(c * 0.35, 0.1), 94);
    final gradEnd = dark
        ? tone(h, math.min(c * 0.5, 0.12), 10)
        : tone(h, math.min(c * 0.25, 0.08), 83);
    final glow = tone(
      h + 42,
      math.min(c * 0.55, 0.14),
      dark ? 64 : 82,
    );

    return LyricsCardPalette(
      isDark: dark,
      seed: seed,
      background: background,
      onBackground: onBackground,
      onBackgroundVariant: onBackgroundVariant,
      accent: accent,
      container: container,
      gradientStart: gradStart,
      gradientEnd: gradEnd,
      glow: glow,
    );
  }
}

class _Swatch {
  const _Swatch(this.color, this.pop);

  final Color color;
  final double pop;
}

class _Oklch {
  const _Oklch(this.l, this.c, this.h);

  final double l;
  final double c;
  final double h;
}

double _toLinear(double channel) => channel <= 0.04045
    ? channel / 12.92
    : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();

double _toGamma(double channel) => channel <= 0.0031308
    ? 12.92 * channel
    : 1.055 * math.pow(channel, 1 / 2.4).toDouble() - 0.055;

/// sRGB 颜色 → OKLCH。
_Oklch _okLch(Color color) {
  final r = _toLinear(color.r);
  final g = _toLinear(color.g);
  final b = _toLinear(color.b);
  final l = math.pow(
        0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b,
        1 / 3,
      ).toDouble();
  final m = math.pow(
        0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b,
        1 / 3,
      ).toDouble();
  final s = math.pow(
        0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b,
        1 / 3,
      ).toDouble();
  final okL = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s;
  final okA = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s;
  final okB = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s;
  final c = math.sqrt(okA * okA + okB * okB);
  var h = math.atan2(okB, okA) * 180 / math.pi;
  if (h < 0) h += 360;
  return _Oklch(okL, c, h);
}

Color _oklchToColor(double l, double c, double h) {
  final rad = h * math.pi / 180;
  final a = c * math.cos(rad);
  final b = c * math.sin(rad);
  final l1 = math.pow(l + 0.3963377774 * a + 0.2158037573 * b, 3).toDouble();
  final m1 = math.pow(l - 0.1055613458 * a - 0.0638541728 * b, 3).toDouble();
  final s1 = math.pow(l - 0.0894841775 * a - 1.2914855480 * b, 3).toDouble();
  final r = 4.0767416621 * l1 - 3.3077115913 * m1 + 0.2309699292 * s1;
  final g = -1.2684380046 * l1 + 2.6097574011 * m1 - 0.3413193965 * s1;
  final bl = -0.0041960863 * l1 - 0.7034186147 * m1 + 1.7076147010 * s1;
  int channel(double v) =>
      (_toGamma(v.clamp(0.0, 1.0)) * 255).round().clamp(0, 255);
  return Color.fromARGB(255, channel(r), channel(g), channel(bl));
}

Color _colorFromOklch(double h, double c, double l) =>
    _oklchToColor(l.clamp(0.0, 1.0), c, h);

/// CIELAB 色调 T（0–100，等价 L*）对应 sRGB 颜色的近似 OKLCH 亮度，
/// 在给定色相/最大彩度下用二分找出 sRGB 色域内的最大彩度。
Color oklchToneColor(double hue, double maxChroma, double tone) {
  final t = tone.clamp(0.0, 100.0);
  final y = t > 8 ? math.pow((t + 16) / 116, 3).toDouble() : t / 903.3;
  final l = math.pow(y, 1 / 3).toDouble();
  var lo = 0.0;
  var hi = maxChroma;
  for (var i = 0; i < 24; i++) {
    final mid = (lo + hi) / 2;
    final rad = hue * math.pi / 180;
    final a = mid * math.cos(rad);
    final b = mid * math.sin(rad);
    final l1 =
        math.pow(l + 0.3963377774 * a + 0.2158037573 * b, 3).toDouble();
    final m1 =
        math.pow(l - 0.1055613458 * a - 0.0638541728 * b, 3).toDouble();
    final s1 =
        math.pow(l - 0.0894841775 * a - 1.2914855480 * b, 3).toDouble();
    final r = 4.0767416621 * l1 - 3.3077115913 * m1 + 0.2309699292 * s1;
    final g = -1.2684380046 * l1 + 2.6097574011 * m1 - 0.3413193965 * s1;
    final bl = -0.0041960863 * l1 - 0.7034186147 * m1 + 1.7076147010 * s1;
    const eps = 1e-4;
    if (r >= -eps &&
        r <= 1 + eps &&
        g >= -eps &&
        g <= 1 + eps &&
        bl >= -eps &&
        bl <= 1 + eps) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return _oklchToColor(l, lo, hue);
}

/// WCAG 相对亮度 0–1。
double relativeLuminance(Color color) =>
    0.2126 * _toLinear(color.r) +
    0.7152 * _toLinear(color.g) +
    0.0722 * _toLinear(color.b);

/// WCAG 对比度 1–21。
double contrastRatio(Color a, Color b) {
  final la = relativeLuminance(a);
  final lb = relativeLuminance(b);
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

double _hueDistance(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}