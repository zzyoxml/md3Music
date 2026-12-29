import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../core/utils/artwork_url.dart';
import 'local_artwork_image.dart';
import 'm3e_decor.dart';

/// 智能封面图组件：根据 artworkUri 类型选择不同的加载策略。
///
/// 支持：
/// - **http(s)://** 在线封面：使用 [Image.network]，加载失败时回查本地持久化封面兜底
/// - **content://** MediaStore 封面：通过 fallbackFilePath 读内嵌封面
/// - **local://<filePath>** 本地文件：使用 [LocalArtworkCache] 懒加载
/// - **null** 或未知：显示占位符
class SmartArtworkImage extends StatefulWidget {
  /// 可选扩展：按 songId 读取本地已持久化的封面字节（默认关闭，由宿主注入）。
  static Future<Uint8List?> Function(String songId)? localArtworkReader;

  final String? artworkUri;
  final String? fallbackFilePath;
  final double size;
  final double borderRadius;

  /// 歌曲 ID，用于在线封面加载失败时兜底读取本地持久化封面。
  /// 在线播放场景建议传入；本地音乐场景可不传。
  final String? songId;

  const SmartArtworkImage({
    super.key,
    this.artworkUri,
    this.fallbackFilePath,
    required this.size,
    this.borderRadius = 8,
    this.songId,
  });

  @override
  State<SmartArtworkImage> createState() => _SmartArtworkImageState();
}

class _SmartArtworkImageState extends State<SmartArtworkImage> {
  // 断网/加载失败时从本地持久化兜底读到的封面字节
  Uint8List? _localArtworkBytes;
  bool _hasTriedLocalFallback = false;
  int _localArtworkRequestVersion = 0;

  @override
  void initState() {
    super.initState();
    // 预检本地持久化封面：如果是 http 封面且有 songId 时先查本地。
    // 命中则直接用 Image.memory，跳过 Image.network 网络请求，
    // 避免断网时大量并发 SocketException 闪现。
    _prefetchLocalArtwork();
  }

  @override
  void didUpdateWidget(covariant SmartArtworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // songId 变化时重新预查缓存（列表项复用场景）
    if (widget.songId != oldWidget.songId) {
      _localArtworkRequestVersion++;
      _localArtworkBytes = null;
      _hasTriedLocalFallback = false;
      _prefetchLocalArtwork();
    }
  }

