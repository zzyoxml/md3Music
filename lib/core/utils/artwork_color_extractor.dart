import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:material_ui/material_ui.dart';
import 'package:palette_generator/palette_generator.dart';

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

/// 从专辑封面提取单个主色调，供歌词「动态字体颜色」、全局「封面动态取色」等场景使用。
///
/// 提取思路复用 [FlowingBackground]（动态流光背景）的部分逻辑：
/// - 用 [PaletteGenerator] 从封面图片提取候选色（按像素占比降序）
/// - 过滤近黑 / 近白 / 低饱和的候选，避免稀释色彩层次
/// - 对饱和度做温和归一化（0.55~0.9），低饱和封面避免灰扑扑、过高避免刺眼
///
/// 与流光背景不同的是只取一个主色（占比最高的合格候选），
/// 歌词动态色仅需单一颜色即可完成混色。
class ArtworkColorExtractor {
  ArtworkColorExtractor._();

  /// 已提取结果缓存（url 或 `url@解码宽度` → 主色）。
  ///
  /// 同一封面在播放器往返、反复切歌时会重复进入，避免每次重新
  /// 解码 + PaletteGenerator 分析；仅缓存成功结果（失败不缓存，
  /// 避免临时网络问题导致该封面之后永远不提取）。
  static final Map<String, Color> _cache = {};

  /// 进行中的提取（键同 [_cache]）。
  static final Map<String, Future<Color?>> _pending = {};

  /// 提取封面主色；url 为空或提取失败时返回 null。
  ///
  /// 支持三种封面来源：
  /// - **网络封面**（http/https）：走 [CachedNetworkImageProvider]，与 UI
  ///   封面共用磁盘缓存，避免动态取色开启时每次切歌重新下载封面。
  /// - **本地内嵌封面**（`local://<filePath>` / `content://`）：通过
  ///   [LocalArtworkCache] 在 Isolate 中懒加载音频文件内嵌封面。
  /// - **本地磁盘封面**（`file://<path>`）：直接读取封面文件字节。
  ///
  /// [maxDecodeWidth] 非空时，网络封面按该宽度解码后再量化（发现页轮播卡
  /// 只需小尺寸主色，避免多张 400×400 封面同时解码量化阻塞 UI isolate）。
  static Future<Color?> extract(
    String? url, {
    int? maxDecodeWidth,
  }) async {
    if (url == null || url.isEmpty) return null;
    final cacheKey =
        maxDecodeWidth == null ? url : '$url@$maxDecodeWidth';
    final cached = _cache[cacheKey];
    if (cached != null) return cached;
    // 播放页、迷你播放器等会同时为同一封面取色：共用进行中的那一次
    return _pending[cacheKey] ??= () async {
      try {
        final palette = await loadPalette(url, maxDecodeWidth: maxDecodeWidth);
        return palette == null ? null : _analyzePalette(palette, cacheKey);
      } finally {
        _pending.remove(cacheKey);
      }
    }();
  }

  /// 加载封面并生成 [PaletteGenerator]，供「封面动态取色」与「流光背景」共用。
  ///
  /// 支持三种封面来源：
  /// - **网络封面**（http/https）：走 [CachedNetworkImageProvider]，与 UI
  ///   封面共用磁盘缓存，避免动态取色开启时每次切歌重新下载封面。
  /// - **本地内嵌封面**（`local://<filePath>` / `content://`）：通过
  ///   [LocalArtworkCache] 在 Isolate 中懒加载音频文件内嵌封面。
  /// - **本地磁盘封面**（`file://<path>`）：直接读取封面文件字节。
  ///
  /// 本地封面统一经 [ResizeImage] 缩到 480 宽再解码：背景图/本地大图取色
  /// 时避免全尺寸解码的内存峰值（高清照片解码可达上百 MB，低内存设备会
  /// 闪退）；取色分析的是色彩分布，缩到 480 宽足够且结果几乎不变。
  /// 任一来源加载/解码失败都返回 null（内部已捕获异常）。
  static Future<PaletteGenerator?> loadPalette(
    String url, {
    int? maxDecodeWidth,
  }) async {
    try {
      if (url.startsWith('http://') || url.startsWith('https://')) {
        final provider = CachedNetworkImageProvider(url);
        return await _generatePalette(
          maxDecodeWidth == null
              ? provider
              : ResizeImage(provider, width: maxDecodeWidth),
        );
      }
      // 本地封面：统一「读字节 → ResizeImage(MemoryImage) → PaletteGenerator」
      final bytes = await loadArtworkBytes(url);
      if (bytes == null) return null;
      return await _generatePalette(
        ResizeImage(MemoryImage(bytes), width: 480),
      );
    } catch (_) {
      return null;
    }
  }

  /// 默认过滤器会丢掉整段橘棕色（避开肤色）。封面只剩灰暗颜色时，
  /// 橘棕就是它唯一的彩色（木椅、夕阳等），此时不过滤再取一次。
  static Future<PaletteGenerator> _generatePalette(
    ImageProvider provider,
  ) async {
    final palette = await PaletteGenerator.fromImageProvider(
      provider,
      maximumColorCount: 12,
    );
    if (palette.colors.any(_isAccent)) return palette;
    final unfiltered = await PaletteGenerator.fromImageProvider(
      provider,
      maximumColorCount: 12,
      filters: const [],
    );
    return unfiltered.colors.any(_isAccent) ? unfiltered : palette;
  }

  /// 可作主色：不过灰、不过暗、不过亮。
  static bool _isAccent(Color color) {
    final hsl = HSLColor.fromColor(color);
    return hsl.saturation >= 0.15 && hsl.lightness > 0.1 && hsl.lightness < 0.92;
  }

  /// 读取本地封面字节；无法解析 / 文件不存在 / 无内嵌封面时返回 null。
  ///
  /// 供梨形网格背景（[PearArtworkImageCache]）复用同一套本地封面取图口径。
  static Future<Uint8List?> loadArtworkBytes(String url) async {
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
      final file = await DefaultCacheManager().getSingleFile(online);
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  /// 对 [PaletteGenerator] 候选色做过滤 + 饱和度/明度归一化，
  /// 命中合格候选即写入缓存并返回；全部不合格返回 null。
  ///
  /// 网络与本地封面共用同一分析段，保证取色口径一致。
  static Color? _analyzePalette(PaletteGenerator palette, String url) {
    // palette.colors 按像素占比降序，取第一个合格的候选作为主色
    for (final c in palette.colors) {
      if (_isAccent(c)) {
        final hsl = HSLColor.fromColor(c);
        // 饱和度温和归一化（0.55~0.9），低饱和封面避免灰扑扑、过高避免刺眼
        // 明度归一化到亮区间（0.6~0.85）：歌词文字在深色背景上需要足够亮，
        // 与流光背景（背景需要深色层次）不同，这里不允许取到过暗的提取色
        final color = hsl
            .withSaturation(hsl.saturation.clamp(0.55, 0.9).toDouble())
            .withLightness(hsl.lightness.clamp(0.6, 0.85).toDouble())
            .toColor();
        _cache[url] = color;
        return color;
      }
    }
    return null;
  }
}
