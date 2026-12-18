import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show Theme;
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../data/repositories/settings_repository.dart';
import 'glass_mode.dart';

/// 液态玻璃档位：标准 / 极致 / 自定义。
///
/// - [standard] / [ultra]：prism 库两档预设，与接入前行为一致；
/// - [custom]：用户自定义全部参数（[GlassStyleOverrides]），传给 prism 时
///   按「极致」处理 —— 自定义要在完整参数空间（含 haze / dispersion）上调，
///   库的标准档会剥离这两个参数，不应介入。
///
/// 持久化键仍是原来的质量键（'settings_liquid_glass_quality'），新增值
/// 'custom'；旧的两值读写天然兼容，无需迁移。
enum GlassTier { standard, ultra, custom }

/// prism 配色风格四选一。null = 跟随主题（prism 的 soft，与接入前一致）。
enum GlassColorStyle { soft, tinted, vivid, monochrome }

/// 玻璃底色来源：跟随主题（pill 工厂按明暗算）/ 用户自定义颜色。
enum GlassTintMode { followTheme, custom }

/// 各可调参数的合法范围（下限、上限）。
const Map<String, ({double min, double max})> kGlassParamRanges = {
  'saturation': (min: 0.5, max: 4.0),
  'brightness': (min: 0.7, max: 2.0),
  'contrast': (min: -1.0, max: 1.0),
  'blur': (min: 0.0, max: 30.0),
  'haze': (min: 0.0, max: 1.0),
  'hazeBlur': (min: 0.0, max: 40.0),
  'refraction': (min: -10.0, max: 100.0),
  'bevel': (min: 0.0, max: 40.0),
  'dispersion': (min: 0.0, max: 12.0),
  'rim': (min: 0.0, max: 1.0),
  'rimWidth': (min: 0.5, max: 3.0),
  'rimTail': (min: 0.0, max: 0.5),
  'rimFocus': (min: 0.0, max: 1.0),
  'rimAdded': (min: 0.0, max: 1.0),
  'endShade': (min: 0.0, max: 0.15),
  'rimBlur': (min: 0.0, max: 6.0),
  'hairline': (min: 0.0, max: 1.0),
  'hairlineSide': (min: 0.0, max: 1.0),
};

/// Color 通道（0..1 浮点）→ 序列化字节（0..255 整数）。
int _byte8(double channel) => (channel * 255).round().clamp(0, 255);

/// 液态玻璃自定义档的全量参数覆盖。
///
/// 所有字段为「显式覆盖值」：null 表示不覆盖，调用处回落 prism pill 预设。
/// 全空对象（[isEmpty]）与「极致」档视觉等价。持久化成一个 JSON 字符串键
/// （见 [encode] / [decode]），坏数据逐槽回落，不影响其余设置项。
@immutable
class GlassStyleOverrides {
  const GlassStyleOverrides({
    this.saturation,
    this.brightness,
    this.contrast,
    this.blur,
    this.haze,
    this.hazeBlur,
    this.refraction,
    this.bevel,
    this.dispersion,
    this.rim,
    this.rimWidth,
    this.rimTail,
    this.rimFocus,
    this.rimAdded,
    this.endShade,
    this.rimBlur,
    this.hairline,
    this.hairlineSide,
    this.colorStyle,
    this.tintMode = GlassTintMode.followTheme,
    this.tintColor,
  });

  final double? saturation;
  final double? brightness;
  final double? contrast;
  final double? blur;
  final double? haze;
  final double? hazeBlur;
  final double? refraction;
  final double? bevel;
  final double? dispersion;
  final double? rim;
  final double? rimWidth;
  final double? rimTail;
  final double? rimFocus;
  final double? rimAdded;
  final double? endShade;
  final double? rimBlur;
  final double? hairline;
  final double? hairlineSide;

  /// null = 跟随主题（soft）。
  final GlassColorStyle? colorStyle;

  final GlassTintMode tintMode;
  final Color? tintColor;

