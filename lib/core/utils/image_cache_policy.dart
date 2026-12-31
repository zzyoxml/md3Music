import 'package:flutter/painting.dart';

import '../build_flags.dart';

/// tv: TV 低内存设备保留的解码图片缓存上限（条目数 / 字节数）。
///
/// Flutter 默认 1000 张 / 100 MiB。在 824 MB RAM 的 32 位 Android TV 上，
/// 这片缓存叠加 Skia 图形内存会把进程推到 250~440 MB，引发 GC 风暴、
/// 输入 ANR，切出时还会被系统回收（2026-12-30 投影仪日志实测）。
/// TV 构建保留「首屏 + 回访」所需的小预算即可。
const int kTvImageCacheMaxEntries = 300;
const int kTvImageCacheMaxBytes = 32 << 20;

/// 在 `runApp` 前调用：TV 构建收紧 [PaintingBinding.instance.imageCache] 上限。
///
/// 非 TV（const false，AOT 折叠）不做任何改动，手机 / Windows 维持 Flutter 默认。
/// [cache] 仅供单测注入独立实例。
void applyImageCachePolicy({ImageCache? cache}) {
  if (!kTvBuild) return;
  final target = cache ?? PaintingBinding.instance.imageCache;
  target
    ..maximumSize = kTvImageCacheMaxEntries
    ..maximumSizeBytes = kTvImageCacheMaxBytes;
}
