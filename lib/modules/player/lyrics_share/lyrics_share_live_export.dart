/// 歌词分享卡片 → 实况照片（Android Motion Photo 1.0）的导出辅助。
///
/// 链路：`LyricsShareCard(animationTimeMs: …)` 逐帧渲染出 RGBA →
/// Android `LivePhotoPlugin`（`android/.../LivePhotoPlugin.kt`）编 H.264 + AAC →
/// 静态卡片 PNG 转 JPEG 作主图，插 XMP APP1 后追加 mp4 → `*_MP.jpg`。
///
/// 本文件放纯逻辑（XMP / 字节组装 / 文件名）与平台通道、音频来源解析，方便单测。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/services/image_gallery_saver.dart';
import '../../../core/services/media_store_service.dart';
import '../../../data/models/song.dart';
import '../../../providers/player_provider.dart';
import '../../../services/kugou_api/kugou_api_client.dart';
import '../../../services/kugou_api/kugou_models.dart';
import '../../share/share_card_export.dart';

/// 实况视频帧率。
const int livePhotoFps = 30;

/// 逐帧抓图的 pixelRatio（shape 逻辑尺寸 × 2：story 720×1280 / square 720×720 / wide 960×540）。
const double livePhotoPixelRatio = 2.0;

/// Motion Photo 1.0 的 Camera XMP（Google 命名空间）。
///
/// [videoLength] 是追加在 JPEG 之后的 mp4 字节数（Container Item:Length）；
/// [stillTimeUs] 是主图对应的视频帧时间戳（微秒）。
String buildLivePhotoXmp({required int videoLength, required int stillTimeUs}) {
  return '<x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Adobe XMP Core">'
      '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
      '<rdf:Description rdf:about="" '
      'xmlns:GCamera="http://ns.google.com/photos/1.0/camera/" '
      'xmlns:Container="http://ns.google.com/photos/1.0/container/" '
      'xmlns:Item="http://ns.google.com/photos/1.0/container/item/" '
      'GCamera:MotionPhoto="1" '
      'GCamera:MotionPhotoVersion="1" '
      'GCamera:MotionPhotoPresentationTimestampUs="$stillTimeUs">'
      '<Container:Directory><rdf:Seq>'
      '<rdf:li rdf:parseType="Resource">'
      '<Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary" '
      'Item:Length="0" Item:Padding="0"/>'
      '</rdf:li>'
      '<rdf:li rdf:parseType="Resource">'
      '<Container:Item Item:Mime="video/mp4" Item:Semantic="MotionPhoto" '
      'Item:Length="$videoLength" Item:Padding="0"/>'
      '</rdf:li>'
      '</rdf:Seq></Container:Directory>'
      '</rdf:Description></rdf:RDF></x:xmpmeta>';
}

/// 组装 Motion Photo 1.0 单文件：JPEG（SOI 后插 APP1 XMP）+ 追加 mp4。
///
/// XMP 段插在 SOI 及其后已有的 APPn 段之后、其余数据之前；mp4 原样接在 JPEG 末尾。
Uint8List buildMotionPhotoBytes({
  required Uint8List jpeg,
  required Uint8List mp4,
  required int stillTimeUs,
}) {
  if (jpeg.length < 2 || jpeg[0] != 0xFF || jpeg[1] != 0xD8) {
    throw ArgumentError('封面不是 JPEG 数据');
  }
  if (mp4.isEmpty) throw ArgumentError('视频为空');

  final xmp = buildLivePhotoXmp(videoLength: mp4.length, stillTimeUs: stillTimeUs);
  final payload = <int>[
    ...ascii.encode('http://ns.adobe.com/xap/1.0/'),
    0x00,
    ...utf8.encode(xmp),
  ];
  if (payload.length + 2 > 0xFFFF) {
    throw StateError('XMP 数据过长');
  }
  final segment = Uint8List(payload.length + 4);
  segment[0] = 0xFF;
  segment[1] = 0xE1;
  segment[2] = (payload.length + 2) >> 8;
  segment[3] = (payload.length + 2) & 0xFF;
  segment.setRange(4, segment.length, payload);

  var insertAt = 2;
  while (insertAt + 4 <= jpeg.length && jpeg[insertAt] == 0xFF) {
    final marker = jpeg[insertAt + 1];
    if (marker < 0xE0 || marker > 0xEF) break;
    final length = (jpeg[insertAt + 2] << 8) | jpeg[insertAt + 3];
    if (length < 2) break;
    insertAt += 2 + length;
  }

  final builder = BytesBuilder(copy: false)
    ..add(Uint8List.sublistView(jpeg, 0, insertAt))
    ..add(segment)
    ..add(Uint8List.sublistView(jpeg, insertAt))
    ..add(mp4);
  return builder.takeBytes();
}