  /// 无任何显式覆盖（数值、风格、底色全是默认）。
  bool get isEmpty =>
      saturation == null &&
      brightness == null &&
      contrast == null &&
      blur == null &&
      haze == null &&
      hazeBlur == null &&
      refraction == null &&
      bevel == null &&
      dispersion == null &&
      rim == null &&
      rimWidth == null &&
      rimTail == null &&
      rimFocus == null &&
      rimAdded == null &&
      endShade == null &&
      rimBlur == null &&
      hairline == null &&
      hairlineSide == null &&
      colorStyle == null &&
      tintMode == GlassTintMode.followTheme &&
      tintColor == null;

  GlassStyleOverrides copyWith({
    double? saturation,
    double? brightness,
    double? contrast,
    double? blur,
    double? haze,
    double? hazeBlur,
    double? refraction,
    double? bevel,
    double? dispersion,
    double? rim,
    double? rimWidth,
    double? rimTail,
    double? rimFocus,
    double? rimAdded,
    double? endShade,
    double? rimBlur,
    double? hairline,
    double? hairlineSide,
    GlassColorStyle? colorStyle,
    GlassTintMode? tintMode,
    Color? tintColor,
    bool clearColorStyle = false,
  }) {
    double? clamped(String name, double? value) {
      if (value == null) return null;
      final range = kGlassParamRanges[name]!;
      if (value < range.min) return range.min;
      if (value > range.max) return range.max;
      return value;
    }

    return GlassStyleOverrides(
      saturation: clamped('saturation', saturation ?? this.saturation),
      brightness: clamped('brightness', brightness ?? this.brightness),
      contrast: clamped('contrast', contrast ?? this.contrast),
      blur: clamped('blur', blur ?? this.blur),
      haze: clamped('haze', haze ?? this.haze),
      hazeBlur: clamped('hazeBlur', hazeBlur ?? this.hazeBlur),
      refraction: clamped('refraction', refraction ?? this.refraction),
      bevel: clamped('bevel', bevel ?? this.bevel),
      dispersion: clamped('dispersion', dispersion ?? this.dispersion),
      rim: clamped('rim', rim ?? this.rim),
      rimWidth: clamped('rimWidth', rimWidth ?? this.rimWidth),
      rimTail: clamped('rimTail', rimTail ?? this.rimTail),
      rimFocus: clamped('rimFocus', rimFocus ?? this.rimFocus),
      rimAdded: clamped('rimAdded', rimAdded ?? this.rimAdded),
      endShade: clamped('endShade', endShade ?? this.endShade),
      rimBlur: clamped('rimBlur', rimBlur ?? this.rimBlur),
      hairline: clamped('hairline', hairline ?? this.hairline),
      hairlineSide: clamped('hairlineSide', hairlineSide ?? this.hairlineSide),
      colorStyle: clearColorStyle ? null : colorStyle ?? this.colorStyle,
      tintMode: tintMode ?? this.tintMode,
      tintColor: tintColor ?? this.tintColor,
    );
  }

  /// 序列化：只写非默认条目（全空 → '{}'）。
  String encode() {
    final entries = <String, dynamic>{};
    void put(String key, double? value) {
      if (value != null) entries[key] = value;
    }

    put('saturation', saturation);
    put('brightness', brightness);
    put('contrast', contrast);
    put('blur', blur);
    put('haze', haze);
    put('hazeBlur', hazeBlur);
    put('refraction', refraction);
    put('bevel', bevel);
    put('dispersion', dispersion);
    put('rim', rim);
    put('rimWidth', rimWidth);
    put('rimTail', rimTail);
    put('rimFocus', rimFocus);
    put('rimAdded', rimAdded);
    put('endShade', endShade);
    put('rimBlur', rimBlur);
    put('hairline', hairline);
    put('hairlineSide', hairlineSide);
    if (colorStyle != null) {
      entries['colorStyle'] = colorStyle!.name;
    }
    if (tintMode != GlassTintMode.followTheme) {
      entries['tintMode'] = tintMode.name;
    }
    if (tintColor != null) {
      entries
        ..['tintR'] = _byte8(tintColor!.r)
        ..['tintG'] = _byte8(tintColor!.g)
        ..['tintB'] = _byte8(tintColor!.b)
        ..['tintA'] = _byte8(tintColor!.a);
    }
    return jsonEncode(entries);
  }

