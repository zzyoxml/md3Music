import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm, databaseFactory;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show Database, OpenDatabaseOptions;

import '../../../data/db/listen_stats_db.dart' show ensureDbFactory;
import '../../../data/models/song.dart';
import '../../../services/kugou_api/kugou_models.dart';
import '../loudness_measurement.dart';
import 'offline_cache_policy.dart';

/// Legacy constant kept for API compatibility with existing callers/tests.
const int kOfflinePartialCacheLimitBytes = kMaxTempSongCacheBytes;

@immutable
class CacheByteRange {
  const CacheByteRange(this.start, this.end);

  final int start;
  final int end;

  int get length => end - start;
}

@immutable
class OfflineAudioCacheEntry {
  const OfflineAudioCacheEntry({
    required this.songId,
    required this.quality,
    required this.filePath,
    required this.partPath,
    required this.fileSize,
    required this.totalBytes,
    required this.ranges,
    required this.lastPlayedAt,
    required this.songJson,
    required this.upstreamUrl,
    required this.state,
    this.measuredLufs,
    this.measuredPeakDb,
  });

  final String songId;
  final String quality;
  final String filePath;
  final String partPath;
  final int fileSize;
  final int? totalBytes;
  final List<CacheByteRange> ranges;
  final int lastPlayedAt;
  final String? songJson;
  final String? upstreamUrl;

  /// 完整快取後由整首歌重算的響度，與 [songJson] 內的伺服器值分開保存。
  final double? measuredLufs;
  final double? measuredPeakDb;

  /// One of: `'partial'`, `'ephemeral'`, `'complete'`.
  final String state;

  /// True when finalized into persistent data storage.
  bool get isComplete => state == 'complete';

  /// True when a lower-quality full file is kept in temporary cache.
  bool get isEphemeral => state == 'ephemeral';

  /// True when the full byte range is available on disk (either finalized or ephemeral).
  bool get isFullOnDisk => isComplete || isEphemeral;

  bool covers(int start, int end) =>
      ranges.any((range) => range.start <= start && range.end >= end);
}

@immutable
class OfflineCacheStats {
  const OfflineCacheStats({
    required this.completeAudioBytes,
    required this.tempCacheBytes,
    required this.artworkBytes,
    required this.lyricBytes,
    required this.completeSongCount,
    required this.tempEntryCount,
    required this.dataLimitBytes,
    required this.tempLimitBytes,
  });

  final int completeAudioBytes;
  final int tempCacheBytes;
  final int artworkBytes;
  final int lyricBytes;
  final int completeSongCount;
  final int tempEntryCount;
  final int dataLimitBytes;
  final int tempLimitBytes;

  int get totalDataBytes => completeAudioBytes + artworkBytes + lyricBytes;
}

@immutable
class OfflineCachedSongSummary {
  const OfflineCachedSongSummary({
    required this.songId,
    required this.song,
    required this.quality,
    required this.completeAudioBytes,
    required this.artworkBytes,
    required this.lyricBytes,
    required this.tempCacheBytes,
    required this.lastPlayedAt,
    required this.hasComplete,
    required this.isActive,
  });

  final String songId;
  final Song? song;
  final String quality;
  final int completeAudioBytes;
  final int artworkBytes;
  final int lyricBytes;
  final int tempCacheBytes;
  final int lastPlayedAt;
  final bool hasComplete;
  final bool isActive;

  int get totalDataBytes => completeAudioBytes + artworkBytes + lyricBytes;
}

class OfflineCacheStore {
  OfflineCacheStore({
    String? databasePath,
    String? cacheDirectoryPath,
    String? tempCacheDirectoryPath,
    int? initialDataLimitBytes,
  }) : _databasePathOverride = databasePath,
       _dataDirectoryPathOverride = cacheDirectoryPath,
       _tempCacheDirectoryPathOverride =
           tempCacheDirectoryPath ?? cacheDirectoryPath,
       _dataLimitBytes =
           initialDataLimitBytes ?? kDefaultOfflineDataLimitBytes;

  static final OfflineCacheStore instance = OfflineCacheStore();

  final String? _databasePathOverride;
  final String? _dataDirectoryPathOverride;
  final String? _tempCacheDirectoryPathOverride;
  final Set<String> _activeKeys = <String>{};
  final Map<String, Set<String>> _activeKeysBySong = <String, Set<String>>{};
  final Set<String> _pendingDeleteKeys = <String>{};
  final Map<String, Future<void>> _songLocks = <String, Future<void>>{};
  final Map<String, RandomAccessFile> _partHandles =
      <String, RandomAccessFile>{};
  int _dataLimitBytes;
  Future<bool> Function()? isChargingChecker;

  /// 沒有系統排程的平台（桌機）：啟動時清過期項目，快取完成就算響度。
  bool runsWithoutSchedule = false;

  /// 本地曲庫目前的歌曲：歌曲 ID → 檔案位置。
  Future<Map<String, String>> Function()? localSongsLoader;

  /// 讀取 `content://` 檔案的大小與修改時間，用來判斷檔案是否換過。
  Future<String?> Function(String uri)? contentSignature;

  Future<void>? _maintenance;
  bool _maintenanceStopped = false;

  /// 解碼整個檔案計算響度；未設定時不重算。
  Future<MeasuredLoudness?> Function(String path)? loudnessMeasurer;

  /// 已排隊或本次啟動內已失敗的項目，避免重複解碼。
  final Set<String> _loudnessQueued = <String>{};
  Future<void> _loudnessTail = Future<void>.value();
  Database? _database;
  Future<Database>? _openFuture;
  Future<void>? _initializeFuture;

  int get dataLimitBytes => _dataLimitBytes;

  int get tempCacheLimitBytes =>
      effectiveTempSongCacheLimitBytes(_dataLimitBytes);

  Future<void> initialize() {
    return _initializeFuture ??= _initialize();
  }

  Future<void> _initialize() async {
    if (kIsWeb) {
      throw UnsupportedError('Offline audio cache is not available on Web.');
    }
    await Directory(await cacheDirectoryPath()).create(recursive: true);
    await Directory(await tempCacheDirectoryPath()).create(recursive: true);
    await _open();
    await _backfillAssetSizes();
    await _deduplicateCompleteEntries();
    await _migrateLegacyCacheQuotaFiles();
    await reconcileTempCache();
    await enforceDataCacheLimit(maxBytes: _dataLimitBytes);
    await purgeExpiredTempCache(
      isCharging: runsWithoutSchedule ? true : null,
      retention: runsWithoutSchedule
          ? kTempSongCacheRetention
          : kTempSongCacheRetention + kTempSongCacheOverdue,
    );
  }

  /// Updates the finalized data limit (`0` = unlimited) and immediately enforces
  /// both finalized data and temporary cache (`min(4 GB, L / 4)`) limits.
  Future<void> configureDataLimit(int limitBytes) async {
    if (limitBytes < 0) {
      throw ArgumentError.value(limitBytes, 'limitBytes');
    }
    _dataLimitBytes = limitBytes;
    if (_database != null) {
      await enforceCacheLimits();
    }
  }

  /// Persistent data directory (`Application Support/offline_cache`).
  Future<String> cacheDirectoryPath() async {
    final override = _dataDirectoryPathOverride;
    if (override != null) return override;
    final support = await getApplicationSupportDirectory();
    return '${support.path}${Platform.pathSeparator}offline_cache';
  }

  /// Ephemeral temporary cache directory (`Application Support/offline_cache/temp`).
  /// Kept inside the persistent data directory so Android assigns the data
  /// quota label (`projid`) at creation time and same-partition `rename()`
  /// preserves it without double writes.
  Future<String> tempCacheDirectoryPath() async {
    final override = _tempCacheDirectoryPathOverride;
    if (override != null) return override;
    final dataDir = await cacheDirectoryPath();
    return '$dataDir${Platform.pathSeparator}temp';
  }

  Future<String> _databasePath() async {
    final override = _databasePathOverride;
    if (override != null) return override;
    final directory = await cacheDirectoryPath();
    return '$directory${Platform.pathSeparator}offline_cache.db';
  }

  Future<Database> _open() {
    final current = _database;
    if (current != null) return Future<Database>.value(current);
    return _openFuture ??= _openDatabase();
  }

