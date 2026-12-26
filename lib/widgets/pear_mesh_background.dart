import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:material_ui/material_ui.dart';

import '../core/utils/artwork_color_extractor.dart';
import 'flowing_background_style.dart';
import 'pear_mesh_background_uniforms.dart';

/// 梨形网格（Pear Wall 风格）背景的 shader 资产路径（与 `pubspec.yaml` 的
/// `shaders:` 段对齐）。
const String pearMeshShaderAsset = 'shaders/pear_mesh_background.frag';

/// 封面拼贴快照的长边像素上限。
///
/// 上游旋转拼贴画在 `outputWidth / 16`（默认 renderScale 0.25 再除 4）的小图上，
/// 经 6 pass Kawase + 4× 放大后只剩低频色块；256px 快照 + 一次引擎高斯足够等价。
const double kPearCollageLongSide = 256.0;

/// 快照高斯模糊 σ 相对短边的比例。
///
/// 上游壁纸默认 `behindLyricsProgress = 1` → `LYRICS_BLUR_SIGMA = 42.5` 输出像素
/// （1080 短边下 42.5 / 1080 ≈ 0.0394）。按比例折算与分辨率无关。
const double kPearBlurSigmaFraction = 42.5 / 1080.0;

/// 封面图片解码宽度上限（限制内存峰值，够模糊拼贴使用）。
const int kPearArtworkDecodeWidth = 512;

/// 封面 url → 解码后 `ui.Image` 的 LRU 缓存（进程级）。
///
/// - 只缓存成功结果；失败返回 null 不缓存（避免临时网络问题锁死）。
/// - 并发请求同一 url 复用同一 Future。
/// - 容量 [maximumEntries]（默认 4：当前 + 上一张交叉淡化 + 余量），淘汰即 `dispose`。
/// - 使用方（[FlowingBackground]）每拍通过 [peek] 现取图像、不长期持有引用，
///   因此被淘汰的旧图不会被误用。
class PearArtworkImageCache {
  PearArtworkImageCache({this.maximumEntries = 4, this.loader})
      : assert(maximumEntries > 0);

  /// 生产用全局实例。
  static final PearArtworkImageCache instance = PearArtworkImageCache();

  final int maximumEntries;

  /// 可注入取图 loader（null = 走 [loadPearArtworkImage]）。
  final Future<ui.Image?> Function(String url)? loader;

  final Map<String, ui.Image> _cache = <String, ui.Image>{};
  final Map<String, Future<ui.Image?>> _pending = <String, Future<ui.Image?>>{};
  int _loadCount = 0;

  /// 实际执行 loader（下载/解码）的次数（诊断/测试用）。
  int get loadCount => _loadCount;

  int get length => _cache.length;

  /// 仅查缓存（命中刷新 LRU 热度）；返回的图由本缓存持有并保证未 dispose。
  ui.Image? peek(String url) {
    final cached = _cache.remove(url);
    if (cached == null) return null;
    _cache[url] = cached;
    return cached;
  }

  /// 取 [url] 的图像；未命中时异步加载一次并缓存成功结果。
  Future<ui.Image?> imageFor(String url) {
    final cached = peek(url);
    if (cached != null) return Future<ui.Image?>.value(cached);
    final pending = _pending[url];
    if (pending != null) return pending;
    final request = _load(url);
    _pending[url] = request;
    request.whenComplete(() {
      if (identical(_pending[url], request)) _pending.remove(url);
    });
    return request;
  }

  Future<ui.Image?> _load(String url) async {
    if (url.isEmpty) return null;
    _loadCount++;
    try {
      final image = await (loader ?? loadPearArtworkImage)(url);
      if (image == null) return null;
      _remember(url, image);
      return image;
    } catch (_) {
      return null;
    }
  }

  void _remember(String url, ui.Image image) {
    final old = _cache.remove(url);
    if (old != null && !identical(old, image)) old.dispose();
    _cache[url] = image;
    while (_cache.length > maximumEntries) {
      final evicted = _cache.remove(_cache.keys.first);
      evicted?.dispose();
    }
  }

