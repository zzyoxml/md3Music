import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 后台播放可靠性检测结果。
class BackgroundReliabilityStatus {
  /// 通知权限是否开启（Android 13+ 运行时；低版本恒 true）。
  final bool notificationsEnabled;

  /// 是否已豁免电池优化（后台不被系统省电策略冻结/限制）。
  final bool ignoringBatteryOptimizations;

  /// 系统「省电策略」是否受限（非「无限制」）。
  ///
  /// 小米系（MIUI / HyperOS）的省电策略由 PowerKeeper 管控，官方文档说明受限时
  /// `ActivityManager.isBackgroundRestricted()` 返回 true（仅「无限制」取消限制）；
  /// 原生侧将其与电池优化豁免状态合并：任一受限即为 true。
  /// 查询失败/非 Android 为 false（不提示）。
  final bool powerPolicyRestricted;

  /// 当前设备 SDK 版本；桌面端/查询失败记 0。
  final int sdkInt;

  const BackgroundReliabilityStatus({
    required this.notificationsEnabled,
    required this.ignoringBatteryOptimizations,
    required this.sdkInt,
    this.powerPolicyRestricted = false,
  });

  /// 原生通道返回兜底结果（查询失败时使用）。
  const BackgroundReliabilityStatus.fallback()
      : notificationsEnabled = true,
        ignoringBatteryOptimizations = false,
        powerPolicyRestricted = false,
        sdkInt = 0;

  factory BackgroundReliabilityStatus.fromMap(Map<dynamic, dynamic> map) {
    final bool ignoring =
        map['ignoringBatteryOptimizations'] as bool? ?? false;
    return BackgroundReliabilityStatus(
      notificationsEnabled: map['notificationsEnabled'] as bool? ?? true,
      ignoringBatteryOptimizations: ignoring,
      powerPolicyRestricted:
          map['powerPolicyRestricted'] as bool? ?? !ignoring,
      sdkInt: map['sdkInt'] as int? ?? 0,
    );
  }
}

/// 后台播放可靠性服务：查询通知权限 / 电池优化豁免状态，并跳转对应系统设置页。
///
/// 对应原生通道 `com.md3music.md3music/background_guard`（MainActivity.kt）。
/// 仅 Android 存在对应实现；其余平台调用返回兜底状态，不抛异常、不跳转。
class BackgroundReliabilityService {
  BackgroundReliabilityService._();

  static final BackgroundReliabilityService instance =
      BackgroundReliabilityService._();

  static const MethodChannel _channel =
      MethodChannel('com.md3music.md3music/background_guard');

  /// 查询三项系统状态。通道不可用或查询失败时返回兜底结果。
  Future<BackgroundReliabilityStatus> check() async {
    if (!Platform.isAndroid) return const BackgroundReliabilityStatus.fallback();
    try {
      final result =
          await _channel.invokeMethod<Map<dynamic, dynamic>>('check');
      if (result == null) return const BackgroundReliabilityStatus.fallback();
      return BackgroundReliabilityStatus.fromMap(result);
    } catch (e) {
      debugPrint('[background_guard] check 失败，按兜底处理: $e');
      return const BackgroundReliabilityStatus.fallback();
    }
  }

  /// 跳转本应用通知设置页。返回是否成功拉起系统页。
  Future<bool> openNotificationSettings() => _open('openNotificationSettings');

  /// 跳转电池优化豁免页。
  Future<bool> openBatteryOptimizationSettings() =>
      _open('openBatteryOptimizationSettings');

  /// 跳转应用详情页（部分 ROM 的自启动 / 后台限制项挂在此处）。
  Future<bool> openAppDetails() => _open('openAppDetails');

  Future<bool> _open(String method) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>(method) ?? false;
    } catch (e) {
      debugPrint('[background_guard] $method 跳转失败: $e');
      return false;
    }
  }
}
