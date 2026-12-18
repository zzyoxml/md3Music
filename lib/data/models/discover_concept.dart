// 概念版发现页两个可选区块的展示模型：
//
// - ConceptNewsongBatch：`/newsong/recommend` 一批概念新歌速递（批次流，靠
//   `session`/`since_id` 续拉，没有页码）；
// - DiscoverCard：`/discovery/card/recommend` 返回的一张推荐卡片。
//   首版只承载歌曲类卡片（单曲类模块 + AI 免费听），频道/长音频/实验室/曲风盲盒
//   在 `feedFromResponses` 阶段直接过滤。
//
// 协议契约见 `docs/skills/kugou-api-compat/references/newsong-api.md`
// 与 `discovery-card-api.md`。
import '../../services/kugou_api/kugou_models.dart';

/// 概念新歌速递单批结果。
class ConceptNewsongBatch {
  const ConceptNewsongBatch({
    required this.songs,
    this.session,
    this.errcode = 0,
  });

  final List<KugouSongDetail> songs;

  /// 下一批锚点：`data.session`（纯数字时间戳）；续拉时既可作 `session` 回传，
  /// 也可作 `since_id`。
  final String? session;

  final int errcode;

  factory ConceptNewsongBatch.fromJson(Map<String, dynamic> json) {
    final data = json['data'];
    List<KugouSongDetail> songs = const [];
    String? session;
    if (data is Map) {
      final info = data['info'];
      if (info is List) {
        songs = [
          for (final entry in info)
            if (entry is Map)
              KugouSongDetail.fromJson(Map<String, dynamic>.from(entry)),
        ];
      }
      session = data['session']?.toString();
    }
    final errcode = (json['errcode'] ?? json['error_code'] ?? 0) as int? ?? 0;
    return ConceptNewsongBatch(songs: songs, session: session, errcode: errcode);
  }
}

/// 一张概念发现卡片（歌曲类）。
class DiscoverCard {
  const DiscoverCard({
    required this.cardId,
    required this.title,
    required this.songs,
  });

  final int cardId;
  final String title;
  final List<KugouSongDetail> songs;

  /// 首版可渲染的歌曲类 module（上游 `CARD_MODULES` 子集）。
  static const Set<String> _songModules = {
    'y_song_module_1',
    'y_song_module_4',
    'y_song_module_5',
    'y_song_module_6',
    'y_song_module_7',
    'y_song_module_14',
    'y_song_module_32',
    'y_hot',
    'y_tag',
    'y_aisong',
  };

  static const Map<String, int> _moduleCardIds = {
    'y_song_module_1': 3001,
    'y_song_module_4': 3004,
    'y_song_module_5': 3005,
    'y_song_module_6': 3006,
    'y_song_module_7': 3007,
    'y_song_module_14': 3014,
    'y_song_module_32': 3032,
    'y_hot': 3101,
    'y_tag': 3102,
    'y_aisong': 3107,
  };

  /// 从 `/discovery/card/recommend?parse=1` 的 `data.responses[]` 构造卡片流。
  ///
  /// 非歌曲类模块（`y_style/y_channel/y_longaudio/y_lab`）跳过；
  /// 单张卡片解析异常只丢该卡，不影响整块。
  static List<DiscoverCard> feedFromResponses(List<dynamic> responses) {
    final out = <DiscoverCard>[];
    for (final entry in responses) {
      if (entry is! Map) continue;
      final module = entry['module']?.toString() ?? '';
      if (!_songModules.contains(module)) continue;
      try {
        final card = DiscoverCard.fromResponse(Map<String, dynamic>.from(entry));
        if (card.songs.isNotEmpty) out.add(card);
      } catch (_) {
        // 单卡容错：结构漂移时不要让整批卡片跟着失败。
      }
    }
    return out;
  }

  factory DiscoverCard.fromResponse(Map<String, dynamic> response) {
    final module = response['module']?.toString() ?? '';
    // parse=1 后 body 已是对象；防御性兼容上游个别子响应仍回字符串。
    final dynamic body = response['body'];
    final bodyMap = body is Map ? Map<String, dynamic>.from(body) : <String, dynamic>{};
    final data = bodyMap['data'];
    final info = data is Map ? data['card_info'] : null;

    var title = '';
    var cardId = 0;
    if (info is Map) {
      title = info['card_title']?.toString() ?? '';
      cardId = int.tryParse(info['card_id']?.toString() ?? '') ?? 0;
    }
    if (cardId == 0) cardId = _moduleCardIds[module] ?? 0;

    List<KugouSongDetail> songs = const [];
    if (data is Map) {
      final list = data['song_list'] ?? data['list'];
      if (list is List) {
        songs = [
          for (final entry in list)
            if (entry is Map)
              KugouSongDetail.fromJson(Map<String, dynamic>.from(entry)),
        ];
      }
    }
    return DiscoverCard(
      cardId: cardId,
      title: title.isEmpty ? module : title,
      songs: songs,
    );
  }
}
