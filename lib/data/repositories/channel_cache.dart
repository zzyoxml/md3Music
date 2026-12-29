import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../services/kugou_api/kugou_models.dart';

/// 频道详情一次成功拉取的原始接口响应快照。
///
/// 保留原始 JSON 而不是解析后的模型，复用页面既有的防御式解析，
/// 避免为缓存维护第二套字段映射。
class ChannelDetailSnapshot {
  final Map<String, dynamic>? detail;
  final Map<String, dynamic>? amway;
  final Map<String, dynamic>? song;
  final Map<String, dynamic>? similar;

  const ChannelDetailSnapshot({
    this.detail,
    this.amway,
    this.song,
    this.similar,
  });

  bool get isEmpty =>
      detail == null && amway == null && song == null && similar == null;
}

/// 频道页本地缓存。
///
/// 目的与收藏页的本地缓存一致：打开频道页/频道详情时先用上次成功
/// 拉取的结果立即渲染，再在后台刷新网络数据，避免长时间空白/转圈。
/// 存储全部走 SharedPreferences 字符串值（JSON 编码），键名带 `_v1` 后缀。
class ChannelCache {
  static const String _kSubscribedV1 = 'channel_subscribed_v1';
  static const String _kRecommendedV1 = 'channel_recommended_v1';
  static const String _kDetailV1 = 'channel_detail_v1';

  /// 详情快照条目上限，避免缓存无限增长撑大 SharedPreferences。
  static const int _maxDetailEntries = 30;

  // ==================== 订阅 / 推荐频道列表 ====================

  static Future<List<KugouYouthChannel>> readSubscribed() =>
      _readList(_kSubscribedV1);

  static Future<void> saveSubscribed(List<KugouYouthChannel> items) =>
      _writeList(_kSubscribedV1, items);

  static Future<List<KugouYouthChannel>> readRecommended() =>
      _readList(_kRecommendedV1);

  static Future<void> saveRecommended(List<KugouYouthChannel> items) =>
      _writeList(_kRecommendedV1, items);

  // ==================== 频道详情 ====================

  static Future<ChannelDetailSnapshot?> readDetail(String channelId) async {
    try {
      final map = await _readStringMap(_kDetailV1);
      final raw = map[channelId];
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      Map<String, dynamic>? pick(String key) {
        final v = decoded[key];
        return v is Map ? Map<String, dynamic>.from(v) : null;
      }

      final snapshot = ChannelDetailSnapshot(
        detail: pick('detail'),
        amway: pick('amway'),
        song: pick('song'),
        similar: pick('similar'),
      );
      return snapshot.isEmpty ? null : snapshot;
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveDetail(
    String channelId,
    ChannelDetailSnapshot snapshot,
  ) async {
    if (snapshot.isEmpty) return;
    try {
      final map = await _readStringMap(_kDetailV1);
      // 重新插入到末尾，保证 map.keys 顺序即最近写入顺序。
      map.remove(channelId);
      map[channelId] = jsonEncode({
        'detail': snapshot.detail,
        'amway': snapshot.amway,
        'song': snapshot.song,
        'similar': snapshot.similar,
      });
      while (map.length > _maxDetailEntries) {
        map.remove(map.keys.first);
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kDetailV1, jsonEncode(map));
    } catch (_) {
      // 写入失败忽略
    }
  }

  // ==================== 内部辅助 ====================

  static Future<List<KugouYouthChannel>> _readList(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      final out = <KugouYouthChannel>[];
      final seen = <String>{};
      for (final e in decoded) {
        if (e is! Map) continue;
        try {
          final c = KugouYouthChannel.fromJson(Map<String, dynamic>.from(e));
          if (c.id.isNotEmpty && seen.add(c.id)) out.add(c);
        } catch (_) {
          // 单条异常跳过
        }
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  static Future<void> _writeList(
    String key,
    List<KugouYouthChannel> items,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        key,
        jsonEncode(items.map(_channelToJson).toList()),
      );
    } catch (_) {
      // 写入失败忽略
    }
  }

  static Map<String, dynamic> _channelToJson(KugouYouthChannel c) => {
    'global_collection_id': c.id,
    'name': c.name,
    'channel_avatar': c.coverUrl,
    'intro': c.desc,
  };

  static Future<Map<String, String>> _readStringMap(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
    } catch (_) {
      return {};
    }
  }
}
