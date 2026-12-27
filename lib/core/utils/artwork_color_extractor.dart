import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

import '../../data/models/song.dart';
import '../../data/repositories/song_match_repository.dart';
import '../services/local_artwork_cache.dart';
import '../services/media_store_service.dart';
import 'local_media_path.dart';

/// 取色用的封面地址：与画面上显示的封面（`PlayerArtworkImage`）同源。
///
/// MediaStore 扫描的歌曲 `artworkUri` 是 `content://…/audio/albumart/<专辑 id>`，
/// 指向的是图片而非音频，拿它解析不出内嵌封面；画面实际读的是歌曲文件，
/// 所以取色也改从歌曲文件取（`local://<路径>`）。单曲开启「使用在线封面」时
/// 用匹配到的在线封面。其余来源（网络、磁盘封面文件）原样返回。
String? colorArtworkUriFor(Song? song) {
  if (song == null) return null;
  final String uri = song.artworkUri ?? '';
  final bool embedded = uri.startsWith('local://');
  if (!embedded &&
      !uri.startsWith('content://') &&
      (uri.isNotEmpty || song.isOnline)) {
    return song.artworkUri;
  }
  final String? path = normalizeLocalMediaPath(embedded ? uri : song.localPath);
  if (path == null || path.contains('://')) return song.artworkUri;
  final SongMatchInfo? match = SongMatchRepository().get('local_$path');
  final String? online = match?.artworkUri;
  if (match != null &&
      match.isMatched &&
      match.preferOnlineCover &&
      online != null &&
      online.isNotEmpty) {
    return online;
  }
  return 'local://$path';
}

/// 封面取色：与安卓壁纸取色（Monet）同一套 Google 算法。
///
/// 图片缩到约 112×112 → [QuantizerCelebi] 聚成最多 128 色 → [Score] 按占比与
/// 鲜艳度评分。除此之外不做任何过滤或调色。
class ArtworkColorExtractor {
  ArtworkColorExtractor._();

  /// 取色结果缓存；加载失败不缓存，下次可重试。
  static final Map<String, List<ui.Color>> _cache = {};

  /// 进行中的取色：播放页、迷你播放器、流光背景等会同时请求同一封面。
  static final Map<String, Future<List<ui.Color>?>> _pending = {};

  /// 封面主色，用作配色种子；没有封面、加载失败或黑白封面返回 null。
  static Future<ui.Color?> extract(String? url) async {
    if (url == null || url.isEmpty) return null;
    final colors = await extractColors(url);
    return colors == null || colors.isEmpty ? null : colors.first;
  }

  /// 直接画在深色背景上的封面色（歌词、频谱、锁屏等）：取安卓默认配色
  /// （TonalSpot）的深色模式主色，即同色相、彩度 36、色调 80。
  static Future<ui.Color?> extractOnDark(String? url) async {
    final color = await extract(url);
    return color == null ? null : onDark(color);
  }

  /// 把种子色换成深色背景上可读的颜色，见 [extractOnDark]。
  static ui.Color onDark(ui.Color seed) {
    final hue = Hct.fromInt(seed.toARGB32()).hue;
    return ui.Color(Hct.from(hue, 36, 80).toInt());
  }

  /// 按评分排序的封面色（最多 4 个）。加载失败返回 null，黑白封面返回空列表。
  static Future<List<ui.Color>?> extractColors(String url) async {
    final cached = _cache[url];
    if (cached != null) return cached;
    return _pending[url] ??= () async {
      try {
        final bytes = await loadArtworkBytes(url);
        if (bytes == null || bytes.isEmpty) return null;
        final argb = await compute(_scorePixels, await _decodeScaled(bytes));
        return _cache[url] = [for (final c in argb) ui.Color(c)];
      } catch (_) {
        return null;
      } finally {
        _pending.remove(url);
      }
    }();
  }

  /// 按安卓的口径缩小解码（面积约 112×112），返回 RGBA 像素。
  static Future<Uint8List> _decodeScaled(Uint8List bytes) async {
    const int maxArea = 112 * 112;
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final codec = await ui.instantiateImageCodecWithSize(
      buffer,
      getTargetSize: (width, height) {
        final double scale = math.sqrt(maxArea / (width * height));
        if (scale >= 1) return const ui.TargetImageSize();
        return ui.TargetImageSize(
          width: math.max(1, (width * scale).round()),
          height: math.max(1, (height * scale).round()),
        );
      },
    );
    try {
      final image = (await codec.getNextFrame()).image;
      try {
        final data = await image.toByteData();
        return data!.buffer.asUint8List();
      } finally {
        image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  /// 读取封面字节；无法解析 / 文件不存在 / 无内嵌封面时返回 null。
  ///
  /// - `http(s)://`：与 UI 封面共用磁盘缓存，不重复下载；
  /// - `local://<路径>`、`content://`：音频文件内嵌封面；
  /// - `file://<路径>`：磁盘封面文件。
  ///
  /// 供梨形网格背景（[PearArtworkImageCache]）复用同一套本地封面取图口径。
  static Future<Uint8List?> loadArtworkBytes(String url) async {
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return (await DefaultCacheManager().getSingleFile(url)).readAsBytes();
    }
    if (url.startsWith('local://')) {
      // local://<filePath>：音频文件内嵌封面
      final path = url.substring('local://'.length);
      if (path.isEmpty) return null;
      return await LocalArtworkCache().getArtwork(path) ??
          await _matchedArtworkBytes(path);
    }
    if (url.startsWith('content://')) {
      // content://media/...（MediaStore albumArtUri）：先解析真实路径再读内嵌封面
      final path = await MediaStoreService.resolveLocalPath(url);
      if (path == null || path.isEmpty) return null;
      return LocalArtworkCache().getArtwork(path);
    }
    if (url.startsWith('file://')) {
      // file://<path>：磁盘封面文件直接读取
      final path = url.substring('file://'.length);
      if (path.isEmpty) return null;
      final file = File(path);
      if (!file.existsSync()) return null;
      return file.readAsBytes();
    }
    return null;
  }

  /// 歌曲没有内嵌封面时，画面会退到匹配到的在线封面，取色跟着用同一张。
  static Future<Uint8List?> _matchedArtworkBytes(String path) async {
    final match = SongMatchRepository().get(
      'local_${normalizeLocalMediaPath(path)}',
    );
    final online = match?.artworkUri;
    if (match == null || !match.isMatched || online == null || online.isEmpty) {
      return null;
    }
    try {
      return await loadArtworkBytes(online);
    } catch (_) {
      return null;
    }
  }
}

/// 量化并评分（在后台 isolate 执行）。[rgba] 为 RGBA 像素。
Future<List<int>> _scorePixels(Uint8List rgba) async {
  final pixels = <int>[
    for (var i = 0; i + 3 < rgba.length; i += 4)
      0xFF000000 | rgba[i] << 16 | rgba[i + 1] << 8 | rgba[i + 2],
  ];
  final result = await QuantizerCelebi().quantize(pixels, 128);
  // 没有合适颜色时 Score 会返回兜底色；用 0 识别出来，交由调用方沿用主题色
  final scored = Score.score(result.colorToCount, fallbackColorARGB: 0);
  return scored.first == 0 ? const [] : scored;
}
