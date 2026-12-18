import 'dart:convert';

/// 一个酷狗歌词候选（`/search/lyric` 响应 `candidates` / `info` 里的一项）。
///
/// 与 [KugouLyric]（正文）不同，本类只承载「选择哪一版」所需的元信息：
/// 身份（id + accesskey）、推荐分、时长、来源、格式能力。
///
/// 上游字段名在不同入口存在多种写法（`contenttype` / `content_type`、
/// `product_from` / `productFrom`、时长秒或毫秒），[fromJson] 统一归一；
/// 单条坏数据跳过而不是让整表失败（歌词候选是可选增强，不该阻塞取词）。
class LyricCandidate {
  /// 歌词库 id（同一版本的稳定标识）。
  final String id;

  /// 下载凭据。上游每次搜索可能变化，因此**只用于下载与缓存键**，
  /// 跨会话比对版本时只能用 [id]。
  final String? accesskey;

  final String? downloadId;

  /// 1 = 逐字（KRC）；0/其它 = 行级。
  final int? krctype;

  /// 2 = 无法滚动（纯文本歌词）。
  final int? contenttype;

  /// 内容格式标记（上游原值，仅作展示/排查）。
  final int? contentFormat;

  /// 推荐分 0~100（上游 score 原值，UI 按 /20 折成 0~5 星）。
  final int score;

  /// 歌词版本对应时长（毫秒，已从秒归一）。
  final int durationMs;

  /// 来源标记，如 `官方推荐歌词` / `ugc`。
  final String? productFrom;

  final String? song;
  final String? singer;
  final String? language;
  final String? nickname;

  /// 时间轴微调量（上游原值，暂不消费，保留以便对齐官方行为）。
  final int? adjust;

  const LyricCandidate({
    required this.id,
    this.accesskey,
    this.downloadId,
    this.krctype,
    this.contenttype,
    this.contentFormat,
    this.score = 0,
    this.durationMs = 0,
    this.productFrom,
    this.song,
    this.singer,
    this.language,
    this.nickname,
    this.adjust,
  });

  /// 缓存/选择表主键。accesskey 可能在两次搜索间变化，故同 id 不同 key
  /// 视为「同一版本的两种凭据」，比对版本时必须退回 [id]。
  String get key => '$id:${accesskey ?? ''}';

  /// 能否直接下载正文：缺 id 或 accesskey 的候选不可用。
  bool get isUsable => id.isNotEmpty && (accesskey ?? '').isNotEmpty;

  /// 逐字歌词。
  bool get isWordByWord => krctype == 1;

  /// 可滚动（带时间轴）；`contenttype == 2` 是纯文本歌词。
  bool get isScrollable => contenttype != 2;

  /// 是否官方推荐版本。
  bool get isOfficial => productFrom == '官方推荐歌词';

  /// 来源展示名：官方推荐 / 用户上传 / 上游原值 / 未知来源。
  String get sourceLabel {
    if (isOfficial) return '官方推荐';
    if (productFrom == 'ugc') return '用户上传';
    final raw = productFrom?.trim() ?? '';
    return raw.isEmpty ? '未知来源' : raw;
  }

