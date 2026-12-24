import '../platform_capabilities.dart';

/// 播放页/Windows 默认使用的高清封面档位。
const int kPlayerArtworkHighResolution = 1440;

/// Windows 默认所有缩略图与封面直接使用 1440 档，不走「先 400 再升级」。
bool get useDirectHighResolutionArtwork => isWindowsDesktop;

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

/// 把酷狗 `stdmusic/<size>/...` 的尺寸段降回 400（仅在 Windows 上被解析器
/// 提前换成 1440 后，用户显式开启「降低封面画质为 400」或降级兜底时使用）。
String? playerArtworkLowResolutionUri(String? raw) {
  if (raw == null || raw.isEmpty) return raw;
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
  if (size == null || size == 400) return raw;
  final downgraded = List<String>.of(segments);
  downgraded[index + 1] = '400';
  return uri.replace(pathSegments: downgraded).toString();
}

/// 按平台解析接口下发的封面地址（`{size}` 占位或已带 400 档）：
/// - Windows：默认直接换算到 1440 档，缩略图/封面一步到位；
/// - 其他平台：保持原有 400/200/480 等档位规则不变。
String resolveArtworkUriForPlatform(String raw, {int fallbackSize = 400}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return raw;
  if (useDirectHighResolutionArtwork) {
    final filled = trimmed.contains('{size}')
        ? trimmed.replaceAll('{size}', '$kPlayerArtworkHighResolution')
        : trimmed;
    return playerArtworkDisplayUri(filled, highResolution: true) ?? filled;
  }
  if (!trimmed.contains('{size}')) return raw;
  return trimmed.replaceAll('{size}', '$fallbackSize');
}
