import 'dart:math' show max, min;
import 'dart:ui' as ui;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../../core/glass/glass_mode.dart';
import '../../../core/glass/glass_style.dart';

/// 视频浮层专用「液态玻璃面板」：毛玻璃透视频 + prism 边缘光学装饰。
///
/// prism 玻璃的背景捕获走 picture 重放（`picture.toImageSync`），视频是
/// `TextureLayer` 捕不到；曾尝试 `ui.ImageFilter.shader` 直接采样合成器
/// backdrop（shaders/liquid_glass_refraction.frag，prism 视觉配方的完整
/// 移植），**Windows 的 Impeller 是 OpenGL 后端，其实测 backdrop 采样输出
/// 为空（纯黑）** —— 折射/色散的背景位移采样在该后端不可用（Android 的
/// Vulkan/GLES 后端待真机验证，shader 文件保留，验证通过后可按平台启用）。
///
/// 因此本组件采用确定可行的组合：
/// 1. `BackdropFilter` 高斯模糊 —— 合成器级滤镜，能真实模糊视频纹理（方案 A）；
/// 2. [_GlassOpticsPainter] 在模糊面上绘制 prism 的边缘光学装饰 —— rim 高光
///    带（顶部/底部，normal.y 主导）、暗线轮廓、色散彩边，公式对齐
///    prism 的 shader 段，纯几何绘制不依赖背景采样；
/// 3. 暗色 scrim 保证白色前景在任意视频画面上可读。
///
/// 玻璃样式参数取 [glassPillStyleOf]（档位/自定义参数联动），叠加视频场景
/// 调优（[_tunedStyleOf]：bevel/haze/dispersion/rim 的场景下限）。
///
/// 面板贴视频区边缘时 blur 会把视频区之外的页面背景（浅色主题下偏白）混进
/// 边缘，因此不加亮色描边（真机反馈「四边白线」）。
///
/// 只在玻璃分支使用；非玻璃由调用方保留原 Material 实现（逐像素回落）。
class VideoFrostGlass extends StatelessWidget {
  const VideoFrostGlass({
    super.key,
    required this.child,
    this.borderRadius = BorderRadius.zero,
    this.sigma = 18,
    this.padding,
  });

  final Widget child;

  /// 面板圆角；正圆传 `BorderRadius.circular(side / 2)`。
  final BorderRadius borderRadius;

  /// 高斯模糊半径（真实视频帧的毛玻璃底）。
  final double sigma;

  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final prism.LiquidGlassStyle style = _tunedStyleOf(context);
    return ClipRRect(
      // 先裁剪再 blur：把滤镜效果限制在面板形状内，否则 blur 会沿矩形边缘
      // 向外扩散，圆角外露出一圈「只有模糊没有底色」的视频。
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.clamp,
        ),
        child: CustomPaint(
          foregroundPainter: _GlassOpticsPainter(
            radius: borderRadius.topLeft.x,
            style: style,
          ),
          child: Container(
            // 暗色 scrim：压在视频上保证白色前景可读。模糊层已自带视频的
            // 明暗纹理，tint 不需要很重。
            color: Colors.black.withValues(alpha: 0.35),
            padding: padding,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 视频浮层的玻璃样式：档位参数([glassPillStyleOf]) + 视频场景调优。
///
/// pill 的默认参数是为「高对比页面内容」调的（列表文字/图片边缘放大折射的
/// 可见度）；视频画面是低频内容（大面积均匀色块），同样的参数下边缘光学
/// 几乎不可见（强制位移实验与真机对照确认）。调优不推翻档位 —— 在档位值
/// 之上保证视频场景的光学下限：
/// - rim ≥ 0.5：深色档 0.35 在暗色视频上高光带不可见；
/// - dispersion ≥ 0.3：pill 默认 0（无色散），彩边是玻璃「折射感」的主要
///   提示；
/// - bevel ≥ 28：rim 高光带更宽（毛玻璃底上细带会糊掉）。
/// 自定义档拖动的参数照常生效（取 max 只抬场景下限）。
prism.LiquidGlassStyle _tunedStyleOf(BuildContext context) {
  final prism.LiquidGlassStyle style = glassPillStyleOf(context);
  return prism.LiquidGlassStyle(
    tint: style.tint,
    contrast: style.contrast,
    blur: style.blur,
    haze: style.haze,
    hazeBlur: style.hazeBlur,
    refraction: style.refraction,
    bevel: max(style.bevel, 28),
    saturation: style.saturation,
    brightness: style.brightness,
    rim: max(style.rim, 0.5),
    rimWidth: style.rimWidth,
    rimTail: style.rimTail,
    rimFocus: style.rimFocus,
    rimAdded: style.rimAdded,
    endShade: style.endShade,
    dispersion: max(style.dispersion, 0.3),
    rimBlur: style.rimBlur,
    hairline: style.hairline,
    hairlineSide: style.hairlineSide,
  );
}

/// 毛玻璃面板上的 prism 边缘光学装饰（纯几何绘制，不采样背景）。
///
/// 复刻 prism shader 的三段边缘视觉（CPU 渐变近似，公式口径一致）：
/// - **rim 高光带**：只在顶部与底部（prism 的 facing 由 normal.y 主导，侧面
///   不亮），从边缘向内 [LiquidGlassStyle.rimWidth]×2 衰减，强度取 rim；
/// - **暗线轮廓**：紧贴边缘的深色细线（prism 的 hairline 语义，深色档为 0
///   不画）；**不做亮色描边** —— 面板贴视频边时 blur 混入页面背景，亮线会
///   显成「四边白线」（真机反馈）；
/// - **色散彩边**：暗线内侧一圈红/蓝细带（dispersion 强度），近似 prism
///   的 R/B 分离。
class _GlassOpticsPainter extends CustomPainter {
  const _GlassOpticsPainter({required this.radius, required this.style});

  final double radius;
  final prism.LiquidGlassStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final double r = min(radius, min(size.width, size.height) / 2);
    final RRect rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(r),
    );

    // rim 高光带：顶部与底部各一条「向内衰减」的白色渐变，被面板圆角裁剪。
    // prism 的 rim 带 = 暗线之内 rimWidth 的 band + kRimTail 尾巴，这里取
    // 两者之和做带高，强度取 rim（0..1）。
    final double band = max(style.rimWidth + 4.5, 3.0);
    final double rim = style.rim.clamp(0.0, 1.0);
    if (rim > 0 && band > 0) {
      canvas.save();
      canvas.clipRRect(rrect);
      final Paint top = Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, 0),
          Offset(0, band),
          [
            Colors.white.withValues(alpha: 0.42 * rim),
            Colors.white.withValues(alpha: 0.0),
          ],
        );
      canvas.drawRect(Rect.fromLTWH(0, 0, size.width, band), top);
      final Paint bottom = Paint()
        ..shader = ui.Gradient.linear(
          Offset(0, size.height),
          Offset(0, size.height - band),
          [
            Colors.white.withValues(alpha: 0.30 * rim),
            Colors.white.withValues(alpha: 0.0),
          ],
        );
      canvas.drawRect(
        Rect.fromLTWH(0, size.height - band, size.width, band),
        bottom,
      );
      canvas.restore();
    }

