import 'dart:async';

import 'package:flutter/material.dart';

import '../layout/bottom_chrome_sink.dart';
import '../utils/app_toast.dart';

/// Windows 端全局 SnackBar 宿主：页面顶部呈现 [showToast] 消息。
///
/// 挂载在 `app.dart` 的「顶层悬浮层组」（App 级坐标），因此与当前路由无关——
/// 页面切换 / pop 后提示照常显示（原生 Toast 的既有优点）。
/// 配色继承主题 `snackBarTheme`（inverseSurface 底 / onInverseSurface 文字 /
/// AppRadius.lg 圆角），深浅色自适应，不硬编码颜色。
///
/// **垂直位置随播放页展开联动**：普通页面窗口标题栏占顶部 32dp（提示从 32 起）；
/// FullPlayer 展开时标题栏收起、播放页自己的 48dp 顶栏（含右上胶囊按钮）顶到
/// y=0——若停在 32 会正好压住那些按钮，故 top 随 [PlayerPanelSignal.expansion]
/// 从 32 连续插值到 52（48 顶栏 + 4 间隙），展开动画期间提示条同步下移。
///
/// **宽度**：左右各留 12dp，且最大 480dp 居中——长文案不会像通栏横条一样拉满
/// 整窗，短文案在窄窗下仍尽量占满。
///
/// 本 fork 的 SnackBar 由外部 `animation` 驱动进出场（不经 ScaffoldMessenger，
/// 也不依赖 Scaffold 定位），宿主自持一个 AnimationController 复用：
/// 消息到达即 forward，时长到点 reverse、反向结束后卸载。
///
/// 仅 Windows 挂载（由 `app.dart` 的 `Platform.isWindows` 门控），
/// Android / TV / Web 的通知路径不经过这里。
class DesktopSnackHost extends StatefulWidget {
  const DesktopSnackHost({super.key});

  @override
  State<DesktopSnackHost> createState() => _DesktopSnackHostState();
}

class _DesktopSnackHostState extends State<DesktopSnackHost>
    with SingleTickerProviderStateMixin {
  /// 当前展示的消息；null 表示空闲（不占布局）。
  DesktopSnackMessage? _message;

  /// 自动消失计时；新消息到达时重置。
  Timer? _dismissTimer;

  /// 进出场控制器（跨消息复用，dispose 时释放）。
  AnimationController? _controller;

  StreamSubscription<DesktopSnackMessage>? _subscription;

  /// 窗口标题栏高度（`windows_window_frame.dart`）：普通页面提示从它之下开始。
  static const double _kTitleBarHeight = 32;

  /// 播放页顶栏高度（`kPlayerTopBarDragZoneHeight`，widgets/player_top_bar_tab_dots.dart）：
  /// FullPlayer 展开时标题栏收起、这 48dp 顶栏顶到 y=0。
  static const double _kPlayerTopBarHeight = 48;

  /// 播放页顶栏之下的间隙。
  static const double _kBarGap = 4;

  /// 最大宽度（居中呈现）。
  static const double _kMaxWidth = 480;

  /// 与原生 Toast 口径一致：短 ≈2s，长 ≈3.5s。
  static const Duration _kShortDuration = Duration(seconds: 2);
  static const Duration _kLongDuration = Duration(milliseconds: 3500);

  /// 提示条 top：expansion=0 → 32（标题栏之下）；expansion=1 → 52（播放页顶栏之下）。
  double _topFor(double expansion) =>
      _kTitleBarHeight +
      expansion.clamp(0.0, 1.0) *
          (_kPlayerTopBarHeight + _kBarGap - _kTitleBarHeight);

  @override
  void initState() {
    super.initState();
    _subscription = desktopSnackMessages.listen(_onMessage);
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    _controller?.dispose();
    _subscription?.cancel();
    super.dispose();
  }

  void _onMessage(DesktopSnackMessage message) {
    if (!mounted) return;
    _dismissTimer?.cancel();
    _controller ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
      reverseDuration: const Duration(milliseconds: 200),
    );
    // 反向退场中收到新消息：立即重新正向呈现（Toast 语义：替换当前条）。
    _controller!.forward(from: 0);
    _dismissTimer = Timer(
      message.long ? _kLongDuration : _kShortDuration,
      _dismiss,
    );
    setState(() => _message = message);
  }

  /// 时长到点：反向退场，结束后卸载（SnackBar 的 M3 淡出/收高随 animation）。
  void _dismiss() {
    final dismissed = _message;
    if (!mounted || dismissed == null) return;
    final controller = _controller;
    if (controller == null) {
      setState(() => _message = null);
      return;
    }
    controller.reverse().then((_) {
      // 退场期间被新消息替换（forward 打断 reverse）时不得清空新消息。
      if (mounted && identical(_message, dismissed)) {
        setState(() => _message = null);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final message = _message;
    if (message == null) return const SizedBox.shrink();
    return ValueListenableBuilder<double>(
      valueListenable: PlayerPanelSignal.expansion,
      // 空闲时本组件是 SizedBox.shrink，builder 不挂载；展开动画期间才逐帧跟随。
      builder: (context, expansion, _) => Positioned(
        top: _topFor(expansion),
        left: 12,
        right: 12,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _kMaxWidth),
            child: SnackBar(
              animation: _controller,
              content: Text(message.text),
              // 收窄内边距（水平 16 / 垂直 10）：顶部横幅更利落。
              padding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 10,
              ),
              duration: message.long ? _kLongDuration : _kShortDuration,
            ),
          ),
        ),
      ),
    );
  }
}