  Future<Database> _openDatabase() async {
    try {
      await ensureDbFactory();
      final path = await _databasePath();
      await Directory(File(path).parent.path).create(recursive: true);
      final db = await databaseFactory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 5,
          onCreate: _createSchema,
          onUpgrade: _upgradeSchema,
        ),
      );
      _database = db;
      return db;
    } catch (_) {
      _openFuture = null;
      rethrow;
    }
  }

  Future<void> _createSchema(Database db, int version) async {
    await db.execute('''
      CREATE TABLE offline_audio_cache (
        song_id TEXT NOT NULL,
        quality TEXT NOT NULL,
        file_path TEXT NOT NULL,
        part_path TEXT NOT NULL,
        file_size INTEGER NOT NULL DEFAULT 0,
        total_bytes INTEGER,
        ranges_json TEXT NOT NULL DEFAULT '[]',
        last_played_at INTEGER NOT NULL,
        song_json TEXT,
        upstream_url TEXT,
        state TEXT NOT NULL,
        measured_lufs REAL,
        measured_peak_db REAL,
        PRIMARY KEY (song_id, quality)
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_offline_audio_state_lru '
      'ON offline_audio_cache(state, last_played_at)',
    );
    await db.execute('''
      CREATE TABLE offline_cache_assets (
        song_id TEXT NOT NULL,
        asset_type TEXT NOT NULL,
        file_path TEXT,
        data_json TEXT,
        file_size INTEGER NOT NULL DEFAULT 0,
        state TEXT NOT NULL DEFAULT 'ephemeral',
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (song_id, asset_type)
      )
    ''');
    await _createLocalLoudness(db);
  }

  /// lufs 為 null 表示待算，0 表示檔案無法解碼（換檔前不再重試）。
  Future<void> _createLocalLoudness(Database db) => db.execute('''
      CREATE TABLE IF NOT EXISTS local_loudness (
        song_id TEXT NOT NULL PRIMARY KEY,
        source_path TEXT NOT NULL,
        signature TEXT,
        lufs REAL,
        peak_db REAL,
        queued_at INTEGER NOT NULL
      )
    ''');

  /// 升級必須可重複執行：裝回舊版時 sqflite 只會把版本號改小，新欄位仍留著，
  /// 再裝新版就會重跑同一段升級。重複新增會讓整個資料庫打不開。
  Future<void> _addColumnIfMissing(
    Database db,
    String table,
    String column,
    String definition,
  ) async {
    final columns = await db.rawQuery('PRAGMA table_info($table)');
    if (columns.any((row) => row['name'] == column)) return;
    await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
  }

  Future<void> _upgradeSchema(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 2) {
      await _addColumnIfMissing(
        db,
        'offline_cache_assets',
        'file_size',
        'INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (oldVersion < 3) {
      await _addColumnIfMissing(
        db,
        'offline_cache_assets',
        'state',
        "TEXT NOT NULL DEFAULT 'ephemeral'",
      );
      await db.execute(
        "UPDATE offline_cache_assets SET state = 'complete' "
        "WHERE song_id IN ("
        "  SELECT song_id FROM offline_audio_cache WHERE state = 'complete'"
        ")",
      );
    }
    if (oldVersion < 4) {
      await _addColumnIfMissing(
        db,
        'offline_audio_cache',
        'measured_lufs',
        'REAL',
      );
      await _addColumnIfMissing(
        db,
        'offline_audio_cache',
        'measured_peak_db',
        'REAL',
      );
    }
    if (oldVersion < 5) await _createLocalLoudness(db);
  }

  Future<void> _backfillAssetSizes() async {
    final db = await _open();
    final rows = await db.query(
      'offline_cache_assets',
      columns: const <String>[
        'song_id',
        'asset_type',
        'file_path',
        'data_json',
      ],
      where: 'file_size = 0',
    );
    for (final row in rows) {
      final songId = row['song_id']! as String;
      final assetType = row['asset_type']! as String;
      int size = 0;
      if (assetType == 'artwork') {
        final path = row['file_path'] as String?;
        if (path != null) {
          final file = File(path);
          if (await file.exists()) {
            size = await file.length();
          }
        }
      } else {
        final raw = row['data_json'] as String?;
        if (raw != null) {
          size = utf8.encode(raw).length;
        }
      }
      if (size > 0) {
        await db.update(
          'offline_cache_assets',
          <String, Object?>{'file_size': size},
          where: 'song_id = ? AND asset_type = ?',
          whereArgs: <Object?>[songId, assetType],
        );
      }
    }
  }

  /// Ensures legacy DBs have at most one finalized (`complete`) quality per song.
  Future<void> _deduplicateCompleteEntries() async {
    final db = await _open();
    final rows = await db.query(
      'offline_audio_cache',
      where: 'state = ?',
      whereArgs: const <Object?>['complete'],
    );
    final bySong = <String, List<OfflineAudioCacheEntry>>{};
    for (final row in rows) {
      final entry = _entryFromRow(row);
      bySong.putIfAbsent(entry.songId, () => <OfflineAudioCacheEntry>[]).add(
        entry,
      );
    }
    for (final entries in bySong.values) {
      if (entries.length <= 1) continue;
      entries.sort((a, b) {
        final rankDiff = offlineAudioQualityRank(
          b.quality,
        ).compareTo(offlineAudioQualityRank(a.quality));
        if (rankDiff != 0) return rankDiff;
        final timeDiff = b.lastPlayedAt.compareTo(a.lastPlayedAt);
        if (timeDiff != 0) return timeDiff;
        return (b.totalBytes ?? b.fileSize).compareTo(a.totalBytes ?? a.fileSize);
      });
      for (final stale in entries.skip(1)) {
        await _deleteAudioRowAndFile(db, stale);
      }
    }
  }

  Future<OfflineAudioCacheEntry?> getEntry(
    String songId,
    String quality, {
    bool touch = true,
  }) async {
    final db = await _open();
    final rows = await db.query(
      'offline_audio_cache',
      where: 'song_id = ? AND quality = ?',
      whereArgs: <Object?>[songId, quality],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final entry = _entryFromRow(rows.first);
    if (touch) {
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.update(
        'offline_audio_cache',
        <String, Object?>{'last_played_at': now},
        where: 'song_id = ? AND quality = ?',
        whereArgs: <Object?>[songId, quality],
      );
      return OfflineAudioCacheEntry(
        songId: entry.songId,
        quality: entry.quality,
        filePath: entry.filePath,
        partPath: entry.partPath,
        fileSize: entry.fileSize,
        totalBytes: entry.totalBytes,
        ranges: entry.ranges,
        lastPlayedAt: now,
        songJson: entry.songJson,
        upstreamUrl: entry.upstreamUrl,
        state: entry.state,
        measuredLufs: entry.measuredLufs,
        measuredPeakDb: entry.measuredPeakDb,
      );
    }
    return entry;
  }

  Future<String?> findCompleteAudioPath(String songId, String quality) async =>
      (await _findCompleteEntry(songId, quality))?.filePath;

  Future<OfflineAudioCacheEntry?> _findCompleteEntry(
    String songId,
    String quality,
  ) async {
    final entry = await getEntry(songId, quality);
    if (entry == null || !entry.isFullOnDisk) return null;
    final file = File(entry.filePath);
    if (!await file.exists()) {
      final db = await _open();
      await db.delete(
        'offline_audio_cache',
        where: 'song_id = ? AND quality = ?',
        whereArgs: <Object?>[songId, quality],
      );
      return null;
    }
    final length = await file.length();
    if (entry.totalBytes == null || length != entry.totalBytes) {
      await file.delete();
      final db = await _open();
      await db.delete(
        'offline_audio_cache',
        where: 'song_id = ? AND quality = ?',
        whereArgs: <Object?>[songId, quality],
      );
      return null;
    }
    return entry;
  }

  Future<List<Song>> listCachedSongs() async {
    final db = await _open();
    final rows = await db.query(
      'offline_audio_cache',
      columns: const <String>['song_id', 'song_json'],
      where: 'state = ? AND song_json IS NOT NULL',
      whereArgs: const <Object?>['complete'],
      orderBy: 'last_played_at DESC',
    );
    final seen = <String>{};
    final songs = <Song>[];
    for (final row in rows) {
      final songId = row['song_id']! as String;
      if (!seen.add(songId)) continue;
      final raw = row['song_json']! as String;
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) {
        throw FormatException('Cached song data is not a JSON object: $songId');
      }
      songs.add(Song.fromJson(json));
    }
    return songs;
  }

  /// Returns one summary row per cached song for the settings management sheet.
  Future<List<OfflineCachedSongSummary>> listCachedSongSummaries() async {
    final db = await _open();
    final audioRows = await db.query('offline_audio_cache');
    final assetRows = await db.query(
      'offline_cache_assets',
      columns: const <String>['song_id', 'asset_type', 'file_size', 'state'],
    );

    final artworkSizes = <String, int>{};
    final lyricSizes = <String, int>{};
    final tempAssetSizes = <String, int>{};
    for (final row in assetRows) {
      final songId = row['song_id']! as String;
      final type = row['asset_type']! as String;
      final size = (row['file_size'] as int?) ?? 0;
      final state = (row['state'] as String?) ?? 'ephemeral';
      if (state == 'complete') {
        if (type == 'artwork') {
          artworkSizes[songId] = size;
        } else if (type == 'lyric') {
          lyricSizes[songId] = size;
        }
      } else {
        tempAssetSizes[songId] = (tempAssetSizes[songId] ?? 0) + size;
      }
    }

    final audioBySong = <String, List<OfflineAudioCacheEntry>>{};
    for (final row in audioRows) {
      final entry = _entryFromRow(row);
      audioBySong
          .putIfAbsent(entry.songId, () => <OfflineAudioCacheEntry>[])
          .add(entry);
    }

    final allSongIds = <String>{
      ...audioBySong.keys,
      ...artworkSizes.keys,
      ...lyricSizes.keys,
      ...tempAssetSizes.keys,
    };

    final summaries = <OfflineCachedSongSummary>[];
    for (final songId in allSongIds) {
      final entries = audioBySong[songId] ?? const <OfflineAudioCacheEntry>[];
      OfflineAudioCacheEntry? completeEntry;
      var tempBytes = 0;
      var latestPlayedAt = 0;
      String? fallbackSongJson;
      String bestQuality = '';

      for (final entry in entries) {
        if (entry.lastPlayedAt > latestPlayedAt) {
          latestPlayedAt = entry.lastPlayedAt;
        }
        fallbackSongJson ??= entry.songJson;
        if (entry.isComplete) {
          if (completeEntry == null ||
              offlineAudioQualityRank(entry.quality) >
                  offlineAudioQualityRank(completeEntry.quality)) {
            completeEntry = entry;
          }
        } else {
          tempBytes += entry.fileSize;
        }
        if (bestQuality.isEmpty ||
            offlineAudioQualityRank(entry.quality) >
                offlineAudioQualityRank(bestQuality)) {
          bestQuality = entry.quality;
        }
      }

      final artBytes = artworkSizes[songId] ?? 0;
      final lyrBytes = lyricSizes[songId] ?? 0;
      tempBytes += tempAssetSizes[songId] ?? 0;
      final completeBytes = completeEntry?.fileSize ?? 0;
      if (completeBytes == 0 &&
          tempBytes == 0 &&
          artBytes == 0 &&
          lyrBytes == 0) {
        continue;
      }

      Song? song;
      final rawJson = completeEntry?.songJson ?? fallbackSongJson;
      if (rawJson != null) {
        try {
          final decoded = jsonDecode(rawJson);
          if (decoded is Map<String, dynamic>) {
            song = Song.fromJson(decoded);
          }
        } catch (_) {
          // Ignore malformed metadata so the row can still be deleted.
        }
      }

      summaries.add(
        OfflineCachedSongSummary(
          songId: songId,
          song: song,
          quality: completeEntry?.quality ?? bestQuality,
          completeAudioBytes: completeBytes,
          artworkBytes: artBytes,
          lyricBytes: lyrBytes,
          tempCacheBytes: tempBytes,
          lastPlayedAt: latestPlayedAt,
          hasComplete: completeEntry != null,
          isActive: _activeKeysBySong.containsKey(songId),
        ),
      );
    }

    summaries.sort((a, b) => b.totalDataBytes.compareTo(a.totalDataBytes));
    return summaries;
  }

  Future<OfflineCacheStats> getStats() async {
    final db = await _open();
    final audioRows = await db.query(
      'offline_audio_cache',
      columns: const <String>['song_id', 'state', 'file_size'],
    );
    var completeAudioBytes = 0;
    var tempCacheBytes = 0;
    var tempEntryCount = 0;
    final completeSongIds = <String>{};
    for (final row in audioRows) {
      final state = row['state']! as String;
      final size = (row['file_size'] as int?) ?? 0;
      if (state == 'complete') {
        completeAudioBytes += size;
        completeSongIds.add(row['song_id']! as String);
      } else {
        tempCacheBytes += size;
        tempEntryCount++;
      }
    }

    final assetRows = await db.query(
      'offline_cache_assets',
      columns: const <String>['asset_type', 'file_size', 'state'],
    );
    var artworkBytes = 0;
    var lyricBytes = 0;
    for (final row in assetRows) {
      final type = row['asset_type']! as String;
      final size = (row['file_size'] as int?) ?? 0;
      final state = (row['state'] as String?) ?? 'ephemeral';
      if (state == 'complete') {
        if (type == 'artwork') {
          artworkBytes += size;
        } else if (type == 'lyric') {
          lyricBytes += size;
        }
      } else {
        tempCacheBytes += size;
        tempEntryCount++;
      }
    }

    return OfflineCacheStats(
      completeAudioBytes: completeAudioBytes,
      tempCacheBytes: tempCacheBytes,
      artworkBytes: artworkBytes,
      lyricBytes: lyricBytes,
      completeSongCount: completeSongIds.length,
      tempEntryCount: tempEntryCount,
      dataLimitBytes: _dataLimitBytes,
      tempLimitBytes: tempCacheLimitBytes,
    );
  }

  Future<LocalAudioSource?> findCompleteAudioSource(
    String songId,
    String preferredQuality,
  ) async {
    final preferred = await _findCompleteEntry(songId, preferredQuality);
    if (preferred != null) return _localSource(preferred);

    final db = await _open();
    final rows = await db.query(
      'offline_audio_cache',
      columns: const <String>['quality'],
      where: 'song_id = ? AND state = ?',
      whereArgs: <Object?>[songId, 'complete'],
      orderBy: 'last_played_at DESC',
    );
    for (final row in rows) {
      final quality = row['quality']! as String;
      if (quality == preferredQuality) continue;
      final entry = await _findCompleteEntry(songId, quality);
      if (entry != null) return _localSource(entry);
    }
    return null;
  }

  /// 本機檔案播放時沒有伺服器回應，響度只能從資料庫取回：伺服器值優先，
  /// 其次是整曲重算值；兩者皆無時由 [runMaintenance] 補算。
  LocalAudioSource _localSource(OfflineAudioCacheEntry entry) {
    final loudness = _storedLoudness(entry);
    if (loudness == null) _queueLoudness(entry.songId, entry.quality);
    return (
      path: entry.filePath,
      quality: entry.quality,
      loudnessLufs: loudness?.lufs,
      loudnessPeakDb: loudness?.peakDb,
    );
  }

  /// 0 代表伺服器「未分析」，當真會把音量誤壓約 14 dB。
  static bool _isUsableLufs(double? value) =>
      value != null && value > -70 && value < 0;

  MeasuredLoudness? _storedLoudness(OfflineAudioCacheEntry entry) {
    try {
      final json = jsonDecode(entry.songJson ?? 'null');
      if (json is Map) {
        final lufs = (json['loudnessLufs'] as num?)?.toDouble();
        if (_isUsableLufs(lufs)) {
          return (
            lufs: lufs!,
            peakDb: (json['loudnessPeakDb'] as num?)?.toDouble(),
          );
        }
      }
    } catch (_) {
      // 響度只是輔助資料，損壞時照常播放。
    }
    final measured = entry.measuredLufs;
    return _isUsableLufs(measured)
        ? (lufs: measured!, peakDb: entry.measuredPeakDb)
        : null;
  }

  /// 逐首排隊重算，不阻塞快取與播放；結果下次播放時生效，不會中途改變音量。
  void _queueLoudness(String songId, String quality) {
    if (!runsWithoutSchedule || loudnessMeasurer == null) return;
    final key = _key(songId, quality);
    if (!_loudnessQueued.add(key)) return;
    _loudnessTail = _loudnessTail.then((_) async {
      try {
        if (await _measureLoudness(songId, quality)) {
          _loudnessQueued.remove(key);
        }
      } catch (_) {
        // 本次啟動內不再重試，播放時沿用現場估算。
      }
    });
  }

  @visibleForTesting
  Future<void> get loudnessIdle => _loudnessTail;

  Future<bool> _measureLoudness(String songId, String quality) async {
    if (_database == null) return false;
    final entry = await getEntry(songId, quality, touch: false);
    if (entry == null || !entry.isFullOnDisk) return true;
    if (_storedLoudness(entry) != null) return true;
    final measured = await loudnessMeasurer?.call(entry.filePath);
    if (measured == null || !_isUsableLufs(measured.lufs)) return false;
    // 解碼期間檔案可能已被清除或換掉，以路徑確認仍是同一個檔案。
    await _database?.update(
      'offline_audio_cache',
      <String, Object?>{
        'measured_lufs': measured.lufs,
        'measured_peak_db': measured.peakDb,
      },
      where: 'song_id = ? AND quality = ? AND file_path = ?',
      whereArgs: <Object?>[songId, quality, entry.filePath],
    );
    return true;
  }

  /// 系統排程的工作：先清過期的非固化歌曲，再逐首計算待算的響度。
  ///
  /// [idle] 為 true 表示充電且閒置，處理全部；false 表示只在充電，只處理逾期的。
  /// 非固化歌曲可能只下載了一部分，不計算響度。
  Future<void> runMaintenance({required bool idle, DateTime? now}) {
    return _maintenance ??= _runMaintenance(
      idle: idle,
      now: now ?? DateTime.now(),
    ).whenComplete(() => _maintenance = null);
  }

  /// 條件不再成立（拔掉充電器、拿起手機）時停下，剩下的留待下次。
  void stopMaintenance() => _maintenanceStopped = true;

  Future<void> _runMaintenance({
    required bool idle,
    required DateTime now,
  }) async {
    _maintenanceStopped = false;
    await purgeExpiredTempCache(
      isCharging: true,
      now: now,
      retention: idle
          ? kTempSongCacheRetention
          : kTempSongCacheRetention + kTempSongCacheOverdue,
    );
    if (loudnessMeasurer == null) return;
    final cutoff = idle ? now : now.subtract(kLoudnessOverdue);
    await _measureFinalizedSongs(cutoff);
    await _measureLocalSongs(cutoff, now);
  }

  Future<void> _measureFinalizedSongs(DateTime cutoff) async {
    final db = await _open();
    final rows = await db.query(
      'offline_audio_cache',
      where: "state = 'complete' AND measured_lufs IS NULL",
    );
    for (final row in rows) {
      if (_maintenanceStopped) return;
      final entry = _entryFromRow(row);
      if (_storedLoudness(entry) != null) continue;
      final stat = await File(entry.filePath).stat();
      // 檔案寫完的時間就是開始等待的時間。
      if (stat.type == FileSystemEntityType.notFound ||
          stat.modified.isAfter(cutoff)) {
        continue;
      }
      final measured = await _measureOrFail(entry.filePath);
      if (measured == null) return;
      await db.update(
        'offline_audio_cache',
        <String, Object?>{
          'measured_lufs': measured.lufs,
          'measured_peak_db': measured.peakDb,
        },
        where: 'song_id = ? AND quality = ? AND file_path = ?',
        whereArgs: <Object?>[entry.songId, entry.quality, entry.filePath],
      );
    }
  }

  Future<void> _measureLocalSongs(DateTime cutoff, DateTime now) async {
    final songs = await localSongsLoader?.call();
    if (songs == null || songs.isEmpty) return;
    await syncLocalSongs(songs, now: now);
    final db = await _open();
    final rows = await db.query('local_loudness');
    for (final row in rows) {
      if (_maintenanceStopped) return;
      final id = row['song_id']! as String;
      final path = row['source_path']! as String;
      final signature = await _fileSignature(path);
      if (signature == null) continue;
      var queuedAt = row['queued_at']! as int;
      final changed = signature != row['signature'];
      if (!changed && row['lufs'] != null) continue;
      // 還沒算過的歌從入庫起算；已算過但換了檔案的，從現在重新等待。
      if (changed && row['lufs'] != null) {
        queuedAt = now.millisecondsSinceEpoch;
        await db.update(
          'local_loudness',
          <String, Object?>{'lufs': null, 'peak_db': null, 'queued_at': queuedAt},
          where: 'song_id = ?',
          whereArgs: <Object?>[id],
        );
      }
      if (queuedAt > cutoff.millisecondsSinceEpoch) continue;
      final measured = await _measureOrFail(path);
      if (measured == null) return;
      await db.update(
        'local_loudness',
        <String, Object?>{
          'signature': signature,
          'lufs': measured.lufs,
          'peak_db': measured.peakDb,
        },
        where: 'song_id = ? AND source_path = ?',
        whereArgs: <Object?>[id, path],
      );
    }
  }

  /// 無法解碼時回傳 0 作為標記；被中途叫停則回傳 null，不當成失敗。
  Future<MeasuredLoudness?> _measureOrFail(String path) async {
    MeasuredLoudness? measured;
    try {
      measured = await loudnessMeasurer?.call(path);
    } catch (_) {
      measured = null;
    }
    if (measured != null && _isUsableLufs(measured.lufs)) return measured;
    return _maintenanceStopped ? null : (lufs: 0.0, peakDb: null);
  }

  /// 讓待算清單與本地曲庫一致：新歌開始等待，移除的歌連同結果一起清掉。
  Future<void> syncLocalSongs(Map<String, String> songs, {DateTime? now}) async {
    final db = await _open();
    final known = <String>{
      for (final row in await db.query(
        'local_loudness',
        columns: const <String>['song_id'],
      ))
        row['song_id']! as String,
    };
    final batch = db.batch();
    for (final id in known) {
      if (songs.containsKey(id)) continue;
      batch.delete(
        'local_loudness',
        where: 'song_id = ?',
        whereArgs: <Object?>[id],
      );
    }
    final queuedAt = (now ?? DateTime.now()).millisecondsSinceEpoch;
    for (final MapEntry(:key, :value) in songs.entries) {
      if (known.contains(key)) continue;
      batch.insert('local_loudness', <String, Object?>{
        'song_id': key,
        'source_path': value,
        'queued_at': queuedAt,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    await batch.commit(noResult: true);
  }

  /// 本地歌整曲重算過的響度；還沒算或檔案換過時回傳 null。
  Future<MeasuredLoudness?> findLocalLoudness(String songId) async {
    final db = await _open();
    final rows = await db.query(
      'local_loudness',
      where: 'song_id = ?',
      whereArgs: <Object?>[songId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    final lufs = (row['lufs'] as num?)?.toDouble();
    if (!_isUsableLufs(lufs)) return null;
    final signature = await _fileSignature(row['source_path']! as String);
    if (signature == null || signature != row['signature']) return null;
    return (lufs: lufs!, peakDb: (row['peak_db'] as num?)?.toDouble());
  }

  Future<String?> _fileSignature(String path) async {
    try {
      if (path.startsWith('content://')) return await contentSignature?.call(path);
      final file = path.startsWith('file://')
          ? File.fromUri(Uri.parse(path))
          : File(path);
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.notFound) return null;
      return '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
    } catch (_) {
      return null;
    }
  }

  Future<OfflineAudioCacheEntry> ensurePartial(
    String songId,
    String quality, {
    String? songJson,
    String? upstreamUrl,
  }) async {
    final existing = await getEntry(songId, quality, touch: false);
    if (existing != null) {
      if (existing.isComplete) {
        throw StateError('Cannot write a completed audio cache entry.');
      }
      if (songJson != null && existing.songJson == null) {
        final db = await _open();
        await db.update(
          'offline_audio_cache',
          <String, Object?>{'song_json': songJson},
          where: 'song_id = ? AND quality = ?',
          whereArgs: <Object?>[songId, quality],
        );
      }
      return existing;
    }
    final dataDir = await cacheDirectoryPath();
    final tempDir = await tempCacheDirectoryPath();
    final key = _cacheKey(songId, quality);
    final ext = _audioExtension(upstreamUrl);
    final dataBase =
        '$dataDir${Platform.pathSeparator}audio${Platform.pathSeparator}$key';
    final tempBase =
        '$tempDir${Platform.pathSeparator}audio${Platform.pathSeparator}$key';
    await Directory(File(tempBase).parent.path).create(recursive: true);
    final db = await _open();
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('offline_audio_cache', <String, Object?>{
      'song_id': songId,
      'quality': quality,
      'file_path': '$dataBase$ext',
      'part_path': '$tempBase.part',
      'file_size': 0,
      'total_bytes': null,
      'ranges_json': '[]',
      'last_played_at': now,
      'song_json': songJson,
      'upstream_url': upstreamUrl,
      'state': 'partial',
    });
    return (await getEntry(songId, quality, touch: false))!;
  }

  Future<void> setUpstreamUrl(
    String songId,
    String quality,
    String upstreamUrl, {
    String? songJson,
  }) async {
    final entry = await getEntry(songId, quality, touch: false);
    if (entry == null) {
      await ensurePartial(
        songId,
        quality,
        songJson: songJson,
        upstreamUrl: upstreamUrl,
      );
      return;
    }
    final ext = _audioExtension(upstreamUrl);
    final key = _cacheKey(songId, quality);
    final baseDir = entry.isComplete
        ? await cacheDirectoryPath()
        : await tempCacheDirectoryPath();
    final nextFilePath = entry.isComplete
        ? '$baseDir${Platform.pathSeparator}audio${Platform.pathSeparator}$key$ext'
        : (entry.isEphemeral
              ? '$baseDir${Platform.pathSeparator}audio${Platform.pathSeparator}$key$ext'
              : '${await cacheDirectoryPath()}${Platform.pathSeparator}audio${Platform.pathSeparator}$key$ext');
    if (entry.filePath != nextFilePath && entry.isFullOnDisk) {
      final currentFile = File(entry.filePath);
      if (await currentFile.exists()) {
        await _moveFile(currentFile, File(nextFilePath));
      }
    }
    final db = await _open();
    await db.update(
      'offline_audio_cache',
      <String, Object?>{
        'upstream_url': upstreamUrl,
        'file_path': nextFilePath,
        if (songJson != null) 'song_json': songJson,
      },
      where: 'song_id = ? AND quality = ? AND state = ?',
      whereArgs: <Object?>[songId, quality, entry.state],
    );
  }

  Future<void> discardPartial(String songId, String quality) async {
    final entry = await getEntry(songId, quality, touch: false);
    if (entry == null || entry.isComplete) return;
    if (_activeKeys.contains(_key(songId, quality))) {
      throw StateError('Cannot discard an active partial audio cache.');
    }
    final db = await _open();
    await _deleteAudioRowAndFile(db, entry);
  }

  Future<File> partialFile(
    String songId,
    String quality, {
    String? songJson,
  }) async {
    final entry = await ensurePartial(songId, quality, songJson: songJson);
    final file = File(entry.partPath);
    if (!await file.exists()) await file.create(recursive: true);
    return file;
  }

  Future<RandomAccessFile> openPartForWrite(
    String songId,
    String quality, {
    String? songJson,
  }) async {
    final key = _key(songId, quality);
    final open = _partHandles[key];
    if (open != null) return open;
    final entry = await ensurePartial(songId, quality, songJson: songJson);
    final file = File(entry.partPath);
    final backup = File('${entry.partPath}.resume');
    await file.parent.create(recursive: true);
    if (await backup.exists()) {
      if (await file.exists()) await file.delete();
    } else if (await file.exists()) {
      await file.rename(backup.path);
    }
    final handle = await file.open(mode: FileMode.write);
    if (await backup.exists()) {
      await for (final chunk in backup.openRead()) {
        await handle.writeFrom(chunk);
      }
      await handle.flush();
      await backup.delete();
    }
    _partHandles[key] = handle;
    return handle;
  }

  Future<void> closePartHandle(String songId, String quality) async {
    final handle = _partHandles.remove(_key(songId, quality));
    if (handle != null) await handle.close();
  }

  Future<void> resetPartialData(String songId, String quality) async {
    await closePartHandle(songId, quality);
    final entry = await getEntry(songId, quality, touch: false);
    if (entry == null || entry.isComplete) return;
    await File(entry.partPath).writeAsBytes(const <int>[], flush: true);
    final db = await _open();
    await db.update(
      'offline_audio_cache',
      <String, Object?>{
        'file_size': 0,
        'total_bytes': null,
        'ranges_json': '[]',
        'state': 'partial',
        'last_played_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'song_id = ? AND quality = ?',
      whereArgs: <Object?>[songId, quality],
    );
  }

  Future<void> recordRange(
    String songId,
    String quality, {
    required int start,
    required int end,
    required int totalBytes,
    String? songJson,
  }) async {
    if (start < 0 || end <= start || totalBytes <= 0 || end > totalBytes) {
      throw RangeError('Invalid cache byte range [$start, $end) / $totalBytes');
    }
    final entry = await ensurePartial(songId, quality, songJson: songJson);
    if (entry.totalBytes != null && entry.totalBytes != totalBytes) {
      throw StateError(
        'Upstream total changed for $songId/$quality '
        '(${entry.totalBytes} != $totalBytes).',
      );
    }
    final ranges = _mergeRanges(<CacheByteRange>[
      ...entry.ranges,
      CacheByteRange(start, end),
    ]);
    final file = File(entry.partPath);
    final size = await file.exists() ? await file.length() : 0;
    final db = await _open();
    await db.update(
      'offline_audio_cache',
      <String, Object?>{
        'file_size': size,
        'total_bytes': totalBytes,
        'ranges_json': jsonEncode(
          ranges.map((range) => <int>[range.start, range.end]).toList(),
        ),
        'last_played_at': DateTime.now().millisecondsSinceEpoch,
        if (songJson != null) 'song_json': songJson,
      },
      where: 'song_id = ? AND quality = ? AND state = ?',
      whereArgs: <Object?>[songId, quality, 'partial'],
    );
  }

  /// Finalizes a fully downloaded audio entry into the persistent data directory.
  ///
  /// - If no higher quality is finalized: moves audio from temp cache to data
  ///   dir, marks `state = 'complete'`, and removes any lower-quality finalized
  ///   entry (deferring deletion if it is currently playing).
  /// - If a higher quality is already finalized: keeps the downloaded lower
  ///   quality in temp cache as `state = 'ephemeral'` and returns `false`.
  Future<bool> promoteIfComplete(String songId, String quality) async {
    bool runDataEnforce = false;
    final promoted = await _withSongLock(songId, () async {
    final entry = await getEntry(songId, quality, touch: false);
    if (entry == null || entry.totalBytes == null) {
      return false;
    }
    if (entry.isComplete) return true;
    if (entry.isEphemeral) return false;
    if (!entry.ranges.any(
      (range) => range.start == 0 && range.end >= entry.totalBytes!,
    )) {
      return false;
    }
    final part = File(entry.partPath);
    if (!await part.exists() || await part.length() != entry.totalBytes) {
      throw FileSystemException(
        'Partial cache is not complete on disk',
        entry.partPath,
      );
    }
    await closePartHandle(songId, quality);

    final db = await _open();
    final existingCompleteRows = await db.query(
      'offline_audio_cache',
      where: 'song_id = ? AND state = ?',
      whereArgs: <Object?>[songId, 'complete'],
    );
    final existingCompletes = existingCompleteRows.map(_entryFromRow).toList();
    final incomingRank = offlineAudioQualityRank(quality);

    // If a strictly higher quality is already finalized, keep the lower
    // quality in temporary cache only (`ephemeral`) without touching data dir.
    final hasHigherComplete = existingCompletes.any(
      (other) =>
          other.quality != quality &&
          offlineAudioQualityRank(other.quality) > incomingRank,
    );
    if (hasHigherComplete) {
      final tempDir = await tempCacheDirectoryPath();
      final key = _cacheKey(songId, quality);
      final ext = _audioExtension(entry.upstreamUrl);
      final ephemeralPath =
          '$tempDir${Platform.pathSeparator}audio${Platform.pathSeparator}$key$ext';
      await _moveFile(part, File(ephemeralPath));
      try {
        await db.update(
          'offline_audio_cache',
          <String, Object?>{
            'file_path': ephemeralPath,
            'file_size': entry.totalBytes,
            'ranges_json': jsonEncode(<List<int>>[
              <int>[0, entry.totalBytes!],
            ]),
            'state': 'ephemeral',
            'last_played_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: 'song_id = ? AND quality = ?',
          whereArgs: <Object?>[songId, quality],
        );
      } catch (_) {
        await _moveFile(File(ephemeralPath), part);
        rethrow;
      }
      return false;
    }

    // Move finalized audio to persistent data directory.
    final dataDir = await cacheDirectoryPath();
    final key = _cacheKey(songId, quality);
    final ext = _audioExtension(entry.upstreamUrl);
    final completedPath =
        '$dataDir${Platform.pathSeparator}audio${Platform.pathSeparator}$key$ext';
    final completedFile = File(completedPath);
    await _moveFile(part, completedFile);
    try {
      await db.update(
        'offline_audio_cache',
        <String, Object?>{
          'file_path': completedPath,
          'file_size': entry.totalBytes,
          'ranges_json': jsonEncode(<List<int>>[
            <int>[0, entry.totalBytes!],
          ]),
          'state': 'complete',
          'last_played_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'song_id = ? AND quality = ?',
        whereArgs: <Object?>[songId, quality],
      );
    } catch (_) {
      await _moveFile(completedFile, part);
      rethrow;
    }

    // Promote staged artwork and lyric files into persistent data directory.
    await _promoteAssetsForSong(db, songId);

    // Remove superseded lower-or-equal quality finalized entries.
    for (final other in existingCompletes) {
      if (other.quality == quality) continue;
      final otherKey = _key(other.songId, other.quality);
      if (_activeKeys.contains(otherKey)) {
        _pendingDeleteKeys.add(otherKey);
      } else {
        await _deleteAudioRowAndFile(db, other);
      }
    }

    runDataEnforce = true;
    return true;
    });
    if (runDataEnforce) {
      await enforceDataCacheLimit(
        maxBytes: _dataLimitBytes,
        excludeSongId: songId,
      );
      _queueLoudness(songId, quality);
    }
    return promoted;
  }

  /// Marks any entry (`complete`, `ephemeral`, or `partial`) as actively playing
  /// so LRU eviction and manual deletes cannot remove an in-use file.
  Future<void> markActive(
    String songId,
    String quality, {
    bool createIfMissing = true,
  }) async {
    await _withSongLock(songId, () async {
      final entry = await getEntry(songId, quality, touch: false);
      if (entry == null && createIfMissing) {
        await ensurePartial(songId, quality);
      }
      final key = _key(songId, quality);
      _activeKeys.add(key);
      _activeKeysBySong.putIfAbsent(songId, () => <String>{}).add(key);
    });
  }

  Future<void> releaseSong(String songId) async {
    final keys = _activeKeysBySong.remove(songId) ?? const <String>{};
    _activeKeys.removeAll(keys);
    final db = await _open();
    for (final key in keys) {
      if (_pendingDeleteKeys.remove(key)) {
        final parts = key.split('\u0000');
        if (parts.length == 2) {
          final entry = await getEntry(parts[0], parts[1], touch: false);
          if (entry != null) {
            await _deleteAudioRowAndFile(db, entry);
          }
        }
      }
    }
    await enforceCacheLimits();
  }

  /// Enforces finalized data limit (`L`, or unlimited when `0`).
  /// Expired non-finalized song data is purged by [runMaintenance].
  Future<void> enforceCacheLimits() async {
    await enforceDataCacheLimit(maxBytes: _dataLimitBytes);
  }

  /// Purges non-finalized song data (partial/ephemeral audio, ephemeral artwork,
  /// and ephemeral lyrics) older than [retention] (default 7 days) ONLY when the
  /// device is charging. Other app caches are unaffected.
  Future<int> purgeExpiredTempCache({
    bool? isCharging,
    DateTime? now,
    Duration retention = kTempSongCacheRetention,
  }) async {
    final charging = isCharging ?? await (isChargingChecker?.call() ?? Future<bool>.value(false));
    if (!charging) return 0;

    final cutoffMs = (now ?? DateTime.now()).subtract(retention).millisecondsSinceEpoch;
    final db = await _open();
    var removedCount = 0;

    final audioRows = await db.query(
      'offline_audio_cache',
      where: 'state IN (?, ?) AND last_played_at < ?',
      whereArgs: <Object?>['partial', 'ephemeral', cutoffMs],
    );
    for (final row in audioRows) {
      final entry = _entryFromRow(row);
      final removed = await _withSongLock(entry.songId, () async {
        if (_activeKeys.contains(_key(entry.songId, entry.quality))) {
          return false;
        }
        final fresh = await getEntry(entry.songId, entry.quality, touch: false);
        if (fresh == null || fresh.isComplete || fresh.lastPlayedAt >= cutoffMs) {
          return false;
        }
        await _deleteAudioRowAndFile(db, fresh);
        return true;
      });
      if (removed) removedCount++;
    }

    final assetRows = await db.query(
      'offline_cache_assets',
      columns: const <String>['song_id', 'asset_type', 'file_path'],
      where: 'state != ? AND updated_at < ?',
      whereArgs: <Object?>['complete', cutoffMs],
    );
    for (final row in assetRows) {
      final songId = row['song_id']! as String;
      final assetType = row['asset_type']! as String;
      final removed = await _withSongLock(songId, () async {
        if (_activeKeysBySong.containsKey(songId)) return false;
        final freshRows = await db.query(
          'offline_cache_assets',
          columns: const <String>['file_path', 'state', 'updated_at'],
          where: 'song_id = ? AND asset_type = ?',
          whereArgs: <Object?>[songId, assetType],
          limit: 1,
        );
        if (freshRows.isEmpty) return false;
        final state = freshRows.first['state'] as String? ?? 'ephemeral';
        final updatedAt = freshRows.first['updated_at'] as int? ?? 0;
        if (state == 'complete' || updatedAt >= cutoffMs) return false;
        final path = freshRows.first['file_path'] as String?;
        if (path != null && path.isNotEmpty) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
        await db.delete(
          'offline_cache_assets',
          where: 'song_id = ? AND asset_type = ?',
          whereArgs: <Object?>[songId, assetType],
        );
        return true;
      });
      if (removed) removedCount++;
    }
    return removedCount;
  }

  /// Legacy alias kept for existing unit tests.
  Future<void> enforcePartialCacheLimit({
    int maxBytes = kOfflinePartialCacheLimitBytes,
  }) => enforceTempCacheLimit(maxBytes: maxBytes);

  /// Evicts oldest non-finalized (`partial` and `ephemeral`) files in temp cache.
  Future<void> enforceTempCacheLimit({int? maxBytes}) async {
    final limit = maxBytes ?? tempCacheLimitBytes;
    if (limit < 0) throw ArgumentError.value(limit, 'maxBytes');
    final db = await _open();
    final rows = await db.query(
      'offline_audio_cache',
      where: 'state IN (?, ?)',
      whereArgs: const <Object?>['partial', 'ephemeral'],
      orderBy: 'last_played_at ASC',
    );
    var totalBytes = rows.fold<int>(
      0,
      (total, row) => total + ((row['file_size'] as int?) ?? 0),
    );
    for (final row in rows) {
      if (totalBytes <= limit) break;
      final entry = _entryFromRow(row);
      if (_activeKeys.contains(_key(entry.songId, entry.quality))) continue;
      final bytes = await _deleteAudioRowAndFile(db, entry);
      totalBytes -= bytes;
    }
  }

  /// Evicts oldest finalized songs (audio + artwork + lyric) when total data
  /// usage exceeds [maxBytes]. `maxBytes == 0` disables eviction (unlimited).
  Future<void> enforceDataCacheLimit({
    int? maxBytes,
    String? excludeSongId,
  }) async {
    final limit = maxBytes ?? _dataLimitBytes;
    if (limit <= 0) return;
    final summaries = await listCachedSongSummaries();
    var totalDataBytes = summaries.fold<int>(
      0,
      (sum, item) => sum + item.totalDataBytes,
    );
    if (totalDataBytes <= limit) return;

    // Evict oldest finalized songs first, skipping actively playing songs.
    final candidates = summaries
        .where(
          (item) =>
              item.hasComplete &&
              !item.isActive &&
              item.songId != excludeSongId,
        )
        .toList()
      ..sort((a, b) => a.lastPlayedAt.compareTo(b.lastPlayedAt));

    for (final candidate in candidates) {
      if (totalDataBytes <= limit) break;
      final deleted = await deleteSongData(candidate.songId);
      if (deleted) {
        totalDataBytes -= candidate.totalDataBytes;
      }
    }
  }

  /// Deletes all finalized data (complete audio, artwork, lyric) for a song.
  /// Returns `false` if the song is currently playing.
  Future<bool> deleteSongData(String songId) {
    return _withSongLock(songId, () async {
      if (_activeKeysBySong.containsKey(songId)) return false;
      final db = await _open();
      final rows = await db.query(
        'offline_audio_cache',
        where: 'song_id = ?',
        whereArgs: <Object?>[songId],
      );
      for (final row in rows) {
        await _deleteAudioRowAndFile(db, _entryFromRow(row));
      }
      await _deleteAssetsForSong(db, songId);
      return true;
    });
  }

  /// Clears all non-playing temporary cache entries (`partial` and `ephemeral`).
  Future<void> clearTempCache() async {
    final db = await _open();
    final rows = await db.query(
      'offline_audio_cache',
      where: 'state IN (?, ?)',
      whereArgs: const <Object?>['partial', 'ephemeral'],
    );
    for (final row in rows) {
      final entry = _entryFromRow(row);
      if (_activeKeys.contains(_key(entry.songId, entry.quality))) continue;
      await _deleteAudioRowAndFile(db, entry);
    }
    final assetRows = await db.query(
      'offline_cache_assets',
      columns: const <String>['song_id', 'asset_type', 'file_path'],
      where: 'state != ?',
      whereArgs: const <Object?>['complete'],
    );
    final activeSongIds = _activeKeysBySong.keys.toSet();
    for (final row in assetRows) {
      final songId = row['song_id']! as String;
      if (activeSongIds.contains(songId)) continue;
      final assetType = row['asset_type']! as String;
      final path = row['file_path'] as String?;
      if (path != null) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
      await db.delete(
        'offline_cache_assets',
        where: 'song_id = ? AND asset_type = ?',
        whereArgs: <Object?>[songId, assetType],
      );
    }
  }

  /// Clears all non-playing finalized data and temporary cache entries.
  Future<void> clearAllData() async {
    final db = await _open();
    final rows = await db.query('offline_audio_cache');
    final activeSongIds = _activeKeysBySong.keys.toSet();
    for (final row in rows) {
      final entry = _entryFromRow(row);
      if (_activeKeys.contains(_key(entry.songId, entry.quality))) continue;
      await _deleteAudioRowAndFile(db, entry);
    }
    final assetRows = await db.query(
      'offline_cache_assets',
      columns: const <String>['song_id'],
      distinct: true,
    );
    for (final row in assetRows) {
      final songId = row['song_id']! as String;
      if (activeSongIds.contains(songId)) continue;
      await _deleteAssetsForSong(db, songId);
    }
  }

  /// One-time Android migration: rewrites existing `complete` offline files via
  /// copy-verify-rename so newly created inodes inherit the `filesDir` data
  /// quota label (`projid`) instead of retaining the legacy `cacheDir` label.
  Future<void> _migrateLegacyCacheQuotaFiles() async {
    if (!Platform.isAndroid) return;
    final dataDir = await cacheDirectoryPath();
    final marker = File('$dataDir${Platform.pathSeparator}.quota_migration_v1');
    if (await marker.exists()) return;

    final db = await _open();
    var allSucceeded = true;

    final audioRows = await db.query(
      'offline_audio_cache',
      columns: const <String>['song_id', 'quality', 'file_path'],
      where: 'state = ?',
      whereArgs: const <Object?>['complete'],
    );
    for (final row in audioRows) {
      final songId = row['song_id']! as String;
      final quality = row['quality']! as String;
      final filePath = row['file_path'] as String?;
      if (filePath == null || filePath.isEmpty) continue;
      if (_activeKeys.contains(_key(songId, quality))) {
        allSucceeded = false;
        continue;
      }
      final ok = await _withSongLock(songId, () async {
        return _rewriteFileWithFreshInode(File(filePath));
      });
      if (!ok) allSucceeded = false;
    }

    final assetRows = await db.query(
      'offline_cache_assets',
      columns: const <String>['song_id', 'file_path'],
      where: 'state = ?',
      whereArgs: const <Object?>['complete'],
    );
    for (final row in assetRows) {
      final songId = row['song_id']! as String;
      final filePath = row['file_path'] as String?;
      if (filePath == null || filePath.isEmpty) continue;
      if (_activeKeysBySong.containsKey(songId)) {
        allSucceeded = false;
        continue;
      }
      final ok = await _withSongLock(songId, () async {
        return _rewriteFileWithFreshInode(File(filePath));
      });
      if (!ok) allSucceeded = false;
    }

    if (allSucceeded) {
      await marker.writeAsString(DateTime.now().toIso8601String());
    }
  }

  Future<bool> _rewriteFileWithFreshInode(File source) async {
    if (!await source.exists()) return true;
    final rebuilding = File('${source.path}.rebuilding');
    try {
      if (await rebuilding.exists()) await rebuilding.delete();
      final expectedLength = await source.length();
      await source.copy(rebuilding.path);
      final actualLength = await rebuilding.length();
      if (actualLength != expectedLength) {
        if (await rebuilding.exists()) await rebuilding.delete();
        return false;
      }
      await rebuilding.rename(source.path);
      return true;
    } catch (_) {
      try {
        if (await rebuilding.exists()) await rebuilding.delete();
      } catch (_) {}
      return false;
    }
  }

  /// Prunes SQLite `partial`/`ephemeral` rows whose backing files were deleted
  /// externally (e.g. by the OS or `_doClearCache()` clearing temp dir).
  Future<void> reconcileTempCache() async {
    final db = await _open();
    final rows = await db.query(
      'offline_audio_cache',
      where: 'state IN (?, ?)',
      whereArgs: const <Object?>['partial', 'ephemeral'],
    );
    for (final row in rows) {
      final entry = _entryFromRow(row);
      final targetPath = entry.isEphemeral ? entry.filePath : entry.partPath;
      if (!await File(targetPath).exists()) {
        await closePartHandle(entry.songId, entry.quality);
        await db.delete(
          'offline_audio_cache',
          where: 'song_id = ? AND quality = ?',
          whereArgs: <Object?>[entry.songId, entry.quality],
        );
      }
    }
    final assetRows = await db.query(
      'offline_cache_assets',
      columns: const <String>['song_id', 'asset_type', 'file_path'],
      where: 'state != ?',
      whereArgs: const <Object?>['complete'],
    );
    for (final row in assetRows) {
      final path = row['file_path'] as String?;
      if (path != null && !await File(path).exists()) {
        await db.delete(
          'offline_cache_assets',
          where: 'song_id = ? AND asset_type = ?',
          whereArgs: <Object?>[row['song_id'], row['asset_type']],
        );
      }
    }
  }

  Future<void> storeArtwork(String songId, String sourceUrl) async {
    final uri = Uri.tryParse(sourceUrl);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw FormatException('Unsupported artwork URL.', sourceUrl);
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    final isFinalized = await _hasCompleteAudio(songId);
    final directory = isFinalized
        ? await cacheDirectoryPath()
        : await tempCacheDirectoryPath();
    final state = isFinalized ? 'complete' : 'ephemeral';
    final key = _cacheKey(songId, 'artwork');
    final extension = _artworkExtension(uri);
    final path =
        '$directory${Platform.pathSeparator}artwork'
        '${Platform.pathSeparator}$key$extension';
    final temporaryPath = '$path.tmp';
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 15));
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Artwork request failed with HTTP ${response.statusCode}.',
          uri: uri,
        );
      }
      final file = File(temporaryPath);
      await file.parent.create(recursive: true);
      final sink = file.openWrite();
      await response.pipe(sink);
      final size = await file.length();
      await _withSongLock(songId, () async {
        final finalizedNow = await _hasCompleteAudio(songId);
        final targetDir = finalizedNow
            ? await cacheDirectoryPath()
            : await tempCacheDirectoryPath();
        final targetState = finalizedNow ? 'complete' : 'ephemeral';
        final targetPath =
            '$targetDir${Platform.pathSeparator}artwork'
            '${Platform.pathSeparator}$key$extension';
        await _moveFile(file, File(targetPath));
        final db = await _open();
        await _removeStaleAssetFile(db, songId, 'artwork', keepPath: targetPath);
        await db.insert('offline_cache_assets', <String, Object?>{
          'song_id': songId,
          'asset_type': 'artwork',
          'file_path': targetPath,
          'data_json': null,
          'file_size': size,
          'state': targetState,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      });
    } finally {
      client.close(force: true);
      final temporary = File(temporaryPath);
      if (await temporary.exists()) await temporary.delete();
    }
  }

  Future<String?> findArtworkPath(String songId) async {
    final db = await _open();
    final rows = await db.query(
      'offline_cache_assets',
      columns: const <String>['file_path'],
      where: 'song_id = ? AND asset_type = ?',
      whereArgs: <Object?>[songId, 'artwork'],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final path = rows.first['file_path'] as String?;
    if (path == null || !await File(path).exists()) {
      await db.delete(
        'offline_cache_assets',
        where: 'song_id = ? AND asset_type = ?',
        whereArgs: <Object?>[songId, 'artwork'],
      );
      return null;
    }
    return path;
  }

  Future<void> storeLyric(String songId, KugouLyric lyric) async {
    final encoded = jsonEncode(<String, Object?>{
      'content': lyric.content,
      'decodedContent': lyric.decodedContent,
      'decodedKrcContent': lyric.decodedKrcContent,
      'translatedContent': lyric.translatedContent,
      'romaContent': lyric.romaContent,
    });
    final bytes = utf8.encode(encoded);
    final key = _cacheKey(songId, 'lyric');
    await _withSongLock(songId, () async {
      final isFinalized = await _hasCompleteAudio(songId);
      final directory = isFinalized
          ? await cacheDirectoryPath()
          : await tempCacheDirectoryPath();
      final state = isFinalized ? 'complete' : 'ephemeral';
      final path =
          '$directory${Platform.pathSeparator}lyrics'
          '${Platform.pathSeparator}$key.json';
      final file = File(path);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes, flush: true);

      final db = await _open();
      await _removeStaleAssetFile(db, songId, 'lyric', keepPath: path);
      await db.insert('offline_cache_assets', <String, Object?>{
        'song_id': songId,
        'asset_type': 'lyric',
        'file_path': path,
        'data_json': null,
        'file_size': bytes.length,
        'state': state,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<KugouLyric?> restoreLyric(String songId) async {
    final db = await _open();
    final rows = await db.query(
      'offline_cache_assets',
      columns: const <String>['file_path', 'data_json'],
      where: 'song_id = ? AND asset_type = ?',
      whereArgs: <Object?>[songId, 'lyric'],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final path = rows.first['file_path'] as String?;
    String? raw;
    if (path != null && path.isNotEmpty) {
      final file = File(path);
      if (!await file.exists()) {
        await db.delete(
          'offline_cache_assets',
          where: 'song_id = ? AND asset_type = ?',
          whereArgs: <Object?>[songId, 'lyric'],
        );
        return null;
      }
      raw = await file.readAsString();
    } else {
      raw = rows.first['data_json'] as String?;
    }
    if (raw == null) return null;
    final json = jsonDecode(raw);
    if (json is! Map<String, dynamic>) {
      throw const FormatException('Cached lyric data is not a JSON object.');
    }
    return KugouLyric(
      content: json['content'] as String? ?? '',
      decodedContent: json['decodedContent'] as String?,
      decodedKrcContent: json['decodedKrcContent'] as String?,
      translatedContent: json['translatedContent'] as String?,
      romaContent: json['romaContent'] as String?,
    );
  }

  Future<void> close() async {
    for (final handle in _partHandles.values.toList()) {
      await handle.close();
    }
    _partHandles.clear();
    final db = _database;
    if (db == null) {
      _openFuture = null;
      _initializeFuture = null;
      return;
    }
    _database = null;
    _openFuture = null;
    _initializeFuture = null;
    await db.close();
  }

  Future<int> _deleteAudioRowAndFile(
    Database db,
    OfflineAudioCacheEntry entry,
  ) async {
    await closePartHandle(entry.songId, entry.quality);
    var deletedBytes = 0;
    for (final path in <String>{entry.filePath, entry.partPath}) {
      final file = File(path);
      if (await file.exists()) {
        deletedBytes += await file.length();
        await file.delete();
      }
    }
    await db.delete(
      'offline_audio_cache',
      where: 'song_id = ? AND quality = ?',
      whereArgs: <Object?>[entry.songId, entry.quality],
    );
    return deletedBytes > 0 ? deletedBytes : entry.fileSize;
  }

  Future<bool> _hasCompleteAudio(String songId) async {
    final db = await _open();
    final rows = await db.query(
      'offline_audio_cache',
      columns: const <String>['song_id'],
      where: 'song_id = ? AND state = ?',
      whereArgs: <Object?>[songId, 'complete'],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> _promoteAssetsForSong(Database db, String songId) async {
    final rows = await db.query(
      'offline_cache_assets',
      where: 'song_id = ? AND state != ?',
      whereArgs: <Object?>[songId, 'complete'],
    );
    if (rows.isEmpty) return;
    final dataDir = await cacheDirectoryPath();
    for (final row in rows) {
      final assetType = row['asset_type']! as String;
      final sourcePath = row['file_path'] as String?;
      String? targetPath = sourcePath;
      if (sourcePath != null && sourcePath.isNotEmpty) {
        final sourceFile = File(sourcePath);
        if (await sourceFile.exists()) {
          final folder = assetType == 'artwork' ? 'artwork' : 'lyrics';
          final fileName = sourceFile.uri.pathSegments.last;
          targetPath =
              '$dataDir${Platform.pathSeparator}$folder'
              '${Platform.pathSeparator}$fileName';
          if (targetPath != sourcePath) {
            await _moveFile(sourceFile, File(targetPath));
          }
        }
      }
      await db.update(
        'offline_cache_assets',
        <String, Object?>{
          'file_path': targetPath,
          'state': 'complete',
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'song_id = ? AND asset_type = ?',
        whereArgs: <Object?>[songId, assetType],
      );
    }
  }

  Future<void> _removeStaleAssetFile(
    Database db,
    String songId,
    String assetType, {
    required String keepPath,
  }) async {
    final rows = await db.query(
      'offline_cache_assets',
      columns: const <String>['file_path'],
      where: 'song_id = ? AND asset_type = ?',
      whereArgs: <Object?>[songId, assetType],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final oldPath = rows.first['file_path'] as String?;
    if (oldPath != null && oldPath.isNotEmpty && oldPath != keepPath) {
      final oldFile = File(oldPath);
      if (await oldFile.exists()) await oldFile.delete();
    }
  }

  Future<void> _deleteAssetsForSong(Database db, String songId) async {
    final rows = await db.query(
      'offline_cache_assets',
      columns: const <String>['file_path'],
      where: 'song_id = ?',
      whereArgs: <Object?>[songId],
    );
    for (final row in rows) {
      final path = row['file_path'] as String?;
      if (path != null) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
    }
    await db.delete(
      'offline_cache_assets',
      where: 'song_id = ?',
      whereArgs: <Object?>[songId],
    );
  }

  /// Moves [source] to [destination], falling back to copy-verify-delete across
  /// different filesystems (e.g. Android `cacheDir` -> `filesDir`).
  Future<void> _moveFile(File source, File destination) async {
    await destination.parent.create(recursive: true);
    if (await destination.exists()) await destination.delete();
    try {
      await source.rename(destination.path);
    } on FileSystemException {
      final expectedLength = await source.length();
      await source.copy(destination.path);
      final actualLength = await destination.length();
      if (actualLength != expectedLength) {
        if (await destination.exists()) await destination.delete();
        throw FileSystemException(
          'Cross-directory copy length mismatch ($actualLength != $expectedLength)',
          destination.path,
        );
      }
      await source.delete();
    }
  }

  OfflineAudioCacheEntry _entryFromRow(Map<String, Object?> row) {
    final rawRanges = jsonDecode(row['ranges_json']! as String);
    if (rawRanges is! List) {
      throw const FormatException('Cached byte ranges are not a JSON list.');
    }
    final ranges = rawRanges
        .map((item) {
          if (item is! List ||
              item.length != 2 ||
              item[0] is! int ||
              item[1] is! int) {
            throw const FormatException(
              'Cached byte range has an invalid shape.',
            );
          }
          return CacheByteRange(item[0] as int, item[1] as int);
        })
        .toList(growable: false);
    return OfflineAudioCacheEntry(
      songId: row['song_id']! as String,
      quality: row['quality']! as String,
      filePath: row['file_path']! as String,
      partPath: row['part_path']! as String,
      fileSize: row['file_size']! as int,
      totalBytes: row['total_bytes'] as int?,
      ranges: ranges,
      lastPlayedAt: row['last_played_at']! as int,
      songJson: row['song_json'] as String?,
      upstreamUrl: row['upstream_url'] as String?,
      state: row['state']! as String,
      measuredLufs: (row['measured_lufs'] as num?)?.toDouble(),
      measuredPeakDb: (row['measured_peak_db'] as num?)?.toDouble(),
    );
  }

  String _cacheKey(String songId, String quality) =>
      sha256.convert(utf8.encode('$songId\u0000$quality')).toString();

  String _audioExtension(String? upstreamUrl) {
    final path = Uri.tryParse(upstreamUrl ?? '')?.path.toLowerCase() ?? '';
    for (final extension in const <String>[
      '.mp3',
      '.flac',
      '.m4a',
      '.m4b',
      '.wav',
      '.aac',
      '.ogg',
      '.opus',
      '.ape',
      '.wma',
    ]) {
      if (path.endsWith(extension)) return extension;
    }
    return '.audio';
  }

  Future<T> _withSongLock<T>(
    String songId,
    Future<T> Function() action,
  ) async {
    final previous = _songLocks[songId] ?? Future<void>.value();
    final release = Completer<void>();
    final current = release.future;
    _songLocks[songId] = current;
    await previous;
    try {
      return await action();
    } finally {
      release.complete();
      if (identical(_songLocks[songId], current)) {
        _songLocks.remove(songId);
      }
    }
  }

  String _key(String songId, String quality) => '$songId\u0000$quality';

  List<CacheByteRange> _mergeRanges(List<CacheByteRange> source) {
    if (source.isEmpty) return const <CacheByteRange>[];
    final sorted = List<CacheByteRange>.from(source)
      ..sort((a, b) => a.start.compareTo(b.start));
    final merged = <CacheByteRange>[];
    var current = sorted.first;
    for (final next in sorted.skip(1)) {
      if (next.start <= current.end) {
        current = CacheByteRange(
          current.start,
          next.end > current.end ? next.end : current.end,
        );
      } else {
        merged.add(current);
        current = next;
      }
    }
    merged.add(current);
    return merged;
  }

  String _artworkExtension(Uri uri) {
    final path = uri.path.toLowerCase();
    for (final extension in const <String>[
      '.jpg',
      '.jpeg',
      '.png',
      '.webp',
      '.gif',
    ]) {
      if (path.endsWith(extension)) return extension;
    }
    return '.image';
  }
}
