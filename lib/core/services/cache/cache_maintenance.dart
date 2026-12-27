import 'dart:io';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../data/models/song.dart';
import '../../../data/repositories/local_music_repository.dart';
import '../loudness_measurement.dart';
import '../remote/remote_storage_config.dart';
import 'offline_cache_store.dart';

const MethodChannel _channel = MethodChannel(
  'com.kupod.musicdisk/cache_maintenance',
);

/// 掛上響度計算與本地曲庫，並接受系統排程（CacheMaintenanceService）的呼叫。
///
/// App 開著時由主引擎執行，沒開時由 [cacheMaintenanceMain] 的背景引擎執行，
/// 兩邊走同一套邏輯。
void configureCacheMaintenance(OfflineCacheStore store) {
  if (!Platform.isAndroid && !Platform.isWindows) return;
  store.loudnessMeasurer = measureFileLoudness;
  // 桌機沒有「充電且閒置」的時機，沿用啟動時清理、快取完成就計算。
  store.runsWithoutSchedule = Platform.isWindows;
  if (!Platform.isAndroid) return;
  store.contentSignature = (uri) =>
      _channel.invokeMethod<String>('contentSignature', {'uri': uri});
  store.localSongsLoader = () async =>
      _localFiles(await LocalMusicRepository().getSavedSongs());
  LocalMusicRepository.onSongsSaved = (songs) =>
      store.syncLocalSongs(_localFiles(songs));
  _channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'run':
        await store.runMaintenance(idle: call.arguments == true);
      case 'stop':
        store.stopMaintenance();
    }
  });
}

/// WebDAV / FTP 歌曲不在本機，不為了算響度去下載。
Map<String, String> _localFiles(List<Song> songs) => {
  for (final song in songs)
    if (!song.isOnline &&
        song.remoteType == SongRemoteType.none &&
        (song.localPath?.isNotEmpty ?? false))
      song.id: song.localPath!,
};

/// App 沒開著時的背景入口：只碰快取資料庫，不啟動播放器與介面。
@pragma('vm:entry-point')
Future<void> cacheMaintenanceMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  configureCacheMaintenance(OfflineCacheStore.instance);
  await _channel.invokeMethod<void>('ready');
}
