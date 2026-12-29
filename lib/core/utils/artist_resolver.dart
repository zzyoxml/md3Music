import '../../data/models/song.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';

/// 解析成功后的歌手身份：真实 id + 菜单上展示的名字。
class ResolvedArtist {
  final String id;
  final String name;

  const ResolvedArtist({required this.id, required this.name});
}

/// 歌手名比较口径：去首尾空白、折叠连续空白、忽略大小写。
String normalizeArtistName(String name) =>
    name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

String? _findCreditId(List<SongArtistCredit> credits, String name) {
  final want = normalizeArtistName(name);
  if (want.isEmpty) return null;
  for (final credit in credits) {
    if (credit.id.isNotEmpty && normalizeArtistName(credit.name) == want) {
      return credit.id;
    }
  }
  return null;
}

/// 从艺人搜索候选里挑出**唯一同名**候选；没有同名或同名多于一个都返回 null。
///
/// 酷狗 `/search/artist` 是模糊排序而不是精确匹配：实测 `Chevy` 的候选首位是
/// `chevy rockets`，同名 `chevy` 有多个，且真正的歌手（`authors` 里 id 12849880）
/// 根本不在搜索结果里。所以搜索只能当最后兜底，且绝不盲取第一位。
KugouArtistBrief? pickUniqueExactArtistCandidate(
  List<KugouArtistBrief> candidates,
  String targetName,
) {
  final want = normalizeArtistName(targetName);
  if (want.isEmpty) return null;
  final seenIds = <String>{};
  final exact = <KugouArtistBrief>[];
  for (final c in candidates) {
    if (c.id.isEmpty || normalizeArtistName(c.name) != want) continue;
    if (seenIds.add(c.id)) exact.add(c);
  }
  return exact.length == 1 ? exact.first : null;
}

/// 解析多歌手菜单里某个歌手名对应的真实歌手 id。
///
/// 顺序（前两步是确定性 id，第三步才碰搜索）：
/// 1. 歌曲自带署名 [Song.artistCredits]（搜索/专辑/歌单/歌手页接口的
///    `Singers`/`singerinfo`/`authors`）；
/// 2. 署名缺失（旧缓存、本地匹配、刷歌推荐补全漏拷等）→ 按 `albumAudioId`
///    拉 `/krm/audio` 的 `authors.base`（权威 id 列表）；
/// 3. 仍找不到 → `/search/artist`，只接受**唯一同名**候选。
///
/// 解析失败返回 null，由调用方提示「未找到歌手」——不再跳到同名的错误歌手。
Future<ResolvedArtist?> resolveArtistForSong(
  Song song,
  String artistName, {
  KugouApiClient? apiClient,
}) async {
  final direct = _findCreditId(song.artistCredits, artistName);
  if (direct != null) return ResolvedArtist(id: direct, name: artistName);

  final api = apiClient ?? KugouApiClient();

  final albumAudioId = song.albumAudioId;
  if (albumAudioId != null && albumAudioId.isNotEmpty) {
    final credits = await api.getKrmAudioAuthorCredits(albumAudioId);
    final fromKrm = _findCreditId(credits, artistName);
    if (fromKrm != null) return ResolvedArtist(id: fromKrm, name: artistName);
  }

  final candidates =
      await api.searchArtists(artistName, pagesize: 20) ??
      const <KugouArtistBrief>[];
  final exact = pickUniqueExactArtistCandidate(candidates, artistName);
  if (exact == null || exact.id.isEmpty) return null;
  return ResolvedArtist(
    id: exact.id,
    name: exact.name.isNotEmpty ? exact.name : artistName,
  );
}