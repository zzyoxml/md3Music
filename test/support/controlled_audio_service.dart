import 'dart:async';

import 'package:just_audio/just_audio.dart' as just_audio;

/// PlayerProvider竞态测试用服务：可控装载完成顺序，播放命令立即返回。
class ControlledAudioService {
  final _player = _ControlledAudioPlayer();
  final _positionState = StreamController<Duration>.broadcast();
  final _durationState = StreamController<Duration?>.broadcast();
  final _playerState = StreamController<just_audio.PlayerState>.broadcast();
  final _playingState = StreamController<bool>.broadcast();
  final _speedState = StreamController<double>.broadcast();
  final _crossfadingState = StreamController<bool>.broadcast();
  final _playlistWaiters = <_PlaylistWaiter>[];
  final List<Completer<void>> playlistLoads = [];
  final List<Duration?> sourceInitialPositions = [];
  int playCommandCount = 0;
  int pauseCommandCount = 0;
  int seekCount = 0;
  Duration? lastSeekPosition;
  Completer<void>? seekCompleter;
  Completer<void>? pauseCompleter;
  Completer<void>? pauseStarted;
  Object? nextSetUrlError;
  bool playing = false;
  bool autoResumeAfterLoad = false;
  bool get isCrossfading => false;

  dynamic get player => _player;
  bool get hasPlayerStateListener => _playerState.hasListener;

  Stream<Duration> get positionStream => _positionState.stream;
  Stream<Duration?> get durationStream => _durationState.stream;
  Stream<bool> get playingStream => _playingState.stream;
  Stream<just_audio.PlayerState> get playerStateStream => _playerState.stream;
  Stream<just_audio.SequenceState?> get sequenceStateStream =>
      const Stream.empty();
  Stream<double> get speedStream => _speedState.stream;
  Stream<bool> get crossfadingStream => _crossfadingState.stream;
  just_audio.ProcessingState get processingState => _player.processingState;

  /// 硬解（audio offload）让路判定要读：测试替身固定视为「音量均衡未开启」。
  bool volumeNormalizationEnabled = false;

  /// 播放層補給目前歌曲的響度。
  final List<({double? lufs, double? peakDb})> appliedLoudness = [];
  Future<void> applyMeasuredLoudness(double? lufs, {double? peakDb}) async =>
      appliedLoudness.add((lufs: lufs, peakDb: peakDb));

  /// 恢复播放淡入时读取的原始音量倍数（生产实现按音量均衡返回），替身固定 1.0。
  double get originalVolumeScale => 1.0;

  /// 焦点中断 duck 因子（测试可主动设为 0.5 模拟 duck 中恢复）。
  double focusDuckFactor = 1.0;

  /// 记录 Provider 在恢复淡入前是否调用了状态清理。
  int prepareUserResumeFadeCalls = 0;

  /// 当前活动播放器应输出的有效音量；测试可注入音量均衡衰减模拟响歌压低。
  ///
  /// 为 null 时按 `userVolume × originalVolumeScale × focusDuckFactor` 计算，
  /// 与无音量均衡时的行为一致。
  double? activePlaybackVolumeTargetOverride;
  double userVolume = 1.0;
  double get activePlaybackVolumeTarget =>
      activePlaybackVolumeTargetOverride ??
      userVolume * originalVolumeScale * focusDuckFactor;

  /// 与 AudioService 对齐：恢复淡入窗口的音量保护开关（测试记录调用值）。
  bool userResumeFadeVolumeGuard = false;
  int _resumeFadeGuardToken = 0;
  int _nextResumeFadeGuardToken = 0;

  int beginUserResumeFadeVolumeGuard() {
    final token = ++_nextResumeFadeGuardToken;
    _resumeFadeGuardToken = token;
    userResumeFadeVolumeGuard = true;
    return token;
  }

  void endUserResumeFadeVolumeGuard(int token) {
    if (_resumeFadeGuardToken != token) return;
    _resumeFadeGuardToken = 0;
    userResumeFadeVolumeGuard = false;
  }

  /// 与 AudioService 对齐：清掉 duck 标记（不写音量），使随后的目标读取为 1.0。
  void prepareUserResumeFade() {
    prepareUserResumeFadeCalls++;
    focusDuckFactor = 1.0;
  }

  /// 与 AudioService 对齐：可开关「原生淡入斜坡」能力，模拟 Android 单次下发。
  bool supportsNativeResumeVolumeRamp = false;
  int nativeResumeRampStarts = 0;
  int nativeResumeRampCancels = 0;
  double? nativeResumeRampFrom;
  double? nativeResumeRampTo;
  int? nativeResumeRampSteps;
  int? nativeResumeRampDurationMs;

  /// 原生斜坡接管期间 Provider 只同步本地可读音量，不应写入 volumeWrites。
  final List<double> nativeResumeRampLocalSteps = [];

