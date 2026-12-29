/// 收听回顾领域模型与纯计算逻辑。
///
/// 只负责把数据源聚合出的摘要整理成回顾所需的结构；不读写数据库、不依赖
/// Flutter，便于单元测试覆盖时间窗、排行与年度洞察。
library;

/// 回顾时间窗：滚动窗口截至今天；[year] 表示自然年（可指定历史年份）。
enum ListeningRewindPeriod {
  weeks(28),
  quarter(91),
  halfYear(182),
  year(0);

  const ListeningRewindPeriod(this.days);

  final int days;
}

/// 一次回顾覆盖的本地日历区间（左闭右开），以及上一对比窗口。
class ListeningRewindRange {
  const ListeningRewindRange({
    required this.start,
    required this.end,
    required this.previousStart,
    required this.previousEnd,
  });

  factory ListeningRewindRange.of(
    ListeningRewindPeriod period,
    DateTime now, {
    int? year,
  }) {
    if (period == ListeningRewindPeriod.year) {
      final selectedYear = year ?? now.year;
      if (selectedYear < now.year) {
        return ListeningRewindRange(
          start: DateTime(selectedYear),
          end: DateTime(selectedYear + 1),
          previousStart: DateTime(selectedYear - 1),
          previousEnd: DateTime(selectedYear),
        );
      }
      final end = DateTime(now.year, now.month, now.day + 1);
      return ListeningRewindRange(
        start: DateTime(now.year),
        end: end,
        previousStart: DateTime(now.year - 1),
        previousEnd: DateTime(now.year - 1, now.month, now.day + 1),
      );
    }
    final end = DateTime(now.year, now.month, now.day + 1);
    final start = DateTime(end.year, end.month, end.day - period.days);
    return ListeningRewindRange(
      start: start,
      end: end,
      previousStart: DateTime(start.year, start.month, start.day - period.days),
      previousEnd: start,
    );
  }

  final DateTime start;
  final DateTime end;
  final DateTime previousStart;
  final DateTime previousEnd;

  DateTime get lastDay => DateTime(end.year, end.month, end.day - 1);
}

class ListeningTrack {
  const ListeningTrack({
    required this.key,
    required this.title,
    required this.artist,
    required this.album,
    this.artwork,
    this.songId,
    this.mixsongid,
  });

  final String key;
  final String title;
  final String artist;
  final String album;
  final String? artwork;

  /// 原始歌曲/混合歌曲标识，用于封面补全（历史库旧记录可能无封面）。
  final String? songId;
  final String? mixsongid;

  ListeningTrack withArtwork(String? value) => ListeningTrack(
    key: key,
    title: title,
    artist: artist,
    album: album,
    artwork: value,
    songId: songId,
    mixsongid: mixsongid,
  );
}

class ListeningTrackTotal {
  const ListeningTrackTotal({
    required this.track,
    required this.milliseconds,
    required this.plays,
  });

  final ListeningTrack track;
  final int milliseconds;
  final int plays;
}

class ListeningSummary {
  const ListeningSummary({
    required this.milliseconds,
    required this.plays,
    required this.tracks,
    required this.artists,
    required this.artistArtwork,
    required this.days,
  });

  final int milliseconds;
  final int plays;
  final List<ListeningTrackTotal> tracks;

  /// 拆分多歌手署名后的艺人总时长（毫秒）。
  final Map<String, int> artists;
  final Map<String, String?> artistArtwork;

  /// 本地日期 `yyyy-MM-dd` → 当日净收听时长（毫秒）。
  final Map<String, int> days;
}

class ListeningAlbumTotal {
  const ListeningAlbumTotal({
    required this.album,
    required this.artist,
    required this.milliseconds,
    required this.plays,
    this.artwork,
  });

  final String album;
  final String artist;
  final String? artwork;
  final int milliseconds;
  final int plays;
}

/// 单日重复播放次数最多的歌曲。
class ListeningReplay {
  const ListeningReplay(this.track, this.day, this.plays);

  final ListeningTrack track;
  final DateTime day;
  final int plays;
}

/// 时间窗内最早收听日播放最多的一首歌。
class ListeningFirstPlay {
  const ListeningFirstPlay(this.track, this.day);

  final ListeningTrack track;
  final DateTime day;
}

/// 自然年回顾专属洞察。
class ListeningYearDetails {
  const ListeningYearDetails({
    this.monthlyTopArtists = const {},
    this.loyalArtist,
    this.loyalArtistDays = 0,
    this.firstPlay,
  });

  /// 月份（1–12）→ 当月听最久的艺人。
  final Map<int, String> monthlyTopArtists;

  /// 年内收听天数最多的艺人。
  final String? loyalArtist;
  final int loyalArtistDays;
  final ListeningFirstPlay? firstPlay;
}

/// 一个回顾窗口的完整洞察。
class ListeningRewind {
  const ListeningRewind({
    required this.range,
    required this.summary,
    required this.previousMilliseconds,
    required this.topArtists,
    required this.topAlbums,
    required this.newArtists,
    required this.longestStreak,
    this.peakDay,
    this.peakDayMilliseconds = 0,
    this.favoriteWeekday,
    this.replay,
    this.monthlyMilliseconds = const {},
    this.year,
  });

  /// 单日重复少于该次数不生成「单曲循环」页。
  static const minimumReplays = 3;

