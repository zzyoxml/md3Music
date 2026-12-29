import 'package:flutter/services.dart';

/// 系统播控面板（输出切换器）的 Dart 侧门面。
///
/// 原生侧按 ROM 自适应（见 `SystemMediaControlResolver.kt`）：小米走妙播详情页、
/// 三星走 MediaActivity，其余 ROM 按 SDK 分档走 AOSP 输出切换器 / SystemUI 弹窗 /
/// 设置面板；不跳蓝牙设置（设置页管的是配对，不是"现在从哪放"）。
///
/// **失败即降级**：非 Android、TV/老壳没注册插件、当前 ROM 没有可解析入口 ——
/// [isSwitcherSupported] 一律 false，由调用方隐藏入口；唤起失败返回 false，
/// 由调用方提示一句，绝不留点了没反应的按钮。
class MediaOutputService {
  MediaOutputService._();

  static const MethodChannel _channel = MethodChannel(
    'com.md3music.md3music/media_output',
  );

  /// 当前 ROM / 系统版本是否存在可用的系统播控入口。
  ///
  /// Android 14+ 恒为 true；更低版本取决于厂商组件、SystemUI 弹窗或设置面板
  /// 能否解析到系统应用。
  static Future<bool> isSwitcherSupported() async {
    try {
      return await _channel.invokeMethod<bool>('isSwitcherSupported') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 唤起系统播控面板。false = 无可解析入口 / 系统拒绝 / App 不在前台。
  static Future<bool> showSystemOutputSwitcher() async {
    try {
      return await _channel.invokeMethod<bool>('showSystemOutputSwitcher') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
