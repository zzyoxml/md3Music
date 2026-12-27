import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

import '../core/services/artwork_quality_gate.dart';
import '../core/services/local_artwork_cache.dart';
import '../core/utils/local_media_path.dart';
import '../providers/song_match_provider.dart';

/// 播放页封面使用的酷狗高清档；列表缩略图仍保留接口下发的 400 档。
const int kPlayerArtworkHighResolution = 1440;

/// 把酷狗 `stdmusic/<size>/...` 的小尺寸封面升到播放页高清档。
///
/// 只处理 `imge.kugou.com` / `imgessl.kugou.com` 上明确带数字尺寸段的 URL：
/// - 小于 1440 的尺寸替换为 1440；
/// - 已是 1440 或更高、无尺寸段原图、其他域名均原样返回；
/// - 非 HTTP(S)（local/content/file）也原样返回。
String? playerArtworkDisplayUri(
  String? raw, {
  bool highResolution = true,
}) {
  if (raw == null || raw.isEmpty || !highResolution) return raw;
  final uri = Uri.tryParse(raw.trim());
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      (uri.host != 'imge.kugou.com' && uri.host != 'imgessl.kugou.com')) {
    return raw;
  }
  final segments = uri.pathSegments;
  final index = segments.indexOf('stdmusic');
  if (index < 0 || index + 1 >= segments.length) return raw;
  final size = int.tryParse(segments[index + 1]);
  if (size == null || size >= kPlayerArtworkHighResolution) return raw;
  final upgraded = List<String>.of(segments);
  upgraded[index + 1] = kPlayerArtworkHighResolution.toString();
  return uri.replace(pathSegments: upgraded).toString();
}

/// 播放器专用封面图组件，支持所有 artworkUri 类型。
///
/// 与 [SmartArtworkImage] 的区别：
/// - 针对播放器场景优化：支持 [fit]、[isFill]、无固定尺寸的流式布局
/// - 支持 `content://`（MediaStore albumart）通过 fallbackFilePath 读内嵌封面
/// - 支持 `local://<filePath>` 通过 [LocalArtworkCache] 懒加载内嵌封面
/// - 支持 `file://` URI
/// - 支持 `http(s)://` 通过 [CachedNetworkImage] 加载（带磁盘缓存）
/// - `content://` 加载失败时，尝试用 `fallbackFilePath` 读取内嵌封面
/// - 本地音频（`local://` 与 `content://`）统一走 [normalizeLocalMediaPath] 归一
///   后再读内嵌封面，并共用同一套「单曲偏好在线封面」解析
class PlayerArtworkImage extends StatefulWidget {
  /// 可选扩展：按 songId 解析本地离线缓存封面文件路径（由宿主注入）。
  static Future<String?> Function(String songId)? localArtworkPathReader;

  /// 封面 URI，支持 http(s):// / content:// / local:// / file:// / null
  final String? artworkUri;

  /// 当 artworkUri 为 content:// 加载失败时的回退文件路径
  final String? fallbackFilePath;

  /// 歌曲 ID，用于优先读取本地离线缓存封面（避免断网或重复拉取）。
  final String? songId;

  /// BoxFit，默认 [BoxFit.cover]
  final BoxFit fit;

  /// 是否填充父容器（不指定固定尺寸）
  final bool isFill;

  /// 是否允许把酷狗 400 档封面升级为播放页 1440 档。
  /// 播放列表等小封面可关闭；播放页大图、背景与封面形变默认开启。
  final bool highResolution;

  /// 解码档位改按这个逻辑宽度计算，不传则用布局约束宽度。
  ///
  /// 供封面形变飞行层使用：暂停态飞行层盒子是 0.85× 的视觉尺寸，而播放页真实
  /// 封面在 `AnimatedScale` 内层、始终按布局满尺寸解码。飞行层传布局满尺寸宽度，
  /// 两边才落在同一个 `ResizeImage` 缓存键上（落地换手不再重新解码）。
  /// 非有限值或 ≤0 时回退布局约束宽度。
  final double? decodeLogicalWidth;

  /// 占位符 icon 大小
  final double? iconSize;

  /// 背景色（加载中/无封面时）
  final Color? backgroundColor;

  /// icon 颜色
  final Color? iconColor;

  const PlayerArtworkImage({
    super.key,
    required this.artworkUri,
    this.fallbackFilePath,
    this.songId,
    this.fit = BoxFit.cover,
    this.isFill = false,
    this.highResolution = true,
    this.decodeLogicalWidth,
    this.iconSize,
    this.backgroundColor,
    this.iconColor,
  });

  @override
  State<PlayerArtworkImage> createState() => _PlayerArtworkImageState();
}

class _PlayerArtworkImageState extends State<PlayerArtworkImage> {
  /// 内嵌封面字节（仅 local:// 和 fallback 时使用）
  Uint8List? _embeddedBytes;
  bool _embeddedLoaded = false;
  /// 版本计数器：防止旧异步加载完成后覆盖新 URI 的状态
  int _loadVersion = 0;
  /// 当前正在加载的文件路径，避免重复加载同一文件
  String? _loadingPath;
  /// 离线缓存封面本地路径（命中后优先使用 Image.file 跳过网络请求）
  String? _offlineArtworkPath;
  int _offlineArtworkVersion = 0;

