import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';

/// 自定义壁纸的本地视频播放器：**全应用唯一一个控制器**。
///
/// ## 为什么必须是单例
///
/// 壁纸层不只有一个：`app.dart` 的全局背景层、车机模式的
/// `PlayerPanelBaseLayer`、路由转场期间的内嵌层、设置页的实时预览，
/// 各自都会构建一份壁纸。图片时代每层共享同一个已解码的 `ImageProvider`
/// （零额外成本），但视频每建一个控制器就开一路解码器 + 一块外部纹理：
/// 四层就是四路解码，中低端设备会直接卡死。所以这里只持有**一个**
/// [VideoPlayerController]，各层通过 [controller] 这个 [ValueNotifier]
/// 共享同一块纹理渲染（多个 `Texture` 引用同一 id 是允许的）。
///
/// ## 引用计数
///
/// 各层用 [acquire] / [release] 登记需求并上报自己期望的路径，只要还有
/// 持有者要播视频就保持播放；最后一个持有者离开才销毁控制器。这样
/// 「路由转场结束、临时内嵌层卸载」不会抢先杀掉全局那一路。
///
/// ## 静音 / 不抢焦点 / 不阻止息屏
///
/// 壁纸只做视觉：`setVolume(0)` + `mixWithOthers: true` 绝不打断音乐；
/// `preventsDisplaySleepDuringVideoPlayback: false` 不阻止息屏，否则一块
/// 壁纸会让手机永远亮屏。
///
/// ## 为什么必须做「编码门禁」（2026-12-15 实测）
///
/// 视频壁纸用的是 `video_player_win`（Windows 上是 Media Foundation
/// `IMFMediaEngine`）。它按**源分辨率**逐帧解码 + `TransferVideoFrame`
/// 到 D3D 纹理，且帧循环是 `WaitForVBlank` 驱动的（每个垂直同步都跑一遍），
/// 没有「只解一张」「降分辨率解」的开关。
///
/// 实测（i5-10400，无 AV1 硬解单元）：一段 **AV1 2854×1606** 的 9 秒壁纸
/// 让进程稳定占用 **489%~574% 单核**（约整机 44%），而同一路径换成图片壁纸
/// 只有 **0.9%**；把窗口最小化后仍是 489% —— 说明开销全在**软解线程**上，
/// 与 UI 重建、模糊、透明度都无关（`av1decodermft_store.dll` 被加载，
/// 即 Media Foundation 的 AV1 软件解码器）。
///
/// 因此这里先按 **stsd 编码**做门禁：只接受本机能硬解的 H.264 / HEVC
/// （`avc1`/`avc3`/`hvc1`/`hev1`）。AV1 之类的编码在没有硬件解码单元的机器上
/// 会稳定烧掉半个 CPU，属「支持但不推荐」——直接回落默认壁纸，
/// 不静默起软解。判据只在**首次装载前**读一次 moov，成本可忽略。
///
/// ## 为什么必须在窗口不可见时释放
///
/// 上面的实测同时给出另一个结论：**最小化后 CPU 不降**。插件帧循环不知道
/// 窗口被隐藏，仍然按 vblank 逐帧解码 + 上传纹理。所以窗口最小化 / 收进托盘 /
/// 失去激活时直接销毁控制器（[windowVisible]），回到可见再重建。
/// 这一条是「挂机听歌但壁纸视频空转半个 CPU」的唯一有效解法。
class WallpaperVideo with WidgetsBindingObserver {
  WallpaperVideo._();

  static final WallpaperVideo instance = WallpaperVideo._();

  /// 支持的视频后缀：只做**本地 MP4**，其它格式一律仍按图片处理。
  static const List<String> extensions = ['.mp4'];

  /// 能走硬件解码的 stsd 编码候选（**待探测**，不是白名单）。
  ///
  /// 是否真的放行由 [hardwareDecoderSupport] 决定：Windows 上问 Media
  /// Foundation 本机有没有该编码的硬解 MFT（11 代 Xe 核显起 AV1 才有硬解），
  /// 其它平台按平台已知能力处理。这里只列出「值得探测」的编码。
  ///
  /// 为什么不能写死白名单：AV1 硬解从 Intel 11 代 Xe / NVIDIA RTX 30 /
  /// AMD RDNA3 起才有，写死拒绝会误杀新机器；写死放行又会让老机器用软解
  /// 把 CPU 打满（实测 533% 单核）。
  static const List<String> probedCodecs = [
    'avc1',
    'avc3',
    'hvc1',
    'hev1',
    'av01',
    'vp09',
  ];

