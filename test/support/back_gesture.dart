import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Flutter Android 预测性返回的手势通道（与 `WidgetsBinding` 内部一致）。
const String kBackGestureChannel = 'flutter/backgesture';

/// 测试侧模拟 `flutter/backgesture` 平台消息，不依赖真实 Android 设备。
///
/// 参数格式来自 `PredictiveBackEvent.fromMap`：
/// `{touchOffset: [x, y], progress: 0..1, swipeEdge: 0|1}`。
class BackGestureSimulator {
  BackGestureSimulator._(this._messenger);

  factory BackGestureSimulator() {
    return BackGestureSimulator._(
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger,
    );
  }

  final TestDefaultBinaryMessenger _messenger;

  Future<void> _send(String method, [Object? arguments]) async {
    final data = const StandardMethodCodec().encodeMethodCall(
      MethodCall(method, arguments),
    );
    await _messenger.handlePlatformMessage(kBackGestureChannel, data, (_) {});
  }

  Map<String, Object?> _event({
    required double progress,
    bool isButtonEvent = false,
    int swipeEdge = 0,
  }) {
    return <String, Object?>{
      // isButtonEvent 的判定：touchOffset 为 null，或 progress==0 且 offset 为 (0,0)。
      'touchOffset': isButtonEvent ? null : <double>[1.0, 120.0],
      'progress': progress,
      'swipeEdge': swipeEdge,
    };
  }

  Future<void> start({
    double progress = 0.0,
    bool isButtonEvent = false,
    int swipeEdge = 0,
  }) {
    return _send(
      'startBackGesture',
      _event(
        progress: progress,
        isButtonEvent: isButtonEvent,
        swipeEdge: swipeEdge,
      ),
    );
  }

  Future<void> update({
    required double progress,
    bool isButtonEvent = false,
    int swipeEdge = 0,
  }) {
    return _send(
      'updateBackGestureProgress',
      _event(
        progress: progress,
        isButtonEvent: isButtonEvent,
        swipeEdge: swipeEdge,
      ),
    );
  }

  Future<void> commit() => _send('commitBackGesture');

  Future<void> cancel() => _send('cancelBackGesture');
}