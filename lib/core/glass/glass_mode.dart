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
bool _windowsGlassContentReady = false;
bool? _pendingWindowsGlassEnabled;

bool get _windowsGlassStartupReady =>
    _windowsGlassNativeFrameReady && _windowsGlassContentReady;

/// 更新玻璃运行态。Windows 冷启动在原生首帧和发现页内容就绪前暂存用户偏好，
/// 避免首屏捕获抢占首屏绘制与交互。
void setLiquidGlassEnabled(bool enabled) {
  if (defaultTargetPlatform == TargetPlatform.windows &&
      !_windowsGlassStartupReady) {
    _pendingWindowsGlassEnabled = enabled;
    if (kLiquidGlassEnabled.value) kLiquidGlassEnabled.value = false;
    return;
  }
  _pendingWindowsGlassEnabled = null;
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

/// 发现页的全部初始区块进入终态并完成绘制后，记录第二道 Windows 玻璃启动门。
void markWindowsGlassContentReady({required bool allInitialSectionsSettled}) {
  if (!allInitialSectionsSettled ||
      defaultTargetPlatform != TargetPlatform.windows ||
      _windowsGlassContentReady) {
    return;
  }
  _windowsGlassContentReady = true;
  _applyPendingWindowsGlassEnabled();
}

void _applyPendingWindowsGlassEnabled() {
  if (!_windowsGlassStartupReady) return;
  final pending = _pendingWindowsGlassEnabled;
  _pendingWindowsGlassEnabled = null;
  if (pending != null && kLiquidGlassEnabled.value != pending) {
    kLiquidGlassEnabled.value = pending;
  }
}

/// 玻璃偏好是否已开启（含 Windows 首帧提交前暂存的待生效值）。
///
/// 冷启动载入悬浮播放器开关时必须读这里，而不是 [kLiquidGlassEnabled.value]：
/// Windows 上 [setLiquidGlassEnabled] 会把偏好暂存在 `_pendingWindowsGlassEnabled`，
/// 直到原生 `firstFrameCommitted` 信号才写入 notifier。若读 notifier，玻璃开启的
/// 那次冷启动会拿到 false，导致「玻璃强制开悬浮播放器」失效（宿主不渲染胶囊）。
/// 其他平台不经过暂存，本 getter 恒等于 [kLiquidGlassEnabled.value]。
bool get kLiquidGlassEnabledOrPending =>
    kLiquidGlassEnabled.value || (_pendingWindowsGlassEnabled ?? false);

@visibleForTesting
void resetWindowsGlassStartupGateForTesting() {
  _windowsGlassNativeFrameReady = false;
  _windowsGlassContentReady = false;
  _pendingWindowsGlassEnabled = null;
  kLiquidGlassEnabled.value = false;
}

/// 当前构建/平台是否支持液态玻璃：Android 手机版与 Windows 桌面版，TV 排除。
///
/// Windows 需等待原生 `firstFrameCommitted` 和发现页初始内容绘制完成后才挂宿主。
/// prism 的 `LiquidGlassHost` 每帧都会同步光栅化整帧背景做采样（见 glass_layer.dart
/// 的说明与实测数据）；Dart 的首帧回调并不代表引擎已经提交首帧，不能用它替代原生信号。
///
/// ⚠️ Windows 冷启动的偏好必须经 [setLiquidGlassEnabled] 暂存，并由原生首帧信号
/// 统一放行。不要直接写 notifier、按固定时长延迟，或改回只门控宿主：首帧提交
/// 前若玻璃组件已切换到 prism 分支，仍会阻塞窗口 uncloak。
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
/// glass_sheet 的既有教训；glass_dropdown 的弹层过渡层就是靠这里先取好、
/// 再注入 route 才拿到深色档）。
///
/// 字体必须转发应用当前字体，否则 prism 自带的排版（AppTextStyle）中文字体
/// 会退回系统默认，与全站不一致。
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
