import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/kugou_api/kugou_api_client.dart';

/// 一条「已乐观提示、后台尚未确认同步成功」的加歌任务。
///
/// 持久化在 SharedPreferences：既支撑本次会话的定时重试，也支撑跨进程重启后的
/// 「下次启动时重试」（兑现原失败 toast 文案的承诺）。
class PendingPlaylistTrackAdd {
  const PendingPlaylistTrackAdd({
    required this.listid,
    required this.globalCollectionId,
    required this.listName,
    required this.songData,
    required this.songHash,
  });

  factory PendingPlaylistTrackAdd.fromJson(Map<String, dynamic> json) {
    return PendingPlaylistTrackAdd(
      listid: json['listid']?.toString() ?? '',
      globalCollectionId: json['globalCollectionId']?.toString() ?? '',
      listName: json['listName']?.toString() ?? '',
      songData: json['songData']?.toString() ?? '',
      songHash: json['songHash']?.toString() ?? '',
    );
  }

  final String listid;
  final String globalCollectionId;
  final String listName;
  final String songData;
  final String songHash;

  String get key => '$listid|$songHash';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'listid': listid,
        'globalCollectionId': globalCollectionId,
        'listName': listName,
        'songData': songData,
        'songHash': songHash,
      };
}

/// 「添加到歌单」后台同步失败重试服务。
///
/// 规则：
/// - 首次手动添加立即同步一次；成功即清掉同 key 旧任务与定时器，直接结束；
/// - 返回 null（或网络异常）：写入持久化队列、触发一次失败提示，并在本次进程内
///   每 2 分钟重试一轮、共 3 轮（首次失败后的第 2、4、6 分钟）；
/// - 任一次重试前先用 `getPlaylistTrackAll` 查重：若上次其实已写入成功（仅响应丢失），
///   视为已成功，直接出队并取消后续重试，绝不重复写入；
/// - 任一次重试成功立即取消后续定时器并移出持久化队列（下次启动不再重试）；
/// - 3 轮仍未成功：本次不再定时重试，任务留在持久化队列，下次启动且登录态就绪后
///   自动重试一次（仍失败则继续留在队列，待再下次启动）。
class PlaylistTrackAddRetryService {
  PlaylistTrackAddRetryService._();

  static final PlaylistTrackAddRetryService instance =
      PlaylistTrackAddRetryService._();

  @visibleForTesting
  factory PlaylistTrackAddRetryService.forTest({
    Future<Map<String, dynamic>?> Function(String listid, String data)? addTracks,
    Future<bool?> Function(String gid, String songHash)? checkExisting,
    Future<bool> Function()? isLoggedInWhenReady,
  }) {
    return PlaylistTrackAddRetryService._()
      .._addTracksImpl = addTracks ?? instance._addTracksImpl
      .._checkExistingImpl = checkExisting ?? instance._checkExistingImpl
      .._isLoggedInWhenReadyImpl =
          isLoggedInWhenReady ?? instance._isLoggedInWhenReadyImpl;
  }

  static const String _prefsKey = 'playlist_track_add_pending_queue_v1';
  static const Duration retryInterval = Duration(minutes: 2);
  static const int maxTimedRetries = 3;

  final Map<String, Timer> _timers = <String, Timer>{};
  final Set<String> _inFlight = <String>{};

  /// 串行化持久化队列的读改写，避免多任务同时完成互相覆盖。
  Future<void> _queueChain = Future<void>.value();

  Future<Map<String, dynamic>?> Function(String listid, String data)
      _addTracksImpl = (listid, data) =>
          KugouApiClient().addPlaylistTracks(listid, data);

  /// 返回 true=已在歌单，false=不在，null=查询失败（不阻断重试）。
  Future<bool?> Function(String gid, String songHash) _checkExistingImpl =
      (gid, songHash) async {
    if (songHash.isEmpty) return null;
    final existing = await KugouApiClient().getPlaylistTrackAll(
      id: gid,
      page: 1,
      pagesize: 100,
    );
    if (existing == null) return null;
    final target = songHash.toLowerCase();
    return existing.any((s) => s.hash.toLowerCase() == target);
  };

  Future<bool> Function() _isLoggedInWhenReadyImpl =
      () => KugouApiClient().isLoggedInWhenReady();

  /// 新一次手动添加的即时同步（含首次失败后的 2/4/6min 三轮重试排期）。
  Future<bool> syncNewAdd({
    required String listid,
    required String globalCollectionId,
    required String listName,
    required String songData,
    required String songHash,
    FutureOr<void> Function()? onSyncFailed,
  }) async {
    final task = PendingPlaylistTrackAdd(
      listid: listid,
      globalCollectionId: globalCollectionId,
      listName: listName,
      songData: songData,
      songHash: songHash,
    );
    // 用户手动重加同一首歌到同一歌单：取消旧重试节奏，以本次结果为准。
    _cancelTimer(task.key);
    await _removeFromQueue(task.key);

    final ok = await _callAdd(task.listid, task.songData);
    if (ok) {
      await _removeFromQueue(task.key);
      return true;
    }

    await _upsertQueue(task);
    if (onSyncFailed != null) await onSyncFailed();
    _scheduleRound(task.key, 1);
    return false;
  }

