/// 歌词行级文字颜色规则（纯函数，不依赖任何 widget）。
///
/// 两件事集中在这里，避免渲染层与设置演示卡各算一遍而口径漂移：
/// 1. [resolveActiveLineColorValue]：当前行「已播色」怎么来
///    （自定义歌词文字色 > 动态取色混色 > 无）；
/// 2. [lineColorOverrideValue]：某一行该不该用「已播色」
///    （当前行恒用；上方行由独立开关决定）。
library;

import 'dart:math' as math;

import 'package:flutter/painting.dart';

/// 当前行「已播色」的最小明度。
///
/// 深色背景下封面提取色可能过暗导致不可读，混色后统一把明度抬到该下限
/// （只抬明度、保留色相与饱和度，视觉上仍是封面色调的浅色）。
const double kActiveLyricMinLightness = 0.78;

/// 解析当前行「已播色」ARGB 值；null 表示回退主题默认歌词色。
///
/// 优先级（与改造前 `AppleLyricsView.build` 完全一致）：
/// 1. [customTextColor] 非空 → 直接使用（用户显式指定，压过一切）；
/// 2. [useDynamicColor] 且 [accentColor] 非空 → 白色与封面色按 [mixRatio]
///    线性混色，再把明度抬到 ≥ [kActiveLyricMinLightness]；
/// 3. 其余情况 → null（渲染层用 `LyricLayout.textColorValue`）。
///
/// [mixRatio] 非有限值按 0 处理，并夹到 [0, 1]。
int? resolveActiveLineColorValue({
  required bool useDynamicColor,
  required Color? accentColor,
  required Color? customTextColor,
  required double mixRatio,
}) {
  if (customTextColor != null) return customTextColor.toARGB32();
  if (!useDynamicColor || accentColor == null) return null;
  final double ratio = mixRatio.isFinite ? mixRatio.clamp(0.0, 1.0) : 0.0;
  final Color mixed = Color.lerp(const Color(0xFFFFFFFF), accentColor, ratio)!;
  final HSLColor hsl = HSLColor.fromColor(mixed);
  return hsl
      .withLightness(math.max(hsl.lightness, kActiveLyricMinLightness))
      .toColor()
      .toARGB32();
}

/// 深色背景（M3E 播放页深色主题）的「已播色」：保留封面的色相与饱和度，只把
/// 亮度抬到可读，不与白混色——比 [resolveActiveLineColorValue] 浓得多。
///
/// 近灰封面没有色相可强调，抬到接近白色，避免唱过的字反而发灰。
Color activeLineColorOnDark(Color accentColor) {
  HSLColor hsl = HSLColor.fromColor(accentColor.withValues(alpha: 1));
  final bool neutral = hsl.saturation < 0.10;
  hsl = hsl.withLightness(
    math.max(hsl.lightness, neutral ? 0.88 : kVividLyricMinLightness),
  );
  while (hsl.lightness < 0.98 &&
      hsl.toColor().computeLuminance() < kVividLyricMinLuminance) {
    hsl = hsl.withLightness(math.min(1, hsl.lightness + 0.02));
  }
  return hsl.toColor();
}

/// [activeLineColorOnDark] 的最小明度与最小相对亮度。蓝 / 紫等低亮度色相靠
/// 后者继续提亮，在流光深色档上保持 4.5:1 左右的对比度。
const double kVividLyricMinLightness = 0.60;
const double kVividLyricMinLuminance = 0.32;

/// 浅色背景下封面取色的最大明度（深色档 [kActiveLyricMinLightness] 的镜像）。
const double kActiveLyricMaxLightnessOnLight = 0.32;

/// 浅色背景下封面取色的最大相对亮度：对流光浅色档（明度 ≥0.80 的粉彩）
/// 仍有 4.5:1 左右的对比度。黄 / 绿等高亮度色相会因此压得更暗。
const double kActiveLyricMaxLuminanceOnLight = 0.10;

/// 浅色背景（M3E 播放页浅色主题）的「已播色」：封面色压暗到可读。
///
/// 不走 [resolveActiveLineColorValue] 的「与白混色」口径——浅底上混白会看不清，
/// 混黑则在默认比例下几乎看不出封面色。因此这里直接保留色相与饱和度、只压明度。
Color activeLineColorOnLight(Color accentColor) {
  HSLColor hsl = HSLColor.fromColor(accentColor.withValues(alpha: 1));
  hsl = hsl.withLightness(
    math.min(hsl.lightness, kActiveLyricMaxLightnessOnLight),
  );
  while (hsl.lightness > 0.02 &&
      hsl.toColor().computeLuminance() > kActiveLyricMaxLuminanceOnLight) {
    hsl = hsl.withLightness(hsl.lightness - 0.02);
  }
  return hsl.toColor();
}

/// 浅色背景下「渐变赋色 / 背景增透」的光前沿颜色。
///
/// 深色背景是「封面色过曝成白」；白字在浅底上看不清，因此浅色镜像为
/// 「鲜明的中间调 → 压暗的已播色」，本函数给出前者。
Color gradientAccentOnLight(Color accentColor) {
  final HSLColor hsl = HSLColor.fromColor(accentColor.withValues(alpha: 1));
  // 近灰封面不凭空造出色相
  final double saturation = hsl.saturation < 0.10
      ? hsl.saturation
      : math.min(1.0, hsl.saturation + 0.18);
  return hsl
      .withSaturation(saturation)
      .withLightness(hsl.lightness.clamp(0.38, 0.52))
      .toColor();
}

/// 某一行当前该用的颜色覆盖值；null = 用主题默认歌词色。
///
/// - 当前行：[activeLineColorValue]（可能为 null，则回退默认色）；
/// - 上方行：[aboveLineColorValue]（调用方已在开关关闭时传 null）；
/// - 其余（当前行以下）：null。
///
/// 两个入参都为 null 时一律返回 null——没有「已播色」可用时保持默认色。
int? lineColorOverrideValue({
  required int? activeLineColorValue,
  required int? aboveLineColorValue,
  required bool isActive,
  required bool isAboveCurrent,
}) {
  if (isActive) return activeLineColorValue;
  if (isAboveCurrent) return aboveLineColorValue;
  return null;
}
