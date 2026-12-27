import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/services/cache/offline_cache_policy.dart';
import 'package:kupod_musicdisk/core/services/cache/offline_cache_store.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/services/kugou_api/kugou_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory tempDirectory;
  late Directory dataDirectory;
  late OfflineCacheStore store;

  Future<void> writeFullPartial(
    OfflineCacheStore target,
    String songId,
    String quality,
    List<int> bytes, {
    Song? song,
    String? upstreamUrl,
  }) async {
    await target.ensurePartial(
      songId,
      quality,
      songJson: song == null ? null : jsonEncode(song.toJson()),
      upstreamUrl: upstreamUrl,
    );
    final handle = await target.openPartForWrite(songId, quality);
    await handle.setPosition(0);
    await handle.writeFrom(bytes);
    await handle.flush();
    await target.recordRange(
      songId,
      quality,
      start: 0,
      end: bytes.length,
      totalBytes: bytes.length,
    );
  }

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('offline_cache_tmp');
    dataDirectory = await Directory.systemTemp.createTemp('offline_cache_data');
    store = OfflineCacheStore(
      databasePath: '${dataDirectory.path}${Platform.pathSeparator}offline_cache.db',
      cacheDirectoryPath: dataDirectory.path,
      tempCacheDirectoryPath: tempDirectory.path,
    );
    await store.initialize();
  });

  tearDown(() async {
    await store.close();
    for (final dir in <Directory>[tempDirectory, dataDirectory]) {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // Windows may briefly hold SQLite sidecar files after close.
      }
    }
  });

  test('decimal slider stops and 1/4 temp cache cap follow policy', () {
    final stops128 = buildOfflineCacheLimitStops(128 * kDecimalGB);
    expect(stops128.first, 100 * kDecimalMB);
    expect(stops128[8], 900 * kDecimalMB);
    expect(stops128[9], 1 * kDecimalGB);
    expect(stops128[stops128.length - 2], 32 * kDecimalGB);
    expect(stops128.last, 0);

    expect(effectiveTempSongCacheLimitBytes(200 * kDecimalMB), 50 * kDecimalMB);
    expect(effectiveTempSongCacheLimitBytes(8 * kDecimalGB), 2 * kDecimalGB);
    expect(effectiveTempSongCacheLimitBytes(32 * kDecimalGB), 4 * kDecimalGB);
    expect(effectiveTempSongCacheLimitBytes(0), 4 * kDecimalGB);
  });

  test('sizes are formatted with decimal units and carry over', () {
    expect(formatDecimalBytes(0), '0 MB');
    expect(formatDecimalBytes(999), '999 B');
    expect(formatDecimalBytes(1000), '1 KB');
    expect(formatDecimalBytes(999960), '1 MB');
    expect(formatDecimalBytes(1048576), '1 MB');
    expect(formatDecimalBytes(31500000), '31.5 MB');
    expect(formatDecimalBytes(99960000), '100 MB');
    expect(formatDecimalBytes(999600000), '1 GB');
    expect(formatDecimalBytes(1250000000), '1.25 GB');
    expect(formatDecimalBytes(10010000000), '10 GB');
    expect(formatDecimalBytes(100 * kDecimalGB), '100 GB');
  });

  test('merges written intervals and promotes into data directory', () async {
    await store.ensurePartial('song-a', '320');
    final handle = await store.openPartForWrite('song-a', '320');
    await handle.setPosition(0);
    await handle.writeFrom(<int>[1, 2, 3]);
    await handle.flush();
    await store.recordRange('song-a', '320', start: 0, end: 3, totalBytes: 6);

    await handle.setPosition(3);
    await handle.writeFrom(<int>[4, 5, 6]);
    await handle.flush();
    await store.recordRange('song-a', '320', start: 3, end: 6, totalBytes: 6);

    expect(await store.promoteIfComplete('song-a', '320'), isTrue);
    final entry = await store.getEntry('song-a', '320', touch: false);
    expect(entry?.isComplete, isTrue);
    expect(entry!.filePath.startsWith(dataDirectory.path), isTrue);
    expect(
      entry.ranges.map((range) => <int>[range.start, range.end]).toList(),
      <List<int>>[
        <int>[0, 6],
      ],
    );
    final path = await store.findCompleteAudioPath('song-a', '320');
    expect(path, isNotNull);
    expect(await File(path!).readAsBytes(), <int>[1, 2, 3, 4, 5, 6]);
  });

  test(
    'lower quality stays ephemeral in temp dir when higher quality exists',
    () async {
      await writeFullPartial(store, 'song-q', 'flac', <int>[1, 2, 3, 4]);
      expect(await store.promoteIfComplete('song-q', 'flac'), isTrue);

      await writeFullPartial(store, 'song-q', '320', <int>[9, 8]);
      expect(await store.promoteIfComplete('song-q', '320'), isFalse);

      final highEntry = await store.getEntry('song-q', 'flac', touch: false);
      final lowEntry = await store.getEntry('song-q', '320', touch: false);
      expect(highEntry?.isComplete, isTrue);
      expect(highEntry!.filePath.startsWith(dataDirectory.path), isTrue);
      expect(lowEntry?.isEphemeral, isTrue);
      expect(lowEntry!.filePath.startsWith(tempDirectory.path), isTrue);

      // Playing the lower quality still finds the ephemeral file.
      expect(await store.findCompleteAudioPath('song-q', '320'), lowEntry.filePath);
    },
  );

  test(
    'higher quality replaces older lower finalized entry once promoted',
    () async {
      await writeFullPartial(store, 'song-up', '320', <int>[1, 2]);
      expect(await store.promoteIfComplete('song-up', '320'), isTrue);

      await writeFullPartial(store, 'song-up', 'high', <int>[1, 2, 3, 4, 5]);
      expect(await store.promoteIfComplete('song-up', 'high'), isTrue);

      expect(await store.getEntry('song-up', '320', touch: false), isNull);
      final highEntry = await store.getEntry('song-up', 'high', touch: false);
      expect(highEntry?.isComplete, isTrue);
    },
  );

  test('LRU data eviction removes oldest song and protects active song', () async {
    await store.configureDataLimit(10);

    await writeFullPartial(store, 'song-old', '320', <int>[1, 2, 3, 4, 5]);
    await store.promoteIfComplete('song-old', '320');
    await Future<void>.delayed(const Duration(milliseconds: 10));

    await store.markActive('song-active', '320');
    await writeFullPartial(store, 'song-active', '320', <int>[1, 2, 3, 4, 5]);
    await store.promoteIfComplete('song-active', '320');
    await Future<void>.delayed(const Duration(milliseconds: 10));

    await writeFullPartial(store, 'song-new', '320', <int>[1, 2, 3, 4, 5]);
    await store.promoteIfComplete('song-new', '320');

    expect(await store.getEntry('song-old', '320', touch: false), isNull);
    expect(await store.getEntry('song-active', '320', touch: false), isNotNull);
    expect(await store.getEntry('song-new', '320', touch: false), isNotNull);
    await store.releaseSong('song-active');
  });

  test(
    'persists and restores LRC, KRC, translation, and romanization',
    () async {
      const lyric = KugouLyric(
        content: 'raw',
        decodedContent: 'lrc',
        decodedKrcContent: 'krc',
        translatedContent: 'translation',
        romaContent: 'romanized',
      );
      await store.storeLyric('song-b', lyric);

      final restored = await store.restoreLyric('song-b');
      expect(restored?.content, 'raw');
      expect(restored?.decodedContent, 'lrc');
      expect(restored?.decodedKrcContent, 'krc');
      expect(restored?.translatedContent, 'translation');
      expect(restored?.romaContent, 'romanized');

      // Lyric stays in temp cache until audio is promoted.
      var stats = await store.getStats();
      expect(stats.lyricBytes, 0);
      expect(stats.tempCacheBytes, greaterThan(0));

      await writeFullPartial(store, 'song-b', '320', <int>[1, 2, 3]);
      expect(await store.promoteIfComplete('song-b', '320'), isTrue);

      stats = await store.getStats();
      expect(stats.lyricBytes, greaterThan(0));
      expect(await store.restoreLyric('song-b'), isNotNull);
    },
  );

  test('active partial audio survives an over-limit cleanup pass', () async {
    await store.markActive('song-c', '128');
    final handle = await store.openPartForWrite('song-c', '128');
    await handle.setPosition(0);
    await handle.writeFrom(<int>[9, 8, 7]);
    await handle.flush();
    await store.recordRange('song-c', '128', start: 0, end: 3, totalBytes: 10);

    await store.enforcePartialCacheLimit(maxBytes: 0);
    final entry = await store.getEntry('song-c', '128', touch: false);
    expect(entry, isNotNull);
    expect(await File(entry!.partPath).exists(), isTrue);
    await store.releaseSong('song-c');
  });

  test('concurrent first access shares one database open', () async {
    final path = '${dataDirectory.path}${Platform.pathSeparator}race.db';
    final racingStore = OfflineCacheStore(
      databasePath: path,
      cacheDirectoryPath: dataDirectory.path,
      tempCacheDirectoryPath: tempDirectory.path,
    );

    final entries = await Future.wait(
      List<Future<OfflineAudioCacheEntry?>>.generate(
        8,
        (_) => racingStore.getEntry('song-race', '320'),
      ),
    );

    expect(entries, everyElement(isNull));
    await racingStore.close();
  });

  test('reads stored loudness back and ignores placeholder values', () async {
    Song song(String id, double lufs) => Song(
      id: id,
      title: 'Cached song',
      artist: 'Artist',
      album: 'Album',
      duration: Duration.zero,
      isOnline: true,
      loudnessLufs: lufs,
      loudnessPeakDb: -0.5,
    );
    for (final s in [song('loud', -8.2), song('placeholder', 0)]) {
      await writeFullPartial(store, s.id, '320', <int>[1, 2], song: s);
      expect(await store.promoteIfComplete(s.id, '320'), isTrue);
    }

    // 首選音質不存在時改用其他音質，響度仍要跟著該檔案回來。
    for (final quality in ['320', 'flac']) {
      final loud = await store.findCompleteAudioSource('loud', quality);
      expect(loud?.quality, '320');
      expect(loud?.loudnessLufs, -8.2);
      expect(loud?.loudnessPeakDb, -0.5);
    }
    final placeholder = await store.findCompleteAudioSource(
      'placeholder',
      '320',
    );
    expect(placeholder, isNotNull);
    expect(placeholder?.loudnessLufs, isNull);
    expect(placeholder?.loudnessPeakDb, isNull);
  });

  group('整曲響度重算', () {
    Song song(String id, {double? lufs}) => Song(
      id: id,
      title: 'Cached song',
      artist: 'Artist',
      album: 'Album',
      duration: Duration.zero,
      isOnline: true,
      loudnessLufs: lufs,
    );
    final measuredPaths = <String>[];

    Future<void> cache(Song s) async {
      await writeFullPartial(store, s.id, '320', <int>[1, 2], song: s);
      expect(await store.promoteIfComplete(s.id, '320'), isTrue);
      await store.loudnessIdle;
    }

    setUp(() {
      measuredPaths.clear();
      store.runsWithoutSchedule = true;
      store.loudnessMeasurer = (path) async {
        measuredPaths.add(path);
        return (lufs: -9.5, peakDb: -0.2);
      };
    });

    test('快取完成後重算並存入資料庫，重開後仍在', () async {
      await cache(song('unknown'));
      final entry = await store.getEntry('unknown', '320', touch: false);
      expect(measuredPaths, <String>[entry!.filePath]);

      await store.close();
      final source = await store.findCompleteAudioSource('unknown', '320');
      expect(source?.loudnessLufs, -9.5);
      expect(source?.loudnessPeakDb, -0.2);
      await store.loudnessIdle;
      expect(measuredPaths, hasLength(1));
    });

    test('伺服器有給響度時不重算', () async {
      await cache(song('server', lufs: -8.2));
      expect(measuredPaths, isEmpty);
      final source = await store.findCompleteAudioSource('server', '320');
      expect(source?.loudnessLufs, -8.2);
    });

    test('之前就已快取的歌在播放時補算，解碼失敗不反覆重試', () async {
      final measure = store.loudnessMeasurer;
      store.loudnessMeasurer = null;
      await cache(song('old'));
      await cache(song('broken'));

      store.loudnessMeasurer = measure;
      final before = await store.findCompleteAudioSource('old', '320');
      expect(before?.loudnessLufs, isNull);
      await store.loudnessIdle;
      final after = await store.findCompleteAudioSource('old', '320');
      expect(after?.loudnessLufs, -9.5);

      var attempts = 0;
      store.loudnessMeasurer = (_) async {
        attempts++;
        return null;
      };
      for (var i = 0; i < 3; i++) {
        final source = await store.findCompleteAudioSource('broken', '320');
        expect(source?.loudnessLufs, isNull);
        await store.loudnessIdle;
      }
      expect(attempts, 1);
    });

    test('升級舊版資料庫時保留既有快取', () async {
      await cache(song('server', lufs: -8.2));
      await store.close();
      final db = await databaseFactoryFfi.openDatabase(
        '${dataDirectory.path}${Platform.pathSeparator}offline_cache.db',
      );
      await db.execute(
        'ALTER TABLE offline_audio_cache DROP COLUMN measured_lufs',
      );
      await db.execute(
        'ALTER TABLE offline_audio_cache DROP COLUMN measured_peak_db',
      );
      await db.execute('DROP TABLE local_loudness');
      await db.setVersion(3);
      await db.close();

      final source = await store.findCompleteAudioSource('server', '320');
      expect(source?.loudnessLufs, -8.2);
      await cache(song('new'));
      final added = await store.findCompleteAudioSource('new', '320');
      expect(added?.loudnessLufs, -9.5);
    });

    test('裝回舊版後版本號變小、欄位仍在：重跑升級不報錯且保留快取', () async {
      await cache(song('server', lufs: -8.2));
      await store.close();
      final path =
          '${dataDirectory.path}${Platform.pathSeparator}offline_cache.db';
      for (final oldVersion in <int>[1, 2, 3, 4]) {
        final db = await databaseFactoryFfi.openDatabase(path);
        await db.setVersion(oldVersion);
        await db.close();

        final source = await store.findCompleteAudioSource('server', '320');
        expect(source?.loudnessLufs, -8.2, reason: '由第 $oldVersion 版升級');
        await store.close();
      }
    });

    group('充電排程', () {
      setUp(() => store.runsWithoutSchedule = false);

      Future<File> localFile(String name) async {
        final file = File('${tempDirectory.path}${Platform.pathSeparator}$name');
        await file.writeAsBytes(<int>[1, 2, 3]);
        return file;
      }

      test('固化後不立即計算；充電且閒置時才算，非固化的不算', () async {
        await cache(song('final'));
        await writeFullPartial(store, 'temp', '320', <int>[1, 2]);
        await store.findCompleteAudioSource('final', '320');
        await store.loudnessIdle;
        expect(measuredPaths, isEmpty);

        await store.runMaintenance(idle: true);
        final entry = await store.getEntry('final', '320', touch: false);
        expect(measuredPaths, <String>[entry!.filePath]);
        final source = await store.findCompleteAudioSource('final', '320');
        expect(source?.loudnessLufs, -9.5);
      });

      test('只充電沒閒置：等滿 1 天才計算', () async {
        await cache(song('final'));
        final file = await localFile('中文 歌.mp3');
        final songs = {'local': file.path};
        store.localSongsLoader = () async => songs;
        final now = DateTime.now();
        await store.syncLocalSongs(songs, now: now);

        await store.runMaintenance(
          idle: false,
          now: now.add(const Duration(hours: 23)),
        );
        expect(measuredPaths, isEmpty);
        await store.runMaintenance(
          idle: false,
          now: now.add(const Duration(hours: 25)),
        );
        expect(measuredPaths, hasLength(2));
      });

      test('本地歌算一次就沿用，換檔重算，移出曲庫就清掉', () async {
        final file = await localFile('中文 歌.mp3');
        // 播放器與曲庫可能給編碼過的 file:// 位址。
        final songs = {'local': Uri.file(file.path).toString()};
        store.localSongsLoader = () async => songs;
        expect(await store.findLocalLoudness('local'), isNull);
        await store.runMaintenance(idle: true);
        await store.runMaintenance(idle: true);
        expect(measuredPaths, hasLength(1));
        expect((await store.findLocalLoudness('local'))?.lufs, -9.5);

        await file.writeAsBytes(<int>[1, 2, 3, 4]);
        expect(await store.findLocalLoudness('local'), isNull);
        await store.runMaintenance(idle: true);
        expect(measuredPaths, hasLength(2));
        expect((await store.findLocalLoudness('local'))?.lufs, -9.5);

        await store.syncLocalSongs(const {});
        expect(await store.findLocalLoudness('local'), isNull);
      });

      test('系統媒體庫位址以查詢到的簽章判斷是否換檔', () async {
        const uri = 'content://media/external/audio/media/1';
        var signature = 'a';
        store.contentSignature = (_) async => signature;
        store.localSongsLoader = () async => {'local': uri};
        await store.runMaintenance(idle: true);
        expect(measuredPaths, [uri]);
        expect((await store.findLocalLoudness('local'))?.lufs, -9.5);
        signature = 'b';
        expect(await store.findLocalLoudness('local'), isNull);
      });

      test('中途叫停：保留已算完的，被打斷的歌下次再算', () async {
        final songs = {
          for (final n in ['a', 'b']) n: (await localFile('$n.mp3')).path,
        };
        store.localSongsLoader = () async => songs;
        var calls = 0;
        store.loudnessMeasurer = (_) async {
          if (++calls == 1) return (lufs: -9.5, peakDb: null);
          store.stopMaintenance();
          return null;
        };
        await store.runMaintenance(idle: true);
        expect((await store.findLocalLoudness('a'))?.lufs, -9.5);
        expect(await store.findLocalLoudness('b'), isNull);

        store.loudnessMeasurer = (_) async {
          calls++;
          return (lufs: -12.0, peakDb: null);
        };
        await store.runMaintenance(idle: true);
        expect(calls, 3);
        expect((await store.findLocalLoudness('b'))?.lufs, -12);
      });

      test('無法解碼的檔案不反覆重試', () async {
        final file = await localFile('broken.mp3');
        store.localSongsLoader = () async => {'broken': file.path};
        var calls = 0;
        store.loudnessMeasurer = (_) async {
          calls++;
          return null;
        };
        await store.runMaintenance(idle: true);
        await store.runMaintenance(idle: true);
        expect(calls, 1);
        expect(await store.findLocalLoudness('broken'), isNull);
      });

      test('非固化歌曲：過期 7 天遇閒置才清，再逾期 7 天充電即清', () async {
        final now = DateTime.now();
        DateTime day(int n) => now.add(Duration(days: n));
        Future<bool> exists() async =>
            await store.getEntry('temp', '128', touch: false) != null;
        await writeFullPartial(store, 'temp', '128', <int>[1, 2]);
        await store.runMaintenance(idle: true, now: day(6));
        expect(await exists(), isTrue);
        await store.runMaintenance(idle: false, now: day(13));
        expect(await exists(), isTrue);
        await store.runMaintenance(idle: false, now: day(15));
        expect(await exists(), isFalse);

        await writeFullPartial(store, 'temp', '128', <int>[1, 2]);
        await store.runMaintenance(idle: true, now: day(8));
        expect(await exists(), isFalse);
      });
    });
  });

  test(
    'uses the source extension and removes a corrupt complete cache',
    () async {
      final song = Song(
        id: 'song-d',
        title: 'Cached song',
        artist: 'Artist',
        album: 'Album',
        duration: Duration.zero,
        isOnline: true,
      );
      await writeFullPartial(
        store,
        song.id,
        '320',
        <int>[1, 2, 3],
        song: song,
        upstreamUrl: 'https://cdn.example/audio.m4a?signature=temporary',
      );
      expect(await store.promoteIfComplete(song.id, '320'), isTrue);

      final entry = await store.getEntry(song.id, '320', touch: false);
      expect(entry!.filePath, endsWith('.m4a'));
      expect(await store.findCompleteAudioSource(song.id, 'flac'), (
        path: entry.filePath,
        quality: '320',
        loudnessLufs: null,
        loudnessPeakDb: null,
      ));
      expect((await store.listCachedSongs()).single.id, song.id);
      await File(entry.filePath).writeAsBytes(<int>[1]);

      expect(await store.findCompleteAudioPath(song.id, '320'), isNull);
      expect(await store.getEntry(song.id, '320', touch: false), isNull);
    },
  );

  test(
    'purges expired (>7d) non-finalized song data only while charging',
    () async {
      final oldTime = DateTime.now().subtract(const Duration(days: 8));
      final freshTime = DateTime.now().subtract(const Duration(days: 2));

      await writeFullPartial(store, 'song-expired', '128', <int>[1, 2]);
      await store.storeLyric(
        'song-expired',
        const KugouLyric(content: 'old-lyric'),
      );
      final db = await databaseFactory.openDatabase(
        '${dataDirectory.path}${Platform.pathSeparator}offline_cache.db',
      );
      await db.update(
        'offline_audio_cache',
        <String, Object?>{'last_played_at': oldTime.millisecondsSinceEpoch},
        where: 'song_id = ?',
        whereArgs: const <Object?>['song-expired'],
      );
      await db.update(
        'offline_cache_assets',
        <String, Object?>{'updated_at': oldTime.millisecondsSinceEpoch},
        where: 'song_id = ?',
        whereArgs: const <Object?>['song-expired'],
      );

      await writeFullPartial(store, 'song-fresh', '128', <int>[3, 4]);
      await db.update(
        'offline_audio_cache',
        <String, Object?>{'last_played_at': freshTime.millisecondsSinceEpoch},
        where: 'song_id = ?',
        whereArgs: const <Object?>['song-fresh'],
      );

      // Not charging -> nothing purged.
      expect(await store.purgeExpiredTempCache(isCharging: false), 0);
      expect(await store.getEntry('song-expired', '128', touch: false), isNotNull);

      // Charging -> expired song audio + lyric purged; fresh song kept.
      expect(await store.purgeExpiredTempCache(isCharging: true), 2);
      expect(await store.getEntry('song-expired', '128', touch: false), isNull);
      expect(await store.restoreLyric('song-expired'), isNull);
      expect(await store.getEntry('song-fresh', '128', touch: false), isNotNull);
    },
  );
}
