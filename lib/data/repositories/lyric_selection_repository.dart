import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/kugou_api/lyric_candidate.dart';

/// 单曲「手动选择的歌词版本」持久化仓库。
///
/// 与 [SongMatchRepository] 同构：单例 + 内存缓存 + 防抖落盘，同步 [get] 前
/// 需先 `ensureLoaded()`。键是 [LyricIdentity.key]（有 hash 用 hash，本地歌曲
/// 用 `local_<路径>`），值是被选中的候选元信息。
///
/// **只存选择，不存歌词正文**：正文体积大且会随上游更新，存下来只会让用户
/// 看到过期歌词；这也是 EchoMusic 的同一约定。
class LyricSelectionRepository {
  static final LyricSelectionRepository _instance =
      LyricSelectionRepository._();
  factory LyricSelectionRepository() => _instance;
  LyricSelectionRepository._();

  static const String _storageKey = 'lyric_manual_selection_map';

  /// 落盘防抖：选择操作不直接打磁盘，攒 5 秒合并写一次。
  static const Duration _flushDelay = Duration(seconds: 5);

  Map<String, LyricCandidate>? _cache;
  Timer? _flushTimer;

  /// 仅测试用：清空内存缓存与防抖计时器，避免单例状态跨用例串味。
  @visibleForTesting
  static void debugResetForTest() {
    final self = _instance;
    self._flushTimer?.cancel();
    self._flushTimer = null;
    self._cache = null;
  }

  Future<Map<String, LyricCandidate>> _load(SharedPreferences prefs) async {
    final cached = _cache;
    if (cached != null) return cached;
    final raw = prefs.getString(_storageKey);
    final map = <String, LyricCandidate>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            if (value is! Map) return;
            final candidate = LyricCandidate.fromJson(
              Map<String, dynamic>.from(value),
            );
            // 脏数据（缺 id/accesskey）直接丢弃：留着也只会在取词时失败。
            if (!candidate.isUsable) return;
            map[key.toString()] = candidate;
          });
        }
      } catch (_) {
        // 脏数据按空表处理，等待下次写入覆盖
      }
    }
    _cache = map;
    return map;
  }

  /// 确保内存缓存已就绪。读取入口（[get]）前必须先 await 本方法。
///
/// 已加载时直接返回：取词主链路每首歌都会探一次手动选择，不该反复读磁盘。
Future<void> ensureLoaded() async {
    if (_cache != null) return;
    final prefs = await SharedPreferences.getInstance();
    await _load(prefs);
  }

  /// 同步查询（需先 [ensureLoaded]；未加载时返回 null 而非抛错）。
  LyricCandidate? get(String identity) => _cache?[identity.trim()];

  /// 是否已为这首歌手动指定版本（同步；需先 [ensureLoaded]）。
  bool has(String identity) => get(identity) != null;

  /// 全量视图（只读副本）。
  Future<Map<String, LyricCandidate>> getAll() async {
    final prefs = await SharedPreferences.getInstance();
    final map = await _load(prefs);
    return Map.unmodifiable(map);
  }

  /// 记忆一首歌的手动选择。
  Future<void> put(String identity, LyricCandidate candidate) async {
    final key = identity.trim();
    if (key.isEmpty || !candidate.isUsable) return;
    final prefs = await SharedPreferences.getInstance();
    final map = await _load(prefs);
    map[key] = candidate;
    _scheduleFlush();
  }

  /// 清除一首歌的手动选择（恢复智能推荐）。
  Future<void> remove(String identity) async {
    final key = identity.trim();
    final prefs = await SharedPreferences.getInstance();
    final map = await _load(prefs);
    if (map.remove(key) == null) return;
    _scheduleFlush();
  }

  /// 清空全部手动选择（设置页/测试用）。
  Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    _cache = {};
    _flushTimer?.cancel();
    _flushTimer = null;
    await prefs.remove(_storageKey);
  }

  void _scheduleFlush() {
    _flushTimer?.cancel();
    _flushTimer = Timer(_flushDelay, flush);
  }

  /// 立即落盘（防抖到期 / 测试断言前调用）。
  Future<void> flush() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    final cache = _cache;
    if (cache == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      jsonEncode(cache.map((k, v) => MapEntry(k, v.toJson()))),
    );
  }
}