  /// 反序列化：空串 / 坏 JSON / 未知键一律回落，全空返回默认对象。
  static GlassStyleOverrides decode(String? raw) {
    if (raw == null || raw.isEmpty) return const GlassStyleOverrides();
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const GlassStyleOverrides();
    }
    if (decoded is! Map) return const GlassStyleOverrides();
    final map = decoded.cast<String, Object?>();

    double? readNum(String key) {
      final value = map[key];
      if (value is num) return value.toDouble();
      return null;
    }

    GlassColorStyle? parseStyle(Object? name) {
      if (name is String) {
        for (final style in GlassColorStyle.values) {
          if (style.name == name) return style;
        }
      }
      return null;
    }

    final tintColor = map['tintR'] is num || map['tintG'] is num ||
            map['tintB'] is num || map['tintA'] is num
        ? Color.fromARGB(
            (readNum('tintA') ?? 255).clamp(0, 255).round(),
            (readNum('tintR') ?? 255).clamp(0, 255).round(),
            (readNum('tintG') ?? 255).clamp(0, 255).round(),
            (readNum('tintB') ?? 255).clamp(0, 255).round(),
          )
        : null;

    return GlassStyleOverrides()
        .copyWith(
          saturation: readNum('saturation'),
          brightness: readNum('brightness'),
          contrast: readNum('contrast'),
          blur: readNum('blur'),
          haze: readNum('haze'),
          hazeBlur: readNum('hazeBlur'),
          refraction: readNum('refraction'),
          bevel: readNum('bevel'),
          dispersion: readNum('dispersion'),
          rim: readNum('rim'),
          rimWidth: readNum('rimWidth'),
          rimTail: readNum('rimTail'),
          rimFocus: readNum('rimFocus'),
          rimAdded: readNum('rimAdded'),
          endShade: readNum('endShade'),
          rimBlur: readNum('rimBlur'),
          hairline: readNum('hairline'),
          hairlineSide: readNum('hairlineSide'),
          colorStyle: parseStyle(map['colorStyle']),
          tintMode: map['tintMode'] == 'custom'
              ? GlassTintMode.custom
              : GlassTintMode.followTheme,
          tintColor: tintColor,
        )
        // 以默认对象起链：入参为 null 即保留默认，不存在旧值残留在链上。
        ;
  }

  /// 生效底色：自定义模式且已选色时返回该色（alpha 钳制下限 0.12，防全透明），
  /// 否则返回 null —— 调用处回落 pill 预设底色（随主题明暗联动）。
  Color? resolvedTint() {
    if (tintMode != GlassTintMode.custom || tintColor == null) return null;
    final alpha = tintColor!.a;
    return tintColor!.withValues(alpha: alpha < 0.12 ? 0.12 : alpha);
  }

  @override
  bool operator ==(Object other) =>
      other is GlassStyleOverrides &&
      other.saturation == saturation &&
      other.brightness == brightness &&
      other.contrast == contrast &&
      other.blur == blur &&
      other.haze == haze &&
      other.hazeBlur == hazeBlur &&
      other.refraction == refraction &&
      other.bevel == bevel &&
      other.dispersion == dispersion &&
      other.rim == rim &&
      other.rimWidth == rimWidth &&
      other.rimTail == rimTail &&
      other.rimFocus == rimFocus &&
      other.rimAdded == rimAdded &&
      other.endShade == endShade &&
      other.rimBlur == rimBlur &&
      other.hairline == hairline &&
      other.hairlineSide == hairlineSide &&
      other.colorStyle == colorStyle &&
      other.tintMode == tintMode &&
      other.tintColor == tintColor;

  @override
  int get hashCode => Object.hash(
    saturation,
    brightness,
    contrast,
    blur,
    haze,
    hazeBlur,
    refraction,
    bevel,
    dispersion,
    rim,
    rimWidth,
    rimTail,
    rimFocus,
    rimAdded,
    endShade,
    rimBlur,
    hairline,
    hairlineSide,
    Object.hash(colorStyle, tintMode, tintColor),
  );
}