  factory LyricCandidate.fromJson(Map<String, dynamic> json) {
    return LyricCandidate(
      id: _str(json['id']),
      accesskey: _strOrNull(json['accesskey'] ?? json['access_key']),
      downloadId: _strOrNull(json['download_id'] ?? json['downloadId']),
      krctype: _intOrNull(json['krctype'] ?? json['krc_type']),
      contenttype: _intOrNull(json['contenttype'] ?? json['content_type']),
      contentFormat: _intOrNull(
        json['content_format'] ?? json['contentFormat'] ?? json['format'],
      ),
      score: _intOrNull(json['score']) ?? 0,
      durationMs: _normalizeDurationMs(json['duration'] ?? json['timeLength']),
      productFrom: _strOrNull(
        json['product_from'] ?? json['productFrom'] ?? json['source'],
      ),
      song: _strOrNull(json['song'] ?? json['songname'] ?? json['song_name']),
      singer: _strOrNull(json['singer'] ?? json['singername']),
      language: _strOrNull(json['language']),
      nickname: _strOrNull(json['nickname'] ?? json['uploader']),
      adjust: _intOrNull(json['adjust']),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'accesskey': accesskey,
    'download_id': downloadId,
    'krctype': krctype,
    'contenttype': contenttype,
    'content_format': contentFormat,
    'score': score,
    'duration': durationMs,
    'product_from': productFrom,
    'song': song,
    'singer': singer,
    'language': language,
    'nickname': nickname,
    'adjust': adjust,
  };

  /// 解析 `/search/lyric` 响应的候选数组。
  ///
  /// 兼容三种外层：`{candidates: [...]}`、`{info: [...]}`、`{data: {…}}`；
  /// `candidates` 为空时退回 `info`（关键词搜索偶尔只填 info）。
  /// 解析失败返回空列表——调用方按「无候选」处理，不视为数据损坏。
  static List<LyricCandidate> listFromSearchPayload(Object? payload) {
    final root = _asMap(payload);
    if (root == null) return const [];
    final data = _asMap(root['data']);
    final container = data ?? root;
    // candidates 优先；为空时退回 info（关键词搜索偶尔只填 info）。
    var raw = _asList(container['candidates']);
    if (raw == null || raw.isEmpty) {
      final info = _asList(container['info']);
      if (info != null && info.isNotEmpty) raw = info;
    }
    if (raw == null) return const [];

    final result = <LyricCandidate>[];
    for (final item in raw) {
      final map = _asMap(item);
      if (map == null) continue;
      final candidate = LyricCandidate.fromJson(map);
      if (candidate.id.isEmpty) continue;
      result.add(candidate);
    }
    return result;
  }

  @override
  bool operator ==(Object other) =>
      other is LyricCandidate &&
      other.id == id &&
      other.accesskey == accesskey &&
      other.score == score &&
      other.durationMs == durationMs &&
      other.productFrom == productFrom &&
      other.krctype == krctype &&
      other.contenttype == contenttype &&
      other.contentFormat == contentFormat &&
      other.song == song &&
      other.singer == singer &&
      other.language == language &&
      other.nickname == nickname &&
      other.adjust == adjust &&
      other.downloadId == downloadId;

  @override
  int get hashCode => Object.hash(
    id,
    accesskey,
    score,
    durationMs,
    productFrom,
    krctype,
    contenttype,
    song,
    singer,
  );

  @override
  String toString() =>
      'LyricCandidate($id, score=$score, dur=${durationMs}ms, '
      'from=$productFrom, krctype=$krctype, contenttype=$contenttype)';

  static Map<String, dynamic>? _asMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    if (value is String && value.isNotEmpty) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {
        // 非 JSON 字符串按无效处理
      }
    }
    return null;
  }

  static List<dynamic>? _asList(Object? value) {
    if (value is List) return value;
    if (value is String && value.isNotEmpty) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is List) return decoded;
      } catch (_) {
        // 非 JSON 字符串按无效处理
      }
    }
    return null;
  }

  static String _str(Object? value) => value?.toString().trim() ?? '';

  static String? _strOrNull(Object? value) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  static int? _intOrNull(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.round();
    final text = value.toString().trim();
    if (text.isEmpty) return null;
    return int.tryParse(text) ?? double.tryParse(text)?.round();
  }

  /// 时长归一：上游既有毫秒（245000）也有秒（245）两种口径。
  ///
  /// 以 2000 为界——真实歌曲不会短于 2 秒，而毫秒值不会小于 2000，
  /// 因此小于阈值的一律按秒处理。
  static int _normalizeDurationMs(Object? value) {
    final raw = _intOrNull(value) ?? 0;
    if (raw <= 0) return 0;
    return raw < 2000 ? raw * 1000 : raw;
  }
}