  /// 启动恢复：等登录态就绪后，对上次未同步成功的任务各重试一次。
  Future<void> restoreOnStartup() async {
    final initial = await _readQueue();
    if (initial.isEmpty) return;
    bool loggedIn;
    try {
      loggedIn = await _isLoggedInWhenReadyImpl();
    } catch (_) {
      return;
    }
    if (!loggedIn) return;

    for (final snapshot in initial) {
      PendingPlaylistTrackAdd? current;
      for (final t in await _readQueue()) {
        if (t.key == snapshot.key) {
          current = t;
          break;
        }
      }
      if (current == null) continue;
      await _attemptRetry(current, round: null);
    }
  }

  void dispose() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _inFlight.clear();
  }

  void _scheduleRound(String key, int round) {
    _cancelTimer(key);
    _timers[key] = Timer(retryInterval, () {
      _timers.remove(key);
      unawaited(_runTimedRound(key, round));
    });
  }

  void _cancelTimer(String key) {
    _timers.remove(key)?.cancel();
  }

  Future<void> _runTimedRound(String key, int round) async {
    final matches = (await _readQueue()).where((t) => t.key == key).toList();
    if (matches.isEmpty) return; // 已成功出队或被用户再次添加处理
    await _attemptRetry(matches.first, round: round);
  }

  Future<void> _attemptRetry(
    PendingPlaylistTrackAdd task, {
    required int? round,
  }) async {
    final key = task.key;
    if (_inFlight.contains(key)) {
      if (round != null && round < maxTimedRetries) {
        _scheduleRound(key, round + 1);
      }
      return;
    }
    _inFlight.add(key);
    try {
      // 先查重：上次写入可能其实已成功（响应丢失），已存在则直接视为成功出队。
      bool? already;
      try {
        final gid = task.globalCollectionId.isNotEmpty
            ? task.globalCollectionId
            : task.listid;
        already = await _checkExistingImpl(gid, task.songHash);
      } catch (_) {
        already = null;
      }
      if (already == true) {
        _cancelTimer(key);
        await _removeFromQueue(key);
        debugPrint('[AddPlaylistRetry] 歌曲已在歌单「${task.listName}」中，任务出队');
        return;
      }

      final ok = await _callAdd(task.listid, task.songData);
      if (ok) {
        _cancelTimer(key);
        await _removeFromQueue(key);
        debugPrint('[AddPlaylistRetry] 重试成功，已从待同步队列移除');
        return;
      }

      // 仍失败：本次定时重试若未满 3 轮则继续 2 分钟后下一轮；启动重试不挂定时器。
      if (round != null && round < maxTimedRetries) {
        _scheduleRound(key, round + 1);
      }
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<bool> _callAdd(String listid, String data) async {
    try {
      final result = await _addTracksImpl(listid, data);
      return result != null;
    } catch (e) {
      debugPrint('[AddPlaylistRetry] addPlaylistTracks 异常: $e');
      return false;
    }
  }

  Future<List<PendingPlaylistTrackAdd>> _readQueue() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return <PendingPlaylistTrackAdd>[];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <PendingPlaylistTrackAdd>[];
      return decoded
          .whereType<Map>()
          .map((e) => PendingPlaylistTrackAdd.fromJson(
              Map<String, dynamic>.from(e)))
          .where((t) => t.listid.isNotEmpty)
          .toList();
    } catch (_) {
      return <PendingPlaylistTrackAdd>[];
    }
  }

  Future<void> _writeQueue(List<PendingPlaylistTrackAdd> tasks) async {
    final prefs = await SharedPreferences.getInstance();
    if (tasks.isEmpty) {
      await prefs.remove(_prefsKey);
    } else {
      await prefs.setString(
        _prefsKey,
        jsonEncode(tasks.map((t) => t.toJson()).toList()),
      );
    }
  }

  Future<void> _mutateQueue(
    List<PendingPlaylistTrackAdd> Function(List<PendingPlaylistTrackAdd>)
        mutate,
  ) async {
    final completer = Completer<void>();
    final previous = _queueChain;
    _queueChain = completer.future;
    await previous;
    try {
      final current = await _readQueue();
      await _writeQueue(mutate(current));
    } catch (e) {
      debugPrint('[AddPlaylistRetry] 队列持久化失败: $e');
    } finally {
      completer.complete();
    }
  }

  Future<void> _upsertQueue(PendingPlaylistTrackAdd task) {
    return _mutateQueue((list) {
      final next = list.where((t) => t.key != task.key).toList()..add(task);
      return next;
    });
  }

  Future<void> _removeFromQueue(String key) {
    return _mutateQueue((list) => list.where((t) => t.key != key).toList());
  }
}
