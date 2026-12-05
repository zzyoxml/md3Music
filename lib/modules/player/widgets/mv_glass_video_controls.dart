import 'dart:async';

import 'package:chewie/chewie.dart';
// chewie 未公开导出 PlayerNotifier(仅在内部子树提供)。玻璃控件条与页面右上
// 角按钮组共用同一显隐状态(hideStuff,见页面 _buildControlsBridge 的桥接),
// 必须拿到这个 notifier。刻意引用内部路径(公开 API 拿不到,同
// mv_player_page.dart 的先例);升级 chewie 后若此 import 报错,说明上游改了
// 内部结构 —— 届时与页面侧一起改为「自建计时器」方案。
// ignore: implementation_imports
import 'package:chewie/src/notifiers/player_notifier.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../../../core/glass/glass_mode.dart';
import 'video_frost_glass.dart';

/// MV 视频控件条的液态玻璃适配(挂在 Chewie 的 `customControls`)。
///
/// 玻璃开:中央三钮(±10s / 播放暂停)与底部控制条换成[VideoFrostGlass]毛
/// 玻璃(合成器级采样真实视频帧,prism 玻璃的 picture 捕获捕不到视频纹理,
/// 见 video_frost_glass.dart 的说明);前景一律白色 —— 背景是亮度不可预测的
/// 视频画面,白色是视频浮层的既有惯例。
/// 玻璃关:按平台显式分派 chewie 原生控件(MaterialControls /
/// MaterialDesktopControls / CupertinoControls),与默认路径逐像素一致。
///
/// 显隐沿用 chewie 的 [PlayerNotifier.hideStuff] 与 hide timer:与页面按钮组
/// 的显隐桥接天然同步;切清晰度销毁重建 ChewieController 时,chewie 以
/// KeyedSubtree(keyed on video controller)重挂控件,监听随之重接。
/// 玻璃开关翻转由组件内部订阅即时换型,不需要重建视频控制器(不中断播放)。
///
/// 交互对齐 MaterialControls:单击视频面切换显隐(暂停中单击直接播放)、
/// 双击左右两侧 ±[ChewieController.doubleTapSeekDuration]、拖动进度条期间
/// 不自动隐藏。MV 页未用到的 chewie 能力(字幕轨/倍速菜单/内置全屏/cast
/// 接收端)不在玻璃条内复刻 —— `showOptions: false`、`allowFullScreen: false`
/// 下默认控件同样不渲染它们。
class MvGlassVideoControls extends StatefulWidget {
  const MvGlassVideoControls({super.key, this.showPlayButton = true});

  /// 与 chewie 默认语义一致:TV 构建传 false(中央三钮不显示,见
  /// ChewieController.showPlayButton 的注释)。
  final bool showPlayButton;

  @override
  State<MvGlassVideoControls> createState() => _MvGlassVideoControlsState();
}

class _MvGlassVideoControlsState extends State<MvGlassVideoControls> {
  /// 双击 seek 的左右响应区占比(YouTube 式,中间为死区),对齐
  /// MaterialControls 的 `_doubleTapSeekZoneFraction`。
  static const double _doubleTapSeekZoneFraction = 0.4;

  late PlayerNotifier _notifier;
  ChewieController? _chewieController;
  VideoPlayerController? _videoController;
  Timer? _hideTimer;
  VideoPlayerValue _latestValue = const VideoPlayerValue.uninitialized();
  bool _dragging = false;
  bool _displayTapped = false;
  double? _doubleTapDx;
  double? _latestVolume;

  ChewieController get _chewie => _chewieController!;

  /// 液态玻璃判定(每次构建重算;[build] 顶层订阅总开关)。
  bool get _glassOn => kLiquidGlassSupported && kLiquidGlassEnabled.value;

