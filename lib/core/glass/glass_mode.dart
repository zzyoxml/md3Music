import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../data/repositories/settings_repository.dart';
import '../build_flags.dart';
import '../layout/responsive_layout.dart';

/// 液态玻璃外观总开关：**唯一真值**，默认关闭。
///
/// 由设置页开关与冷启动载入写入；`app.dart` 的 `MaterialApp.builder` 通过
/// [ValueListenableBuilder] 订阅它，切换时即时重建玻璃宿主层。
/// 关闭时界面与未接入玻璃前完全一致（见 `GlassLayer`）。
final ValueNotifier<bool> kLiquidGlassEnabled = ValueNotifier<bool>(false);

bool _windowsGlassNativeFrameReady = false;
bool _windowsGlassFirstScreenReady = false;
bool? _pendingWindowsGlassEnabled;
Timer? _windowsGlassFallbackTimer;
Timer? _windowsGlassIdleTimer;
Timer? _windowsGlassIdleDeadline;
bool _windowsGlassIdleScheduled = false;
int _windowsGlassFrameGeneration = 0;
int _windowsGlassLastSeenGeneration = 0;
int _windowsGlassIdleChecks = 0;
bool _windowsGlassFrameCallbackRegistered = false;

bool get _windowsGlassStartupReady =>
    _windowsGlassNativeFrameReady && _windowsGlassFirstScreenReady;

/// 更新玻璃运行态。Windows 冷启动在原生首帧和首屏内容就绪前暂存用户偏好，
/// 避免首屏捕获抢占首屏绘制与交互。
void setLiquidGlassEnabled(bool enabled) {
  if (defaultTargetPlatform == TargetPlatform.windows &&
      !_windowsGlassStartupReady) {
    _pendingWindowsGlassEnabled = enabled;
    if (kLiquidGlassEnabled.value) kLiquidGlassEnabled.value = false;
    _armWindowsGlassFallback();
    return;
  }
  _pendingWindowsGlassEnabled = null;
  _cancelWindowsGlassIdleEnable();
  kLiquidGlassEnabled.value = enabled;
}

/// 原生 runner 已提交并解除首帧遮蔽：记录第一道 Windows 玻璃启动门。
void markWindowsGlassStartupReady() {
  if (defaultTargetPlatform != TargetPlatform.windows ||
      _windowsGlassNativeFrameReady) {
    return;
  }
  _windowsGlassNativeFrameReady = true;
  _applyPendingWindowsGlassEnabled();
}

/// 当前路由已有首屏内容并完成绘制。发现页由首个主要区块（或全部区块失败后的
/// 终态）触发，其他一级页由主布局在首帧后触发；超时仅防止永久等待。
void markWindowsGlassFirstScreenReady() {
  if (defaultTargetPlatform != TargetPlatform.windows ||
      _windowsGlassFirstScreenReady) {
    return;
  }
  _windowsGlassFirstScreenReady = true;
  _windowsGlassFallbackTimer?.cancel();
  _windowsGlassFallbackTimer = null;
  _applyPendingWindowsGlassEnabled();
}

void _armWindowsGlassFallback() {
  if (_windowsGlassFallbackTimer != null || _windowsGlassFirstScreenReady) {
    return;
  }
  _windowsGlassFallbackTimer = Timer(const Duration(seconds: 8), () {
    // 只解除挂载等待；网络请求和页面自己的骨架状态不受影响。
    markWindowsGlassFirstScreenReady();
  });
}

void _applyPendingWindowsGlassEnabled() {
  if (!_windowsGlassStartupReady) return;
  final pending = _pendingWindowsGlassEnabled;
  if (pending == null || kLiquidGlassEnabled.value == pending) return;
  if (pending) {
    _scheduleWindowsGlassIdleEnable();
    return;
  }
  _pendingWindowsGlassEnabled = null;
  kLiquidGlassEnabled.value = pending;
}

void _scheduleWindowsGlassIdleEnable() {
  if (_windowsGlassIdleScheduled) return;
  _windowsGlassIdleScheduled = true;
  _windowsGlassFrameGeneration = 0;
  _windowsGlassLastSeenGeneration = 0;
  _windowsGlassIdleChecks = 0;
  _windowsGlassIdleTimer = Timer.periodic(
    const Duration(milliseconds: 100),
    (_) {
      if (_windowsGlassFrameGeneration != _windowsGlassLastSeenGeneration) {
        _windowsGlassLastSeenGeneration = _windowsGlassFrameGeneration;
        _windowsGlassIdleChecks = 0;
        return;
      }
      _windowsGlassIdleChecks++;
      if (_windowsGlassIdleChecks >= 7) _completeWindowsGlassIdleEnable();
    },
  );
  _armWindowsGlassIdleDeadline();
  if (!_windowsGlassFrameCallbackRegistered) {
    _windowsGlassFrameCallbackRegistered = true;
    WidgetsBinding.instance.addPersistentFrameCallback(_onWindowsGlassFrame);
  }
}

void _onWindowsGlassFrame(Duration _) {
  if (_windowsGlassIdleScheduled) _windowsGlassFrameGeneration++;
}

void _armWindowsGlassIdleDeadline() {
  _windowsGlassIdleDeadline?.cancel();
  _windowsGlassIdleDeadline = Timer(const Duration(seconds: 10), () {
    _completeWindowsGlassIdleEnable();
  });
}

void _completeWindowsGlassIdleEnable() {
  if (!_windowsGlassIdleScheduled) return;
  final pending = _pendingWindowsGlassEnabled;
  _pendingWindowsGlassEnabled = null;
  _cancelWindowsGlassIdleEnable();
  if (pending != null && !kLiquidGlassEnabled.value) {
    kLiquidGlassEnabled.value = pending;
  }
}