  Future<bool> startNativeResumeVolumeRamp({
    required double fromVolume,
    required double toVolume,
    required int steps,
    required int durationMs,
  }) async {
    if (!supportsNativeResumeVolumeRamp) return false;
    nativeResumeRampStarts++;
    nativeResumeRampFrom = fromVolume;
    nativeResumeRampTo = toVolume;
    nativeResumeRampSteps = steps;
    nativeResumeRampDurationMs = durationMs;
    _player.volume = fromVolume;
    _player.platformEvents.add('setVolumeRamp:$fromVolume->$toVolume');
    _player.nativeRampActive = true;
    _player.nativeVolume = fromVolume;
    return true;
  }

  void setResumeFadeVolumeLocal(double volume) {
    _player.volume = volume;
    nativeResumeRampLocalSteps.add(volume);
  }

  void cancelNativeResumeVolumeRamp() {
    nativeResumeRampCancels++;
    _player.platformEvents.add('cancelVolumeRamp');
    _player.nativeRampActive = false;
  }

  /// 测试用：模拟真实 just_audio setVolume 的平台写入延后到微任务。
  set deferVolumePlatformWrites(bool value) =>
      _player.deferVolumePlatformWrites = value;
  List<String> get platformEvents => _player.platformEvents;
  bool get nativeRampCancelledByLateSetVolume =>
      _player.nativeRampCancelledByLateSetVolume;
  double get nativeVolume => _player.nativeVolume;

  Future<void> init() async {}
  Future<void> setLoopMode(just_audio.LoopMode _) async {}
  Future<void> setShuffleModeEnabled(bool _) async {}
  Future<void> setIgnoreAudioFocus(bool _) async {}
  void setInterruptionMode(Object _) {}
  double? lastSetVolume;
  Future<void> setVolume(double v) async {
    userVolume = v.clamp(0.0, 1.0);
    lastSetVolume = userVolume;
  }
  Future<void> pause() async {
    pauseCommandCount++;
    if (!(pauseStarted?.isCompleted ?? true)) pauseStarted!.complete();
    final completer = pauseCompleter;
    if (completer != null) await completer.future;
    final wasPlaying = playing;
    playing = false;
    _player.playing = false;
    if (autoResumeAfterLoad && wasPlaying) _playingState.add(false);
  }

  Future<void> seek(Duration position) async {
    seekCount++;
    lastSeekPosition = position;
    final completer = seekCompleter;
    if (completer != null) await completer.future;
  }

  void abortCrossfade({bool keepVolume = false}) {}
  void discardPreparedCrossfade() {}
  Future<void> resetAutomixRate(double _) async {}

  Future<void> playCommand({
    void Function(Object error, StackTrace stackTrace)? onError,
  }) async {
    playCommandCount++;
    playing = true;
    _player.playing = true;
    _player.platformEvents.add('play');
  }

  Future<void> setPlaylist(
    List<just_audio.UriAudioSource> _, {
    int startIndex = 0,
    Duration? initialPosition,
    double? loudnessLufs,
    double? loudnessPeakDb,
  }) {
    sourceInitialPositions.add(initialPosition);
    return _beginLoad();
  }

  /// [tag]：just_audio `setUrl` 的媒体元数据（生产实现带该形参——fork 用它补
  /// vivo 原子随身听/锁屏身份，见 `audio_service_io.dart` 的 setUrl）。
  ///
  /// **必须与生产签名保持同步**：`PlayerProvider` 以 `dynamic` 调用本替身，
  /// 少一个形参就抛 `NoSuchMethodError`，而该异常在加载链路里被静默吞掉
  /// （诊断日志只剩 `load.end outcome=exception errorClass=NoSuchMethodError`），
  /// 表现为「音源永不装载 → `waitForPlaylistLoads` 永久等待 → 用例挂到 10 分钟」。
  Future<void> setUrl(
    String _, {
    double? loudnessLufs,
    double? loudnessPeakDb,
    Duration? initialPosition,
    dynamic tag,
  }) {
    sourceInitialPositions.add(initialPosition);
    final error = nextSetUrlError;
    nextSetUrlError = null;
    if (error != null) return Future<void>.error(error);
    return _beginLoad();
  }

  Future<void> completeSourceLoad(int index) async {
    playlistLoads[index].complete();
    if (autoResumeAfterLoad) {
      // 模拟平台在「播放中 setAudioSource」完成后保留旧 playWhenReady。
      playing = true;
      _player.playing = true;
      _playingState.add(true);
    }
    if (index == playlistLoads.length - 1) {
      _player.processingState = just_audio.ProcessingState.ready;
      _playerState.add(
        just_audio.PlayerState(false, just_audio.ProcessingState.ready),
      );
    }
  }

  void emitPlaying(bool playing) {
    this.playing = playing;
    _player.playing = playing;
    _playingState.add(playing);
  }