  /// MD3Music fork v37：在线封面失败自愈重试（有界——同 URI 至多一次）。
  /// kugou 图床偶现抖动/超时时 CachedNetworkImage 一次失败即定格占位，
  /// 岛/锁屏走原生链没受影响，唯独 App 内一错到底。重试用换 Key 强制
  /// 重新 resolve（failed 请求不污染缓存），二连败维持占位至切歌。
  ///
  /// v40（第六轮审查 P0）：守卫从 widget.artworkUri 改为 [_requestedUri]——
  /// local:// + 在线匹配分支实际请求的是 http 匹配 URL，与 widget.artworkUri
  /// 恒不等导致重试永不触发；另把 Future.delayed 换成可取消的 Timer。
  static const int _maxHttpAttempts = 2;
  static const Duration _httpRetryDelay = Duration(milliseconds: 1600);
  String? _attemptUri;
  int _attempt = 0;
  bool _retryScheduled = false;
  Timer? _retryTimer;
  String? _requestedUri;

  /// 持续弱网/高清地址失败后回退到原始 URL（通常是已缓存的 400 档）。
  bool _fallbackToOriginalUri = false;
  bool _fallbackScheduled = false;

  /// 音频 ready 后允许升级；高清失败回落原 URL 前不清掉这个标记。
  bool _highResolutionRequested = false;

  bool get _wantsHighResolution =>
      widget.highResolution &&
      _highResolutionRequested &&
      !artwork400OnlyEnabled.value &&
      !_fallbackToOriginalUri;

  void _noteUriChanged() {
    if (widget.artworkUri != _attemptUri) {
      _attemptUri = widget.artworkUri;
      _attempt = 0;
      _retryScheduled = false;
      _requestedUri = null;
      _fallbackToOriginalUri = false;
      _fallbackScheduled = false;
      _highResolutionRequested =
          widget.highResolution &&
          artworkHighResolutionAllowed.value &&
          !artwork400OnlyEnabled.value;
      _retryTimer?.cancel();
      _retryTimer = null;
    }
  }

