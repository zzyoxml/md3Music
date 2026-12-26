import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:md3music/data/db/listen_stats_db.dart';
import 'package:md3music/modules/user/listening_rewind/listening_rewind.dart';
import 'package:md3music/modules/user/listening_rewind/listening_rewind_source.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';

import '../../test_helpers/fake_secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ListeningRewindRange 时间窗', () {
    final now = DateTime(2026, 6, 15, 14, 30);

    test('滚动窗口截至今天，并与上一等长窗口衔接', () {
      final weeks = ListeningRewindRange.of(ListeningRewindPeriod.weeks, now);
      expect(weeks.end, DateTime(2026, 6, 16));
      expect(weeks.start, DateTime(2026, 5, 19));
      expect(weeks.lastDay, DateTime(2026, 6, 15));
      expect(weeks.previousEnd, weeks.start);
      expect(weeks.previousStart, DateTime(2026, 4, 21));

      final quarter =
          ListeningRewindRange.of(ListeningRewindPeriod.quarter, now);
      expect(quarter.end, DateTime(2026, 6, 16));
      expect(quarter.start, DateTime(2026, 3, 17));

      final halfYear =
          ListeningRewindRange.of(ListeningRewindPeriod.halfYear, now);
      expect(halfYear.end, DateTime(2026, 6, 16));
      expect(halfYear.start, DateTime(2025, 12, 16));
    });

    test('自然年：当年截至今天，历史年覆盖整年', () {
      final current = ListeningRewindRange.of(
        ListeningRewindPeriod.year,
        now,
        year: 2026,
      );
      expect(current.start, DateTime(2026));
      expect(current.end, DateTime(2026, 6, 16));
      expect(current.previousStart, DateTime(2025));
      expect(current.previousEnd, DateTime(2025, 6, 16));

      final past = ListeningRewindRange.of(
        ListeningRewindPeriod.year,
        now,
        year: 2024,
      );
      expect(past.start, DateTime(2024));
      expect(past.end, DateTime(2025));
      expect(past.previousStart, DateTime(2023));
      expect(past.previousEnd, DateTime(2024));
    });
  });

  group('ListeningRewind.compute 纯计算', () {
    ListeningTrack track(String title, String artist, String album) =>
        ListeningTrack(
          key: title,
          title: title,
          artist: artist,
          album: album,
          artwork: 'art/$title',
        );

    test('艺人/专辑按有效时长排序，活跃日、连续天数、峰值与星期偏好', () {
      final range = ListeningRewindRange.of(
        ListeningRewindPeriod.year,
        DateTime(2026, 12, 31),
        year: 2025,
      );
      final summary = ListeningSummary(
        milliseconds: 100000,
        plays: 5,
        tracks: [
          ListeningTrackTotal(
            track: track('歌A', '甲、乙', '专辑A'),
            milliseconds: 60000,
            plays: 3,
          ),
          ListeningTrackTotal(
            track: track('歌B', '甲', '专辑B'),
            milliseconds: 40000,
            plays: 2,
          ),
        ],
        artists: {'甲': 80000, '乙': 60000},
        artistArtwork: {'甲': 'art/歌A', '乙': 'art/歌A'},
        days: {
          '2025-01-01': 30000,
          '2025-01-02': 20000,
          '2025-01-04': 50000,
        },
      );

      final rewind = ListeningRewind.compute(
        range: range,
        summary: summary,
        previousMilliseconds: 80000,
        newArtistNames: {'乙'},
        replay: ListeningReplay(track('歌A', '甲、乙', '专辑A'), range.start, 3),
      );

      expect(rewind.isEmpty, isFalse);
      expect(rewind.topArtists.map((e) => e.key), ['甲', '乙']);
      expect(rewind.topArtistShare, 80);
      expect(rewind.topAlbums.map((e) => e.album), ['专辑A', '专辑B']);
      expect(rewind.newArtists, ['乙']);
      expect(rewind.activeDays, 3);
      expect(rewind.longestStreak, 2);
      expect(rewind.peakDay, DateTime(2025, 1, 4));
      expect(rewind.peakDayMilliseconds, 50000);
      expect(rewind.favoriteWeekday, DateTime.saturday);
      expect(rewind.changePercent, 25);
      expect(rewind.replay?.plays, 3);
      expect(rewind.minutes, 2);
    });

    test('无历史新艺人数据时不做新发现，重复不足 3 次忽略单曲循环', () {
      final range = ListeningRewindRange.of(
        ListeningRewindPeriod.year,
        DateTime(2026, 12, 31),
        year: 2025,
      );
      final summary = ListeningSummary(
        milliseconds: 60000,
        plays: 1,
        tracks: [
          ListeningTrackTotal(
            track: track('歌A', '甲', '专辑A'),
            milliseconds: 60000,
            plays: 1,
          ),
        ],
        artists: {'甲': 60000},
        artistArtwork: const {},
        days: const {'2025-05-01': 60000},
      );
      final rewind = ListeningRewind.compute(
        range: range,
        summary: summary,
        previousMilliseconds: 0,
        newArtistNames: null,
        replay: ListeningReplay(track('歌A', '甲', '专辑A'), range.start, 2),
      );
      expect(rewind.newArtists, isEmpty);
      expect(rewind.replay, isNull);
      expect(rewind.changePercent, isNull);
      expect(rewind.activeDayShare, 0);
    });

    test('低于 1 分钟或 0 次播放视为空回顾', () {
      final summary = ListeningSummary(
        milliseconds: listeningRewindMinimumMilliseconds - 1,
        plays: 1,
        tracks: const [],
        artists: const {},
        artistArtwork: const {},
        days: const {},
      );
      final rewind = ListeningRewind.compute(
        range: ListeningRewindRange.of(
          ListeningRewindPeriod.weeks,
          DateTime(2026, 6, 15),
        ),
        summary: summary,
        previousMilliseconds: 0,
      );
      expect(rewind.isEmpty, isTrue);
    });
  });

  group('ListeningRewindSource 数据库聚合', () {
    late Directory tmpDir;
    late ListenStatsDb db;
    late ListeningRewindSource source;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      installFakeSecureStorage();
      final client = KugouApiClient();
      await client.clearCookies();
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      tmpDir = await Directory.systemTemp.createTemp('rewind_source_test');
      db = ListenStatsDb(
        dbPath: '${tmpDir.path}${Platform.pathSeparator}listen_stats.db',
      );
      source = ListeningRewindSource(db);
    });

    tearDown(() async {
      await db.close();
      uninstallFakeSecureStorage();
      try {
        await tmpDir.delete(recursive: true);
      } catch (_) {}
    });

    test('年度聚合：有效播放口径、历史艺人、月度艺人、陪伴艺人与第一首歌', () async {
      int at(int month, int day) =>
          DateTime(2025, month, day, 12).millisecondsSinceEpoch;

      // 2024 年历史：老艺人甲已出现
      await db.insertRecord(
        songId: 'old',
        title: '旧歌',
        artist: '甲',
        album: '旧专辑',
        playedMs: 120000,
        playedAt: DateTime(2024, 6, 1, 12).millisecondsSinceEpoch,
        valid: true,
      );

      // 2025 年：甲 1/2 与 3/3，新人乙 1/2 与 2/2，含一首合唱
      await db.insertRecord(
        songId: 'a1',
        title: '晴天',
        artist: '甲',
        album: '叶惠美',
        artworkUri: 'art/sunny',
        playedMs: 180000,
        playedAt: at(1, 2),
        valid: true,
      );
      await db.insertRecord(
        songId: 'a1',
        title: '晴天',
        artist: '甲',
        album: '叶惠美',
        artworkUri: 'art/sunny',
        playedMs: 180000,
        playedAt: at(1, 2),
        valid: true,
      );
      await db.insertRecord(
        songId: 'a1',
        title: '晴天',
        artist: '甲',
        album: '叶惠美',
        artworkUri: 'art/sunny',
        playedMs: 180000,
        playedAt: at(1, 2),
        valid: true,
      );
      await db.insertRecord(
        songId: 'ra',
        title: '稻香',
        artist: '甲',
        album: '魔杰座',
        playedMs: 120000,
        playedAt: at(3, 3),
        valid: true,
      );
      await db.insertRecord(
        songId: 'b1',
        title: '新人曲',
        artist: '乙',
        album: '新专辑',
        playedMs: 240000,
        playedAt: at(1, 2),
        valid: true,
      );
      await db.insertRecord(
        songId: 'c1',
        title: '合唱',
        artist: '甲、乙',
        album: '新专辑',
        playedMs: 60000,
        playedAt: at(2, 2),
        valid: true,
      );
      // 无效播放不计入
      await db.insertRecord(
        songId: 'bad',
        title: '短播放',
        artist: '丙',
        playedMs: 1000,
        playedAt: at(5, 1),
        valid: false,
      );

      // 2024 年有效记录 + 2025 年有效记录
      expect(await source.availableYears(), [2025, 2024]);

      final rewind = await source.read(
        period: ListeningRewindPeriod.year,
        year: 2025,
        now: DateTime(2026, 1, 10),
      );

      expect(rewind.summary.milliseconds, 960000);
      expect(rewind.summary.plays, 6);
      expect(rewind.minutes, 16);
      expect(rewind.activeDays, 3);
      expect(rewind.topArtists.first.key, '甲');
      expect(rewind.topArtists.first.value, 720000);
      expect(rewind.newArtists, ['乙']);
      expect(rewind.summary.tracks.first.track.title, '晴天');
      expect(
        rewind.summary.tracks
            .firstWhere((t) => t.track.title == '新人曲')
            .track
            .artwork,
        isNull,
      );
      expect(
        rewind.summary.tracks
            .firstWhere((t) => t.track.title == '晴天')
            .track
            .artwork,
        'art/sunny',
      );
      expect(
        rewind.summary.tracks
            .firstWhere((t) => t.track.title == '晴天')
            .track
            .songId,
        'a1',
      );
      expect(rewind.topAlbums.first.album, '叶惠美');
      // 晴天 1/2 单日循环 3 次，达到「单曲循环」展示门槛
      expect(rewind.replay?.track.title, '晴天');
      expect(rewind.replay?.day, DateTime(2025, 1, 2));
      expect(rewind.replay?.plays, 3);

      final year = rewind.year!;
      expect(year.firstPlay?.track.title, '晴天');
      expect(year.firstPlay?.day, DateTime(2025, 1, 2));
      expect(year.monthlyTopArtists[1], '甲');
      // 2 月甲/乙合唱时长打平，按名字排序取「乙」
      expect(year.monthlyTopArtists[2], '乙');
      expect(year.monthlyTopArtists[3], '甲');
      // 甲出现 3 天，乙出现 2 天
      expect(year.loyalArtist, '甲');
      expect(year.loyalArtistDays, 3);
    });

    test('滚动窗口不返回自然年专属洞察，周窗口只计入近 28 天', () async {
      final now = DateTime(2026, 6, 15, 12);
      await db.insertRecord(
        songId: 'in',
        title: '近曲',
        artist: '甲',
        playedMs: 60000,
        playedAt: DateTime(2026, 6, 10, 12).millisecondsSinceEpoch,
        valid: true,
      );
      await db.insertRecord(
        songId: 'out',
        title: '远曲',
        artist: '甲',
        playedMs: 60000,
        playedAt: DateTime(2026, 4, 1, 12).millisecondsSinceEpoch,
        valid: true,
      );

      final weeks = await source.read(
        period: ListeningRewindPeriod.weeks,
        now: now,
      );
      expect(weeks.summary.plays, 1);
      expect(weeks.summary.tracks.single.track.title, '近曲');
      expect(weeks.year, isNull);

      final quarter = await source.read(
        period: ListeningRewindPeriod.quarter,
        now: now,
      );
      expect(quarter.summary.plays, 2);
      expect(quarter.year, isNull);
    });

    test('账号隔离：数据只统计当前登录账号', () async {
      final client = KugouApiClient();
      await client.setLoginCookies('t', 'u1');
      await db.insertRecord(
        title: 'u1 的歌',
        artist: '甲',
        playedMs: 60000,
        playedAt: DateTime(2025, 3, 1, 12).millisecondsSinceEpoch,
        valid: true,
      );
      await client.setLoginCookies('t', 'u2');
      expect(await source.availableYears(), isEmpty);
      final u2 = await source.read(
        period: ListeningRewindPeriod.year,
        year: 2025,
        now: DateTime(2026, 1, 1),
      );
      expect(u2.isEmpty, isTrue);

      await db.insertRecord(
        title: 'u2 的歌',
        artist: '乙',
        playedMs: 120000,
        playedAt: DateTime(2025, 4, 1, 12).millisecondsSinceEpoch,
        valid: true,
      );
      final u2After = await source.read(
        period: ListeningRewindPeriod.year,
        year: 2025,
        now: DateTime(2026, 1, 1),
      );
      expect(u2After.summary.plays, 1);
      expect(u2After.summary.tracks.single.track.title, 'u2 的歌');

      await client.setLoginCookies('t', 'u1');
      final u1 = await source.read(
        period: ListeningRewindPeriod.year,
        year: 2025,
        now: DateTime(2026, 1, 1),
      );
      expect(u1.summary.tracks.single.track.title, 'u1 的歌');
    });

    test('未知歌手不进入年度新发现、月度艺人与陪伴艺人', () async {
      final now = DateTime(2026, 1, 1);
      await db.insertRecord(
        title: '旧歌',
        artist: '未知歌手',
        playedMs: 60000,
        playedAt: DateTime(2024, 6, 1, 12).millisecondsSinceEpoch,
        valid: true,
      );
      await db.insertRecord(
        title: '新歌',
        artist: '未知歌手',
        playedMs: 120000,
        playedAt: DateTime(2025, 3, 2, 12).millisecondsSinceEpoch,
        valid: true,
      );
      await db.insertRecord(
        title: '已知歌',
        artist: '已知',
        playedMs: 120000,
        playedAt: DateTime(2025, 3, 3, 12).millisecondsSinceEpoch,
        valid: true,
      );
      final rewind = await source.read(
        period: ListeningRewindPeriod.year,
        year: 2025,
        now: now,
      );
      final details = rewind.year!;
      expect(rewind.newArtists, isNot(contains('未知歌手')));
      expect(rewind.newArtists, contains('已知'));
      final monthlyArtists = details.monthlyTopArtists.values;
      expect(monthlyArtists, isNot(contains('未知歌手')));
      expect(details.loyalArtist, isNot('未知歌手'));
    });
  });
}