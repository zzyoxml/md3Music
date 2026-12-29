/// 收听回顾封面补全。
///
/// 统计库 `play_records.artwork_uri` 可能为空（旧库升级前的记录、或播放时歌曲
/// 尚未带封面）或为旧的失效地址，导致回顾页里的歌曲/歌手/专辑图片全部落成
/// 占位图。这里在读取回顾后在后台按 `song_id`/`mixsongid`/歌名歌手，从本地
/// 播放历史与在线歌曲详情补全封面，并回写到 [ListeningRewind] 的各处引用。
library;

import 'dart:async';

import '../../../data/models/song.dart';
import '../../../data/repositories/history_repository.dart';
import '../../../services/kugou_api/kugou_api_client.dart';
import '../../../services/kugou_api/kugou_models.dart';
import 'listening_rewind.dart';

/// 批量在线封面查询：入参为歌曲 hash，返回 `hash -> 封面地址`。
typedef ListeningArtworkBatchFetcher =
    Future<Map<String, String?>> Function(List<String> hashes);

/// 按歌名+歌手搜索歌曲封面（hash 缺失或详情无封面时兜底）。
typedef ListeningSongCoverSearcher =
    Future<String?> Function(String title, String artist);

/// 按歌手名搜索真实歌手头像（替代此前误用歌曲封面）。
typedef ListeningArtistAvatarFetcher = Future<String?> Function(String name);

class ListeningRewindArtworkResolver {
  ListeningRewindArtworkResolver({
    Future<List<Song>> Function()? historyLoader,
    ListeningArtworkBatchFetcher? detailsFetcher,
    ListeningSongCoverSearcher? songCoverSearcher,
    ListeningArtistAvatarFetcher? artistAvatarFetcher,
    bool Function()? onlineEnabled,
  }) : _historyLoader =
           historyLoader ?? (() => HistoryRepository().getHistory()),
       _detailsFetcher = detailsFetcher ?? _fetchOnlineDetails,
       _songCoverSearcher = songCoverSearcher ?? _searchSongCover,
       _artistAvatarFetcher = artistAvatarFetcher ?? _searchArtistAvatar,
       _onlineEnabled = onlineEnabled ?? _defaultOnlineEnabled;

  final Future<List<Song>> Function() _historyLoader;
  final ListeningArtworkBatchFetcher _detailsFetcher;
  final ListeningSongCoverSearcher _songCoverSearcher;
  final ListeningArtistAvatarFetcher _artistAvatarFetcher;
  final bool Function() _onlineEnabled;

  static bool _defaultOnlineEnabled() => true;

  static Future<Map<String, String?>> _fetchOnlineDetails(
    List<String> hashes,
  ) async {
    final details = await KugouApiClient().getSongsDetails(hashes);
    return <String, String?>{
      for (final detail in details)
        if (detail.hash.trim().isNotEmpty)
          detail.hash.trim().toLowerCase(): detail.artworkUri,
    };
  }

  static String _normKey(String value) => value.toLowerCase().replaceAll(
    RegExp(r'[^\p{L}\p{N}]', unicode: true),
    '',
  );

  static String _baseTitle(String value) {
    final stripped = value.replaceAll(
      RegExp(r'[\(（\[【].*?[\)）\]】]'),
      '',
    );
    final strippedKey = _normKey(stripped);
    return strippedKey.isEmpty ? _normKey(value) : strippedKey;
  }

  static KugouSongDetail? _matchSearchSong(
    List<KugouSongDetail> songs,
    String title,
    String artist,
  ) {
    final titleKey = _normKey(title);
    final baseKey = _baseTitle(title);
    final artistKeys = splitSongArtistNames(
      artist,
    ).map(_normKey).where((name) => name.isNotEmpty).toSet();
    KugouSongDetail? best;
    var bestScore = -1;
    for (final song in songs) {
      if (_nonEmpty(song.artworkUri) == null) continue;
      final songTitle = _normKey(song.songName);
      final songBase = _baseTitle(song.songName);
      final titleExact = songTitle.isNotEmpty && songTitle == titleKey;
      final titleBase = baseKey.isNotEmpty && songBase == baseKey;
      final titleLoose =
          titleKey.length >= 2 &&
          songTitle.isNotEmpty &&
          (songTitle.contains(titleKey) || titleKey.contains(songTitle));
      if (!titleExact && !titleBase && !titleLoose) continue;
      var artistScore = 0;
      if (artistKeys.isNotEmpty) {
        final songArtists = splitSongArtistNames(
          song.artistName ?? '',
        ).map(_normKey).where((name) => name.isNotEmpty).toSet();
        for (final key in artistKeys) {
          if (songArtists.contains(key)) {
            artistScore += 2;
          } else if (songArtists.any(
            (name) => name.contains(key) || key.contains(name),
          )) {
            artistScore += 1;
          }
        }
        if (artistScore == 0) continue;
      }
      final titleScore = titleExact ? 6 : (titleBase ? 4 : 2);
      final score = artistScore + titleScore;
      if (score > bestScore) {
        bestScore = score;
        best = song;
      }
    }
    return best;
  }