    // 色散彩边：暗线内侧一圈红/蓝细带（R 折射多偏内、B 偏外，取两条错位
    // 描边近似），强度随 dispersion。
    final double dispersion = style.dispersion.clamp(0.0, 1.0);
    if (dispersion > 0) {
      final Paint red = Paint()
        ..color = const Color(0x33FF5A4D)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8;
      canvas.drawRRect(rrect.deflate(0.8), red);
      final Paint blue = Paint()
        ..color = const Color(0x334D9EFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8;
      canvas.drawRRect(rrect.deflate(1.8), blue);
    }

    // 暗线轮廓：紧贴边缘的深色细线（prism 的 hairline；深色档 0 → 不画，
    // 浅色档 0.35 → 淡暗描边）。画在装饰最外层。
    final double hairline = (style.hairlineSide ?? style.hairline) > 0
        ? style.hairline
        : 0.0;
    if (hairline > 0) {
      final Paint line = Paint()
        ..color = Colors.black.withValues(alpha: 0.45 * hairline)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0;
      canvas.drawRRect(rrect.deflate(0.5), line);
    }
  }

  @override
  bool shouldRepaint(_GlassOpticsPainter oldDelegate) =>
      oldDelegate.radius != radius || oldDelegate.style != style;
}

/// 视频上的独立液态玻璃圆钮（播放/暂停、±10s 这类单颗控件）。
///
/// 参数签名与 `GlassCircleButton` 对齐（onPressed / icon / side / iconColor /
/// iconSize / tooltip），调用方可在两种实现间直接切换。差别：
/// - 玻璃面是 [VideoFrostGlass]（毛玻璃透真实视频）而不是 prism 折射面板；
/// - 图标色默认白 —— 背景是亮度不可预测的视频画面，白色是视频浮层的既有
///   惯例（与调用方原黑底白字 Material 钮同理）。
class VideoFrostCircleButton extends StatelessWidget {
  const VideoFrostCircleButton({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.side,
    this.iconColor,
    this.iconSize,
    this.tooltip,
  });

  final VoidCallback? onPressed;
  final Widget icon;

  /// 正圆直径（dp）。
  final double side;

  /// 图标色；null 取白色（视频浮层惯例）。
  final Color? iconColor;

  final double? iconSize;

  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    final Color base = iconColor ?? Colors.white;
    // 禁用态只淡图标、不套 Opacity（同 GlassCircleButton 的结论）。
    final Color resolved = enabled ? base : base.withValues(alpha: 0.38);
    Widget button = prismThemed(
      context,
      prism.ElasticPress(
        // 禁用时不吃按压形变，避免「看着能点」。
        enabled: enabled,
        maxGrowth: 6,
        maxPull: 3,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: VideoFrostGlass(
            borderRadius: BorderRadius.circular(side / 2),
            // 小圆钮面积小，blur 调低一档。
            sigma: 12,
            child: SizedBox.square(
              dimension: side,
              child: Center(
                child: IconTheme.merge(
                  data: IconThemeData(color: resolved, size: iconSize),
                  child: icon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (tooltip != null) {
      button = Tooltip(message: tooltip!, child: button);
    }
    return button;
  }
}
