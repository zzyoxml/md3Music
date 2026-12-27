import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:just_audio/just_audio.dart' as just_audio;
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/data/repositories/player_state_repository.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import '../support/controlled_audio_service.dart';

Future<void> _pumpToPlaying(
  PlayerProvider player,
  ControlledAudioService audio,
) async {
  await player.audioReady.timeout(const Duration(seconds: 10));
  final song = Song(
    id: 'pause-fade-song',
    title: 'Pause Fade Song',
    artist: 'Artist',
    album: 'Album',
    duration: const Duration(minutes: 3),
    url: 'https://media.example/pause-fade.mp3',
    isOnline: true,
  );
  final playRequest = player.playSong(song);
  await audio.waitForPlaylistLoads(1);
  await audio.completeSourceLoad(0);
  await playRequest;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('恢复播放淡入：从 0.01 起步并单调升到目标音量（暂停完成后恢复）', () async {
    SharedPreferences.setMockInitialValues({
      'settings_pause_fade_enabled': true,
    });
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);
      await player.pause();
      // 清掉暂停淡出/收尾的音量写入，只看恢复淡入轨迹。
      audio.player.volumeWrites.clear();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      await player.resume();

      final writes = audio.player.volumeWrites as List<double>;
      expect(writes, isNotEmpty, reason: '恢复播放必须逐步写音量（淡入）');
      expect(writes.first, closeTo(0.01, 1e-9), reason: '起播音量必须是 0.01，不能直接满音量');
      // 0.01 起步 + 10 步 0.1..1.0 + 收尾精确再写一次 targetVolume(1.0)。
      expect(writes.length, 12);
      for (var i = 0; i < 10; i++) {
        expect(writes[i + 1], closeTo((i + 1) / 10, 1e-6));
        if (i > 0) {
          expect(writes[i + 1], greaterThanOrEqualTo(writes[i]));
        }
      }
      expect(writes[11], closeTo(1.0, 1e-9));
      expect(audio.player.volume as double, closeTo(1.0, 1e-9));
      expect(audio.playing, isTrue);
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });

  test('原生斜坡可用时：淡入只下发一次斜坡指令，动画窗口内不再逐帧写平台音量', () async {
    SharedPreferences.setMockInitialValues({
      'settings_pause_fade_enabled': true,
    });
    final audio = ControlledAudioService()
      ..supportsNativeResumeVolumeRamp = true;
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);
      await player.pause();
      audio.player.volumeWrites.clear();
      audio.nativeResumeRampStarts = 0;
      audio.nativeResumeRampCancels = 0;
      audio.nativeResumeRampLocalSteps.clear();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      await player.resume();

      // 起播前只保留一次平台 setVolume(0.01) 作为静音起点；
      // 随后的 500ms 斜坡交给原生单次指令，Dart 侧只同步本地可读音量。
      expect(audio.nativeResumeRampStarts, 1);
      expect(audio.nativeResumeRampFrom, closeTo(0.01, 1e-9));
      expect(audio.nativeResumeRampTo, closeTo(1.0, 1e-9));
      expect(audio.nativeResumeRampSteps, 10);
      expect(audio.nativeResumeRampDurationMs, 500);
      final writes = audio.player.volumeWrites as List<double>;
      expect(writes.length, 1, reason: '动画起步窗口内不应再有 10 次逐帧平台写');
      expect(writes.single, closeTo(0.01, 1e-9));
      expect(audio.nativeResumeRampLocalSteps.length, 12);
      expect(audio.nativeResumeRampLocalSteps.first, closeTo(0.01, 1e-9));
      for (var i = 0; i < 10; i++) {
        expect(audio.nativeResumeRampLocalSteps[i + 1],
            closeTo((i + 1) / 10, 1e-6));
      }
      expect(audio.nativeResumeRampLocalSteps.last, closeTo(1.0, 1e-9));
      expect(audio.nativeResumeRampCancels, 0);
      expect(audio.player.volume as double, closeTo(1.0, 1e-9));
      expect(audio.playing, isTrue);
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });

  test('原生斜坡时序：0.01 平台写入先于斜坡下发，斜坡不被迟到 setVolume 取消', () async {
    SharedPreferences.setMockInitialValues({
      'settings_pause_fade_enabled': true,
    });
    final audio = ControlledAudioService()
      ..supportsNativeResumeVolumeRamp = true;
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);
      await player.pause();
      audio.player.volumeWrites.clear();
      audio.platformEvents.clear();
      audio.nativeResumeRampStarts = 0;
      audio.nativeResumeRampCancels = 0;
      await Future<void>.delayed(const Duration(milliseconds: 100));

      // 模拟真实 just_audio：setVolume 的平台调用要经过 await _platform 才发出，
      // 而 startVolumeRamp 直接走 MethodChannel。若恢复淡入不 await 0.01 写入，
      // 斜坡会先到原生并被随后迟到的 setVolume(0.01) 取消 → 播放无声、Dart 本地却升到 1.0。
      audio.deferVolumePlatformWrites = true;
      await player.resume();

      final events = audio.platformEvents;
      final rampIndex = events.indexWhere(
        (e) => e.startsWith('setVolumeRamp'),
      );
      expect(rampIndex, greaterThan(0), reason: '原生斜坡应已下发');
      expect(
        events.take(rampIndex),
        contains('setVolume:0.01'),
        reason: '0.01 平台写入必须先于斜坡到达原生',
      );
      expect(
        events.skip(rampIndex + 1).where((e) => e.startsWith('setVolume:')),
        isEmpty,
        reason: '斜坡启动后不能再有迟到的 setVolume 写入把斜坡取消',
      );
      expect(audio.nativeRampCancelledByLateSetVolume, isFalse);
      expect(audio.nativeResumeRampStarts, 1);
      expect(audio.player.volume as double, closeTo(1.0, 1e-9));
      expect(audio.playing, isTrue);
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });

  test('duck 中恢复：先清 duck 标记，淡入终点为满音量而不是 0.5', () async {
    SharedPreferences.setMockInitialValues({
      'settings_pause_fade_enabled': true,
    });
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);
      await player.pause();
      audio.player.volumeWrites.clear();
      // 模拟 duck 标记残留：若 Provider 不先清理，目标会被读成 0.5，
      // 且 AudioService.playCommand 会启动 150ms 还原斜坡覆盖 500ms 淡入。
      audio.focusDuckFactor = 0.5;
      final prepareCallsBefore = audio.prepareUserResumeFadeCalls;

      await player.resume();

      expect(audio.prepareUserResumeFadeCalls, prepareCallsBefore + 1);
      final writes = audio.player.volumeWrites as List<double>;
      expect(writes, isNotEmpty);
      expect(writes.first, closeTo(0.01, 1e-9));
      expect(writes.last, closeTo(1.0, 1e-9), reason: '淡入终点不能被 duck 因子压成 0.5');
      expect(writes.length, 12);
      for (var i = 1; i < writes.length; i++) {
        expect(writes[i], greaterThanOrEqualTo(writes[i - 1]));
      }
      expect(writes[11], closeTo(1.0, 1e-9));
      expect(audio.playing, isTrue);
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });

  test('冷启动恢复后首次点播放：resume 重载也走 0.01 起步 + 500ms 淡入', () async {
    SharedPreferences.setMockInitialValues({
      'settings_pause_fade_enabled': true,
      'settings_restore_memory': true,
      'settings_startup_auto_play': false,
    });
    PlayerStateRepository.debugCursorFileOverride = () async => null;
    const song = Song(
      id: 'cold-start-fade-song',
      title: 'Cold Start Fade',
      artist: 'Artist',
      album: 'Album',
      duration: Duration(minutes: 3),
      url: 'https://media.example/expired-url.mp3',
      isOnline: true,
    );
    await PlayerStateRepository().saveState(
      currentSong: song,
      playlist: const [song],
      currentIndex: 0,
      position: const Duration(seconds: 42),
      loopMode: 'off',
      shuffleEnabled: false,
    );
    // 模拟冷启动早期缓存/登录尚未就绪：_restoreState 的 play:false 准备静默失败，
    // 歌曲留在队列中但 URL 被清空、平台仍 idle，点播放必须走 needsReload 分支。
    PlayerProvider.resolveLocalAudioPath = (_, _) async => null;
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await player.audioReady.timeout(const Duration(seconds: 10));
      expect(player.currentSong?.id, song.id, reason: '冷启动应恢复上次播放歌曲');
      expect(player.currentSong?.url, isNull, reason: '在线歌冷启动必须清掉过期 URL');
      expect(audio.playlistLoads, isEmpty, reason: '启动恢复只静默准备，不应自动起播');
      expect(audio.playCommandCount, 0);

      // 用户点播放时本地缓存已可用（避免单测依赖登录/网络）；仍走重载装载链路。
      PlayerProvider.resolveLocalAudioPath = (hash, quality) async =>
          hash == song.id
          ? (
              path: 'C:/tmp/cold-start-fade.mp3',
              quality: quality,
              loudnessLufs: -9.5,
              loudnessPeakDb: -1.0,
            )
          : null;
      audio.player.volumeWrites.clear();
      final prepareCallsBefore = audio.prepareUserResumeFadeCalls;

      final resumeFuture = player.resume();
      await audio.waitForPlaylistLoads(1);
      expect(player.currentSong?.loudnessLufs, -9.5, reason: '離線播放應讀回已存的響度');
      expect(player.currentSong?.loudnessPeakDb, -1.0);
      // 装载尚未完成：不能提前起播，也不能在解析等待期间空转斜坡写音量。
      expect(audio.playCommandCount, 0);
      expect(audio.player.volumeWrites, isEmpty);
      expect(audio.userResumeFadeVolumeGuard, isTrue);

      await audio.completeSourceLoad(0);
      await resumeFuture;

      expect(audio.prepareUserResumeFadeCalls, prepareCallsBefore + 1);
      expect(audio.playing, isTrue);
      expect(audio.userResumeFadeVolumeGuard, isFalse, reason: '斜坡结束后应解除音量保护');
      final writes = audio.player.volumeWrites as List<double>;
      expect(writes, isNotEmpty, reason: '重载起播后必须逐步写音量（淡入）');
      expect(writes.first, closeTo(0.01, 1e-9), reason: '重载起播前必须先压到 0.01');
      // 0.01 起点 + 10×50ms 斜坡 + 收尾精确落一次目标音量。
      expect(writes.length, 12);
      for (var i = 0; i < 10; i++) {
        expect(writes[i + 1], closeTo((i + 1) / 10, 1e-6));
        if (i > 0) {
          expect(writes[i + 1], greaterThanOrEqualTo(writes[i]));
        }
      }
      expect(writes[11], closeTo(1.0, 1e-9));
      expect(audio.player.volume as double, closeTo(1.0, 1e-9));
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
      PlayerStateRepository.debugCursorFileOverride = null;
      PlayerProvider.resolveLocalAudioPath = null;
    }
  });

  test('暂停淡出期间 isPauseFadingOut=true（音频仍在播），淡出结束清除', () async {
    SharedPreferences.setMockInitialValues({
      'settings_pause_fade_enabled': true,
    });
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);
      final volumeChanged = Completer<void>();
      audio.player.volumeChanged = volumeChanged;
      final pauseFuture = player.pause();
      await volumeChanged.future.timeout(const Duration(seconds: 2));
      expect(player.isPlaying, isFalse, reason: 'UI 暂停态仍应立即生效');
      expect(player.isPauseFadingOut, isTrue,
          reason: '淡出斜坡期间音频仍在播放，逐字歌词需继续平滑推进');
      await pauseFuture;
      expect(player.isPauseFadingOut, isFalse, reason: '淡出结束必须清除标记');
      expect(audio.playing, isFalse);
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });

  test('响歌（音量均衡衰减）暂停后恢复：淡入单调升到衰减目标，不冲顶 1.0', () async {
    SharedPreferences.setMockInitialValues({
      'settings_pause_fade_enabled': true,
    });
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);
      // 模拟响歌：均衡增益 -6dB，有效目标音量压到 0.5。
      audio.activePlaybackVolumeTargetOverride = 0.5;
      await player.pause();
      audio.player.volumeWrites.clear();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final playCommandsBefore = audio.playCommandCount;
      final resumeFuture = player.resume();
      for (var i = 0;
          i < 100 && audio.playCommandCount == playCommandsBefore;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(audio.playCommandCount, playCommandsBefore + 1);
      expect(audio.userResumeFadeVolumeGuard, isTrue,
          reason: '恢复淡入期间必须阻止异步响度路径写回正常音量');

      await resumeFuture;

      final writes = audio.player.volumeWrites as List<double>;
      expect(writes, isNotEmpty);
      expect(writes.first, closeTo(0.01, 1e-9));
      expect(writes.length, 12);
      for (var i = 1; i < writes.length; i++) {
        expect(writes[i], greaterThanOrEqualTo(writes[i - 1]));
        expect(writes[i], lessThanOrEqualTo(0.5 + 1e-9),
            reason: '衰减后的响歌淡入全程不能超过均衡目标 0.5');
      }
      expect(writes.last, closeTo(0.5, 1e-9));
      expect(audio.player.volume as double, closeTo(0.5, 1e-9));
      expect(audio.userResumeFadeVolumeGuard, isFalse);
      expect(audio.playing, isTrue);
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });

  test('响歌原生斜坡：淡入终点为均衡后的 0.5，而不是 1.0', () async {
    SharedPreferences.setMockInitialValues({
      'settings_pause_fade_enabled': true,
    });
    final audio = ControlledAudioService()
      ..supportsNativeResumeVolumeRamp = true;
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);
      audio.activePlaybackVolumeTargetOverride = 0.5;
      await player.pause();
      audio.player.volumeWrites.clear();
      audio.nativeResumeRampStarts = 0;
      audio.nativeResumeRampCancels = 0;
      audio.nativeResumeRampLocalSteps.clear();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      await player.resume();

      expect(audio.nativeResumeRampStarts, 1);
      expect(audio.nativeResumeRampFrom, closeTo(0.01, 1e-9));
      expect(audio.nativeResumeRampTo, closeTo(0.5, 1e-9));
      expect(audio.player.volumeWrites.length, 1);
      expect(audio.player.volumeWrites.single, closeTo(0.01, 1e-9));
      expect(audio.nativeResumeRampLocalSteps.length, 12);
      expect(audio.nativeResumeRampLocalSteps.last, closeTo(0.5, 1e-9));
      for (final v in audio.nativeResumeRampLocalSteps) {
        expect(v, lessThanOrEqualTo(0.5 + 1e-9));
      }
      expect(audio.player.volume as double, closeTo(0.5, 1e-9));
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });

  test('重载淡入：终点取 setUrl 之后才落定的新歌均衡目标', () async {
    SharedPreferences.setMockInitialValues({
      'settings_pause_fade_enabled': true,
    });
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);
      // 模拟平台 idle：resume 必须走 needsReload 重载分支。
      audio.emitProcessingState(just_audio.ProcessingState.idle);
      await Future<void>.delayed(Duration.zero);
      // 旧状态目标 0.5；新歌在 setUrl 期间才落定更低的 0.4。
      audio.activePlaybackVolumeTargetOverride = 0.5;
      audio.player.volumeWrites.clear();

      final resumeFuture = player.resume();
      await audio.waitForPlaylistLoads(2);
      expect(audio.userResumeFadeVolumeGuard, isTrue);
      audio.activePlaybackVolumeTargetOverride = 0.4;
      await audio.completeSourceLoad(1);
      await resumeFuture;

      final writes = audio.player.volumeWrites as List<double>;
      expect(writes, isNotEmpty);
      expect(writes.first, closeTo(0.01, 1e-9));
      expect(writes.length, 12);
      expect(writes.last, closeTo(0.4, 1e-9),
          reason: '装载前捕获的旧目标不能覆盖新歌响度');
      for (final v in writes) {
        expect(v, lessThanOrEqualTo(0.4 + 1e-9));
      }
      expect(audio.player.volume as double, closeTo(0.4, 1e-9));
      expect(audio.userResumeFadeVolumeGuard, isFalse);
      expect(audio.playing, isTrue);
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });
}
