/// 收听回顾数据读取：从 [ListenStatsDb] 的 `play_records` 聚合。
///
/// 所有查询都通过 [ListenStatsDb.readForCurrentUser] 固定当前账号；
/// 统计口径与听歌统计页一致：有效播放（`valid = 1`）+ 净播放时长。
library;

import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../../../data/db/listen_stats_db.dart';
import '../../../data/models/song.dart';
import 'listening_rewind.dart';

class ListeningRewindSource {
  ListeningRewindSource(this.db);

  final ListenStatsDb db;

  /// 当前账号有有效播放记录的年份（降序）。
  Future<List<int>> availableYears() {
    return db.readForCurrentUser((database, userId) async {
      final rows = await database.rawQuery(
        'SELECT DISTINCT CAST(strftime(\'%Y\', played_at / 1000, '
        "'unixepoch', 'localtime') AS INTEGER) AS y "
        'FROM play_records WHERE user_id = ? AND valid = 1 '
        'AND strftime(\'%Y\', played_at / 1000, '
        "'unixepoch', 'localtime') IS NOT NULL "
        'ORDER BY y DESC',
        <Object?>[userId],
      );
      return <int>[
        for (final row in rows)
          if (row['y'] is int) row['y']! as int,
      ];
    });
  }

  /// 读取一个时间窗的完整回顾。[year] 只在 [period] 为年度时生效。
  Future<ListeningRewind> read({
    required ListeningRewindPeriod period,
    int? year,
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final selectedYear = period == ListeningRewindPeriod.year ? year : null;
    final range = ListeningRewindRange.of(
      period,
      current,
      year: selectedYear,
    );
    final yearly = period == ListeningRewindPeriod.year;
    return db.readForCurrentUser((database, userId) async {
      final rows = await _queryDailyRows(
        database,
        userId,
        from: range.previousStart,
        to: range.end,
      );
      final startKey = listeningRewindDayKey(range.start);
      final endKey = listeningRewindDayKey(range.end);
      final previousStartKey = listeningRewindDayKey(range.previousStart);
      final previousEndKey = listeningRewindDayKey(range.previousEnd);

      var previousMilliseconds = 0;
      final currentRows = <_DailyRow>[];
      for (final row in rows) {
        if (_inDayRange(row.day, startKey, endKey)) {
          currentRows.add(row);
        } else if (_inDayRange(
          row.day,
          previousStartKey,
          previousEndKey,
        )) {
          previousMilliseconds += row.milliseconds;
        }
      }

      final tracks = <String, _TrackAggregate>{};
      final days = <String, int>{};
      final dailyTrack = <(String, String), _DailyTrackAggregate>{};
      for (final row in currentRows) {
        days[row.day] = (days[row.day] ?? 0) + row.milliseconds;
        final track = tracks.putIfAbsent(
          row.trackKey,
          () => _TrackAggregate(row),
        );
        track.merge(row);
        final key = (row.day, row.trackKey);
        final dayAgg = dailyTrack.putIfAbsent(
          key,
          () => _DailyTrackAggregate(row.day, row.trackKey),
        );
        dayAgg.milliseconds += row.milliseconds;
        dayAgg.plays += row.plays;
      }

      final trackTotals = tracks.values
          .map(
            (track) => ListeningTrackTotal(
              track: track.toTrack(),
              milliseconds: track.milliseconds,
              plays: track.plays,
            ),
          )
          .toList()
        ..sort(_compareTrackTotals);

      var totalMilliseconds = 0;
      var totalPlays = 0;
      final artistTotals = <String, int>{};
      final artistArtwork = <String, String?>{};
      for (final total in trackTotals) {
        totalMilliseconds += total.milliseconds;
        totalPlays += total.plays;
        for (final artist in splitSongArtistNames(total.track.artist)) {
          artistTotals[artist] =
              (artistTotals[artist] ?? 0) + total.milliseconds;
          final existing = artistArtwork[artist];
          if (existing == null || existing.isEmpty) {
            artistArtwork[artist] = total.track.artwork;
          }
        }
      }

      final summary = ListeningSummary(
        milliseconds: totalMilliseconds,
        plays: totalPlays,
        tracks: trackTotals,
        artists: artistTotals,
        artistArtwork: artistArtwork,
        days: days,
      );

      Set<String>? newArtistNames;
      final historyRows = await database.rawQuery(
        'SELECT COUNT(*) AS count FROM play_records '
        'WHERE user_id = ? AND valid = 1 AND played_at < ?',
        <Object?>[userId, range.start.millisecondsSinceEpoch],
      );
      final hasHistory = ((historyRows.first['count'] as int?) ?? 0) > 0;
      if (hasHistory) {
        final firstHeard = await database.rawQuery(
          "SELECT COALESCE(artist, '') AS artist, "
          "MIN(date(played_at / 1000, 'unixepoch', 'localtime')) AS first_day "
          'FROM play_records WHERE user_id = ? AND valid = 1 '
          'AND played_at < ? GROUP BY artist',
          <Object?>[userId, range.end.millisecondsSinceEpoch],
        );
        final firstDays = <String, String>{};
        for (final row in firstHeard) {
          final day = row['first_day'] as String?;
          if (day == null) continue;
          for (final artist in splitSongArtistNames(row['artist'] as String?)) {
            if (isUnknownArtist(artist)) continue;
            final previous = firstDays[artist];
            if (previous == null || day.compareTo(previous) < 0) {
              firstDays[artist] = day;
            }
          }
        }
        newArtistNames = <String>{
          for (final entry in firstDays.entries)
            if (entry.value.compareTo(startKey) >= 0) entry.key,
        };
      }

      ListeningReplay? replay;
      _DailyTrackAggregate? bestReplay;
      for (final agg in dailyTrack.values) {
        if (bestReplay == null ||
            agg.plays > bestReplay.plays ||
            (agg.plays == bestReplay.plays &&
                agg.milliseconds > bestReplay.milliseconds)) {
          bestReplay = agg;
        }
      }
      if (bestReplay != null) {
        final aggregate = tracks[bestReplay.trackKey];
        if (aggregate != null) {
          replay = ListeningReplay(
            aggregate.toTrack(),
            _parseDayKey(bestReplay.day),
            bestReplay.plays,
          );
        }
      }

      final yearDetails = yearly
          ? _buildYearDetails(currentRows, tracks)
          : null;

      return ListeningRewind.compute(
        range: range,
        summary: summary,
        previousMilliseconds: previousMilliseconds,
        newArtistNames: newArtistNames,
        replay: replay,
        year: yearDetails,
      );
    });
  }

  Future<List<_DailyRow>> _queryDailyRows(
    DatabaseExecutor database,
    String userId, {
    required DateTime from,
    required DateTime to,
  }) async {
    final raw = await database.rawQuery(
      "SELECT date(played_at / 1000, 'unixepoch', 'localtime') AS day, "
      'COALESCE(song_id, \'\') AS song_id, '
      'COALESCE(mixsongid, \'\') AS mixsongid, '
      'title, COALESCE(artist, \'\') AS artist, '
      'COALESCE(album, \'\') AS album, '
      "COALESCE(MAX(artwork_uri), '') AS artwork_uri, "
      'COUNT(*) AS plays, COALESCE(SUM(played_ms), 0) AS total_ms '
      'FROM play_records '
      'WHERE user_id = ? AND valid = 1 '
      'AND played_at >= ? AND played_at < ? '
      'GROUP BY day, COALESCE(song_id, \'\'), '
      'COALESCE(mixsongid, \'\'), title, COALESCE(artist, \'\'), '
      "COALESCE(album, '')",
      <Object?>[
        userId,
        from.millisecondsSinceEpoch,
        to.millisecondsSinceEpoch,
      ],
    );
    final result = <_DailyRow>[];
    for (final row in raw) {
      final day = row['day'] as String?;
      if (day == null) continue;
      final title = ((row['title'] as String?) ?? '').trim();
      if (title.isEmpty) continue;
      final artist = ((row['artist'] as String?) ?? '').trim();
      final album = ((row['album'] as String?) ?? '').trim();
      final songId = ((row['song_id'] as String?) ?? '').trim();
      final mixsongid = ((row['mixsongid'] as String?) ?? '').trim();
      final artwork = ((row['artwork_uri'] as String?) ?? '').trim();
      final trackKey = songId.isNotEmpty
          ? 'sid:$songId'
          : mixsongid.isNotEmpty
          ? 'mix:$mixsongid'
          : 'ta:${title.toLowerCase()}\u001f${artist.toLowerCase()}';
      result.add(
        _DailyRow(
          day: day,
          trackKey: trackKey,
          songId: songId.isEmpty ? null : songId,
          mixsongid: mixsongid.isEmpty ? null : mixsongid,
          title: title,
          artist: artist,
          album: album,
          artwork: artwork.isEmpty ? null : artwork,
          plays: (row['plays'] as int?) ?? 0,
          milliseconds: (row['total_ms'] as int?) ?? 0,
        ),
      );
    }
    return result;
  }

  ListeningYearDetails _buildYearDetails(
    List<_DailyRow> rows,
    Map<String, _TrackAggregate> tracks,
  ) {
    final monthly = <int, Map<String, int>>{};
    final daysByArtist = <String, Set<String>>{};
    final timeByArtist = <String, int>{};
    for (final row in rows) {
      final month = int.parse(row.day.substring(5, 7));
      final totals = monthly.putIfAbsent(month, () => <String, int>{});
      for (final artist in splitSongArtistNames(row.artist)) {
        if (isUnknownArtist(artist)) continue;
        totals[artist] = (totals[artist] ?? 0) + row.milliseconds;
        daysByArtist.putIfAbsent(artist, () => <String>{}).add(row.day);
        timeByArtist[artist] = (timeByArtist[artist] ?? 0) + row.milliseconds;
      }
    }

    final monthlyTopArtists = <int, String>{};
    for (final entry in monthly.entries) {
      final names = entry.value.keys.toList()
        ..sort((a, b) {
          final byTime = entry.value[b]!.compareTo(entry.value[a]!);
          return byTime != 0 ? byTime : a.compareTo(b);
        });
      if (names.isNotEmpty) {
        monthlyTopArtists[entry.key] = names.first;
      }
    }

    String? loyalArtist;
    var loyalDays = 0;
    var loyalTime = 0;
    for (final entry in daysByArtist.entries) {
      final days = entry.value.length;
      final time = timeByArtist[entry.key] ?? 0;
      if (days > loyalDays ||
          (days == loyalDays && time > loyalTime) ||
          (days == loyalDays &&
              time == loyalTime &&
              (loyalArtist == null || entry.key.compareTo(loyalArtist) < 0))) {
        loyalArtist = entry.key;
        loyalDays = days;
        loyalTime = time;
      }
    }

    ListeningFirstPlay? firstPlay;
    String? firstDay;
    for (final row in rows) {
      if (firstDay == null || row.day.compareTo(firstDay) < 0) {
        firstDay = row.day;
      }
    }
    if (firstDay != null) {
      _DailyRow? best;
      for (final row in rows) {
        if (row.day != firstDay) continue;
        if (best == null ||
            row.plays > best.plays ||
            (row.plays == best.plays &&
                row.milliseconds > best.milliseconds) ||
            (row.plays == best.plays &&
                row.milliseconds == best.milliseconds &&
                row.title.compareTo(best.title) < 0)) {
          best = row;
        }
      }
      if (best != null) {
        final track = tracks[best.trackKey]?.toTrack();
        if (track != null) {
          firstPlay = ListeningFirstPlay(track, _parseDayKey(firstDay));
        }
      }
    }

    return ListeningYearDetails(
      monthlyTopArtists: monthlyTopArtists,
      loyalArtist: loyalArtist,
      loyalArtistDays: loyalDays,
      firstPlay: firstPlay,
    );
  }
}

class _DailyRow {
  const _DailyRow({
    required this.day,
    required this.trackKey,
    required this.songId,
    required this.mixsongid,
    required this.title,
    required this.artist,
    required this.album,
    required this.artwork,
    required this.plays,
    required this.milliseconds,
  });

