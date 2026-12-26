import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 全屏播放器 Zen 模式「实际生效」的沉浸状态。
///
/// 由 MD3 / AM 两套全屏播放器在进入/退出 Zen 时置位；主界面 [_SystemUiUpdater]
/// 据此跳过系统栏覆盖，避免亮屏 resumed、切歌重建等场景把 Zen 的
/// immersiveSticky 冲掉、导致状态栏重新显示。参照 kCoverFlowImmersiveActive 模式。
final ValueNotifier<bool> kPlayerZenImmersiveActive = ValueNotifier<bool>(false);

/// 全屏播放器横屏沉浸（非 Zen）「实际生效」状态。
///
/// 横屏下 [applyImmersiveForOrientation] 启用 immersiveSticky 隐藏系统栏；
/// 由 MD3 / AM 播放器在所有系统栏决策点同步，主界面 [_SystemUiUpdater] 据此
/// 跳过覆盖，避免切歌/亮屏把横屏沉浸冲掉（与 Zen 同源问题）。参照 kCoverFlowImmersiveActive 模式。
final ValueNotifier<bool> kPlayerLandscapeImmersiveActive = ValueNotifier<bool>(false);

/// 全屏播放器「横屏自动隐藏系统栏」开关（设置 → 播放 → 横屏隐藏状态栏），默认开启。
///
/// 由 main.dart 启动引导从设置恢复、由设置页开关即时同步。
/// 平板布局（isPadLayout）下无论横竖屏都保留系统栏，此开关不生效。
/// 仅影响横屏自动沉浸；Zen 模式（用户长按封面主动进入）不受此开关影响。
bool kLandscapeImmersiveEnabled = true;

/// 全屏播放器宽屏（横屏/平板）「横屏控制面板独立页」开关（设置 → 播放页样式 → 顶栏与页签），默认关闭。
///
/// 关闭（默认）时宽屏底部常驻控制带，进度条/传输行/音量条与歌词同屏；
/// 开启后把控制面板搬进 tab 结构里的「控制」页签，歌词/歌单/评论获得整栏高度。
/// 由 app.dart 启动引导恢复、设置页开关即时同步；两个 full_player 的
/// [_syncTabLayout] 监听它并在变化时重算 tab 结构（用 ValueNotifier 而非 plain bool，
/// 是因为播放器页打开时改设置也要即时生效，与 kLandscapeImmersiveEnabled 的
/// 「再次进入才生效」不同）。
///
/// 初值与 `SettingsRepository.getLandscapeDetachedControls` 的默认值保持一致，
/// 否则启动载入前会短暂按另一套形态渲染。
final ValueNotifier<bool> kLandscapeDetachedControlsEnabled =
    ValueNotifier<bool>(false);

/// 横屏/宽屏左右分栏是否对称（1:1）。初值必须与 SettingsRepository 默认值一致
/// （见 `getSymmetricWidePane`），否则启动载入前会短暂按另一套分栏渲染。
/// 由 app.dart 启动引导恢复、设置页开关即时同步；两个 full_player 的
/// initState 监听它并在变化时 setState 重算分栏（左栏 1:1 还是 4:6）。
final ValueNotifier<bool> kSymmetricWidePaneEnabled =
    ValueNotifier<bool>(true);

/// 宽屏（横屏/平板）左栏内衬的手动覆盖值（dp）。null = 自动（按屏宽比例，
/// 见 `PlayerWidePane.gutter`），非 null 时完全取代比例算法（0 = 无边距）。
/// 初值必须与 `SettingsRepository.getWidePaneMargin` 的默认值（null）一致，
/// 否则启动载入前会短暂按另一套内衬渲染。
/// 由 app.dart 启动引导恢复、设置页滑条即时同步；两个 full_player 的
/// initState 监听它并在变化时 setState 重算内衬。
final ValueNotifier<double?> kWidePaneMarginOverride =
    ValueNotifier<double?>(null);

/// 宽屏布局是否忽略挖孔（刘海）对称补偿。仅在 kWidePaneMarginOverride 非 null
/// （自定义宽屏边距开启）时生效：开启后宽屏布局不做挖孔对称补偿（inset=0），
/// 内容可延伸到挖孔/刘海区域真贴边，遮挡由用户自担。
/// 初值必须与 `SettingsRepository.getWidePaneIgnoreCutout` 的默认值（false）
/// 保持一致，否则启动载入前会短暂按另一套补偿渲染。
/// 由 app.dart 启动引导恢复、设置页开关即时同步；两个 full_player 的
/// initState 监听它并在变化时 setState 重算补偿。
final ValueNotifier<bool> kWidePaneIgnoreCutoutEnabled =
    ValueNotifier<bool>(false);