  void _scheduleOriginalUriFallback(String failedUri, String originalUri) {
    if (_fallbackToOriginalUri ||
        _fallbackScheduled ||
        failedUri == originalUri ||
        _attempt < _maxHttpAttempts - 1) {
      return;
    }
    _fallbackScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _requestedUri != failedUri) return;
      setState(() {
        _fallbackToOriginalUri = true;
        _fallbackScheduled = false;
        _attempt = 0;
        _retryScheduled = false;
        _retryTimer?.cancel();
        _retryTimer = null;
      });
    });
  }

  void _scheduleHttpRetry(String uri) {
    if (_retryScheduled || _attempt >= _maxHttpAttempts - 1) return;
    _retryScheduled = true;
    _retryTimer = Timer(_httpRetryDelay, () {
      _retryScheduled = false;
      if (!mounted || _requestedUri != uri) return;
      if (_attempt >= _maxHttpAttempts - 1) return;
      setState(() => _attempt++);
    });
  }

  @override
  void initState() {
    super.initState();
    _prefetchOfflineArtwork();
    artworkHighResolutionAllowed.addListener(_onAudioReadyChanged);
    artwork400OnlyEnabled.addListener(_on400OnlyChanged);
    if (widget.highResolution &&
        artworkHighResolutionAllowed.value &&
        !artwork400OnlyEnabled.value) {
      _highResolutionRequested = true;
    }
  }

  Future<void> _prefetchOfflineArtwork() async {
    final songId = widget.songId;
    final reader = PlayerArtworkImage.localArtworkPathReader;
    if (songId == null || songId.isEmpty || reader == null) return;
    final uri = widget.artworkUri;
    if (uri != null &&
        uri.isNotEmpty &&
        !uri.startsWith('http://') &&
        !uri.startsWith('https://')) {
      return;
    }
    final version = ++_offlineArtworkVersion;
    try {
      final path = await reader(songId);
      if (path != null &&
          path.isNotEmpty &&
          mounted &&
          version == _offlineArtworkVersion &&
          widget.songId == songId) {
        setState(() => _offlineArtworkPath = path);
      }
    } catch (_) {
      // 离线封面预查失败时静默回落在线加载
    }
  }

  void _onAudioReadyChanged() {
    if (!mounted ||
        !widget.highResolution ||
        !artworkHighResolutionAllowed.value ||
        artwork400OnlyEnabled.value ||
        _highResolutionRequested) {
      return;
    }
    setState(() => _highResolutionRequested = true);
  }

  void _on400OnlyChanged() {
    if (!mounted || !widget.highResolution) return;
    if (artwork400OnlyEnabled.value) {
      _retryTimer?.cancel();
      _retryTimer = null;
      _retryScheduled = false;
      setState(() {});
      return;
    }
    setState(() {
      // 用户手动恢复高清时，允许此前因持续弱网回落的封面再试一次。
      _fallbackToOriginalUri = false;
      _fallbackScheduled = false;
      _attempt = 0;
      _retryScheduled = false;
      _retryTimer?.cancel();
      _retryTimer = null;
      // 若当前仍在装载/缓冲，继续保持 400，等 ready 信号再升级。
      _highResolutionRequested = artworkHighResolutionAllowed.value;
    });
  }

  @override
  void dispose() {
    artworkHighResolutionAllowed.removeListener(_onAudioReadyChanged);
    artwork400OnlyEnabled.removeListener(_on400OnlyChanged);
    _retryTimer?.cancel();
    _retryTimer = null;
    super.dispose();
  }

  @override
  void didUpdateWidget(PlayerArtworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // artworkUri 或 fallbackFilePath 变化时重置内嵌封面状态
    if (oldWidget.artworkUri != widget.artworkUri ||
        oldWidget.fallbackFilePath != widget.fallbackFilePath) {
      _embeddedBytes = null;
      _embeddedLoaded = false;
      _loadingPath = null;
    }
    if (oldWidget.songId != widget.songId ||
        oldWidget.artworkUri != widget.artworkUri) {
      _offlineArtworkPath = null;
      _prefetchOfflineArtwork();
    }
    _noteUriChanged();
  }

  /// 从文件路径读取内嵌封面
  Future<void> _loadEmbedded(String filePath) async {
    // 避免重复加载同一文件
    if (_loadingPath == filePath && _embeddedLoaded) return;
    _loadingPath = filePath;
    final currentVersion = ++_loadVersion;
    final result = await LocalArtworkCache().getArtwork(filePath);
    // 仅当版本号匹配时才更新状态，丢弃过期的异步结果
    if (mounted && currentVersion == _loadVersion) {
      setState(() {
        _embeddedBytes = result;
        _embeddedLoaded = true;
      });
    }
  }

  /// 归一化后的字符串是否真是本地文件形态（`content://` 等仍无法用 `dart:io` 读）。
  static bool _isReadableLocalPath(String path) =>
      !path.startsWith('content://') &&
      !path.startsWith('http://') &&
      !path.startsWith('https://');

  /// 本地音频封面：[内嵌封面 > 在线匹配封面 > 占位符]。
  ///
  /// [filePath] 必须是**归一化后的裸磁盘路径**（见 [normalizeLocalMediaPath]）——
  /// 匹配记录的键 `'local_<扫描期路径>'` 与库内 `Song.id` 同口径，播放期回写的
  /// `file://` 形态直接拼会查不到记录（「使用在线封面」开关对本地歌也因此失效）。
  Widget _buildForLocalAudio(
    BuildContext context,
    String filePath,
    int decodeWidth,
    Color bg,
    Color icon,
    double iSize,
  ) {
    // 这首歌自己的匹配记录：单曲偏好「使用在线封面」+ 兜底 URL
    // （matchedInfoForLocal 订阅匹配状态，匹配确认/偏好切换后自动重建）
    final matchInfo = matchedInfoForLocal(context, 'local_$filePath');
    final matchedUri = (matchInfo != null && matchInfo.isMatched)
        ? matchInfo.artworkUri
        : null;
    final hasMatchedUri = matchedUri != null && matchedUri.isNotEmpty;
    final preferOnlineCover = matchInfo != null &&
        matchInfo.isMatched &&
        matchInfo.preferOnlineCover &&
        hasMatchedUri;
    if (!_embeddedLoaded) {
      _loadEmbedded(filePath);
    }
    // 偏好开启时跳过内嵌显示（内嵌仍提取，供在线失败时回落）
    if (!preferOnlineCover && _embeddedBytes != null) {
      return Image.memory(
        _embeddedBytes!,
        width: widget.isFill ? double.infinity : null,
        height: widget.isFill ? double.infinity : null,
        fit: widget.fit,
        cacheWidth: decodeWidth,
      );
    }
    // 内嵌封面缺失或偏好在线：用匹配到的在线封面
    if (hasMatchedUri) {
      final displayUri = playerArtworkDisplayUri(
        matchedUri,
        highResolution: _wantsHighResolution,
      )!;
      _requestedUri = displayUri;
      return CachedNetworkImage(
        key: ValueKey('matched:$displayUri#$_attempt'),
        imageUrl: displayUri,
        width: widget.isFill ? double.infinity : null,
        height: widget.isFill ? double.infinity : null,
        fit: widget.fit,
        memCacheWidth: decodeWidth,
        placeholder: (_, _) => displayUri != matchedUri
            ? _originalNetworkCover(matchedUri, decodeWidth, bg, icon, iSize)
            : _placeholder(bg, icon, iSize),
        errorWidget: (_, _, _) {
          // 在线封面加载失败：高清档先回退原 400，再按原策略重试/回落内嵌。
          _scheduleOriginalUriFallback(displayUri, matchedUri);
          _scheduleHttpRetry(displayUri);
          if (_embeddedBytes != null) {
            return Image.memory(
              _embeddedBytes!,
              width: widget.isFill ? double.infinity : null,
              height: widget.isFill ? double.infinity : null,
              fit: widget.fit,
              cacheWidth: decodeWidth,
            );
          }
          if (displayUri != matchedUri) {
            return _originalNetworkCover(
              matchedUri,
              decodeWidth,
              bg,
              icon,
              iSize,
            );
          }
          return _placeholder(bg, icon, iSize);
        },
      );
    }
    return _placeholder(bg, icon, iSize);
  }

  /// 解码档位（物理像素宽）。
  ///
  /// 量化到固定档位而非用精确显示宽度：同一张封面常被同屏的多个
  /// [PlayerArtworkImage] 以不同尺寸渲染（如方形封面与全屏模糊底），精确宽度
  /// 会让它们落到不同的 `ResizeImage` cache key 上，同一封面被重复取数、重复
  /// 解码（本仓有回归测试钉住「同一封面只应有一条图片取数路径」）。相邻尺寸
  /// 归入同档后共用同一份解码结果，又不会明显过解。
  static const List<int> _decodeTiers = <int>[128, 256, 384, 512, 768, 1024, 1440];

  static int _decodeTierFor(double physicalWidth) {
    for (final int tier in _decodeTiers) {
      if (physicalWidth <= tier) return tier;
    }
    return _decodeTiers.last;
  }

  /// 按显示尺寸解码：同一个组件既当几十像素的列表缩略图、又当全屏模糊底，
  /// 而封面源图常是 400×400 甚至更大——全尺寸解码会把内存带宽、切歌解码耗时
  /// 与全屏高斯模糊每帧的采样成本一起放大。
  ///
  /// 目标宽度 = 显示宽（逻辑像素）× devicePixelRatio。`cacheWidth` /
  /// `memCacheWidth` 底层都是 [ResizeImage]，默认 `allowUpscaling = false`：
  /// 源图小于目标时保持原尺寸，不会放大解码，故上限取宽松值也不会浪费
  /// （对齐 [SmartArtworkImage] 与 `AppBackground` 的既有做法）。
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double dpr = MediaQuery.devicePixelRatioOf(context);
        // 无界约束（如 Row 里的裸子项）退回屏幕宽度：宁可按大解，
        // 也不能按 0 解（ResizeImage 的目标为 0 会解出空图）。
        // 显式传了 decodeLogicalWidth（飞行层按布局满尺寸解码）时优先用它。
        final double? overrideWidth = widget.decodeLogicalWidth;
        final double logicalWidth =
            overrideWidth != null && overrideWidth.isFinite && overrideWidth > 0
            ? overrideWidth
            : constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final decodeWidth = _decodeTierFor(logicalWidth * dpr);
        return _buildArtwork(context, decodeWidth);
      },
    );
  }

  Widget _buildArtwork(BuildContext context, int decodeWidth) {
    // 在线封面自愈重试：URI 变化经此统一重置（didUpdateWidget 之外兜底）
    _noteUriChanged();
    final cs = Theme.of(context).colorScheme;
    final uri = widget.artworkUri;
    final bg = widget.backgroundColor ?? cs.primaryContainer;
    final icon = widget.iconColor ?? cs.primary;
    final iSize = widget.iconSize ?? 48;

    // 无 URI：优先显示本地离线缓存封面，再尝试 fallbackFilePath / 占位符
    if (uri == null || uri.isEmpty) {
      final offlinePath = _offlineArtworkPath;
      if (offlinePath != null) {
        return Image.file(
          File(offlinePath),
          width: widget.isFill ? double.infinity : null,
          height: widget.isFill ? double.infinity : null,
          fit: widget.fit,
          cacheWidth: decodeWidth,
          errorBuilder: (_, _, _) => _placeholder(bg, icon, iSize),
        );
      }
      if (widget.fallbackFilePath != null && !_embeddedLoaded) {
        _loadEmbedded(widget.fallbackFilePath!);
      }
      if (_embeddedBytes != null) {
        return Image.memory(
          _embeddedBytes!,
          width: widget.isFill ? double.infinity : null,
          height: widget.isFill ? double.infinity : null,
          fit: widget.fit,
          cacheWidth: decodeWidth,
        );
      }
      return _placeholder(bg, icon, iSize);
    }

    // 本地音频：`local://<path>`（库内标识）或 `content://`（MediaStore albumart
    // 封面 URI，只能靠 fallbackFilePath 里的音频文件读内嵌封面）。
    //
    // 两条分支共用 [_buildForLocalAudio]：此前 `content://` 分支既不归一
    // `filePath`（播放解析会把 localPath 回写成 `file://`，`File()` 读不到 →
    // 播放页恒为占位符，而列表因用曲库对象所以正常），也不查匹配偏好
    // （「使用在线封面」开关对这类歌完全无效）。两处行为分叉正是本 bug 的两个面。
    if (uri.startsWith('local://') || uri.startsWith('content://')) {
      final rawPath = uri.startsWith('local://')
          ? uri.substring('local://'.length)
          : widget.fallbackFilePath;
      final filePath = normalizeLocalMediaPath(rawPath);
      if (filePath == null || !_isReadableLocalPath(filePath)) {
        // `content://` 且没有可用的音频文件路径（如扫描期 resolveLocalPath 就失败）：
        // 无内嵌封面可读，也没有在线封面可退——保持占位符。
        return _placeholder(bg, icon, iSize);
      }
      return _buildForLocalAudio(
        context,
        filePath,
        decodeWidth,
        bg,
        icon,
        iSize,
      );
    }

    // file:// URI：直接读本地文件（云盘提取的内嵌封面等场景）
    if (uri.startsWith('file://')) {
      final file = File.fromUri(Uri.parse(uri));
      if (file.existsSync()) {
        return Image.file(
          file,
          width: widget.isFill ? double.infinity : null,
          height: widget.isFill ? double.infinity : null,
          fit: widget.fit,
          cacheWidth: decodeWidth,
          errorBuilder: (_, _, _) => _placeholder(bg, icon, iSize),
        );
      }
      // 文件不存在：尝试 fallbackFilePath 读内嵌封面，否则占位符
      if (widget.fallbackFilePath != null && !_embeddedLoaded) {
        _loadEmbedded(widget.fallbackFilePath!);
      }
      if (_embeddedBytes != null) {
        return Image.memory(_embeddedBytes!,
            fit: widget.fit, cacheWidth: decodeWidth);
      }
      return _placeholder(bg, icon, iSize);
    }

    // content:// URI：已在上面的「本地音频」分支与 local:// 合并处理
    // （靠 fallbackFilePath 读内嵌封面 + 匹配偏好），此处不再单独分支。

    // http(s):// 在线封面：命中离线缓存封面时直接读本地文件
    if (uri.startsWith('http://') || uri.startsWith('https://')) {
      final displayUri = playerArtworkDisplayUri(
        uri,
        highResolution: _wantsHighResolution,
      )!;
      final offlinePath = _offlineArtworkPath;
      if (offlinePath != null) {
        return Image.file(
          File(offlinePath),
          width: widget.isFill ? double.infinity : null,
          height: widget.isFill ? double.infinity : null,
          fit: widget.fit,
          cacheWidth: decodeWidth,
          errorBuilder: (_, _, _) {
            _requestedUri = displayUri;
            return CachedNetworkImage(
              key: ValueKey('net:$displayUri#$_attempt'),
              imageUrl: displayUri,
              width: widget.isFill ? double.infinity : null,
              height: widget.isFill ? double.infinity : null,
              fit: widget.fit,
              memCacheWidth: decodeWidth,
              placeholder: (_, _) => displayUri != uri
                  ? _originalNetworkCover(uri, decodeWidth, bg, icon, iSize)
                  : _placeholder(bg, icon, iSize),
              errorWidget: (_, _, _) {
                _scheduleOriginalUriFallback(displayUri, uri);
                _scheduleHttpRetry(displayUri);
                if (displayUri != uri) {
                  return _originalNetworkCover(
                    uri,
                    decodeWidth,
                    bg,
                    icon,
                    iSize,
                  );
                }
                return _placeholder(bg, icon, iSize);
              },
            );
          },
        );
      }
      _requestedUri = displayUri;
      return CachedNetworkImage(
        // v37：自愈重试——失败换 Key 重新 resolve（网络失败不入缓存）
        key: ValueKey('net:$displayUri#$_attempt'),
        imageUrl: displayUri,
        width: widget.isFill ? double.infinity : null,
        height: widget.isFill ? double.infinity : null,
        fit: widget.fit,
        memCacheWidth: decodeWidth,
        placeholder: (_, _) => displayUri != uri
            ? _originalNetworkCover(uri, decodeWidth, bg, icon, iSize)
            : _placeholder(bg, icon, iSize),
        errorWidget: (_, _, _) {
          _scheduleOriginalUriFallback(displayUri, uri);
          _scheduleHttpRetry(displayUri);
          if (displayUri != uri) {
            return _originalNetworkCover(uri, decodeWidth, bg, icon, iSize);
          }
          return _placeholder(bg, icon, iSize);
        },
      );
    }

    // 兜底
    return _placeholder(bg, icon, iSize);
  }

  /// 高清图加载期间继续显示已缓存的原封面，避免闪成空白占位。
  Widget _originalNetworkCover(
    String uri,
    int decodeWidth,
    Color bg,
    Color icon,
    double iconSize,
  ) {
    return Image(
      image: ResizeImage.resizeIfNeeded(
        decodeWidth,
        null,
        CachedNetworkImageProvider(uri),
      ),
      width: widget.isFill ? double.infinity : null,
      height: widget.isFill ? double.infinity : null,
      fit: widget.fit,
      errorBuilder: (_, _, _) => _placeholder(bg, icon, iconSize),
    );
  }

  Widget _placeholder(Color bg, Color icon, double iconSize) {
    return Container(
      width: widget.isFill ? double.infinity : null,
      height: widget.isFill ? double.infinity : null,
      color: bg,
      child: Center(
        child: Icon(Icons.music_note, size: iconSize, color: icon),
      ),
    );
  }
}

