import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// MCP 调用结果的系统通知投递（Android 通知栏渠道 / Windows 操作中心 Toast）。
///
/// 与 `app_toast.dart` 的区别：那是应用内即时反馈（Toast），本类是**系统级**
/// 通知——调用发生在任意时机（含后台），用户不盯着 App 也能从系统通知栏看到
/// 「外部 AI 刚调了哪个工具、成功还是失败」。
///
/// 通道 `md3music/mcp_notify` 双端同名：
/// - Android（MainActivity）：`areEnabled` / `requestPermission` / `post`，
///   渠道 `mcp_calls`（IMPORTANCE_DEFAULT，静音投递避免轮询响铃）；
/// - Windows（flutter_window）：`areEnabled` / `requestPermission` 恒 true，
///   `post` 走 WinRT Toast（依赖 main.cpp 已设置的 AUMID 与开始菜单快捷方式）。
///
/// 全部方法吞异常：通知失败绝不能影响 MCP 服务本身（容错口径同 media_controls）。
class SystemNotificationService {
  SystemNotificationService._();

  static final SystemNotificationService instance = SystemNotificationService._();

  static const MethodChannel _channel = MethodChannel('md3music/mcp_notify');

  /// 系统通知是否已获授权（Android 13+ 运行时权限；其余平台恒 true）。
  Future<bool> areEnabled() async {
    try {
      return await _channel.invokeMethod<bool>('areEnabled') ?? true;
    } catch (e) {
      debugPrint('[mcp_notify] areEnabled 失败，按已授权处理: $e');
      return true;
    }
  }

  /// 申请系统通知权限（Android 13+；其余平台恒 true）。
  Future<bool> requestPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? true;
    } catch (e) {
      debugPrint('[mcp_notify] requestPermission 失败，按已授权处理: $e');
      return true;
    }
  }

  /// 投递一条系统通知。任何失败静默吞掉（debug 留痕）。
  Future<void> post({required String title, required String body}) async {
    try {
      await _channel.invokeMethod<void>('post', <String, Object?>{
        'title': title,
        'body': body,
      });
    } catch (e) {
      debugPrint('[mcp_notify] post 失败: $e');
    }
  }

  /// MCP 调用结果通知的统一入口：先查授权，未授权则申请一次再复查，
  /// 仍不足（用户拒绝）静默跳过——不阻塞调用链路，也不向调用点抛异常。
  ///
  /// [tool] 是 MCP 工具名（如 `md3_play_song`）；[ok] 为调用是否成功；
  /// [detail] 可选的失败细节（≤60 字符）。
  Future<void> showMcpCallNotification({
    required String tool,
    required bool ok,
    String? detail,
  }) async {
    if (!await areEnabled()) {
      await requestPermission();
      if (!await areEnabled()) return;
    }
    await post(
      title: 'MD3Music · MCP 调用',
      body: ok
          ? '$tool 成功'
          : (detail == null ? '$tool 失败' : '$tool 失败：$detail'),
    );
  }
}