void _cancelWindowsGlassIdleEnable() {
  _windowsGlassIdleScheduled = false;
  _windowsGlassIdleTimer?.cancel();
  _windowsGlassIdleDeadline?.cancel();
  _windowsGlassIdleTimer = null;
  _windowsGlassIdleDeadline = null;
}

/// 玻璃偏好是否已开启（含 Windows 首帧提交前暂存的待生效值）。
///
/// 冷启动载入悬浮播放器开关时必须读这里，而不是 [kLiquidGlassEnabled.value]：
/// Windows 空闲启用前，偏好暂存在 `_pendingWindowsGlassEnabled`。
/// 其他平台不经过暂存。
bool get kLiquidGlassEnabledOrPending =>
    kLiquidGlassEnabled.value || (_pendingWindowsGlassEnabled ?? false);

@visibleForTesting
void resetWindowsGlassStartupGateForTesting() {
  _windowsGlassFallbackTimer?.cancel();
  _windowsGlassIdleTimer?.cancel();
  _windowsGlassIdleDeadline?.cancel();
  _windowsGlassFallbackTimer = null;
  _windowsGlassIdleTimer = null;
  _windowsGlassIdleDeadline = null;
  _windowsGlassIdleScheduled = false;
  _windowsGlassFrameGeneration = 0;
  _windowsGlassLastSeenGeneration = 0;
  _windowsGlassIdleChecks = 0;
  // persistent callback 无法单独移除；保持注册，由 scheduled 开关控制计数。
  _windowsGlassNativeFrameReady = false;
  _windowsGlassFirstScreenReady = false;
  _pendingWindowsGlassEnabled = null;
  kLiquidGlassEnabled.value = false;
}

/// 当前构建/平台是否支持液态玻璃：Android 手机版与 Windows 桌面版，TV 排除。
///
/// Windows 先等待原生 `firstFrameCommitted` 和当前路由首屏绘制，再等连续
/// 700ms 无新帧才一次性启用全部玻璃控件与宿主；持续动画期间由 10 秒兜底。
/// 实测若在首屏内容/页面切换期间直接启用，prism 控件的 shader 与离屏合成会让
/// 窗口数秒无法点击。不要只延迟 Host：各页面仍读总开关，必须同时保持 false。
/// Dart 首帧回调也不等于引擎提交首帧，不能替代原生信号。
///
/// ⚠️ Windows 冷启动的偏好必须经 [setLiquidGlassEnabled] 暂存，由本文件的门控
/// 统一放行。不要直接写 notifier，或绕过空闲计时按固定时间挂载。
///
/// TV 构建恒定不支持（kTvBuild 为 const，整条玻璃链路被树摇剔除）。
/// 平台口径与全仓既有门控一致（走 [defaultTargetPlatform]，与
/// `isWindowsDesktop` 等同源）：真机上 Android 求值为 android、Windows 求值为
/// windows，与 dart:io 的平台判断同源；flutter_test 默认目标平台也是 android，
/// 玻璃分支可直接在单测里覆盖。
bool get kLiquidGlassSupported =>
    !kTvBuild &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.windows);

/// 从当前 Material 主题推导 prism 配色：种子色取主题主色，亮度取主题亮度。
///
/// 玻璃配色跟随应用主题（含封面取色 / 莫奈），不额外维护一套种子色。
prism.ColorScheme prismColorSchemeFrom(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return prism.ColorScheme.fromSeed(
    seedColor: scheme.primary,
    brightness: scheme.brightness,
    style: prism.ColorStyle.soft,
  );
}

/// 由当前 Material 上下文推导 prism 主题数据（配色 + 字体转发）。
///
/// **必须在真正的 Material 上下文里调用**：route 的 context 不在
/// [prism.Theme] 内，就地取会回落库的默认浅色配色（同 glass_dialog /
/// glass_sheet 的教训；glass_dropdown 的弹层过渡层就是靠这里先取好、
/// 再注入 route 才拿到深色档）。
prism.ThemeData prismThemeDataFrom(BuildContext context) {
  final textTheme = Theme.of(context).textTheme;
  return prism.ThemeData(
    colorScheme: prismColorSchemeFrom(context),
    fontFamily: textTheme.bodyMedium?.fontFamily,
    fontFamilyFallback: textTheme.bodyMedium?.fontFamilyFallback,
  );
}

/// 把 prism 主题提供给 [child]。
///
/// **只用于 prism 组件的小范围子树**：[prism.Theme] 会同时写入 `IconTheme`，
/// 包住整棵 App 会改掉全站 Material 图标的默认颜色。
Widget prismThemed(BuildContext context, Widget child) {
  return prism.Theme(data: prismThemeDataFrom(context), child: child);
}

/// 应用液态玻璃总开关：写运行时真值 + 持久化，并联动悬浮播放器开关。
///
/// 玻璃外观依赖悬浮底栏与悬浮播放器，故开启时在**运行时**强制打开两者；
/// 这里不写持久化 —— 关闭玻璃后要恢复用户原本的选择。
Future<void> applyLiquidGlassEnabled(
  bool value,
  SettingsRepository repo,
) async {
  setLiquidGlassEnabled(value);
  await repo.setLiquidGlassEnabled(value);
  if (value) {
    kSecondaryPlayerEnabled.value = true;
    kSecondaryPlayerOnPrimaryPages.value = true;
  } else {
    // 恢复用户自己的设置（可能仍为开，则保持原样）。
    final secondary = await repo.getSecondaryPlayerEnabled();
    final onPrimary = await repo.getSecondaryPlayerOnPrimary();
    kSecondaryPlayerEnabled.value = secondary;
    kSecondaryPlayerOnPrimaryPages.value = onPrimary;
  }
}
