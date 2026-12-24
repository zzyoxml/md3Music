import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/providers/player_provider.dart';
import '../support/controlled_audio_service.dart';

Future<void> _pumpToPlaying(
  PlayerProvider player,
  ControlledAudioService audio,
) async {
  await player.audioReady.timeout(const Duration(seconds: 10));
  final song = Song(
    id: 'wake-autoplay-song',
    title: 'Wake Autoplay Song',
    artist: 'Artist',
    album: 'Album',
    duration: const Duration(minutes: 3),
    url: 'https://media.example/wake-autoplay.mp3',
    isOnline: true,
  );
  final playRequest = player.playSong(song);
  await audio.waitForPlaylistLoads(1);
  await audio.completeSourceLoad(0);
  await playRequest;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('用户暂停后：内部自动恢复（焦点 GAIN / 通话挂断）被闸门拦截，不再起播', () async {
    SharedPreferences.setMockInitialValues({});
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);
      expect(audio.playing, isTrue);
      expect(player.isUserPaused, isFalse);

      await player.pause();
      expect(player.isUserPaused, isTrue, reason: '用户暂停必须置 USER_PAUSED 闩锁');
      expect(audio.playing, isFalse);

      // 模拟亮屏唤醒后迟到的焦点 GAIN / 通话挂断自动恢复请求。
      final playsBefore = audio.playCommandCount;
      await player.handleAutoResumeRequest();
      expect(
        audio.playCommandCount,
        playsBefore,
        reason: '闩锁生效时不得向平台派发 play',
      );
      expect(audio.playing, isFalse, reason: '用户主动暂停后不得自动起播');
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });

  test('暂停淡出期间闩锁已生效：淡出 500ms 窗口内到达的自动恢复请求同样被拦截', () async {
    SharedPreferences.setMockInitialValues({
      'settings_pause_fade_enabled': true,
    });
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);

      final pauseFuture = player.pause();
      // pause() 第一条语句即置闩锁，此时 500ms 淡出斜坡还没走完、平台仍在出声。
      expect(player.isUserPaused, isTrue, reason: '闩锁必须在暂停淡出开始前就生效');
      final playsBefore = audio.playCommandCount;
      await player.handleAutoResumeRequest();
      expect(audio.playCommandCount, playsBefore);

      await pauseFuture;
      expect(audio.playing, isFalse);
      expect(player.isUserPaused, isTrue);
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });

  test('显式 resume() 解除闩锁：之后的内部自动恢复（非用户暂停场景）重新放行', () async {
    SharedPreferences.setMockInitialValues({});
    final audio = ControlledAudioService();
    AudioServiceLoader.setTestOverride(() async => audio);
    final player = PlayerProvider();
    try {
      await _pumpToPlaying(player, audio);

      await player.pause();
      await player.handleAutoResumeRequest();
      expect(audio.playing, isFalse);

      // 用户显式点播放：闩锁清除、恢复出声。
      await player.resume();
      expect(audio.playing, isTrue);
      expect(player.isUserPaused, isFalse, reason: '显式播放意图是闩锁唯一清除点');

      // 再次模拟「非用户暂停」：焦点中断直接把平台播放器停掉（不经过 pause()，
      // 闩锁保持 false），随后 GAIN 到达 → 自动恢复应照常放行。
      await audio.pause();
      audio.emitPlaying(false);
      expect(player.isUserPaused, isFalse);
      await player.handleAutoResumeRequest();
      expect(audio.playing, isTrue, reason: '非用户暂停的自动恢复不受闸门影响');
    } finally {
      player.dispose();
      await audio.dispose();
      AudioServiceLoader.setTestOverride(null);
    }
  });
}