  final String day;
  final String trackKey;
  final String? songId;
  final String? mixsongid;
  final String title;
  final String artist;
  final String album;
  final String? artwork;
  final int plays;
  final int milliseconds;
}

class _TrackAggregate {
  _TrackAggregate(_DailyRow row)
      : title = row.title,
        artist = row.artist,
        album = row.album,
        artwork = row.artwork,
        songId = row.songId,
        mixsongid = row.mixsongid;

  String title;
  String artist;
  String album;
  String? artwork;
  String? songId;
  String? mixsongid;
  int milliseconds = 0;
  int plays = 0;

  void merge(_DailyRow row) {
    milliseconds += row.milliseconds;
    plays += row.plays;
    if (artist.isEmpty && row.artist.isNotEmpty) artist = row.artist;
    if (album.isEmpty && row.album.isNotEmpty) album = row.album;
    if (songId == null && row.songId != null) songId = row.songId;
    if (mixsongid == null && row.mixsongid != null) mixsongid = row.mixsongid;
    if ((artwork == null || artwork!.isEmpty) &&
        row.artwork != null &&
        row.artwork!.isNotEmpty) {
      artwork = row.artwork;
    }
  }

  ListeningTrack toTrack() => ListeningTrack(
        key: title.isEmpty ? artist : title,
        title: title,
        artist: artist,
        album: album,
        artwork: artwork,
        songId: songId,
        mixsongid: mixsongid,
      );
}

class _DailyTrackAggregate {
  _DailyTrackAggregate(this.day, this.trackKey);

  final String day;
  final String trackKey;
  int milliseconds = 0;
  int plays = 0;
}

bool _inDayRange(String day, String start, String end) =>
    day.compareTo(start) >= 0 && day.compareTo(end) < 0;

DateTime _parseDayKey(String value) => DateTime(
      int.parse(value.substring(0, 4)),
      int.parse(value.substring(5, 7)),
      int.parse(value.substring(8, 10)),
    );

int _compareTrackTotals(ListeningTrackTotal a, ListeningTrackTotal b) {
  final byTime = b.milliseconds.compareTo(a.milliseconds);
  if (byTime != 0) return byTime;
  final byPlays = b.plays.compareTo(a.plays);
  if (byPlays != 0) return byPlays;
  final byTitle = a.track.title.compareTo(b.track.title);
  return byTitle != 0 ? byTitle : a.track.artist.compareTo(b.track.artist);
}