  Future<void> _prefetchLocalArtwork() async {
    if (widget.songId == null || widget.songId!.isEmpty) return;
    final String songId = widget.songId!;
    final int requestVersion = _localArtworkRequestVersion;
    final uri = widget.artworkUri;
    // artworkUri 为 null（云盘歌曲封面内嵌、无 URL）或 http(s) 封面时，
    // 尝试从本地持久化读取封面（云盘歌曲播放时提取的内嵌封面）。
    // 其余类型（local:// / content:// 等）走各自的本地加载逻辑，不查本地持久化。
    if (uri != null && !uri.startsWith('http://') && !uri.startsWith('https://')) {
      return;
    }
    // Windows 默认直取 1440：在线封面先用 1440 网络请求，不拿本地持久化的
    // 旧 400 字节抢先显示；仅在在线加载失败时再走本地兜底。
    if (uri != null && useDirectHighResolutionArtwork) return;
    final reader = SmartArtworkImage.localArtworkReader;
    if (reader == null) return;
    try {
      final bytes = await reader(songId);
      if (bytes != null &&
          mounted &&
          requestVersion == _localArtworkRequestVersion &&
          widget.songId == songId) {
        setState(() {
          _localArtworkBytes = bytes;
        });
      }
    } catch (_) {
      // 预查失败静默处理，后续走 Image.network 正常流程
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final uri = widget.artworkUri;
    // 缩略图解码：列表项封面仅显示 ~52px，但在线封面 URL 是 400×400 原图
    // （kugou_provider._stripArtworkUrl 把 {size} 替换为 400）。不带 cacheWidth
    // 会全尺寸解码（内存/解码时间浪费 ~6.6 倍），且 400×400 位图 ~640KB/张
    // 会让 ImageCache 在长歌单下频繁淘汰（滚动回访重新解码）。cacheWidth
    // 参与 ImageCache key：同尺寸同 URL 共享同一份解码结果。
    final isFill = widget.size == double.infinity;
    // 填充模式（size: infinity，如发现页 hero 大卡）此前 decodeWidth=null，
    // 意味着**全尺寸解码**且 ImageCache key 不含尺寸 → 每张封面按原始尺寸
    // （在线封面 400×400）联网下载 + 解码，从屏幕外滚入时尤其慢，且大位图
    // 容易把 ImageCache 挤爆、回滚时重新解码。
    // 这里按「实际渲染宽度」给解码宽度：用 MediaQuery 的屏幕短边做上界估算，
    // 再 clamp 到 400 —— 解码在 Flutter 走**主线程同步 codec**，发现页 hero
    // 大图是全 App 唯一在滚动时主线程解码的封面（其他页都是 52px 小图），
    // 480→400 把单张解码成本与位图内存各降 ~30%，滚动揭示新卡时主线程
    // 占用显著下降（「发现页上下滑动卡」的修复）；400 逻辑宽在 dpr≤3 的
    // 手机上仍高于屏幕物理宽，观感无损。必须与 discover_page 预取的
    // clamp 上界同口径（尺寸参与 ImageCache key，不一致就白预热）。
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // Windows 默认直取 1440 源图，解码上界同步放宽，避免 1440 源被限回 400 糊掉。
    final maxDecodeWidth =
        useDirectHighResolutionArtwork ? kPlayerArtworkHighResolution : 400;
    final maxFixedDecodeWidth =
        useDirectHighResolutionArtwork ? kPlayerArtworkHighResolution : 480;
    final decodeWidth = isFill
        ? (MediaQuery.sizeOf(context).shortestSide * dpr)
            .round()
            .clamp(64, maxDecodeWidth)
        : (widget.size * dpr).round().clamp(32, maxFixedDecodeWidth);

    Widget child;
    if (uri == null) {
      // 云盘歌曲封面内嵌、无 URL：优先显示本地已持久化封面
      // （播放过歌曲后，SmartArtworkImage 预查本地拿到了字节）
      if (_localArtworkBytes != null) {
        child = Image.memory(
          _localArtworkBytes!,
          width: widget.size,
          height: widget.size,
          fit: BoxFit.cover,
          cacheWidth: decodeWidth,
        );
      } else if (widget.fallbackFilePath != null) {
        // URI 为空时，尝试用 fallbackFilePath 读内嵌封面
        child = LocalArtworkImage(
          filePath: widget.fallbackFilePath!,
          size: widget.size,
          borderRadius: widget.borderRadius,
        );
        return ClipRRect(
          borderRadius: BorderRadius.circular(widget.borderRadius),
          child: child,
        );
      } else {
        child = _placeholder(colorScheme);
      }
    } else if (uri.startsWith('local://')) {
      // local:// 占位符：从文件路径读取内嵌封面
      final filePath = uri.substring('local://'.length);
      child = LocalArtworkImage(
        filePath: filePath,
        size: widget.size,
        borderRadius: widget.borderRadius,
      );
      return ClipRRect(
        borderRadius: BorderRadius.circular(widget.borderRadius),
        child: child,
      );
    } else if (uri.startsWith('content://')) {
      // content:// URI 无法被 Image.network 加载（非 HTTP 协议），
      // 直接用 fallbackFilePath 走 LocalArtworkImage 懒加载内嵌封面
      if (widget.fallbackFilePath != null) {
        child = LocalArtworkImage(
          filePath: widget.fallbackFilePath!,
          size: widget.size,
          borderRadius: widget.borderRadius,
        );
        return ClipRRect(
          borderRadius: BorderRadius.circular(widget.borderRadius),
          child: child,
        );
      }
      child = _placeholder(colorScheme);
    } else if (uri.startsWith('http://') ||
        uri.startsWith('https://')) {
      // Windows 默认缩略图也直接请求 1440 档，不再走接口下发的 400。
      final imageUri = useDirectHighResolutionArtwork
          ? (playerArtworkDisplayUri(uri) ?? uri)
          : uri;
      // http(s):// 在线封面用 Image.network
      // 如果已经从本地持久化兜底拿到了字节，直接用 Image.memory 显示
      if (_localArtworkBytes != null) {
        child = Image.memory(
          _localArtworkBytes!,
          width: isFill ? double.infinity : widget.size,
          height: isFill ? double.infinity : widget.size,
          fit: BoxFit.cover,
          cacheWidth: decodeWidth,
        );
      } else {
        child = Image.network(
          imageUri,
          width: isFill ? double.infinity : widget.size,
          height: isFill ? double.infinity : widget.size,
          fit: BoxFit.cover,
          cacheWidth: decodeWidth,
          // tv: 10-foot 图片占位审计补齐——占位符（loadingBuilder）与错误兜底
          // （errorBuilder）原本就有，缺 fadeIn：首帧到达时从占位符硬切到图片，
          // 电视上遍历长列表会成片突跳。frameBuilder 淡入 200ms；命中内存缓存
          // （wasSynchronouslyLoaded）直接显示不淡入，滚动回访不闪。对触屏同样
          // 是标准 Material 淡入行为，不按 kTvBuild 分叉。
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded) return child;
            return AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: const Duration(milliseconds: 200),
              child: child,
            );
          },
          errorBuilder: (_, _, _) {
            // 在线加载失败：先尝试本地持久化兜底，再退到 fallbackFilePath / 占位符
            if (!_hasTriedLocalFallback) {
              _hasTriedLocalFallback = true;
              _loadLocalArtworkFallback();
            }
            if (_localArtworkBytes != null) {
              return Image.memory(
                _localArtworkBytes!,
                width: isFill ? double.infinity : widget.size,
                height: isFill ? double.infinity : widget.size,
                fit: BoxFit.cover,
                cacheWidth: decodeWidth,
              );
            }
            if (widget.fallbackFilePath != null) {
              return LocalArtworkImage(
                filePath: widget.fallbackFilePath!,
                size: widget.size,
                borderRadius: widget.borderRadius,
              );
            }
            return _placeholder(colorScheme);
          },
          loadingBuilder: (context, child, progress) {
            if (progress == null) return child;
            return Container(
              width: isFill ? double.infinity : widget.size,
              height: isFill ? double.infinity : widget.size,
              color: colorScheme.surfaceContainerHighest,
              child: Icon(
                Icons.hourglass_empty,
                size: isFill ? 40 : widget.size * 0.4,
                color: colorScheme.onSurfaceVariant,
              ),
            );
          },
        );
      }
    } else if (uri.startsWith('file://')) {
      // file:// 本地文件（云盘提取的内嵌封面等）
      final file = File.fromUri(Uri.parse(uri));
      if (file.existsSync()) {
        child = Image.file(
          file,
          width: isFill ? double.infinity : widget.size,
          height: isFill ? double.infinity : widget.size,
          fit: BoxFit.cover,
          cacheWidth: decodeWidth,
          errorBuilder: (_, _, _) => _placeholder(colorScheme),
        );
      } else {
        child = _placeholder(colorScheme);
      }
    } else {
      // 兜底：当作普通 URL 处理
      final imageUri = useDirectHighResolutionArtwork
          ? (playerArtworkDisplayUri(uri) ?? uri)
          : uri;
      child = Image.network(
        imageUri,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.cover,
        cacheWidth: decodeWidth,
        // tv: 与上方 http(s) 主路径同一 fadeIn（见那里的注释）。
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded) return child;
          return AnimatedOpacity(
            opacity: frame == null ? 0 : 1,
            duration: const Duration(milliseconds: 200),
            child: child,
          );
        },
        errorBuilder: (_, _, _) => _placeholder(colorScheme),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: child,
    );
  }

  /// 断网或在线加载失败时，从本地持久化兜底读取封面字节。
  /// 读取成功后触发重建，用 Image.memory 显示。
  Future<void> _loadLocalArtworkFallback() async {
    if (widget.songId == null || widget.songId!.isEmpty) return;
    final String songId = widget.songId!;
    final int requestVersion = _localArtworkRequestVersion;
    final reader = SmartArtworkImage.localArtworkReader;
    if (reader == null) return;
    try {
      final bytes = await reader(songId);
      if (bytes != null &&
          mounted &&
          requestVersion == _localArtworkRequestVersion &&
          widget.songId == songId) {
        setState(() {
          _localArtworkBytes = bytes;
        });
      }
    } catch (_) {
      // 兜底失败静默处理
    }
  }

  Widget _placeholder(ColorScheme colorScheme) {
    // 无封面占位跟随主题莫奈色：底色 primaryContainer、中央音符 primary。
    // P2-4：音符改为叠在统一装饰形状底（cookie 形，M3EDecorIconPlate，与
    // AppEmptyState 同形状语言）上，色块用 primary / onPrimary 成对取色；
    // 封面 6dp 圆角仍由外层 ClipRRect 决定，未改。
    return Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(
        color: colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(widget.borderRadius),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // size 为 infinity（列表/网格卡片按容器铺满）时用实际约束短边；
          // 无界时退回 88 的默认参照，避免 Icon 拿到非有限字号。
          final double shortest = constraints.biggest.shortestSide;
          final double side = shortest.isFinite ? shortest : 88.0;
          final double plateSize = (side * 0.62).clamp(20.0, 96.0);
          return Center(
            child: M3EDecorIconPlate(
              icon: Icons.music_note,
              plateSize: plateSize,
              iconSize: plateSize * 0.5,
              plateColor: colorScheme.primary,
              iconColor: colorScheme.onPrimary,
            ),
          );
        },
      ),
    );
  }
}