/// 液态玻璃自定义档参数：**唯一运行时真值**，默认无覆盖。
///
/// 由设置页子页写入；四个 prism 直接调用点经 [glassPillStyleOf] 读取。
/// 非自定义档时该值被忽略（不自动清空，切回自定义档原样恢复）。
final ValueNotifier<GlassStyleOverrides> kGlassStyleOverrides =
    ValueNotifier<GlassStyleOverrides>(const GlassStyleOverrides());

/// 液态玻璃档位的**唯一运行时真值**，默认标准档。
///
/// 与总开关同源（由设置页写入与冷启动载入写入）；`app.dart` 的宿主层通过
/// ValueListenableBuilder 订阅它，切换时即时重建玻璃宿主层。
final ValueNotifier<GlassTier> kGlassTier =
    ValueNotifier<GlassTier>(GlassTier.standard);

/// 持久化字符串 → 档位（未知值回落标准档；含旧 'ultra' 值，向前兼容）。
GlassTier parseGlassTier(String? raw) => switch (raw) {
  'ultra' => GlassTier.ultra,
  'custom' => GlassTier.custom,
  _ => GlassTier.standard,
};

/// 档位 → 持久化字符串。
String glassTierKeyOf(GlassTier tier) => switch (tier) {
  GlassTier.ultra => 'ultra',
  GlassTier.custom => 'custom',
  GlassTier.standard => 'standard',
};

/// 写入档位：运行时真值 + 持久化（玻璃关闭时也记住，下次开启沿用）。
Future<void> applyGlassTier(GlassTier tier, SettingsRepository repo) async {
  kGlassTier.value = tier;
  await repo.setLiquidGlassQuality(glassTierKeyOf(tier));
}

/// 写入自定义档覆盖：运行时真值 + 持久化（玻璃关闭时也记住）。
Future<void> applyGlassStyleOverrides(
  GlassStyleOverrides overrides,
  SettingsRepository repo,
) async {
  kGlassStyleOverrides.value = overrides;
  await repo.setLiquidGlassStyleOverrides(overrides.encode());
}

/// 当前玻璃面板应使用的 prism 样式：
///
/// - 弹层子树（[GlassPopupStandardScope] 内）：恒返回标准档样式，极致 /
///   自定义档只作用于常驻界面；
/// - 标准 / 极致档：直接返回 prism pill 预设（与接入前完全一致）；
/// - 自定义档：以 pill 为底，仅叠加用户显式设置的槽位（未设的回落 pill），
///   底色与配色风格随主题种子 / 莫奈取色联动（未设风格时走 soft）。
prism.LiquidGlassStyle glassPillStyleOf(BuildContext context) {
  if (GlassPopupStandardScope.maybeOf(context)) {
    return _standardizedPopupStyle(
      prism.LiquidGlassStyle.pill(prismColorSchemeFrom(context)),
    );
  }
  if (kGlassTier.value != GlassTier.custom) {
    return prism.LiquidGlassStyle.pill(prismColorSchemeFrom(context));
  }
  final overrides = kGlassStyleOverrides.value;
  final base = prism.LiquidGlassStyle.pill(
    overrides.colorStyle == null
        ? prismColorSchemeFrom(context)
        : prism.ColorScheme.fromSeed(
            seedColor: Theme.of(context).colorScheme.primary,
            brightness: Theme.of(context).colorScheme.brightness,
            style: _prismColorStyleOf(overrides.colorStyle!),
          ),
  );
  return prism.LiquidGlassStyle(
    tint: overrides.resolvedTint() ?? base.tint,
    contrast: overrides.contrast ?? base.contrast,
    blur: overrides.blur ?? base.blur,
    haze: overrides.haze ?? base.haze,
    hazeBlur: overrides.hazeBlur ?? base.hazeBlur,
    refraction: overrides.refraction ?? base.refraction,
    bevel: overrides.bevel ?? base.bevel,
    saturation: overrides.saturation ?? base.saturation,
    brightness: overrides.brightness ?? base.brightness,
    rim: overrides.rim ?? base.rim,
    rimWidth: overrides.rimWidth ?? base.rimWidth,
    rimTail: overrides.rimTail ?? base.rimTail,
    rimFocus: overrides.rimFocus ?? base.rimFocus,
    rimAdded: overrides.rimAdded ?? base.rimAdded,
    endShade: overrides.endShade ?? base.endShade,
    dispersion: overrides.dispersion ?? base.dispersion,
    rimBlur: overrides.rimBlur ?? base.rimBlur,
    hairline: overrides.hairline ?? base.hairline,
    hairlineSide: overrides.hairlineSide ?? base.hairlineSide,
  );
}