  /// 硬解能力缓存（编码 → 是否可硬解）。
  ///
  /// 探测发生在装载前，窗口隐藏/显示会反复重建控制器，不能每次都问系统。
  static final Map<String, bool> _hardwareSupport = <String, bool>{};

  /// 查询一个编码在本机是否可硬解。
  ///
  /// Windows：调用原生 `queryHardwareVideoDecoders`（MFTEnumEx +
  /// MFT_ENUM_FLAG_HARDWARE，只认硬解 MFT）。其它平台返回 true ——
  /// Android/TV 的 `video_player` 走 ExoPlayer/平台解码器，硬解与否由系统按
  /// 自身能力选择，且手机端壁纸视频不是功耗主因，不做额外门禁。
  static Future<bool> hardwareDecoderSupport(String codec) async {
    final cached = _hardwareSupport[codec];
    if (cached != null) return cached;
    if (!Platform.isWindows) {
      _hardwareSupport[codec] = true;
      return true;
    }
    var supported = false;
    try {
      final reply = await const MethodChannel(
        'md3music/window_tray',
      ).invokeMethod<String>('queryHardwareVideoDecoders', <String, Object>{
        'codecs': codec,
      });
      if (reply != null) {
        // 返回 `"支持1,支持2|不支持1"`：竖线前是可硬解的一组。
        final supportedGroup = reply.split('|').first;
        supported = supportedGroup
            .split(',')
            .any((item) => item.trim() == codec);
      }
    } on MissingPluginException {
      // 测试环境 / 旧 runner 没有该接口：按「未知」处理，放行交给平台报错，
      // 避免把正常素材误杀成默认壁纸。
      supported = true;
    } on PlatformException catch (error) {
      debugPrint('[WallpaperVideo] 硬解探测失败（$codec）：$error');
      supported = true;
    }
    _hardwareSupport[codec] = supported;
    return supported;
  }

  /// 路径是否属于视频壁纸（大小写不敏感）。
  static bool isVideoPath(String? path) {
    if (path == null || path.isEmpty) return false;
    final lower = path.toLowerCase();
    for (final ext in extensions) {
      if (lower.endsWith(ext)) return true;
    }
    return false;
  }

  /// 窗口是否可见（最小化 / 收进托盘 / 隐藏 均为 false）。
  ///
  /// Windows 原生 runner 通过 `md3music/window_tray` 的
  /// `onWindowVisibility` 上报（见 [handleNativeCall]）；其它平台恒 true，
  /// 由 [WidgetsBindingObserver] 的应用生命周期兜底。
  static final ValueNotifier<bool> windowVisible = ValueNotifier<bool>(true);

  /// 分发原生 `md3music/window_tray` 通道里与本服务相关的入站调用。
  ///
  /// 返回 true 表示已消费（调用方不必再按 `requestQuit` 处理）。
  static bool handleNativeCall(MethodCall call) {
    if (call.method != 'onWindowVisibility') return false;
    final args = call.arguments;
    if (args is bool) {
      windowVisible.value = args;
    } else if (args is Map) {
      windowVisible.value = args['visible'] == true;
    }
    instance._onVisibilityChanged();
    return true;
  }

  /// 当前共享控制器；null = 未就绪（初始化中 / 已销毁 / 失败）。
  ///
  /// 渲染层只需看它：非 null 且 `isInitialized && !hasError` 才画视频，
  /// 否则画内置默认壁纸。
  final ValueNotifier<VideoPlayerController?> controller =
      ValueNotifier<VideoPlayerController?>(null);

  /// 最近一次装载被判为「本机不解码」的原因（null = 没有此类情况）。
  ///
  /// 渲染层不消费它，只供设置页在换素材时给一句诊断提示 —— 不做推广。
  final ValueNotifier<String?> unsupportedReason = ValueNotifier<String?>(null);

  /// 持有者 → 该持有者期望的路径（'' 表示该持有者不需要视频）。
  final Map<Object, String> _holders = <Object, String>{};

  /// 已成功装载的路径。
  String? _loadedPath;

  /// 异步初始化竞态守卫。
  int _version = 0;

  bool _appActive = true;
  bool _observing = false;