/// 全屏播放器竖屏下的系统栏样式。
///
/// **重要**：[AmStyleFullPlayer._buildFullLayout] 中 AnnotatedRegion 的 value
/// 必须引用本常量，确保 applyImmersiveForOrientation 与 AnnotatedRegion
/// 使用同一引用——否则 SystemUiOverlayStyle 未重写 ==，引用不等会触发
/// 平台 channel 真实调用，导致系统栏反复重设（视觉闪烁）。
const SystemUiOverlayStyle kPlayerOverlayStyle = SystemUiOverlayStyle(
  statusBarColor: Color(0x00000000),
  statusBarIconBrightness: Brightness.light,
  systemNavigationBarColor: Color(0x00000000),
  systemNavigationBarIconBrightness: Brightness.light,
);

/// 主页面（非播放器）系统栏样式：surface 背景 + 主题亮度图标。
///
/// 供全屏播放器拖拽展开期间使用：展开完成前保持主页面外观，
/// 避免系统栏提前切换成播放器的透明 + 浅色图标样式造成闪烁。
SystemUiOverlayStyle mainPageOverlayStyle(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  final dark = Theme.of(context).brightness == Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: scheme.surface,
    statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    systemNavigationBarColor: scheme.surface,
    systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
  );
}

/// 全屏播放器当前是否应自动隐藏系统栏（非 Zen）。
///
/// 仅手机布局横屏且 [kLandscapeImmersiveEnabled] 开启时为 true；
/// 平板布局（[isPad]，由调用方用 `isPadLayout(context)` 求值）恒为 false。
bool playerLandscapeImmersiveNeeded({required bool isPad}) {
  if (isPad || !kLandscapeImmersiveEnabled) return false;
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  return view.physicalSize.width > view.physicalSize.height;
}

/// 根据当前屏幕方向启用或禁用全屏沉浸模式。
///
/// - 平板布局（[isPad]）：横竖屏都按竖屏处理，系统栏常显。
/// - 横屏（landscape）：[kLandscapeImmersiveEnabled] 开启时启用
///   [SystemUiMode.immersiveSticky]，隐藏状态栏和导航栏；关闭时按竖屏处理。
/// - 竖屏（portrait）：启用 [SystemUiMode.edgeToEdge]，导航栏透明，内容延伸到导航栏后面。
///
/// 调用时机：
/// - 全屏播放器 initState 时首次调用
/// - didChangeMetrics 回调中调用（用户旋转设备时响应）
/// - 全屏播放器 dispose 时调 [restoreSystemUi] 恢复（确保从横屏沉浸模式正确退出）
void applyImmersiveForOrientation({required bool isPad}) {
  if (playerLandscapeImmersiveNeeded(isPad: isPad)) {
    // 横屏：完全沉浸，隐藏状态栏和导航栏
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  } else {
    // 竖屏 / 平板 / 横屏但已关闭沉浸：edgeToEdge，导航栏透明，内容延伸到导航栏后面。
    // 先强制恢复系统栏显示：从 immersiveSticky（zen/横屏）切到 edgeToEdge 时，
    // 部分设备状态栏不会自动重新显示，必须先 manual 显式 show 再切 edgeToEdge。
    SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: SystemUiOverlay.values,
    );
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // 引用公共 const，与 AnnotatedRegion 共用同一实例
    // 避免引用不等触发平台 channel 真实调用导致闪烁
    SystemChrome.setSystemUIOverlayStyle(kPlayerOverlayStyle);
  }
}

/// 退出全屏播放器时恢复系统栏显示。
///
/// 恢复为 [SystemUiMode.manual]（状态栏 + 导航栏正常显示），
/// 随后主界面的 [_SystemUiUpdater] 会立即设置正确的 surface 色。
void restoreSystemUi({Color? navigationBarColor, Brightness? statusBarBrightness}) {
  SystemChrome.setEnabledSystemUIMode(
    SystemUiMode.manual,
    overlays: SystemUiOverlay.values,
  );
  SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
    statusBarColor: const Color(0x00000000),
    statusBarIconBrightness: statusBarBrightness ?? Brightness.dark,
    systemNavigationBarColor: navigationBarColor ?? const Color(0x00000000),
    systemNavigationBarIconBrightness: statusBarBrightness ?? Brightness.dark,
  ));
}
