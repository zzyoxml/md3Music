import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'glass_style.dart';

/// 液态玻璃宿主层：包裹整棵 App 内容。
///
/// 开启时 [prism.LiquidGlassHost] 负责整帧背景捕获（一层捕获供所有玻璃面板
/// 采样），[prism.LiquidGlassScope] 让范围内的 prism 组件走玻璃绘制。
/// 关闭时原样返回 [child]：零额外开销、不引入任何 InheritedWidget，
/// 保证关闭状态下界面与未接入前完全一致。
///
/// ## 为什么宿主晚一帧挂载
///
/// prism 的 `_LiquidGlassHostLayer.addToScene` 每帧都跑 `_capture()`，内部
/// 用 `picture.toImageSync()` 同步光栅化整帧背景，再逐采样带做
/// `saveLayer + ImageFilter.blur`。这套开销在稳定帧里可接受，但**冷启动首帧**
/// 上马上接宿主，它会与首帧上屏、首屏内容布局抢同一个光栅化时机。
///
/// 实测（Windows / Intel UHD 630 + GameViewer 虚拟显示器共存，2026-11-27）：
/// 首帧就挂宿主 → 启动 16 秒内 CPU 持续 65%、内存 533MB、白屏数秒；
/// 不挂宿主 → CPU 立刻静止、内存 160MB。
///
/// 因此这里让宿主**在首帧渲染完成之后**才真正挂上：
/// - 首帧期间 `enabled` 为 true 也只渲染 `child`（不带捕获层），启动关键路径
///   与玻璃接入前完全一致；
/// - 首帧回调后 `setState` 一次挂上宿主与 Scope，此时内容已在屏上，捕获开销
///   落在后续交互帧。
///
/// 注意：只延迟**宿主挂载**，不延迟 `kLiquidGlassEnabled`。后者会把整棵子树
/// 从「非玻璃分支」切到「玻璃分支」，触发更重的重建，反而更慢（实测延迟 1.4s
/// 切开关仍是白屏）。这里 Scope 与 Host 一起在首帧后挂，组件树只重建一次。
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
  /// 首帧是否已渲染完成。false 期间即使 enabled 也只渲染内容本体。
  bool _firstFrameDone = false;

  @override
  void initState() {
    super.initState();
    // 首帧光栅化并提交之后才回调，此时再挂宿主不会挤占启动帧。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _firstFrameDone) return;
      setState(() => _firstFrameDone = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    if (!_firstFrameDone) return widget.child;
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