  /// 清空并释放全部图像（测试 / 全局缓存失效）。
  void clear() {
    for (final image in _cache.values) {
      image.dispose();
    }
    _cache.clear();
    _pending.clear();
  }
}

/// 默认取图：网络封面走 `DefaultCacheManager`（与 UI 封面共用磁盘缓存），
/// 本地封面复用 [ArtworkColorExtractor.loadArtworkBytes]；解码宽度上限
/// [kPearArtworkDecodeWidth]。
Future<ui.Image?> loadPearArtworkImage(String url) async {
  final Uint8List bytes;
  if (url.startsWith('http://') || url.startsWith('https://')) {
    final file = await DefaultCacheManager().getSingleFile(url);
    bytes = await file.readAsBytes();
  } else {
    final loaded = await ArtworkColorExtractor.loadArtworkBytes(url);
    if (loaded == null) return null;
    bytes = loaded;
  }
  if (bytes.isEmpty) return null;
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final ui.ImageDescriptor descriptor;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
  } catch (_) {
    buffer.dispose();
    rethrow;
  }
  ui.Codec? codec;
  try {
    final targetWidth =
        descriptor.width > kPearArtworkDecodeWidth ? kPearArtworkDecodeWidth : null;
    codec = await descriptor.instantiateCodec(targetWidth: targetWidth);
    final frame = await codec.getNextFrame();
    return frame.image;
  } finally {
    codec?.dispose();
    descriptor.dispose();
    buffer.dispose();
  }
}

/// 按画幅宽高比算拼贴快照像素尺寸（长边 = [longSide]）。
ui.Size pearCollageSnapshotSize(
  ui.Size viewLogical, {
  double longSide = kPearCollageLongSide,
}) {
  final w = viewLogical.width.isFinite && viewLogical.width > 0
      ? viewLogical.width
      : 1.0;
  final h = viewLogical.height.isFinite && viewLogical.height > 0
      ? viewLogical.height
      : 1.0;
  final scale = longSide / math.max(w, h);
  return ui.Size(
    math.max(1.0, (w * scale).roundToDouble()),
    math.max(1.0, (h * scale).roundToDouble()),
  );
}

/// 快照高斯模糊 σ（像素，按快照短边比例 × [scale]）。
///
/// [scale] 为相对基准的倍率（设置项「梨形网格模糊」）；非有限值回退
/// [kPearMeshDefaultBlurScale]，越界钳位到 [kPearMeshMinBlurScale] ~
/// [kPearMeshMaxBlurScale]。默认 1.0 仅供无设置上下文的单测/基准换算。
double pearBlurSigmaForSnapshot(ui.Size snapshotSize, {double scale = 1.0}) {
  final safeScale = scale.isFinite
      ? scale.clamp(kPearMeshMinBlurScale, kPearMeshMaxBlurScale).toDouble()
      : kPearMeshDefaultBlurScale;
  return kPearBlurSigmaFraction *
      math.min(snapshotSize.width, snapshotSize.height) *
      safeScale;
}

/// 图片坐标 (u,v)∈[0,1]²（左上原点）→ 快照像素坐标的仿射矩阵（列主序）。
///
/// 推导：图片空间 (u,v) → NDC `p=(2u−1, 1−2v)`（y 向上）→ 实例仿射变换
/// `p'=L·p+t` → 像素 `X=(p'.x+1)/2·W, Y=(1−p'.y)/2·H`。
void _writeImageToPixelAffine(
  PearInstanceTransform tr,
  ui.Size size,
  Float64List out,
) {
  final w = size.width;
  final h = size.height;
  final a = tr.l00 * w;
  final b = -tr.l01 * w;
  final c = (-tr.l00 + tr.l01 + tr.tx + 1.0) * w / 2.0;
  final d = -tr.l10 * h;
  final e = tr.l11 * h;
  final f = (1.0 + tr.l10 - tr.l11 - tr.ty) * h / 2.0;
  out[0] = a;
  out[1] = d;
  out[2] = 0;
  out[3] = 0;
  out[4] = b;
  out[5] = e;
  out[6] = 0;
  out[7] = 0;
  out[8] = 0;
  out[9] = 0;
  out[10] = 1;
  out[11] = 0;
  out[12] = c;
  out[13] = f;
  out[14] = 0;
  out[15] = 1;
}