  void emitPosition(Duration position) => _positionState.add(position);

  /// 时长上报（durationStream）：位置兜底判定 `_position >= _duration`
  /// 需要替身给出非零时长，真实 ExoPlayer 在时长就绪后会推一次。
  void emitDuration(Duration duration) => _durationState.add(duration);

  void setDiagnosticSnapshot({
    required Duration position,
    required Duration bufferedPosition,
    required double speed,
  }) {
    _player.position = position;
    _player.bufferedPosition = bufferedPosition;
    _player.speed = speed;
  }

  void emitPlayerState() => _playerState.add(
    just_audio.PlayerState(_player.playing, _player.processingState),
  );

  /// 直接驱动平台处理态并推一次 playerState 事件（装载 / 缓冲 / 播完档位）。
  void emitProcessingState(just_audio.ProcessingState state) {
    _player.processingState = state;
    _playerState.add(just_audio.PlayerState(_player.playing, state));
  }

  /// 模拟平台自然播完：同步 processingState 后在 playerStateStream 上吐一次
  /// completed，走 PlayerProvider 真实的 `_handlePlaybackCompleted` 通路。
  void emitCompleted() {
    _player.processingState = just_audio.ProcessingState.completed;
    _playerState.add(
      just_audio.PlayerState(_player.playing, just_audio.ProcessingState.completed),
    );
  }

  void emitSpeed(double speed) {
    _player.speed = speed;
    _speedState.add(speed);
  }

  /// 驱动交叉淡化状态流（等价生产实现里斜坡起止 / abort 的 `_setCrossfading`）。
  void emitCrossfading(bool active) => _crossfadingState.add(active);

  void emitError(just_audio.PlayerException error) {
    _player.emitError(error);
  }

  Future<void> dispose() async {
    await _positionState.close();
    await _durationState.close();
    await _playingState.close();
    await _speedState.close();
    await _crossfadingState.close();
    await _playerState.close();
    await _player.dispose();
  }

  Future<void> _beginLoad() {
    final load = Completer<void>();
    playlistLoads.add(load);
    _player.processingState = just_audio.ProcessingState.loading;
    _playerState.add(
      just_audio.PlayerState(false, just_audio.ProcessingState.loading),
    );
    for (final waiter in List<_PlaylistWaiter>.from(_playlistWaiters)) {
      if (playlistLoads.length >= waiter.target) {
        _playlistWaiters.remove(waiter);
        waiter.completer.complete();
      }
    }
    return load.future;
  }

  Future<void> waitForPlaylistLoads(int count) {
    if (playlistLoads.length >= count) return Future<void>.value();
    final completer = Completer<void>();
    _playlistWaiters.add(_PlaylistWaiter(count, completer));
    return completer.future;
  }
}

class _ControlledAudioPlayer {
  final _errors = StreamController<just_audio.PlayerException>.broadcast(
    sync: true,
  );
  Stream<just_audio.PlayerException> get errorStream => _errors.stream;
  bool playing = false;
  Duration position = Duration.zero;
  Duration bufferedPosition = Duration.zero;
  double speed = 1.0;
  double volume = 1;
  /// 按写入顺序记录每次 setVolume 的值（暂停淡出/恢复淡入轨迹断言用）。
  final List<double> volumeWrites = [];
  Completer<void>? volumeChanged;

  /// 平台侧事件时序（模拟 MethodChannel 到达原生播放器的顺序）。
  final List<String> platformEvents = [];

  /// 为 true 时模拟真实 just_audio：setVolume 的平台写入延后到微任务才落地。
  bool deferVolumePlatformWrites = false;

  /// 原生斜坡是否仍在运行；若斜坡启动后又收到 setVolume，则被取消。
  bool nativeRampActive = false;
  bool nativeRampCancelledByLateSetVolume = false;
  double nativeVolume = 1;

  Future<void> setVolume(double value) {
    volume = value;
    volumeWrites.add(value);
    final changed = volumeChanged;
    if (changed != null && !changed.isCompleted) changed.complete();
    if (deferVolumePlatformWrites) {
      return Future<void>.microtask(() => _applyPlatformVolume(value));
    }
    _applyPlatformVolume(value);
    return Future<void>.value();
  }

  void _applyPlatformVolume(double value) {
    nativeVolume = value;
    platformEvents.add('setVolume:$value');
    if (nativeRampActive) {
      nativeRampActive = false;
      nativeRampCancelledByLateSetVolume = true;
    }
  }

  void emitError(just_audio.PlayerException error) => _errors.add(error);

  Future<void> dispose() => _errors.close();

  void seek(Duration _) {}
  just_audio.ProcessingState processingState = just_audio.ProcessingState.ready;
}

class _PlaylistWaiter {
  final int target;
  final Completer<void> completer;

  const _PlaylistWaiter(this.target, this.completer);
}
