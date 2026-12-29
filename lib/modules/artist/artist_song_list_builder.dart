import '../../data/models/song.dart';
import '../../services/kugou_api/kugou_models.dart';

/// 把歌手页接口返回的歌曲转成页面 [Song]，并修正多歌手合唱曲的归属：
/// 新版 `/artist/audios/new` 每首带 `authors`，当前页歌手确实在署名里时
/// 把 `artistId` 归给它（旧口径「沿用首位作者」在合唱曲里可能落到别的歌手
/// 身上，让多歌手菜单/歌手跳转指错人）；没有署名数据时保持原口径。
List<Song> buildArtistPageSongs(
  List<KugouSongDetail> fetched,
  String artistId,
) {
  return fetched.map((s) {
    final song = s.toSong();
    final creditedHere = artistId.isNotEmpty &&
        s.artistCredits.any((c) => c.id.isNotEmpty && c.id == artistId);
    return song.copyWith(
      artistId: creditedHere ? artistId : (song.artistId ?? artistId),
    );
  }).toList();
}

/// 歌手详情页列表的排序字段。
enum ArtistSongSortField {
  /// 接口返回顺序（热度榜 / 最新榜）。**不做任何比较**，直接复用源序或反转。
  original,

  /// 按 [Song.displayName]（去扩展名）小写比较。
  title,

  /// 按 [Song.duration] 数值比较。
  duration,
}

/// 扩展名正则提升为顶层常量：`Song.displayName` 每次调用都新建 RegExp，
/// 排序时逐比较复用它会放大成 O(n log n) 次构造。
final RegExp _audioExtPattern = RegExp(
  r'\.(mp3|flac|wav|ape|m4a|ogg|aac|wma|opus)$',
  caseSensitive: false,
);

String _titleKey(Song song) =>
    song.title.replaceFirst(_audioExtPattern, '').toLowerCase();

List<Song> _filtered(List<Song> source, String query) {
  if (query.isEmpty) return List.of(source);
  final q = query.toLowerCase();
  return source
      .where((s) =>
          s.title.toLowerCase().contains(q) ||
          s.artist.toLowerCase().contains(q) ||
          s.album.toLowerCase().contains(q))
      .toList();
}

/// 生成展示列表：先过滤再排序，整体 O(n log n)（original 档为 O(n)）。
///
/// 语义与 `ArtistDetailPage` 旧实现逐条对齐：`original` 的 `ascending=true`
/// 表示「接口顺序反转」（旧代码是 `_songs.indexOf` 比较后取负）。
List<Song> buildArtistDisplaySongs({
  required List<Song> source,
  required ArtistSongSortField field,
  required bool ascending,
  String query = '',
}) {
  final list = _filtered(source, query);
  switch (field) {
    case ArtistSongSortField.original:
      return ascending ? list.reversed.toList() : list;
    case ArtistSongSortField.title:
      final keyed = [for (final s in list) (song: s, key: _titleKey(s))]..sort(
          (a, b) => ascending ? a.key.compareTo(b.key) : b.key.compareTo(a.key));
      return [for (final e in keyed) e.song];
    case ArtistSongSortField.duration:
      final keyed = [for (final s in list) (song: s, key: s.duration)]..sort(
          (a, b) => ascending ? a.key.compareTo(b.key) : b.key.compareTo(a.key));
      return [for (final e in keyed) e.song];
  }
}
