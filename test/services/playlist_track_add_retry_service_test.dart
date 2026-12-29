import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/playlist_track_add_retry_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const taskArgs = (
    listid: '12345',
    globalCollectionId: 'gid-12345',
    listName: '我的歌单',
    songData: '月亮之上|hashabc|1|2',
    songHash: 'hashabc',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('首次立即成功：不写队列、不提示失败，推进时间不再有任何重试', () {
    fakeAsync((async) {
      var addCalls = 0;
      var failedNotices = 0;
      final svc = PlaylistTrackAddRetryService.forTest(
        addTracks: (listid, data) async {
          addCalls++;
          return <String, dynamic>{'status': 1};
        },
      );
      unawaited(svc.syncNewAdd(
        listid: taskArgs.listid,
        globalCollectionId: taskArgs.globalCollectionId,
        listName: taskArgs.listName,
        songData: taskArgs.songData,
        songHash: taskArgs.songHash,
        onSyncFailed: () => failedNotices++,
      ));
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 15));
      async.flushMicrotasks();
      expect(addCalls, 1);
      expect(failedNotices, 0);
      svc.dispose();
      async.flushTimers();
    });
  });

  test('首次返回 null：首次后第 2、4、6 分钟各重试一次共 3 轮，最多重试 3 次', () {
    fakeAsync((async) {
      final addTimesMs = <int>[];
      var failedNotices = 0;
      late int elapsedMin;
      elapsedMin = 0;
      final svc = PlaylistTrackAddRetryService.forTest(
        addTracks: (listid, data) async {
          addTimesMs.add(elapsedMin);
          return null; // 持续失败
        },
        checkExisting: (gid, hash) async => false,
      );

      unawaited(svc.syncNewAdd(
        listid: taskArgs.listid,
        globalCollectionId: taskArgs.globalCollectionId,
        listName: taskArgs.listName,
        songData: taskArgs.songData,
        songHash: taskArgs.songHash,
        onSyncFailed: () => failedNotices++,
      ));
      async.flushMicrotasks();
      expect(addTimesMs, <int>[0]);
      expect(failedNotices, 1);

      elapsedMin = 2;
      async.elapse(const Duration(minutes: 2));
      async.flushMicrotasks();
      expect(addTimesMs, <int>[0, 2]);

      elapsedMin = 4;
      async.elapse(const Duration(minutes: 2));
      async.flushMicrotasks();
      expect(addTimesMs, <int>[0, 2, 4]);

      elapsedMin = 6;
      async.elapse(const Duration(minutes: 2));
      async.flushMicrotasks();
      expect(addTimesMs, <int>[0, 2, 4, 6]);

      // 3 轮重试结束后不再继续挂本次会话定时器
      async.elapse(const Duration(minutes: 20));
      async.flushMicrotasks();
      expect(addTimesMs, <int>[0, 2, 4, 6]);

      svc.dispose();
      async.flushTimers();
    });
  });

  test('第 2 分钟重试成功后：后面 4/6 分钟不再重试，下次打开也不再重试', () {
    fakeAsync((async) {
      var addCalls = 0;
      var failThenSucceed = true;
      final svc = PlaylistTrackAddRetryService.forTest(
        addTracks: (listid, data) async {
          addCalls++;
          if (failThenSucceed) {
            failThenSucceed = false;
            return null;
          }
          return <String, dynamic>{'status': 1};
        },
        checkExisting: (gid, hash) async => false,
      );
      unawaited(svc.syncNewAdd(
        listid: taskArgs.listid,
        globalCollectionId: taskArgs.globalCollectionId,
        listName: taskArgs.listName,
        songData: taskArgs.songData,
        songHash: taskArgs.songHash,
      ));
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 2));
      async.flushMicrotasks();
      expect(addCalls, 2, reason: '第 2 分钟重试成功');

      async.elapse(const Duration(minutes: 10));
      async.flushMicrotasks();
      expect(addCalls, 2, reason: '成功后不得再触发 4/6 分钟重试');
      svc.dispose();
      async.flushTimers();

      // 模拟下次启动：新实例读同一 SharedPreferences，队列为空不应发起重试
      var startupAddCalls = 0;
      final nextLaunch = PlaylistTrackAddRetryService.forTest(
        isLoggedInWhenReady: () async => true,
        addTracks: (listid, data) async {
          startupAddCalls++;
          return <String, dynamic>{'status': 1};
        },
      );
      unawaited(nextLaunch.restoreOnStartup());
      async.flushMicrotasks();
      expect(startupAddCalls, 0);
      nextLaunch.dispose();
      async.flushTimers();
    });
  });

  test('重试前查重发现上次其实已写入：不再重复写入，直接出队并取消后续定时', () {
    fakeAsync((async) {
      var addCalls = 0;
      var alreadyInList = false;
      final svc = PlaylistTrackAddRetryService.forTest(
        addTracks: (listid, data) async {
          addCalls++;
          return null; // 模拟服务端已写入但响应丢失/返回 null
        },
        checkExisting: (gid, hash) async => alreadyInList,
      );
      unawaited(svc.syncNewAdd(
        listid: taskArgs.listid,
        globalCollectionId: taskArgs.globalCollectionId,
        listName: taskArgs.listName,
        songData: taskArgs.songData,
        songHash: taskArgs.songHash,
      ));
      async.flushMicrotasks();
      expect(addCalls, 1);

      // 第 2 分钟到之前，用户在别处看到歌曲其实已在歌单里
      alreadyInList = true;
      async.elapse(const Duration(minutes: 2));
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 10));
      async.flushMicrotasks();
      expect(addCalls, 1, reason: '查重发现已在歌单则不应重复 addPlaylistTracks');
      svc.dispose();
      async.flushTimers();
    });
  });

  test('3 轮失败留给下次启动重试：启动后成功出队、失败保留，未登录不发起', () {
    fakeAsync((async) {
      var firstRoundAddCalls = 0;
      final failingSvc = PlaylistTrackAddRetryService.forTest(
        addTracks: (listid, data) async {
          firstRoundAddCalls++;
          return null;
        },
        checkExisting: (gid, hash) async => false,
      );
      // 制造两条失败任务入队
      for (final id in ['101', '102']) {
        unawaited(failingSvc.syncNewAdd(
          listid: id,
          globalCollectionId: 'gid-$id',
          listName: '歌单$id',
          songData: '歌|hash$id|0|0',
          songHash: 'hash$id',
        ));
      }
      async.flushMicrotasks();
      // 跑完 3 轮定时重试
      async.elapse(const Duration(minutes: 6));
      async.flushMicrotasks();
      expect(firstRoundAddCalls, 8); // 2 条 × (首次 1 + 重试 3)
      failingSvc.dispose();
      async.flushTimers();

      // 下次启动但尚未登录：不发起请求
      var unauthAddCalls = 0;
      final unauthSvc = PlaylistTrackAddRetryService.forTest(
        isLoggedInWhenReady: () async => false,
        addTracks: (listid, data) async {
          unauthAddCalls++;
          return <String, dynamic>{'status': 1};
        },
      );
      unawaited(unauthSvc.restoreOnStartup());
      async.flushMicrotasks();
      expect(unauthAddCalls, 0);
      unauthSvc.dispose();

      // 已登录启动：101 成功、102 仍失败
      final retriedListids = <String>[];
      final authSvc = PlaylistTrackAddRetryService.forTest(
        isLoggedInWhenReady: () async => true,
        checkExisting: (gid, hash) async => false,
        addTracks: (listid, data) async {
          retriedListids.add(listid);
          return listid == '101' ? <String, dynamic>{'status': 1} : null;
        },
      );
      unawaited(authSvc.restoreOnStartup());
      async.flushMicrotasks();
      expect(retriedListids, hasLength(2));
      expect(retriedListids.toSet(), <String>{'101', '102'});

      // 再启动一次：只剩 102 需要重试（101 成功后下次打开不再重试）
      final retriedAgain = <String>[];
      final thirdLaunch = PlaylistTrackAddRetryService.forTest(
        isLoggedInWhenReady: () async => true,
        checkExisting: (gid, hash) async => false,
        addTracks: (listid, data) async {
          retriedAgain.add(listid);
          return <String, dynamic>{'status': 1};
        },
      );
      unawaited(thirdLaunch.restoreOnStartup());
      async.flushMicrotasks();
      expect(retriedAgain, <String>['102']);
      authSvc.dispose();
      thirdLaunch.dispose();
      async.flushTimers();
    });
  });

  test('失败后用户手动再添加同一首歌到同一歌单且立即成功：清掉旧定时重试', () {
    fakeAsync((async) {
      var callCount = 0;
      final svc = PlaylistTrackAddRetryService.forTest(
        addTracks: (listid, data) async {
          callCount++;
          return callCount == 1 ? null : <String, dynamic>{'status': 1};
        },
        checkExisting: (gid, hash) async => false,
      );
      unawaited(svc.syncNewAdd(
        listid: taskArgs.listid,
        globalCollectionId: taskArgs.globalCollectionId,
        listName: taskArgs.listName,
        songData: taskArgs.songData,
        songHash: taskArgs.songHash,
      ));
      async.flushMicrotasks();
      expect(callCount, 1);

      // 用户手动再点一次添加，这次立即成功
      unawaited(svc.syncNewAdd(
        listid: taskArgs.listid,
        globalCollectionId: taskArgs.globalCollectionId,
        listName: taskArgs.listName,
        songData: taskArgs.songData,
        songHash: taskArgs.songHash,
      ));
      async.flushMicrotasks();
      expect(callCount, 2);

      async.elapse(const Duration(minutes: 10));
      async.flushMicrotasks();
      expect(callCount, 2, reason: '旧任务的定时重试必须被取消');
      svc.dispose();
      async.flushTimers();
    });
  });
}
