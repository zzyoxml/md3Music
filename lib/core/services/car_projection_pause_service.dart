import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../build_flags.dart';
import '../platform_capabilities.dart';

/// 投屏断连暂停 / 重连续播的纯状态机（不依赖 Flutter 通道与播放器，便于单测）。
///
/// 规则：
/// - 首次喂入快照只建立基线，绝不动作（启动时本来就没连投屏不能因此暂停/恢复）；
/// - 连接 true → false：仅当当前正在播放才请求 pause，并记「断连自动暂停」资格；
///   本来就没在播放时不动作，也不留恢复资格；
/// - 断开期间只要发现已在播放（例如用户在手机上手动续播）立即清掉恢复资格；
/// - false → true：仅当持有恢复资格且当前仍未在播才请求 resume，否则不动作。
enum CarProjectionGuardAction { none, pause, resume }

class CarProjectionPausePolicy {
  bool _initialized = false;
  bool _wasProjected = false;
  bool _pausedByDisconnect = false;

  /// 当前是否持有「断连自动暂停后待恢复」资格（测试与诊断用）。
  bool get pausedByDisconnect => _pausedByDisconnect;

  CarProjectionGuardAction update({
    required bool projected,
    required bool isPlaying,
    required bool enabled,
  }) {
    if (!enabled) {
      reset();
      return CarProjectionGuardAction.none;
    }
    if (!_initialized) {
      _initialized = true;
      _wasProjected = projected;
      return CarProjectionGuardAction.none;
    }
    final bool previous = _wasProjected;
    _wasProjected = projected;
    if (isPlaying) _pausedByDisconnect = false;

    if (previous && !projected) {
      if (isPlaying) {
        _pausedByDisconnect = true;
        return CarProjectionGuardAction.pause;
      }
      return CarProjectionGuardAction.none;
    }
    if (!previous && projected && _pausedByDisconnect) {
      _pausedByDisconnect = false;
      return CarProjectionGuardAction.resume;
    }
    return CarProjectionGuardAction.none;
  }

  /// 检测到外部（非本服务）已让播放器进入播放态时调用，作废恢复资格。
  void notifyExternalPlaybackStarted() {
    _pausedByDisconnect = false;
  }

  void reset() {
    _initialized = false;
    _wasProjected = false;
    _pausedByDisconnect = false;
  }
}

/// 车机投屏断连暂停 / 重连续播服务（仅 Android 非 TV 生效）。
///
/// 原生 [CarProjectionGuard] 通过通道 `com.md3music.md3music/car_projection_guard`
/// 在投屏虚拟屏（非默认 Display）增删时推送连接态；本服务据 [CarProjectionPausePolicy]
/// 决定动作后直接回调 `PlayerProvider` 的 pause/resume，保证媒体会话、通知和进度同步。
/// 多个 pause/resume 严格串行执行，避免断连后秒重连时旧 pause 晚到把新 resume 盖掉。
class CarProjectionPauseService {
  CarProjectionPauseService._();

  static final CarProjectionPauseService instance = CarProjectionPauseService._();

  /// 单测专用独立实例，避免跨用例共享单例状态。
  @visibleForTesting
  factory CarProjectionPauseService.forTest() => CarProjectionPauseService._();

  static const MethodChannel _channel = MethodChannel(
    'com.md3music.md3music/car_projection_guard',
  );

  final CarProjectionPausePolicy policy = CarProjectionPausePolicy();

  /// 覆盖平台门（默认 `supportsCarWith && !kTvBuild`），便于桌面宿主单测。
  @visibleForTesting
  bool Function()? supportedOverride;

  bool _attached = false;
  bool _lastProjected = false;

  /// 已决定下发但尚未执行完的 pause 数：在途期间播放器 `isPlaying` 可能仍为 true，
  /// 不能被误判成「用户手动在播」而吞掉紧随其后的重连续播。
  int _pendingPauseCount = 0;
  Future<void> _serial = Future<void>.value();