/// 预加载封面到 CachedNetworkImage 的磁盘缓存。
///
/// 用于播放器切歌前预加载下一首封面，减少切换白屏。
/// 仅对 http(s):// 有效，本地封面无需预加载。
void preloadPlayerArtwork(String? url) {
  // 相邻歌曲只预取接口下发的 400 档；等它真正成为当前歌曲并 ready 后，
  // 播放页组件才按网络状况升级，避免预加载阶段与音频抢带宽。
  final displayUri = playerArtworkDisplayUri(url, highResolution: false);
  if (displayUri == null || displayUri.isEmpty) return;
  if (displayUri.startsWith('http://') || displayUri.startsWith('https://')) {
    preloadArtworkImage(CachedNetworkImageProvider(displayUri));
  }
}

/// 预热封面时始终监听ImageStream，网络/解码失败属于可回退的封面错误，
/// 不应作为未处理的Flutter异步错误上抛。
@visibleForTesting
void preloadArtworkImage(ImageProvider<Object> provider) {
  try {
    final stream = provider.resolve(const ImageConfiguration());
    late final ImageStreamListener listener;
    void removeListener() => stream.removeListener(listener);
    listener = ImageStreamListener(
      (_, _) => removeListener(),
      onError: (_, _) => removeListener(),
    );
    stream.addListener(listener);
  } catch (_) {
    // resolve失败与ImageStream失败同样不影响当前播放器或占位图。
  }
}