/// 弹层子树标记：命中后 [glassPillStyleOf] 一律返回标准档样式。
///
/// 由三个玻璃弹层入口的路由（glass_sheet / glass_dialog / glass_dropdown）
/// 挂在弹层内容子树上，让「极致 / 自定义」档只作用于常驻界面，弹层恒为
/// 标准档 —— 弹层高频且大面积弹出，极致档的雾面/色散开销大、观感不稳。
class GlassPopupStandardScope extends InheritedWidget {
  const GlassPopupStandardScope({super.key, required super.child});

  static bool maybeOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<GlassPopupStandardScope>() !=
      null;

  // 标记随弹层路由生灭，子树内没有动态翻转需求，不需要因它重建。
  @override
  bool updateShouldNotify(GlassPopupStandardScope oldWidget) => false;
}

/// 复刻 prism 0.1.2 私有 `LiquidGlassStyle._standard`（其宿主捕获在
/// `liquid_glass_capture.dart` 的 `_gather` 里对每个面板做同样变换）：
/// 剥离雾面（haze）与色散（dispersion）。
///
/// 已剥离的样式再被宿主变换一次是恒等（haze == 0 && dispersion == 0 时
/// 库内原样返回），因此弹层把标准档样式**预先**传入后，宿主无论按哪一档
/// 捕获，渲染结果都与标准档逐像素一致 —— 这就是嵌套 `LiquidGlassScope`
/// 做不到的：quality 只在宿主读一次，嵌套 scope 改变不了宿主捕获。
/// prism 升级时需回来核对该私有行为（同 glass_wide_row 抄 prism 私有
/// 常量的既有先例）。
prism.LiquidGlassStyle _standardizedPopupStyle(prism.LiquidGlassStyle style) {
  if (style.haze == 0 && style.dispersion == 0) return style;
  return prism.LiquidGlassStyle(
    tint: style.tint,
    contrast: style.contrast,
    blur: style.haze > 0 ? style.hazeBlur : style.blur,
    refraction: style.refraction,
    bevel: style.bevel,
    saturation: style.saturation,
    brightness: style.brightness,
    rim: style.rim,
    rimWidth: style.rimWidth,
    rimTail: style.rimTail,
    rimFocus: style.rimFocus,
    rimAdded: style.rimAdded,
    endShade: style.endShade,
    rimBlur: style.rimBlur,
    hairline: style.hairline,
    hairlineSide: style.hairlineSide,
  );
}

prism.ColorStyle _prismColorStyleOf(GlassColorStyle style) => switch (style) {
  GlassColorStyle.soft => prism.ColorStyle.soft,
  GlassColorStyle.tinted => prism.ColorStyle.tinted,
  GlassColorStyle.vivid => prism.ColorStyle.vivid,
  GlassColorStyle.monochrome => prism.ColorStyle.monochrome,
};