import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../data/repositories/settings_repository.dart';
import '../build_flags.dart';
import '../layout/responsive_layout.dart';

/// Android 液态玻璃外观总开关：**唯一真值**，默认关闭。
///
/// 由设置页开关与冷启动载入写入；`app.dart` 的 `MaterialApp.builder` 通过
/// [ValueListenableBuilder] 订阅它，切换时即时重建玻璃宿主层。
/// 关闭时界面与未接入玻璃前完全一致（见 `GlassLayer`）。
final ValueNotifier<bool> kLiquidGlassEnabled = ValueNotifier<bool>(false);

/// 当前构建/平台是否支持液态玻璃：Android 手机版与 Windows 桌面版，TV 排除。
///
/// Windows 能用的前提是 [GlassLayer] 的「首帧后才挂载宿主」策略。prism 的
/// `LiquidGlassHost` 每帧都会同步光栅化整帧背景做采样（见 glass_layer.dart
/// 的说明与实测数据）；若随首帧一起挂上，启动 16 秒内 CPU 持续满载、
/// 内存涨到 533MB、界面白屏数秒。
///
/// ⚠️ 改动这里之前先读 glass_layer.dart：**不要**把宿主改回随首帧挂载，也
/// **不要**用「延迟写 kLiquidGlassEnabled」来规避 —— 那会让整棵子树从非玻璃
/// 分支切到玻璃分支，实测比直接挂更慢（延迟 1.4s 后仍是白屏）。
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
  kLiquidGlassEnabled.value = value;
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