/// 当前门控下，新建的 [PlayerArtworkImage]（`highResolution: true`）实际会请求
/// 的封面档位。预热 / 就绪探测 / 占位预热全部走这一份判据，避免「预热 400、
/// 渲染 1440」的缓存键错档（键 = URL + 解码档位，错一档就等于白预热）。
///
/// `highResolution && artworkHighResolutionAllowed && !400-only`，与组件内
/// `_wantsHighResolution` 同式。
bool playerArtworkGateWantsHighResolution({bool highResolution = true}) =>
    highResolution &&
    artworkHighResolutionAllowed.value &&
    !artwork400OnlyEnabled.value;

/// 当前门控下 [PlayerArtworkImage] 实际会请求的显示 URL（可能为 null/空）。
String? playerArtworkGateDisplayUri(
  String? artworkUri, {
  bool highResolution = true,
}) {
  return playerArtworkDisplayUri(
    artworkUri,
    highResolution: playerArtworkGateWantsHighResolution(
      highResolution: highResolution,
    ),
  );
}

/// 解码档位：逻辑宽度 × devicePixelRatio，再量化进固定档位。
///
/// 与 [PlayerArtworkImage] 的 LayoutBuilder 同式；dpr / 宽度异常时回退
/// 1.0 / 200.0，宁可按 1 解，也不能按 0 解出空图。
int playerArtworkDecodeTierFor(double logicalWidth, double devicePixelRatio) {
  final dpr = devicePixelRatio.isFinite && devicePixelRatio > 0
      ? devicePixelRatio
      : 1.0;
  final width = logicalWidth.isFinite && logicalWidth > 0
      ? logicalWidth
      : 200.0;
  return _PlayerArtworkImageState._decodeTierFor(width * dpr);
}

