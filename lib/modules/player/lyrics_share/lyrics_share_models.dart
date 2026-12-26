/// 歌词分享卡片的样式模型与持久化。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum LyricsCardBackground {
  artwork,
  color,
  classic,
  depth,
  quiet,
  dark,
  light,
  shapes,
}

/// 封面背景的模糊程度（参考库的轻/中/重三档）。
enum LyricsCardBlur { light, mid, heavy }

/// 歌词行距档位。
enum LyricsCardLineGap { tight, normal, loose }

enum LyricsCardShape {
  story(360, 640, 3),
  square(360, 360, 3),
  wide(480, 270, 4);

  const LyricsCardShape(this.width, this.height, this.pixelRatio);

  final double width;
  final double height;
  final double pixelRatio;
}

enum LyricsCardAlign { start, center }

class LyricsCardStyle {
  const LyricsCardStyle({
    this.background = LyricsCardBackground.artwork,
    this.backgroundBlur = LyricsCardBlur.mid,
    this.depthFocus = defaultDepthFocus,
    this.shape = LyricsCardShape.story,
    this.textScale = defaultTextScale,
    this.align = LyricsCardAlign.start,
    this.opacity = defaultOpacity,
    this.fontWeight = defaultFontWeight,
    this.lineGap = LyricsCardLineGap.normal,
    this.showTranslation = false,
    this.fontPath,
  });

  static const String prefsKey = 'lyrics_share_card_style_v1';

  /// 歌词文字大小倍率范围与默认值（无级调节）。
  static const double minTextScale = 0.6;
  static const double maxTextScale = 1.6;
  static const double defaultTextScale = 1.0;

  /// 歌词文字透明度范围与默认值。
  static const double minOpacity = 0.2;
  static const double maxOpacity = 1.0;
  static const double defaultOpacity = 1.0;

  /// 景深取景横向位置，0 最左、0.5 居中、1 最右。
  static const double defaultDepthFocus = 0.5;

  /// 歌词字重范围（FontWeight.value）与默认值。
  static const int minFontWeight = 300;
  static const int maxFontWeight = 900;
  static const int defaultFontWeight = 500;

  final LyricsCardBackground background;

  /// 封面模糊强度（[LyricsCardBackground.artwork] 使用）。
  final LyricsCardBlur backgroundBlur;

  /// 景深取景位置 0–1（[LyricsCardBackground.depth] 使用）。
  final double depthFocus;

  final LyricsCardShape shape;

  /// 歌词文字大小倍率，[minTextScale]–[maxTextScale]。
  final double textScale;

  final LyricsCardAlign align;

  /// 歌词文字透明度，[minOpacity]–[maxOpacity]。
  final double opacity;

  /// 歌词文字字重（300–900，默认 500）。
  final int fontWeight;

  /// 行距档位。
  final LyricsCardLineGap lineGap;

  /// 是否在歌词下方显示译文。
  final bool showTranslation;

  /// 自定义字体文件路径；null 表示跟随应用字体。
  final String? fontPath;

  bool get hasCustomFont => fontPath != null && fontPath!.isNotEmpty;

  static double normalizeDepthFocus(double value) =>
      value.clamp(0.0, 1.0).toDouble();

  static double normalizeTextScale(double value) =>
      value.clamp(minTextScale, maxTextScale).toDouble();

  static double normalizeOpacity(double value) =>
      value.clamp(minOpacity, maxOpacity).toDouble();

  static int normalizeFontWeight(int value) =>
      ((value / 100).round() * 100).clamp(minFontWeight, maxFontWeight);

