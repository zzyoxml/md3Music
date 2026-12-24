import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'glass_mode.dart';
import 'glass_style.dart';

/// 液态玻璃宿主层：包裹整棵 App 内容。
///
/// 开启时 [prism.LiquidGlassHost] 负责整帧背景捕获（一层捕获供所有玻璃面板
/// 采样），[prism.LiquidGlassScope] 让范围内的 prism 组件走玻璃绘制。
/// 关闭时原样返回 [child]：零额外开销、不引入任何 InheritedWidget，
/// 保证关闭状态下界面与未接入前完全一致。
///
/// ## 启动首帧保护
///
/// prism 的 `_LiquidGlassHostLayer.addToScene` 每帧都跑 `_capture()`，内部
/// 用 `picture.toImageSync()` 同步光栅化整帧背景，再逐采样带做
/// `saveLayer + ImageFilter.blur`。Windows 原生探针确认 Flutter 的 Dart
/// `first_frame` 不等于引擎真正提交首帧；只等若干 Dart post-frame 回调，宿主
/// 仍会和触发窗口 uncloak 的引擎首帧争用光栅化。Windows 因此等待原生 runner
/// 在 `SetNextFrameCallback` 中发来的首帧提交信号。
///
/// 因此 Windows 上用户偏好在信号前暂存，玻璃组件与宿主都保持关闭；收到
/// `firstFrameCommitted` 后才一起启用。信号在原生 uncloak 后送达。其他平台
/// 保留两帧门控。该门控只保护启动提交，不消除宿主挂载后的持续捕获成本；实测和原生时间线见
/// `docs/2026-11-27-windows-startup-glass-regression.md` 第十一节。
///
/// 注意：只延迟**宿主挂载**，不延迟 `kLiquidGlassEnabled`。后者会把整棵子树
/// 从「非玻璃分支」切到「玻璃分支」，触发更重的重建，反而更慢（实测延迟 1.4s
/// 切开关仍是白屏）。这里 Scope 与 Host 一起延迟挂载，组件树只重建一次。
class GlassLayer extends StatefulWidget {
  const GlassLayer({
    super.key,
    required this.enabled,
    required this.tier,
    required this.child,
  });

  final bool enabled;

  /// 绘制档位（标准 / 极致 / 自定义，来自全局 [kGlassTier]）。
  /// 自定义在 prism 侧按「极致」处理：在完整参数空间上调而不被标准档剥离。
  final GlassTier tier;

  final Widget child;

  @override
  State<GlassLayer> createState() => _GlassLayerState();
}

class _GlassLayerState extends State<GlassLayer> {
  static const MethodChannel _windowsStartupChannel =
      MethodChannel('md3music/startup');

  late final bool _waitForWindowsStartupSignal;
  int _framesRendered = 0;
  bool _windowsFirstFrameCommitted = false;

  @override
  void initState() {
    super.initState();
    _waitForWindowsStartupSignal =
        defaultTargetPlatform == TargetPlatform.windows;
    if (_waitForWindowsStartupSignal) {
      _windowsStartupChannel.setMethodCallHandler(_handleWindowsStartupCall);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _advanceFrame());
    }
  }

  @override
  void dispose() {
    if (_waitForWindowsStartupSignal) {
      _windowsStartupChannel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  Future<void> _handleWindowsStartupCall(MethodCall call) {
    if (call.method != 'firstFrameCommitted' || !mounted) {
      return Future<void>.value();
    }
    _windowsFirstFrameCommitted = true;
    markWindowsGlassStartupReady();
    if (widget.enabled) setState(() {});
    return Future<void>.value();
  }

  void _advanceFrame() {
    if (!mounted) return;
    _framesRendered += 1;
    if (_framesRendered < 2) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _advanceFrame());
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    final startupReady = _waitForWindowsStartupSignal
        ? _windowsFirstFrameCommitted
        : _framesRendered >= 2;
    if (!startupReady) return widget.child;
    return prism.LiquidGlassScope(
      enabled: true,
      quality:
          widget.tier == GlassTier.custom || widget.tier == GlassTier.ultra
          ? prism.LiquidGlassQuality.ultra
          : prism.LiquidGlassQuality.standard,
      child: prism.LiquidGlassHost(enabled: true, child: widget.child),
    );
  }
}