  /// 由各持有者汇总出的期望路径：只要有一个持有者要播视频就用它。
  String? get _desiredPath {
    for (final path in _holders.values) {
      if (isVideoPath(path)) return path;
    }
    return null;
  }

  /// 登记一个持有者并上报其期望路径。
  void acquire(Object holder, String? path) {
    _ensureObserver();
    final next = path ?? '';
    if (_holders[holder] == next) return;
    _holders[holder] = next;
    // ignore: discarded_futures
    _sync();
  }

  /// 撤销登记；最后一个持有者离开时销毁控制器。
  void release(Object holder) {
    if (_holders.remove(holder) == null) return;
    // ignore: discarded_futures
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        if (_appActive) return;
        _appActive = true;
        _onVisibilityChanged();
      case AppLifecycleState.inactive:
        // 下拉通知栏 / 权限框只是 inactive，渲染表面仍然有效，不重建。
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        if (!_appActive) return;
        _appActive = false;
        _onVisibilityChanged();
    }
  }

  void _onVisibilityChanged() {
    // ignore: discarded_futures
    _sync();
  }

  void _ensureObserver() {
    if (_observing) return;
    _observing = true;
    WidgetsBinding.instance.addObserver(this);
  }

  /// 只有「应用在前台」并且「窗口可见」时才需要真正解码。
  bool get _shouldPlay => _appActive && windowVisible.value;

  /// 把实际播放状态对齐到「期望路径 × 前/后台 × 窗口可见性」。
  Future<void> _sync() async {
    final target = _shouldPlay ? _desiredPath : null;
    if (target == _loadedPath &&
        (target == null || controller.value != null)) {
      return;
    }
    final version = ++_version;
    await _teardown();
    if (version != _version || target == null) return;
    if (!File(target).existsSync()) {
      // 用户删了文件：控制器保持 null，渲染层回落内置默认壁纸，不留黑屏。
      debugPrint('[WallpaperVideo] 文件不存在，回落默认壁纸：$target');
      return;
    }
    // 编码门禁：本机没有该编码的**硬件**解码器时直接回落默认壁纸，
    // 不静默去起软件解码把 CPU 打满（AV1 软解实测 533% 单核）。
    // 判据来自运行时探测（Windows = MFTEnumEx + MFT_ENUM_FLAG_HARDWARE），
    // 因此 11 代以后带 AV1 硬解的机器会正常放行走硬解。
    final codec = readMp4VideoCodec(target);
    if (codec != null && !await hardwareDecoderSupport(codec)) {
      unsupportedReason.value = codec;
      debugPrint(
        '[WallpaperVideo] 本机无该编码的硬件解码器（stsd=$codec），'
        '回落默认壁纸：$target',
      );
      return;
    }
    unsupportedReason.value = null;
    // 候选控制器在接纳前由本地变量拥有：初始化/静音/循环任一步失败都必须释放，
    // 否则会泄漏一路解码器 + 纹理（与 DynamicCoverView 同一范式）。
    VideoPlayerController? candidate;
    try {
      final created = VideoPlayerController.file(
        File(target),
        videoPlayerOptions: VideoPlayerOptions(
          mixWithOthers: true,
          preventsDisplaySleepDuringVideoPlayback: false,
        ),
      );
      candidate = created;
      await created.initialize();
      // 壁纸只做视觉：必须先静音再播放，否则起播瞬间会漏一声。
      await created.setVolume(0);
      await created.setLooping(true);
      created.addListener(_onControllerValue);
      await created.play();
      if (version != _version) {
        created.removeListener(_onControllerValue);
        candidate = null;
        try {
          await created.dispose();
        } catch (_) {}
        return;
      }
      _loadedPath = target;
      controller.value = created;
      candidate = null; // 所有权移交 [controller]
    } catch (error) {
      final failed = candidate;
      candidate = null;
      if (failed != null) {
        failed.removeListener(_onControllerValue);
        try {
          await failed.dispose();
        } catch (_) {}
      }
      if (version == _version) {
        debugPrint('[WallpaperVideo] 初始化失败（$target）：$error');
      }
    }
  }

  /// 播放中报错（解码器被抢占 / 文件被删 / 表面失效）→ 销毁控制器，
  /// 渲染层随即回落默认壁纸，绝不把错误态继续渲染成一块黑屏。
  ///
  /// 刻意**不**自动重建：重建失败会形成「报错→重建→报错」的死循环，
  /// 下次前后台切换或重新选择素材时再试即可。
  void _onControllerValue() {
    final current = controller.value;
    if (current == null || !current.value.hasError) return;
    debugPrint('[WallpaperVideo] 播放错误：${current.value.errorDescription}');
    _version++;
    // ignore: discarded_futures
    _teardown();
  }

  Future<void> _teardown() async {
    final current = controller.value;
    controller.value = null;
    _loadedPath = null;
    if (current == null) return;
    current.removeListener(_onControllerValue);
    try {
      await current.dispose();
    } catch (_) {}
  }

  /// 读取 mp4 的视频编码（stsd 里视频 sample entry 的 4 字节类型）。
  ///
  /// 只解析顶层 box 找到 `moov`，再在其中定位 `stsd` 后读第一个 entry 的
  /// 类型（`stsd` 前 8 字节是 version/flags + entry_count）。读不到返回 null，
  /// 此时按「未知编码」放行 —— 宁可让平台自己报错，也不误杀正常素材。
  ///
  /// 成本：只 seek + 读 moov（通常几百字节~几 KB），不解码任何像素。
  static String? readMp4VideoCodec(String path) {
    RandomAccessFile? raf;
    try {
      raf = File(path).openSync();
      final length = raf.lengthSync();
      if (length < 16) return null;
      var offset = 0;
      while (offset + 8 <= length) {
        raf.setPositionSync(offset);
        final header = raf.readSync(8);
        if (header.length < 8) return null;
        final size = _readUint32(header, 0);
        final type = String.fromCharCodes(header.sublist(4, 8));
        if (type == 'moov') {
          final end = size == 0 ? length : offset + size;
          return _findStsdCodec(raf, offset + 8, end);
        }
        if (size == 1) {
          // 64 位 largesize：再读 8 字节
          raf.setPositionSync(offset + 8);
          final large = raf.readSync(8);
          if (large.length < 8) return null;
          offset += _readUint64(large);
        } else if (size == 0) {
          return null;
        } else {
          offset += size;
        }
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      try {
        raf?.closeSync();
      } catch (_) {}
    }
  }

  static const int _scanChunk = 64 * 1024;

  /// 在 `moov` 区间内找 `stsd` 并读第一个 sample entry 类型。
  static String? _findStsdCodec(
    RandomAccessFile raf,
    int start,
    int end,
  ) {
    try {
      final stop = end.clamp(start, start + 8 * 1024 * 1024);
      var pos = start;
      while (pos + 16 <= stop) {
        raf.setPositionSync(pos);
        final buf = raf.readSync((stop - pos).clamp(16, _scanChunk));
        if (buf.length < 16) return null;
        final idx = _indexOfAscii(buf, 'stsd');
        if (idx < 0) {
          // 没命中就前移一个 chunk（保留 3 字节重叠，避免标签跨块）
          pos += (_scanChunk - 3);
          if (pos <= start) return null;
          continue;
        }
        // stsd 的 box 起点 = 标签前 4 字节的长度字段。
        final boxStart = pos + idx - 4;
        if (boxStart < 0) return null;
        // 视频 sample entry 类型位于：stsd 内容起始（boxStart+8）
        // + version/flags(4) + entry_count(4) + entry size(4) 之后。
        final entryTypePos = boxStart + 8 + 4 + 4 + 4;
        raf.setPositionSync(entryTypePos);
        final typeBytes = raf.readSync(4);
        if (typeBytes.length < 4) return null;
        final codec = String.fromCharCodes(typeBytes);
        // 全是可打印 ASCII 才算有效类型码
        if (codec.codeUnits.every((c) => c >= 0x20 && c <= 0x7e)) {
          return codec;
        }
        return null;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static int _readUint32(Uint8List bytes, int offset) {
    return (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
  }

  static int _readUint64(Uint8List bytes) {
    var value = 0;
    for (var i = 0; i < 8; i++) {
      value = (value << 8) | bytes[i];
    }
    return value;
  }

  static int _indexOfAscii(Uint8List haystack, String needle) {
    final target = needle.codeUnits;
    final limit = haystack.length - target.length;
    for (var i = 0; i <= limit; i++) {
      var matched = true;
      for (var j = 0; j < target.length; j++) {
        if (haystack[i + j] != target[j]) {
          matched = false;
          break;
        }
      }
      if (matched) return i;
    }
    return -1;
  }
}
