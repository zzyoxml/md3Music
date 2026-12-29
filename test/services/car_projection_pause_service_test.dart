import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/car_projection_pause_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CarProjectionPausePolicy 纯状态机', () {
    test('初始快照只建基线，不触发任何暂停/恢复', () {
      final p = CarProjectionPausePolicy();
      expect(
        p.update(projected: false, isPlaying: true, enabled: true),
        CarProjectionGuardAction.none,
      );
      final p2 = CarProjectionPausePolicy();
      expect(
        p2.update(projected: true, isPlaying: false, enabled: true),
        CarProjectionGuardAction.none,
      );
      expect(p2.pausedByDisconnect, isFalse);
    });

    test('播放中断连立即暂停，车机重连自动恢复且只恢复一次', () {
      final p = CarProjectionPausePolicy();
      p.update(projected: true, isPlaying: true, enabled: true);
      expect(
        p.update(projected: false, isPlaying: true, enabled: true),
        CarProjectionGuardAction.pause,
      );
      expect(p.pausedByDisconnect, isTrue);
      expect(
        p.update(projected: true, isPlaying: false, enabled: true),
        CarProjectionGuardAction.resume,
      );
      expect(p.pausedByDisconnect, isFalse);
      // 已在连车状态重复快照不重复 resume
      expect(
        p.update(projected: true, isPlaying: true, enabled: true),
        CarProjectionGuardAction.none,
      );
    });

    test('断连时本来就没在播放：不暂停也不留恢复资格', () {
      final p = CarProjectionPausePolicy();
      p.update(projected: true, isPlaying: false, enabled: true);
      expect(
        p.update(projected: false, isPlaying: false, enabled: true),
        CarProjectionGuardAction.none,
      );
      expect(
        p.update(projected: true, isPlaying: false, enabled: true),
        CarProjectionGuardAction.none,
      );
    });

    test('断开自动暂停后用户手动播放：重连不重复恢复也不打断', () {
      final p = CarProjectionPausePolicy();
      p.update(projected: true, isPlaying: true, enabled: true);
      p.update(projected: false, isPlaying: true, enabled: true);
      // 用户手动点了播放，播放器广播 isPlaying=true
      p.notifyExternalPlaybackStarted();
      expect(p.pausedByDisconnect, isFalse);
      expect(
        p.update(projected: true, isPlaying: true, enabled: true),
        CarProjectionGuardAction.none,
      );
    });

    test('开关关闭清空挂起资格，重新开启只建基线不补恢复', () {
      final p = CarProjectionPausePolicy();
      p.update(projected: true, isPlaying: true, enabled: true);
      p.update(projected: false, isPlaying: true, enabled: true);
      expect(
        p.update(projected: false, isPlaying: false, enabled: false),
        CarProjectionGuardAction.none,
      );
      expect(p.pausedByDisconnect, isFalse);
      // 重新打开开关时仍处于断开态：不得立刻恢复或改变播放
      expect(
        p.update(projected: false, isPlaying: false, enabled: true),
        CarProjectionGuardAction.none,
      );
      expect(
        p.update(projected: true, isPlaying: false, enabled: true),
        CarProjectionGuardAction.none,
      );
    });
  });

  group('CarProjectionPauseService 通道与执行链路', () {
    const MethodChannel channel = MethodChannel(
      'com.md3music.md3music/car_projection_guard',
    );

    late CarProjectionPauseService svc;
    late bool playing;
    late bool enabled;
    late bool nativeProjected;
    late ChangeNotifier settingsNotifier;
    late ChangeNotifier playerNotifier;
    late List<String> events;

    setUp(() {
      playing = false;
      enabled = true;
      nativeProjected = true;
      settingsNotifier = ChangeNotifier();
      playerNotifier = ChangeNotifier();
      events = <String>[];
      svc = CarProjectionPauseService.forTest()..supportedOverride = () => true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method == 'getProjectionConnected') return nativeProjected;
        return null;
      });
    });

    tearDown(() async {
      svc.detach();
      settingsNotifier.dispose();
      playerNotifier.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    Future<void> attachService({
      Future<void> Function()? customPause,
      Future<void> Function()? customResume,
    }) {
      return svc.attach(
        isPlaying: () => playing,
        onPause: customPause ??
            () async {
              events.add('pause');
              playing = false;
            },
        onResume: customResume ??
            () async {
              events.add('resume');
              playing = true;
            },
        enabled: () => enabled,
        settingsListenable: settingsNotifier,
        playbackListenable: playerNotifier,
      );
    }

    Future<void> pushProjection(bool connected) async {
      final ByteData data = const StandardMethodCodec()
          .encodeMethodCall(MethodCall('onProjectionChanged', connected));
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        'com.md3music.md3music/car_projection_guard',
        data,
        (_) {},
      );
      // 等串行队列排空
      await Future<void>.delayed(Duration.zero);
    }

    test('原生推送断连→暂停，重连→续播；关闭开关后不再动作', () async {
      playing = true;
      nativeProjected = true;
      await attachService();
      expect(events, isEmpty, reason: '启动初始快照不得触发动作');

      await pushProjection(false);
      expect(events, ['pause']);
      expect(playing, isFalse);

      await pushProjection(true);
      expect(events, ['pause', 'resume']);
      expect(playing, isTrue);

      // 关掉开关：断连不再暂停
      enabled = false;
      settingsNotifier.notifyListeners();
      playing = true;
      await pushProjection(false);
      expect(events, ['pause', 'resume']);
    });

    test('断连后外部播放器监听回报正在播放：重连不重复下发 resume', () async {
      playing = true;
      nativeProjected = true;
      await attachService();
      await pushProjection(false);
      expect(events, ['pause']);

      // 模拟用户点了播放（PlayerProvider 通知 listeners）
      playing = true;
      playerNotifier.notifyListeners();

      await pushProjection(true);
      expect(events, ['pause'], reason: '用户已手动续播，重连不得再次 resume');
    });

    test('快速断开又重连时 pause/resume 严格串行不颠倒', () async {
      playing = true;
      nativeProjected = true;
      final pauseStarted = Completer<void>();
      final releasePause = Completer<void>();
      await attachService(
        customPause: () async {
          events.add('pause:start');
          pauseStarted.complete();
          await releasePause.future;
          playing = false;
          events.add('pause:end');
        },
        customResume: () async {
          events.add('resume');
          playing = true;
        },
      );

      unawaited(pushProjection(false));
      await pauseStarted.future;
      unawaited(pushProjection(true));
      // pause 还没放完前，resume 绝不能提前插入执行
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(events, ['pause:start']);

      releasePause.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events, ['pause:start', 'pause:end', 'resume']);
    });
  });
}