/// 一次预热的目标：实际要请求的 URL + 量化后的解码档位。
///
/// 缓存键 = `URL@tier`。测试里用它钉住「预热键 == 组件渲染键」。
class _CoverPrewarmTarget {
  const _CoverPrewarmTarget(this.uri, this.tier);

  final String uri;
  final int tier;

  String get key => '$uri@$tier';
}

/// 解析本次预热目标；不该预热时返回 null。
///
/// [lowResPlaceholder] 为 true 时只解析高清装载期间组件 `_originalNetworkCover`
/// 占位图那一份（原 400 URL + 同档位）：只有高清 URL 与 400 URL 不同
/// （酷狗 400→1440）且未开 400-only 时才存在。
_CoverPrewarmTarget? _coverPrewarmTargetFor({
  required String? artworkUri,
  required double settledLogicalWidth,
  required double devicePixelRatio,
  bool lowResPlaceholder = false,
}) {
  final String? displayUri;
  if (lowResPlaceholder) {
    final low = artworkUri;
    final high = playerArtworkGateDisplayUri(artworkUri);
    if (high == null || low == null || high == low) return null;
    displayUri = low;
  } else {
    displayUri = playerArtworkGateDisplayUri(artworkUri);
  }
  if (displayUri == null || displayUri.isEmpty) return null;
  final tier = playerArtworkDecodeTierFor(settledLogicalWidth, devicePixelRatio);
  if (displayUri.startsWith('http://') || displayUri.startsWith('https://')) {
    return _CoverPrewarmTarget(displayUri, tier);
  }
  if (!lowResPlaceholder && displayUri.startsWith('file://')) {
    final file = File.fromUri(Uri.parse(displayUri));
    if (!file.existsSync()) return null;
    return _CoverPrewarmTarget(displayUri, tier);
  }
  return null;
}