  /// [newArtistNames] 为 null 表示窗口前没有历史记录，不能把所有艺人都算作新发现。
  factory ListeningRewind.compute({
    required ListeningRewindRange range,
    required ListeningSummary summary,
    required int previousMilliseconds,
    Set<String>? newArtistNames,
    ListeningReplay? replay,
    ListeningYearDetails? year,
  }) {
    final artists = summary.artists.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) {
        final byTime = b.value.compareTo(a.value);
        return byTime != 0 ? byTime : a.key.compareTo(b.key);
      });

    final albums = <(String, String), ListeningAlbumTotal>{};
    for (final total in summary.tracks) {
      final album = total.track.album.trim();
      if (album.isEmpty) continue;
      final key = (album.toLowerCase(), total.track.artist.toLowerCase());
      final existing = albums[key];
      albums[key] = ListeningAlbumTotal(
        album: existing?.album ?? album,
        artist: existing?.artist ?? total.track.artist,
        artwork: existing?.artwork ?? total.track.artwork,
        milliseconds: (existing?.milliseconds ?? 0) + total.milliseconds,
        plays: (existing?.plays ?? 0) + total.plays,
      );
    }
    final topAlbums = albums.values.toList()
      ..sort((a, b) {
        final byTime = b.milliseconds.compareTo(a.milliseconds);
        if (byTime != 0) return byTime;
        final byPlays = b.plays.compareTo(a.plays);
        if (byPlays != 0) return byPlays;
        final byAlbum = a.album.compareTo(b.album);
        return byAlbum != 0 ? byAlbum : a.artist.compareTo(b.artist);
      });

    final days = <DateTime, int>{
      for (final entry in summary.days.entries)
        if (entry.value > 0) _parseDay(entry.key): entry.value,
    };
    final ordered = days.keys.toList()..sort();
    DateTime? peakDay;
    var peakMilliseconds = 0;
    final weekdays = <int, int>{};
    final months = <int, int>{};
    var longestStreak = 0;
    var streak = 0;
    DateTime? previous;
    for (final day in ordered) {
      final time = days[day]!;
      if (time > peakMilliseconds) {
        peakDay = day;
        peakMilliseconds = time;
      }
      weekdays[day.weekday] = (weekdays[day.weekday] ?? 0) + time;
      months[day.month] = (months[day.month] ?? 0) + time;
      final expected = previous == null
          ? null
          : DateTime(previous.year, previous.month, previous.day + 1);
      streak = expected == day ? streak + 1 : 1;
      if (streak > longestStreak) longestStreak = streak;
      previous = day;
    }
    int? favoriteWeekday;
    for (final entry in weekdays.entries) {
      if (favoriteWeekday == null ||
          entry.value > weekdays[favoriteWeekday]! ||
          (entry.value == weekdays[favoriteWeekday]! &&
              entry.key < favoriteWeekday)) {
        favoriteWeekday = entry.key;
      }
    }

    return ListeningRewind(
      range: range,
      summary: summary,
      previousMilliseconds: previousMilliseconds,
      topArtists: artists,
      topAlbums: topAlbums,
      newArtists: newArtistNames == null
          ? const []
          : [
              for (final artist in artists)
                if (newArtistNames.contains(artist.key)) artist.key,
            ],
      longestStreak: longestStreak,
      peakDay: peakDay,
      peakDayMilliseconds: peakMilliseconds,
      favoriteWeekday: favoriteWeekday,
      replay: replay != null && replay.plays >= minimumReplays ? replay : null,
      monthlyMilliseconds: months,
      year: year,
    );
  }

  final ListeningRewindRange range;
  final ListeningSummary summary;
  final int previousMilliseconds;

  /// 按收听时长降序排列的艺人。
  final List<MapEntry<String, int>> topArtists;
  final List<ListeningAlbumTotal> topAlbums;

  /// 窗口内首次听到的艺人，按时长降序。
  final List<String> newArtists;
  final DateTime? peakDay;
  final int peakDayMilliseconds;

  /// [DateTime.monday] 到 [DateTime.sunday]。
  final int? favoriteWeekday;
  final int longestStreak;
  final ListeningReplay? replay;

  /// 月份（1–12）→ 收听时长；仅在一年内的自然年回顾中使用。
  final Map<int, int> monthlyMilliseconds;

  /// 自然年回顾专属数据；滚动窗口为 null。
  final ListeningYearDetails? year;

  /// 几秒钟的收听不足以撑起回顾。
  bool get isEmpty =>
      summary.milliseconds < listeningRewindMinimumMilliseconds ||
      summary.plays <= 0;

  int? get biggestMonth {
    int? best;
    for (final entry in monthlyMilliseconds.entries) {
      if (best == null || entry.value > monthlyMilliseconds[best]!) {
        best = entry.key;
      }
    }
    return best;
  }

  /// 窗口覆盖的自然日数（含今天，历史年按整年）。
  int get dayCount => (range.end.difference(range.start).inHours / 24).round();

  int get activeDays => summary.days.values.where((time) => time > 0).length;

  int get activeDayShare =>
      dayCount <= 0 ? 0 : (activeDays * 100 / dayCount).round().clamp(0, 100);

  int get minutes => (summary.milliseconds / 60000).round();

  /// 相比上一窗口的百分比变化；上一窗口无收听时为 null。
  int? get changePercent => previousMilliseconds <= 0
      ? null
      : ((summary.milliseconds - previousMilliseconds) *
                100 /
                previousMilliseconds)
            .round();

  /// 第一艺人时长占全部收听的百分比。
  int get topArtistShare => topArtists.isEmpty || summary.milliseconds <= 0
      ? 0
      : (topArtists.first.value * 100 / summary.milliseconds).round();
}

/// 生成非空回顾所需的最低有效收听时长。
const listeningRewindMinimumMilliseconds = 60000;

String listeningRewindDayKey(DateTime day) {
  final y = day.year.toString().padLeft(4, '0');
  final m = day.month.toString().padLeft(2, '0');
  final d = day.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

DateTime _parseDay(String value) => DateTime(
      int.parse(value.substring(0, 4)),
      int.parse(value.substring(5, 7)),
      int.parse(value.substring(8, 10)),
    );