  @override
  void initState() {
    super.initState();
    _notifier = Provider.of<PlayerNotifier>(context, listen: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final old = _chewieController;
    _chewieController = ChewieController.of(context);
    if (old == _chewieController) return;
    _videoController?.removeListener(_updateState);
    _videoController = _chewie.videoPlayerController;
    _videoController!.addListener(_updateState);
    _updateState();
    if (_videoController!.value.isPlaying || _chewie.autoPlay) {
      _startHideTimer();
    }
    if (_chewie.showControlsOnInitialize) {
      // 对齐 MaterialControls:初始化 200ms 后显示控件。
      Timer(const Duration(milliseconds: 200), () {
        if (mounted) _revealControls();
      });
    }
  }

  @override
  void dispose() {
    _videoController?.removeListener(_updateState);
    _hideTimer?.cancel();
    super.dispose();
  }

  void _updateState() {
    if (!mounted) return;
    final value = _videoController!.value;
    // 播放/暂停也可能来自外部(耳机键、媒体通知):播放时重启隐藏计时,
    // 暂停时保持显示(与 MaterialControls 同款行为)。
    if (_latestValue.isPlaying != value.isPlaying) {
      if (value.isPlaying) {
        _cancelAndRestartTimer();
      } else {
        _revealControls();
        _hideTimer?.cancel();
      }
    }
    setState(() => _latestValue = value);
  }

  /// build 期间直接改 notifier 会让依赖者在本帧已构建的情况下被标记重建,
  /// 触发 markNeedsBuild during build 异常(与 MaterialControls 同款保护)。
  void _revealControls() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _notifier.hideStuff = false;
      });
      return;
    }
    _notifier.hideStuff = false;
  }

  void _cancelAndRestartTimer() {
    _hideTimer?.cancel();
    _startHideTimer();
    setState(() {
      _notifier.hideStuff = false;
      _displayTapped = true;
    });
  }

  void _startHideTimer() {
    final duration = _chewie.hideControlsTimer.isNegative
        ? ChewieController.defaultHideControlsTimer
        : _chewie.hideControlsTimer;
    _hideTimer = Timer(duration, () {
      if (!mounted) return;
      setState(() => _notifier.hideStuff = true);
    });
  }

  void _playPause() {
    final bool isFinished = _latestValue.position >= _latestValue.duration &&
        _latestValue.duration.inSeconds > 0;
    setState(() {
      if (_latestValue.isPlaying) {
        _notifier.hideStuff = false;
        _hideTimer?.cancel();
        _videoController!.pause();
      } else {
        _cancelAndRestartTimer();
        if (isFinished) _videoController!.seekTo(Duration.zero);
        _videoController!.play();
      }
    });
  }

  void _seekRelative(Duration relative) {
    _cancelAndRestartTimer();
    final position = _latestValue.position + relative;
    final duration = _latestValue.duration;
    if (position < Duration.zero) {
      _videoController!.seekTo(Duration.zero);
    } else if (position > duration) {
      _videoController!.seekTo(duration);
    } else {
      _videoController!.seekTo(position);
    }
  }

  void _seekBackward() => _seekRelative(-_chewie.doubleTapSeekDuration);

  void _seekForward() => _seekRelative(_chewie.doubleTapSeekDuration);

  @override
  Widget build(BuildContext context) {
    // 玻璃翻转即时换型:customControls 在 ChewieController 构造时已定死,
    // 不能靠页面重建重传 —— 组件自己订阅开关。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) {
        if (!_glassOn) {
          // 玻璃关:按平台显式分派(选择与 chewie AdaptiveControls 一致,且
          // 分派的对象是同一批 chewie 原生控件,逐像素一致)。不用
          // AdaptiveControls 本身:玻璃态下页面会把 Chewie 的局部 platform
          // 覆盖成 iOS 以豁免 chewie 的黑色压暗浮层,AdaptiveControls 会被
          // 骗成 CupertinoControls。
          switch (Theme.of(context).platform) {
            case TargetPlatform.android:
            case TargetPlatform.fuchsia:
              return MaterialControls(showPlayButton: widget.showPlayButton);
            case TargetPlatform.macOS:
            case TargetPlatform.windows:
            case TargetPlatform.linux:
              return MaterialDesktopControls(
                showPlayButton: widget.showPlayButton,
              );
            case TargetPlatform.iOS:
              return CupertinoControls(
                backgroundColor: const Color.fromRGBO(41, 41, 41, 0.7),
                iconColor: const Color.fromARGB(255, 200, 200, 200),
                showPlayButton: widget.showPlayButton,
              );
          }
        }
        if (_latestValue.hasError) {
          return _chewie.errorBuilder?.call(
                context,
                _latestValue.errorDescription!,
              ) ??
              const Center(
                child: Icon(Icons.error, color: Colors.white, size: 42),
              );
        }
        return MouseRegion(
          onHover: (_) => _cancelAndRestartTimer(),
          child: GestureDetector(
            onTap: _cancelAndRestartTimer,
            child: AbsorbPointer(
              // 控件隐藏时吞掉内部手势(对齐 MaterialControls),下一次单击
              // 由外层 onTap 接住唤出控件。
              absorbing: _notifier.hideStuff,
              child: Stack(
                children: [
                  if (_videoController!.value.isBuffering)
                    const Center(
                      child: M3ECircularProgressIndicator(color: Colors.white),
                    ),
                  _buildGlassHitArea(),
                  _buildGlassBottomBar(context),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 中央三钮:毛玻璃圆钮压在视频上(±10s 44dp / 播放暂停 56dp)。
  Widget _buildGlassHitArea() {
    final bool isFinished = _latestValue.position >= _latestValue.duration &&
        _latestValue.duration.inSeconds > 0;
    final bool show = widget.showPlayButton && !_dragging && !_notifier.hideStuff;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          onTapUp: (details) => _onHitAreaTapUp(details, width),
          onDoubleTapDown: (details) => _doubleTapDx = details.localPosition.dx,
          onDoubleTap: () => _onHitAreaDoubleTap(width),
          child: Container(
            alignment: Alignment.center,
            color: Colors.transparent,
            child: AnimatedOpacity(
              opacity: show ? 1 : 0,
              duration: const Duration(milliseconds: 250),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!isFinished) ...[
                    VideoFrostCircleButton(
                      onPressed: _seekBackward,
                      icon: const Icon(Icons.replay_10),
                      side: 44,
                      iconSize: 22,
                    ),
                    const SizedBox(width: 16),
                  ],
                  VideoFrostCircleButton(
                    onPressed: _playPause,
                    icon: Icon(
                      _latestValue.isPlaying ? Icons.pause : Icons.play_arrow,
                    ),
                    side: 56,
                    iconSize: 30,
                  ),
                  if (!isFinished) ...[
                    const SizedBox(width: 16),
                    VideoFrostCircleButton(
                      onPressed: _seekForward,
                      icon: const Icon(Icons.forward_10),
                      side: 44,
                      iconSize: 22,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 底部控制条:毛玻璃胶囊面板(位置/时长 + 静音 + 进度条)。
  ///
  /// 进度条复用 chewie 的 [MaterialVideoProgressBar](拖动/缓冲段/手柄逻辑
  /// 全部沿用),配色取主题 primary —— 毛玻璃透出的是真实视频帧,进度条随主题。
  Widget _buildGlassBottomBar(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.only(
          left: 12,
          right: 12,
          bottom: _chewie.isFullScreen ? 12 : 10,
        ),
        child: AnimatedOpacity(
          opacity: _notifier.hideStuff ? 0 : 1,
          duration: const Duration(milliseconds: 250),
          child: VideoFrostGlass(
            borderRadius: const BorderRadius.all(Radius.circular(26)),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: SizedBox(
              height: 36,
              child: Row(
                children: [
                  Text(
                    '${_formatDuration(_latestValue.position)}'
                    ' / ${_formatDuration(_latestValue.duration)}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (_chewie.allowMuting) ...[
                    _buildGlassMuteButton(),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: MaterialVideoProgressBar(
                      _videoController!,
                      barHeight: 6,
                      handleHeight: 8,
                      playback: _chewie.playback,
                      colors: ChewieProgressColors(
                        playedColor: cs.primary,
                        handleColor: cs.primary,
                        bufferedColor: Colors.white.withValues(alpha: 0.3),
                        backgroundColor: Colors.white.withValues(alpha: 0.2),
                      ),
                      onDragStart: () => setState(() {
                        _dragging = true;
                        _hideTimer?.cancel();
                      }),
                      onDragUpdate: () => _hideTimer?.cancel(),
                      onDragEnd: () => setState(() {
                        _dragging = false;
                        _startHideTimer();
                      }),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 静音按钮:逻辑对齐 MaterialControls 的 `_buildMuteButton`(记住静音前
  /// 音量,恢复时回到 0.5 或原值)。
  Widget _buildGlassMuteButton() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        _cancelAndRestartTimer();
        if (_latestValue.volume == 0) {
          _videoController!.setVolume(_latestVolume ?? 0.5);
        } else {
          _latestVolume = _latestValue.volume;
          _videoController!.setVolume(0.0);
        }
      },
      child: Icon(
        _latestValue.volume > 0 ? Icons.volume_up : Icons.volume_off,
        color: Colors.white,
        size: 20,
      ),
    );
  }

  void _onHitAreaTapUp(TapUpDetails details, double width) {
    if (_latestValue.isPlaying) {
      // 播放中:已点过一次再点隐藏;否则唤出控件并重启计时。
      if (_displayTapped) {
        setState(() => _notifier.hideStuff = true);
      } else {
        _cancelAndRestartTimer();
      }
    } else {
      _playPause();
      setState(() => _notifier.hideStuff = true);
    }
  }

  void _onHitAreaDoubleTap(double width) {
    final dx = _doubleTapDx;
    _doubleTapDx = null;
    if (dx == null || width <= 0) return;
    final fraction = dx / width;
    // 左右 40% 区域 ±seek,中间为死区(YouTube 式)。
    if (fraction < _doubleTapSeekZoneFraction) {
      _seekBackward();
    } else if (fraction > 1 - _doubleTapSeekZoneFraction) {
      _seekForward();
    }
  }

  String _formatDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