/// 预热目标对应的 provider：复用 [ResizeImage.resizeIfNeeded] 与
/// [CachedNetworkImageProvider] / [FileImage]，与组件渲染走同一批工厂，
/// 保证键逐位相同。
ImageProvider<Object> _providerForPrewarmTarget(_CoverPrewarmTarget target) {
  final ImageProvider<Object> base = target.uri.startsWith('file://')
      ? FileImage(File.fromUri(Uri.parse(target.uri)))
      : CachedNetworkImageProvider(target.uri);
  return ResizeImage.resizeIfNeeded(target.tier, null, base);
}

/// ── 飞行封面的 GPU 纹理预热（真机定案的「笔 A」）───────────────────────────
///
/// **要治的是什么**：mini→full 封面形变的最坏帧里，GPU 位有 12~18ms 花在
/// 「大图第一次进 display list 时上传纹理」。第三、四轮拿阴影高斯模糊做过离屏预热并
/// 实测**无效**（`worst` 的 GPU 位原地不动），从而排除了「首次编译着色器」这一半——
/// 剩下的唯一可能就是上传本身。
///
/// **为什么必须真的画一次**：上传按 `ui.Image` 对象发生。`precacheImage` 与
/// [preloadPlayerArtwork] 都只把**解码结果**放进缓存，纹理要等第一次被栅格化引用时才
/// 创建——而那正好落在转场里的那一帧。
///
/// **缓存键必须与飞行层逐位相同**，否则只是白解第二份大图：飞行层是
/// [PlayerArtworkImage] 在 settled 宽度的盒子里渲染，宽度先经 [_decodeTierFor] 量化成
/// 档位，再交给 `CachedNetworkImage(memCacheWidth: tier)`；而 octo_image 内部把这个参数
/// 落成 `ResizeImage.resizeIfNeeded(memCacheWidth, memCacheHeight, provider)`
/// （`octo_image-2.1.2/lib/src/image/image.dart:203`）。所以这里复用**同一个工厂**，
/// 不手搓 `ResizeImage(...)`——上游改默认值时键会悄悄变掉，而键一变就等于没预热。
///
/// **只覆盖 http(s):// 与 file://**：`local://` / `content://` 的内嵌封面由
/// [PlayerArtworkImage] 的 State 异步提取字节，外部拿不到同一份 bytes，凑不出同一个
/// `MemoryImage` 键——宁可不预热，也不要解一份不同键的大图。
///
/// 返回值是**一行可直接进日志的状态**。上一轮阴影预热静默执行，判「无效」时连它到底
/// 跑没跑都没有证据（AGENTS 第 0 节第 1 条：判定必须以日志为准），这次把成败与原因都吐出来。
Future<String> prewarmPlayerArtworkTexture({
  required String? artworkUri,
  required double settledLogicalWidth,
  required double devicePixelRatio,
  bool lowResPlaceholder = false,
}) async {
  final uri = artworkUri;
  if (uri == null || uri.isEmpty) return 'skip:no-uri';
  final target = _coverPrewarmTargetFor(
    artworkUri: uri,
    settledLogicalWidth: settledLogicalWidth,
    devicePixelRatio: devicePixelRatio,
    lowResPlaceholder: lowResPlaceholder,
  );
  if (target == null) {
    if (lowResPlaceholder) return 'skip:placeholder-not-needed';
    // 剩下的两种可能：源类型不支持（内嵌封面），或 file:// 指向的文件不存在。
    final supported = uri.startsWith('http://') ||
        uri.startsWith('https://') ||
        uri.startsWith('file://');
    return supported ? 'skip:file-missing' : 'skip:embedded-source';
  }
  final provider = _providerForPrewarmTarget(target);
  ui.Image? image;
  try {
    image = await _resolveCoverImage(provider);
  } catch (e) {
    return 'fail:resolve $e';
  }
  if (image == null) return 'fail:resolve-empty';
  try {
    // 离屏画一次就够：dst 只要有一小块落在渲染目标内就不会被裁掉，源纹理整张上传；
    // 渲染目标只开 64×64，别为了预热再占一张全尺寸的中间图。
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImage(image, ui.Offset.zero, ui.Paint());
    final picture = recorder.endRecording();
    final offscreen = await picture.toImage(64, 64);
    picture.dispose();
    offscreen.dispose();
    // 源 `ui.Image` 属于图片缓存，**不 dispose**：飞行层随后要用的就是它。
    return 'ok tier=${target.tier} src=${image.width}x${image.height}';
  } catch (e) {
    return 'fail:upload $e';
  }
}

