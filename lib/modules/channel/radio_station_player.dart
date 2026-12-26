import '../../data/models/song.dart';
import '../../providers/player_provider.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../services/kugou_api/kugou_models.dart';

/// 电台一批歌曲及其下一页游标。
class RadioSongBatch {
  final List<KugouSongDetail> songs;

  /// /fm/songs 的 data[0].offset 是下一批位置，不是本批起始偏移。
  final int nextOffset;

  const RadioSongBatch({required this.songs, required this.nextOffset});
}

/// 拉取电台歌曲。上游通常每批只回 5 首，即使 size=30；
/// 因此调用方必须使用响应里的 offset 连续补货，不能假设一批有 30 首。
Future<RadioSongBatch?> fetchRadioSongBatch(
  KugouFmInfo station, {
  int offset = 0,
  int size = 30,
}) async {
  Map<String, dynamic>? r;
  try {
    r = await KugouApiClient().getFmSongs(
      station.id,
      fmtype: station.fmtype > 0 ? station.fmtype : 2,
      offset: offset,
      size: size,
    );
  } catch (_) {
    return null;
  }
  if (r == null) return null;

  final data = r['data'];
  final groups = data is List
      ? data
      : data is Map
          ? [data]
          : const [];
  final songs = <KugouSongDetail>[];
  var nextOffset = offset;
  for (final group in groups) {
    if (group is! Map) continue;
    final raw = group['songs'] ??
        group['songlist'] ??
        group['list'] ??
        group['info'];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final song = KugouSongDetail.fromJson(
          item.map((key, value) => MapEntry(key.toString(), value)),
        );
        if (song.hash.isNotEmpty && song.songName.isNotEmpty) {
          songs.add(song);
        }
      }
    }
    final rawOffset = group['offset'];
    final parsedOffset = rawOffset is num
        ? rawOffset.toInt()
        : int.tryParse(rawOffset?.toString() ?? '');
    if (parsedOffset != null && parsedOffset > nextOffset) {
      nextOffset = parsedOffset;
    }
  }
  if (nextOffset == offset && songs.isNotEmpty) {
    nextOffset = offset + songs.length;
  }
  return RadioSongBatch(songs: songs, nextOffset: nextOffset);
}

/// 电台连续播放补货器，口径对齐私人 FM：
/// - 剩余 3 首时提前请求下一批；
/// - 队列到底时最多重试 3 次，成功后补推 next；
/// - 切到其他队列后自动交还 onPlaylistEnd 槽位并停止监听。
class RadioRefill {
  RadioRefill({
    required this.station,
    required this.player,
    required List<Song> songs,
    required int nextOffset,
  }) : _owned = songs.map((song) => song.id).toSet() {
    _nextOffset = nextOffset;
    player.addListener(_onPlayerChanged);
  }

  final KugouFmInfo station;
  final PlayerProvider player;
  final Set<String> _owned;

  late int _nextOffset;
  Future<bool>? _inFlight;
  int _lastPrefetchIndex = -1;
  bool _stalledAtQueueEnd = false;
  bool _hasOwnedQueue = false;
  bool _retired = false;

  bool get _ownsQueue {
    final id = player.currentSong?.id;
    return id != null && _owned.contains(id);
  }

  void retire() {
    if (_retired) return;
    _retired = true;
    player.removeListener(_onPlayerChanged);
    if (player.onPlaylistEnd == onQueueEnd) {
      player.onPlaylistEnd = null;
    }
  }

  void _onPlayerChanged() {
    if (_retired) return;
    if (player.onPlaylistEnd != onQueueEnd) {
      retire();
      return;
    }
    final playingId = player.currentSong?.id;
    if (playingId == null) return;
    if (!_owned.contains(playingId)) {
      // playOnlinePlaylist 在替换队列前还有登录态等待；首次见到本电台之前，
      // 旧队列的通知不能让新续播器提前退场。
      if (_hasOwnedQueue) retire();
      return;
    }
    _hasOwnedQueue = true;
    final index = player.currentIndex;
    if (index < 0) return;
    if (player.playlist.length - index > 3) return;
    if (index == _lastPrefetchIndex) return;
    _lastPrefetchIndex = index;
    append().then((ok) {
      if (!ok) {
        if (_lastPrefetchIndex == index) _lastPrefetchIndex = -1;
        return;
      }
      if (_stalledAtQueueEnd && !_retired && _ownsQueue) {
        _stalledAtQueueEnd = false;
        player.next();
      }
    });
  }

  Future<void> onQueueEnd() async {
    if (_retired) return;
    if (!_ownsQueue) {
      retire();
      return;
    }
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(milliseconds: 600 * attempt));
        if (_retired || !_ownsQueue) return;
      }
      if (await append()) {
        _stalledAtQueueEnd = false;
        await player.next();
        return;
      }
    }
    _stalledAtQueueEnd = true;
    _lastPrefetchIndex = -1;
  }

  Future<bool> append() {
    final inFlight = _inFlight;
    if (inFlight != null) return inFlight;
    final started = _append();
    _inFlight = started;
    return started.whenComplete(() {
      if (_inFlight == started) _inFlight = null;
    });
  }

  Future<bool> _append() async {
    if (_retired || !_ownsQueue) return false;
    final lengthBefore = player.playlist.length;
    try {
      final batch = await fetchRadioSongBatch(
        station,
        offset: _nextOffset,
      );
      if (batch == null || _retired || !_ownsQueue) return false;
      _nextOffset = batch.nextOffset;
      final fresh = <Song>[];
      for (final detail in batch.songs) {
        final song = detail.toSong();
        if (_owned.add(song.id)) fresh.add(song);
      }
      if (fresh.isEmpty) return false;
      await player.appendPlaylist(fresh);
      return true;
    } catch (_) {
      // appendPlaylist 可能已写入 Dart 队列、在 audio_service 后半段抛错；
      // 只要队列确实变长，就按补货成功处理。
      return player.playlist.length > lengthBefore;
    }
  }
}
