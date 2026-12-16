import 'package:flutter/foundation.dart';

import '../../data/models/song.dart';

/// 歌曲分享链接协议（仿 EchoMusic 的 /share 设计，见其 `src/shared/share.ts`）。
///
/// 项目没有可托管的 Web 落地页，因此不生成 http 短链，只生成自定义 scheme 深链：
///
/// ```
/// md3music://song/<32 位酷狗 hash>?albumId=…&albumAudioId=…&title=…&artist=…
/// ```
///
/// - 只信任 hash（固定 32 位十六进制，与酷狗 hash 一致）；歌名/歌手/专辑号只
///   用于确认弹窗展示与补全查询参数，接收端拿到 hash 后仍会重新向接口拉详情；
/// - 链接里的其余字段可为空，解析端按「有就带、没有就忽略」处理，兼容未来加字段。
const String kSongShareScheme = 'md3music';
const String kSongShareHost = 'song';

/// 解析出来的歌曲分享目标。
@immutable
class SongShareTarget {
  const SongShareTarget({
    required this.hash,
    this.albumId,
    this.albumAudioId,
    this.title = '',
    this.artist = '',
  });

  /// 酷狗 hash（32 位小写十六进制）。
  final String hash;

  /// 专辑 id / 专辑音频 id：仅作为参考参数保留（真实播放仍按 hash 重新查询）。
  final String? albumId;
  final String? albumAudioId;

  /// 分享者看到的歌名/歌手；为空时展示回退为「未知歌曲」。
  final String title;
  final String artist;

  String get displayTitle => title.trim().isEmpty ? '未知歌曲' : title.trim();

  @override
  bool operator ==(Object other) =>
      other is SongShareTarget &&
      other.hash == hash &&
      other.albumId == albumId &&
      other.albumAudioId == albumAudioId &&
      other.title == title &&
      other.artist == artist;

  @override
  int get hashCode => Object.hash(hash, albumId, albumAudioId, title, artist);

  @override
  String toString() =>
      'SongShareTarget(hash=$hash, title=$title, artist=$artist)';
}

final RegExp _hashPattern = RegExp(r'^[a-fA-F0-9]{32}$');

/// 字符串是否是合法的酷狗歌曲 hash（32 位十六进制）。
bool isSongShareHash(String? value) =>
    value != null && _hashPattern.hasMatch(value.trim());

String? _clean(String? value) {
  final trimmed = value?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

/// 由 [Song] 生成分享目标；没有合法 hash（本地曲目 / 占位 id）时返回 null。
SongShareTarget? songShareTargetFromSong(Song song) {
  final hash = song.id.trim();
  if (!isSongShareHash(hash)) return null;
  return SongShareTarget(
    hash: hash.toLowerCase(),
    albumId: _clean(song.albumId),
    albumAudioId: _clean(song.albumAudioId),
    title: song.displayName.trim(),
    artist: isUnknownArtist(song.artist) ? '' : song.artist.trim(),
  );
}

/// 生成歌曲分享深链（`md3music://song/<hash>?…`）。
///
/// hash 非法时抛 [ArgumentError]：宁可早失败，也不生成一条点开必然无效的链接。
String buildSongShareUri(SongShareTarget target) {
  final hash = target.hash.trim().toLowerCase();
  if (!isSongShareHash(hash)) {
    throw ArgumentError.value(target.hash, 'target.hash', '不是 32 位酷狗 hash');
  }
  final query = <String, String>{
    if (_clean(target.albumId) != null) 'albumId': _clean(target.albumId)!,
    if (_clean(target.albumAudioId) != null)
      'albumAudioId': _clean(target.albumAudioId)!,
    if (_clean(target.title) != null) 'title': _clean(target.title)!,
    if (_clean(target.artist) != null) 'artist': _clean(target.artist)!,
  };
  return Uri(
    scheme: kSongShareScheme,
    host: kSongShareHost,
    path: '/$hash',
    queryParameters: query.isEmpty ? null : query,
  ).toString();
}

/// 生成系统分享面板的正文（文案 + 深链）。
///
/// 与 EchoMusic 的 `{sharer} 给你分享了歌曲「{title}」，快去看看吧` 同一句式；
/// 链接单独占一行，接收方整段粘贴时解析端也能从文案里把链接抠出来。
String buildSongShareText(SongShareTarget target, {String sharer = 'MD3Music'}) {
  final name = sharer.trim().isEmpty ? 'MD3Music' : sharer.trim();
  final title = _clean(target.title);
  final headline = title == null
      ? '$name 给你分享了歌曲，快去看看吧'
      : '$name 给你分享了歌曲「$title」，快去看看吧';
  return '$headline\n${buildSongShareUri(target)}';
}

/// 在任意文本里定位 md3music 歌曲分享链接（文案、聊天记录、剪贴板）。
///
/// hash 后要求「不是十六进制字符」的边界，避免 33 位以上 id 被截成 32 位误收；
/// 可选的 `/…` 段与 `?query` 一并吃进来，交给 [parseSongShareLink] 校验结构
/// （多路径段要拒绝，不能只取前缀把非法链接当合法）。
final RegExp _shareLinkPattern = RegExp(
  r'''md3music://song/[a-fA-F0-9]{32}(?![a-fA-F0-9])(?:/[^\s<>"'`]*)?(?:\?[^\s<>"'`]+)?''',
  caseSensitive: false,
);

/// 链接末尾常被聊天文本带上的标点。
final RegExp _trailingPunctuation = RegExp(r'''[)\]}>"'`，。！？；;]+$''');

/// 从任意文本中解析歌曲分享链接；没有或结构非法返回 null。
///
/// 先用固定前缀 + 32 位 hash 定位链接再做 [Uri] 校验，避免把「普通含 md3music
/// 字样的文本」误判成分享；query 按需读取，未知字段忽略。
SongShareTarget? parseSongShareLink(String text) {
  if (text.trim().isEmpty) return null;
  final match = _shareLinkPattern.firstMatch(text);
  if (match == null) return null;
  final raw = match.group(0)!.replaceAll(_trailingPunctuation, '');
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  if (uri.scheme.toLowerCase() != kSongShareScheme) return null;
  if (uri.host.toLowerCase() != kSongShareHost) return null;
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.length != 1) return null;
  final hash = segments.first.trim().toLowerCase();
  if (!isSongShareHash(hash)) return null;
  final query = uri.queryParameters;
  return SongShareTarget(
    hash: hash,
    albumId: _clean(query['albumId']),
    albumAudioId: _clean(query['albumAudioId']),
    title: _clean(query['title']) ?? '',
    artist: _clean(query['artist']) ?? '',
  );
}