  static Future<String?> _searchSongCover(String title, String artist) async {
    final api = KugouApiClient();
    final keyword = [
      title.trim(),
      artist.trim(),
    ].where((part) => part.isNotEmpty).join(' ');
    if (keyword.isEmpty) return null;
    final result = await api.search(keyword, pagesize: 20);
    KugouSongDetail? best;
    if (result != null) {
      best = _matchSearchSong(result.songs, title, artist);
    }
    if (best == null && title.trim().isNotEmpty) {
      // 歌名+歌手没有命中时退回仅按歌名搜索，再严格按歌手过滤。
      final fallback = await api.search(title.trim(), pagesize: 20);
      if (fallback != null) {
        best = _matchSearchSong(fallback.songs, title, artist);
      }
    }
    return best?.artworkUri;
  }

  static Future<String?> _searchArtistAvatar(String name) async {
    final target = name.trim();
    if (target.isEmpty) return null;
    final api = KugouApiClient();
    final targetKey = _normKey(target);
    if (targetKey.isEmpty) return null;
    final list = await api.searchArtists(target, pagesize: 30);
    if (list == null || list.isEmpty) return null;
    KugouArtistBrief? match;
    for (final artist in list) {
      if (_normKey(artist.name) == targetKey) {
        match = artist;
        break;
      }
    }
    if (match == null) {
      var bestScore = 0;
      for (final artist in list) {
        final key = _normKey(artist.name);
        if (key.isEmpty) continue;
        final shorter = key.length < targetKey.length ? key : targetKey;
        final longer = key.length < targetKey.length ? targetKey : key;
        if (!longer.contains(shorter)) continue;
        final diff = longer.length - shorter.length;
        if (diff > 2 || shorter.length < 2) continue;
        final score = 100 - diff;
        if (score > bestScore) {
          bestScore = score;
          match = artist;
        }
      }
    }
    if (match == null) return null;
    final avatar = _nonEmpty(match.avatarUrl);
    if (avatar != null) return avatar;
    if (match.id.isEmpty) return null;
    try {
      final detail = await api.getArtistDetail(match.id);
      final detailAvatar = _nonEmpty(detail?.avatarUrl);
      if (detailAvatar != null) return detailAvatar;
    } catch (_) {}
    // 该歌手没有可用头像时，退回搜索其歌曲并使用其歌曲封面，避免直接缺失。
    try {
      final songs = await api.search(target, pagesize: 10);
      if (songs != null) {
        for (final song in songs.songs) {
          final artwork = _nonEmpty(song.artworkUri);
          if (artwork == null) continue;
          final names = splitSongArtistNames(
            song.artistName ?? '',
          ).map(_normKey);
          if (names.any((n) => n == targetKey || n.contains(targetKey))) {
            return artwork;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  static final RegExp _hashPattern = RegExp(r'^[0-9a-fA-F]{32}$');

  static String _identity(ListeningTrack track) =>
      '${track.songId ?? ''}\u001f${track.mixsongid ?? ''}\u001f'
      '${track.title.toLowerCase()}\u001f${track.artist.toLowerCase()}';

  static String _nameKey(String title, String artist) =>
      '${title.trim().toLowerCase()}\u001f${artist.trim().toLowerCase()}';

  static String _albumKey(String album, String artist) =>
      '${album.trim().toLowerCase()}\u001f${artist.trim().toLowerCase()}';

  static String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  /// 收集回顾页会展示图片的歌曲：热门歌曲/专辑、循环单曲、第一首歌，以及
  /// 每位热门歌手时长最高的一首歌（歌手图使用其歌曲封面）。
  static Map<String, ListeningTrack> _collectTargets(ListeningRewind rewind) {
    final targets = <String, ListeningTrack>{};
    void add(ListeningTrack? track) {
      if (track == null) return;
      targets.putIfAbsent(_identity(track), () => track);
    }

    final tracks = rewind.summary.tracks;
    for (final total in tracks.take(8)) {
      add(total.track);
    }
    for (final album in rewind.topAlbums.take(5)) {
      for (final total in tracks) {
        if (_albumKey(total.track.album, total.track.artist) ==
            _albumKey(album.album, album.artist)) {
          add(total.track);
          break;
        }
      }
    }
    add(rewind.replay?.track);
    add(rewind.year?.firstPlay?.track);
    void addArtist(String? name) {
      if (name == null || name.isEmpty) return;
      for (final total in tracks) {
        if (splitSongArtistNames(total.track.artist).contains(name)) {
          add(total.track);
          return;
        }
      }
    }

    for (final artist in rewind.topArtists.take(8)) {
      addArtist(artist.key);
    }
    addArtist(rewind.year?.loyalArtist);
    for (final artist in rewind.newArtists.take(3)) {
      addArtist(artist);
    }
    return targets;
  }

  static Future<void> _forEachLimited<T>(
    List<T> items,
    int limit,
    Future<void> Function(T item) task,
  ) async {
    if (items.isEmpty) return;
    var next = 0;
    final workers = limit < items.length ? limit : items.length;
    await Future.wait([
      for (var worker = 0; worker < workers; worker++)
        () async {
          while (true) {
            final index = next++;
            if (index >= items.length) return;
            await task(items[index]);
          }
        }(),
    ]);
  }

  /// 返回补全封面后的新回顾；无法补全时保持原值。
  Future<ListeningRewind> enrich(ListeningRewind rewind) async {
    final targets = _collectTargets(rewind);
    if (targets.isEmpty) return rewind;
    final resolved = <String, String?>{
      for (final entry in targets.entries) entry.key: _nonEmpty(entry.value.artwork),
    };

    // 1) 本地播放历史（含最近 100 首完整元数据）：按 id / 混合 id / 歌名歌手匹配。
    try {
      final history = await _historyLoader();
      final byId = <String, String>{};
      final byMix = <String, String>{};
      final byName = <String, String>{};
      for (final song in history) {
        final artwork = _nonEmpty(song.artworkUri);
        if (artwork == null) continue;
        if (song.id.isNotEmpty) byId[song.id] = artwork;
        final mix = song.albumAudioId;
        if (mix != null && mix.isNotEmpty) byMix[mix] = artwork;
        byName.putIfAbsent(_nameKey(song.title, song.artist), () => artwork);
      }
      for (final entry in targets.entries) {
        final track = entry.value;
        final matched =
            byId[track.songId] ??
            byMix[track.mixsongid] ??
            byName[_nameKey(track.title, track.artist)];
        if (matched != null) resolved[entry.key] = matched;
      }
    } catch (_) {
      // 历史读取失败不影响回顾展示。
    }

    // 2) 在线歌曲详情：刷新已有封面并补齐历史缺失项。
    if (_onlineEnabled()) {
      try {
        final hashes = <String>{
          for (final track in targets.values)
            if (track.songId != null &&
                _hashPattern.hasMatch(track.songId!.trim()))
              track.songId!.trim().toLowerCase(),
        }.toList();
        for (var offset = 0; offset < hashes.length; offset += 12) {
          final chunk = hashes.sublist(
            offset,
            offset + 12 > hashes.length ? hashes.length : offset + 12,
          );
          final fetched = await _detailsFetcher(chunk).timeout(
            const Duration(seconds: 5),
          );
          final byHash = <String, String?>{};
          for (final entry in fetched.entries) {
            byHash[entry.key.trim().toLowerCase()] = _nonEmpty(entry.value);
          }
          for (final entry in targets.entries) {
            final hash = entry.value.songId?.trim().toLowerCase();
            if (hash == null || !byHash.containsKey(hash)) continue;
            final artwork = byHash[hash];
            if (artwork != null) {
              resolved[entry.key] = artwork;
            }
          }
        }
      } catch (_) {
        // 离线或接口失败时保留历史/已存封面。
      }

      // 3) 内置搜索兜底：对所有在线歌曲（以及仍缺封面的歌曲）按歌名+歌手
      // 搜索并严格校验匹配，使用搜索结果里的可用封面覆盖旧/失效地址。
      final searchTargets = targets.entries
          .where((entry) {
            final track = entry.value;
            final isHash =
                track.songId != null &&
                _hashPattern.hasMatch(track.songId!.trim());
            return isHash || resolved[entry.key] == null;
          })
          .toList();
      await _forEachLimited(searchTargets, 4, (entry) async {
        try {
          final cover = await _songCoverSearcher(
            entry.value.title,
            entry.value.artist,
          ).timeout(const Duration(seconds: 5));
          final cleaned = _nonEmpty(cover);
          if (cleaned != null) resolved[entry.key] = cleaned;
        } catch (_) {
          // 单曲搜索失败不影响其他歌曲。
        }
      });
    }

    ListeningTrack apply(ListeningTrack track) {
      final artwork = resolved[_identity(track)];
      return artwork == null || artwork == track.artwork
          ? track
          : track.withArtwork(artwork);
    }

    final summary = rewind.summary;
    final enrichedTracks = <ListeningTrackTotal>[
      for (final total in summary.tracks)
        ListeningTrackTotal(
          track: apply(total.track),
          milliseconds: total.milliseconds,
          plays: total.plays,
        ),
    ];

    // 4) 歌手图：通过内置歌手搜索获取真实头像，搜索不到时再回退到其歌曲封面。
    final avatars = <String, String?>{};
    if (_onlineEnabled()) {
      final artistNames = <String>{
        for (final artist in rewind.topArtists.take(8)) artist.key,
        for (final artist in rewind.newArtists.take(3)) artist,
        if (rewind.year?.loyalArtist != null &&
            rewind.year!.loyalArtist!.isNotEmpty)
          rewind.year!.loyalArtist!,
      }.toList();
      await _forEachLimited(artistNames, 4, (name) async {
        try {
          final avatar = await _artistAvatarFetcher(
            name,
          ).timeout(const Duration(seconds: 5));
          final cleaned = _nonEmpty(avatar);
          if (cleaned != null) avatars[name] = cleaned;
        } catch (_) {
          // 单个歌手头像失败时回退到歌曲封面。
        }
      });
    }

    final artistArtwork = Map<String, String?>.of(summary.artistArtwork);
    for (final artist in summary.artists.keys) {
      final avatar = avatars[artist];
      if (avatar != null) {
        artistArtwork[artist] = avatar;
        continue;
      }
      String? fresh;
      for (final total in enrichedTracks) {
        if (!splitSongArtistNames(total.track.artist).contains(artist)) continue;
        fresh = _nonEmpty(total.track.artwork);
        if (fresh != null) break;
      }
      if (fresh != null) {
        artistArtwork[artist] = fresh;
      } else {
        artistArtwork.putIfAbsent(artist, () => null);
      }
    }
    for (final entry in avatars.entries) {
      final avatar = entry.value;
      if (avatar != null) artistArtwork[entry.key] = avatar;
    }

    final albumArtwork = <String, String?>{};
    for (final total in enrichedTracks) {
      final artwork = _nonEmpty(total.track.artwork);
      if (artwork == null) continue;
      albumArtwork.putIfAbsent(
        _albumKey(total.track.album, total.track.artist),
        () => artwork,
      );
    }
    final enrichedAlbums = <ListeningAlbumTotal>[
      for (final album in rewind.topAlbums)
        ListeningAlbumTotal(
          album: album.album,
          artist: album.artist,
          artwork:
              albumArtwork[_albumKey(album.album, album.artist)] ??
              album.artwork,
          milliseconds: album.milliseconds,
          plays: album.plays,
        ),
    ];

    final replay = rewind.replay;
    final year = rewind.year;
    final firstPlay = year?.firstPlay;
    return ListeningRewind(
      range: rewind.range,
      summary: ListeningSummary(
        milliseconds: summary.milliseconds,
        plays: summary.plays,
        tracks: enrichedTracks,
        artists: summary.artists,
        artistArtwork: artistArtwork,
        days: summary.days,
      ),
      previousMilliseconds: rewind.previousMilliseconds,
      topArtists: rewind.topArtists,
      topAlbums: enrichedAlbums,
      newArtists: rewind.newArtists,
      longestStreak: rewind.longestStreak,
      peakDay: rewind.peakDay,
      peakDayMilliseconds: rewind.peakDayMilliseconds,
      favoriteWeekday: rewind.favoriteWeekday,
      replay: replay == null
          ? null
          : ListeningReplay(apply(replay.track), replay.day, replay.plays),
      monthlyMilliseconds: rewind.monthlyMilliseconds,
      year: year == null
          ? null
          : ListeningYearDetails(
              monthlyTopArtists: year.monthlyTopArtists,
              loyalArtist: year.loyalArtist,
              loyalArtistDays: year.loyalArtistDays,
              firstPlay: firstPlay == null
                  ? null
                  : ListeningFirstPlay(
                      apply(firstPlay.track),
                      firstPlay.day,
                    ),
            ),
    );
  }
}