import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:md3music/core/services/audio_service_io.dart';

/// P0-5：通话模式兜底轮询门控。
///
/// 原生 OnModeChangedListener（API 31+）可用时永不轮询；仅原生不可用时
/// 才在播放中 / 通话暂停态按 2s 轮询，暂停且非通话暂停立即停表。
void main() {
  group('shouldPollCallMode', () {
    test('原生可用：播放中也不轮询', () {
      expect(
        shouldPollCallMode(
          watchRequested: true,
          nativeWatchAvailable: true,
          playing: true,
          pausedByCall: false,
        ),
        isFalse,
      );
    });

    test('原生不可用：播放中 / 通话暂停态轮询', () {
      expect(
        shouldPollCallMode(
          watchRequested: true,
          nativeWatchAvailable: false,
          playing: true,
          pausedByCall: false,
        ),
        isTrue,
      );
      expect(
        shouldPollCallMode(
          watchRequested: true,
          nativeWatchAvailable: false,
          playing: false,
          pausedByCall: true,
        ),
        isTrue,
      );
    });

    test('暂停且非通话暂停 / 未请求监听：不轮询', () {
      expect(
        shouldPollCallMode(
          watchRequested: true,
          nativeWatchAvailable: false,
          playing: false,
          pausedByCall: false,
        ),
        isFalse,
      );
      expect(
        shouldPollCallMode(
          watchRequested: false,
          nativeWatchAvailable: false,
          playing: true,
          pausedByCall: true,
        ),
        isFalse,
      );
    });
  });

  group('CallModePollController', () {
    test('原生可用：播放中也不建 Timer，零轮询', () {
      fakeAsync((async) {
        var polls = 0;
        final controller = CallModePollController(onPoll: () => polls++);
        controller.sync(
          watchRequested: true,
          nativeWatchAvailable: true,
          playing: true,
          pausedByCall: false,
        );
        expect(controller.isPolling, isFalse);
        async.elapse(const Duration(seconds: 6));
        expect(polls, 0);
        controller.dispose();
      });
    });

    test('原生不可用：播放起表（2s 一次），暂停停表', () {
      fakeAsync((async) {
        var polls = 0;
        final controller = CallModePollController(onPoll: () => polls++);
        controller.sync(
          watchRequested: true,
          nativeWatchAvailable: false,
          playing: true,
          pausedByCall: false,
        );
        expect(controller.isPolling, isTrue);
        async.elapse(const Duration(seconds: 4));
        expect(polls, 2);

        controller.sync(
          watchRequested: true,
          nativeWatchAvailable: false,
          playing: false,
          pausedByCall: false,
        );
        expect(controller.isPolling, isFalse);
        async.elapse(const Duration(seconds: 4));
        expect(polls, 2, reason: '暂停后 Timer 已取消，不再空转唤醒');
        controller.dispose();
      });
    });

    test('通话暂停态保留轮询，通话结束标记清除后停表', () {
      fakeAsync((async) {
        var polls = 0;
        final controller = CallModePollController(onPoll: () => polls++);
        controller.sync(
          watchRequested: true,
          nativeWatchAvailable: false,
          playing: false,
          pausedByCall: true,
        );
        expect(controller.isPolling, isTrue);
        async.elapse(const Duration(seconds: 2));
        expect(polls, 1);

        controller.sync(
          watchRequested: true,
          nativeWatchAvailable: false,
          playing: false,
          pausedByCall: false,
        );
        expect(controller.isPolling, isFalse);
        async.elapse(const Duration(seconds: 4));
        expect(polls, 1);
        controller.dispose();
      });
    });

    test('原生监听探测成功后立即停掉已启动的兜底轮询', () {
      fakeAsync((async) {
        var polls = 0;
        final controller = CallModePollController(onPoll: () => polls++);
        controller.sync(
          watchRequested: true,
          nativeWatchAvailable: false,
          playing: true,
          pausedByCall: false,
        );
        expect(controller.isPolling, isTrue);
        async.elapse(const Duration(seconds: 1));
        expect(polls, 0);

        controller.sync(
          watchRequested: true,
          nativeWatchAvailable: true,
          playing: true,
          pausedByCall: false,
        );
        expect(controller.isPolling, isFalse);
        async.elapse(const Duration(seconds: 6));
        expect(polls, 0);
        controller.dispose();
      });
    });
  });
}