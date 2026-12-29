/// 分享卡片统一导出：将 RepaintBoundary 渲染为 PNG，并分流到相册/文件/分享。
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/services/image_gallery_saver.dart';

enum ShareCardExportStatus { shared, savedToFile, savedToGallery, cancelled }

class ShareCardExportResult {
  const ShareCardExportResult(this.status, {this.path});

  final ShareCardExportStatus status;
  final String? path;
}

class ShareCardExporter {
  const ShareCardExporter._();

  /// 把已渲染的边界截成 PNG 字节；调用方需保证卡片当前可见且有尺寸。
  static Future<Uint8List> capturePng(
    GlobalKey boundaryKey, {
    double pixelRatio = 3,
  }) async {
    await WidgetsBinding.instance.endOfFrame;
    final object = boundaryKey.currentContext?.findRenderObject();
    if (object is! RenderRepaintBoundary) {
      throw StateError('分享卡片尚未完成布局');
    }
    if (object.debugNeedsPaint) {
      await WidgetsBinding.instance.endOfFrame;
    }
    final image = await object.toImage(
      pixelRatio: pixelRatio.clamp(1, 4).toDouble(),
    );
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null || data.lengthInBytes == 0) {
        throw StateError('无法生成图片');
      }
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  }

  /// 清洗成可落盘的文件名（保留中文，替换各平台非法字符）。
  static String safeFileName(
    String raw, {
    String fallback = 'share',
    String extension = 'png',
  }) {
    var name = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    name = name.replaceAll(RegExp(r'[ .]+$'), '');
    if (name.isEmpty) name = fallback;
    if (name.length > 64) name = name.substring(0, 64).trim();
    return '$name.$extension';
  }

  /// 保存 PNG：Android 走系统相册，桌面走保存对话框；用户取消返回 null。
  static Future<String?> savePng(
    Uint8List bytes, {
    required String fileName,
  }) async {
    final safeName = safeFileName(fileName);
    if (!kIsWeb && Platform.isAndroid) {
      return ImageGallerySaver.saveImageBytesToGallery(
        bytes,
        fileName: safeName,
      );
    }
    final location = await getSaveLocation(
      suggestedName: safeName,
      acceptedTypeGroups: const [
        XTypeGroup(label: 'PNG 图片', extensions: ['png']),
      ],
    );
    if (location == null) return null;
    final file = File(location.path);
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  /// 分享 PNG：Android 调系统分享；桌面端回退为保存文件（便携版更稳定）。
  static Future<ShareCardExportResult> sharePng(
    Uint8List bytes, {
    required String fileName,
    String? text,
    Rect? sharePositionOrigin,
  }) async {
    final safeName = safeFileName(fileName);
    if (!kIsWeb && Platform.isAndroid) {
      final tempDir = await getTemporaryDirectory();
      final file = File('${tempDir.path}${Platform.pathSeparator}$safeName');
      await file.writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'image/png')],
          text: text,
          sharePositionOrigin: sharePositionOrigin,
        ),
      );
      return ShareCardExportResult(
        ShareCardExportStatus.shared,
        path: file.path,
      );
    }
    final path = await savePng(bytes, fileName: safeName);
    if (path == null) {
      return const ShareCardExportResult(ShareCardExportStatus.cancelled);
    }
    return ShareCardExportResult(
      ShareCardExportStatus.savedToFile,
      path: path,
    );
  }
}