/// 把「全屏铺满封面（交叉淡化）+ 3 个旋转缩放实例」画进拼贴快照。
///
/// 变换链逐项对齐上游 `rotation.vert`（见 [pearInstanceTransform]）。
/// 交叉淡化：先画上一张（不透明），再以 `transitionMix` 透明度的当前图覆盖
/// → 等效上游 `mix(previous, current, mix)`（同几何下源覆盖合成即线性混合）。
void paintPearCollage(
  ui.Canvas canvas,
  ui.Size snapshotSize, {
  required ui.Image current,
  ui.Image? previous,
  required double transitionMix,
  required double timeSeconds,
  required double pulseScale,
}) {
  final w = snapshotSize.width;
  final h = snapshotSize.height;
  final mix = transitionMix.isFinite ? transitionMix.clamp(0.0, 1.0) : 1.0;
  final bool hasPrev = previous != null && !identical(previous, current);
  final bool blending = hasPrev && mix < 1.0;

  // 复用的 Paint：避免每张快照在 3 个实例 × 2 张图循环里反复 new Paint()。
  final Paint opaquePaint = Paint()
    ..filterQuality = FilterQuality.low
    ..color = const Color(0xFFFFFFFF);
  final Paint? mixPaint = blending
      ? (Paint()
        ..filterQuality = FilterQuality.low
        ..color = Color.fromRGBO(255, 255, 255, mix))
      : null;
  final Paint currentPaint = mixPaint ?? opaquePaint;

  final fullRect = ui.Rect.fromLTWH(0, 0, w, h);

  // 1) 全屏铺满层（cover 裁切居中；上游 aArtworkFill 分支）。
  final currentSrc = pearCoverSourceRect(
    ui.Size(current.width.toDouble(), current.height.toDouble()),
    snapshotSize,
  );
  if (hasPrev) {
    final prevSrc = pearCoverSourceRect(
      ui.Size(previous.width.toDouble(), previous.height.toDouble()),
      snapshotSize,
    );
    canvas.drawImageRect(previous, prevSrc, fullRect, opaquePaint);
  }
  canvas.drawImageRect(current, currentSrc, fullRect, currentPaint);

  // 2) 3 个旋转/缩放实例（上游 rotation.vert 的 uInstance = 0/1/2）。
  final curW = current.width.toDouble();
  final curH = current.height.toDouble();
  final unitDst = const ui.Rect.fromLTWH(0, 0, 1, 1);
  final curSrcFull = ui.Rect.fromLTWH(0, 0, curW, curH);
  final Float64List affine = Float64List(16);
  for (var instance = 0; instance < 3; instance++) {
    final transform = pearInstanceTransform(
      instance: instance,
      timeSeconds: timeSeconds,
      size: snapshotSize,
      pulseScale: pulseScale,
    );
    _writeImageToPixelAffine(transform, snapshotSize, affine);
    canvas.save();
    canvas.transform(affine);
    if (hasPrev) {
      final prevW = previous.width.toDouble();
      final prevH = previous.height.toDouble();
      canvas.drawImageRect(
        previous,
        ui.Rect.fromLTWH(0, 0, prevW, prevH),
        unitDst,
        opaquePaint,
      );
    }
    canvas.drawImageRect(
      current,
      curSrcFull,
      unitDst,
      currentPaint,
    );
    canvas.restore();
  }
}