/// 实况照片文件名：以 `_MP.jpg` 结尾（Motion Photo 1.0 规范要求的 `*MP.jpg` 模式）。
///
/// 总长控制在 `ImageSaverPlugin` 的 60 字符上限内，避免 `_MP` 后缀被截掉。
String livePhotoFileName(String songLabel) {
  final stem = ShareCardExporter.safeFileName(
    songLabel,
    fallback: '歌词卡片',
    extension: 'jpg',
  );
  var base = stem.substring(0, stem.length - '.jpg'.length).trim();
  if (base.length > 44) {
    base = base.substring(0, 44).trim();
  }
  return 'MD3Music_${base}_MP.jpg';
}

/// 静态卡片 RGBA 原始像素 → JPEG（q=92），作 Motion Photo 的 Primary 主图。
///
/// 比先 `capturePng` 再 `decodePng` 少一次 PNG 编解码（1080×1920 下可省 ~1s）。
Uint8List livePhotoCoverJpegFromRgba(
  Uint8List rgba, {
  required int width,
  required int height,
}) {
  if (rgba.length < width * height * 4) {
    throw ArgumentError('RGBA 长度不足: ${rgba.length} < ${width * height * 4}');
  }
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    order: img.ChannelOrder.rgba,
  );
  return img.encodeJpg(image, quality: 92);
}

/// 截取 [boundaryKey] 对应 RepaintBoundary 的 RGBA 原始像素。
Future<Uint8List> captureCardRgba(
  GlobalKey boundaryKey, {
  required double pixelRatio,
}) async {
  final object = boundaryKey.currentContext?.findRenderObject();
  if (object is! RenderRepaintBoundary) {
    throw StateError('歌词卡片尚未完成布局');
  }
  if (object.debugNeedsPaint) {
    await WidgetsBinding.instance.endOfFrame;
  }
  final image = await object.toImage(pixelRatio: pixelRatio);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null || data.lengthInBytes == 0) {
      throw StateError('无法读取卡片像素');
    }
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
  }
}

/// 解析实况片段用的本地音频文件路径；拿不到返回 null（调用方决定是否无声兜底）。
///
/// 顺序：本地歌曲 `song.localPath` → 「边听边存」缓存（公开钩子
/// [PlayerProvider.resolveLocalAudioPath]）→ 在线歌曲解析 128k 链接并整首下载
/// 到临时文件（片段 ≤10s，整首下载最简单）。
Future<String?> resolveLivePhotoAudioPath(Song song) async {
  final local = song.localPath;
  if (local != null && local.isNotEmpty) {
    var path = local;
    if (path.startsWith('content://')) {
      try {
        path = await MediaStoreService.resolveLocalPath(path) ?? '';
      } catch (_) {
        path = '';
      }
    }
    if (path.isNotEmpty && FileSystemEntity.isFileSync(path)) return path;
  }
  if (!song.isOnline) return null;
  // 之前下载过的音频直接复用（同曲再次导出不再重新下载整首）。
  try {
    final dir = await getTemporaryDirectory();
    final cachedTemp = File(
      '${dir.path}${Platform.pathSeparator}live_photo_audio_${song.id}.m4a',
    );
    if (cachedTemp.existsSync() && cachedTemp.lengthSync() > 0) {
      return cachedTemp.path;
    }
  } catch (_) {
    // 取不到临时目录就继续走正常解析
  }

  final resolveLocal = PlayerProvider.resolveLocalAudioPath;
  if (resolveLocal != null) {
    final qualities = <String>{
      if ((song.quality ?? '').isNotEmpty) song.quality!,
      KugouQuality.standard,
      KugouQuality.high,
      KugouQuality.lossless,
    };
    for (final quality in qualities) {
      try {
        final cached = await resolveLocal(song.id, quality);
        if (cached != null &&
            cached.isNotEmpty &&
            FileSystemEntity.isFileSync(cached)) {
          return cached;
        }
      } catch (_) {
        // 换下一个音质继续试
      }
    }
  }

  try {
    final result = await KugouApiClient().getSongUrlWithFallback(
      song.id,
      quality: KugouQuality.standard,
      albumId: song.albumId,
      albumAudioId: song.albumAudioId,
    );
    if (result == null || result.url.isEmpty || result.isTrial) return null;
    final response = await http
        .get(Uri.parse(result.url))
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
    final dir = await getTemporaryDirectory();
    final file = File(
      '${dir.path}${Platform.pathSeparator}live_photo_audio_${song.id}.m4a',
    );
    await file.writeAsBytes(response.bodyBytes, flush: true);
    return file.path;
  } catch (_) {
    return null;
  }
}