  LyricsCardStyle copyWith({
    LyricsCardBackground? background,
    LyricsCardBlur? backgroundBlur,
    double? depthFocus,
    LyricsCardShape? shape,
    double? textScale,
    LyricsCardAlign? align,
    double? opacity,
    int? fontWeight,
    LyricsCardLineGap? lineGap,
    bool? showTranslation,
    String? fontPath,
    bool clearFontPath = false,
  }) {
    final nextFontPath = clearFontPath ? null : (fontPath ?? this.fontPath);
    return LyricsCardStyle(
      background: background ?? this.background,
      backgroundBlur: backgroundBlur ?? this.backgroundBlur,
      depthFocus: normalizeDepthFocus(depthFocus ?? this.depthFocus),
      shape: shape ?? this.shape,
      textScale: normalizeTextScale(textScale ?? this.textScale),
      align: align ?? this.align,
      opacity: normalizeOpacity(opacity ?? this.opacity),
      fontWeight: normalizeFontWeight(fontWeight ?? this.fontWeight),
      lineGap: lineGap ?? this.lineGap,
      showTranslation: showTranslation ?? this.showTranslation,
      fontPath: nextFontPath != null && nextFontPath.isEmpty
          ? null
          : nextFontPath,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'background': background.name,
        'backgroundBlur': backgroundBlur.name,
        'depthFocus': depthFocus,
        'shape': shape.name,
        'textScale': textScale,
        'align': align.name,
        'opacity': opacity,
        'fontWeight': fontWeight,
        'lineGap': lineGap.name,
        'showTranslation': showTranslation,
        if (hasCustomFont) 'fontPath': fontPath,
      };

  static double? _parseDouble(Object? raw) {
    if (raw is num) return raw.toDouble();
    if (raw is String) return double.tryParse(raw);
    return null;
  }

  /// 旧版固定三档字号（small/auto/large）迁移到连续倍率。
  static double? _legacyTextScale(Object? raw) {
    if (raw is String) {
      switch (raw) {
        case 'small':
          return 0.82;
        case 'auto':
          return 1.0;
        case 'large':
          return 1.22;
      }
    }
    return _parseDouble(raw);
  }

  factory LyricsCardStyle.fromJson(Map<String, dynamic> json) {
    T pick<T extends Enum>(List<T> values, String key, T fallback) {
      final name = json[key];
      for (final value in values) {
        if (value.name == name) return value;
      }
      return fallback;
    }

    final rawScale = _parseDouble(json['textScale']);
    final textScale = rawScale != null
        ? normalizeTextScale(rawScale)
        : normalizeTextScale(
            _legacyTextScale(json['textSize']) ?? defaultTextScale,
          );
    final rawOpacity = json['opacity'];
    final opacity = rawOpacity is num
        ? normalizeOpacity(rawOpacity.toDouble())
        : rawOpacity is String
        ? normalizeOpacity(
            double.tryParse(rawOpacity) ?? defaultOpacity,
          )
        : defaultOpacity;
    final rawWeight = json['fontWeight'];
    final parsedWeight = rawWeight is num
        ? rawWeight.toInt()
        : rawWeight is String
        ? int.tryParse(rawWeight)
        : null;
    final rawFontPath = json['fontPath'];
    final fontPath = rawFontPath is String && rawFontPath.isNotEmpty
        ? rawFontPath
        : null;
    final rawDepthFocus = _parseDouble(json['depthFocus']);
    final showTranslation =
        json['showTranslation'] == true || json['showTranslation'] == 'true';

    return LyricsCardStyle(
      background: pick(
        LyricsCardBackground.values,
        'background',
        LyricsCardBackground.artwork,
      ),
      backgroundBlur: pick(
        LyricsCardBlur.values,
        'backgroundBlur',
        LyricsCardBlur.mid,
      ),
      depthFocus: rawDepthFocus == null
          ? defaultDepthFocus
          : normalizeDepthFocus(rawDepthFocus),
      shape: pick(LyricsCardShape.values, 'shape', LyricsCardShape.story),
      textScale: textScale,
      align: pick(LyricsCardAlign.values, 'align', LyricsCardAlign.start),
      opacity: opacity,
      fontWeight: parsedWeight == null
          ? defaultFontWeight
          : normalizeFontWeight(parsedWeight),
      lineGap: pick(
        LyricsCardLineGap.values,
        'lineGap',
        LyricsCardLineGap.normal,
      ),
      showTranslation: showTranslation,
      fontPath: fontPath,
    );
  }

  String encode() => jsonEncode(toJson());

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LyricsCardStyle &&
          background == other.background &&
          backgroundBlur == other.backgroundBlur &&
          depthFocus == other.depthFocus &&
          shape == other.shape &&
          textScale == other.textScale &&
          align == other.align &&
          opacity == other.opacity &&
          fontWeight == other.fontWeight &&
          lineGap == other.lineGap &&
          showTranslation == other.showTranslation &&
          fontPath == other.fontPath;

  @override
  int get hashCode => Object.hash(
        background,
        backgroundBlur,
        depthFocus,
        shape,
        textScale,
        align,
        opacity,
        fontWeight,
        lineGap,
        showTranslation,
        fontPath,
      );

  static LyricsCardStyle decode(String? raw) {
    if (raw == null || raw.isEmpty) return const LyricsCardStyle();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return LyricsCardStyle.fromJson(decoded);
      }
      if (decoded is Map) {
        return LyricsCardStyle.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
        );
      }
    } catch (_) {
      // 脏数据回退默认样式。
    }
    return const LyricsCardStyle();
  }

  static Future<LyricsCardStyle> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return decode(prefs.getString(prefsKey));
    } catch (_) {
      return const LyricsCardStyle();
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefsKey, encode());
    } catch (_) {
      // 样式记忆失败不影响导出。
    }
  }
}