/// 生成一拍梨形网格背景用的「模糊封面拼贴」快照（长边 [kPearCollageLongSide]）。
///
/// 流程：`PictureRecorder` 画旋转拼贴 → `toImageSync` 小图 → 引擎
/// `ImageFilter.blur(TileMode.clamp)` 再拍一张模糊图（口径同
/// `low_res_blur.dart`）→ 释放中间拼贴图。任一步失败返回 null（调用方回退经典流光）。
///
/// 返回的 `ui.Image` 归调用方所有：下一拍替换后再 `dispose()`。
ui.Image? buildPearMeshSnapshot({
  required ui.Size snapshotSize,
  required ui.Image current,
  ui.Image? previous,
  required double transitionMix,
  required double timeSeconds,
  required double pulseScale,
  double blurScale = kPearMeshDefaultBlurScale,
}) {
  final w = snapshotSize.width.round();
  final h = snapshotSize.height.round();
  if (w <= 0 || h <= 0) return null;
  final size = ui.Size(w.toDouble(), h.toDouble());
  ui.Picture? collagePicture;
  ui.Image? collage;
  ui.Picture? blurPicture;
  try {
    final rec = ui.PictureRecorder();
    paintPearCollage(
      ui.Canvas(rec),
      size,
      current: current,
      previous: previous,
      transitionMix: transitionMix,
      timeSeconds: timeSeconds,
      pulseScale: pulseScale,
    );
    collagePicture = rec.endRecording();
    collage = collagePicture.toImageSync(w, h);
    collagePicture.dispose();
    collagePicture = null;

    final sigma = pearBlurSigmaForSnapshot(size, scale: blurScale);
    final rec2 = ui.PictureRecorder();
    ui.Canvas(rec2).drawImage(
      collage,
      ui.Offset.zero,
      ui.Paint()
        ..filterQuality = FilterQuality.low
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: ui.TileMode.clamp,
        ),
    );
    blurPicture = rec2.endRecording();
    final blurred = blurPicture.toImageSync(w, h);
    blurPicture.dispose();
    blurPicture = null;
    return blurred;
  } catch (_) {
    blurPicture?.dispose();
    collagePicture?.dispose();
    return null;
  } finally {
    collage?.dispose();
  }
}

/// 梨形网格背景的绘制器：每拍写 9 个 uniform + 重绑 2 个采样器 + 一次全屏 drawRect。
class PearMeshShaderPainter extends CustomPainter {
  PearMeshShaderPainter({
    required this.shader,
    required this.backdropOf,
    required this.fieldOf,
    required this.timeOf,
    required this.scrimAlpha,
    required this.values,
    required this.uniformState,
    required Listenable repaint,
  }) : super(repaint: repaint) {
    _paint = Paint()..shader = shader;
  }

  final ui.FragmentShader shader;

  /// 取当前模糊拼贴快照（未就绪返回 null，此时 paint 跳过绘制，由外层回退）。
  final ui.Image? Function() backdropOf;

  /// 取当前位移场查找纹理（未就绪返回 null）。
  final ui.Image? Function() fieldOf;

  /// 取上游真实秒（已由 State 把 `_timeNotifier` 换算好）。
  final double Function() timeOf;

  final double scrimAlpha;
  final Float32List values;
  final PearMeshUniformState uniformState;

  late final Paint _paint;

  ui.Size? _cachedSize;
  ui.Rect? _cachedRect;

  @override
  void paint(ui.Canvas canvas, ui.Size size) {
    final backdrop = backdropOf();
    final field = fieldOf();
    if (backdrop == null || field == null) return;
    writePearMeshUniforms(
      values,
      size: size,
      timeSeconds: timeOf(),
      landscape: size.width > size.height,
      scrimAlpha: scrimAlpha,
      state: uniformState,
    );
    uniformState.flush(shader);
    shader.setImageSampler(0, backdrop, filterQuality: FilterQuality.low);
    shader.setImageSampler(1, field, filterQuality: FilterQuality.low);
    if (_cachedSize != size) {
      _cachedSize = size;
      _cachedRect = ui.Offset.zero & size;
    }
    canvas.drawRect(_cachedRect!, _paint);
  }

  @override
  bool shouldRepaint(covariant PearMeshShaderPainter oldDelegate) =>
      !identical(oldDelegate.shader, shader);
}