/// 与 [PlayerArtworkImage] 同一缓存键的封面 provider；不该预热时返回 null
/// （判据见 [prewarmPlayerArtworkTexture] 的说明）。
///
/// 档位与组件同一套门控：[playerArtworkGateWantsHighResolution]——Android 音频
/// ready 后组件会升级 1440，这里必须跟着升级，否则预热键与渲染键错档。
///
/// 单独拆出来是为了能被测试直接钉住「键是不是同一个」——这是整条预热唯一的前提，
/// 靠读日志反推要等一轮真机。
@visibleForTesting
ImageProvider<Object>? coverPrewarmProviderFor({
  required String? artworkUri,
  required double settledLogicalWidth,
  required double devicePixelRatio,
  bool lowResPlaceholder = false,
}) {
  final target = _coverPrewarmTargetFor(
    artworkUri: artworkUri,
    settledLogicalWidth: settledLogicalWidth,
    devicePixelRatio: devicePixelRatio,
    lowResPlaceholder: lowResPlaceholder,
  );
  return target == null ? null : _providerForPrewarmTarget(target);
}

/// 预热缓存键（`displayUri@tier`），供预热协调器去重 / 重试；不该预热时返回
/// null。与 [coverPrewarmProviderFor] 同一套解析，键必然一致。
String? coverPrewarmKeyFor({
  required String? artworkUri,
  required double settledLogicalWidth,
  required double devicePixelRatio,
  bool lowResPlaceholder = false,
}) {
  return _coverPrewarmTargetFor(
    artworkUri: artworkUri,
    settledLogicalWidth: settledLogicalWidth,
    devicePixelRatio: devicePixelRatio,
    lowResPlaceholder: lowResPlaceholder,
  )?.key;
}

/// 把 provider 解析成 `ui.Image`（成功）或 null（失败）。
///
/// 刻意**不设超时**：`Future.timeout` 会留下 pending Timer，把与本条线无关的
/// widget 测试判成失败（本仓踩过一次）。真机上 resolve 要么成功要么走 onError。
Future<ui.Image?> _resolveCoverImage(ImageProvider<Object> provider) {
  final completer = Completer<ui.Image?>();
  late final ImageStream stream;
  late final ImageStreamListener listener;
  void finish(ui.Image? image) {
    if (completer.isCompleted) return;
    stream.removeListener(listener);
    completer.complete(image);
  }

  stream = provider.resolve(const ImageConfiguration());
  listener = ImageStreamListener(
    (ImageInfo info, _) => finish(info.image),
    onError: (_, _) => finish(null),
  );
  stream.addListener(listener);
  return completer.future;
}

/// 封面是否已就绪（同键解码缓存命中，渲染首帧即有图）。
///
/// 与 [PlayerArtworkImage] 渲染**同键**：宽度经 [_decodeTierFor] 量化成档位后
/// 交给 `CachedNetworkImage(memCacheWidth: tier)`，octo_image 内部落成
/// `ResizeImage.resizeIfNeeded(tier, null, provider)`——所以这里复用同一个工厂
/// [coverPrewarmProviderFor] 解析，避免「探测一份、渲染另一份」的键漂移
/// （与 [prewarmPlayerArtworkTexture] 同源的理由；`CachedNetworkImageProvider
/// .obtainKey` 不读 configuration，空配置与渲染层的环境配置同键）。
///
/// 未命中时本次 resolve 即开始加载，完成时返回 true——顺带把解码结果放进缓存，
/// 渲染层随后同键命中，不会重复取数。
///
/// 内嵌封面（local://、content://）外部拿不到同一份字节，无法探测，按就绪返回
/// true（其读取走本地文件/Isolate，通常一帧内完成，由渲染层自行兜底）。
Future<bool> isPlayerArtworkReady({
  required String? artworkUri,
  required double settledLogicalWidth,
  required double devicePixelRatio,
}) async {
  final provider = coverPrewarmProviderFor(
    artworkUri: artworkUri,
    settledLogicalWidth: settledLogicalWidth,
    devicePixelRatio: devicePixelRatio,
  );
  // 探测不了的类型（内嵌封面 / 不存在的 file://）：按就绪处理。
  if (provider == null) return true;
  final image = await _resolveCoverImage(provider);
  return image != null;
}

/// 解析封面为 `ui.Image` 位图句柄（与渲染/预热**同键**，见
/// [coverPrewarmProviderFor]），供低分辨率模糊快照等二次加工使用。
///
/// 返回的位图属于图片缓存（[ImageStreamCompleter] 持有），调用方**不得**
/// `dispose`；用完 `image.dispose()` 会破坏缓存中其他消费者的引用计数。
/// 探测不了的源（内嵌封面 / file:// 缺失 / 解析失败）返回 null，
/// 调用方退回既有渲染路径。
Future<ui.Image?> resolvePlayerArtworkImage({
  required String? artworkUri,
  required double settledLogicalWidth,
  required double devicePixelRatio,
}) async {
  final provider = coverPrewarmProviderFor(
    artworkUri: artworkUri,
    settledLogicalWidth: settledLogicalWidth,
    devicePixelRatio: devicePixelRatio,
  );
  if (provider == null) return null;
  return _resolveCoverImage(provider);
}
