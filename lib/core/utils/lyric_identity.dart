import '../../data/models/song.dart';
import '../../data/repositories/song_match_repository.dart';

/// 一首歌在歌词系统里的身份。
///
/// 歌词取词有 5 个消费点（MD3 播放页 / AM 播放页 / 桌面歌词 / 车机歌词条 /
/// Lyricon 推送），它们过去各自拼一份「hash + 本地标识 + 检索词」。手动选择
/// 歌词版本必须以**同一份身份**为键，否则会出现「选了不生效」——故收敛到这里。
///
/// 口径与 `KugouProvider.getLyricResult` 内部的 `trackKey` 逐字一致：
/// 有 hash 用小写 hash，没有 hash 用 `local_<本地路径或检索词>`。
class LyricIdentity {
  /// 手动选择表主键，同时是歌词缓存的请求身份。
  final String key;

  /// 传给歌词接口的 hash；空串表示没有官方 hash（本地歌曲未匹配）。
  final String hash;

  /// 本地歌曲的文件路径（接口在无 hash 时用它区分同名歌曲）。
  final String? localIdentity;

  /// 关键词检索词：「歌名 艺术家」；歌手未知时只取歌名。
  final String searchName;

  /// 参与匹配的时长（毫秒），0 表示未知。
  final int durationMs;

  /// 参与匹配的专辑音频 id（酷狗 mixsongid 口径）。
  final String? albumAudioId;

  const LyricIdentity({
    required this.key,
    required this.hash,
    required this.searchName,
    this.localIdentity,
    this.durationMs = 0,
    this.albumAudioId,
  });

  /// 无法定位时（title 也空）返回空身份。
  bool get isEmpty => key.isEmpty;

  /// 是否可用关键词检索（没有 hash 时的兜底路径）。
  bool get canSearchByKeywords => searchName.trim().isNotEmpty;
}

/// 解析一首歌的歌词身份。
///
/// [match] 为这首歌的「匹配在线歌曲」记忆（本地/云盘歌曲才有），命中时用其
/// 官方 hash 精确检索歌词，命中与否都保留该记忆里的时长与专辑 id。
LyricIdentity resolveLyricIdentity(Song song, {SongMatchInfo? match}) {
  final matchedHash = (match != null && match.isMatched) ? match.hash : null;
  final hash = (matchedHash ?? (song.isOnline ? song.id : '')).trim();
  final localIdentity = song.isOnline ? null : song.localPath;
  // 检索词用 displayName：本地文件名/上游 songname 可能带回 .mp3/.flac 等后缀，
  // 原样发给关键词搜索会拉低匹配率。
  final title = song.displayName;
  final searchName = !isUnknownArtist(song.artist)
      ? '$title ${song.artist}'.trim()
      : title.trim();
  // 身份键必须与取词侧 trackKey 同源：有 hash 用小写 hash，否则用本地标识。
  final key = hash.isNotEmpty
      ? hash.toLowerCase()
      : 'local_${localIdentity ?? searchName}';
  return LyricIdentity(
    key: key,
    hash: hash,
    localIdentity: localIdentity,
    searchName: searchName,
    durationMs: song.duration.inMilliseconds,
    albumAudioId: song.albumAudioId,
  );
}