/// 把组装好的 Motion Photo 字节保存进系统相册（复用图片保存通道：`Pictures/MD3Music`）。
Future<String> saveLivePhotoBytes(Uint8List bytes, {required String fileName}) {
  return ImageGallerySaver.saveImageBytesToGallery(bytes, fileName: fileName);
}

/// 通过系统分享面板分享 Motion Photo 单文件（`image/jpeg`）。
Future<ShareCardExportResult> shareLivePhotoBytes(
  Uint8List bytes, {
  required String fileName,
  String? text,
  Rect? sharePositionOrigin,
}) async {
  final tempDir = await getTemporaryDirectory();
  final file = File('${tempDir.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(bytes, flush: true);
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile(file.path, mimeType: 'image/jpeg')],
      text: text,
      sharePositionOrigin: sharePositionOrigin,
    ),
  );
  return ShareCardExportResult(ShareCardExportStatus.shared, path: file.path);
}

/// `LivePhotoPlugin` 的平台通道封装（`com.md3music.md3music/live_photo`）。
class LivePhotoEncoderChannel {
  const LivePhotoEncoderChannel._();

  static const MethodChannel _channel =
      MethodChannel('com.md3music.md3music/live_photo');

  /// 开始一个编码会话；返回临时 mp4 路径与是否带上了音轨。
  static Future<LivePhotoBeginResult> begin({
    required int width,
    required int height,
    required int fps,
    required int durationMs,
    required String fileName,
    String? audioPath,
    int audioStartMs = 0,
    int audioEndMs = 0,
    int bitrate = 0,
  }) async {
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>('begin', {
      'width': width,
      'height': height,
      'fps': fps,
      'durationMs': durationMs,
      'bitrate': bitrate,
      'audioPath': audioPath,
      'audioStartMs': audioStartMs,
      'audioEndMs': audioEndMs,
      'fileName': fileName,
    });
    return LivePhotoBeginResult(
      path: raw?['path'] as String? ?? '',
      audioIncluded: raw?['audioIncluded'] as bool? ?? false,
    );
  }

  static Future<void> pushFrame(Uint8List rgba) =>
      _channel.invokeMethod<void>('pushFrame', {'rgba': rgba});

  static Future<LivePhotoFinishResult> finish() async {
    final raw = await _channel.invokeMethod<Map<Object?, Object?>>('finish');
    return LivePhotoFinishResult(
      path: raw?['path'] as String? ?? '',
      audioIncluded: raw?['audioIncluded'] as bool? ?? false,
      frameCount: raw?['frameCount'] as int? ?? 0,
    );
  }

  static Future<void> cancel() => _channel.invokeMethod<void>('cancel');
}

class LivePhotoBeginResult {
  const LivePhotoBeginResult({required this.path, required this.audioIncluded});

  final String path;
  final bool audioIncluded;
}

class LivePhotoFinishResult {
  const LivePhotoFinishResult({
    required this.path,
    required this.audioIncluded,
    required this.frameCount,
  });

  final String path;
  final bool audioIncluded;
  final int frameCount;
}