  bool Function() _isPlaying = () => false;
  bool Function() _enabled = () => false;
  Future<void> Function() _onPause = () async {};
  Future<void> Function() _onResume = () async {};
  Listenable? _settingsListenable;
  Listenable? _playbackListenable;

  Future<void> attach({
    required bool Function() isPlaying,
    required Future<void> Function() onPause,
    required Future<void> Function() onResume,
    required bool Function() enabled,
    required Listenable settingsListenable,
    Listenable? playbackListenable,
  }) async {
    detach();
    final bool supported =
        supportedOverride?.call() ?? (supportsCarWith && !kTvBuild);
    if (!supported) return;

    _attached = true;
    _isPlaying = isPlaying;
    _onPause = onPause;
    _onResume = onResume;
    _enabled = enabled;
    _settingsListenable = settingsListenable..addListener(_onSettingsChanged);
    _playbackListenable = playbackListenable
      ?..addListener(_onPlaybackChanged);

    _channel.setMethodCallHandler(_handleCall);
    try {
      final bool? initial = await _channel.invokeMethod<bool>(
        'getProjectionConnected',
      );
      if (!_attached || initial == null) return;
      _applyProjection(initial);
    } catch (_) {
      // 通道不可用（模拟器/无原生注册）：保持静默不动作，不影响正常播放。
    }
  }

  void detach() {
    if (!_attached) return;
    _attached = false;
    _settingsListenable?.removeListener(_onSettingsChanged);
    _playbackListenable?.removeListener(_onPlaybackChanged);
    _settingsListenable = null;
    _playbackListenable = null;
    try {
      _channel.setMethodCallHandler(null);
    } catch (_) {}
    policy.reset();
    _pendingPauseCount = 0;
    _serial = Future<void>.value();
  }

  Future<dynamic> _handleCall(MethodCall call) async {
    if (!_attached) return null;
    if (call.method == 'onProjectionChanged' && call.arguments is bool) {
      _applyProjection(call.arguments as bool);
    }
    return null;
  }

  void _applyProjection(bool projected) {
    if (!_attached) return;
    _lastProjected = projected;
    final CarProjectionGuardAction action = policy.update(
      projected: projected,
      isPlaying: _effectiveIsPlaying,
      enabled: _enabled(),
    );
    if (action != CarProjectionGuardAction.none) _enqueue(action);
  }

  void _onSettingsChanged() {
    if (!_attached) return;
    // 开关关闭/重开时走同一入口：关闭清空挂起资格，重开只重建当前连接基线不动作。
    final CarProjectionGuardAction action = policy.update(
      projected: _lastProjected,
      isPlaying: _effectiveIsPlaying,
      enabled: _enabled(),
    );
    if (action != CarProjectionGuardAction.none) _enqueue(action);
  }

  bool get _effectiveIsPlaying => _isPlaying() && _pendingPauseCount == 0;

  void _onPlaybackChanged() {
    if (!_attached) return;
    if (_isPlaying() && _pendingPauseCount == 0) {
      policy.notifyExternalPlaybackStarted();
    }
  }

  void _enqueue(CarProjectionGuardAction action) {
    if (action == CarProjectionGuardAction.pause) _pendingPauseCount++;
    _serial = _serial.then((_) async {
      try {
        if (!_attached || !_enabled()) return;
        if (action == CarProjectionGuardAction.pause) {
          if (!_isPlaying()) return;
          debugPrint('[CarProjection] 投屏断开，自动暂停播放');
          await _onPause();
        } else if (action == CarProjectionGuardAction.resume) {
          if (_isPlaying()) return;
          debugPrint('[CarProjection] 车机投屏重连，自动恢复播放');
          await _onResume();
        }
      } finally {
        if (action == CarProjectionGuardAction.pause) _pendingPauseCount--;
      }
    }).catchError((Object e) {
      debugPrint('[CarProjection] 执行断连/续播动作失败: $e');
    });
  }
}
