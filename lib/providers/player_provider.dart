import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:just_audio/just_audio.dart' as just_audio;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/build_flags.dart';
import '../core/services/artwork_quality_gate.dart';
import '../core/services/audio_offload_service.dart';
import '../core/services/accompany/accompany_source.dart';
import '../core/services/accompany_mix.dart';
import '../core/services/stem_separation_service.dart';
import '../core/services/audio_service.dart';
import '../core/services/audio_service_io.dart'
    hide AudioService, createAudioSource;
import '../core/services/automix/automix_analysis.dart';
import '../core/services/automix/automix_analysis_store.dart';
import '../core/services/automix/automix_analyzer.dart';
import '../core/services/automix/automix_planner.dart';
import '../core/services/audio_source_load_deadline.dart';
import '../core/services/desktop_lyric_service.dart';
import '../core/services/diagnostic_logger.dart';
import '../core/services/equalizer_service.dart';
import '../core/services/home_widget_service.dart';
import '../core/services/lyricon_provider_service.dart';
import '../core/services/notification_position_gate.dart';
import '../core/services/listening_grade_service.dart';
import '../core/services/listen_report_service.dart';
import '../core/services/listen_stats_record_service.dart';
import '../core/services/playback_duration_tracker.dart';
import '../core/services/media_notification_service.dart';
import '../core/services/windows_audio_output_device_service.dart';
import '../core/services/play_history_sync_service.dart';
import '../core/services/wakelock_service.dart';
import '../core/services/media_store_service.dart';
import '../core/services/spectrum_service.dart';
import '../core/services/usb_audio_service.dart';
import '../core/services/direct_pcm_service.dart';
import '../core/services/output_mode_coordinator.dart';
import '../core/services/remote/playback_headers.dart';
import '../core/services/remote/remote_download_cache.dart';
import '../core/services/remote/remote_storage_config.dart';
import '../core/services/remote/remote_storage_repository.dart';
import '../core/services/viper_master_service.dart';
import '../core/services/volume_normalization_service.dart';
import '../data/models/song.dart';
import '../modules/player/comments_view.dart';
import '../modules/player/song_accompany_sheet.dart';
import '../modules/player/song_ranking_sheet.dart';
import '../modules/player/mv_player_page.dart';
import '../core/utils/app_toast.dart';
import '../core/utils/audio_format_utils.dart';
import '../core/utils/local_lyric_loader.dart';
import '../core/utils/lyric_identity.dart';
import '../utils/live_filter.dart';
import '../data/repositories/history_repository.dart';
import '../data/repositories/player_state_repository.dart';
import '../data/repositories/settings_repository.dart';
import '../data/repositories/song_match_repository.dart';
import 'song_match_provider.dart';
import '../main.dart';
import '../services/kugou_server.dart';

import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';

import 'favorites_provider.dart';
import 'kugou_provider.dart';
import 'lyric_selection_controller.dart';
import 'crossfade_preparation_ticket.dart';
import 'playback_request_gate.dart';
import 'playback_progress_gate.dart';
import 'playback_error_event_gate.dart';
import 'playback_recovery_flight.dart';
import 'playback_recovery_budget.dart';
import 'position_rewind_gate.dart';
import 'playback_stall_policy.dart';
import 'playlist_prefetch_ticket.dart';
import 'song_metadata_change.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_models.dart';

enum AppLoopMode { off, one, all }

/// 播放器底部模式键对外呈现的五种播放模式（点按循环与长按直选共用同一口径）。
enum PlayerPlayMode { off, all, one, shuffle, heartbeat }

/// 睡眠定时模式（与倒计时互斥，同一时刻只保留一种）。
enum SleepTimerMode {
  /// 未启用。
  off,

  /// 倒计时：到点自动暂停。
  countdown,

  /// 「定时结束后播完当前歌曲」的到点等待态：定时已到点但**不打断**当前
  /// 播放，等正在播的这首自然播完（下一个正常 completed）时再暂停
  /// （见 _handlePlaybackCompleted）。
  endOfTrack,
}

const Duration kAudioSourceLoadDeadline = Duration(seconds: 15);

enum _PlaybackRequestCancellationSource {
  userPause,
  seekGesturePause,
  userStop,
  providerDispose,
}

/// 描述播放请求阶段；accepted只代表命令已派发，真实进度由位置流单独确认。
enum _PlaybackRequestResult { accepted, prepared, canceled, failed }

extension on _PlaybackRequestResult {
  bool get succeeded =>
      this == _PlaybackRequestResult.accepted ||
      this == _PlaybackRequestResult.prepared;
}

class _PlayerProviderDisposed implements Exception {
  const _PlayerProviderDisposed();
}

/// 队列排序维度（播放列表面板的排序菜单）。
/// [queue] = 保持当前播放顺序，即不排序。
enum PlaylistSortBy { queue, title, duration }

enum AudioQuality {
  standard('128', '标准音质'),
  high('320', '高音质'),
  flac('flac', '无损音质'),
  hires('high', 'Hi-Res'),
  // 蝰蛇母带（等级 101，需实验开关 + VIP；关闭实验开关时请求侧钳回 Hi-Res）
  viper('viper_tape', '蝰蛇母带');

  const AudioQuality(this.value, this.label);
  final String value;
  final String label;
}

/// 旧版本 SharedPreferences 中存储的音质值 → 当前 AudioQuality.value 映射。
/// 升级后首次读取时自动转换，避免遗留值导致回退到标准音质。
/// 注意：高音质的 API 码是 '320'（KuGou SongQuality 合法值），
/// 早期版本误用 'hq'，这里把遗留的 'hq' 映射到 '320'。
const _legacyQualityMap = <String, String>{
  'hq': '320',
  'sq': 'flac',
  'standard': '128',
  'hires': 'high',
};

/// 将Provider内部错误收敛为可展示文案，避免原始异常、URL或平台细节进入UI。
String? safePlaybackErrorMessage(String? error) {
  if (error == null || error.isEmpty) return null;
  return switch (error) {
    '该章节为 听书VIP单独付费内容' => '该听书章节需要单独购买',
    '无法获取播放链接' => '无法获取播放链接，请重试',
    '播放失败，请检查网络' => '播放失败，请检查网络后重试',
    '播放恢复失败，请稍后重试' => '播放恢复失败，请重试',
    '无法获取云盘播放链接' => '无法获取云盘播放链接，请重试',
    '音频引擎尚未就绪' => '播放器尚未就绪，请重试',
    _ => '播放失败，请重试',
  };
}

/// 冷启动恢复播放状态时置 true：让 MiniPlayer 首次出现「直接满显示、不播放入场动画」，
/// 避免启动期入场动画偶发未完整淡出、背景色遮罩残留导致内容偏灰。由 MiniPlayer 消费后清零。
bool kMiniPlayerSkipNextEntrance = false;

class PlayerProvider extends ChangeNotifier with WidgetsBindingObserver {
  Timer? _idleKeepaliveStopTimer;
  int _idleKeepaliveStopTimerGeneration = 0;
  bool _idleKeepaliveEligible = false;
  static int _nextDiagnosticSessionId = 0;
  final String _diagnosticSessionId = (++_nextDiagnosticSessionId)
      .toRadixString(36);
  int? _diagnosticPlaybackRequest;
  int? _completionReadyRequest;
  int? _handledCompletedRequest;
  final _playbackProgressGate = PlaybackProgressGate();
  Stopwatch? _diagnosticRequestClock;

  String? _diagnosticTrackIdentity(Song? song) {
    if (song == null) return null;
    return sha256.convert(utf8.encode(song.id)).toString().substring(0, 12);
  }

  void _logPlaybackEvent(
    String event, {
    int? request,
    Song? song,
    String entry = 'player_provider',
    String? outcome,
    Duration? elapsed,
    Object? error,
    String? source,
    bool? retryable,
    int? attempt,
    Map<String, int>? resources,
    Map<String, Object?>? details,
    int? queueLength,
    int? queueIndex,
  }) {
    var engine = 'main';
    try {
      engine = (_audioService?.diagnosticActiveEngine as String?) ?? 'main';
    } catch (_) {}
    final fields = <String, Object?>{
      'event': event,
      'session': _diagnosticSessionId,
      if (request != null) 'request': request,
      'entry': entry,
      if (song != null) 'track': _diagnosticTrackIdentity(song),
      if (song != null)
        'source':
            source ??
            (song.isOnline
                ? 'online'
                : song.isCloud
                ? 'cloud'
                : 'local'),
      'engine': engine,
      if (outcome != null) 'outcome': outcome,
      if (elapsed != null) 'elapsedMs': elapsed.inMilliseconds,
      if (error != null) 'errorClass': error.runtimeType.toString(),
      if (retryable != null) 'retryable': retryable,
      if (attempt != null) 'attempt': attempt,
      if (resources != null) 'resources': resources,
      if (details != null) ...details,
      if (queueLength != null) 'queueLength': queueLength,
      if (queueIndex != null) 'queueIndex': queueIndex,
    };
    DiagnosticLogger.instance.info('[Playback] ${jsonEncode(fields)}');
  }

  /// 给平台音源装载设用户等待截止；超时不假装取消原生IO，迟到结算单独记账。
  Future<bool> _runAudioSourceLoad(
    Future<void> Function() load, {
    required int? request,
    required Song? song,
    String entry = 'player_provider',
  }) async {
    // 新音源装载/缓冲期间，播放页封面只保留 400 档；ready 后再允许高清升级。
    artworkHighResolutionAllowed.value = false;
    final timer = Stopwatch()..start();
    _logPlaybackEvent('load.begin', request: request, song: song, entry: entry);
    try {
      await AudioSourceLoadDeadline.run<void>(
        load,
        timeout: _audioSourceLoadTimeout,
        onDeadline: () => _logPlaybackEvent(
          'load.deadlineExceeded',
          request: request,
          song: song,
          entry: entry,
          outcome: 'cleanupPending',
          elapsed: timer.elapsed,
          retryable: true,
          error: AudioSourceLoadDeadlineExceeded(_audioSourceLoadTimeout),
        ),
        onLateSettlement: ({required succeeded, error}) => _logPlaybackEvent(
          'load.cleanup.settled',
          request: request,
          song: song,
          entry: entry,
          outcome: succeeded
              ? 'loaded_after_deadline'
              : 'failed_after_deadline',
          elapsed: timer.elapsed,
          error: error,
        ),
      );
      _logPlaybackEvent(
        'load.end',
        request: request,
        song: song,
        entry: entry,
        outcome: 'ready',
        elapsed: timer.elapsed,
      );
      return request == null
          ? _currentSong?.id == song?.id
          : _isPlaybackRequestCurrent(request);
    } catch (error) {
      final playerError = error is just_audio.PlayerException ? error : null;
      final httpStatusCode = playerError?.httpStatusCode;
      final canAutomaticallyRetry = playerError == null
          ? error is AudioSourceLoadDeadlineExceeded
          : shouldAutomaticallyRetryPlatformPlaybackError(
              isAndroid: _isAndroidPlatform,
              errorCode: playerError.code,
              httpStatusCode: httpStatusCode,
            );
      if (playerError != null) {
        _autoRecoveryBlockedByPlatformError = !canAutomaticallyRetry;
      }
      final httpFailureKind = httpStatusCode == null
          ? null
          : classifyPlaybackSourceHttpFailure(httpStatusCode);
      _logPlaybackEvent(
        'load.end',
        request: request,
        song: song,
        entry: entry,
        outcome: error is AudioSourceLoadDeadlineExceeded
            ? 'deadlineExceeded'
            : httpFailureKind == null
            ? 'exception'
            : 'source_http_${httpStatusCode}_${httpFailureKind.name}',
        elapsed: timer.elapsed,
        error: error,
        retryable: canAutomaticallyRetry,
        resources: <String, int>{
          if (playerError != null) 'platformErrorCode': playerError.code,
          if (playerError?.androidExoType != null)
            'androidExoType': playerError!.androidExoType!,
        },
      );
      // 硬解初始化/写入失败（Media3 会自动关 offload 重试）：不当作播放失败，
      // 不落「播放失败」提示、不触发换源重试，只交给硬解服务记一次平台回退。
      if (playerError != null &&
          (playerError.code == 5003 || playerError.code == 5004)) {
        AudioOffloadService.instance.notePlatformFallback();
        return false;
      }
      final ownsCurrentSong = request == null
          ? _currentSong?.id == song?.id
          : _isPlaybackRequestCurrent(request);
      if (ownsCurrentSong && !_isDisposed) {
        // 装载失败：先尝试曲库 MV 音轨兜底（成功即已接管播放，不置失败态）
        if (await _tryMvAudioFallback(song, request: request)) return true;
        _completionReadyRequest = null;
        _isPlaying = false;
        _isResolvingUrl = false;
        _playbackNotReady = error is AudioSourceLoadDeadlineExceeded;
        // 网络类失败交自愈会话（自动重试 / 耗尽后 toast）；
        // 本地文件缺失等确定性问题维持常驻错误条。
        _failResolution(song, '播放失败，请重试');
        notifyListeners();
        try {
          _updateNotification();
        } catch (_) {}
      }
      return false;
    }
  }

  void _logPlaybackResourceSnapshot() {
    int audioPlayers = 0;
    try {
      audioPlayers = (_audioService?.diagnosticPlayerCount as int?) ?? 0;
    } catch (_) {}
    final subscriptions = <Object?>[
      _connectivitySub,
      _positionSubscription,
      _durationSubscription,
      _playingSubscription,
      _playerStateSubscription,
      _sequenceStateSubscription,
      _playerErrorSubscription,
      _speedSubscription,
    ].where((subscription) => subscription != null).length;
    _logPlaybackEvent(
      'resource.snapshot',
      request: _diagnosticPlaybackRequest,
      song: _currentSong,
      resources: {
        'audioPlayers': audioPlayers,
        'providerSubscriptions': subscriptions,
      },
    );
  }

  // 播放源开始/停止时的旁路回调。默认不注入，均为空操作。
  static Future<String?> Function(String hash, String quality)?
  resolveLocalAudioPath;
  static Future<String?> Function(String hash)? resolveLocalArtworkPath;
  static void Function(Song song, String quality, String url)?
  onPlaybackSourceStarted;
  static void Function(String hash)? onPlaybackSourceStopped;
  static Future<String?> Function(String hash, String audioUrl)?
  extractEmbeddedArtwork;

  Song? _currentSong;
  bool _isPlaying = false;

  /// 用户主动暂停闩锁（`PlayIntent.USER_PAUSED` 的 Dart 侧事实源）。
  ///
  /// 只有用户显式起播（[_issuePlaybackRequest]：resume / playSong / next /
  /// previous / playFromSearch / retry 等）才清除；[pause] / 停止语义置位。
  /// 内部自动恢复路径（焦点 GAIN、通话挂断、后台失败重试等）必须经
  /// [handleAutoResumeRequest] / [_retryFailedPlayback] 的闸门，命中闩锁
  /// 一律拒绝——否则「后台暂停 → 息屏深睡 → 亮屏唤醒」后，一条迟到的内部
  /// 恢复事件就能把用户暂停的播放器重新拉起（唤醒自动起播）。
  bool _userPaused = false;

  /// 当前是否处于「用户主动暂停」状态（见 [_userPaused]）。
  bool get isUserPaused => _userPaused;

  /// 暂停淡出（音量斜坡）正在进行中。
  ///
  /// 暂停时 UI 的 [isPlaying] 会乐观地立刻置 false，但开启「暂停淡入淡出」后
  /// 音频实际还会继续播放约 500ms 才真正暂停。逐字歌词等按音频进度推进的
  /// 组件需要用 `isPlaying || isPauseFadingOut` 判断，否则淡出窗口内帧时钟会
  /// 提前冻结、只能等 5Hz 权威位置硬跳，表现为「暂停后逐字动画一下一下地卡」。
  bool _isPauseFadingOut = false;
  Duration _position = Duration.zero;
  Duration? _failedPlaybackPosition;
  Duration _lastNonZeroPlatformPosition = Duration.zero;
  String? _lastNonZeroPositionSongId;

  /// 用户最近一次 seek 的目标位置（按歌曲隔离的乐观值）。
  ///
  /// 高音质（无损/Hi-Res）seek 到远端落点后需要重新缓冲，慢网下容易被 CDN
  /// 限速看门狗误判换源；而 seek 流程的 `resume() → _issuePlaybackRequest()`
  /// 会清空 [_lastNonZeroPlatformPosition]，装载窗口内平台又只上报 0——换源
  /// 断点因此算出 0，从 0:00 重播。在 seek 落地（平台上报追上目标）之前，
  /// [_stallRecoveryPosition] 优先取本值兜底。
  Duration _lastSeekTarget = Duration.zero;
  String? _lastSeekTargetSongId;

  /// 装载窗口内被 seek 覆盖的落点（含歌曲 id）。
  ///
  /// fork 的 just_audio 在 `ProcessingState.loading` 分支会**静默丢弃** seek，
  /// 丢弃前还会清掉在途装载的 initialPosition（见铁律 18）。这里先把落点记账，
  /// 装载成功后由 [_setUrlAndPlay] 补一次平台 seek，不依赖 initialPosition 存活。
  Duration? _pendingSeek;
  String? _pendingSeekSongId;
  Duration? _duration;
  List<Song> _playlist = [];
  List<Song> _originalPlaylist = [];
  // 当前队列的来源歌单 id（globalCollectionId ?? id 口径）：仅内存、不持久化。
  // 「以歌单为单位整单播放」的入口（playPlaylist / playOnlinePlaylist /
  // playCloudPlaylist）显式传入时标记；单曲、搜索、FM 等其余队列替换一律
  // 置 null（无来源）。歌单内切歌/上一首/下一首/随机、暂停均不变更本标记。
  String? _playingSourcePlaylistId;
  int _currentIndex = -1;
  AppLoopMode _loopMode = AppLoopMode.off;
  bool _shuffleEnabled = false;

  /// 心动模式（对齐 NeriPlayer）：下一首不看队列，以当前歌为种子向酷狗私人 FM 推荐要一首接着放。
  bool _heartbeatEnabled = false;

  /// 进入心动模式前的原队列：退出时还原，避免把用户挑好的歌单换成推荐列表。
  List<Song>? _heartbeatRestoredPlaylist;
  int _heartbeatRestoredIndex = 0;

  /// 心动代次：每次进入/退出自增，用来丢弃已退出心动的迟到推荐响应。
  int _heartbeatGeneration = 0;

  /// 模式切换串行队列：防止连点/长按与点按并发交错改写队列与循环状态。
  Future<void> _modeSwitchTail = Future<void>.value();
  double _volume = 1.0;
  double _speed = 1.0;
  bool _isResolvingUrl = false;
  int? _manualRetryRequest;
  String? _resolveError;
  // 网络恢复/前后台事件合并为同一当前歌曲恢复任务。
  final PlaybackRecoveryFlight _retryFailedFlight = PlaybackRecoveryFlight();
  final PlaybackRecoveryBudget _failedRecoveryBudget;
  bool _isAppBackgrounded = false;
  // 后台失败恢复使用有限退避预算，耗尽后等待前台/用户/网络状态改变。
  Timer? _retryFailedTimer;
  // —— 网络类失败的自愈会话 ——
  // 「有网但 API 不通」或断网导致的解析失败不再向 UI 投放红色错误条：
  // 会话内按短退避自动重试（或等网络恢复事件续播），预算耗尽只 toast 一次，
  // 不留需要用户点击的重试控件。确定性失败（鉴权/付费章节）不进会话。
  /// 处于自愈会话的歌曲 id；会话期间 UI 隐藏常驻错误条。
  String? _networkRecoverySongId;

  /// 本会话是否已 toast 过「网络失败」，防止重复提示刷屏。
  bool _networkFailureToasted = false;

  /// 自动恢复任务是否在途。用于区分「用户触发的失败」与「自动重试链内的
  /// 失败」：只有前者重新起 kick，避免自动链自我放大成风暴。
  bool _autoRecoveryActive = false;
  AudioQuality _audioQuality = AudioQuality.standard;
  // 音质降级提示开关（设置→播放→音质降级提示）。默认关闭。
  bool _showQualityDowngradeToast = false;

  // 「音频播放失败时尝试 MV 音频」开关（设置→音质与输出）。默认关闭。
  // 开启后：当前在线歌曲拿不到播放地址、或播放/装载/异步播放报错时，
  // 尝试用该歌曲关联的曲库 MV 音轨兜底（对齐 EchoMusic tryMvAudioFallback）。
  bool _mvAudioFallbackEnabled = false;
  // 当前播放的是否为 MV 兜底音轨（UI 音质胶囊据此显示「MV」）。
  bool _isPlayingMvAudio = false;
  // 已尝试过 MV 兜底的播放请求代次，防止同一请求重复查询/起播。
  int? _mvFallbackAttemptedRequest;
  // MV 兜底失败原因（仅入诊断日志，不直接展示给用户）。
  String _mvAudioFallbackFailureReason = '';

  // 「关闭本地音乐评论区」开关（设置→播放→关闭本地音乐评论区）。默认开启：
  // 开启时本地歌曲不显示播放器评论 tab，也不提供「看评论」入口。
  bool _closeLocalMusicComments = true;
  // 当前网络是否为 WiFi（移动数据等非 Wi-Fi 视为 false）。默认 true：
  // 启动瞬间网络未就绪/桌面开发环境等无蜂窝网时按 WiFi 音质取，随后由
  // 网络探测/监听刷新。
  bool _isWifiNetwork = true;
  // 上一次网络可用状态（用于感知「断网→恢复」转变）。默认 true：启动时假定有网络。
  bool _lastHasNetwork = true;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  // 当前在线歌曲实际播放的音质标签（降级后可能与用户设置不同）。
  // 每次成功获取播放链接时由 result.quality 更新；切歌或切换音质时重置。
  String? _actualPlayingQuality;
  // 预取 url 对应的实际音质（songId -> quality）。
  // 播歌单时会把后面几首的 url 一次性预取好；若之后用户切换了音质，这些 url
  // 仍是旧音质的，切歌时必须重新解析，否则会静默播放旧音质（"切了 Hi-Res
  // 却还在播标准音质"）。
  final Map<String, String> _prefetchedUrlQuality = {};
  int _queueRevision = 0;
  final Set<String> _prefetchRequestsInFlight = {};

  // —— 睡眠定时（到点自动暂停） ——
  // 用 wall clock（DateTime.now()）计算剩余时间，避免 Timer 漂移；
  // App 被杀后失效（无后台服务），符合"不持久化"决策。
  DateTime? _sleepTimerEndTime;
  Timer? _sleepTimerTicker;

  // 当前睡眠定时模式。倒计时与「到点后播完当前歌曲」由同一字段表达：
  // countdown = 倒计时进行中；endOfTrack = 已到点且不打断，等当前曲播完。
  // endOfTrack 由倒计时到点进入（一次性），用户取消勾选或关闭定时时撤销。
  SleepTimerMode _sleepTimerMode = SleepTimerMode.off;

  // 「定时结束后播完当前歌曲」的用户勾选偏好。true 时定时到点不再立即暂停，
  // 而是进入 endOfTrack 等待态；该偏好到点后保留，供下一次定时沿用。
  bool _stopAfterTimerEnds = false;

  // 「结束后减少待机耗电」的用户勾选偏好。true 时定时到点（含 endOfTrack
  // 播完收尾）在停播之后继续走退出序列（停本地服务 + 结束任务），不驻留后台。
  // 偏好持久化在 SettingsRepository；定时本身不跨进程存续（见上方注释），
  // 内存字段由弹层切换时同步（弹层打开时还有一次冷启动回读，见
  // showSleepTimerSheet），到点行为以本字段为准。「关闭定时」不重置本偏好，
  // 与持久化值保持一致（区别于仅会话内有效的 _stopAfterTimerEnds）。
  bool _killBackgroundOnTimerEnd = false;

  // —— 在线歌曲异常结束重试限制 ——
  // 当在线歌曲播放不足 80% 就触发 completed 时（URL 过期 / 流中断），
  // 最多重试 _maxAbnormalRetries 次；超过后跳过该歌曲，避免死循环。
  static const int _maxAbnormalRetries = 3;
  int _abnormalEndRetries = 0;
  // 记录正在重试的歌曲 ID，切歌后自动重置计数器
  String? _retryingSongId;

  // —— 在线歌曲 CDN 限速自动恢复 ——
  // 部分 Hi-Res 歌曲播放 ~60s 后 CDN 限速（网速从 MB/s 降至 KB/s），
  // 表现为进度条在 1:00~1:01 间反复弹跳、无声音（position 并非完全停滞，
  // 而是前进速率远低于 1x）。因此用"速率检测"：每 2 秒采样一次，
  // 若 position 前进量不足墙钟流逝的一半，判定卡死并刷新 URL 续播。
  // 检测延迟 ≈ 2 个采样窗口（约 4 秒），加上 API 刷新 ~1 秒，5 秒内恢复。
  // 预防性预取：position 到达 _stallPrefetchPositionSec 时后台预取新 URL，
  // 卡死瞬间直接用缓存 URL 续播（跳过 API 请求，等待趋近 0）。
  static const int _stallMinPositionSec = 45;
  static const int _stallPrefetchPositionSec = 52;
  static const Duration _rateCheckInterval = Duration(seconds: 2);
  static const double _minPlaybackRate = 0.5;
  // URL刷新在AVD观测需5～6秒；保留10秒缓冲余量，期间不重建解码器。
  static const Duration _minBufferedHeadroomForStallWait = Duration(
    seconds: 10,
  );
  static const int _stallMaxRetries = 3;
  int _stallRetries = 0;
  String? _stallSongId;
  DateTime _rateCheckTime = DateTime.now();
  Duration _rateCheckPos = Duration.zero;
  bool _rateCheckSeenPlay = false;

  /// 平台上报的最近播放位置（**只由 positionStream 写入**）。
  ///
  /// 与 [_position] 的区别：[_position] 还会被本地乐观写入
  /// （`_updatePosition(seekTo)`：起播对齐、续播恢复），在线源来不及定位时它是
  /// 「请求的目标」而不是「真实所在」。CDN 限速看门狗只能基于真实位置判断，
  /// 否则会把一次尚未落地的对齐 seek 误判成 CDN 限速并重建音源
  /// （实测把一起听成员进房起播拖成 23 秒且整场同步卡死）。
  Duration _lastPlatformPosition = Duration.zero;

  /// 起播定位后的速率检测宽限期。
  ///
  /// `setMediaSources(..., initialPosition)` 已由 ExoPlayer 原生定位，但跳转到
  /// 远端位置后仍要从该处**重新缓冲**：seek 落点不在关键帧上时需回退解码，
  /// 加上网络加载，position 会以远低于 1x 的速率缓慢推进，甚至短暂停住。
  /// 这与「播放中途 CDN 降速」在采样上完全同形，会被 [_minPlaybackRate]
  /// 误判为限速并触发换源，用户感知为「进房后先静默几秒才出声」。
  ///
  /// 因此起播后（或跳转后）在此时长内跳过速率判定，让首次缓冲完成。
  /// 取 15s：足够覆盖远端跳转的缓冲；中途限速发生在 ~60s 处（见上方注释），
  /// 不受影响。
  static const Duration _rateCheckStartupGrace = Duration(seconds: 15);

  /// 无损/Hi-Res/母带等高音质的 seek 宽限期：大文件 seek 后远端再缓冲常超
  /// 15s（与装载 deadline 撞车），宽限一过即被看门狗误判限速换源——用户感知
  /// 「高音质拖进度条回到起点」。这些音质下把宽限延长到 30s；标准/高音质
  /// 维持 15s，保持原有限速检测灵敏度（限速点在 ~60s，30s 宽限仍不遮蔽）。
  static const Duration _rateCheckStartupGraceHighQuality = Duration(
    seconds: 30,
  );

  Duration get _rateCheckGraceDuration {
    switch (_audioQuality) {
      case AudioQuality.flac:
      case AudioQuality.hires:
      case AudioQuality.viper:
        return _rateCheckStartupGraceHighQuality;
      default:
        return _rateCheckStartupGrace;
    }
  }

  DateTime _rateCheckGraceUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// 起播 / 跳转定位后开启速率检测宽限期（见 [_rateCheckStartupGrace]）。
  ///
  /// [seekTo] 为空（从头播）时不必开启：从 0 起播的缓冲与位置推进同步，
  /// 不会出现「position 慢速爬行」的假象。
  void _armRateCheckGrace(Duration? seekTo) {
    if (seekTo == null || seekTo <= Duration.zero) return;
    _rateCheckGraceUntil = DateTime.now().add(_rateCheckGraceDuration);
  }

  bool _insideRateCheckGrace() => DateTime.now().isBefore(_rateCheckGraceUntil);

  // 预取的 CDN 播放 URL（卡死时直接使用，免 API 等待）
  String? _prefetchedCdnUrl;
  String? _prefetchedCdnSongId;
  String? _prefetchedCdnQuality;
  bool _prefetchInFlight = false;

  // —— 交叉淡化（crossfade）——
  // 自然播完前 _crossfadeDuration 秒开始：本首等功率渐出、下一首等功率渐入，
  // 两路音频由 AudioService 的主/辅播放器真实叠加。
  // 设置值缓存在字段里：判定发生在 positionStream（~200ms）这样的高频路径上，
  // 不能每次都 await SharedPreferences。
  bool _crossfadeEnabled = false;
  Duration _crossfadeDuration = const Duration(
    seconds: SettingsRepository.kCrossfadeDefaultSeconds,
  );

  // —— 过滤 Live/现场版本（MD3 fork）——
  // 判定发生在 next/previous 的高频路径上，同 crossfade 口径缓存字段。
  bool _skipLiveEnabled = false;

  // —— 自动混音（AutoMix）——
  bool _automixEnabled = false;

  /// 分析结果缓存（内存 + JSON 持久化）。
  AutomixAnalyzer? _automixAnalyzer;

  /// 当前过渡的规划结果；null = 还没规划或已回退。
  AutomixPlan? _automixPlan;

  /// 当前规划对应的歌曲 id，换歌即失效。
  String? _automixPlanSongId;

  /// 本轮 AutoMix 过渡的提示文案（fallback / 未规划时为 null）。
  String? _automixHintLabel;

  /// 只对**当前这首歌**生效的规划：换过歌就当没有，避免拿上一首的拍点去卡这一首。
  AutomixPlan? get _activePlan =>
      (_automixPlan != null && _automixPlanSongId == _currentSong?.id)
      ? _automixPlan
      : null;

  /// 正在解析/预加载下一首（避免同一时间重入）。
  bool _crossfadePreparing = false;

  /// 正在执行淡化启动流程（账目切换期间不再触发新的判定）。
  bool _crossfadeStarting = false;
  int _crossfadePrepareGeneration = 0;
  int _crossfadeRunGeneration = 0;

  /// 预加载完成、等待起播的下一首。索引为 null 表示没有可用的预加载。
  int? _crossfadePreparedIndex;
  Song? _crossfadePreparedSong;
  String? _crossfadePreparedQuality;

  /// 预加载时的"当前歌曲"id：起播前校验，列表/当前歌曲已变化则丢弃。
  String? _crossfadeFromSongId;

  // —— 无缝衔接（gapless）——
  // 与交叉淡化互斥。提前解析下一首，并直接追加到主播放器的原生播放列表；
  // 到曲尾由播放器连续输出，不等待 Dart 的 completed 事件，也不叠两首歌。
  bool _gaplessEnabled = false;
  bool _gaplessAppending = false;
  int _gaplessGeneration = 0;
  int? _gaplessAttachedQueueRevision;
  String? _gaplessAppendedForSongId;
  String? _gaplessPreparedForSongId;
  double? _gaplessPreparedLufs;
  double? _gaplessPreparedPeakDb;

  /// 当前曲后面确实已经排好下一首（native 到边界会自动推进）。
  bool get _gaplessPlaybackAttached =>
      _gaplessEnabled &&
      _gaplessAppendedForSongId != null &&
      _gaplessAppendedForSongId == _currentSong?.id &&
      _gaplessAttachedQueueRevision == _queueRevision;

  bool get crossfadeEnabled => _crossfadeEnabled;
  Duration get crossfadeDuration => _crossfadeDuration;

  Song? get currentSong => _currentSong;
  bool get isPlaying => _isPlaying;

  /// 暂停淡出斜坡进行中（此时音频仍在播放，只是 UI 已显示暂停）。
  bool get isPauseFadingOut => _isPauseFadingOut;

  /// 用户已发出播放/恢复命令，但平台位置还未确认真实推进。
  bool get isAwaitingPlaybackProgress {
    final request = _diagnosticPlaybackRequest;
    return _isPlaying &&
        request != null &&
        _playbackProgressGate.isPending(request);
  }

  /// 播放流未就绪（processingState != ready，含 loading/buffering）。
  /// 切歌加载走 loading 而非 buffering，故必须用 != ready 判定，
  /// 否则切歌加载期间歌词逐字动画会"前进→回吸"锯齿抽搐。
  bool get isPlaybackNotReady => _playbackNotReady;
  bool _playbackNotReady = false;

  /// 最近一次平台上报的处理态（只用于区分「数据没到位」与「播完/停止」）。
  just_audio.ProcessingState _processingState = just_audio.ProcessingState.idle;

  /// 音频流正在为出声准备数据：解析地址 / 装载 / 缓冲。
  ///
  /// 与 [isPlaybackNotReady] 的区别：不含 idle（停止 / 未装载）与 completed（播完），
  /// 因此播放页的「缓冲中」提示**不需要**再用 `isPlaying` 兜底 —— 拖动进度条后
  /// 播放器是被我们主动 `pauseForSeek()` 暂停的，但为落点重新缓冲照样在跑，
  /// 用 isPlaying 门控会把整段缓冲吞掉，表现成「不显示 / 只闪一下」。
  ///
  /// 保留 [_isResolvingUrl] 一项：地址解析窗口里平台处理态往往还是 idle，
  /// 而这段同样是「数据没到位」（切歌装载/换源），提示口径要一致。
  bool get isStreamBuffering =>
      _isResolvingUrl ||
      _processingState == just_audio.ProcessingState.loading ||
      _processingState == just_audio.ProcessingState.buffering;

  /// 起播延迟判定窗口：播放/恢复命令下发后，平台在这个时长内还没真正开始播，
  /// 才当作「等待起播」。取 350ms —— 正常恢复的位置推进通常在 200ms 内到达，
  /// 短于此不提示，避免每次恢复播放都闪一下「缓冲中」。
  static const Duration _playStartGrace = Duration(milliseconds: 350);

  Timer? _playStartGraceTimer;

  /// 已下发播放命令、尚未看到平台进入「正在播」。
  bool _playStartPending = false;

  /// 起播等待已超过 [_playStartGrace]。
  bool _slowPlayStart = false;

  /// 已下发播放命令、但平台迟迟没有真正出声（起播 / 定位后的起步延迟）。
  ///
  /// 为什么需要它：[isStreamBuffering] 只认平台的处理态，而 **Windows/WinRT 在
  /// seek 与「暂停后恢复」这段起步延迟里一直是 ready**（真机日志实测：松手到
  /// 出声之间 1.3s 只有 ready，没有任何 buffering 事件），因此单靠处理态在桌面端
  /// 永远看不到「缓冲中」。这里改用「意图已下发、平台还没播」这一可观测的窗口来补，
  /// 出声瞬间 `playingStream` 翻 true 即收掉。
  ///
  /// 与 [isAwaitingPlaybackProgress] 的区别：那条要求 `_isPlaying` 为真且位置真的
  /// 推进过；起步延迟期间平台恰恰报的是「未在播」，用它永远为假。
  bool get isWaitingForAudioStart => _slowPlayStart;

  void _armPlayStartWatch() {
    _playStartGraceTimer?.cancel();
    _playStartPending = true;
    _slowPlayStart = false;
    _playStartGraceTimer = Timer(_playStartGrace, () {
      _playStartGraceTimer = null;
      if (_isDisposed || !_playStartPending) return;
      _slowPlayStart = true;
      notifyListeners();
    });
  }

  void _clearPlayStartWatch({bool notify = false}) {
    _playStartGraceTimer?.cancel();
    _playStartGraceTimer = null;
    _playStartPending = false;
    if (!_slowPlayStart) return;
    _slowPlayStart = false;
    if (notify && !_isDisposed) notifyListeners();
  }

  /// audio_service 实例（歌曲信息页读取源格式用）。
  dynamic get audioService => _audioService;

  /// P0: position 独立通知通道。positionStream 每 ~200ms 触发一次，
  /// 之前每次都全量 notifyListeners() 导致所有 `Consumer<PlayerProvider>` 重建。
  /// 现在高频更新只通知 [positionNotifier]，进度条/歌词等高频 UI 订阅它，
  /// 其它 widget 仅在 currentSong/isPlaying/duration 等低频字段变化时重建。
  final ValueNotifier<Duration> positionNotifier = ValueNotifier(Duration.zero);

  /// 交叉淡化（播放页提示文案里的「音频过渡」）是否正在进行。
  ///
  /// 数据源是 `AudioService.crossfadingStream`：淡入斜坡开始为 true，淡完或
  /// `abortCrossfade`（暂停 / 拖动 / 切歌）为 false，因此「过渡」的起止口径
  /// 只由音频层定义，本类不另行推断。播放页把它并入进度条的 Listenable，
  /// 据此在时间行中央显示「音频过渡中」胶囊（见 `widgets/playback_hint_pills.dart`）。
  ///
  /// 用独立 [ValueNotifier] 而不是 notifyListeners：一次淡化只变两下，
  /// 不该让整页 `Consumer<PlayerProvider>` 跟着重建。
  final ValueNotifier<bool> crossfadeActiveNotifier = ValueNotifier<bool>(
    false,
  );

  /// AutoMix 过渡文案（仅 AutoMix 过渡进行中非空，如「AutoMix 对拍中 124→120 BPM」）。
  ///
  /// 与 [crossfadeActiveNotifier] 一样用独立 [ValueNotifier]；播放页把它并入进度条
  /// Listenable：过渡胶囊优先显示这句，空则沿用「音频过渡中」。
  final ValueNotifier<String?> automixHintNotifier = ValueNotifier<String?>(
    null,
  );

  /// 伴唱模式（伴奏轨与原曲并行播放）是否已开启。
  ///
  /// 伴唱是**本地会话行为**：不进通知栏、不进媒体卡片、不上报「一起听」房间，
  /// 只在本机多播一路伴奏并把原曲音量按比例折减。因此用独立 [ValueNotifier]
  /// 而不并入 notifyListeners —— 开关伴唱不该让整页 `Consumer<PlayerProvider>`
  /// 重建。
  ///
  /// 播放页把它并入进度条的 Listenable，据此在时间行中央显示「伴唱中」胶囊
  /// （见 `widgets/playback_hint_pills.dart`）。
  final ValueNotifier<bool> accompanyActiveNotifier = ValueNotifier<bool>(
    false,
  );

  /// 伴唱加载阶段（匹配伴奏 + 解析地址 + 装载音频轨）。
  ///
  /// 与 [accompanyActiveNotifier] 分开：`active` 表示「伴奏已出声」，
  /// 这里是「正在准备」。播放页据此在进度条时间行显示「伴唱加载中」，
  /// 加载失败或完成后恢复。
  final ValueNotifier<bool> accompanyLoadingNotifier = ValueNotifier<bool>(
    false,
  );

  /// 伴唱混音比例（伴奏占比）。
  /// 在线伴唱状态。
  ///
  /// null = 在线伴唱未开启。开启后恒为 [AccompanyMix.accompanyOnly]（纯伴奏、
  /// 原曲静音）。**不再有比例调节**：两路独立解码的物理延迟差无法用媒体位置
  /// 消除，比例小于 1 就必然错位（详见 [AccompanyMix]）。
  AccompanyMix? _accompanyMix;

  /// 端侧分离伴唱是否已开启。
  ///
  /// 与 [_accompanyMix] 互斥。分开存是因为端侧模式**不能折减原曲音量**
  /// （它就是那条唯一的输出），而在线模式的 `originalVolumeScale` 是 0。
  bool _accompanyStem = false;

  /// 端侧分离当前的比例（**只有端侧才有意义**，在线恒为纯伴奏）。
  ///
  /// 为什么只有端侧可调：端侧只有一条输出管线，混音在 AudioProcessor 里做，
  /// 不存在「两路各自 AudioTrack 排队深度不同」的延迟差，调比例不会错位。
  /// 在线伴奏是两条独立解码管线，比例 < 1 必然错位，故固定纯伴奏。
  double _stemMix = 1.0;

  /// 端侧分离的比例（0 = 纯原音，1 = 纯伴奏）。
  double get stemMix => _stemMix;

  /// 伴唱模式是否已开启（在线伴奏轨 或 端侧分离）。
  bool get accompanyActive => _accompanyMix != null || _accompanyStem;

  /// 端侧分离是否正在作为当前伴奏来源。
  bool get accompanyOnDevice => _accompanyStem;

  /// 当前是否允许调节比例（仅端侧；在线恒为纯伴奏、无比例可调）。
  bool get accompanyMixAdjustable => _accompanyStem;

  /// 设置端侧分离的比例（0 = 纯原音，1 = 纯伴奏）。
  ///
  /// 未开启端侧分离时只记录待生效值，下次开启时使用（与音量胶囊的既有口径
  /// 一致：拖动时先改本地、松手才落到播放器不会打断手势）。
  Future<void> setStemMix(double mix) async {
    final clamped = mix.clamp(0.0, 1.0);
    if ((_stemMix - clamped).abs() < 1e-9) return;
    _stemMix = clamped;
    if (_accompanyStem) {
      await _audioService?.setStemMix(clamped);
    }
    if (_isDisposed) return;
    notifyListeners();
  }

  /// 伴唱混音比例（在线伴奏未开启时为 null）。
  AccompanyMix? get accompanyMix => _accompanyMix;

  /// 伴唱会话对应的歌曲 id（伴奏是按歌匹配的，换歌即失效）。
  String? _accompanySongId;

  /// 伴唱开关是否正在处理中（防止连点重复拉取）。
  bool _accompanyBusy = false;

  /// 换源装载期间的「位置回退闸门」（见 [_updatePosition]、[PositionRewindGate]）。
  final PositionRewindGate _positionRewindGate = PositionRewindGate();

  /// 播放请求闸门：切歌/暂停/停止后，旧的异步解析或 ready 等待不得再调用 play。
  final PlaybackRequestGate _playbackRequestGate = PlaybackRequestGate();
  bool _isDisposed = false;
  bool _autoRecoveryBlockedByPlatformError = false;
  _PlaybackRequestCancellationSource? _lastRequestCancellationSource;

  /// 上一次源装载是否在途时被暂停/拖条抢占而作废。
  ///
  /// 只有「装载真的被打断」才置位：源已就绪时的普通暂停不置位，否则每次
  /// 暂停再播放都会白白重载一遍源（冷启动恢复的定位会因此回到 0）。
  bool _sourceLoadCanceled = false;

  /// 源装载是否仍在途（本次请求已下发、尚未拿到装载结果）。
  bool get _sourceLoadInFlight =>
      _diagnosticPlaybackRequest != null && _completionReadyRequest == null;

  final Duration _audioSourceLoadTimeout;
  final Duration _playbackDiagnosticSampleInterval;
  final bool _isAndroidPlatform;

  /// 是否运行在 Windows（completed 误报防护的分流开关，见
  /// [_inSpuriousCompletedGuardForEvent] / [_positionFallbackLoadGuardActive]）。
  final bool _isWindowsPlatform;

  int _issuePlaybackRequest() {
    if (_isDisposed) return -1;
    _lastNonZeroPlatformPosition = Duration.zero;
    _lastNonZeroPositionSongId = null;
    // 新请求＝新的播放意图：旧的重载淡入已被抢占，先撤销其音量保护，
    // 避免旧重载的收尾/失败还原把新请求刚写入的音量覆盖掉。
    _clearResumeFadeGuard();
    _resumeFadeGuardToken++;
    // 新显式播放意图（包括用户手动重试）重新允许本次会话自动恢复。
    _lastRequestCancellationSource = null;
    // 新播放意图（唯一事实源）：解除用户主动暂停闩锁，允许后续内部自动
    // 恢复（焦点 GAIN / 通话挂断）再次请求恢复。这是 [_userPaused] 唯一
    // 的清除点——所有显式起播入口（resume / playSong / next / previous /
    // playFromSearch / retryCurrentPlayback 等）都会走到这里。
    _userPaused = false;
    // 新的播放意图接管后，「上次装载被取消」不再影响后续的恢复判定。
    _sourceLoadCanceled = false;
    _autoRecoveryBlockedByPlatformError = false;
    _seekPlaybackIntentGeneration++;
    // 新请求接管播放器时，旧的换源请求留下的位置回退闸门也必须立即失效。
    // 否则旧协程可能在新请求之后才退出，短时间内抑制新歌曲的位置更新。
    _positionRewindGate.disarm();
    final request = _playbackRequestGate.issue();
    _diagnosticPlaybackRequest = request;
    _completionReadyRequest = null;
    _playbackProgressGate.begin(request, baseline: Duration.zero);
    _diagnosticRequestClock = Stopwatch()..start();
    _isResolvingUrl = false;
    _manualRetryRequest = null;
    // 新请求＝新的播放意图：开始盯「平台什么时候真的开始播」（起步延迟提示）。
    // 平台此刻已经在播（切歌时旧歌还在响）就不盯：那一路该由 loading/buffering
    // 处理态负责，否则切歌的瞬间会闪一下无意义的「缓冲中」。
    if (_audioService?.player.playing != true) _armPlayStartWatch();
    _logPlaybackEvent('request.issued', request: request);
    return request;
  }

  int _invalidatePlaybackRequest({
    required _PlaybackRequestCancellationSource source,
  }) {
    _lastRequestCancellationSource = source;
    // 源仍在装载：记下「装载被打断」。旧装载即使迟到完成也不再属于当前请求，
    // resume() 必须重载（见 player_provider_request_race_test 的既有语义）。
    if (_sourceLoadInFlight) _sourceLoadCanceled = true;
    _seekPlaybackIntentGeneration++;
    final request = _diagnosticPlaybackRequest;
    if (request != null) {
      _logPlaybackEvent(
        'request.canceled',
        request: request,
        outcome: source.name,
      );
    }
    _positionRewindGate.disarm();
    final invalidation = _playbackRequestGate.invalidate();
    _diagnosticPlaybackRequest = null;
    _completionReadyRequest = null;
    _diagnosticRequestClock = null;
    _playbackProgressGate.reset();
    _isResolvingUrl = false;
    _manualRetryRequest = null;
    // 请求已作废（用户暂停 / 停止 / 拖条起手暂停）：不再等起播。
    _clearPlayStartWatch(notify: true);
    return invalidation;
  }

  void _ensureNotDisposed() {
    if (_isDisposed) throw const _PlayerProviderDisposed();
  }

  bool _isPlaybackRequestCurrent(int request) =>
      _playbackRequestGate.isCurrent(request);

  /// 一起听听众的起播确认闸门。
  ///
  /// 返回 `null` 表示**本次无需确认**（未注册钩子、非听众、房间自己的跟随装载、
  /// 本地文件等）——调用方直接放行且**不产生任何 await**；返回 Future 时需 await，
  /// `false` 表示用户取消或已改走点歌，必须停手。
  ///
  /// 返回可空 Future 而非「已完成的 true」是刻意的：`await` 任何 Future 都会让出
  /// 一个 microtask，房间跟随装载这条热路径不该为此多一次调度。
  ///
  /// **所有插桩点必须在 `_issuePlaybackRequest()` 之前调用它**：用户取消时不能
  /// 顺带作废上一个尚在途的播放请求。
  Future<bool>? _roomGuestPlayGate(Song song) {
    final should = shouldConfirmRoomGuestPlay;
    if (should == null || !should(song)) return null;
    final confirm = onRoomGuestPlayConfirm;
    if (confirm == null) return null;
    return confirm(song);
  }

  /// 仅测试用：直接访问闸门，验证装载期间的回退采样被抑制、seek 落地后放行。
  @visibleForTesting
  PositionRewindGate get positionRewindGateForTest => _positionRewindGate;

  /// 仅测试用：把一次位置采样喂给发布通道（等价于 positionStream 回调）。
  ///
  /// 测试环境没有音频平台实现，`seek()` 会挂在无实现的 MethodChannel 上，
  /// 因此不通过真实音频链路，直接驱动 [_updatePosition] 验证闸门接线。
  @visibleForTesting
  void debugFeedPositionForTest(Duration value) => _updatePosition(value);

  /// 仅测试用：驱动平台位置采样，返回是否首次确认当前请求真实前进。
  @visibleForTesting
  bool debugFeedPlatformPositionForTest(Duration value) =>
      _observePlatformPosition(value);

  /// 仅测试用：让受控位置样本直接进入 CDN 限速窗口。
  @visibleForTesting
  void debugExpireRateCheckGraceForTest() {
    _rateCheckGraceUntil = DateTime.fromMillisecondsSinceEpoch(0);
  }

  /// 仅测试用：为 CDN 换源恢复注入已预取的测试链接，避免真实网络请求。
  @visibleForTesting
  void debugSetPrefetchedCdnUrlForTest({
    required String songId,
    required String url,
    required String quality,
  }) {
    _prefetchedCdnSongId = songId;
    _prefetchedCdnUrl = url;
    _prefetchedCdnQuality = quality;
  }

  /// 仅测试用：执行真实 CDN 换源恢复路径。
  @visibleForTesting
  Future<void> debugHandleCdnStallForTest() => _handleCdnStall();

  bool _observePlatformPosition(Duration value) {
    _lastPlatformPosition = value;
    final songId = _currentSong?.id;
    if (value > Duration.zero && songId != null) {
      _lastNonZeroPlatformPosition = value;
      _lastNonZeroPositionSongId = songId;
    }
    final request = _diagnosticPlaybackRequest;
    final advanced =
        request != null && _playbackProgressGate.observe(request, value);
    // 位置流通常只更新高频位置notifier；首次真实推进还要刷新低频状态条，
    // 否则“等待音频进度”可能留在画面上直到下一次无关Provider变化。
    if (advanced && !_isDisposed) notifyListeners();
    return advanced;
  }

  Duration get position => _position;

  /// 平台上报的最近位置（**不含本地乐观写入**，只由 positionStream 更新）。
  ///
  /// 一起听这类「拿本地位置与远端快照做比较」的逻辑必须用它：[_position] 会被
  /// `_updatePosition(seekTo)` 乐观写成请求的目标位置，在线源没真正定位时
  /// 比较结果是假的——表现为「明明从 0 起播，纠偏却认为已对齐」。
  Duration get platformPosition => _lastPlatformPosition;

  /// CDN 限速恢复/降级用的续播断点。
  ///
  /// [_lastPlatformPosition] 在换源装载期间会被平台上报的 0 覆盖（闸门只保护
  /// UI 的 [_position]），看门狗在装载窗口内再次触发时拿 0 续播会把进度重置到
  /// 开头。这里优先取同歌曲的最近非零位置，仅在无缓存时回落平台原始值。
  ///
  /// seek 落地前平台尚未上报目标位置，且非零缓存可能已被 `_issuePlaybackRequest`
  /// 清空——此时优先取用户最后一次 seek 的目标（见 [_lastSeekTarget]）。
  /// 平台上报追上/超过目标后该分支自然失效，不会把进度拉回旧目标。
  Duration get _stallRecoveryPosition {
    final songId = _currentSong?.id;
    if (_lastSeekTargetSongId == songId &&
        _lastSeekTarget > Duration.zero &&
        _lastSeekTarget > _lastNonZeroPlatformPosition &&
        _lastSeekTarget > _lastPlatformPosition) {
      return _lastSeekTarget;
    }
    if (_lastNonZeroPositionSongId == songId &&
        _lastNonZeroPlatformPosition > _lastPlatformPosition) {
      return _lastNonZeroPlatformPosition;
    }
    return _lastPlatformPosition;
  }

  /// 平台真实播放态（just_audio 的 `playing` 标志）。
  ///
  /// [_isPlaying] 是乐观缓存：平台事件迟到/丢失、平台自恢复事件都会让它与
  /// 实际脱节（见 [pause]/[resume] 注释）。一起听的播放态判定与 CDN 看门狗
  /// 同口径改用本值——拿缓存判定会把「房间在播、本机其实已停」误判成
  /// 「双方都在播」，本轮只做进度纠偏而不起播，听众永久停在暂停。
  /// 音频服务未就绪时回落缓存值。
  bool get platformIsPlaying => _audioService?.player.playing ?? _isPlaying;

  /// 当前播放模式对应众乐房 play_mode 口径：1=顺序 2=单曲循环 3=随机。
  /// 随机播放视作「列表循环 + 打乱顺序」（见 cyclePlayMode 注释）。
  int get roomPlayModeValue =>
      _shuffleEnabled ? 3 : (_loopMode == AppLoopMode.one ? 2 : 1);
  Duration? get duration => _duration;
  List<Song> get playlist => _playlist;

  /// 当前队列的来源歌单 id（持久化单键 player_playing_source；
  /// 详见 [_playingSourcePlaylistId]）。收藏页歌单封面 overlay 据此判断
  /// 「队列来源 = 该歌单」，冷启动随队列一并恢复。
  String? get playingSourcePlaylistId => _playingSourcePlaylistId;

  /// 来源歌单标记唯一收口：赋值 + fire-and-forget 落盘（用户操作级低频，
  /// 不 await 队列替换链路，与 [_savePlaylistIfChanged] 的开关守卫同口径）。
  /// [persist] 为 false 供冷启动恢复直接回填（读回即写回无意义）。
  void _setPlayingSource(String? id, {bool persist = true}) {
    _playingSourcePlaylistId = id;
    if (!persist || !_restoreMemoryEnabled) return;
    _observeStateWrite(_stateRepo.savePlayingSource(id), 'playing_source');
  }

  int get currentIndex => _currentIndex;
  AppLoopMode get loopMode => _loopMode;
  bool get shuffleEnabled => _shuffleEnabled;
  double get volume => _volume;

  /// 更新播放位置并同步到 [positionNotifier]。
  /// 高频路径（positionStream ~200ms）只通知 positionNotifier，不触发全量 notifyListeners。
  ///
  /// **换源回退抑制**：`setUrl` 装载新源期间播放器位置会从 0 重新计数（直到
  /// [seek] 落地），这段窗口里的采样是换源副作用而非真实跳转。[_positionRewindGate]
  /// 开启时丢弃小于闸门下限的采样，避免进度条闪回 0:00、歌词滚回开头
  /// （见 [PositionRewindGate] 与 docs/2026-09-11-pause-lyric-scroll-from-top-analysis.md）。
  void _updatePosition(Duration value) {
    if (_isDisposed) return;
    if (_positionRewindGate.shouldSuppress(value)) return;
    if (_position == value) return;
    _position = value;
    positionNotifier.value = value;
  }

  double get speed => _speed;
  bool get isResolvingUrl => _isResolvingUrl;
  String? get resolveError => _resolveError;
  String? get resolveErrorForDisplay {
    // 网络类失败已进入自愈会话：不投放常驻错误条（自动重试 / 等待网络恢复），
    // 预算耗尽也只 toast（见 [_failResolution]），不留需要点击的重试控件。
    if (_networkRecoverySongId != null &&
        _networkRecoverySongId == _currentSong?.id) {
      return null;
    }
    return safePlaybackErrorMessage(_resolveError);
  }

  bool get isManualRetryInFlight => _manualRetryRequest != null;

  /// 实际音质低于用户设置时提示一次。
  /// 只在实际开始播放的路径调用：预取（_prefetchNextSongs）与交叉淡化预加载
  /// （_prepareCrossfade）不提示，否则后台行为会弹出莫名的提示。
  void _warnQualityDowngrade(String requested, String actual) {
    if (requested == actual || !_showQualityDowngradeToast) return;
    showToast(
      '${KugouQuality.labelOf(requested)}不可用，已降级为${KugouQuality.labelOf(actual)}',
    );
  }

  /// 播放链接解析失败时的提示文案。
  /// 听书章节付费边界在列表接口不可靠，能点上播放、但无免费部分的付费章节
  /// 解析必然失败——用更明确的文案提示用户，而不是通用的"无法获取播放链接"。
  String _resolveErrorText(Song? song) {
    if (song?.isLongAudio ?? false) return '该章节为 听书VIP单独付费内容';
    return '无法获取播放链接';
  }

  /// 清空解析失败态（含网络自愈会话）——新一轮播放/切歌开始时调用。
  void _clearResolveError() {
    _resolveError = null;
    _networkRecoverySongId = null;
    _networkFailureToasted = false;
  }

  /// 作废进行中的网络自愈会话（确定性失败接管 / 用户换上下文）。
  void _clearNetworkRecoverySession() {
    _networkRecoverySongId = null;
    _networkFailureToasted = false;
  }

  /// 登记当前歌曲的解析/装载失败。
  ///
  /// 网络/API 类失败（在在线/云盘歌曲上的瞬时解析失败、或完全断网）不再投放
  /// 红色错误条，改由 [_engageNetworkRecovery] 的自愈会话接管：前台按短退避
  /// 自动重试、断网等「恢复」事件自动续播，预算耗尽也只 toast 一次——绝不
  /// 留一个需要用户点击的重试控件。返回 true 表示已进入（或仍在）自愈会话，
  /// 调用方据此跳过「歌曲无法播放」弹窗与自动跳下一首。确定性失败（鉴权 /
  /// 付费章节）照旧投放常驻错误条，作废残留会话后返回 false。
  ///
  /// [stayOnFailure] 为 false 时表示调用方（next/previous 走路链）即将切到
  /// 下一首：不登记会话，避免给即将被放弃的歌曲起自愈。
  bool _failResolution(
    Song? song,
    String message, {
    bool stayOnFailure = true,
  }) {
    _resolveError = message;
    if (kIsWeb || song == null || !(song.isOnline || song.isCloud)) {
      return false;
    }
    final kind = classifyPlaybackRecoveryFailure(
      hasFailure: true,
      userCanceled:
          _lastRequestCancellationSource ==
          _PlaybackRequestCancellationSource.userPause,
      authenticationRequired: !KugouApiClient().isLoggedIn,
      paidContent: song.isLongAudio,
      networkAvailable: _lastHasNetwork,
    );
    final isNetworkKind =
        kind == PlaybackRecoveryFailureKind.transientResolution ||
        kind == PlaybackRecoveryFailureKind.networkUnavailable;
    if (!isNetworkKind) {
      _clearNetworkRecoverySession();
      return false;
    }
    if (!stayOnFailure) return false;
    _engageNetworkRecovery(song);
    return true;
  }

  /// 登记并驱动一次网络自愈会话。
  ///
  /// 完全断网：立即重试没有意义，等「断网→恢复」事件自动续播，只 toast 一次；
  /// 有网但 API 不通：重置预算并按短退避链自动重试；自动重试已在途时不再叠
  /// kick，避免请求风暴（与诊断日志中的密集重试同源问题）。
  void _engageNetworkRecovery(Song song) {
    _networkRecoverySongId = song.id;
    if (!_lastHasNetwork) {
      if (!_networkFailureToasted && !_isDisposed) {
        _networkFailureToasted = true;
        showToast(
          safePlaybackErrorMessage('播放失败，请检查网络') ?? '播放失败，请检查网络',
          long: true,
        );
      }
      return;
    }
    if (_autoRecoveryActive) return;
    _networkFailureToasted = false;
    _failedRecoveryBudget.reset(song.id);
    _retryFailedTimer?.cancel();
    _retryFailedTimer = null;
    unawaited(_retryFailedPlayback());
  }

  AudioQuality get audioQuality => _audioQuality;
  String get audioQualityLabel => _audioQuality.label;

  /// 睡眠定时剩余时间（null = 未启用倒计时）。
  ///
  /// 仅 [SleepTimerMode.countdown] 下有值；[SleepTimerMode.endOfTrack] 是
  /// 「等待当前曲播完」的到点态，没有倒计时可言，恒为 null。
  Duration? get sleepTimerRemaining {
    final end = _sleepTimerEndTime;
    if (end == null) return null;
    final left = end.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// 当前睡眠定时模式；[SleepTimerMode.off] 表示未启用。
  SleepTimerMode get sleepTimerMode => _sleepTimerMode;

  /// 睡眠定时剩余时间通道：每秒只更新本 notifier（走字），
  /// 消费方用 ValueListenableBuilder 订阅，不再依赖每秒全量 notifyListeners。
  /// 仅在定时器开/关与到点暂停等低频事件上才 notifyListeners。
  final ValueNotifier<Duration?> sleepTimerRemainingNotifier =
      ValueNotifier<Duration?>(null);

  /// 「定时结束后播完当前歌曲」的勾选态（面板选项行）。
  ///
  /// true 时定时到点不打断播放，进入 [SleepTimerMode.endOfTrack] 等待态，
  /// 等当前正在播放的这首自然播完再暂停；到点后本偏好保留，供下次定时沿用。
  bool get stopAfterTimerEnds => _stopAfterTimerEnds;

  /// 「结束后减少待机耗电」的勾选态（面板选项行）。
  ///
  /// true 时定时到点（含 [SleepTimerMode.endOfTrack] 播完收尾）在停播之后
  /// 继续调用 [onSleepTimerExit] 走退出序列，减少后台耗电。
  bool get killBackgroundOnTimerEnd => _killBackgroundOnTimerEnd;

  /// 是否启用了睡眠定时（倒计时 **或** 已进入到点等待态）。
  ///
  /// 以 [_sleepTimerMode] 为单一真相源：endOfTrack 模式下 [_sleepTimerEndTime]
  /// 为 null 但仍是「已启用」。
  bool get isSleepTimerActive => _sleepTimerMode != SleepTimerMode.off;

  /// 音质未知时的占位文案（顶栏胶囊、车机徽章共用；测试也按它断言）。
  static const String unknownQualityLabel = '检测中';

  /// 在线歌曲先显示默认音质，播放链接解析完成后以实际档位更新（含降级）。
  /// 本地文件仍按文件音质展示，不使用在线偏好推断。
  String get currentQualityLabel {
    // MV 音频兜底播放中：音质胶囊显示「MV」标识（对齐 EchoMusic）。
    if (_isPlayingMvAudio) return 'MV';
    final song = _currentSong;
    if (song == null) return unknownQualityLabel;
    if (!song.isOnline) {
      // 本地 m4a 按容器名如实展示：不因码率推断出的 320/128 档位
      // 显示「高音质/标准音质」。其余格式保持原判定不变。
      if (AudioFormatUtils.codecLabelFromPath(song.url, song.localPath) ==
          'M4A') {
        return 'M4A 音质';
      }
      final quality = song.quality;
      switch (quality) {
        case '128':
          return '标准音质';
        case '320':
          return '高音质';
        case 'flac':
          return '无损音质';
        case 'high':
          return 'Hi-Res';
        case null:
          return _offlineQualityLabel(song);
        default:
          return quality;
      }
    }
    // 解析期间不显示检测占位；切歌时实际音质会清空，回到默认档位。
    final actual = _actualPlayingQuality;
    return KugouQuality.labelOf(actual ?? _audioQuality.value);
  }

  /// 无损容器（判定口径同 `local_music_repository._inferQuality` 的扩展名分支）。
  static const Set<String> _losslessCodecs = {
    'FLAC',
    'APE',
    'ALAC',
    'WAV',
    'DSD',
  };

  /// 离线文件没带音质档时的如实展示。
  ///
  /// 不走 [unknownQualityLabel]：离线文件并没有任何东西在「被检测」，那是误导；
  /// 走到这一支说明本地扫描没读到 bitrate（见 `LocalMusicRepository._inferQuality`
  /// 的 null 分支），于是只报容器/编码本身 —— 无损容器判无损，有损编码不猜码率。
  String _offlineQualityLabel(Song song) {
    final codec = AudioFormatUtils.codecLabelFromPath(song.url, song.localPath);
    if (codec == null) return '未知';
    return _losslessCodecs.contains(codec) ? '无损音质' : '$codec 音质';
  }

  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<Duration?>? _durationSubscription;
  StreamSubscription<bool>? _playingSubscription;
  StreamSubscription<just_audio.PlayerState>? _playerStateSubscription;
  Timer? _playbackDiagnosticSampleTimer;
  StreamSubscription<just_audio.SequenceState?>? _sequenceStateSubscription;

  /// 播放器错误订阅（进诊断日志，App 生命周期级）。
  StreamSubscription<dynamic>? _playerErrorSubscription;
  StreamSubscription<double>? _speedSubscription;

  /// 交叉淡化状态订阅（驱动 [crossfadeActiveNotifier]）。
  StreamSubscription<bool>? _crossfadeSubscription;

  /// 输出两层开关（USB 独占 / 系统 Direct PCM）变化监听。
  VoidCallback? _outputModeListener;

  dynamic _audioService;
  bool _audioInitialized = false;

  /// 音频引擎初始化结束时完成（无论成功或失败），外部调用播放等场景等待它就绪。
  final Completer<void> _audioReadyCompleter = Completer<void>();

  /// 音频引擎就绪信号：初始化失败也会完成，不会永久挂起调用方。
  Future<void> get audioReady => _audioReadyCompleter.future;
  Future<void> Function()? onPlaylistEnd;

  /// 心动模式开关（UI 在播放页的模式键进入）。开启时按推荐重建队列（当前歌留在
  /// 队首，其后全部换成推荐，与私人 FM 起播口径一致），退出时还原用户原来的队列。
  bool get heartbeatEnabled => _heartbeatEnabled;

  /// 当前对外播放模式：心动 > 随机 > 循环档位。
  PlayerPlayMode get currentPlayMode {
    if (_heartbeatEnabled) return PlayerPlayMode.heartbeat;
    if (_shuffleEnabled) return PlayerPlayMode.shuffle;
    return switch (_loopMode) {
      AppLoopMode.off => PlayerPlayMode.off,
      AppLoopMode.all => PlayerPlayMode.all,
      AppLoopMode.one => PlayerPlayMode.one,
    };
  }

  @visibleForTesting
  KugouProvider? kugouProviderForTest;

  @visibleForTesting
  void debugSeedQueueForTest(List<Song> songs, int index) {
    _playlist = List.of(songs);
    _originalPlaylist = List.of(songs);
    if (songs.isEmpty) {
      _currentIndex = -1;
      _currentSong = null;
    } else {
      _currentIndex = index.clamp(0, songs.length - 1).toInt();
      _currentSong = songs[_currentIndex];
    }
    notifyListeners();
  }

  /// 把一次模式切换排进串行队列，保证后一次切换看到前一次的最终状态。
  /// 队列本身吞掉异常以免卡死后续任务，错误只回传给当次调用方。
  Future<void> _enqueueModeSwitch(Future<void> Function() action) {
    final completer = Completer<void>();
    _modeSwitchTail = _modeSwitchTail.then((_) async {
      try {
        if (!_isDisposed) await action();
        completer.complete();
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<void> setHeartbeat(bool enabled) =>
      _enqueueModeSwitch(() => _setHeartbeatNow(enabled));

  Future<void> _setHeartbeatNow(bool enabled) async {
    if (enabled == _heartbeatEnabled) return;
    _heartbeatGeneration++;
    _resetCrossfadePrepared();
    if (enabled) {
      _heartbeatRestoredPlaylist = List.of(_playlist);
      _heartbeatRestoredIndex = _currentIndex < 0 ? 0 : _currentIndex;
      _heartbeatEnabled = true;
      onPlaylistEnd = _heartbeatPlaylistEnd;
      notifyListeners();
      await _heartbeatRefill(resetQueue: true);
      if (_isDisposed || !_heartbeatEnabled) return;
      // 没在放歌时开心动：按推荐直接起播（整表替换入口会自己走登录检查）
      if (_currentSong == null && _playlist.isNotEmpty) {
        await playOnlinePlaylist(List.of(_playlist), 0);
      }
    } else {
      _heartbeatEnabled = false;
      if (onPlaylistEnd == _heartbeatPlaylistEnd) onPlaylistEnd = null;
      _restoreHeartbeatQueue();
      notifyListeners();
      _updateNotification();
    }
  }

  /// 退出心动模式时还原进入前的队列（队列已被推荐替换过的情况）。
  void _restoreHeartbeatQueue() {
    final restored = _heartbeatRestoredPlaylist;
    _heartbeatRestoredPlaylist = null;
    if (restored == null) return;
    _queueRevision++;
    _prefetchedUrlQuality.clear();
    _resetCrossfadePrepared();
    _playlist = List.from(restored);
    final current = _currentSong;
    if (_playlist.isEmpty) {
      _currentIndex = -1;
      if (current != null) {
        _playlist.add(current);
        _currentIndex = 0;
      }
    } else {
      // 心动期间可能已切到推荐歌：游标按实际播放歌曲定位，不在原列表则插回
      // 进入心动时的位置附近，保证 _playlist[_currentIndex] == _currentSong。
      var idx = current == null
          ? -1
          : _playlist.indexWhere((s) => s.id == current.id);
      if (current != null && idx < 0) {
        final insertAt = _heartbeatRestoredIndex.clamp(0, _playlist.length);
        _playlist.insert(insertAt, current);
        idx = insertAt;
      }
      _currentIndex = idx >= 0
          ? idx
          : _heartbeatRestoredIndex.clamp(0, _playlist.length - 1);
    }
    _originalPlaylist = List.from(_playlist);
    _savePlaylistIfChanged();
  }

  /// 队列自然播完：补货后接着播下一首。补货失败按 600ms 退避重试，与私人 FM 页
  /// 同一条兜底口径（PlayerProvider 只 await 一次 onPlaylistEnd，不重试就彻底静止）。
  Future<void> _heartbeatPlaylistEnd() async {
    final gen = _heartbeatGeneration;
    for (var attempt = 0; attempt < 3; attempt++) {
      if (!_heartbeatEnabled || gen != _heartbeatGeneration || _isDisposed) {
        return;
      }
      await _heartbeatRefill();
      if (!_heartbeatEnabled || gen != _heartbeatGeneration || _isDisposed) {
        return;
      }
      if (_currentIndex < 0 || _playlist.length > _currentIndex) break;
      await Future.delayed(const Duration(milliseconds: 600));
    }
    if (_heartbeatEnabled && gen == _heartbeatGeneration && !_isDisposed) {
      await next();
    }
  }

  /// 剩余队列不足时按推荐补货（next() 与队列到底都会先过这里）。
  Future<void> _heartbeatMaybeRefill() async {
    if (!_heartbeatEnabled) return;
    if (_currentIndex < 0 || _playlist.length - _currentIndex <= 2) {
      await _heartbeatRefill();
    }
  }

  /// 拉一批酷狗私人 FM 推荐接进队列。默认接到尾巴（不重复入队、当前歌剔除）；
  /// [resetQueue] 为 true 时整队列替换成「当前歌 + 推荐」，即心动起播口径。
  Future<void> _heartbeatRefill({bool resetQueue = false}) async {
    if (!_heartbeatEnabled || _isDisposed) return;
    final gen = _heartbeatGeneration;
    bool isStale() =>
        !_heartbeatEnabled || gen != _heartbeatGeneration || _isDisposed;
    final kugou = _readKugouProvider();
    if (kugou == null) return;
    List<KugouSongDetail> candidates;
    try {
      if (kugou.personalFmSongs.isNotEmpty) {
        final extra = await kugou.fetchMorePersonalFm(
          mode: 'normal',
          songPoolId: 0,
        );
        if (isStale()) return;
        candidates = extra ?? kugou.personalFmSongs;
      } else {
        await kugou.getPersonalFm(mode: 'normal', songPoolId: 0);
        if (isStale()) return;
        candidates = kugou.personalFmSongs;
      }
    } catch (_) {
      return;
    }
    if (isStale() || candidates.isEmpty) return;
    final songs = candidates.map((e) => e.toSong()).toList();
    final currentId = _currentSong?.id;
    if (currentId != null) songs.removeWhere((s) => s.id == currentId);
    if (songs.isEmpty || isStale()) return;
    _queueRevision++;
    _prefetchedUrlQuality.clear();
    if (resetQueue) {
      _playlist = [if (_currentSong != null) _currentSong!, ...songs];
      _originalPlaylist = List.from(_playlist);
      _currentIndex = 0;
      _savePlaylistIfChanged();
      return;
    }
    _playlist.removeWhere((s) => songs.any((n) => n.id == s.id));
    _playlist.addAll(songs);
    _originalPlaylist = List.from(_playlist);
    _savePlaylistIfChanged();
  }

  /// 从导航上下文取酷狗提供者（与歌词推送同一取法，避免引入新的装配入口）。
  KugouProvider? _readKugouProvider() {
    final testOverride = kugouProviderForTest;
    if (testOverride != null) return testOverride;
    final ctx = appNavigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return null;
    return ctx.read<KugouProvider>();
  }

  // 未登录时尝试播放需联网歌曲,通知 UI 弹窗
  void Function()? onLoginRequired;

  /// 「一起听」房主播放守卫：由宿主装配层注入（默认不注册）。
  ///
  /// 房主在房间里是播放权威且每次起播都会上报服务端，本地起播绕不过去——
  /// 房间歌单外的曲目（典型为本地音乐）若照播，服务端会收到一个不存在的
  /// hash，成员会跟着拿到无法解析的曲目。故所有 UI 播放入口统一在此拦截：
  /// 返回 true 表示调用方不要继续播放（由守卫负责给出提示）。
  ///
  /// 必须是同步回调：检查发生在起播前，异步等待会让首帧就先播了本地文件。
  ///
  /// 只覆盖 UI 主动播放；自动续播（next/previous/播放结束）不经过它，
  /// 否则会与房间自身的远端纠偏互相打架。
  bool Function(Song song)? onRoomOwnerInterceptPlayback;

  /// 「一起听」房主播放态通告：本地暂停/恢复后转报服务端让成员跟随。
  ///
  /// 播放器自身的暂停/恢复按钮没有房间概念（迷你播放器、全屏播放器、
  /// 桌面歌词、耳机按键等都会走 [pause]/[resume]），若不在这里统一通告，
  /// 房主用播放器按钮暂停时房间与成员端不会同步。
  ///
  /// [playing] 为 true 表示已恢复播放。**只在用户主动操作时触发**：
  /// 房间自身的远端纠偏（`_applyRemotePlayback`）在内部置位
  /// [_suppressPlaybackNotify]，避免回声造成上报风暴。
  void Function(bool playing)? onPlaybackStateChangedByUser;

  /// 用户拖动进度后的位置通告（毫秒）。
  ///
  /// 与 [onPlaybackStateChangedByUser] 同源：**只在用户主动 seek 时触发**。
  /// 一起听房主据此上报 `player_operation(action=2)` 让成员跟随进度；成员据此
  /// 立刻复同步回房间位置。
  ///
  /// 内部复位式 seek（单曲循环重播、上一首绕回）必须走 [_seekInternally]，
  /// 否则房主会把 `progress=0` 上报给房间，成员被拉到开头。
  void Function(int positionMs)? onSeekedByUser;

  // —— 一起听会话委托（由宿主装配层注入，默认不注册）——

  /// 听众在房间内自然播完：只暂停本机等待房主切歌（对齐 EchoMusic
  /// autoNextSuppressed）。返回 true 表示已接管，completed 分支不再连播。
  /// 实现方应走公开 pause()，让 onPlaybackStateChangedByUser 置上本机暂停豁免。
  bool Function()? onRoomGuestCompletionPause;

  /// 房主在房间内自然播完：由房间会话切到房间歌单下一首并按 is_auto 上报。
  /// 返回 true 表示已接管。单曲循环模式下装配层返回 false（保留本地重播语义）。
  bool Function()? onRoomOwnerCompletionSwitch;

  /// 房主手动上一首/下一首：路由到房间歌单相邻曲目并上报 switch_song。
  /// 返回 true 表示已接管，本地队列不动作。
  bool Function({required bool forward})? onRoomOwnerSkip;

  /// 听众手动上一首/下一首：直接拦截（返回 true），由装配层提示「由房主控制」。
  bool Function()? onRoomGuestSkipBlocked;

  /// 一起听会话是否正在接管播放器（用于禁用交叉淡化：叠化会吞掉 completed
  /// 事件、干扰切歌上报；对齐 EchoMusic remote-session 队列禁 gapless）。
  bool Function()? onRoomSessionActive;

  /// 房主播放模式变化：同步到房间（player_operation action=1）。
  /// 入参为众乐房 play_mode 口径：1=顺序 2=单曲循环 3=随机。
  void Function(int playMode)? onRoomPlayModeChanged;

  // —— 定时关闭到点退出（由壳层注入，公开构建不注册）——

  /// 「结束后减少待机耗电」开启且定时到点（含 endOfTrack 播完收尾）时的
  /// 退出回调：壳层实现复用「退出 App」序列（stopForAppExit 停播落盘 →
  /// 停本地 Rust 服务 → Android 结束任务 / 桌面端 SystemNavigator 兜底）。
  /// 未注入（测试 / 未接线）时到点保持原有的仅暂停行为。
  Future<void> Function()? onSleepTimerExit;

  // —— 一起听听众起播确认（由宿主装配层注入，默认不注册）——

  /// 听众起播前是否需要弹「脱离房间播放 / 申请点歌」确认窗（同步判定）。
  ///
  /// **必须是同步回调**：真正的弹窗是异步的（见 [onRoomGuestPlayConfirm]），
  /// 但「要不要弹」必须先同步判定——不需要弹的调用（不在房间、房主、房间自己的
  /// 跟随装载、本地文件）绝不能因此多出一个 `await`/microtask 让位点，
  /// 否则房间跟随装载与本地文件起播都会被平白推迟一帧。
  bool Function(Song song)? shouldConfirmRoomGuestPlay;

  /// 听众起播确认窗（异步）。返回 true 表示允许继续起播；false 表示用户取消或
  /// 已改走「申请点歌」，调用方必须停手。
  ///
  /// **只在 [shouldConfirmRoomGuestPlay] 返回 true 时才被调用**。
  Future<bool> Function(Song song)? onRoomGuestPlayConfirm;

  /// 内部纠偏期间抑制 [onPlaybackStateChangedByUser]（防止回声上报）。
  bool _suppressPlaybackNotify = false;

  /// 在房间远端纠偏的执行窗口内抑制「用户操作类」通告
  /// （[onPlaybackStateChangedByUser] 与 [onSeekedByUser]）。
  /// 供 [ListenTogetherProvider] 在施加远端暂停/恢复/seek 时包裹调用。
  Future<T> suppressPlaybackNotify<T>(Future<T> Function() action) async {
    final previous = _suppressPlaybackNotify;
    _suppressPlaybackNotify = true;
    try {
      return await action();
    } finally {
      _suppressPlaybackNotify = previous;
    }
  }

  /// 仅在用户主动暂停（非纠偏）时通告房间。
  ///
  /// **不再检查抑制窗口**：房间纠偏的 pause/resume 已改走 notifyRoom:false
  /// 内部通道，抑制窗口现在只服务于 seek 通告（[_notifySeekToRoom]）。
  /// 若这里仍检查抑制，纠偏 seek（在线源可达数秒）在途时用户真实的暂停/
  /// 恢复通告会被吞掉——豁免登记不上，轮询把用户拉回播放，无限拉锯（实测）。
  void _notifyPlaybackStateToRoom(bool playing) {
    onPlaybackStateChangedByUser?.call(playing);
  }

  /// 仅在用户主动 seek 时通告房间（远端纠偏被 [suppressPlaybackNotify] 抑制；
  /// [force] 供进度条松手等用户显式动作绕过抑制窗口，见 [seek]）。
  void _notifySeekToRoom(int positionMs, {bool force = false}) {
    if (_suppressPlaybackNotify && !force) return;
    onSeekedByUser?.call(positionMs);
  }

  /// 内部复位式 seek（从头重播 / 绕回）：抑制房间通告后转发给 [seek]。
  ///
  /// 同步置位再转发是安全的：通告发生在 [seek] 的同步前缀（平台 await 之前），
  /// 因此 finally 复位不会漏掉通告窗口。
  Future<void> _seekInternally(Duration position) async {
    final previous = _suppressPlaybackNotify;
    _suppressPlaybackNotify = true;
    try {
      await seek(position);
    } finally {
      _suppressPlaybackNotify = previous;
    }
  }

  // —— 入房前播放快照（一起听退房恢复用）——

  /// 当前播放快照：队列 + 原始队列 + 索引 + 位置 + 播放态。
  /// 队列元素直接持有 Song 实例引用（退房恢复时 Song 元数据已随富化更新也无碍）。
  ({
    List<Song> playlist,
    List<Song> originalPlaylist,
    int index,
    Duration position,
    bool playing,
  })?
  capturePlaybackSnapshot() {
    final song = _currentSong;
    if (song == null || _playlist.isEmpty) return null;
    return (
      playlist: List<Song>.from(_playlist),
      originalPlaylist: List<Song>.from(_originalPlaylist),
      index: _currentIndex,
      position: _position,
      playing: _isPlaying,
    );
  }

  /// 恢复入房前快照：整表回写并从记录位置继续（仅一起听退房路径调用）。
  Future<void> restorePlaybackSnapshot({
    required List<Song> playlist,
    required List<Song> originalPlaylist,
    required int index,
    required Duration position,
    required bool playing,
  }) async {
    if (playlist.isEmpty) return;
    final playbackRequest = _issuePlaybackRequest();
    _playlist = List<Song>.from(playlist);
    _originalPlaylist = List<Song>.from(originalPlaylist);
    _currentIndex = index.clamp(0, _playlist.length - 1);
    _currentSong = _playlist[_currentIndex];
    _updatePosition(position);
    _updateNotification();
    _savePlaylistIfChanged();
    notifyListeners();
    final result = await _resolveAndPlayCurrentSong(
      play: playing,
      seekTo: position > Duration.zero ? position : null,
      playbackRequest: playbackRequest,
    );
    if (!result.succeeded) {
      // 退房恢复失败与常规起播同口径：网络类转自愈会话。
      _failResolution(_currentSong, _resolveErrorText(_currentSong));
    }
    notifyListeners();
  }

  // —— Lyricon 钩子字段 ——
  // 记录上次推送给 Lyricon 的「id + 元数据」签名，用于在 notifyListeners 回调中
  // 检测切歌与元数据变化（PlayerProvider 没有专门的切歌回调，用 addListener
  // 监听自身是最小侵入方式）
  String? _lastLyriconSongSig;
  // 歌词异步拉取的竞态 token：每次切歌自增，过期结果被丢弃
  int _lyriconFetchToken = 0;
  // Lyricon 周期位置推送的节流时间戳（墙钟）：原生 setPosition 已改为喂
  // Auto PlaybackState，SDK 按 elapsedRealtime 在两次更新间插值平滑；
  // ~200ms 的 positionStream 不必逐拍转发，1s 兜底校正即可。
  // 切歌 / seek / 播放态翻转各有独立即时推送点（并会刷新本时间戳）。
  DateTime? _lastLyriconPositionPushAt;

  // —— 播放状态持久化 ——
  final PlayerStateRepository _stateRepo;
  bool _stateRestored = false;
  // 冷启动持久化状态读取是否已结束：区分「启动恢复中暂时无歌」与「确实无歌」，
  // 供无歌曲占位 UI 判断，避免恢复完成前闪一下占位。
  bool _initialStateSettled = false;
  bool get initialStateSettled => _initialStateSettled;
  void _markInitialStateSettled() {
    if (_initialStateSettled || _isDisposed) return;
    _initialStateSettled = true;
    notifyListeners();
  }

  // 「记忆播放状态」开关（默认开启）。关闭时：冷启动不恢复上次播放、
  // 不再写游标/队列持久化数据；开启瞬间起重新开始积累。
  bool _restoreMemoryEnabled = true;
  Future<void> _restoreMemorySettingsTail = Future<void>.value();
  int _restoreMemorySettingsGeneration = 0;
  // 保存防抖计时器：避免 positionStream 每 200ms 都写磁盘
  Timer? _saveDebounce;

  PlayerProvider({
    Duration audioSourceLoadTimeout = kAudioSourceLoadDeadline,
    @visibleForTesting Duration? playbackDiagnosticSampleInterval,
    PlaybackRecoveryBudget? failedRecoveryBudget,
    PlayerStateRepository? stateRepository,
    @visibleForTesting bool? isAndroidForTest,
    @visibleForTesting bool? isWindowsForTest,
  }) : _audioSourceLoadTimeout = audioSourceLoadTimeout,
       _playbackDiagnosticSampleInterval =
           playbackDiagnosticSampleInterval ?? const Duration(seconds: 10),
       _stateRepo = stateRepository ?? PlayerStateRepository(),
       // 未注入（生产）时使用「后台长退避 + 前台秒级快速退避」双档预算；
       // 测试注入自定义预算时前台档回退为其 backoff，行为不变。
       _failedRecoveryBudget =
           failedRecoveryBudget ??
           PlaybackRecoveryBudget(
             maxAttempts: 4,
             backoff: const [
               Duration(seconds: 30),
               Duration(seconds: 60),
               Duration(seconds: 120),
             ],
             foregroundBackoff: const [
               Duration(seconds: 1),
               Duration(seconds: 2),
               Duration(seconds: 4),
               Duration(seconds: 8),
             ],
           ),
       _isAndroidPlatform = isAndroidForTest ?? Platform.isAndroid,
       _isWindowsPlatform = isWindowsForTest ?? Platform.isWindows {
    WidgetsBinding.instance.addObserver(this);
    _initAudioService();
    // 监听自身变化检测切歌 → 推送 Lyricon（仅 enabled 时实际推送）
    addListener(_handleLyriconSongChange);
    // 切歌通知到达 UI 前先关闭上一首的高清封面门控，防止新封面抢跑。
    addListener(_resetArtworkGateOnSongChange);
    // 同步「是否正在播放在线歌曲」到听歌等级服务（累计本地听歌时长用）
    addListener(_syncListeningGradeOnline);
    // CSCC 真实播放事件上报（/user/listen/report）：切歌 → 补发前一首 end + 发新 start。
    // 与上面的差量链路并存，互不干扰；开关共用 settings_upload_listening_duration。
    addListener(_handleListenReportSongChange);
    // 注入设备参数懒加载器：上报服务在取参前 await 它，保证同一播放段的
    // start/end 使用一致的机型/系统版本（Rust 会话缓存 key 含机型，漂移会重复建会话）。
    ListenReportService.instance.setDeviceInfoLoader(
      _ensureListenReportDeviceInfo,
    );
    // 监听 Lyricon 连接状态：headless 唤醒等场景下 auto_restored/connected
    // 事件到达时可能晚于状态恢复的 notifyListeners，这里补推当前歌曲，
    // 否则词幕不会自动连接显示（PlayerProvider 自己监听自己无法感知 Lyricon 启用）。
    LyriconProviderService.instance.addListener(_handleLyriconEnabledChanged);
    // 歌词源面板切换版本后，词幕（Lyricon）推送也要换成新版本
    LyricSelectionController.instance.addListener(_handleLyricSelectionChanged);
  }

  String? _artworkGateSongId;

  void _resetArtworkGateOnSongChange() {
    final songId = _currentSong?.id;
    if (songId == _artworkGateSongId) return;
    _artworkGateSongId = songId;
    artworkHighResolutionAllowed.value = false;
  }

  /// 推送当前「在线歌曲播放中」状态到听歌等级服务。
  /// notifyListeners 在播放/暂停/切歌时触发（高频位置更新走 positionNotifier，
  /// 不触发全量通知），此方法开销极小。
  void _syncListeningGradeOnline() {
    final playingOnline = (_currentSong?.isOnline ?? false) && _isPlaying;
    ListeningGradeService.instance.setListeningOnline(playingOnline);
    // 历史遗留：曾在「开始播放在线歌曲」时补发一次 /playhistory/upload，用于让
    // 按真实播放统计记账的账号累计时长。该补偿链路已由 CSCC 真实播放事件
    // （/user/listen/report，见 [_handleListenReportSongChange]）取代 —— 后者携带
    // 扣除暂停/拖动后的真实时长与播放结束状态，语义正确且不与「播放历史」混淆，
    // 故此处不再重复上报，避免同一首歌被两条链路各记一次。
    // 保留 [uploadPlayHistory] 方法本身：收藏夹/歌单页等「确实要写播放历史」的
    // 场景仍可复用。
  }

  // —— CSCC 真实播放事件上报（`/user/listen/report`）——
  // 记录上一首已发过 start 的歌曲 id；id 变化即切歌边沿。
  String? _lastListenReportSongId;

  /// 监听自身 notifyListeners：切歌时上报 CSCC `end` + `start`。
  ///
  /// PlayerProvider 无专门切歌回调（playSong/next/previous/playSongAt 多处切歌），
  /// 与 [_handleLyriconSongChange] 同法用 addListener 监听自身，首行 short-circuit。
  /// 登录态与开关由 [ListenReportService] 内部自行判定（未登录/未开启则不请求），
  /// 故此处只负责「切歌边沿」这一件事，不重复判定登录态。
  ///
  /// 云端播放历史（[PlayHistorySyncService]）挂在同一边沿：service 内部自持
  /// tracker 与 15s 阈值，未登录/开关关闭时静默跳过。
  void _handleListenReportSongChange() {
    final song = _currentSong;
    final songId = song?.id;
    if (songId == _lastListenReportSongId) return;

    // 切歌边沿：先把被换掉的那首按「切换下一首」结账，再开新的一首。
    if (_lastListenReportSongId != null) {
      // ignore: discarded_futures
      ListenReportService.instance.onSongEnded(
        reason: PlaybackEndReason.switched,
      );
      // ignore: discarded_futures
      PlayHistorySyncService.instance.onSongEnded(
        reason: PlaybackEndReason.switched,
      );
      // 听歌统计本地库同边沿结账（service 内部幂等，无活动段时直接返回）。
      // ignore: discarded_futures
      ListenStatsRecordService.instance.onSongEnded(
        reason: PlaybackEndReason.switched,
      );
    }
    _lastListenReportSongId = songId;

    if (song == null) return;
    // 云端播放历史：在线歌曲开新段（无 albumAudioId 的本地文件由 service 内部跳过）
    // ignore: discarded_futures
    PlayHistorySyncService.instance.onSongStarted(
      song: song,
      playing: _isPlaying,
    );
    // 听歌统计：本地歌也记录（不区分 isOnline、不要求登录），必须挂在
    // 下方 `if (!song.isOnline) return` 之前，否则本地歌整段丢失。
    // ignore: discarded_futures
    ListenStatsRecordService.instance.onSongStarted(
      song: song,
      playing: _isPlaying,
    );
    if (!song.isOnline) return;
    final mixsongid = song.albumAudioId;
    if (mixsongid == null || mixsongid.isEmpty) return;
    // ignore: discarded_futures
    ListenReportService.instance.onSongStarted(
      songId: songId!,
      mixsongid: mixsongid,
      // 如实传当前出声状态：切歌瞬间往往仍在缓冲（_isPlaying 尚未翻 true），
      // 传错会把缓冲等待算进 duration。
      playing: _isPlaying,
    );
  }

  /// CSCC 上报所需的设备参数（机型/系统版本）。懒解析一次并缓存。
  bool _listenReportDeviceInfoSet = false;

  Future<void> _ensureListenReportDeviceInfo() async {
    if (_listenReportDeviceInfoSet) return;
    _listenReportDeviceInfoSet = true;
    try {
      // 复用诊断导出同款设备信息通道（MediaStoreService.getDeviceSummary）。
      final summary = await MediaStoreService.getDeviceSummary();
      if (summary == null) return;
      final model = '${summary['manufacturer'] ?? ''} ${summary['model'] ?? ''}'
          .trim();
      final release = summary['release']?.toString();
      ListenReportService.instance.setDeviceInfo(
        deviceModel: model.isEmpty ? null : model,
        systemVersion: (release == null || release.isEmpty) ? null : release,
      );
    } catch (_) {
      // 取不到则留空，Rust 侧按 `dev` 配置与 system_version=9 兜底
    }
  }

  Future<void> _initAudioService() async {
    try {
      MediaNotificationService.initCallbacks();
      MediaNotificationService.onPrevious = () {
        if (!_isDisposed) previous();
      };
      MediaNotificationService.onNext = () {
        if (!_isDisposed) next();
      };
      MediaNotificationService.onTogglePlayPause = () {
        if (_isDisposed) return;
        if (_isPlaying) {
          pause();
        } else {
          resume();
        }
      };
      MediaNotificationService.onPlay = () {
        if (!_isDisposed) resume();
      };
      MediaNotificationService.onPause = () {
        if (!_isDisposed) pause();
      };
      MediaNotificationService.onSeekTo = (pos) {
        if (!_isDisposed) seek(Duration(milliseconds: pos));
      };
      MediaNotificationService.onSetLoopMode = (mode) {
        if (_isDisposed) return;
        setLoopMode(
          AppLoopMode.values.firstWhere(
            (m) => m.name == mode,
            orElse: () => AppLoopMode.off,
          ),
        );
      };
      // Windows SMTC 随机按钮（ISystemMediaTransportControls2）：系统把目标态
      // 算好后回传，这里直接设定而非自行取反。
      MediaNotificationService.onSetShuffle = (enabled) {
        if (_isDisposed) return;
        setShuffle(enabled);
      };
      // Windows SMTC 倍速按钮：setSpeed 内部自己夹到 0.25~4.0。
      MediaNotificationService.onSetPlaybackSpeed = (rate) {
        if (_isDisposed) return;
        setSpeed(rate);
      };
      // 概念版 4×1 小组件的播放模式键：与播放页底部模式按钮同一条 cyclePlayMode。
      // 装在这里而不是 DesktopLyricService——那里的 _player 是惰性绑定，未开桌面
      // 歌词时为 null，模式键会静默失效。
      MediaNotificationService.onCyclePlayMode = () {
        if (_isDisposed) return;
        cyclePlayMode();
      };
      final audioServiceModule = await _loadAudioService();
      _ensureNotDisposed();
      _audioService = audioServiceModule;
      // 焦点 GAIN / 通话挂断的自动恢复也回到 provider 的 [handleAutoResumeRequest]：
      // 1) 复用暂停淡入（0.01 起步 → playCommand → 500ms 斜坡），否则 AudioService
      //    直调 playCommand() 会按暂停时已还原的满音量直接起播，听感「恢复没有淡入」；
      // 2) 经用户暂停闩锁 [_userPaused] 闸门：用户主动暂停后，迟到的焦点 GAIN /
      //    通话结束事件一律拒绝，不再把播放器自动拉起。
      // 测试替身不是真实 AudioService 且用 noSuchMethod 兜底，故按真实类型注册。
      if (_audioService is AudioService) {
        _audioService.autoResumeRequest = handleAutoResumeRequest;
      }
      _audioInitialized = true;
      await _audioService.init();
      _ensureNotDisposed();
      if (Platform.isWindows) {
        await WindowsAudioOutputDeviceService.restore();
        _ensureNotDisposed();
      }
      _initStreams();
      // USB 独占关闭后自动恢复 delegate 输出：旧 usb HAL 输出流被独占 force
      // disconnect 杀死，只有重建 AudioTrack（复刻"暂停→重播"）才能重新出声。
      UsbAudioService.instance.onExclusiveDisabled =
          _handleUsbExclusiveDisabled;
      // 直写开启失败（含拔插广播触发的自动恢复失败 —— 那种情况原生没有
      // MethodChannel result，只能靠 onExclusiveFailed 事件）→ 关闭外层总开关，
      // 整体回到系统默认输出。
      UsbAudioService.instance.onExclusiveFailed =
          (String code, String message) {
            OutputModeCoordinator.instance.onExclusiveFailed(code, message);
          };
      // 输出两层开关（USB 独占 / 系统 Direct PCM）+ 效果链旁路。注册重建回调：
      // float 强制 / performanceMode / 缓冲都在 DefaultAudioSink.configure 生效，
      // 切档后必须重建 AudioTrack，复刻 USB 独占的 pause→play 机制。
      OutputModeCoordinator.instance
        ..volumeApplier = (double v) async {
          _volume = v.clamp(0.0, 1.0);
          await _audioService?.setVolume(_volume);
        }
        ..rebuildRequester = _rebuildOutputForModeChange
        // 进入 Direct PCM 的 unity 档时主动压到 1.0（setVolume 只在用户拖动时才走到）
        ..unityVolumeApplier = _applyUnityVolumeForDirectPcm;
      await DirectPcmService.instance.init();
      _ensureNotDisposed();
      await OutputModeCoordinator.instance.init();
      _ensureNotDisposed();
      // 端侧分离：后台探测模型可用性（不阻塞启动；模型缺失时 available=false，
      // 设置页的「端侧分离」项随之置灰）。失败静默，不影响启动。
      // lite 包无此能力（kStemSeparationAvailable=false），整行被 const 折叠。
      if (kStemSeparationAvailable) {
        unawaited(StemSeparationService.instance.init());
      }
      // 硬件解码播放（offload）：注入冲突判定器（任一条命中即让路），并恢复
      // 持久化开关。条件器全部是同步闭包，服务只在 refresh 时拉取，避免把
      // provider 状态变化逐条推给服务。
      // 注：每条 `=>` 闭包外面那层括号不能省 —— 箭头函数体是「表达式」，不加
      // 括号时下一行开头的 `..xxx =` 会被解析成对前一个 bool 表达式的级联。
      AudioOffloadService.instance
        ..speedIsNormal = (() => _speed == 1.0)
        ..dspActive = (() => ViperMasterService.instance.enabled)
        ..equalizerActive = (() => EqualizerService.instance.enabled)
        ..volumeNormalizationActive = (() =>
            _audioService?.volumeNormalizationEnabled ?? false)
        ..spectrumCapturing = (() =>
            SpectrumService.instance.isNativeCaptureActive)
        ..stemSeparationActive = (() => _accompanyStem)
        ..usbOrDirectPcmActive = (() =>
            UsbAudioService.instance.lastStatus['enabled'] == true ||
            OutputModeCoordinator.instance.isDirectPcmActive)
        ..crossfadeEnabled = (() => _crossfadeEnabled || _automixEnabled)
        ..gaplessEnabled = (() => _gaplessEnabled)
        ..isPlaying = (() => _isPlaying)
        ..rebuildRequester = _rebuildOutputForModeChange
        ..addListener(_onOffloadChanged);
      // 频谱原生采集状态变化同样会改变「硬解输出通道能否抢占」，回调服务重判。
      SpectrumService.instance.onCaptureStateChanged = () =>
          AudioOffloadService.instance.refresh();
      await AudioOffloadService.instance.init();
      _ensureNotDisposed();
      // 独占失败 / 拔线自动关闭：消费一次提示并告知 UI。
      _outputModeListener = _onOutputModeChanged;
      OutputModeCoordinator.instance.addListener(_outputModeListener!);
      await _loadDefaultQuality();
      _ensureNotDisposed();
      await _syncIgnoreAudioFocus();
      _ensureNotDisposed();
      // 恢复「音频焦点中断策略」设置（重启后保留用户选择）
      await _syncAudioFocusMode();
      _ensureNotDisposed();
      // 恢复持久化的应用内音量（重启后保留）
      await _restoreVolume();
      _ensureNotDisposed();
      // 读取交叉淡化设置到字段缓存（判定在 positionStream 高频路径上）
      await _loadCrossfadeSettings();
      _ensureNotDisposed();
      // 恢复「过滤 Live/现场版本」开关（重启后保留用户选择）
      await _loadLiveFilterSettings();
      _ensureNotDisposed();
      // 恢复音质降级提示开关（重启后保留用户选择）
      _showQualityDowngradeToast = await SettingsRepository()
          .getShowQualityDowngradeToast();
      _ensureNotDisposed();
      // 恢复「音频播放失败时尝试 MV 音频」开关（重启后保留用户选择）
      _mvAudioFallbackEnabled = await SettingsRepository()
          .getMvAudioFallbackEnabled();
      _ensureNotDisposed();
      // 恢复「关闭本地音乐评论区」开关（重启后保留用户选择）。
      // 加载后按需通知一次：播放器若已挂载，据此重建 tab 结构。
      final closeLocalMusicComments = await SettingsRepository()
          .getCloseLocalMusicComments();
      _ensureNotDisposed();
      if (_closeLocalMusicComments != closeLocalMusicComments) {
        _closeLocalMusicComments = closeLocalMusicComments;
        notifyListeners();
      }
      // 恢复「记忆播放状态」开关（关闭时不恢复也不保存播放进度）
      _restoreMemoryEnabled = await SettingsRepository()
          .getRestoreMemoryEnabled();
      _ensureNotDisposed();
      // 恢复上次播放状态
      await _restoreState();
    } catch (e) {}
    // 即使上面前置步骤失败未走到 _restoreState，也要结束启动恢复窗口。
    _markInitialStateSettled();
    // 无论初始化是否成功都通知原生端：状态恢复流程已结束。
    // 进程被杀场景下 AudioPlaybackService 等待该信号后才派发线控耳机命令
    //（唤醒播放），避免对尚未就绪的播放器派发命令导致空操作。
    try {
      await MediaNotificationService.notifyPlayerReady();
    } catch (_) {}
    // 就绪信号：放在方法最后，无论上面任何一步失败都保证完成。
    // 【时序不变量】完成点必须保持在 _restoreState 之后（外部播放依赖它
    // 先恢复旧歌进度，避免旧 seek 落在新音源上）。后续重构不得前移。
    if (!_audioReadyCompleter.isCompleted) _audioReadyCompleter.complete();
  }

  /// 恢复持久化的应用内音量（App 关闭重启后音量设置保留）。
  Future<void> _restoreVolume() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble('player_volume');
      if (saved != null) {
        _volume = saved.clamp(0.0, 1.0);
        await _audioService?.setVolume(_volume);
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> _loadDefaultQuality() async {
    try {
      _isWifiNetwork = await _detectIsWifi();
      await _loadQualityForNetwork();
      await _initNetworkWatch();
    } catch (e) {}
  }

  /// 探测当前是否 WiFi：移动数据/蓝牙等一律按移动网络处理；无连接或探测
  /// 失败时按 WiFi（桌面开发等场景无蜂窝网，WiFi 分支作为默认回退）。
  Future<bool> _detectIsWifi() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return _resultsAreWifi(results);
    } catch (_) {
      return true;
    }
  }

  /// connectivity_plus 返回的是连接类型列表：只要不含移动数据即按 WiFi 处理
  /// （覆盖 wifi / ethernet / vpn / other / none）。
  static bool _resultsAreWifi(List<ConnectivityResult> results) =>
      !results.contains(ConnectivityResult.mobile);

  /// 监听网络类型切换：仅刷新 [AudioQuality]，不重新解析当前歌曲，
  /// 新音质在下一首播放时生效（切歌走 _resolveAndPlayCurrentSong 用新值）。
  /// 同时感知「断网→恢复」转变：网络恢复时自动重试处于加载失败状态的当前歌曲
  /// （挂后台切歌失败后，网络一恢复即自动续播，无需用户手动操作）。
  Future<void> _initNetworkWatch() async {
    try {
      _connectivitySub ??= Connectivity().onConnectivityChanged.listen((
        results,
      ) {
        final hasNetwork = !results.contains(ConnectivityResult.none);
        final wasConnected = _lastHasNetwork;
        // 恢复判断必须读取当前事件携带的新网络状态，避免仍以离线分类而漏掉重试。
        _lastHasNetwork = hasNetwork;
        if (hasNetwork && !wasConnected) {
          _retryFailedPlayback();
        }
        _onNetworkChanged(_resultsAreWifi(results));
      });
    } catch (_) {}
  }

  void _onNetworkChanged(bool isWifi) {
    if (_isWifiNetwork == isWifi) return;
    _isWifiNetwork = isWifi;
    _loadQualityForNetwork();
    // 网络类型变化（含断网→恢复）时，若当前歌曲处于加载失败状态则自动重试
    _retryFailedPlayback();
  }

  /// 网络恢复或回到前台时，自动重试处于「加载失败」状态的当前歌曲。
  /// 仅当存在失败标记（[_resolveError] 非空）且未在播放/解析中时触发，
  /// 避免打扰用户主动暂停的播放。成功后停止后台兜底重试定时器。
  Future<void> _retryFailedPlayback() async {
    if (_resolveError == null) return;
    // 用户主动暂停闩锁：暂停之后（含息屏深睡唤醒后集中放行的兜底定时器 /
    // 网络恢复 / 回前台事件）不再自动重试起播，等用户显式点播放。
    if (_userPaused) {
      _logPlaybackEvent(
        'retry.blocked',
        request: _diagnosticPlaybackRequest,
        song: _currentSong,
        outcome: 'user_paused',
        source: 'failed_retry',
      );
      return;
    }
    if (_currentIndex < 0 || _playlist.isEmpty) return;
    if (_isPlaying ||
        _isResolvingUrl ||
        _retryFailedFlight.inFlightToken != null) {
      return;
    }
    final song = _currentSong;
    final recoveryPosition = _failedPlaybackPosition ?? _position;
    if (_autoRecoveryBlockedByPlatformError) {
      _stopRetryFailedTimer();
      return;
    }
    final apiClient = KugouApiClient();
    final failureKind = classifyPlaybackRecoveryFailure(
      hasFailure: _resolveError != null,
      userCanceled:
          _lastRequestCancellationSource ==
          _PlaybackRequestCancellationSource.userPause,
      authenticationRequired: !apiClient.isLoggedIn,
      paidContent: song?.isLongAudio ?? false,
      networkAvailable: _lastHasNetwork,
    );
    // 登录门槛、付费章节和断网都等待外部状态变化，不消耗自动重试预算。
    if (song == null ||
        !song.isOnline ||
        failureKind != PlaybackRecoveryFailureKind.transientResolution) {
      // 鉴权/付费等确定性失败若中途接管，必须作废自愈会话，让错误条重新可见
      //（断网不在此列：会话继续等待网络恢复事件，UI 保持静默）。
      if (failureKind == PlaybackRecoveryFailureKind.authenticationRequired ||
          failureKind == PlaybackRecoveryFailureKind.paidContent) {
        _clearNetworkRecoverySession();
      }
      _stopRetryFailedTimer();
      return;
    }
    if (!_failedRecoveryBudget.tryConsume(song.id)) {
      // 前台自愈预算耗尽：不再自动重试，也不再投放常驻错误条——只 toast
      // 一次；用户再次点播或网络恢复事件会开启新的恢复窗口。
      if (!_isAppBackgrounded &&
          _networkRecoverySongId == song.id &&
          !_networkFailureToasted) {
        _networkFailureToasted = true;
        showToast(
          safePlaybackErrorMessage('播放失败，请检查网络') ?? '播放失败，请检查网络',
          long: true,
        );
      }
      _stopRetryFailedTimer();
      return;
    }
    final token = _retryFailedFlight.tryStart();
    if (token == null) return;
    // 标记自动重试在途：期间到来的用户触发失败不再叠 kick（见 _failResolution）。
    _autoRecoveryActive = true;
    try {
      // 失败重试时使旧在线URL失效，强制走完整解析链路重新拿地址。
      // 否则当前Song仍带有旧URL，解析器会直接重播同一个已失效资源。
      final currentSong = _currentSong;
      if (currentSong?.id == song.id && currentSong!.url != null) {
        final invalidatedSong = currentSong.copyWith(clearUrl: true);
        _currentSong = invalidatedSong;
        if (_currentIndex >= 0 && _currentIndex < _playlist.length) {
          _playlist[_currentIndex] = invalidatedSong;
        }
        _prefetchedUrlQuality.remove(song.id);
      }
      final result = await _resolveAndPlayCurrentSong(
        seekTo: recoveryPosition > Duration.zero ? recoveryPosition : null,
      );
      if (!_retryFailedFlight.isCurrent(token) ||
          _currentSong?.id != song.id ||
          _isDisposed) {
        return;
      }
      if (result.succeeded) {
        _failedPlaybackPosition = null;
        _failedRecoveryBudget.reset(song.id);
        _clearResolveError();
        _stopRetryFailedTimer();
        notifyListeners();
      } else {
        // 前台/后台失败都排下一次退避重试（前台秒级、后台分钟级）。
        _scheduleNextFailedRetry(song.id);
      }
    } catch (error) {
      if (_retryFailedFlight.isCurrent(token) &&
          _currentSong?.id == song.id &&
          !_isDisposed) {
        _logPlaybackEvent(
          'recovery.failed',
          request: _diagnosticPlaybackRequest,
          song: song,
          outcome: 'exception',
          error: error,
          retryable: true,
        );
        // 前台自动链内的异常也接管为静默自愈（不再弹「请稍后重试」常驻条）。
        _failResolution(_currentSong, '播放恢复失败，请稍后重试');
        _scheduleNextFailedRetry(song.id);
      }
    } finally {
      _autoRecoveryActive = false;
      _retryFailedFlight.releaseIfOwned(token);
    }
  }

  /// 后台失败兜底重试：App 在后台且当前歌曲加载失败时，周期性重试直到成功
  /// 或有限预算耗尽。回前台会取消计时并开启新的恢复窗口。
  void _startRetryFailedTimer() {
    if (_resolveError == null || _retryFailedTimer != null) return;
    _scheduleNextFailedRetry(_currentSong?.id);
  }

  /// 排下一次失败重试：前台按秒级快速退避（网络抖动尽快自愈且全程静默），
  /// 后台保持分钟级长退避。预算耗尽返回 null，链自然停止。
  void _scheduleNextFailedRetry(String? songId) {
    if (_resolveError == null || songId == null || _retryFailedTimer != null) {
      return;
    }
    final delay = _failedRecoveryBudget.nextDelay(
      background: _isAppBackgrounded,
    );
    if (delay == null) return;
    final sequence = _retryFailedFlight.sequence;
    _retryFailedTimer = Timer(delay, () {
      _retryFailedTimer = null;
      if (_retryFailedFlight.isCurrent(sequence) &&
          _currentSong?.id == songId) {
        _retryFailedPlayback();
      }
    });
  }

  void _stopRetryFailedTimer() {
    _retryFailedTimer?.cancel();
    _retryFailedTimer = null;
  }

  /// 按当前网络类型从仓库读取对应音质并更新 [AudioQuality]。
  Future<void> _loadQualityForNetwork() async {
    final settings = SettingsRepository();
    final qualityValue = await settings.getQualityForNetwork(_isWifiNetwork);
    // 兼容旧版本存储的遗留值：hq→320, sq→flac, standard→128, hires→high
    final mapped = _legacyQualityMap[qualityValue] ?? qualityValue;
    // 实验开关关闭时，蝰蛇母带档钳回 Hi-Res（与设置页显示一致，不改写存储值）
    final tapeEnabled = await settings.getViperTapeQualityEnabled();
    final effective = (mapped == AudioQuality.viper.value && !tapeEnabled)
        ? AudioQuality.hires.value
        : mapped;
    final quality = AudioQuality.values.firstWhere(
      (q) => q.value == effective,
      orElse: () {
        return AudioQuality.standard;
      },
    );
    if (_audioQuality != quality) {
      _audioQuality = quality;
      notifyListeners();
    }
  }

  /// 设置页修改任一网络音质后调用：按当前网络重新读取音质，下一首播放生效。
  /// 不打断正在播放的歌曲。
  Future<void> refreshQualityForNetwork() async {
    try {
      _isWifiNetwork = await _detectIsWifi();
      await _loadQualityForNetwork();
    } catch (_) {}
  }

  /// 把「忽略音频焦点」设置同步到 AudioService，使播放器中断处理即时生效。
  Future<void> _syncIgnoreAudioFocus() async {
    try {
      final ignore = await SettingsRepository().getIgnoreAudioFocus();
      // 注意：必须调 setIgnoreAudioFocus 方法（内部会同步 native Media3 的
      // ignore 标志）。AudioService 只有 getter ignoreAudioFocus、没有属性
      // setter——属性赋值 `ignoreAudioFocus = ignore` 在 dynamic 上抛
      // NoSuchMethodError 被 catch 吞掉，导致重启后开关状态从不恢复。
      // ignore: avoid_dynamic_calls
      await _audioService?.setIgnoreAudioFocus(ignore);
    } catch (_) {}
  }

  /// 设置「忽略音频焦点」开关：持久化 + 即时同步到播放器中断处理。
  /// 通过 AudioService 的重激活让系统立即按新开关评估中断派发，无需重启。
  Future<void> setIgnoreAudioFocus(bool value) async {
    try {
      await SettingsRepository().setIgnoreAudioFocus(value);
      // ignore: avoid_dynamic_calls
      await _audioService?.setIgnoreAudioFocus(value);
    } catch (_) {}
  }

  /// 把「音频焦点中断策略」设置同步到 AudioService，使策略即时生效。
  Future<void> _syncAudioFocusMode() async {
    try {
      final mode = await SettingsRepository().getAudioFocusInterruptionMode();
      // ignore: avoid_dynamic_calls
      _audioService?.setInterruptionMode(mode);
    } catch (_) {}
  }

  /// 设置「音频焦点中断策略」：持久化 + 即时同步到播放器中断处理。
  Future<void> setAudioFocusInterruptionMode(
    AudioFocusInterruptionMode mode,
  ) async {
    try {
      await SettingsRepository().setAudioFocusInterruptionMode(mode);
      // ignore: avoid_dynamic_calls
      _audioService?.setInterruptionMode(mode);
    } catch (_) {}
  }

  /// 设置「音质降级提示」开关：持久化 + 更新内存缓存（同步判断路径）。
  Future<void> setShowQualityDowngradeToast(bool value) async {
    _showQualityDowngradeToast = value;
    notifyListeners();
    try {
      await SettingsRepository().setShowQualityDowngradeToast(value);
    } catch (_) {}
  }

  /// 「音频播放失败时尝试 MV 音频」开关当前值。
  bool get mvAudioFallbackEnabled => _mvAudioFallbackEnabled;

  /// 当前播放的是否为 MV 兜底音轨（UI 据此显示「MV」标识）。
  bool get isPlayingMvAudio => _isPlayingMvAudio;

  /// 设置「音频播放失败时尝试 MV 音频」开关：持久化 + 更新内存缓存。
  Future<void> setMvAudioFallbackEnabled(bool value) async {
    _mvAudioFallbackEnabled = value;
    notifyListeners();
    try {
      await SettingsRepository().setMvAudioFallbackEnabled(value);
    } catch (_) {}
  }

  /// 「记忆播放状态」开关：关闭即清除已保存的播放状态并停止写入；
  /// 重新开启后从下一次保存开始积累（冷启动恢复随之生效）。
  Future<void> setRestoreMemoryEnabled(bool value) {
    final generation = ++_restoreMemorySettingsGeneration;
    _restoreMemoryEnabled = value;
    notifyListeners();
    final operation = _restoreMemorySettingsTail.then((_) async {
      // 快速连续切换只让最后一次意图写设置；关闭时仍先清完此前已排队状态。
      if (generation != _restoreMemorySettingsGeneration) return;
      if (!value) {
        try {
          await _stateRepo.clearState();
        } catch (_) {}
      }
      if (generation != _restoreMemorySettingsGeneration) return;
      try {
        await SettingsRepository().setRestoreMemoryEnabled(value);
      } catch (_) {}
    });
    _restoreMemorySettingsTail = operation.catchError((Object _) {});
    return operation;
  }

  /// 「关闭本地音乐评论区」开关（默认开启）。
  bool get closeLocalMusicComments => _closeLocalMusicComments;

  /// 是否展示 [song] 的评论入口。
  /// 消费方：全屏播放器评论 tab、歌曲长按菜单「看评论」、播放失败弹窗「看评论」。
  /// 在线歌曲恒为 true；本地歌曲由 [closeLocalMusicComments] 决定。
  bool showsCommentsFor(Song song) =>
      song.isOnline || !_closeLocalMusicComments;

  /// 设置「关闭本地音乐评论区」：更新内存 → 通知（已挂载的播放器据此重建
  /// tab 结构）→ 持久化。
  Future<void> setCloseLocalMusicComments(bool value) async {
    if (_closeLocalMusicComments == value) return;
    _closeLocalMusicComments = value;
    notifyListeners();
    try {
      await SettingsRepository().setCloseLocalMusicComments(value);
    } catch (_) {}
  }

  Future<dynamic> _loadAudioService() async {
    return AudioServiceLoader.load();
  }

  /// USB 独占关闭后自动恢复 delegate 输出（复刻用户"暂停→重播"）。
  ///
  /// 根因：开启独占时 force disconnect 杀死了 usb HAL 的旧输出流，关闭独占后
  /// delegate AudioTrack 仍连在失效流上 → 数据照走但 DAC 无声；setPreferredDevice /
  /// pause / play 都不重建该流，只有 Media3 重建 AudioTrack（configure）才能让
  /// usb HAL 重新创建输出流。故收到 enabled→false 后，等 usb HAL 接管 DAC
  /// （closeDevice 交还内核需时间），再执行一次 pause→play 触发重建。
  Future<void> _handleUsbExclusiveDisabled() async {
    try {
      await Future.delayed(const Duration(milliseconds: 600));
      final player = _audioService;
      if (player == null || !_audioInitialized) return;
      if (!isPlaying) return;
      // ignore: avoid_dynamic_calls
      await player.pause();
      await Future.delayed(const Duration(milliseconds: 120));
      // ignore: avoid_dynamic_calls
      await player.playCommand();
      // ignore: avoid_print
      print(
        '[PlayerProvider] USB exclusive disabled — delegate re-route via pause/play',
      );
    } catch (_) {
      // 静默：恢复失败时用户手动暂停/重播仍可恢复
    }
  }

  /// 进入「系统 Direct PCM + unity 音量」档时把应用音量压到 1.0。
  ///
  /// bit-perfect 要求 track volume 恒为 1.0（否则 fast mixer 施加增益）。
  /// 用户原本的音量先记在协调器里，退出该档时由 [_onOutputModeChanged] 还原。
  Future<void> _applyUnityVolumeForDirectPcm() async {
    try {
      if (!OutputModeCoordinator.instance.forceUnityVolume) return;
      final current = _volume;
      if (current >= 0.999) return;
      OutputModeCoordinator.instance.rememberUserVolume(current);
      _volume = 1.0;
      await _audioService?.setVolume(1.0);
      notifyListeners();
      // ignore: avoid_print
      print('[PlayerProvider] Direct PCM unity 音量：$current -> 1.0');
    } catch (_) {
      // 静默：压音量失败不影响播放
    }
  }

  /// 输出模式切换后重配输出：复刻 [pause → play]（只有 Media3 重建 AudioTrack
  /// 才会重跑 `DefaultAudioSink.configure`，新的 float / performanceMode / 缓冲
  /// 才会生效）。
  Future<void> _rebuildOutputForModeChange() async {
    try {
      final player = _audioService;
      if (player == null || !_audioInitialized) return;
      if (!isPlaying) return;
      // ignore: avoid_dynamic_calls
      await player.pause();
      await Future.delayed(const Duration(milliseconds: 120));
      // ignore: avoid_dynamic_calls
      await player.playCommand();
      // ignore: avoid_print
      print(
        '[PlayerProvider] output mode changed — reconfigure via pause/play',
      );
    } catch (_) {
      // 静默：重建失败时用户手动暂停/重播仍会重配
    }
  }

  /// 输出模式切换/回退通知：消费回退提示、恢复 unity 档位前的音量。
  void _onOutputModeChanged() {
    // ignore: avoid_print
    print('[PlayerProvider] _onOutputModeChanged');
    final notice = OutputModeCoordinator.instance.consumeFallbackNotice();
    if (notice != null) {
      showToast(notice);
    }
    // 退出 Direct PCM 的 unity 档后，把用户原来的音量意图还回去。
    if (!OutputModeCoordinator.instance.forceUnityVolume) {
      final saved = OutputModeCoordinator.instance.takeSavedVolume();
      if (saved != null) {
        OutputModeCoordinator.instance.volumeApplier?.call(saved);
      }
    }
  }

  /// 硬解服务状态变化：消费一次待播提示并 Toast。
  ///
  /// 服务在 refresh 的同步通知链里回调本方法，故这里只做「取提示 + 弹 Toast」，
  /// 绝不能再回头调服务的方法，否则会自激成无限递归。
  void _onOffloadChanged() {
    try {
      final notice = AudioOffloadService.instance.consumeNotice();
      if (notice != null && notice.isNotEmpty) {
        showToast(notice);
      }
    } catch (_) {
      // 静默：提示失败不影响播放
    }
  }

  /// 冷启动恢复上次播放状态：加载歌曲、播放列表、恢复位置。
  Future<void> _restoreState() async {
    if (_stateRestored) return;
    _stateRestored = true;
    try {
      // 开关关闭：不恢复上次播放，并清除历史持久化数据，避免残留旧状态
      if (!_restoreMemoryEnabled) {
        await _stateRepo.clearState();
        return;
      }
      final state = await _stateRepo.restoreState();
      _ensureNotDisposed();
      if (state == null) return;

      // 外部调用歌曲（localPath 指向私有缓存拷贝）文件可能已被清理：
      // 跳过恢复并清掉持久化状态，避免恢复出无法播放的「幽灵歌曲」
      if (shouldSkipRestoredSong(state.currentSong)) {
        await _stateRepo.clearState();
        return;
      }

      _currentSong = state.currentSong;
      // 冷启动恢复出上次播放的歌：标记让 MiniPlayer 首次出现直接满显示、不弹入场动画
      if (_currentSong != null) kMiniPlayerSkipNextEntrance = true;
      _playlist = List.from(state.playlist);
      _originalPlaylist = List.from(state.playlist);
      _currentIndex = state.currentIndex;
      _loopMode = AppLoopMode.values.firstWhere(
        (m) => m.name == state.loopMode,
        orElse: () => AppLoopMode.off,
      );
      _shuffleEnabled = state.shuffleEnabled;
      // 恢复队列来源歌单标记：与队列持久化同刻写入、此处一并读回，收藏页
      // 封面的播放/暂停态在杀后台重开后立即可用。恢复在 _initAudioService
      // 异步链内完成，恢复前封面短暂无叠加属可接受（该时段队列尚未恢复，
      // 显示空闲语义正确）。persist:false——读回即写回无意义。
      _setPlayingSource(await _stateRepo.readPlayingSource(), persist: false);
      // 以恢复出来的进度作为初始发布值（不再"先置零"）。
      // 置零会让歌词视图/进度条在源装载完成前看到 0：歌词把行号判成第一行并
      // 用掉"首次定位瞬移"，等下面 seek 到真实位置后再从开头长距离滚回当前行
      //（用户看到"暂停后歌词从头滚到当前行"）。这里直接发布目标进度，
      // 装载期间的回退采样由 [_positionRewindGate] 抑制。
      _updatePosition(state.position);

      // 冷启动时清除在线歌曲的旧 URL（酷狗播放链接有时效性，上次会话的 URL 大概率已过期）
      // 强制 _resolveAndPlayCurrentSong 重新通过 API 获取有效链接。
      //
      // 必须用 `clearUrl: true`：`Song.copyWith` 是 `url: clearUrl ? null : url ??
      // this.url`（song.dart），传 `url: null` 等于什么都不清 —— 旧 URL 残留会让
      // _resolveAndPlayCurrentSongImpl 判成「URL 已就绪」而整段跳过 API 解析，
      // `_actualPlayingQuality` 永不回填（首曲音质停在偏好档位/占位上，直到切歌才恢复）。
      if (_currentSong != null && _currentSong!.isOnline) {
        _currentSong = _currentSong!.copyWith(clearUrl: true);
      }
      for (int i = 0; i < _playlist.length; i++) {
        if (_playlist[i].isOnline) {
          _playlist[i] = _playlist[i].copyWith(clearUrl: true);
        }
      }

      // just_audio 的 LoopMode 始终设 off：项目通过 setUrl 加载单一 AudioSource，
      // LoopMode.one/all 在单 source 下会自动循环且不触发 completed 事件，
      // 导致应用层 _handlePlaybackCompleted 无法接管切歌。循环逻辑完全由
      // 应用层 _loopMode + _handlePlaybackCompleted 控制。
      if (_audioService != null) {
        await _audioService.setLoopMode(just_audio.LoopMode.off);
        _ensureNotDisposed();
        await _audioService.setShuffleModeEnabled(false);
        _ensureNotDisposed();
      }

      // 构建播放源并 seek 到保存的位置（不自动播放，等用户手动触发）
      final result = await _resolveAndPlayCurrentSong(
        seekTo: state.position,
        play: false,
      );
      _ensureNotDisposed();
      if (result.succeeded) {
        _updatePosition(state.position);
      }
      // v70（冷启动恢复认领）：恢复流程（play:false）不经过 play()，原生 sActivePlayer
      // 恒为空 —— APS 的元数据推送只落进单槽 pending（旧歌迟到写入可覆盖新歌快照）、
      // currentMetadataGeneration()=-1（代次守卫失效）、getActiveMediaSession() 为空
      // （媒体键不走 onPlayerCommandRequest 拦截，播放/切歌被系统默认路径吞掉）。
      // 恢复流程跑完（无论 prepared/canceled/failed，只要还有恢复出的当前曲）即让原生
      // 认领会话身份，使冷启动暂停态与正常暂停态走同一条（v69 已修）的元数据/身份路径；
      // 原生侧自带守卫（已有在播活跃播放器不抢、伴唱轨不认领），重复调用幂等。
      // 必须在下面 _updateNotification() 之前认领，让恢复后的首次元数据推送直接落到
      // 活跃会话而不是 pending。
      if (_currentSong != null) {
        final claimed = await _audioService?.claimRestoredSession();
        // ignore: avoid_print
        print(
          '[PlayerProvider] restore claimRestoredSession=$claimed '
          '(resolve=${result.name})',
        );
        _ensureNotDisposed();
      }
      // 冷启动恢复完成即下发一次媒体通知元数据（含封面）。此前首次下发要等
      // playingStream/切歌事件，封面加载完全依赖当时的临时网络下载，在线封面
      // 偶发下载失败就空到下一次事件。与 restorePlaybackSnapshot 同式：恢复
      // 完成立即推送标题/歌手/封面（在线歌走 _pushNotificationWithCachedArtwork
      // 的本地缓存 file:// 覆盖路径），原生侧提前把封面载入磁盘缓存/媒体会话，
      // 用户点播放触发 playingStream 再次推送时命中缓存秒显。
      _updateNotification();
      notifyListeners();
    } catch (e) {
    } finally {
      _markInitialStateSettled();
    }
  }

  /// 游标保存节流间隔：播放中每 5s 落盘一次播放位置，直接杀后台最多丢
  /// 5s 进度。原实现是 3s 防抖——positionStream 每 200ms 触发一次、每次
  /// 都重置计时器，连续播放期间定时器永不触发，位置只在暂停/seek/切歌时
  /// 才落盘，杀后台即丢失整段播放进度。
  static const Duration _cursorSaveInterval = Duration(seconds: 5);
  DateTime _lastCursorSaveAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 位置流高频路径的保存调度（节流，不是防抖）：
  /// 距上次落盘 ≥5s 立即保存；否则挂一个到期的一次性尾随定时器
  /// （后续事件不重置它），保证播放中每 5s 必有一次落盘。
  /// 暂停后位置流停发，挂着的尾随定时器仍会触发，最终位置照常落盘。
  void _scheduleSave() {
    if (!_restoreMemoryEnabled) return;
    final now = DateTime.now();
    final elapsed = now.difference(_lastCursorSaveAt);
    if (elapsed >= _cursorSaveInterval) {
      _saveState();
      return;
    }
    final pending = _saveDebounce;
    if (pending == null || !pending.isActive) {
      _saveDebounce = Timer(_cursorSaveInterval - elapsed, _saveState);
    }
  }

  /// 立即保存游标类播放状态（切歌、暂停、循环模式变更、位置防抖时调用）。
  ///
  /// 只写当前歌/索引/位置/模式等小字段，不再全量序列化播放队列；
  /// 队列本体仅在结构变化时由 [_savePlaylistIfChanged] 持久化。
  void _saveState() {
    if (!_restoreMemoryEnabled) return;
    _saveDebounce?.cancel();
    _saveDebounce = null;
    // 刷新节流基线：pause/seek/切歌等显式保存路径同样计入 5s 窗口
    _lastCursorSaveAt = DateTime.now();
    _observeStateWrite(
      _stateRepo.saveCursor(
        currentSong: _currentSong,
        currentIndex: _currentIndex,
        position: _position,
        loopMode: _loopMode.name,
        shuffleEnabled: _shuffleEnabled,
      ),
      'cursor',
    );
  }

  /// 显式退出/切到桌面前保存当前游标并等待已排队的状态写入完成。
  ///
  /// 这只保证本次进程内的写入队列已经排空，不代表系统强杀时仍有机会完成落盘。
  Future<void> flushPersistence() async {
    _saveState();
    await _stateRepo.flush();
  }

  /// TV「退出 App」：立即停止播放输出、移除媒体通知并落盘结算。
  ///
  /// 与 [clearPlaylist] 的区别：**保留播放队列与游标**，下次冷启动仍恢复
  /// 上次歌曲（暂停态）；这里只负责「关闭音乐」，不清空用户列表。
  /// 停音频失败不阻断退出，由调用方继续关本地服务并结束任务。
  Future<void> stopForAppExit() async {
    // 退出 App = 停止语义：置用户暂停闩锁，退出途中任何内部恢复路径都不得起播。
    _userPaused = true;
    // 先让尚未完成的解析/装载请求失效，避免退出途中又被拉起播放。
    _invalidatePlaybackRequest(
      source: _PlaybackRequestCancellationSource.userStop,
    );
    _saveDebounce?.cancel();
    try {
      await _audioService?.stop();
    } catch (error, stack) {
      DiagnosticLogger.instance.e('退出 App：停止音频输出失败 $error\n$stack');
    }
    _isPlaying = false;
    notifyListeners();
    // 与 dispose 同口径结算：CSCC 收听段 + 云端播放历史，避免进程退出丢记录。
    _flushListenReportOnExit();
    _saveState();
    // 前台播放服务只挂在通知上（Manifest 中 stopWithTask=false），必须显式
    // 移除，否则「退出 App」后通知与播放服务会残留在后台。
    await MediaNotificationService.hideNotification();
    await _stateRepo.flush();
  }

  /// 队列结构变化（换歌单/增删/排序/随机）时保存队列本体 + 游标。
  ///
  /// 队列序列化在后台 isolate 执行，主线程零 JSON 开销。
  void _savePlaylistIfChanged() {
    if (!_restoreMemoryEnabled) return;
    _logPlaybackEvent(
      'queue.changed',
      request: _diagnosticPlaybackRequest,
      song: _currentSong,
      outcome: 'snapshot_saved',
      queueLength: _playlist.length,
      queueIndex: _currentIndex,
    );
    _observeStateWrite(_stateRepo.savePlaylist(_playlist), 'playlist');
    _saveState();
  }

  void _observeStateWrite(Future<void> write, String operation) {
    unawaited(
      write.catchError((Object error) {
        _logPlaybackEvent(
          'persistence.failed',
          request: _diagnosticPlaybackRequest,
          song: _currentSong,
          outcome: operation,
          error: error,
        );
      }),
    );
  }

  void _initStreams() {
    if (_audioService == null || !_audioInitialized) return;

    try {
      _positionSubscription = _audioService.positionStream.listen((position) {
        // 平台真实位置：CDN 限速看门狗只看它，不看可能被乐观写入的 _position
        final request = _diagnosticPlaybackRequest;
        if (_observePlatformPosition(position) && request != null) {
          _logPlaybackEvent(
            'firstProgress',
            request: request,
            song: _currentSong,
            elapsed: _diagnosticRequestClock?.elapsed,
            outcome: 'advanced',
          );
        }
        // P0: 高频位置更新只同步 positionNotifier，不再全量 notifyListeners，
        // 避免每 200ms 重建所有依赖 PlayerProvider 的 widget（MiniPlayer/封面等）
        _updatePosition(position);
        _updateNotificationPosition();
        // 防抖保存位置（3 秒）
        _scheduleSave();

        // 位置兜底：播放中 position >= duration 且 processingState 非 completed
        // 时主动触发切歌，防止 completed 事件丢失导致永不切歌（Media3 偶发）。
        // 换源装载后的防护窗按平台分流（Windows 长窗 / Android 短窗，成因见
        // [_inSpuriousCompletedGuardForEvent] 处注释）：Android 的 completed
        // **事件**本身不受时间窗拦截，故本窗口只决定兜底路径要不要让位，不会
        // 再出现两条检测路径同时失效的死区。
        final bool insideLoadGuard = _positionFallbackLoadGuardActive();
        final duration = _duration ?? Duration.zero;
        if (_isPlaying &&
            !insideLoadGuard &&
            !_gaplessPlaybackAttached &&
            duration > Duration.zero &&
            position >= duration &&
            _audioService?.processingState !=
                just_audio.ProcessingState.completed &&
            !_handlingCompletion) {
          print(
            '[PlaybackCompleted] position >= duration but not completed, '
            'triggering completion manually (pos=${position.inSeconds}s '
            'dur=${duration.inSeconds}s)',
          );
          _handlePlaybackCompleted();
        }
        // —— CDN 限速速率检测 + 预防性预取 ——
        // 每 _rateCheckInterval 采样一次位置，若前进量不足墙钟流逝的
        // _minPlaybackRate 倍（如弹跳在 1:00~1:01 之间，速率 ~0.1x），
        // 判定 CDN 限速卡死，刷新 URL 从断点续播。
        // 保护：仅在线歌曲、平台位置 >= 45s、播放中、非加载保护期。
        // 播放态用**平台真实值**（player.playing）而非 Dart 缓存 [_isPlaying]：
        // 实测暂停后 Dart 缓存被平台自恢复事件改回 true，把「用户暂停」
        // 误判成 CDN 限速并 _setUrlAndPlay 续播，直接把暂停的用户唤醒。
        //
        // **必须用平台上报位置 [_lastPlatformPosition]，不能用 [_position]**：
        // [_position] 会被本地乐观写成「请求的目标位置」（起播对齐、续播恢复的
        // `_updatePosition(seekTo)`），在线源尚未真正定位时它就是个假值。
        // 实测：一起听成员进房请求 seek 到 287s、平台实际从 0 起播，
        // 看门狗拿这个假值判定「速率异常 → CDN 限速」→ 刷新 URL 重设音源，
        // 把起播拖成 23 秒，期间房间同步的互斥锁一直被占（成员冻结且不再纠偏）。
        final watchdogPos = _lastPlatformPosition;
        final platformPlaying = _audioService?.player.playing ?? _isPlaying;
        if (platformPlaying &&
            !insideLoadGuard &&
            !_handlingCompletion &&
            _currentSong?.isOnline == true &&
            watchdogPos.inSeconds >= _stallMinPositionSec &&
            !_insideRateCheckGrace()) {
          final now = DateTime.now();
          final elapsed = now.difference(_rateCheckTime);
          if (elapsed >= _rateCheckInterval) {
            final advanced = watchdogPos - _rateCheckPos;
            // 缓冲仍充足时先消耗已到达的音频，避免瞬时位置流抖动触发换源，
            // 重建解码器反而制造可听的断续；缓冲逼近耗尽才刷新URL。
            final bufferedHeadroom =
                (_audioService?.player.bufferedPosition ?? watchdogPos) -
                watchdogPos;
            final stallDecision = classifyCdnStallWindow(
              advanced: advanced,
              elapsed: elapsed,
              bufferedHeadroom: bufferedHeadroom,
              minimumBufferedHeadroom: _minBufferedHeadroomForStallWait,
              minimumPlaybackRate: _minPlaybackRate,
            );
            if (_rateCheckSeenPlay &&
                stallDecision == CdnStallWindowDecision.refreshSource) {
              debugPrint(
                '[CdnStall] 播放速率异常且缓冲不足: '
                '${elapsed.inSeconds}s 内前进 ${advanced.inMilliseconds}ms '
                'bufferAhead=${bufferedHeadroom.inMilliseconds}ms '
                'decision=${stallDecision.name} '
                '(pos=${watchdogPos.inSeconds}s)，刷新 URL',
              );
              _handleCdnStall();
            }
            _rateCheckPos = watchdogPos;
            _rateCheckTime = now;
            _rateCheckSeenPlay = true;
          }
          // 预防性预取：position 接近限速点（~52s）时后台预取新 URL，
          // 卡死瞬间直接使用，免 API 请求等待。
          if (!_prefetchInFlight &&
              _prefetchedCdnSongId != _currentSong?.id &&
              watchdogPos.inSeconds >= _stallPrefetchPositionSec) {
            _prefetchCdnUrl();
          }
        }
        // 交叉淡化调度：与位置兜底共用同一个 ~200ms tick，无需额外 Timer
        _maybeCrossfade(position);
        // Lyricon 位置推送：墙钟 1s 节流（原先随 ~200ms positionStream 逐拍发）。
        // 原生 setPosition 走 Auto PlaybackState，SDK 在两次更新间按
        // elapsedRealtime 插值平滑；切歌 / seek / 播放态翻转另有即时推送点，
        // 这里只做 1s 兜底校正，省掉 80% 的 MethodChannel + Binder 调用。
        // 仅在播放中推送，暂停时跳过避免无意义 IPC。
        if (LyriconProviderService.instance.enabled && _isPlaying) {
          final now = DateTime.now();
          if (shouldPushLyriconPosition(now, _lastLyriconPositionPushAt)) {
            _lastLyriconPositionPushAt = now;
            try {
              LyriconProviderService.instance.setPosition(
                position.inMilliseconds,
              );
            } catch (_) {}
          }
        }
      }, onError: (e) {});

      _durationSubscription = _audioService.durationStream.listen((duration) {
        final changed = duration != _duration;
        _duration = duration;
        notifyListeners();
        // 时长回填必须补推一次通知：切歌瞬间 durationStream 还没给出新值，
        // _pushNotification 带着上一首（或 0）的时长进原生，Windows SMTC 的
        // UpdateTimelineProperties 在 duration<=0 时整段跳过 → EndTime 停在
        // 上一首。第三方任务栏歌词工具（TaskbarLyrics / AF Media Bar）正是
        // 从 EndTime 取曲长做歌词候选打分与进度换算的，拿到错的时长就取不到词。
        // 这里只在真正变化时补推，避免 durationStream 重复发同值造成通道洪泛。
        if (changed) {
          try {
            _updateNotification();
          } catch (_) {}
        }
      }, onError: (e) {});

      _playingSubscription = _audioService.playingStream.listen((isPlaying) {
        // 每次播放态迁移都留痕：实测存在「用户暂停后平台自恢复」的路径
        // （无 Dart resume 调用、无 guestResume 日志，但 _isPlaying 被置回
        // true），必须能看到事件本体才能定位来源。
        debugPrint('[PlayerState] playingStream → $isPlaying');
        _isPlaying = isPlaying;
        // 平台真的开始播了：收掉「等待起播」提示（本监听随后就会 notifyListeners）。
        if (isPlaying) _clearPlayStartWatch();
        _syncIdleKeepaliveStopTimer();
        _updatePlaybackDiagnosticSampling(isPlaying);
        WakelockService.instance.setSongPlaying(isPlaying);
        // CSCC 时长计时：暂停时停表、恢复时续表（墙钟累计，天然扣除暂停）。
        ListenReportService.instance.onPlayingChanged(isPlaying);
        // 云端播放历史同口径（独立 tracker，同一播放/暂停状态源）。
        PlayHistorySyncService.instance.onPlayingChanged(isPlaying);
        // 听歌统计同口径（独立 tracker，同一播放/暂停状态源）。
        ListenStatsRecordService.instance.onPlayingChanged(isPlaying);
        // try-catch：_updateNotification 内部（updateWidget 等）异常不应
        // 中断后续，否则暂停时 Kotlin 收不到 isPlaying=false，WakeLock 不释放
        try {
          _updateNotification();
        } catch (_) {}
        notifyListeners();
        // 播放/暂停切换时立即推 Lyricon，避免等下一个 positionStream tick
        // state 必须用 PlaybackStateCompat.STATE_PLAYING=3 / STATE_PAUSED=2
        if (LyriconProviderService.instance.enabled) {
          try {
            LyriconProviderService.instance.setPlaybackState(
              state: isPlaying ? 3 : 2,
              position: _position.inMilliseconds,
              speed: 1.0,
            );
            // 原生刚拿到精确位置，刷新节流时间戳，避免下一拍再补一条。
            _lastLyriconPositionPushAt = DateTime.now();
          } catch (_) {}
        }
      }, onError: (e) {});

      // ExoPlayer/播放器错误进诊断日志（app.log 随诊断报告导出）；
      // 192k 等超能力格式的 renderer 停喂/error 状态定位依赖此日志
      try {
        _playerErrorSubscription = _audioService.player.errorStream.listen((e) {
          // just_audio 0.10.x：code=10000000（kInterruptedErrorCode）表示「本次 load 被
          // 下一次 setUrl 抢占而中止」，属良性信号，不是解码失败 —— 快速切歌时会高频出现。
          // 保留日志但显式标注，避免在诊断导出里被误读成 32bit/格式解码失败。
          final interrupted = e.code == interruptedPlayerLoadErrorCode;
          final tag = interrupted ? ' (良性：加载被切歌打断)' : '';
          debugPrint(
            '[UsbDiag] player error: code=${e.code} message="${e.message}"$tag',
          );
          final request = _diagnosticPlaybackRequest;
          final isCurrentRequest =
              request != null && _isPlaybackRequestCurrent(request);
          if (!shouldHandlePlaybackErrorEvent(
            errorCode: e.code as int,
            isCurrentRequest: isCurrentRequest,
            loadCompleted:
                request != null && _completionReadyRequest == request,
          )) {
            return;
          }

          final autoRetryPlatformError =
              shouldAutomaticallyRetryPlatformPlaybackError(
                isAndroid: _isAndroidPlatform,
                errorCode: e.code as int?,
                httpStatusCode: e.httpStatusCode,
              );
          final httpFailureKind = e.httpStatusCode == null
              ? null
              : classifyPlaybackSourceHttpFailure(e.httpStatusCode);
          _autoRecoveryBlockedByPlatformError = !autoRetryPlatformError;

          final song = _currentSong;
          final lastPlatformPosition = _lastNonZeroPositionSongId == song?.id
              ? _lastNonZeroPlatformPosition
              : _position;
          _failedPlaybackPosition = lastPlatformPosition > Duration.zero
              ? lastPlatformPosition
              : null;
          _logPlaybackEvent(
            'playback.source_error',
            request: request,
            song: song,
            outcome: httpFailureKind == null
                ? 'failed'
                : 'source_http_${e.httpStatusCode}_${httpFailureKind.name}',
            error: e,
            retryable: autoRetryPlatformError && (song?.isOnline ?? false),
            resources: <String, int>{
              'platformErrorCode': e.code as int,
              if (e.androidExoType != null) 'androidExoType': e.androidExoType!,
            },
          );
          // 硬解初始化/写入失败（Media3 会自动关 offload 重试）：不当作播放失败，
          // 也不触发 MV 换源兜底，只交给硬解服务记一次平台回退（下次自动软解）。
          if (e.code == 5003 || e.code == 5004) {
            AudioOffloadService.instance.notePlatformFallback();
            return;
          }
          // 播放/解码/网络错误：先尝试曲库 MV 音轨兜底（异步，不阻塞事件流；
          // 兜底失败时会自行收口为失败态，故此处直接 return）。
          if (_canAttemptMvAudioFallback(song, request)) {
            unawaited(_tryMvAudioFallback(song, request: request));
            return;
          }
          _completionReadyRequest = null;
          _isResolvingUrl = false;
          _isPlaying = false;
          // 带 HTTP 状态的上游失败（签名过期/限流/5xx）属于「网络连接在、API/CDN
          // 不通」：交自愈会话（前台短退避自动重解析，预算耗尽只 toast 一次）。
          // 无状态的解码器/容器错误重解析同样无效，维持常驻错误条供用户感知。
          if (autoRetryPlatformError && e.httpStatusCode != null) {
            _failResolution(song, '播放失败，请重试');
          } else {
            _resolveError = '播放失败，请重试';
          }
          try {
            _updateNotification();
          } catch (_) {}
          notifyListeners();
        });
      } catch (_) {
        // 动态类型模块无 player/errorStream 时忽略
      }

      _playerStateSubscription = _audioService.playerStateStream.listen((
        playerState,
      ) {
        try {
          try {
            final platformPlayer = _audioService.player;
            _logPlaybackEvent(
              'platform.state',
              request: _diagnosticPlaybackRequest,
              song: _currentSong,
              outcome:
                  '${playerState.processingState.toString().split('.').last}_'
                  '${playerState.playing ? 'playing' : 'paused'}',
              details: <String, Object?>{
                'positionMs': platformPlayer.position.inMilliseconds,
                'bufferedPositionMs':
                    platformPlayer.bufferedPosition.inMilliseconds,
                'speed': platformPlayer.speed,
              },
            );
          } catch (_) {
            // 日志快照不完整时不得影响播放状态收敛。
          }
          // 播放流未就绪跟踪：loading/buffering 期间 position 冻结且不可靠，
          // 歌词逐字动画冻结（语义对齐暂停）。processingState 变化必发
          // playerState 事件（→ready 无残留），无需在切歌路径手动重置。
          final bool wasStreamBuffering =
              _processingState == just_audio.ProcessingState.loading ||
              _processingState == just_audio.ProcessingState.buffering;
          _processingState = playerState.processingState;
          final bool isStreamBufferingNow =
              _processingState == just_audio.ProcessingState.loading ||
              _processingState == just_audio.ProcessingState.buffering;
          final bool notReady =
              playerState.processingState != just_audio.ProcessingState.ready;
          if (playerState.processingState == just_audio.ProcessingState.ready) {
            artworkHighResolutionAllowed.value = true;
          } else if (playerState.processingState ==
                  just_audio.ProcessingState.loading ||
              playerState.processingState ==
                  just_audio.ProcessingState.buffering) {
            // 已升级的组件不会因此降回 400；新挂载/切歌组件在缓冲结束前不抢高清。
            artworkHighResolutionAllowed.value = false;
          }
          // 「缓冲中」提示要区分 loading/buffering 与 idle/completed（后两者也算
          // notReady）；进出装载/缓冲时必须各通知一次，否则提示会停在旧状态。
          // loading↔buffering 两者提示文案相同，不必为此再通知。
          if (notReady != _playbackNotReady ||
              isStreamBufferingNow != wasStreamBuffering) {
            _playbackNotReady = notReady;
            notifyListeners();
          }
          if (playerState.processingState ==
              just_audio.ProcessingState.completed) {
            final request = _diagnosticPlaybackRequest;
            final ignoredReason = _playbackCompletionIgnoreReason(request);
            if (ignoredReason != null) {
              _logPlaybackEvent(
                'completion.ignored',
                request: request,
                song: _currentSong,
                outcome: ignoredReason,
                details: <String, Object?>{
                  'positionMs': position.inMilliseconds,
                  'durationMs': _duration?.inMilliseconds,
                },
              );
              return;
            }
            // 取证：切源/起播瞬间旧源的 ENDED 会被观测成 completed，若照常走
            // 「播完」流程（单曲循环重播 / 异常结束重播）就会把刚起播的歌拉回开头。
            debugPrint(
              '[PlayerProvider] 收到 completed: '
              'position=${position.inMilliseconds}ms '
              'duration=${_duration?.inMilliseconds}ms '
              'resolvingUrl=$_isResolvingUrl notReady=$_playbackNotReady '
              'track=${_diagnosticTrackIdentity(_currentSong)}',
            );
            _handlePlaybackCompleted();
          }
        } catch (e) {}
      }, onError: (e) {});

      _sequenceStateSubscription = _audioService.sequenceStateStream.listen((
        sequenceState,
      ) {
        try {
          if (sequenceState != null && sequenceState.currentSource != null) {
            // 外部切歌同步：控制中心(媒体3)/耳机电线/自动播放下一首会直接推进
            // just_audio 的播放队列，这里在 currentSource 变化时把「当前歌曲」同步
            // 到 UI 与原生自定义 MediaSession/通知（否则自定义会话仍停留在上一首）。
            // 用 tag 里的 song id 反查播放列表，兼容 shuffle 下的 effective 顺序。
            final currentTag = sequenceState.currentSource!.tag;
            final tagSongId = currentTag is Map
                ? (currentTag['id'] ?? currentTag['songKey'])
                : null;
            if (currentTag is Map && tagSongId != null) {
              final taggedNext = currentTag['md3NextIndex'];
              // 预排项直接带应用层目标索引；不能只用 id 反查：队列允许出现
              // 同一首歌连续/重复（如两首同名同 id 或列表循环再次排到第一首），
              // indexWhere 会命中旧位置，导致当前索引与原生队列脱节。
              final newIndex =
                  currentTag['md3Gapless'] == true && taggedNext is int
                  ? taggedNext
                  : _playlist.indexWhere((s) => s.id == tagSongId);
              final taggedSongMatches =
                  newIndex >= 0 &&
                  newIndex < _playlist.length &&
                  _playlist[newIndex].id == tagSongId;
              if (taggedSongMatches && newIndex != _currentIndex) {
                final expectedNext = _currentIndex < _playlist.length - 1
                    ? _currentIndex + 1
                    : (_loopMode == AppLoopMode.all ? 0 : -1);
                final gaplessAdvance =
                    currentTag['md3Gapless'] == true &&
                    currentTag['md3FromSongId'] == _currentSong?.id &&
                    currentTag['md3QueueRevision'] == _queueRevision &&
                    newIndex == expectedNext;
                if (gaplessAdvance) {
                  _handleGaplessAdvance(newIndex, currentTag);
                } else {
                  _currentIndex = newIndex;
                  _currentSong = _playlist[newIndex];
                  _recordHistory(_currentSong!);
                  _updateNotification();
                  notifyListeners();
                }
              }
            }
            final effectiveIndex = sequenceState.effectiveSequence.indexOf(
              sequenceState.currentSource!,
            );
            if (effectiveIndex >= _playlist.length - 2 &&
                onPlaylistEnd != null) {
              onPlaylistEnd!();
            }
          }
        } catch (e) {}
      }, onError: (e) {});

      _speedSubscription = _audioService.speedStream.listen((speed) {
        if (speed != _speed) {
          _logPlaybackEvent(
            'speed.changed',
            request: _diagnosticPlaybackRequest,
            song: _currentSong,
            outcome: 'platform_confirmed',
            details: <String, Object?>{'speed': speed},
          );
        }
        final changed = speed != _speed;
        _speed = speed;
        notifyListeners();
        // 倍速变化必须同步到 SMTC：Windows 侧发布的是 PlaybackRate，
        // 第三方任务栏歌词工具按它外推时间轴。不推的话它们一直按 1.0x 算，
        // 1.25x/1.5x 播放时歌词会越拖越远。同样只在真正变化时推。
        if (changed) {
          try {
            _updateNotification();
          } catch (_) {}
        }
      }, onError: (e) {});

      // 交叉淡化状态：播放页「音频过渡中」胶囊的唯一数据源。
      // 单独 try/catch —— `_audioService` 是 dynamic，测试替身可能没有该 getter，
      // 抛出的 NoSuchMethodError 不能连累上面已建好的订阅。
      try {
        _crossfadeSubscription = _audioService.crossfadingStream.listen((
          active,
        ) {
          if (_isDisposed) return;
          crossfadeActiveNotifier.value = active;
        }, onError: (e) {});
      } catch (_) {
        // 替身音频服务没有 crossfadingStream：视为永不淡化。
      }
    } catch (e) {}
    _logPlaybackEvent(
      'engine.ready',
      request: _diagnosticPlaybackRequest,
      song: _currentSong,
      outcome: 'initialized',
    );
    _logPlaybackResourceSnapshot();
  }

  void _updatePlaybackDiagnosticSampling(bool isPlaying) {
    if (!isPlaying) {
      _playbackDiagnosticSampleTimer?.cancel();
      _playbackDiagnosticSampleTimer = null;
      return;
    }
    if (_playbackDiagnosticSampleTimer?.isActive ?? false) return;
    _playbackDiagnosticSampleTimer = Timer.periodic(
      _playbackDiagnosticSampleInterval,
      (_) => _logPlaybackProgressSample(),
    );
  }

  void _logPlaybackProgressSample() {
    try {
      final service = _audioService;
      final song = _currentSong;
      if (_isDisposed || service == null) return;
      final platformPlayer = service.player;
      if (platformPlayer.playing != true) return;
      _logPlaybackEvent(
        'platform.progress_sample',
        request: _diagnosticPlaybackRequest,
        song: song,
        outcome: 'playing',
        details: <String, Object?>{
          'positionMs': platformPlayer.position.inMilliseconds,
          'bufferedPositionMs': platformPlayer.bufferedPosition.inMilliseconds,
          'speed': platformPlayer.speed,
        },
      );
    } catch (_) {
      // 诊断采样失败不得改变播放状态或中断播放器事件处理。
    }
  }

  int? _handlingCompletionRequest;
  bool get _handlingCompletion {
    final request = _handlingCompletionRequest;
    return request != null && _isPlaybackRequestCurrent(request);
  }

  // —— completed 误报防护（按平台分流，见 [_inSpuriousCompletedGuardForEvent]）——
  // just_audio_windows（WinRT MediaPlayer）在 setUrl() 加载新源时，旧源会异步
  // 补发一次 completed（或处理态短暂变 completed），若不拦就会自动 next() 跳到
  // 下一首 —— 原修复针对的正是「播放列表点歌总切到下一首」。
  // Android(Media3) 无此行为：长窗对它没有防护收益，反而把「重载后短时间内
  // 真实播完」（曲尾附近恢复播放 / CDN 看门狗换源续播）的合法曲尾一并吞掉。
  // 更糟的是 completed **事件**与位置**兜底**两条检测路径共用本时间戳，被吞后
  // 两者同时失效：平台停在 completed、位置冻结在 duration，再无任何自愈，
  // 即偶发「播完当前歌曲不自动续播」的死区。方案：Windows 沿用长窗；
  // Android 事件路径完全不受时间窗拦截（request 代次 + completionReady 闸门
  // 已能精确拒收过期事件），兜底路径只留短窗防「刚换源、旧时长残留」瞬态。
  static const Duration _urlLoadGuardWindow = Duration(milliseconds: 3000);

  /// Android 的误报防护短窗（毫秒级）：远小于 [_urlLoadGuardWindow]，只覆盖
  /// 「刚换源、旧时长残留」的兜底误切。由 Android 事件路径零窗口兜底，短窗
  /// 不会重新制造「播完不切歌」的死区（两条检测路径至少一路始终可用）。
  static const Duration _androidCompletedGuardWindow = Duration(
    milliseconds: 1000,
  );

  DateTime _lastUrlLoadStarted = DateTime.fromMillisecondsSinceEpoch(0);

  /// completed **事件**路径的误报判定：仅 Windows 有防护期。
  ///
  /// WinRT 在 setUrl() 加载新源时会异步补发旧源的 completed，落在 [_urlLoadGuardWindow]
  /// 内即判误报并忽略。Android(Media3) 不补发此类事件，绝不能在这里加时间窗——
  /// 合法的曲尾 completed 会被吞掉，而位置兜底（见 [_positionFallbackLoadGuardActive]）
  /// 同时被挡在窗外，形成无自愈死区。
  bool _inSpuriousCompletedGuardForEvent() =>
      _isWindowsPlatform &&
      DateTime.now().difference(_lastUrlLoadStarted) < _urlLoadGuardWindow;

  /// 位置**兜底**路径的防护期判定：按平台取不同窗口。
  ///
  /// Windows 保持 [_urlLoadGuardWindow] 长窗；Android 只留
  /// [_androidCompletedGuardWindow] 短窗——兜底是 completed 事件丢失时唯一
  /// 的检测路径（fork 注释所称的「Media3 偶发」），必须给它留活路，否则 R1
  /// 的「曲尾重载后自然播完」场景连兜底也进不来。窗口按平台参数化后，事件
  /// 路径在 Android 上已完全放开，两路不会同时失效。
  bool _positionFallbackLoadGuardActive() =>
      DateTime.now().difference(_lastUrlLoadStarted) <
      (_isWindowsPlatform ? _urlLoadGuardWindow : _androidCompletedGuardWindow);

  /// completed 事件被丢弃的原因，供诊断日志定位（Issue #190）。
  ///
  /// 返回 `null` 表示当前请求可以进入正常播完处理。
  String? _playbackCompletionIgnoreReason(int? request) {
    if (request == null) return 'no_request';
    if (!_isPlaybackRequestCurrent(request)) return 'stale_request';
    if (_completionReadyRequest != request) return 'not_completion_ready';
    if (_handledCompletedRequest == request) return 'already_handled';
    if (_audioService?.processingState !=
        just_audio.ProcessingState.completed) {
      return 'platform_not_completed';
    }
    return null;
  }

  /// 原生播放列表在当前曲结束后自动推进到预排的下一首。
  /// 此时不调用 play/seek/setUrl（否则会切断刚刚连续输出的音频），只同步
  /// 应用层账目，然后由下一轮 position tick 继续预排再下一首。
  void _handleGaplessAdvance(int index, Map<dynamic, dynamic> tag) {
    if (_isDisposed || index < 0 || index >= _playlist.length) return;
    final song = _playlist[index];
    final preparedLoudnessMatches = _gaplessPreparedForSongId == song.id;
    final preparedLufs = preparedLoudnessMatches ? _gaplessPreparedLufs : null;
    final preparedPeakDb = preparedLoudnessMatches
        ? _gaplessPreparedPeakDb
        : null;
    final request = _issuePlaybackRequest();
    if (request < 0) return;
    final quality =
        tag['md3Quality'] as String? ??
        _prefetchedUrlQuality[song.id] ??
        _audioQuality.value;
    // 先消费附加状态：此时 native currentIndex 已经是新歌。清掉已经播完的
    // 上一项（只保留当前曲），下一次 position tick 再按当前状态预排新的下一首。
    _resetGaplessPrepared(clearNative: false);
    unawaited(_clearGaplessNextSafely());
    _resetAbnormalRetry(resetGapless: false);
    _currentIndex = index;
    _currentSong = song;
    _completionReadyRequest = request;
    _actualPlayingQuality = quality;
    _clearResolveError();
    _updatePosition(_audioService?.position ?? Duration.zero);
    _recordHistory(song);
    if (song.isOnline && (song.url?.isNotEmpty ?? false)) {
      PlayerProvider.onPlaybackSourceStarted?.call(song, quality, song.url!);
    }
    _updateNotification();
    _scheduleSave();
    _prefetchUpcomingCovers();
    _prefetchNextSongs(index);
    unawaited(_fetchClimaxData());
    final service = _audioService;
    if (service != null) {
      unawaited(
        service.setTrackLoudness(
          lufs: preparedLufs ?? song.loudnessLufs,
          peakDb: preparedLufs != null ? preparedPeakDb : song.loudnessPeakDb,
        ),
      );
    }
    notifyListeners();
    // ignore: avoid_print
    print(
      '[Gapless] 原生自动衔接 index=$index '
      'title=${song.title} quality=$quality',
    );
  }

  Future<void> _handlePlaybackCompleted() async {
    if (_isDisposed) return;
    final playbackRequest = _diagnosticPlaybackRequest;
    if (playbackRequest == null ||
        !_isPlaybackRequestCurrent(playbackRequest) ||
        _completionReadyRequest != playbackRequest ||
        _handledCompletedRequest == playbackRequest) {
      return;
    }
    if (_handlingCompletionRequest == playbackRequest) return;
    // 交叉淡化进行中：旧歌会在淡化收尾前自然播完并发出 completed，而交叉点
    // 之前对外的流仍来自旧播放器（这样界面显示的才是听到的那首）。此时切歌
    // 已由淡化流程接管，这里必须放行，否则会额外再跳一首。
    if (_crossfadeStarting || _audioService?.isCrossfading == true) {
      // ignore: avoid_print
      print('[Crossfade] 忽略 completed：淡化进行中');
      return;
    }
    // 原生队列已排好下一首：这一首的末尾不会让播放器进入 completed；
    // 即使平台库在切换瞬间多发一次 completed，也由原生自动推进，不重复切歌。
    if (_gaplessPlaybackAttached) {
      // ignore: avoid_print
      print('[Gapless] 忽略 completed：下一首已在原生队列中');
      return;
    }
    // 误报防护仅在 Windows 生效（见 [_inSpuriousCompletedGuardForEvent]）：
    // just_audio_windows 在 setUrl() 加载新源时，旧源会异步补发一次 completed，
    // 落在 3s 窗口内判为误报并忽略，避免「播放列表点歌总自动跳到下一首」。
    // Android(Media3) 无此行为，且若在此吞掉合法曲尾，completed 事件与位置
    // 兜底两条检测路径会一起失效、无任何自愈 —— 即 R1「播完不续播」的死区。
    if (_inSpuriousCompletedGuardForEvent()) {
      print(
        '[PlaybackCompleted] ignored: within ${_urlLoadGuardWindow} of url '
        'load (likely spurious completed on Windows)',
      );
      return;
    }
    _handledCompletedRequest = playbackRequest;
    _handlingCompletionRequest = playbackRequest;
    try {
      // —— CSCC：自然播完上报「完整播放」——
      // 必须在本函数**任何**改动 _currentSong 的动作之前上报：否则随后的
      // 「切歌边沿」（_handleListenReportSongChange）会把它记成 `切换下一首`，
      // `completed` 语义将永久丢失（此前只有该切歌边沿一个上报点，即此缺陷）。
      // 异常结束（URL 过期 / 试听片段提前 completed）不算「完整播放」，交由下方
      // 各分支的重试逻辑处理，故此处按同一判据排除 —— 与单曲循环分支的
      // `isAbnormal`、末曲分支的 `isAbnormalEnd` 同式。
      final posAtCompletion = _position;
      final durAtCompletion = _currentSong?.duration ?? Duration.zero;
      final bool completedAbnormally =
          posAtCompletion.inMilliseconds > 500 &&
          durAtCompletion.inSeconds > 0 &&
          posAtCompletion.inSeconds < durAtCompletion.inSeconds * 0.8;
      if (!completedAbnormally) {
        // 幂等：onSongEnded 内部 `tracker.end()` 无活动段时直接返回，
        // 故随后切歌边沿发出的 `switched` 上报不会造成重复。
        // ignore: discarded_futures
        ListenReportService.instance.onSongEnded(
          reason: PlaybackEndReason.completed,
        );
        // 云端播放历史同边沿结账（service 内部同样幂等）。
        // ignore: discarded_futures
        PlayHistorySyncService.instance.onSongEnded(
          reason: PlaybackEndReason.completed,
        );
      }

      // 一起听接管自然播完（异常结束不接管，继续走下方重试链路）：
      // 听众只暂停本机等房主切歌；房主自动切房间歌单下一首（is_auto 上报，
      // 对齐 EchoMusic ended→trackchange→switch_song(is_auto) 链路）。
      // 单曲循环保留本地重播语义（重播无切歌边沿，与 EM 一致不上报）。
      if (!completedAbnormally) {
        final guestPause = onRoomGuestCompletionPause;
        if (guestPause != null && guestPause()) {
          // 必须走公开 pause()：其末尾的 onPlaybackStateChangedByUser 会置上
          // 听众本机暂停豁免标记，后续轮询不会把本机自动拉回播放。
          unawaited(pause());
          return;
        }
        if (_loopMode != AppLoopMode.one) {
          final ownerSwitch = onRoomOwnerCompletionSwitch;
          if (ownerSwitch != null && ownerSwitch()) return;
        }
      }

      // 「定时结束后播完当前歌曲」：到点已进入 endOfTrack 等待态。
      // 语义 = 定时到点那一刻正在播的这首自然播完（下一个正常 completed）
      // 即暂停，不看队列位置——单曲循环 / 私人 FM 同样只播完当前首就停。
      // 异常结束（URL 过期 / 试听片段）不是「播完」，交给下方重试链路。
      // 位置放在一起听接管之后：房间切歌语义优先（房主在一起听中的
      // 自动切歌不受影响）。
      if (_sleepTimerMode == SleepTimerMode.endOfTrack &&
          !completedAbnormally) {
        _sleepTimerMode = SleepTimerMode.off;
        notifyListeners();
        // 「结束后减少待机耗电」：播完即走退出序列（回调内 stopForAppExit
        // 会停播并落盘），不再单独 pause；随后 return，不进入后续连播逻辑。
        if (_killBackgroundOnTimerEnd) {
          _triggerSleepTimerExit();
          return;
        }
        unawaited(pause());
        return;
      }

      if (_loopMode == AppLoopMode.one) {
        // 单曲循环：检测在线歌曲是否异常结束（URL 过期 / 流中断），
        // 避免无限重播损坏的链接
        final lastPosition = _position;
        final songDuration = _currentSong?.duration ?? Duration.zero;
        final bool isAbnormal =
            lastPosition.inMilliseconds > 500 &&
            songDuration.inSeconds > 0 &&
            lastPosition.inSeconds < songDuration.inSeconds * 0.8;

        if (isAbnormal && _currentSong != null && _currentSong!.isOnline) {
          final songId = _currentSong!.id;
          if (_retryingSongId != songId) {
            _retryingSongId = songId;
            _abnormalEndRetries = 0;
          }
          _abnormalEndRetries++;
          if (_abnormalEndRetries > _maxAbnormalRetries) {
            // 重试次数耗尽，停止播放（网络类失败转静默自愈）
            _abnormalEndRetries = 0;
            _retryingSongId = null;
            await _audioService?.pause();
            if (!_isPlaybackRequestCurrent(playbackRequest)) return;
            _failResolution(_currentSong, '播放失败，请检查网络');
            notifyListeners();
            return;
          }
          // 清除旧 URL，从上次位置继续
          _currentSong = _currentSong!.copyWith(url: null);
          _playlist[_currentIndex] = _currentSong!;
          final result = await _resolveAndPlayCurrentSong(seekTo: lastPosition);
          if (result == _PlaybackRequestResult.canceled) return;
          if (result.succeeded) {
            _clearResolveError();
            // 异常重试换源成功后补推一次通知/MediaSession（不依赖流事件兜底）。
            _updateNotification();
          } else {
            _failResolution(_currentSong, _resolveErrorText(_currentSong));
          }
          notifyListeners();
        } else {
          // 正常结束或本地歌曲，从头重播
          _abnormalEndRetries = 0;
          _retryingSongId = null;
          final replayRequest = _issuePlaybackRequest();
          await _seekInternally(Duration.zero);
          if (!_isPlaybackRequestCurrent(replayRequest)) return;
          await _audioService?.playCommand();
          if (!_isPlaybackRequestCurrent(replayRequest)) return;
          _completionReadyRequest = replayRequest;
          // —— CSCC：单曲循环「重播」是唯一同曲重开的路径，必须补一次 start ——
          // 本分支 `_currentSong` 不变，故切歌边沿（_handleListenReportSongChange）
          // 不会触发；若不在此补 start，tracker 会一直停在空段，
          // 结果是**只有第一圈**能上报「完整播放」，之后每圈都静默丢弃。
          // 守卫条件与切歌边沿保持一致（在线 + 有 albumAudioId）。
          final loopSong = _currentSong;
          final loopMixsongid = loopSong?.albumAudioId;
          if (loopSong != null &&
              loopSong.isOnline &&
              loopMixsongid != null &&
              loopMixsongid.isNotEmpty) {
            // 如实传 `_isPlaying`（与切歌边沿同一口径），**不要**硬传 true：
            // 实测单曲循环重播需重新缓冲约 1.9s（start 上报时刻与实际 PLAYING 之差），
            // 硬传 true 会把这段静默等待计入 duration，使每圈虚高约 2%
            // （上报 104945ms vs 独立反算 102984ms）。传 false 时本段仅登记不起表，
            // 待 playingStream 的 true 事件经 setPlaying(true) 起表 —— 该事件实测在
            // 调用后约 1.9s 才到达，而 onSongStarted 内部的 await（读设置/设备信息）
            // 只需毫秒级，故「事件早于 tracker.start() 被丢弃」的竞态在实际时序下不成立。
            // ignore: discarded_futures
            ListenReportService.instance.onSongStarted(
              songId: loopSong.id,
              mixsongid: loopMixsongid,
              playing: _isPlaying,
            );
            // 云端播放历史同边沿开新段（service 内部自行判定 albumAudioId）。
            // ignore: discarded_futures
            PlayHistorySyncService.instance.onSongStarted(
              song: loopSong,
              playing: _isPlaying,
            );
          }
        }
      } else if (_currentIndex >= _playlist.length - 1) {
        // 走到这里：当前是最后一首（含单首歌场景），且非 FM、非列表循环
        if (onPlaylistEnd != null) {
          await onPlaylistEnd!();
          if (!_isPlaybackRequestCurrent(playbackRequest)) return;
        } else {
          // 记录当前位置与歌曲实际时长，用于判断是否异常结束
          // （URL 过期 / 试听片段提前 completed 时，position 明显小于歌曲时长）
          final lastPosition = _position;
          final songDuration = _currentSong?.duration ?? Duration.zero;
          final bool isAbnormalEnd =
              lastPosition.inMilliseconds > 500 &&
              songDuration.inSeconds > 0 &&
              lastPosition.inSeconds < songDuration.inSeconds * 0.8;

          // 异常结束时更新重试计数
          if (isAbnormalEnd && _currentSong != null && _currentSong!.isOnline) {
            final songId = _currentSong!.id;
            if (_retryingSongId != songId) {
              _retryingSongId = songId;
              _abnormalEndRetries = 0;
            }
            _abnormalEndRetries++;
          }

          // 重试次数耗尽：跳过该歌曲，不回到开头
          if (isAbnormalEnd && _abnormalEndRetries > _maxAbnormalRetries) {
            _abnormalEndRetries = 0;
            _retryingSongId = null;
            if (_playlist.length > 1) {
              _queueRevision++;
              _resetCrossfadePrepared();
              // 多首歌时删除当前故障歌曲，播放上一首（保持索引有效）
              _playlist.removeAt(_currentIndex);
              _currentIndex = (_currentIndex - 1).clamp(
                0,
                _playlist.length - 1,
              );
              _currentSong = _playlist[_currentIndex];
              final result = await _resolveAndPlayCurrentSong();
              if (result == _PlaybackRequestResult.canceled) return;
              if (!result.succeeded) {
                _failResolution(_currentSong, _resolveErrorText(_currentSong));
              } else {
                // 切到上一首成功后补推通知/MediaSession（该分支无前置刷新）。
                _updateNotification();
              }
            } else {
              // 仅一首歌时直接停止（网络类失败转静默自愈）
              await _audioService?.pause();
              if (!_isPlaybackRequestCurrent(playbackRequest)) return;
              _failResolution(_currentSong, '播放失败，请检查网络');
            }
            // 队列结构已变化（删除故障歌）：持久化队列本体
            _savePlaylistIfChanged();
            notifyListeners();
            return;
          }

          // 正常结束时重置计数器
          if (!isAbnormalEnd) {
            _abnormalEndRetries = 0;
            _retryingSongId = null;
          }

          // 非 FM：最后一曲播完回到第一曲
          if (_shuffleEnabled) {
            _queueRevision++;
            _resetCrossfadePrepared();
            final currentSong = _currentSong;
            final remaining = _playlist
                .where((s) => s.id != currentSong?.id)
                .toList();
            remaining.shuffle();
            // currentSong 可能为 null，使用 collection-if 条件添加
            _playlist = [if (currentSong != null) currentSong, ...remaining];
            _currentIndex = 0;
          } else {
            _currentIndex = 0;
          }
          if (_playlist.isNotEmpty) {
            _currentSong = _playlist[_currentIndex];
            _recordHistory(_currentSong!);
          }
          // 异常结束时清除旧 URL，强制重新解析（避免复用过期链接）
          if (isAbnormalEnd && _currentSong != null && _currentSong!.isOnline) {
            _currentSong = _currentSong!.copyWith(url: null);
            _playlist[_currentIndex] = _currentSong!;
          }
          // 异常结束时从上次位置继续播放；正常播完从 0 开始
          final seekTo = isAbnormalEnd ? lastPosition : null;
          final result = await _resolveAndPlayCurrentSong(seekTo: seekTo);
          if (result == _PlaybackRequestResult.canceled) return;
          if (result.succeeded) {
            _clearResolveError();
            // 末曲回绕/重播成功后补推通知/MediaSession（该分支不经 next()，无前置刷新）。
            _updateNotification();
          } else {
            _failResolution(_currentSong, _resolveErrorText(_currentSong));
          }
          // 队列结构可能已变化（随机模式播完重排）：持久化队列本体
          _savePlaylistIfChanged();
          notifyListeners();
        }
      } else {
        // 不在末尾：正常切下一首（用户切歌会重置计数器）
        await next();
      }
    } finally {
      if (_handlingCompletionRequest == playbackRequest) {
        _handlingCompletionRequest = null;
      }
    }
  }

  /// 重置异常结束重试计数（用户主动切歌时调用）
  void _resetAbnormalRetry({bool resetGapless = true}) {
    _retryFailedFlight.invalidate();
    _failedRecoveryBudget.reset(_currentSong?.id);
    _stopRetryFailedTimer();
    // 用户切歌：旧歌的网络自愈会话一并作废（新歌失败时另起）。
    _networkRecoverySongId = null;
    _networkFailureToasted = false;
    _abnormalEndRetries = 0;
    _retryingSongId = null;
    _actualPlayingQuality = null;
    // 用户主动切歌：预加载的"下一首"已经不再是下一首了
    _resetCrossfadePrepared(resetGapless: resetGapless);
    // 切歌时重置 CDN 限速检测
    _stallRetries = 0;
    _stallSongId = null;
    _rateCheckSeenPlay = false;
    _rateCheckPos = Duration.zero;
    _rateCheckTime = DateTime.now();
    // 切歌时丢弃预取缓存（属于旧歌曲）
    _prefetchedCdnUrl = null;
    _prefetchedCdnSongId = null;
    _prefetchedCdnQuality = null;
    // 用户主动切歌：重置 MV 兜底状态（新歌重新具备兜底资格）
    _isPlayingMvAudio = false;
    _mvFallbackAttemptedRequest = null;
    _mvAudioFallbackFailureReason = '';
  }

  /// 后台预取 CDN 播放 URL，供卡死时直接使用（免 API 等待）。
  /// 仅对在线歌曲生效；position 到达 _stallPrefetchPositionSec 时由
  /// positionStream 触发一次（_prefetchedCdnSongId 防止重复请求）。
  Future<void> _prefetchCdnUrl() async {
    final song = _currentSong;
    if (song == null || !song.isOnline) return;
    _prefetchInFlight = true;
    try {
      final result = await KugouApiClient().getSongUrlWithFallback(
        song.id,
        quality: _audioQuality.value,
        albumId: song.albumId,
        albumAudioId: song.albumAudioId,
      );
      // 竞态保护：请求期间切歌则丢弃
      if (result != null &&
          result.url.isNotEmpty &&
          _currentSong?.id == song.id) {
        _prefetchedCdnUrl = result.url;
        _prefetchedCdnSongId = song.id;
        _prefetchedCdnQuality = result.quality;
        debugPrint('[CdnPrefetch] 预取 URL 成功 (${result.quality})');
      }
    } catch (e) {
      debugPrint('[CdnPrefetch] 预取失败: $e');
    } finally {
      _prefetchInFlight = false;
    }
  }

  /// CDN 限速导致播放位置停滞时，刷新 URL 从断点续播。
  /// 优先使用预取 URL（position~52s 时后台已取好），无预取则即时请求。
  /// 仅对在线歌曲生效，同一首歌最多重试 _stallMaxRetries 次。
  Future<void> _handleCdnStall() async {
    final playbackRequest = _diagnosticPlaybackRequest;
    final song = _currentSong;
    if (playbackRequest == null ||
        !_isPlaybackRequestCurrent(playbackRequest)) {
      return;
    }
    if (song == null || !song.isOnline) return;
    if (_handlingCompletion || _isResolvingUrl) return;

    if (_stallSongId != song.id) {
      _stallSongId = song.id;
      _stallRetries = 0;
    }
    _stallRetries++;
    if (_stallRetries > _stallMaxRetries) {
      // 重试耗尽：CDN 对新链接同样限速的概率低，但一旦发生，
      // 自动降级音质（Hi-Res→无损→高品）继续播放，避免无声。
      await _downgradeOnStall(song, playbackRequest: playbackRequest);
      return;
    }

    // 看门狗的速率判定使用平台真实位置；恢复断点也必须使用同一口径。
    // _position 是 UI/本地乐观位置，可能落后于平台位置（或是尚未落地的 seek 目标），
    // 用它换源会把播放位置倒回，造成重复片段或跳段。
    // [_stallRecoveryPosition]：装载窗口内 _lastPlatformPosition 被清零时
    // 回退到同歌曲最近非零位置，避免从 0 续播（进度重置）。
    final stallPos = _stallRecoveryPosition;
    final songIdAtCall = song.id;
    final songIndexAtCall = _currentIndex;
    final recoveryTimer = Stopwatch()..start();
    var recoveryOutcome = 'no_url';
    _logPlaybackEvent(
      'recovery.begin',
      request: playbackRequest,
      song: song,
      entry: 'cdn_stall',
      outcome: 'refresh_url',
      attempt: _stallRetries,
      retryable: true,
    );
    debugPrint(
      '[CdnStall] platformPos=${stallPos.inMilliseconds}ms '
      'uiPos=${_position.inMilliseconds}ms retry=$_stallRetries',
    );

    _isResolvingUrl = true;
    notifyListeners();

    try {
      final updatedSong = song.copyWith(url: null);
      _currentSong = updatedSong;
      _playlist[songIndexAtCall] = updatedSong;

      // 优先使用预取 URL（position~52s 时后台已取好），无预取则即时请求。
      String? newUrl;
      String? newQuality;
      if (_prefetchedCdnSongId == song.id && _prefetchedCdnUrl != null) {
        newUrl = _prefetchedCdnUrl;
        newQuality = _prefetchedCdnQuality;
        debugPrint('[CdnStall] 使用预取 URL');
      } else {
        final result = await KugouApiClient().getSongUrlWithFallback(
          song.id,
          quality: _audioQuality.value,
          albumId: song.albumId,
          albumAudioId: song.albumAudioId,
        );
        if (result != null && result.url.isNotEmpty) {
          newUrl = result.url;
          newQuality = result.quality;
        }
      }

      if (!_isPlaybackRequestCurrent(playbackRequest) ||
          _currentIndex != songIndexAtCall ||
          _currentSong?.id != songIdAtCall) {
        recoveryOutcome = 'superseded';
        return;
      }
      if (newUrl != null && newUrl.isNotEmpty && newQuality != null) {
        // request代次与队列位置共同确认恢复结果仍属于原播放目标。
        if (!_isPlaybackRequestCurrent(playbackRequest)) {
          recoveryOutcome = 'superseded';
          return;
        }
        _actualPlayingQuality = newQuality;
        _prefetchedUrlQuality[song.id] = newQuality;
        final resolvedSong = updatedSong.copyWith(url: newUrl);
        _currentSong = resolvedSong;
        _playlist[songIndexAtCall] = resolvedSong;

        final loaded = await _setUrlAndPlay(
          newUrl,
          seekTo: stallPos,
          playbackRequest: playbackRequest,
        );
        if (!loaded || !_isPlaybackRequestCurrent(playbackRequest)) {
          recoveryOutcome = 'superseded';
          return;
        }
        // 续播后 position 从 stallPos 继续增长，速率检测自动重新采样
        _rateCheckPos = Duration.zero;
        _rateCheckTime = DateTime.now();
        _rateCheckSeenPlay = false;
        _clearResolveError();
        recoveryOutcome = 'recovered';
        debugPrint('[CdnStall] URL 刷新成功，从 ${stallPos.inSeconds}s 续播');
      } else {
        debugPrint('[CdnStall] URL 刷新失败：无有效链接');
      }
    } catch (e) {
      recoveryOutcome = 'exception';
      _logPlaybackEvent(
        'recovery.error',
        request: playbackRequest,
        song: song,
        entry: 'cdn_stall',
        error: e,
        attempt: _stallRetries,
      );
    } finally {
      _logPlaybackEvent(
        'recovery.end',
        request: playbackRequest,
        song: song,
        entry: 'cdn_stall',
        outcome: recoveryOutcome,
        elapsed: recoveryTimer.elapsed,
        attempt: _stallRetries,
      );
      // 预取缓存已使用或过期，清理（下次卡死重新预取/请求）
      if (_prefetchedCdnSongId == songIdAtCall) {
        _prefetchedCdnUrl = null;
        _prefetchedCdnSongId = null;
        _prefetchedCdnQuality = null;
      }
      if (_isPlaybackRequestCurrent(playbackRequest)) {
        _isResolvingUrl = false;
        notifyListeners();
      }
    }
  }

  /// URL 刷新重试耗尽后的兜底：降级音质继续播放，避免无声。
  /// 阶梯降级 Hi-Res → 无损 → 高品；高品（320kbps）码率低，
  /// 60 秒仅约 2.4MB，不受 CDN 限速影响，为最终安全档位。
  /// 仅对当前歌曲生效（_actualPlayingQuality 记录实际音质，切歌即恢复）。
  Future<void> _downgradeOnStall(
    Song song, {
    required int playbackRequest,
  }) async {
    if (!_isPlaybackRequestCurrent(playbackRequest)) return;
    if (_handlingCompletion || _isResolvingUrl) return;
    final currentQuality = _audioQuality.value;
    final String? targetQuality;
    switch (currentQuality) {
      case KugouQuality.hires:
        targetQuality = KugouQuality.lossless;
      case KugouQuality.lossless:
        targetQuality = KugouQuality.high;
      default:
        targetQuality = null;
    }
    if (targetQuality == null) {
      debugPrint('[CdnStall] 当前音质($currentQuality)已无可降级档位，放弃');
      return;
    }

    // 与 URL 刷新共用平台真实断点，避免音质降级时按过期 UI 位置回跳。
    // [_stallRecoveryPosition]：装载窗口内平台位置被清零时回退最近非零位置。
    final stallPos = _stallRecoveryPosition;
    final songIdAtCall = song.id;
    final songIndexAtCall = _currentIndex;
    final recoveryTimer = Stopwatch()..start();
    var recoveryOutcome = 'no_url';
    _logPlaybackEvent(
      'recovery.begin',
      request: playbackRequest,
      song: song,
      entry: 'cdn_stall_quality_downgrade',
      outcome: 'downgrade_quality',
      attempt: _stallRetries,
      retryable: true,
    );
    debugPrint(
      '[CdnStall] 重试耗尽，降级音质 '
      '${KugouQuality.labelOf(currentQuality)} → '
      '${KugouQuality.labelOf(targetQuality)} '
      'platformPos=${stallPos.inMilliseconds}ms '
      'uiPos=${_position.inMilliseconds}ms',
    );

    _isResolvingUrl = true;
    notifyListeners();

    try {
      final updatedSong = song.copyWith(url: null);
      _currentSong = updatedSong;
      _playlist[songIndexAtCall] = updatedSong;

      final result = await KugouApiClient().getSongUrlWithFallback(
        song.id,
        quality: targetQuality,
        albumId: song.albumId,
        albumAudioId: song.albumAudioId,
      );

      if (!_isPlaybackRequestCurrent(playbackRequest) ||
          _currentIndex != songIndexAtCall ||
          _currentSong?.id != songIdAtCall) {
        recoveryOutcome = 'superseded';
        return;
      }
      if (result != null && result.url.isNotEmpty) {
        _actualPlayingQuality = result.quality;
        _prefetchedUrlQuality[song.id] = result.quality;
        final resolvedSong = updatedSong.copyWith(url: result.url);
        _currentSong = resolvedSong;
        _playlist[songIndexAtCall] = resolvedSong;

        final loaded = await _setUrlAndPlay(
          result.url,
          seekTo: stallPos,
          playbackRequest: playbackRequest,
        );
        if (!loaded || !_isPlaybackRequestCurrent(playbackRequest)) {
          recoveryOutcome = 'superseded';
          return;
        }
        // 续播后 position 从 stallPos 继续增长，速率检测自动重新采样
        _rateCheckPos = Duration.zero;
        _rateCheckTime = DateTime.now();
        _rateCheckSeenPlay = false;
        _clearResolveError();
        recoveryOutcome = 'recovered';
        debugPrint(
          '[CdnStall] 降级成功，从 ${stallPos.inSeconds}s 以 '
          '${result.quality} 续播',
        );
        // 音质降级提示（遵循设置开关，默认关闭）
        _warnQualityDowngrade(currentQuality, result.quality);
      } else {
        debugPrint('[CdnStall] 降级请求失败：无有效链接');
      }
    } catch (e) {
      recoveryOutcome = 'exception';
      _logPlaybackEvent(
        'recovery.error',
        request: playbackRequest,
        song: song,
        entry: 'cdn_stall_quality_downgrade',
        error: e,
        attempt: _stallRetries,
      );
    } finally {
      _logPlaybackEvent(
        'recovery.end',
        request: playbackRequest,
        song: song,
        entry: 'cdn_stall_quality_downgrade',
        outcome: recoveryOutcome,
        elapsed: recoveryTimer.elapsed,
        attempt: _stallRetries,
      );
      // 预取缓存已使用或过期，清理（下次卡死重新预取/请求）
      if (_prefetchedCdnSongId == songIdAtCall) {
        _prefetchedCdnUrl = null;
        _prefetchedCdnSongId = null;
        _prefetchedCdnQuality = null;
      }
      if (_isPlaybackRequestCurrent(playbackRequest)) {
        _isResolvingUrl = false;
        notifyListeners();
      }
    }
  }

  // ===================== 交叉淡化（crossfade） =====================

  /// 从设置读取 crossfade 开关与时长到字段缓存。
  /// 设置页改动后由 [refreshCrossfadeSettings] 重新调用。
  Future<void> _loadCrossfadeSettings() async {
    try {
      final settings = SettingsRepository();
      final enabled = await settings.getCrossfadeEnabled();
      final seconds = await settings.getCrossfadeSeconds();
      final gapless = await settings.getGaplessEnabled();
      // 无缝衔接不做淡入淡出；两个偏好同时为 true（如异常写入）时两者都停，
      // 界面保存时也保证互斥，用户重新选择后正常生效。
      final crossfadeActive = enabled && !gapless;
      final gaplessActive = gapless && !enabled;
      final changed =
          crossfadeActive != _crossfadeEnabled ||
          gaplessActive != _gaplessEnabled ||
          seconds != _crossfadeDuration.inSeconds;
      _crossfadeEnabled = crossfadeActive;
      _gaplessEnabled = gaplessActive;
      _crossfadeDuration = Duration(seconds: seconds);
      // 无缝衔接的 PCM 边缘裁剪随模式一起开关；关闭后立即旁路恢复原样。
      await _audioService?.setEdgeSilenceSkipEnabled(gaplessActive);
      if (!crossfadeActive) _resetCrossfadePrepared(resetGapless: false);
      if (!gaplessActive) _resetGaplessPrepared();
      if (changed) {
        // ignore: avoid_print
        print(
          '[Crossfade] 设置已加载 enabled=$crossfadeActive '
          'gapless=$gaplessActive seconds=$seconds',
        );
      }
      final automix = await settings.getAutomixEnabled();
      _automixEnabled = automix;
      // crossfade / automix 都是硬解冲突条件：开关变了就要重判一次（异步下发，
      // 不阻塞设置读取链；条件命中时服务会立即让路，消失则播放中挂起到下一首）。
      unawaited(AudioOffloadService.instance.refresh());
      // AutoMix：设置（含每首歌开头的补读）刷新后立刻预热「当前曲 + 下一曲」的分析。
      // 放在这里而不是 _maybeCrossfade 的设置重读分支里：那条分支是 fire-and-forget
      // 调本方法，此刻读到的 _automixEnabled 还是旧值，首播那次会漏掉预热。
      // 音量均衡开启时 AutoMix 关也必须预热：上游 /song/url 缺响度（如 VIP 走
      // /song/url/new）时，这份实测响度是音量均衡唯一的数据源。
      final wantLoudness = _audioService?.volumeNormalizationEnabled ?? false;
      if (_automixEnabled || wantLoudness) {
        // ignore: discarded_futures
        _ensureAutomixAnalysis();
      }
    } catch (e) {
      // ignore: avoid_print
      print('[Crossfade] 读取设置失败: $e');
    }
  }

  /// 设置页修改 crossfade 设置后调用，刷新字段缓存。
  /// 仅刷新 Windows 的偏好缓存，不恢复队列、不重新加载当前歌曲。
  Future<void> reloadWindowsSettings() async {
    if (!Platform.isWindows) return;
    await audioReady;
    _ensureNotDisposed();
    final repo = SettingsRepository();
    await refreshQualityForNetwork();
    await _syncIgnoreAudioFocus();
    await _syncAudioFocusMode();
    await _loadCrossfadeSettings();
    await _loadLiveFilterSettings();
    _showQualityDowngradeToast = await repo.getShowQualityDowngradeToast();
    _mvAudioFallbackEnabled = await repo.getMvAudioFallbackEnabled();
    _closeLocalMusicComments = await repo.getCloseLocalMusicComments();
    _restoreMemoryEnabled = await repo.getRestoreMemoryEnabled();
    final prefs = await SharedPreferences.getInstance();
    await setVolume(prefs.getDouble('player_volume') ?? 1.0, persist: false);
    notifyListeners();
  }

  Future<void> refreshCrossfadeSettings() => _loadCrossfadeSettings();

  /// 设置页改动后刷新（与 [refreshCrossfadeSettings] 同通路）。
  Future<void> refreshAutomixSettings() => _loadCrossfadeSettings();

  /// 从设置读取「过滤 Live/现场版本」开关到字段缓存。
  /// 设置页改动后由 [refreshLiveFilterSettings] 重新调用。
  Future<void> _loadLiveFilterSettings() async {
    try {
      _skipLiveEnabled = await SettingsRepository().getSkipLiveEnabled();
    } catch (_) {}
  }

  /// 设置页修改「过滤 Live/现场版本」后调用，刷新字段缓存。
  Future<void> refreshLiveFilterSettings() => _loadLiveFilterSettings();

  /// 过滤 Live/现场 的起播点校正——起点命中且存在非 live 曲，从起点向后
  /// 环形找第一个非 live；环形一圈必停，全部 live 则原样返回。
  int _liveFilteredStartIndex(List<Song> songs, int startIndex) {
    if (!_skipLiveEnabled ||
        startIndex < 0 ||
        startIndex >= songs.length ||
        !isLiveSong(songs[startIndex])) {
      return startIndex;
    }
    for (int i = 1; i < songs.length; i++) {
      final idx = (startIndex + i) % songs.length;
      if (!isLiveSong(songs[idx])) return idx;
    }
    return startIndex;
  }

  /// 上次已按当前歌曲刷新过设置缓存的歌曲 id。
  ///
  /// 设置页改开关时会调 [refreshCrossfadeSettings]，但那条通路依赖设置页能拿到
  /// 本 Provider；这里每首歌开头再读一次（一次 SharedPreferences 读，开销可忽略），
  /// 保证即使通知没到也最迟在下一首生效。
  String? _crossfadeSettingsSongId;

  /// 诊断日志去重键（同一首歌内同样的原因只打一次，避免 200ms 刷屏）。
  String? _lastCrossfadeDiag;

  void _crossfadeDiag(String msg) {
    final key = '${_currentSong?.id}|$msg';
    if (_lastCrossfadeDiag == key) return;
    _lastCrossfadeDiag = key;
    // ignore: avoid_print
    print('[Crossfade] $msg');
  }

  /// 丢弃已预加载的下一首（切歌 / 拖动进度条 / 关闭开关等）。
  void _resetGaplessPrepared({bool clearNative = true}) {
    _gaplessGeneration++;
    final hadTail = _gaplessAppending || _gaplessAppendedForSongId != null;
    _gaplessAppendedForSongId = null;
    _gaplessAttachedQueueRevision = null;
    _gaplessPreparedForSongId = null;
    _gaplessPreparedLufs = null;
    _gaplessPreparedPeakDb = null;
    // _gaplessAppending 由在途任务自己的 finally 复位，避免旧 append 尚未完成
    // 时又开一条新 append。旧任务回来会因 generation 不匹配而清掉刚追加的尾项。
    if (hadTail && clearNative) {
      unawaited(_clearGaplessNextSafely());
    }
  }

  Future<void> _clearGaplessNextSafely() async {
    try {
      await _audioService?.clearGaplessNext();
    } catch (_) {}
  }

  /// 丢弃已预加载的下一首（切歌 / 拖动进度条 / 关闭开关等）。
  void _resetCrossfadePrepared({bool resetGapless = true}) {
    if (resetGapless) _resetGaplessPrepared();
    _crossfadePrepareGeneration++;
    _crossfadeRunGeneration++;
    _crossfadeStarting = false;
    _crossfadePreparedIndex = null;
    _crossfadePreparedSong = null;
    _crossfadePreparedQuality = null;
    _crossfadeFromSongId = null;
    _crossfadePreparing = false;
    _audioService?.abortCrossfade();
    try {
      _audioService?.discardPreparedCrossfade();
    } catch (_) {}
    _automixPlan = null;
    _automixPlanSongId = null;
    _automixHintLabel = null;
    automixHintNotifier.value = null;
  }

  /// 保证「当前曲 + 下一曲」的分析就位。
  ///
  /// 只做 fire-and-forget：分析慢/失败不影响播放，规划时按 fallback 处理。
  /// 逐句打日志：分析要联网解码 25s 音频，失败时是**静默回退**，
  /// 不打日志就无法区分「没触发 / 解码失败 / 分析结果不可用」（铁律 7）。
  ///
  /// ⚠️ 队列里「下一首」的播放地址是**懒解析**的（轮到它播放时才会解析），
  /// 因此这里必须先替它把地址解析出来 —— 否则下一首永远分析不出来，
  /// AutoMix 会永远降级为 fallback（真机实测：`plan fallback ... in=-`）。
  Future<void> _ensureAutomixAnalysis() async {
    // 音量均衡的数据源就是这份实测响度/峰值，因此**AutoMix 关掉也要跑**；
    // 只开音量均衡时也预热下一首，供无缝衔接在曲尾前拿到归一增益。
    final wantLoudness = _audioService?.volumeNormalizationEnabled ?? false;
    if (!_automixEnabled && !wantLoudness) return;
    final analyzer = await _automixAnalyzerFor();
    final current = _currentSong;
    if (current == null) return;
    final nextIndex = _nextIndexForCrossfade();
    final next = nextIndex == null || nextIndex == _currentIndex
        ? null
        : _playlist[nextIndex];

    final currentUrl = await _resolveAutomixUrl(current);
    final nextUrl = next == null ? null : await _resolveAutomixUrl(next);
    // 解析期间用户可能关掉了开关
    if (!_automixEnabled && !wantLoudness) return;
    // ignore: avoid_print
    print(
      '[Automix] 预热分析 current=${current.id}'
      '(${currentUrl == null ? "无地址" : "就绪"}) '
      'next=${next?.id ?? '-'}'
      '(${next == null
          ? "-"
          : nextUrl == null
          ? "无地址"
          : "就绪"})',
    );

    if (currentUrl != null) {
      // 当前曲的实际播放时长（`_duration` 尚未就绪时退回曲目元数据）
      final currentDur = _duration;
      final currentDurationMs =
          (currentDur != null && currentDur > Duration.zero
                  ? currentDur
                  : current.duration)
              .inMilliseconds;
      // ignore: discarded_futures
      _analyzeAndApplyLoudness(
        analyzer,
        current,
        currentUrl,
        // 曲尾窗口是 AutoMix 专属开销：只开音量均衡时不做（needsTail 由调用方传入）
        durationMs: _automixEnabled && currentDurationMs > 0
            ? currentDurationMs
            : null,
      );
    }
    if (next != null && nextUrl != null) {
      final nextDurationMs = next.duration.inMilliseconds;
      analyzer.analyze(
        key: buildAutomixKey(songId: next.id),
        url: nextUrl,
        durationMs: nextDurationMs > 0 ? nextDurationMs : null,
      );
    }
  }

  /// 分析当前曲，并把它实测出的响度补给「音量均衡」。
  ///
  /// 真机上酷狗 `/song/url` 不返回响度字段 → 现有「音量均衡」拿不到数据 →
  /// 相邻曲目的原始响度差原样透出（实测最大 13.7 dB，用户报的「切歌时音量
  /// 突然变大」）。AutoMix 分析会实测响度，正好补这个缺口。
  ///
  /// 三重守卫，缺一都会造成音量错乱：
  /// 1. 分析是异步的（几秒），回来时必须确认**还在播这首歌**，否则会把
  ///    上一首的响度套到新曲上；
  /// 2. 上游已提供权威响度时不覆盖（`song.loudnessLufs` 非空即上游有值）；
  /// 3. 是否真的施加补偿仍由「音量均衡」开关决定（在 AudioService 侧判）。
  Future<void> _analyzeAndApplyLoudness(
    AutomixAnalyzer analyzer,
    Song song,
    String url, {
    int? durationMs,
  }) async {
    final analysis = await analyzer.analyze(
      key: buildAutomixKey(songId: song.id),
      url: url,
      durationMs: durationMs,
    );
    if (analysis == null) return;
    if (_currentSong?.id != song.id) return;
    if (song.loudnessLufs != null) return;
    // 响度定「想给多少」，峰值定「最多能给多少」：峰值缺失时音频侧不会放大。
    await _audioService?.applyMeasuredLoudness(
      analysis.loudnessDbfs,
      peakDb: analysis.peakDbfs,
    );
  }

  /// 取一首歌的播放地址；队列里尚未解析过的歌会在此处解析一次。
  ///
  /// 只在 automix 需要时调用（会引入一次 `/song/url` 请求，异步且不阻塞播放），
  /// 失败返回 null —— 该曲这一轮不参与对拍，规划时走 fallback。
  Future<String?> _resolveAutomixUrl(Song song) async {
    final local = song.localPath;
    if (local != null && local.isNotEmpty) return local;
    final online = song.url;
    if (online != null && online.isNotEmpty) return online;
    if (!song.isOnline) return null;
    try {
      final result = await KugouApiClient().getSongUrlWithFallback(
        song.id,
        quality: _audioQuality.value,
        albumId: song.albumId,
        albumAudioId: song.albumAudioId,
      );
      if (result == null || result.url.isEmpty) return null;
      return result.url;
    } catch (_) {
      return null;
    }
  }

  Future<AutomixAnalyzer> _automixAnalyzerFor() async {
    final existing = _automixAnalyzer;
    if (existing != null) return existing;
    final dir = await getApplicationDocumentsDirectory();
    final analyzer = AutomixAnalyzer(
      store: AutomixAnalysisStore(
        directory: Directory('${dir.path}${Platform.pathSeparator}automix'),
      ),
    );
    _automixAnalyzer = analyzer;
    return analyzer;
  }

  /// crossfade 的所有前置条件。返回阻塞原因（null = 允许）。
  /// 原因字符串直接进诊断日志，排障时一眼看出卡在哪一条。
  /// 时间轴判断（是否接近尾部、曲子够不够长）在 [decideCrossfadePhase] 里。
  String? _crossfadeBlockReason() {
    if (!_crossfadeEnabled) return '开关未开启';
    // 双播放器方案依赖 Media3（共享 audioSessionId、跳过第二个 MediaSession）
    if (kIsWeb || !Platform.isAndroid) return '非 Android 平台';
    if (!_isPlaying) return '未在播放';
    // 端侧分离期间不做叠化：两路各跑一次推理会把 CPU 打满，必然卡顿。
    if (_accompanyStem) return '端侧分离中';
    if (_isResolvingUrl) return '正在解析播放链接';
    if (_handlingCompletion) return '正在处理播放结束';
    // 「定时结束后播完当前歌曲」等待态：当前曲必须自然发出 completed 才能
    // 触发停止；若此刻做叠化，completed 会被淡化流程吞掉并直接切到下一首，
    // 等待态将错过「当前曲播完」边界、多播一整首。
    if (_sleepTimerMode == SleepTimerMode.endOfTrack) {
      return '等待播完当前歌曲后停止';
    }
    // 一起听会话中不做叠化：连播由房间会话接管（completed→switch_song），
    // 双播放器叠化会吞掉 completed 事件、干扰切歌上报
    if (onRoomSessionActive?.call() ?? false) return '一起听会话中';
    if (_crossfadeStarting) return '淡化启动中';
    if (_currentIndex < 0) return '无当前歌曲';
    if (_playlist.length < 2) return '播放列表不足 2 首';
    // 单曲循环：同一首歌尾接头不做叠加
    if (_loopMode == AppLoopMode.one) return '单曲循环';
    if (_currentIndex >= _playlist.length - 1) {
      // 最后一首且非列表循环：播完就该停，不该叠加
      if (_loopMode != AppLoopMode.all) return '最后一首且非列表循环';
      // 私人 FM 等会在末尾续列表，交给原有 onPlaylistEnd 流程
      if (onPlaylistEnd != null) return '最后一首，交给 onPlaylistEnd 续列表';
    }
    // USB 独占输出：所有 AudioSink 共用一条 USB 流（见 UsbAudioSinkController
    // 的 static activeStream），两个播放器会交替写入同一条流而不是混音，
    // 结果是音频错乱而非叠加。独占开启期间直接跳过。
    if (UsbAudioService.instance.lastStatus['enabled'] == true) {
      return 'USB 独占输出已开启';
    }
    // 系统 Direct PCM：同一条 AudioSink 出口，unity 音量档下两个播放器音量
    // 语义冲突（辅播放器无法各自 unity），叠加同样会错乱。
    if (OutputModeCoordinator.instance.isDirectPcmActive) {
      return '系统 Direct PCM 已开启';
    }
    // 硬件解码播放（offload）生效时同样是单条硬解输出通道，两个播放器交替
    // 写入会错乱而非混音。
    if (AudioOffloadService.instance.effective) return '硬件解码播放已开启';
    return null;
  }

  /// 每个 position tick 调用：决定是否预加载下一首或开始淡化。
  void _maybeCrossfade(Duration position) {
    // 每首歌开头补读一次设置，避免设置页的通知没到导致本次运行内不生效
    final songId = _currentSong?.id;
    if (songId != null && songId != _crossfadeSettingsSongId) {
      _crossfadeSettingsSongId = songId;
      // ignore: discarded_futures
      _loadCrossfadeSettings();
    }
    if (_gaplessEnabled) _maybeScheduleGaplessNext(position);
    if (_crossfadePreparing || _crossfadeStarting) return;

    final reason = _crossfadeBlockReason();
    final total = _duration;
    // 诊断：按去重键每首歌只打一次，定位卡在哪一步
    if (reason != null) {
      _crossfadeDiag('跳过：$reason');
    } else if (total == null || total <= Duration.zero) {
      _crossfadeDiag('时长未知，无法判断尾部位置');
    } else {
      final minLength = _crossfadeDuration * 2 + kCrossfadeMinTailroom;
      if (total < minLength) {
        _crossfadeDiag(
          '曲子过短：${total.inSeconds}s < ${minLength.inSeconds}s，不叠加',
        );
      } else if (total - position <=
          _crossfadeDuration + kCrossfadePrepareLead) {
        _crossfadeDiag(
          '进入窗口 pos=${position.inSeconds}s dur=${total.inSeconds}s '
          'fade=${_crossfadeDuration.inSeconds}s',
        );
      }
    }

    final phase = decideCrossfadePhase(
      position: position,
      duration: total,
      crossfadeDuration: _crossfadeDuration,
      enabled: reason == null,
      prepared: _crossfadePreparedIndex != null,
      fading: _audioService?.isCrossfading == true,
    );
    switch (phase) {
      case CrossfadePhase.idle:
        return;
      case CrossfadePhase.prepare:
        // ignore: discarded_futures
        _prepareCrossfade();
      case CrossfadePhase.start:
        // AutoMix：吸附到拍点后再起淡。
        final plan = _activePlan;
        if (plan != null) {
          if (position < plan.fadeStartPosition) {
            return; // 还没到拍点，等下一 tick
          }
          // P0-4：起淡点已晚于计划（seek/卡顿）→ 按剩余时长压缩过渡或放弃参数
          if (plan.strategy != AutomixStrategy.fallback) {
            _shrinkAutomixPlanForLateStart(plan, position, total);
          }
        }
        // ignore: discarded_futures
        _startCrossfade();
    }
  }

  /// 每 tick 检查是否可以在当前曲结束前，把下一首交给原生播放器排好。
  /// 只在最后 45 秒做一次解析/追加，避免长音频的临时 URL 过早过期。
  void _maybeScheduleGaplessNext(Duration position) {
    if (!_gaplessEnabled || _crossfadeEnabled) return;
    if (kIsWeb || !_isAndroidPlatform) return;
    if (_gaplessAppending || _gaplessPlaybackAttached) return;
    if (!_isPlaying || _isResolvingUrl || _handlingCompletion) return;
    if (_accompanyStem) return;
    if (_sleepTimerMode == SleepTimerMode.endOfTrack) return;
    if (onRoomSessionActive?.call() ?? false) return;
    if (UsbAudioService.instance.lastStatus['enabled'] == true) return;
    if (OutputModeCoordinator.instance.isDirectPcmActive) return;
    // gapless 启用时 offload 会异步让路；在它真正让路之前先不排队。
    if (AudioOffloadService.instance.effective) return;
    final service = _audioService;
    if (service == null || service.usesMultiSourcePlaylist) return;
    final total = _duration;
    if (total == null || total <= Duration.zero || position <= Duration.zero) {
      return;
    }
    final remaining = total - position;
    if (remaining <= Duration.zero || remaining > const Duration(seconds: 45)) {
      return;
    }
    if (_currentIndex < 0 || _playlist.length < 2) return;
    if (_loopMode == AppLoopMode.one) return;
    final current = _currentSong;
    final request = _diagnosticPlaybackRequest;
    if (current == null ||
        request == null ||
        !_isPlaybackRequestCurrent(request) ||
        _completionReadyRequest != request) {
      return;
    }
    final nextIndex = _nextIndexForCrossfade();
    if (nextIndex == null ||
        nextIndex == _currentIndex ||
        nextIndex >= _playlist.length) {
      return;
    }
    final target = _playlist[nextIndex];
    if (_skipLiveEnabled && isLiveSong(target)) return;
    // 远程存储的 WebDAV 头/FTP 下载与云盘付费取流走原路径，不在此处抢跑；
    // 普通在线歌曲与本地文件可用，其余到曲尾仍由现有 next() 正常接管。
    if (target.remoteType != SongRemoteType.none || target.isCloud) return;
    final generation = _gaplessGeneration;
    _gaplessAppending = true;
    unawaited(
      _prepareAndAppendGapless(
        nextIndex: nextIndex,
        targetSong: target,
        fromIndex: _currentIndex,
        fromSongId: current.id,
        queueRevision: _queueRevision,
        generation: generation,
      ),
    );
  }

  Future<void> _prepareAndAppendGapless({
    required int nextIndex,
    required Song targetSong,
    required int fromIndex,
    required String fromSongId,
    required int queueRevision,
    required int generation,
  }) async {
    bool stillCurrent() =>
        !_isDisposed &&
        generation == _gaplessGeneration &&
        _gaplessEnabled &&
        !_crossfadeEnabled &&
        queueRevision == _queueRevision &&
        _currentIndex == fromIndex &&
        _currentSong?.id == fromSongId &&
        nextIndex >= 0 &&
        nextIndex < _playlist.length &&
        _playlist[nextIndex].id == targetSong.id &&
        _audioService?.usesMultiSourcePlaylist != true &&
        _diagnosticPlaybackRequest != null &&
        _completionReadyRequest == _diagnosticPlaybackRequest;
    try {
      var song = targetSong;
      String? quality;
      if (song.isOnline) {
        if (song.url == null || song.url!.isEmpty) {
          final result = await KugouApiClient().getSongUrlWithFallback(
            song.id,
            quality: _audioQuality.value,
            albumId: song.albumId,
            albumAudioId: song.albumAudioId,
          );
          if (!stillCurrent()) return;
          if (result == null || result.url.isEmpty) return;
          quality = result.quality;
          song = song.copyWith(url: result.url);
          _playlist[nextIndex] = song;
          _prefetchedUrlQuality[song.id] = result.quality;
        } else {
          quality = _prefetchedUrlQuality[song.id] ?? _audioQuality.value;
        }
      }
      final url = await _resolvePlaybackUrl(song);
      if (!stillCurrent()) return;
      if (url == null || url.isEmpty) return;
      if (!song.isOnline && song.localPath != url) {
        song = song.copyWith(localPath: url);
        _playlist[nextIndex] = song;
      }
      final service = _audioService;
      if (service == null || service.usesMultiSourcePlaylist) return;
      // 下一首的响度必须在无缝边界到来前解析好：Dart 事后才补写已经太晚，
      // 原生播放器会用旧增益把下一首开头放出来。优先沿用上游/缓存值；没有时
      // 复用本曲起播时已预热的分析结果（未完成则在这里等同一次在途分析）。
      var preparedLufs = song.loudnessLufs;
      var preparedPeakDb = song.loudnessPeakDb;
      if (preparedLufs == null) {
        final cached = loudnessForUrl(url);
        if (cached != null) {
          preparedLufs = cached.lufs;
          preparedPeakDb = cached.peak;
        }
      }
      if (preparedLufs == null && service.volumeNormalizationEnabled) {
        try {
          final analyzer = await _automixAnalyzerFor();
          final analysis = await analyzer.analyze(
            key: buildAutomixKey(songId: song.id),
            url: url,
            durationMs: song.duration.inMilliseconds > 0
                ? song.duration.inMilliseconds
                : null,
          );
          if (!stillCurrent()) return;
          final measured = VolumeNormalizationService.loudnessFromMeasuredDbfs(
            analysis?.loudnessDbfs,
          );
          if (measured != null) {
            preparedLufs = measured;
            preparedPeakDb = analysis?.peakDbfs;
          }
        } catch (_) {}
      }
      if (!stillCurrent()) return;
      final tag = <String, dynamic>{
        'title': song.displayName,
        'artist': song.artist,
        'album': song.album,
        'artUri': song.isOnline && song.artworkUri != null
            ? song.artworkUri
            : null,
        // 与单曲 setUrl 的 mediaTag 一致，不写 id（保留 vivo 原子随身听约定）；
        // songKey 是本播放列表项的身份锚点。
        'songKey': song.id,
        'md3Gapless': true,
        'md3FromSongId': fromSongId,
        'md3NextIndex': nextIndex,
        'md3QueueRevision': queueRevision,
        'md3Quality': quality,
      };
      await service.appendGaplessNext(
        url,
        tag: tag,
        loudnessLufs: preparedLufs,
        loudnessPeakDb: preparedPeakDb,
      );
      if (!stillCurrent()) {
        // 期间暂停/切歌/修改队列：旧任务负责把刚追加的尾项清掉。
        unawaited(_clearGaplessNextSafely());
        return;
      }
      _gaplessAppendedForSongId = fromSongId;
      _gaplessAttachedQueueRevision = queueRevision;
      _gaplessPreparedForSongId = song.id;
      _gaplessPreparedLufs = preparedLufs;
      _gaplessPreparedPeakDb = preparedPeakDb;
      // ignore: avoid_print
      print(
        '[Gapless] 已预排下一首 index=$nextIndex '
        'title=${song.title} quality=$quality '
        'gainLufs=${preparedLufs?.toStringAsFixed(1) ?? "--"} '
        'gainPeak=${preparedPeakDb?.toStringAsFixed(1) ?? "--"}',
      );
    } catch (e) {
      // ignore: avoid_print
      print('[Gapless] 预排失败，曲尾走普通切歌: $e');
      if (generation == _gaplessGeneration) {
        unawaited(_clearGaplessNextSafely());
      }
    } finally {
      _gaplessAppending = false;
    }
  }

  /// 起淡迟到处理（P0-4）：把过渡压缩到剩余时长能容纳的值；不够 3s 放弃
  /// AutoMix 参数（退回普通 crossfade，与未开启 AutoMix 时行为一致）。
  void _shrinkAutomixPlanForLateStart(
    AutomixPlan plan,
    Duration position,
    Duration? total,
  ) {
    if (total == null || total <= Duration.zero) return;
    final lateBy = position - plan.fadeStartPosition;
    if (lateBy <= const Duration(milliseconds: 200)) return;
    final remaining = total - position;
    final fitted = shrinkAutomixPlanToRemaining(
      plan,
      position: position,
      remaining: remaining,
    );
    if (fitted != null) {
      _automixPlan = fitted;
      // ignore: avoid_print
      print(
        '[Automix] 起淡迟到 ${lateBy.inMilliseconds}ms，过渡压缩 '
        '${plan.fadeDuration.inMilliseconds}ms → ${fitted.fadeDuration.inMilliseconds}ms',
      );
    } else {
      _automixPlan = AutomixPlan(
        strategy: AutomixStrategy.fallback,
        fadeDuration: _crossfadeDuration,
        fadeStartPosition: position,
        incomingRate: 1.0,
        incomingStart: Duration.zero,
      );
      _automixHintLabel = null;
      // ignore: avoid_print
      print(
        '[Automix] 起淡迟到 ${lateBy.inMilliseconds}ms，剩余 '
        '${remaining.inMilliseconds}ms 不足以压缩 → 放弃 AutoMix 参数',
      );
    }
  }

  /// 自然播完时的下一首索引（与 [next] 的推进规则一致；
  /// 随机播放已由 `_playlist` 自身的顺序体现，这里同样是 +1）。
  int? _nextIndexForCrossfade() {
    if (_playlist.isEmpty || _currentIndex < 0) return null;
    if (_currentIndex < _playlist.length - 1) return _currentIndex + 1;
    if (_loopMode == AppLoopMode.all) return 0;
    return null;
  }

  /// 解析下一首的播放地址并加载到备用播放器预缓冲（不出声）。
  Future<void> _prepareCrossfade() async {
    if (_crossfadePreparing || _crossfadePreparedIndex != null) return;
    final nextIndex = _nextIndexForCrossfade();
    if (nextIndex == null) return;
    // md3 fork：过滤 Live/现场——目标命中时放弃预混（未 prepared 时淡化
    // 根本不会启动，自然播完走 next() 的过滤跳过），避免淡进 live 曲。
    if (_skipLiveEnabled && isLiveSong(_playlist[nextIndex])) return;
    // AutoMix：先把过渡规划算出来 —— prepare 时就要用它的变速倍率。
    if (_automixEnabled) {
      await _planAutomixFor(nextIndex);
    }
    final fromSongId = _currentSong?.id;
    final fromIndex = _currentIndex;
    final queueRevision = _queueRevision;
    final targetSong = _playlist[nextIndex];
    final prepareGeneration = _crossfadePrepareGeneration;
    final ticket = CrossfadePreparationTicket(
      generation: prepareGeneration,
      queueRevision: queueRevision,
      currentIndex: fromIndex,
      currentSongId: fromSongId,
      targetIndex: nextIndex,
      targetSong: targetSong,
    );
    _crossfadePreparing = true;
    // ignore: avoid_print
    print('[Crossfade] prepare 开始 nextIndex=$nextIndex');
    try {
      var song = targetSong;
      String? quality;
      if (song.isOnline && (song.url == null || song.url!.isEmpty)) {
        final result = await KugouApiClient().getSongUrlWithFallback(
          song.id,
          quality: _audioQuality.value,
          albumId: song.albumId,
          albumAudioId: song.albumAudioId,
        );
        if (!_isCrossfadePreparationCurrent(ticket)) {
          return;
        }
        if (result == null || result.url.isEmpty) {
          // ignore: avoid_print
          print(
            '[Crossfade] prepare 放弃：下一首无播放链接 '
            'track=${_diagnosticTrackIdentity(song)}',
          );
          return;
        }
        quality = result.quality;
        song = song.copyWith(url: result.url);
      } else if (song.isOnline) {
        quality = _audioQuality.value;
      }
      final url = await _resolvePlaybackUrl(song);
      if (!_isCrossfadePreparationCurrent(ticket)) {
        return;
      }
      if (url == null || url.isEmpty) {
        // ignore: avoid_print
        print(
          '[Crossfade] prepare 放弃：地址解析失败 '
          'track=${_diagnosticTrackIdentity(song)}',
        );
        return;
      }
      if (!song.isOnline) {
        // 回写解析后的真实路径（content:// → file://），避免起播后再解析一次
        song = song.copyWith(localPath: url);
      }
      // MD3Music fork（方案2·预取提速）：crossfade 准备阶段立即预取下一首封面到原生
      // 内存/磁盘缓存，确保切歌瞬间封面已就绪、命中缓存秒显（即使此前
      // _prefetchUpcomingCovers 的预取因主通道未注册而静默失败，这里也是双保险）。
      if (song.isOnline && song.artworkUri != null) {
        MediaNotificationService.prefetchCover([song.artworkUri]);
      }
      // 淡入第一帧就要带新歌自己的音量均衡衰减：优先用歌曲元数据，
      // 其次查「url → 响度」缓存，最后只读 AutoMix 已落盘的分析结果
      //（不触网、不解码）。否则响歌的 standby 衰减为 1.0，会淡入到满音量
      // 后收尾才被压低。
      var loudnessLufs = song.loudnessLufs;
      var loudnessPeakDb = song.loudnessPeakDb;
      if (loudnessLufs == null) {
        final cachedLoudness = loudnessForUrl(url);
        if (cachedLoudness != null) {
          loudnessLufs = cachedLoudness.lufs;
          loudnessPeakDb = cachedLoudness.peak;
        }
      }
      if (loudnessLufs == null &&
          _audioService?.volumeNormalizationEnabled == true) {
        try {
          final analyzer = await _automixAnalyzerFor();
          if (!_isCrossfadePreparationCurrent(ticket)) return;
          final analysis = await analyzer.cached(
            buildAutomixKey(songId: song.id),
          );
          if (!_isCrossfadePreparationCurrent(ticket)) return;
          final measuredLufs =
              VolumeNormalizationService.loudnessFromMeasuredDbfs(
                analysis?.loudnessDbfs,
              );
          if (measuredLufs != null) {
            loudnessLufs = measuredLufs;
            loudnessPeakDb = analysis?.peakDbfs;
          }
        } catch (_) {}
      }
      final ok = await _audioService?.prepareCrossfade(
        url,
        speed: _speed,
        // MD3Music fork：传真实歌曲 id，使 aux/main 的 currentSong.id 为真实 hash，
        // 否则 just_audio 生成随机 id，DesktopLyricService 拉歌词失败（蓝牙歌词/词幕不显示）。
        id: song.id,
        title: song.displayName,
        artist: song.artist,
        artUri: song.isOnline ? song.artworkUri : null,
        loudnessLufs: loudnessLufs,
        loudnessPeakDb: loudnessPeakDb,
        // 用户本身在用倍速时不叠加变速（避免叠出意外速率）
        automixRate: _speed == 1.0 ? (_activePlan?.incomingRate ?? 1.0) : 1.0,
        incomingStart: _activePlan?.incomingStart ?? Duration.zero,
      );
      if (ok != true) {
        // ignore: avoid_print
        print('[Crossfade] prepare 放弃：备用播放器加载失败');
        return;
      }
      if (!_isCrossfadePreparationCurrent(ticket)) {
        return;
      }
      // 入场相位对齐校验：seek 失败/偏差过大时把对拍降级为平滑过渡，
      // 不阻断 crossfade，也不能带着错误的拍点相位起淡。
      final plannedStart = _activePlan?.incomingStart ?? Duration.zero;
      final actualStart =
          _audioService?.preparedCrossfadeStart ?? Duration.zero;
      if (isCrossfadeStartMisaligned(
        planned: plannedStart,
        actual: actualStart,
      )) {
        final plan = _activePlan;
        if (plan != null) {
          _automixPlan = AutomixPlan(
            strategy: AutomixStrategy.gradualBlend,
            fadeDuration: plan.fadeDuration,
            fadeStartPosition: plan.fadeStartPosition,
            incomingRate: 1.0,
            outgoingRateEnd: 1.0,
            incomingStart: Duration.zero,
            score: plan.score,
            candidateCount: plan.candidateCount,
            downgradeReason: 'alignmentFailed',
          );
          _automixHintLabel = 'AutoMix 平滑过渡';
          // ignore: avoid_print
          print(
            '[Automix] 入场对齐失败 '
            'plan=${plannedStart.inMilliseconds}ms '
            'actual=${actualStart.inMilliseconds}ms → gradualBlend',
          );
        }
      }
      _playlist[nextIndex] = song;
      _crossfadePreparedIndex = nextIndex;
      _crossfadePreparedSong = song;
      _crossfadePreparedQuality = quality;
      _crossfadeFromSongId = fromSongId;
      // ignore: avoid_print
      print('[Crossfade] prepared index=$nextIndex title=${song.title}');
    } catch (e) {
      // ignore: avoid_print
      print('[Crossfade] prepare 异常: $e');
    } finally {
      if (prepareGeneration == _crossfadePrepareGeneration) {
        _crossfadePreparing = false;
      }
    }
  }

  bool _isCrossfadePreparationCurrent(CrossfadePreparationTicket ticket) =>
      !_isDisposed &&
      ticket.canCommit(
        currentGeneration: _crossfadePrepareGeneration,
        currentQueueRevision: _queueRevision,
        currentIndex: _currentIndex,
        currentSongId: _currentSong?.id,
        playlist: _playlist,
      );

  /// 为「当前曲 → nextIndex」这一次过渡生成规划并缓存到 [_automixPlan]。
  ///
  /// **只读缓存、不做任何网络或解码**。分析一律由 [_ensureAutomixAnalysis]
  /// 在起播时（距曲尾还有几分钟）跑完并落盘，这里只取结果：
  /// prepare 窗口（10s）要留给链接解析/缓冲/入场 seek，一旦在此发起解码，
  /// 淡化必然来不及起。拿不到就返回 null 传给 `planAutomix`，它会降级为 fallback。
  Future<void> _planAutomixFor(int nextIndex) async {
    final current = _currentSong;
    if (current == null || nextIndex < 0 || nextIndex >= _playlist.length)
      return;
    final next = _playlist[nextIndex];
    final analyzer = await _automixAnalyzerFor();
    final out = await analyzer.cached(buildAutomixKey(songId: current.id));
    final incoming = await analyzer.cached(buildAutomixKey(songId: next.id));
    final incomingDuration = next.duration > Duration.zero
        ? next.duration
        : null;
    final plan = planAutomix(
      outgoing: out,
      incoming: incoming,
      position: _position,
      duration: _duration,
      userFade: _crossfadeDuration,
      incomingDuration: incomingDuration,
    );
    _automixPlan = plan;
    _automixPlanSongId = current.id;
    _automixHintLabel = _buildAutomixHintLabel(plan, out, incoming);
    // ignore: avoid_print
    print(
      '[Automix] plan ${plan.strategy.name} '
      'out=${out?.endingBpm.toStringAsFixed(1) ?? '-'}'
      '${out?.tailUsable == true ? '(tail)' : ''} '
      'in=${incoming?.bpm.toStringAsFixed(1) ?? '-'} '
      'inStart=${plan.incomingStart.inMilliseconds}ms '
      'fade=${plan.fadeDuration.inSeconds}s '
      'start=${plan.fadeStartPosition.inSeconds}s '
      'rate=${plan.incomingRate.toStringAsFixed(3)}→1 '
      'outRate=1→${plan.outgoingRateEnd.toStringAsFixed(3)} '
      'cand=${plan.candidateCount} '
      'score=${plan.score.toStringAsFixed(3)}'
      '${plan.downgradeReason != null ? ' reason=${plan.downgradeReason}' : ''}',
    );
  }

  /// AutoMix 过渡的提示文案（P2 pill）：对拍成功带两端 BPM，平滑过渡给固定文案，
  /// fallback 返回 null（沿用「音频过渡中」）。
  String? _buildAutomixHintLabel(
    AutomixPlan plan,
    AutomixAnalysis? out,
    AutomixAnalysis? incoming,
  ) {
    if (plan.strategy == AutomixStrategy.beatmatch) {
      if (out != null && incoming != null) {
        final outBpm = out.endingBpm.round();
        final inBpm = foldBpmTo(incoming.bpm, out.endingBpm).round();
        if (outBpm > 0 && inBpm > 0) {
          return outBpm == inBpm
              ? 'AutoMix 对拍中 $outBpm BPM'
              : 'AutoMix 对拍中 $outBpm→$inBpm BPM';
        }
      }
      return 'AutoMix 对拍中';
    }
    if (plan.strategy == AutomixStrategy.gradualBlend) return 'AutoMix 平滑过渡';
    return null;
  }

  /// 启动淡化并把"当前歌曲"账目切到新歌。
  ///
  /// [AudioService.startCrossfade] 内部先把新播放器切为活动播放器再开始斜坡，
  /// 因此旧播放器随后自然播完发出的 completed 不会被转发，
  /// [_handlePlaybackCompleted] 不会再触发一次切歌。
  Future<void> _startCrossfade() async {
    final nextIndex = _crossfadePreparedIndex;
    final nextSong = _crossfadePreparedSong;
    final fromSongId = _crossfadeFromSongId;
    final quality = _crossfadePreparedQuality;
    if (nextIndex == null || nextSong == null || _crossfadeStarting) return;
    // 起播前最后一次校验：列表/当前歌曲变了就丢弃，避免切到错误的歌
    if (_currentSong?.id != fromSongId ||
        nextIndex >= _playlist.length ||
        _playlist[nextIndex].id != nextSong.id) {
      _resetCrossfadePrepared();
      return;
    }
    _crossfadeStarting = true;
    final runGeneration = ++_crossfadeRunGeneration;
    final queueRevision = _queueRevision;
    final fromIndex = _currentIndex;
    try {
      // 复用 Windows 误报 completed 的防护窗口：新歌刚起播时不做位置兜底切歌
      //（Android 上窗口为短窗，成因见 [_inSpuriousCompletedGuardForEvent]）。
      _lastUrlLoadStarted = DateTime.now();
      // 作废可能仍在跑的暂停淡入/淡出循环：它们会往播放器写音量，
      // 和淡化斜坡抢同一个 setVolume 通道
      _fadeToken++;
      _clearResumeFadeGuard();
      final prevSong = _currentSong;
      final plan = _activePlan;
      final tempoAllowed = _speed == 1.0;
      final showAutomixHint =
          _automixEnabled &&
          plan != null &&
          plan.strategy != AutomixStrategy.fallback;
      automixHintNotifier.value = showAutomixHint ? _automixHintLabel : null;
      // 「当前歌曲」的账目推迟到交叉点（淡化中点）再切：一开始就切会让
      // 界面/歌词/通知栏写着下一首，而这几秒听到的主体还是正在淡出的上一首。
      final fade = _audioService?.startCrossfade(
        duration: plan?.fadeDuration ?? _crossfadeDuration,
        targetVolume: _volume,
        // P0-2：双路速率包络（out 1→outgoingRateEnd、in incomingRate→1），
        // 用户本身在用倍速时不叠加变速（避免叠出意外速率）。
        outgoingRateEnd: tempoAllowed ? (plan?.outgoingRateEnd ?? 1.0) : 1.0,
        incomingRateStart: tempoAllowed ? (plan?.incomingRate ?? 1.0) : 1.0,
        userSpeed: _speed,
        // P1-2：AutoMix 生效时挂三频段 EQ（低频交接），fallback / 普通淡化不动 EQ
        automixEq: showAutomixHint,
        phaseLockEnabled:
            tempoAllowed && plan?.strategy == AutomixStrategy.beatmatch,
        onCrossover: () {
          if (runGeneration != _crossfadeRunGeneration ||
              queueRevision != _queueRevision ||
              fromIndex != _currentIndex ||
              nextIndex >= _playlist.length ||
              _playlist[nextIndex].id != nextSong.id) {
            return;
          }
          _applyCrossfadeSwitch(nextIndex, nextSong, quality);
        },
      );
      await fade;
      if (runGeneration != _crossfadeRunGeneration || _isDisposed) return;
      // MD3Music fork（方案A）：收敛回主播放器后，主播放器成为 sActivePlayer，
      // 重新下发一次通知封面——交叉点那次注入时 sActivePlayer 还是辅播放器（aux
      // 无媒体会话），封面没进主播放器会话，通知栏会缺封面。此处补一次。
      _updateNotification();
      // 旧播放源到这一刻才真正停止发声
      if (prevSong != null && prevSong.isOnline) {
        // 可选扩展：播放源停止回调（默认关闭）
        PlayerProvider.onPlaybackSourceStopped?.call(prevSong.id);
      }
      // 预取下一批链接与高潮数据推迟到淡化结束后：这两件事都发网络请求，
      // 在斜坡进行中做会挤占事件循环，让音量步进变得不均匀
      if (_currentIndex == nextIndex) {
        _prefetchNextSongs(_currentIndex);
        // ignore: discarded_futures
        _fetchClimaxData();
      }
    } catch (e) {
      // ignore: avoid_print
      print('[Crossfade] 启动失败: $e');
    } finally {
      automixHintNotifier.value = null;
      if (runGeneration == _crossfadeRunGeneration) {
        _crossfadePreparedIndex = null;
        _crossfadePreparedSong = null;
        _crossfadePreparedQuality = null;
        _crossfadeFromSongId = null;
        _crossfadeStarting = false;
      }
    }
  }

  /// 交叉点回调：把「当前歌曲」账目切给新歌。
  ///
  /// 由 [AudioService.startCrossfade] 在淡化进度到 [kCrossfadeCrossoverProgress]
  /// 时调用 —— 此刻活动播放器刚切给新歌，两首响度相当，界面/歌词/通知栏
  /// 一起换过去在听感上最自然。
  void _applyCrossfadeSwitch(int index, Song song, String? quality) {
    if (index < 0 ||
        index >= _playlist.length ||
        _playlist[index].id != song.id) {
      // ignore: avoid_print
      print('[Crossfade] crossover 放弃：列表已变化');
      return;
    }
    _abnormalEndRetries = 0;
    _retryingSongId = null;
    _currentIndex = index;
    _currentSong = song;
    _actualPlayingQuality = quality;
    // 交叉淡化接管新歌：清掉旧歌可能残留的失败态/自愈会话。
    _clearResolveError();
    // 新歌此刻已经播了半个淡化时长，用它的真实进度而不是 0
    _updatePosition(_audioService?.position ?? Duration.zero);
    _recordHistory(song);
    if (song.isOnline && (song.url?.isNotEmpty ?? false)) {
      // 可选扩展：播放源开始后回调（默认关闭）
      PlayerProvider.onPlaybackSourceStarted?.call(
        song,
        quality ?? _audioQuality.value,
        song.url!,
      );
    }
    _updateNotification();
    // 用防抖保存而不是立即 _saveState()：这一帧本来就要跑 UI 重建 + 封面取色，
    // 再叠一次同步磁盘写会明显卡音
    _scheduleSave();
    notifyListeners();
  }

  /// 无缝更新当前播放歌曲的元数据（标题/歌手/封面）。
  /// 用于一起听听众端元数据富化后的回写：只替换 Song 对象并刷新媒体通知，
  /// 不触碰音频源、不打断播放。id 不匹配时静默忽略。
  void updateCurrentSongMetadata(Song song) {
    final cur = _currentSong;
    if (cur == null || cur.id != song.id) return;
    // 元数据是否实质变化：决定要不要补推歌词渠道、以及要不要顺带修正历史。
    // 判据抽到 [hasMetadataChanged]（含 duration，见那里的注释说明为什么）。
    if (!hasMetadataChanged(cur, song)) return;
    _currentSong = song;
    for (var i = 0; i < _playlist.length; i++) {
      if (_playlist[i].id == song.id) _playlist[i] = song;
    }
    for (var i = 0; i < _originalPlaylist.length; i++) {
      if (_originalPlaylist[i].id == song.id) _originalPlaylist[i] = song;
    }
    _updateNotification();
    // 歌词渠道补推：这些渠道都按 song.id 去重（lyricInfo 更是每首只推一次），
    // 而回写保持 id 不变 → 不显式通知就会永久停在「未知歌曲」占位标题。
    // Lyricon 例外：它由 _handleLyriconSongChange 的元数据签名自动触发重推。
    unawaited(DesktopLyricService.instance.notifySongMetadataChanged());
    notifyListeners();
  }

  /// 元数据晚到时就地修正历史记录（不新增、不重排、不加计数）。
  ///
  /// 一起听跟随端的起播瞬间只有 hash 身份，`_recordHistory` 落库的是一条
  /// 「未知歌曲」；富化回写当前歌后调用本方法把那条历史刷成真实元数据。
  void refreshHistoryEntry(Song song) {
    unawaited(HistoryRepository().replaceHistoryEntry(song));
  }

  /// 播放单曲。
  ///
  /// [seekTo] 非零时作为 `setPlaylist(initialPosition:)` 交给平台层，
  /// 在 prepare 阶段一次性定位（一起听跟随起播用）。
  ///
  /// **禁止改回「加载完成后再 `seek()`」**：`just_audio.seek()` 在
  /// `ProcessingState.loading` 时直接 return 静默丢弃；而在线源加载期间
  /// 恰好处在该状态，Media3 在未播放时也不保证自行进入 ready，
  /// 因此无论「立即 seek」还是「轮询等 ready 再 seek」都会偶发失效
  /// （表现为「进房从 0 开始播，手动暂停再播放才跟上」）。只有
  /// `initialPosition` 是无竞态的。
  Future<void> playSong(Song song, {Duration? seekTo}) async {
    // 一起听听众：房间内点播其他歌曲时先弹确认窗。取消/点歌 → 直接返回，
    // 连播放请求代次都不占用；脱离/直接播放 → 置脱离标记后继续走原起播链路。
    final guestGate = _roomGuestPlayGate(song);
    if (guestGate != null && !await guestGate) return;
    final playbackRequest = _issuePlaybackRequest();
    _logPlaybackEvent(
      'action.requested',
      request: playbackRequest,
      song: song,
      entry: 'play_song',
      outcome: 'play',
    );
    _resetAbnormalRetry();
    if (song.isOnline && song.url == null) {
      await playOnlineSong(
        song,
        playbackRequest: playbackRequest,
        seekTo: seekTo,
        // 本方法已弹过确认窗，不得二次弹
        skipRoomGuestGate: true,
      );
      return;
    }

    // 一起听房主：本地曲目不在房间歌单内，交由守卫拦截并提示
    if (onRoomOwnerInterceptPlayback?.call(song) ?? false) return;

    _queueRevision++;
    _prefetchedUrlQuality.clear();
    _currentSong = song;
    // 单曲播放替换队列：清除来源歌单标记。
    _setPlayingSource(null);
    _playlist = [song];
    _originalPlaylist = [song];
    _currentIndex = 0;
    _clearResolveError();
    _updatePosition(Duration.zero);
    _recordHistory(song);
    _updateNotification();
    _savePlaylistIfChanged();
    notifyListeners();

    if (_audioService != null) {
      final playbackUrl = await _resolvePlaybackUrl(
        song,
        playbackRequest: playbackRequest,
      );
      if (!_isPlaybackRequestCurrent(playbackRequest)) return;
      if (playbackUrl == null || playbackUrl.isEmpty) {
        _failResolution(song, _resolveErrorText(song));
        notifyListeners();
        return;
      }
      // 回写解析结果（content:// → file://、FTP 已下载的本地路径）。
      // WebDAV 不回写：它的 localPath 无意义（播放走 url），写入 http URL 会
      // 污染下游把 localPath 当作本地文件路径的判断。
      if (!song.isOnline && song.remoteType != SongRemoteType.webdav) {
        _currentSong = song.copyWith(localPath: playbackUrl);
        _playlist[0] = _currentSong!;
        notifyListeners();
      }
      final source = _createAudioSource(_currentSong!);
      _playbackProgressGate.begin(
        playbackRequest,
        baseline: seekTo ?? Duration.zero,
      );
      final loaded = await _runAudioSourceLoad(
        () => _audioService!.setPlaylist(
          [source],
          startIndex: 0,
          initialPosition: seekTo,
        ),
        request: playbackRequest,
        song: _currentSong,
        entry: 'play_song',
      );
      if (!loaded) return;
      if (!_isPlaybackRequestCurrent(playbackRequest)) return;
      _completionReadyRequest = playbackRequest;
      if (seekTo != null && seekTo > Duration.zero) {
        _updatePosition(seekTo);
      }
      _armRateCheckGrace(seekTo);
      _logPlaybackEvent(
        'play.command.sent',
        request: playbackRequest,
        song: _currentSong,
        entry: 'play_song',
        outcome: 'play',
      );
      await _audioService.playCommand(
        onError: (error, stackTrace) {
          if (!_isPlaybackRequestCurrent(playbackRequest)) return;
          _logPlaybackEvent(
            'play.command.error',
            request: playbackRequest,
            song: _currentSong,
            entry: 'play_song',
            outcome: 'failed',
            error: error,
            retryable: false,
          );
          // play future 报错：先尝试曲库 MV 音轨兜底（异步；兜底失败会自行收口）
          if (_canAttemptMvAudioFallback(_currentSong, playbackRequest)) {
            unawaited(
              _tryMvAudioFallback(_currentSong, request: playbackRequest),
            );
            return;
          }
          _failResolution(_currentSong, _resolveErrorText(_currentSong));
          _isPlaying = false;
          notifyListeners();
        },
      );
      _completionReadyRequest = playbackRequest;
      _logPlaybackEvent(
        'play.command.accepted',
        request: playbackRequest,
        song: _currentSong,
        entry: 'play_song',
        outcome: 'accepted',
      );
    }
  }

  /// [skipRoomGuestGate] 为 true 表示调用方（[playSong]）已做过一起听听众的
  /// 起播确认，本方法不得重复弹窗。
  Future<void> playOnlineSong(
    Song song, {
    int? playbackRequest,
    Duration? seekTo,
    bool skipRoomGuestGate = false,
  }) async {
    // 一起听听众：确认窗必须在 `_issuePlaybackRequest()` 之前——用户取消时
    // 不能顺带作废上一个尚在途的播放请求
    if (!skipRoomGuestGate) {
      final guestGate = _roomGuestPlayGate(song);
      if (guestGate != null && !await guestGate) return;
    }
    final request = playbackRequest ?? _issuePlaybackRequest();
    final apiClient = KugouApiClient();
    // 先等凭证加载完成再判定登录态，避免启动窗口期误弹登录提示
    if (!await apiClient.isLoggedInWhenReady()) {
      // v28d：await 期间的顶替再起播会让本续延失效，直接 write 旧歌会覆盖
      // 持久化 playlist（_savePlaylistIfChanged 冷启动恢复错歌）——比对代次。
      if (!_isPlaybackRequestCurrent(request)) return;
      onLoginRequired?.call();
      return;
    }
    if (!_isPlaybackRequestCurrent(request)) return;
    // 一起听房主：房间歌单外的曲目交由守卫拦截（本地队列播放不走此入口）
    if (onRoomOwnerInterceptPlayback?.call(song) ?? false) return;
    _resetAbnormalRetry();

    // 可选扩展：播放前解析本地已持久化的音频（默认关闭，由宿主注入）
    String? cachedPath;
    final localAudioResolver = PlayerProvider.resolveLocalAudioPath;
    if (localAudioResolver != null) {
      cachedPath = await localAudioResolver(song.id, _audioQuality.value);
      if (!_isPlaybackRequestCurrent(request)) return;
    }

    _queueRevision++;
    _prefetchedUrlQuality.clear();
    _currentSong = song;
    // 在线单曲播放替换队列：清除来源歌单标记。
    _setPlayingSource(null);
    _playlist = [song];
    _originalPlaylist = [song];
    _currentIndex = 0;
    _isResolvingUrl = true;
    _clearResolveError();
    _updatePosition(Duration.zero);
    _recordHistory(song);
    _updateNotification();
    _savePlaylistIfChanged();
    notifyListeners();

    try {
      // 缓存命中：直接用本地路径播放
      if (cachedPath != null) {
        _actualPlayingQuality = _audioQuality.value;
        final fileUri = Uri.file(cachedPath).toString();
        final resolvedSong = song.copyWith(url: fileUri);
        _currentSong = resolvedSong;
        _playlist = [resolvedSong];
        _isResolvingUrl = false;
        _savePlaylistIfChanged();
        notifyListeners();

        if (_audioService != null) {
          final source = _createAudioSource(resolvedSong);
          final loaded = await _runAudioSourceLoad(
            () => _audioService!.setPlaylist(
              [source],
              startIndex: 0,
              initialPosition: seekTo,
            ),
            request: request,
            song: resolvedSong,
            entry: 'play_online_cache',
          );
          if (!loaded) return;
          if (!_isPlaybackRequestCurrent(request)) return;
          _completionReadyRequest = request;
          if (seekTo != null && seekTo > Duration.zero) {
            _updatePosition(seekTo);
          }
          _armRateCheckGrace(seekTo);
          await _audioService.playCommand();
        }
        return;
      }

      // 确保本地 API 服务器已启动
      await _ensureApiServerReady();
      if (!_isPlaybackRequestCurrent(request)) return;

      final apiClient = KugouApiClient();

      final result = await apiClient.getSongUrlWithFallback(
        song.id,
        quality: _audioQuality.value,
        albumId: song.albumId,
        albumAudioId: song.albumAudioId,
      );
      if (!_isPlaybackRequestCurrent(request)) return;

      if (result != null && result.url.isNotEmpty) {
        _actualPlayingQuality = result.quality;
        _warnQualityDowngrade(_audioQuality.value, result.quality);
        final resolvedSong = song.copyWith(url: result.url);
        _currentSong = resolvedSong;
        _playlist = [resolvedSong];
        _isResolvingUrl = false;
        _savePlaylistIfChanged();
        notifyListeners();

        if (_audioService != null) {
          final source = _createAudioSource(resolvedSong);
          final loaded = await _runAudioSourceLoad(
            () => _audioService!.setPlaylist(
              [source],
              startIndex: 0,
              initialPosition: seekTo,
            ),
            request: request,
            song: resolvedSong,
            entry: 'play_online',
          );
          if (!loaded) return;
          if (!_isPlaybackRequestCurrent(request)) return;
          _completionReadyRequest = request;
          if (seekTo != null && seekTo > Duration.zero) {
            _updatePosition(seekTo);
          }
          _armRateCheckGrace(seekTo);
          await _audioService.playCommand();
        } else {}

        // 可选扩展：播放源开始后回调（默认关闭）
        PlayerProvider.onPlaybackSourceStarted?.call(
          resolvedSong,
          result.quality,
          result.url,
        );
      } else {
        _isResolvingUrl = false;
        notifyListeners();
        // 拿不到播放地址：先尝试曲库 MV 音轨兜底（成功即已接管播放）
        if (!await _tryMvAudioFallback(song, request: request)) {
          _failResolution(song, _resolveErrorText(song));
          notifyListeners();
        }
      }
    } catch (e) {
      _isResolvingUrl = false;
      notifyListeners();
      if (!await _tryMvAudioFallback(song, request: request)) {
        _failResolution(song, e.toString());
        notifyListeners();
      }
    }
  }

  /// 加载歌单播放顺序：随机开启时保持点击曲目为首曲、其余打乱；
  /// 关闭时按原顺序播放。始终以原始顺序同步 [_originalPlaylist]
  /// （关闭随机时用于还原）。
  void _loadPlaylist(List<Song> songs, int startIndex) {
    // 换列表：预加载的"下一首"索引已失效
    _queueRevision++;
    _resetCrossfadePrepared();
    _prefetchedUrlQuality.clear();
    _originalPlaylist = List.from(songs);
    if (_shuffleEnabled) {
      final currentSong = songs[startIndex];
      final remaining = songs.where((s) => s.id != currentSong.id).toList();
      remaining.shuffle();
      _playlist = [currentSong, ...remaining];
      _currentIndex = 0;
    } else {
      _playlist = List.from(songs);
      _currentIndex = startIndex;
    }
  }

  Future<void> playPlaylist(
    List<Song> songs,
    int startIndex, {
    // 来源歌单 id：歌单详情页等「以歌单为单位整单播放」的入口传入；
    // 其余调用点不传即清除标记（详见 [_playingSourcePlaylistId]）。
    String? playingSourcePlaylistId,
  }) async {
    if (songs.isEmpty) return;
    // 过滤 Live/现场——起播点校正（放在一起听门控之前，让判定基于最终
    // 起播的那首）
    startIndex = _liveFilteredStartIndex(songs, startIndex);
    // 一起听听众：房间内点播其他歌曲的确认窗（列表起播按点击曲目判定）
    final guestGate = _roomGuestPlayGate(songs[startIndex]);
    if (guestGate != null && !await guestGate) return;
    final playbackRequest = _issuePlaybackRequest();
    _resetAbnormalRetry();

    // 一起听房主：列表首曲不在房间歌单内（典型为本地音乐列表）时整表拦截，
    // 避免只拦下第一首、续播时又静默播出未上报的曲目
    if (onRoomOwnerInterceptPlayback?.call(songs[startIndex]) ?? false) return;

    // 来源标记与队列替换严格同步：await 门控中途 return 时不改动旧标记。
    _setPlayingSource(playingSourcePlaylistId);
    _loadPlaylist(songs, startIndex);
    _currentSong = _playlist[_currentIndex];
    _clearResolveError();
    _updatePosition(Duration.zero);
    _recordHistory(_currentSong!);
    _savePlaylistIfChanged();
    notifyListeners();

    if (_currentSong!.isOnline && _currentSong!.url == null) {
      _isResolvingUrl = true;
      notifyListeners();

      try {
        await _ensureApiServerReady();
        if (!_isPlaybackRequestCurrent(playbackRequest)) {
          // 请求已被后续播放取代：复位解析标志，否则播放器 spinner 长期不消失。
          _isResolvingUrl = false;
          notifyListeners();
          return;
        }
        final apiClient = KugouApiClient();
        final result = await apiClient.getSongUrlWithFallback(
          _currentSong!.id,
          quality: _audioQuality.value,
          albumId: _currentSong!.albumId,
          albumAudioId: _currentSong!.albumAudioId,
        );
        if (!_isPlaybackRequestCurrent(playbackRequest)) {
          _isResolvingUrl = false;
          notifyListeners();
          return;
        }

        if (result != null && result.url.isNotEmpty) {
          _actualPlayingQuality = result.quality;
          _warnQualityDowngrade(_audioQuality.value, result.quality);
          final resolvedSong = _currentSong!.copyWith(url: result.url);
          _currentSong = resolvedSong;
          _playlist[_currentIndex] = resolvedSong;
          _isResolvingUrl = false;
          notifyListeners();

          if (_audioService != null) {
            await _setUrlAndPlay(result.url, playbackRequest: playbackRequest);
          }
        } else {
          _isResolvingUrl = false;
          // 网络/API 类失败已转后台自愈（自动重试 / 网络恢复后续播）：
          // 不弹「歌曲无法播放」窗、不自动跳下一首，由自愈会话决定去留。
          final recovering = _failResolution(
            _currentSong,
            _resolveErrorText(_currentSong),
          );
          notifyListeners();
          if (!recovering) {
            final failedSong = _currentSong!;
            // 先弹窗提示，随即切到下一首（不阻塞）
            _showUnplayableSongDialog(failedSong);
            // 听书付费章节失败不自动跳下一曲：整专辑大概率连续付费，
            // 自动切会疯狂刷日志且无意义，由用户手动选择。
            if (_playlist.length > 1 && !failedSong.isLongAudio) {
              await next(autoPlay: true);
            }
          }
        }
      } catch (e) {
        _isResolvingUrl = false;
        _failResolution(_currentSong, e.toString());
        notifyListeners();
      }

      _prefetchNextSongs(_currentIndex);
    } else if (_audioService != null) {
      final playbackUrl = await _resolvePlaybackUrl(
        _currentSong!,
        playbackRequest: playbackRequest,
      );
      if (!_isPlaybackRequestCurrent(playbackRequest)) return;
      if (playbackUrl == null || playbackUrl.isEmpty) {
        _failResolution(_currentSong, _resolveErrorText(_currentSong));
        notifyListeners();
        return;
      }
      // 把解析后的真实路径回写到 song（适用于本地 content:// URI）
      if (!_currentSong!.isOnline) {
        _currentSong = _currentSong!.copyWith(localPath: playbackUrl);
        _playlist[_currentIndex] = _currentSong!;
        notifyListeners();
      }
      await _setUrlAndPlay(playbackUrl, playbackRequest: playbackRequest);
    }
  }

  Future<void> playOnlinePlaylist(
    List<Song> songs,
    int startIndex, {
    // 来源歌单 id：歌单详情页、收藏页封面等「以歌单为单位整单播放」的入口
    // 传入；语音点歌 / FM / 每日推荐等其余调用点不传即清除标记
    // （详见 [_playingSourcePlaylistId]）。
    String? playingSourcePlaylistId,
  }) async {
    if (songs.isEmpty) return;
    // 过滤 Live/现场——起播点校正（同 playPlaylist，门控之前）
    startIndex = _liveFilteredStartIndex(songs, startIndex);
    // 一起听听众：房间内点播其他歌曲的确认窗（列表起播按点击曲目判定）
    final guestGate = _roomGuestPlayGate(songs[startIndex]);
    if (guestGate != null && !await guestGate) return;
    final playbackRequest = _issuePlaybackRequest();
    _resetAbnormalRetry();

    // 一起听房主：房间歌单外的曲目整表拦截（见 onRoomOwnerInterceptPlayback）
    if (onRoomOwnerInterceptPlayback?.call(songs[startIndex]) ?? false) return;

    // 可选扩展：播放前解析本地已持久化的音频（默认关闭）
    String? cachedPath;
    final localAudioResolver = PlayerProvider.resolveLocalAudioPath;
    if (localAudioResolver != null) {
      cachedPath = await localAudioResolver(
        songs[startIndex].id,
        _audioQuality.value,
      );
      if (!_isPlaybackRequestCurrent(playbackRequest)) return;
    }

    // 缓存未命中且未登录时才提示登录（先等凭证加载完成，避免启动期误判）
    if (cachedPath == null && !await KugouApiClient().isLoggedInWhenReady()) {
      // v31：等待期被顶替则静默作罢——登录提示只属于仍在途的请求，防误弹。
      if (_isPlaybackRequestCurrent(playbackRequest)) {
        onLoginRequired?.call();
      }
      return;
    }
    // v28d：await 期间被顶替则作罢——_loadPlaylist 会全表替换并落盘，
    // 旧列表续延跑赢就是持久化污染。
    if (!_isPlaybackRequestCurrent(playbackRequest)) return;

    // 来源标记与队列替换严格同步：await 门控中途 return 时不改动旧标记。
    _setPlayingSource(playingSourcePlaylistId);
    _loadPlaylist(songs, startIndex);
    _currentSong = _playlist[_currentIndex];
    _isResolvingUrl = true;
    _clearResolveError();
    _updatePosition(Duration.zero);
    _recordHistory(_currentSong!);
    // 整表替换队列后必须落盘：私人FM（发现页区块 / 桌面小部件）与在线歌单
    // 都走本入口，漏掉这一步会让队列只存在于内存 —— 杀后台后
    // PlayerStateRepository 恢复出的 player_playlist 是空的，
    // restoreState() 因队列为空直接返回 null，冷启动整块状态（当前歌 /
    // 队列 / 进度）全部丢失。
    _savePlaylistIfChanged();
    _updateNotification();
    notifyListeners();

    try {
      // 缓存命中：直接播放本地文件
      if (cachedPath != null) {
        _actualPlayingQuality = _audioQuality.value;
        final fileUri = Uri.file(cachedPath).toString();
        final resolvedSong = _currentSong!.copyWith(url: fileUri);
        _currentSong = resolvedSong;
        _playlist[_currentIndex] = resolvedSong;
        _isResolvingUrl = false;
        notifyListeners();

        if (_audioService != null) {
          await _setUrlAndPlay(fileUri, playbackRequest: playbackRequest);
        }
      } else {
        await _ensureApiServerReady();
        if (!_isPlaybackRequestCurrent(playbackRequest)) {
          // 请求已被后续播放取代：复位解析标志，否则播放器 spinner 长期不消失。
          _isResolvingUrl = false;
          notifyListeners();
          return;
        }
        final apiClient = KugouApiClient();
        final result = await apiClient.getSongUrlWithFallback(
          _currentSong!.id,
          quality: _audioQuality.value,
          albumId: _currentSong!.albumId,
          albumAudioId: _currentSong!.albumAudioId,
        );
        if (!_isPlaybackRequestCurrent(playbackRequest)) {
          _isResolvingUrl = false;
          notifyListeners();
          return;
        }

        if (result != null && result.url.isNotEmpty) {
          _actualPlayingQuality = result.quality;
          _warnQualityDowngrade(_audioQuality.value, result.quality);
          final resolvedSong = _currentSong!.copyWith(url: result.url);
          _currentSong = resolvedSong;
          _playlist[_currentIndex] = resolvedSong;
          _isResolvingUrl = false;
          notifyListeners();

          if (_audioService != null) {
            await _setUrlAndPlay(result.url, playbackRequest: playbackRequest);
          }

          // 可选扩展：播放源开始后回调（默认关闭）
          PlayerProvider.onPlaybackSourceStarted?.call(
            resolvedSong,
            result.quality,
            result.url,
          );
        } else {
          _isResolvingUrl = false;
          // 网络/API 类失败转后台自愈：不弹「歌曲无法播放」窗、不自动跳下一首。
          final recovering = _failResolution(
            _currentSong,
            _resolveErrorText(_currentSong),
          );
          notifyListeners();
          if (!recovering) {
            final failedSong = _currentSong!;
            // 先弹窗提示，随即切到下一首（不阻塞）
            _showUnplayableSongDialog(failedSong);
            // 听书付费章节失败不自动跳下一曲：整专辑大概率连续付费，
            // 自动切会疯狂刷日志且无意义，由用户手动选择。
            if (_playlist.length > 1 && !failedSong.isLongAudio) {
              await next(autoPlay: true);
            }
          }
        }
      }
    } catch (e) {
      _isResolvingUrl = false;
      _failResolution(_currentSong, e.toString());
      notifyListeners();
    }

    _prefetchNextSongs(_currentIndex);
    _fetchClimaxData();
  }

  void _prefetchNextSongs(int startIndex) {
    final prefetchCount = 3;
    for (
      int i = startIndex + 1;
      i < _playlist.length && i <= startIndex + prefetchCount;
      i++
    ) {
      final song = _playlist[i];
      if (song.isOnline && song.url == null) {
        unawaited(_prefetchPlaylistSong(song, queueRevision: _queueRevision));
      }
    }
  }

  Future<void> _prefetchPlaylistSong(
    Song song, {
    required int queueRevision,
    bool cloud = false,
  }) async {
    final quality = _audioQuality.value;
    final apiClient = KugouApiClient();
    final userId = apiClient.userid;
    final ticket = PlaylistPrefetchTicket(
      queueRevision: queueRevision,
      quality: quality,
      userId: userId,
      song: song,
    );
    final key = [
      cloud ? 'cloud' : 'online',
      userId ?? 'anonymous',
      quality,
      queueRevision,
      song.id,
      song.albumId ?? '',
      song.albumAudioId ?? '',
    ].join('|');
    if (!_prefetchRequestsInFlight.add(key)) return;

    try {
      String? url;
      String? actualQuality;
      if (cloud) {
        url = await resolveCloudUrl(
          apiClient,
          song,
          quality: quality,
          updateActualQuality: false,
        );
        actualQuality = quality;
      } else {
        final result = await apiClient.getSongUrlWithFallback(
          song.id,
          quality: quality,
          albumId: song.albumId,
          albumAudioId: song.albumAudioId,
        );
        url = result?.url;
        actualQuality = result?.quality;
      }
      if (url == null || url.isEmpty || actualQuality == null) return;
      if (_isDisposed ||
          !ticket.canCommit(
            currentQueueRevision: _queueRevision,
            currentQuality: _audioQuality.value,
            currentUserId: KugouApiClient().userid,
            currentPlaylist: _playlist,
          )) {
        return;
      }

      // 只向仍属于这代队列、且身份字段完全一致的条目写回。重复曲目 ID
      // 可能对应不同专辑/版本，因此不能只用 id 命中。
      var applied = false;
      for (var index = 0; index < _playlist.length; index++) {
        final candidate = _playlist[index];
        if (candidate.id != song.id ||
            candidate.albumId != song.albumId ||
            candidate.albumAudioId != song.albumAudioId ||
            !candidate.isOnline ||
            candidate.url != null) {
          continue;
        }
        _playlist[index] = candidate.copyWith(url: url);
        applied = true;
      }
      if (applied && !cloud) {
        _prefetchedUrlQuality[song.id] = actualQuality;
      }
    } catch (_) {
      // 预取属于优化路径：失败不改变当前播放错误或队列状态。
      debugPrint('[PlaylistPrefetch] request failed');
    } finally {
      _prefetchRequestsInFlight.remove(key);
    }
  }

  /// 播放云盘歌曲列表。
  /// 与 [playOnlinePlaylist] 的区别：URL 解析优先走 /user/cloud/url，
  /// 失败再回退到 /song/url，适配用户上传到云盘的音乐。
  Future<void> playCloudPlaylist(
    List<Song> songs,
    int startIndex, {
    // 来源歌单 id：云盘歌单详情页整单播放时传入；其余调用点不传即清除标记
    // （详见 [_playingSourcePlaylistId]）。
    String? playingSourcePlaylistId,
  }) async {
    if (songs.isEmpty) return;
    // 过滤 Live/现场——起播点校正（同 playPlaylist，门控之前）
    startIndex = _liveFilteredStartIndex(songs, startIndex);
    // 一起听听众：云盘列表同样是「列表点击」入口
    final guestGate = _roomGuestPlayGate(songs[startIndex]);
    if (guestGate != null && !await guestGate) return;
    // v28d：先领代次再 await 登录态——旧"先 await 后领"会让本续延在凭证
    // 就绪后才发出新代次，反而作废用户在等待期里的更新起播，旧云盘列表赢。
    final playbackRequest = _issuePlaybackRequest();
    if (!await KugouApiClient().isLoggedInWhenReady()) {
      // v31：等待期被顶替则静默作罢，防误弹（同 playOnlinePlaylist 口径）。
      if (_isPlaybackRequestCurrent(playbackRequest)) {
        onLoginRequired?.call();
      }
      return;
    }
    // 等待期被顶替则作罢，不入队不落盘。
    if (!_isPlaybackRequestCurrent(playbackRequest)) return;

    // 来源标记与队列替换严格同步：await 门控中途 return 时不改动旧标记。
    _setPlayingSource(playingSourcePlaylistId);
    _loadPlaylist(songs, startIndex);
    _currentSong = _playlist[_currentIndex];
    _isResolvingUrl = true;
    _clearResolveError();
    _updatePosition(Duration.zero);
    _recordHistory(_currentSong!);
    // 整表替换队列后必须落盘（同 playOnlinePlaylist：云盘列表同样需要
    // 冷启动恢复，漏掉这一步队列在杀后台后不可恢复）
    _savePlaylistIfChanged();
    _updateNotification();
    notifyListeners();

    try {
      final apiClient = KugouApiClient();
      final url = await resolveCloudUrl(apiClient, _currentSong!);
      if (!_isPlaybackRequestCurrent(playbackRequest)) return;
      if (url != null && url.isNotEmpty) {
        final resolvedSong = _currentSong!.copyWith(url: url);
        _currentSong = resolvedSong;
        _playlist[_currentIndex] = resolvedSong;
        _isResolvingUrl = false;
        notifyListeners();
        if (_audioService != null) {
          await _setUrlAndPlay(url, playbackRequest: playbackRequest);
        }
        // 云盘封面内嵌在音频文件中（API 不返回封面 URL）：
        // 播放后异步从音频提取并回填 artworkUri
        _extractCloudArtwork(resolvedSong, url);
      } else {
        _isResolvingUrl = false;
        _failResolution(_currentSong, '无法获取云盘播放链接');
        notifyListeners();
      }
    } catch (e) {
      _isResolvingUrl = false;
      _failResolution(_currentSong, e.toString());
      notifyListeners();
    }

    _prefetchCloudSongs(_currentIndex);
    _fetchClimaxData();
  }

  /// 云盘歌曲 URL 解析：先 /user/cloud/url，后 /song/url 兜底。
  /// 公开给投屏（DlnaProvider）等场景复用。
  Future<String?> resolveCloudUrl(
    KugouApiClient apiClient,
    Song song, {
    String? quality,
    bool updateActualQuality = true,
  }) async {
    try {
      final cloudResult = await apiClient.getUserCloudUrl(
        song.id,
        albumId: song.albumId,
        name: song.title,
        albumAudioId: song.albumAudioId,
      );
      if (cloudResult != null) {
        final data = cloudResult['data'];
        if (data is Map<String, dynamic>) {
          final rawUrl = data['url'];
          if (rawUrl is String && rawUrl.isNotEmpty) {
            return rawUrl;
          }
          if (rawUrl is List && rawUrl.isNotEmpty) {
            return rawUrl.first.toString();
          }
        }
      }
    } catch (_) {}

    // 回退到通用 /song/url
    try {
      final result = await apiClient.getSongUrlWithFallback(
        song.id,
        quality: quality ?? _audioQuality.value,
        albumId: song.albumId,
        albumAudioId: song.albumAudioId,
      );
      if (result != null && result.url.isNotEmpty) {
        if (updateActualQuality) _actualPlayingQuality = result.quality;
        return result.url;
      }
    } catch (_) {}
    return null;
  }

  /// 云盘封面内嵌在音频文件中（API 不返回封面 URL），播放后异步提取。
  ///
  /// 本地持久化封面提取扩展点：默认无实现（保持调用方兼容）。
  Future<void> _extractCloudArtwork(Song song, String audioUrl) async {
    try {
      // 单曲偏好「使用在线封面」且命中匹配记忆时：直接用在线封面，
      // 跳过内嵌封面提取（与本地歌曲 preferOnlineCover 行为一致）。
      final info = matchInfoForSong(song);
      final onlineUri =
          (info != null &&
              info.isMatched &&
              info.preferOnlineCover &&
              (info.artworkUri ?? '').isNotEmpty)
          ? info.artworkUri
          : null;
      final String? path;
      if (onlineUri != null) {
        path = onlineUri;
      } else {
        final extract = PlayerProvider.extractEmbeddedArtwork;
        path = extract != null ? await extract(song.id, audioUrl) : null;
      }
      if (path == null) return;
      // 回填封面路径（file://），并同步通知栏/UI
      final updated = song.copyWith(artworkUri: path);
      final idx = _playlist.indexWhere((s) => s.id == song.id);
      if (idx >= 0) _playlist[idx] = updated;
      if (_currentSong?.id == song.id) {
        _currentSong = updated;
        _updateNotification();
      }
      notifyListeners();
    } catch (_) {
      // 提取失败静默，保持无封面
    }
  }

  /// 预取云盘列表后续歌曲 URL（对齐 _prefetchNextSongs）
  void _prefetchCloudSongs(int startIndex) {
    final prefetchCount = 3;
    for (
      int i = startIndex + 1;
      i < _playlist.length && i <= startIndex + prefetchCount;
      i++
    ) {
      final song = _playlist[i];
      if (song.isOnline && song.url == null) {
        unawaited(
          _prefetchPlaylistSong(
            song,
            queueRevision: _queueRevision,
            cloud: true,
          ),
        );
      }
    }
  }

  /// 是否满足 MV 音频兜底的前置条件（纯判定，无副作用，供错误闸门复用）。
  ///
  /// 条件：功能已开启；是曲库在线歌曲（非云盘/听书/远程存储）；有
  /// albumAudioId；本次播放请求未尝试过；当前不在播放 MV 兜底音轨。
  bool _canAttemptMvAudioFallback(Song? song, int? request) {
    if (!_mvAudioFallbackEnabled) return false;
    if (song == null || !song.isOnline) return false;
    if (song.remoteType != SongRemoteType.none) return false;
    if (song.isCloud || song.isLongAudio) return false;
    if ((song.albumAudioId ?? '').trim().isEmpty) return false;
    final req = request ?? _diagnosticPlaybackRequest;
    if (req == null) return false;
    if (_mvFallbackAttemptedRequest == req) return false;
    if (_isPlayingMvAudio) return false;
    return true;
  }

  /// 尝试用曲库 MV 音轨兜底当前歌曲（对齐 EchoMusic tryMvAudioFallback）。
  ///
  /// 返回 true 表示已接管播放 —— 调用方不得再置失败态。
  /// MV 音轨从头播放（position 0），且不改写 [Song.url]（与原曲播放地址解耦，
  /// 不污染后续解析/队列身份/历史记录）。
  Future<bool> _tryMvAudioFallback(
    Song? song, {
    int? request,
    bool fadeInOnPlay = false,
  }) async {
    final req = request ?? _diagnosticPlaybackRequest;
    if (req == null || !_canAttemptMvAudioFallback(song, req)) return false;
    final target = song!;
    _mvFallbackAttemptedRequest = req;
    _mvAudioFallbackFailureReason = '';
    bool isCurrent() =>
        _isPlaybackRequestCurrent(req) && _currentSong?.id == target.id;
    if (!isCurrent()) return false;
    _logPlaybackEvent(
      'mv.fallback.begin',
      request: req,
      song: target,
      entry: 'mv_fallback',
      outcome: 'resolving',
      details: <String, Object?>{'albumAudioId': target.albumAudioId},
    );
    List<String> urls;
    try {
      urls = await KugouApiClient().resolveMvAudioUrls(
        (target.albumAudioId ?? '').trim(),
      );
    } catch (e) {
      _mvAudioFallbackFailureReason = '曲库 MV 查询异常';
      _logPlaybackEvent(
        'mv.fallback.failed',
        request: req,
        song: target,
        entry: 'mv_fallback',
        outcome: 'exception',
        error: e,
      );
      return false;
    }
    if (!isCurrent() || urls.isEmpty) {
      _mvAudioFallbackFailureReason = '未找到可用曲库 MV';
      _logPlaybackEvent(
        'mv.fallback.failed',
        request: req,
        song: target,
        entry: 'mv_fallback',
        outcome: 'unavailable',
        details: <String, Object?>{'reason': _mvAudioFallbackFailureReason},
      );
      return false;
    }
    _isPlayingMvAudio = true;
    _clearResolveError();
    for (final url in urls) {
      if (!isCurrent()) return false;
      final ok = await _setUrlAndPlay(
        url,
        seekTo: Duration.zero,
        playAfter: true,
        playbackRequest: req,
        fadeInOnPlay: fadeInOnPlay,
      );
      if (ok && isCurrent()) {
        _updatePosition(Duration.zero);
        notifyListeners();
        _logPlaybackEvent(
          'mv.fallback.playing',
          request: req,
          song: target,
          entry: 'mv_fallback',
          outcome: 'playing',
        );
        return true;
      }
      if (!isCurrent()) return false;
    }
    _isPlayingMvAudio = false;
    _mvAudioFallbackFailureReason = 'MV 音频片源均无法播放';
    _logPlaybackEvent(
      'mv.fallback.failed',
      request: req,
      song: target,
      entry: 'mv_fallback',
      outcome: 'all_candidates_failed',
      details: <String, Object?>{'reason': _mvAudioFallbackFailureReason},
    );
    // 兜底彻底失败：在这里统一收口为既有失败态（调用方可能已提前 return）。
    if (isCurrent() && !_isDisposed) {
      _isPlaying = false;
      _isResolvingUrl = false;
      // 在线歌曲的网络/API 类失败交自愈会话（静默自动重试）；确定性失败
      // （含无可用 MV 音轨）维持常驻错误条。
      _failResolution(_currentSong, '播放失败，请重试');
      notifyListeners();
      try {
        _updateNotification();
      } catch (_) {}
    }
    return false;
  }

  /// 取走属于 [songId] 的待落地 seek（一次性消费）。
  ///
  /// 歌曲不匹配时不清空（换歌时的清理由 [_setUrlAndPlay] 开头负责）。
  Duration? _takePendingSeekFor(String? songId) {
    final pending = _pendingSeek;
    if (pending == null || _pendingSeekSongId != songId) return null;
    _pendingSeek = null;
    _pendingSeekSongId = null;
    return pending;
  }

  /// 设置音频源并等待就绪后播放。
  ///
  /// 不直接使用 [playerStateStream.firstWhere] 等待 ready 状态,因为
  /// `setUrl` 期间可能已经发出过 ready 事件,而 broadcast stream 的
  /// `firstWhere` 只能捕获订阅之后的事件,会一直等不到下一次 ready,
  /// 直到超时才走到 play(),表现为"暂停"。
  /// 这里采用轮询同步状态 [AudioPlayer.playerState] 的方式,避免漏掉。
  Future<bool> _setUrlAndPlay(
    String url, {
    Duration? seekTo,
    bool playAfter = true,
    int? playbackRequest,
    bool fadeInOnPlay = false,
  }) async {
    final request = playbackRequest ?? _issuePlaybackRequest();
    final song = _currentSong;
    if (_audioService == null) {
      _logPlaybackEvent(
        'load.end',
        request: request,
        song: song,
        outcome: 'engine_unavailable',
      );
      return false;
    }
    if (!_isPlaybackRequestCurrent(request)) return false;
    // 上一首歌遗留的待落地 seek 不得套到新歌上。
    if (_pendingSeekSongId != null && _pendingSeekSongId != song?.id) {
      _pendingSeek = null;
      _pendingSeekSongId = null;
    }
    final loadTimer = Stopwatch()..start();
    _playbackProgressGate.begin(request, baseline: seekTo ?? Duration.zero);
    // 伴唱是按歌匹配的：换了歌就换伴奏（或没有伴奏），必须退出旧伴唱会话。
    // 同一首歌的音质切换 id 不变，伴唱继续有效（伴奏音质独立，不受影响）。
    final accompanySongId = _accompanySongId;
    if (accompanySongId != null && song?.id != accompanySongId) {
      await _exitAccompanySilently();
    }
    // 记录本次加载新源时间，防护 Windows 误报 completed 导致的自动切歌
    _lastUrlLoadStarted = DateTime.now();
    // 加载新源：重置 CDN 限速速率检测采样基线
    _rateCheckPos = Duration.zero;
    _rateCheckTime = DateTime.now();
    _rateCheckSeenPlay = false;
    // 换源回退抑制：setUrl 之后播放器位置会从 0 重新计数，直到下面 seek 落地。
    // 这段窗口里发布 0 会让进度条闪回 0:00、歌词滚回开头（见 [_updatePosition]）。
    // 有明确 seek 目标时开启闸门，装载全程丢弃小于目标的采样，seek 后回填目标值。
    final bool gateRewind = seekTo != null && seekTo > Duration.zero;
    if (gateRewind) _positionRewindGate.arm(seekTo);
    // 同步 seek 目标缓存：本次装载带定位则以 seekTo 为准；从头装载则清掉
    // 旧值，防止上次播放遗留的 seek 目标在后续换源恢复时把进度拉回。
    if (seekTo != null && seekTo > Duration.zero) {
      _lastSeekTarget = seekTo;
      _lastSeekTargetSongId = song?.id;
    } else {
      _lastSeekTarget = Duration.zero;
      _lastSeekTargetSongId = null;
    }
    // 换源后同样落到歌曲中段，需要缓冲；跳过速率判定避免把首次缓冲误判为限速
    _armRateCheckGrace(seekTo);
    try {
      // 音量均衡：把当前歌曲的响度元数据带给播放器（无响度则旁路为 0 dB）。
      //
      // 定位一律走 initialPosition（平台层 prepare 阶段一次性生效）：
      // 原先的「setUrl 后轮询等 ready 再 seek」有致命窗口——超时 10s 仍停在
      // `ProcessingState.loading` 时，那段 seek 会被 just_audio 静默丢弃
      // （见铁律 18），用户感知就是「进房有概率从头播，暂停再播放才对上」。
      // MD3Music fork（vivo 原子随身听/锁屏第二首起信息消失修复）：给 setUrl 带上
      // 当前歌曲元数据 tag。无 tag 时新 MediaItem 元数据全空，切歌过渡瞬间 media3
      // 会话发布「无标题无身份」元数据，vivo hook 因 title 为空补不了身份 →
      // 原子随身听/锁屏清空卡片。刻意不带 id：framework MEDIA_ID 须保持空串由
      // hook 补 title|artist 身份，与 lrc_change extras 的 meidia_id 匹配口径
      // 一致（实测数字 ID 不匹配，见 pushVivoAtomicExtras 注释）。
      // v69：另带 songKey（= Song.id）作「当前 item 属于哪首歌」的身份锚点——fork 的
      // 身份校验据此拒绝旧歌兜底封面注入（injectCover）砸到新歌 item 上；mediaId 仍
      // 保持空串（vivo framework MEDIA_ID 约定不变），songKey 走独立键、不进 mediaId。
      final mediaTag = song == null
          ? null
          : {
              'title': song.displayName,
              'artist': song.artist,
              'album': song.album,
              'artUri': song.isOnline && song.artworkUri != null
                  ? song.artworkUri
                  : null,
              'songKey': song.id,
            };
      // 硬解时机：换源本来就要重跑 sink.configure（Media3 必然重建 AudioSink），
      // 是恢复被挂起的硬解输出的零成本时机 —— 装载新源前先把挂起的决策冲刷下去。
      await AudioOffloadService.instance.beforeSourceLoad();
      if (!_isPlaybackRequestCurrent(request)) return false;
      final loaded = await _runAudioSourceLoad(
        () => _audioService!.setUrl(
          url,
          loudnessLufs: _currentSong?.loudnessLufs,
          loudnessPeakDb: _currentSong?.loudnessPeakDb,
          initialPosition: seekTo,
          tag: mediaTag,
        ),
        request: request,
        song: song,
      );
      if (!loaded) {
        await _reassertUserPauseAfterCanceledLoad(request);
        return false;
      }
      if (!_isPlaybackRequestCurrent(request)) return false;
      _completionReadyRequest = request;
      // 装载窗口内的 seek 被 fork 丢弃（且清掉了在途 initialPosition），这里用记账
      // 的落点覆盖回填：优先 pending（用户最新意图），否则退回本次装载的 seekTo。
      final pendingSeek = _takePendingSeekFor(song?.id);
      if (pendingSeek != null) {
        _positionRewindGate.disarm();
        // 快照同步到 pending：CDN 看门狗续播 / 后续 resume 的重载定位都以它为准。
        _lastSeekTarget = pendingSeek;
        _lastSeekTargetSongId = song?.id;
        try {
          await _audioService!.seek(pendingSeek);
        } catch (_) {}
        if (!_isPlaybackRequestCurrent(request)) return false;
        _updatePosition(pendingSeek);
      } else if (gateRewind) {
        // 闸门关闭 + 立即回填目标位置：UI 不等下一帧采样即可回到正确进度
        _positionRewindGate.disarm();
        _updatePosition(seekTo);
      }
      if (playAfter) {
        if (!_isPlaybackRequestCurrent(request)) return false;
        if (fadeInOnPlay) {
          // 冷启动恢复/completed 重播/装载被取消/idle 的 resume 重载淡入：
          // setUrl 尾部 _applyNormalizationGainActive 已写入新歌响度状态（保护窗口内
          // 不会改音量），这里按新歌有效目标压到淡入起点，避免起播瞬间满音量。
          try {
            await _audioService!.player.setVolume(
              _resumeFadeStartVolume(_originalTrackVolume),
            );
          } catch (_) {}
          if (!_isPlaybackRequestCurrent(request)) return false;
        }
        _logPlaybackEvent(
          'play.command.sent',
          request: request,
          song: song,
          outcome: 'play',
        );
        await _audioService.playCommand(
          onError: (error, stackTrace) {
            if (!_isPlaybackRequestCurrent(request)) return;
            _logPlaybackEvent(
              'play.command.error',
              request: request,
              song: song,
              outcome: 'failed',
              error: error,
              retryable: false,
            );
            // play future 报错：先尝试曲库 MV 音轨兜底（异步；兜底失败会自行收口）
            if (_canAttemptMvAudioFallback(song, request)) {
              unawaited(_tryMvAudioFallback(song, request: request));
              return;
            }
            _failResolution(song, _resolveErrorText(song));
            _isPlaying = false;
            notifyListeners();
          },
        );
        _logPlaybackEvent(
          'play.command.accepted',
          request: request,
          song: song,
          elapsed: loadTimer.elapsed,
          outcome: 'accepted',
        );
      }
      return true;
    } catch (error) {
      _logPlaybackEvent(
        'play.command.failure',
        request: request,
        song: song,
        elapsed: loadTimer.elapsed,
        outcome: 'exception',
        error: error,
        retryable: false,
      );
      if (_isPlaybackRequestCurrent(request) && !_isDisposed) {
        // setUrl/setAudioSource异常不一定伴随有效的runtime error事件（装载中
        // 的事件会被错误闸门忽略）。在公共装载边界统一收敛为可重试状态，
        // 保留当前歌曲和队列位置，不把插件异常或签名地址暴露给UI。
        _completionReadyRequest = null;
        _isPlaying = false;
        _isResolvingUrl = false;
        _playbackNotReady = false;
        // 网络类失败由自愈会话接管（自动重试 / toast），不投放红色错误条。
        _failResolution(song, '播放失败，请重试');
        notifyListeners();
        try {
          _updateNotification();
        } catch (_) {}
      }
      return false;
    } finally {
      // 装载结束（含异常）一定释放闸门，防止位置被永久抑制；
      // 若已在上面的 seek 分支释放则此处为幂等空操作。
      // 旧请求不能关闭新请求刚开启的闸门。
      if (_isPlaybackRequestCurrent(request)) {
        _positionRewindGate.disarm();
      }
    }
  }

  /// setAudioSource 可能在旧音源仍处于播放意图时开始。用户暂停若发生在原生
  /// prepare 期间，平台仍可能在 prepare 收尾时恢复旧的 playWhenReady；原请求
  /// 虽已被代次门拒绝继续调用 play()，仍需在迟到装载完成后再确认一次暂停。
  Future<void> _reassertUserPauseAfterCanceledLoad(int request) async {
    if (_isPlaybackRequestCurrent(request) ||
        _lastRequestCancellationSource !=
            _PlaybackRequestCancellationSource.userPause ||
        _diagnosticPlaybackRequest != null ||
        _isDisposed) {
      return;
    }
    try {
      await _audioService?.pause();
    } catch (_) {}
    if (!_isDisposed &&
        _lastRequestCancellationSource ==
            _PlaybackRequestCancellationSource.userPause &&
        _diagnosticPlaybackRequest == null) {
      _isPlaying = false;
      notifyListeners();
      try {
        _updateNotification();
      } catch (_) {}
    }
  }

  // 淡入淡出竞态 token：每次新的 fade 操作自增，旧 fade 循环检测到过期则中止
  int _fadeToken = 0;

  /// 更新暂停淡出标记并通知监听者（仅状态变化时）。
  void _setPauseFadingOut(bool active) {
    if (_isPauseFadingOut == active) return;
    _isPauseFadingOut = active;
    if (!_isDisposed) notifyListeners();
  }

  // 恢复淡入（普通暂停恢复 / 重载恢复）保护代次：任何新播放请求自增，
  // 旧淡入取消后不得清掉新淡入建立的音量保护。
  int _resumeFadeGuardToken = 0;
  // 是否处于恢复淡入窗口（装载/起播/斜坡期间保护播放器低音量不被写满）。
  bool _resumeFadeGuardActive = false;
  // AudioService 返回的保护代次；结束保护时必须原样传回，旧代次无法解除新保护。
  int? _resumeFadeGuardServiceToken;
  int _seekSessionGeneration = 0;
  int _seekPlaybackIntentGeneration = 0;
  int _seekSessionIntentGeneration = 0;
  bool _seekSessionWasPlaying = false;
  Future<void> _seekPauseFuture = Future<void>.value();

  Future<void> pause({bool notifyRoom = true}) async {
    // 用户主动暂停：置 [_userPaused] 闩锁，且必须在任何 await 之前完成——
    // 暂停淡出的 500ms 窗口内到达的自动恢复请求也要被挡住。
    _userPaused = true;
    _logPlaybackEvent(
      'action.pause',
      request: _diagnosticPlaybackRequest,
      song: _currentSong,
      outcome: 'user_intent',
    );
    // 乐观同步本地播放态：_isPlaying 只靠 playingStream 更新时，平台事件
    // 偶发迟到/丢失会让 Dart 侧状态与实际脱节（实测「音乐在响但 isPlaying
    // 停留 false」→ 一起听 decideSync 永远判不中漂移纠偏分支）。用户意图
    // 优先，后续平台事件到达时再以真实值覆盖。
    _isPlaying = false;
    notifyListeners();
    // 乐观推送通知/小部件：playingStream 平台事件偶发迟到/丢失（见上注释），
    // 桌面小部件的暂停图标只认这条推送——必须随用户意图立即下发；
    // 平台事件到达时会再推真实值（幂等）。
    try {
      _updateNotification();
    } catch (_) {}
    // 用户主动暂停同时取消正在解析/等待 ready 的旧请求，避免它稍后又调用 play。
    final pauseGeneration = _invalidatePlaybackRequest(
      source: _PlaybackRequestCancellationSource.userPause,
    );
    // 取消正在进行的淡入
    final fadeToken = ++_fadeToken;
    _clearResumeFadeGuard();
    // 交叉淡化进行中被暂停：先收掉正在淡出的那一路，否则下面的暂停淡出
    // 只作用于活动播放器，旧歌会继续响。
    // keepVolume：本方法后面一定会走到 pause，恢复音量只会让淡入中的新歌
    // 先"音量升上去"再停 —— 真机实测 t=0.54 处 incoming 0.72 → 1.00，
    // 正是用户报的「点暂停时音量突然变大」。
    _audioService?.abortCrossfade(keepVolume: true);
    _resetCrossfadePrepared();
    final fadeEnabled = await SettingsRepository().getPauseFadeEnabled();
    if (!_playbackRequestGate.isCurrent(pauseGeneration) || _isDisposed) return;
    if (fadeEnabled && _audioService != null) {
      // 淡出斜坡期间音频仍在出声：置标记让逐字歌词继续用平滑帧时钟推进，
      // 而不是提前冻结后等 5Hz 位置硬跳；斜坡结束/被抢占时在 finally 清除。
      _setPauseFadingOut(true);
      try {
        // 捕获播放器实例，不在循环里重新读 `player`。
        // `player` 返回的是「当前活动播放器」，交叉淡化会在半途换掉它；
        // 每次迭代重新取会把递减音量写到刚淡入的新歌上，收尾的
        // setVolume(_volume) 再把它猛拉回正常音量——表现正是
        // 「下一首不渐强反而减弱，到点后音量突然恢复」。
        final target = _audioService!.player;
        // 从播放器实际当前音量开始淡出（避免淡入未完成时音量跳变）
        final currentVol = target.volume;
        const steps = 10;
        const stepMs = 50; // 10步 x 50ms = 500ms
        // 淡出循环加 try-catch：若中途被切歌/清列表等竞态打断抛异常，
        // 仍要确保最终 pause 执行，否则播放器继续播放、playingStream 不发
        // false，WakeLock 无法释放（暂停后功耗降不下来）
        try {
          for (int i = steps - 1; i >= 0; i--) {
            // 被更新的 fade / 切歌抢占就停手，别再动音量
            if (fadeToken != _fadeToken ||
                !_playbackRequestGate.isCurrent(pauseGeneration)) {
              break;
            }
            target.setVolume(currentVol * i / steps);
            await Future.delayed(const Duration(milliseconds: stepMs));
          }
        } catch (_) {}
        if (!_playbackRequestGate.isCurrent(pauseGeneration) || _isDisposed) {
          if (fadeToken == _fadeToken) target.setVolume(_originalTrackVolume);
          return;
        }
        await _audioService?.pause();
        if (!_playbackRequestGate.isCurrent(pauseGeneration) || _isDisposed) {
          await _restoreLatestPlaybackAfterStalePause();
          return;
        }
        // 恢复音量设置（下次播放时使用）
        // 取证：暂停淡出收尾会直接把音量拉回 _volume。若它发生在交叉淡化期间
        // （未被 _fadeToken 拦住），听感正是「音量突然变大」。
        // ignore: avoid_print
        print(
          '[VolAudit] 暂停淡出收尾 tokenOk=${fadeToken == _fadeToken} '
          '目标=${_originalTrackVolume.toStringAsFixed(3)} '
          '播放器当前=${target.volume.toStringAsFixed(3)}',
        );
        if (fadeToken == _fadeToken) target.setVolume(_originalTrackVolume);
      } finally {
        _setPauseFadingOut(false);
      }
    } else {
      if (!_playbackRequestGate.isCurrent(pauseGeneration) || _isDisposed) {
        return;
      }
      await _audioService?.pause();
      if (!_playbackRequestGate.isCurrent(pauseGeneration) || _isDisposed) {
        await _restoreLatestPlaybackAfterStalePause();
        return;
      }
    }
    _saveState();
    // 用户主动暂停：通告房间（房主上报、成员标记本机暂停）。
    // notifyRoom=false 供房间纠偏内部通道使用（纠偏不是用户意图，且不能
    // 依赖抑制窗口——它会吞掉纠偏在途时用户真实的暂停/恢复通告）。
    if (notifyRoom) {
      _notifyPlaybackStateToRoom(false);
    }
  }

  Future<void> _restoreLatestPlaybackAfterStalePause() async {
    final request = _diagnosticPlaybackRequest;
    if (_isDisposed ||
        !_isPlaying ||
        request == null ||
        !_isPlaybackRequestCurrent(request) ||
        _completionReadyRequest != request) {
      return;
    }
    try {
      await _audioService?.playCommand();
    } catch (error) {
      if (!_isPlaybackRequestCurrent(request)) return;
      _isPlaying = false;
      _failResolution(_currentSong, _resolveErrorText(_currentSong));
      _logPlaybackEvent(
        'play.command.error',
        request: request,
        song: _currentSong,
        outcome: 'failed',
        error: error,
        retryable: false,
      );
      notifyListeners();
    }
  }

  /// 拖动进度条时直接暂停（无淡入淡出），避免拖动期间音量渐变影响体验。
  ///
  /// 不触发 [onPlaybackStateChangedByUser]：这是拖动过程中的临时静音，
  /// 不是用户的播放态意图，上报会让房间与成员端抖动。
  Future<void> pauseForSeek() {
    _invalidatePlaybackRequest(
      source: _PlaybackRequestCancellationSource.seekGesturePause,
    );
    _fadeToken++;
    _clearResumeFadeGuard();
    _audioService?.abortCrossfade();
    _resetCrossfadePrepared();
    _seekPauseFuture = _audioService?.pause() ?? Future<void>.value();
    return _seekPauseFuture;
  }

  /// 开始一次拖动事务。暂停与后续seek共用同一代次，确保先暂停再定位。
  int beginSeekSession({required bool wasPlaying}) {
    _seekSessionWasPlaying = wasPlaying;
    if (wasPlaying) {
      unawaited(pauseForSeek());
    } else {
      _seekPauseFuture = Future<void>.value();
    }
    _seekSessionIntentGeneration = _seekPlaybackIntentGeneration;
    return ++_seekSessionGeneration;
  }

  /// 应用拖动位置；只有期间没有新的播放/暂停意图时，才恢复拖动前的播放。
  Future<void> completeSeekSession(
    int session,
    Duration position, {
    bool forceNotify = false,
  }) async {
    await _seekPauseFuture;
    if (session != _seekSessionGeneration) return;
    await seek(position, forceNotify: forceNotify);
    if (session != _seekSessionGeneration ||
        _seekSessionIntentGeneration != _seekPlaybackIntentGeneration ||
        !_seekSessionWasPlaying) {
      return;
    }
    await resume();
  }

  /// 重试当前歌曲而不改变队列、索引或跳过到下一首。
  /// 在线歌曲丢弃可能过期的地址；本地歌曲沿用原文件标识重新装载。
  Future<void> retryCurrentPlayback() async {
    if (_isDisposed || _manualRetryRequest != null || _isResolvingUrl) return;
    final index = _currentIndex;
    if (index < 0 || index >= _playlist.length) return;

    final request = _issuePlaybackRequest();
    _manualRetryRequest = request;
    _retryFailedFlight.invalidate(releaseInFlight: true);
    _stopRetryFailedTimer();
    _resetAbnormalRetry();
    final previousSong = _playlist[index];
    if (previousSong.isOnline) {
      PlayerProvider.onPlaybackSourceStopped?.call(previousSong.id);
      _prefetchedUrlQuality.remove(previousSong.id);
      _currentSong = previousSong.copyWith(clearUrl: true);
      _playlist[index] = _currentSong!;
    }
    _failedRecoveryBudget.reset(previousSong.id);
    _clearResolveError();
    _isPlaying = true;
    notifyListeners();
    try {
      _updateNotification();
    } catch (_) {}

    var succeeded = false;
    try {
      final result = await _resolveAndPlayCurrentSong(
        seekTo: _position,
        playbackRequest: request,
      );
      if (!_isPlaybackRequestCurrent(request) || _isDisposed) return;
      succeeded = result.succeeded;
      if (!succeeded) {
        _isPlaying = false;
        // 手动重试失败同样按网络类别分流：网络类转自愈会话，其余照旧提示。
        _failResolution(_currentSong, _resolveErrorText(_currentSong));
      }
      _saveState();
      _updateNotification();
      if (succeeded) _notifyPlaybackStateToRoom(true);
    } catch (error) {
      if (_isPlaybackRequestCurrent(request) && !_isDisposed) {
        _logPlaybackEvent(
          'recovery.manual.failed',
          request: request,
          song: _currentSong,
          outcome: 'exception',
          error: error,
          retryable: true,
        );
        _isPlaying = false;
        _failResolution(_currentSong, _resolveErrorText(_currentSong));
        _updateNotification();
      }
    } finally {
      if (_manualRetryRequest == request) {
        _manualRetryRequest = null;
        if (!_isDisposed) notifyListeners();
      }
    }
  }

  /// 内部自动恢复统一入口（焦点 GAIN / 通话挂断 / 后台失败重试等非用户触发
  /// 的恢复请求，见 `AudioService.autoResumeRequest`）。
  ///
  /// 闸门：当前处于用户主动暂停（[_userPaused]）时一律拒绝并留痕
  /// （`resume.blocked`），不再调用 [resume]；否则复用 [resume] 的暂停淡入
  /// 路径起播。用户显式播放（UI / 通知栏 / 媒体键 / 耳机）走各自的回调直达
  /// [resume] / 点播入口，不受该闸门限制。
  Future<void> handleAutoResumeRequest() async {
    if (_isDisposed) return;
    if (_userPaused) {
      _logPlaybackEvent(
        'resume.blocked',
        request: _diagnosticPlaybackRequest,
        song: _currentSong,
        outcome: 'user_paused',
        source: 'auto_resume',
      );
      debugPrint('[Playback] resume.blocked：用户主动暂停仍生效，拒绝自动恢复');
      return;
    }
    await resume();
  }

  Future<void> resume({bool notifyRoom = true}) async {
    final song = _currentSong;
    // 恢复播放只在「源确实不可用」时重载：
    // 1) 地址解析在途；2) 在线歌没有 URL（冷启动恢复时登录态/本地服务器尚未就绪，
    //    解析会被静默跳过，play() 作用在空源上什么都不发生）；
    // 3) 上次装载被暂停/拖条抢占而作废；4) 平台 idle（没有可用源）；
    // 5) 已播完 completed（点播放按用户预期从头重播）。
    //
    // 刻意不再用 `_playbackNotReady`：该口径含 buffering/loading，拖动松手后的
    // 再缓冲、冷启动恢复的装载窗口都会被误判成「源没装载」→ 走不带定位的 setUrl
    // 全量重载，平台位置回到 0（本期 bug 的根因）。这些状态改由下方 playCommand
    // 让平台从当前位置继续。
    final bool sourceLoadCanceled = _sourceLoadCanceled;
    final bool sourceCompleted =
        _processingState == just_audio.ProcessingState.completed;
    // 没有当前歌时重载没有意义（旧行为是直接把播放意图下发给平台），
    // 因此 idle/completed/canceled 只对有歌的场景生效。
    final needsReload =
        _isResolvingUrl ||
        (song != null && song.isOnline && (song.url?.isEmpty ?? true)) ||
        (song != null &&
            (sourceLoadCanceled ||
                _processingState == just_audio.ProcessingState.idle ||
                sourceCompleted));
    final progressBaseline = _lastPlatformPosition;
    final playbackRequest = _issuePlaybackRequest();
    final reloadFadeToken = _resumeFadeGuardToken;
    _playbackProgressGate.begin(playbackRequest, baseline: progressBaseline);
    _logPlaybackEvent(
      'action.resume',
      request: playbackRequest,
      song: _currentSong,
      outcome: 'user_intent',
    );
    if (Platform.isWindows &&
        song != null &&
        !song.isOnline &&
        await _removeMissingLocalSong(song, playbackRequest, playAfter: true)) {
      return;
    }
    if (!_isPlaybackRequestCurrent(playbackRequest)) return;
    // 乐观同步本地播放态（同 pause() 处注释）：play() 已下发即视为播放中，
    // 不等平台事件。否则一起听恢复跟随的漂移纠偏分支永远判不中。
    _isPlaying = true;
    notifyListeners();
    // 乐观推送通知/小部件（同 pause() 处注释）：平台事件迟到/丢失时，
    // 播放图标也要随用户意图立即翻转；平台事件到达时再推真实值（幂等）。
    try {
      _updateNotification();
    } catch (_) {}
    if (needsReload) {
      // 重载必须带定位：否则 setUrl 的 initialPosition 为 null，平台从 0 起播。
      // 恢复点一律以暂停时的实际位置为准：[_lastSeekTarget] 只在用户 seek 时写入，
      // 播放推进不会更新它；把它排在前面会让「seek 到 Q → 播了 Δ → 暂停 → 恢复」
      // 被拽回 Q。它仅在位置不可信（UI 位置仍为 0，如装载未完成）时兜底。
      // completed 例外——播完点播放要按用户预期从头开始。
      final Duration? reloadSeekTo;
      if (sourceCompleted) {
        reloadSeekTo = null;
      } else if (_position > Duration.zero) {
        reloadSeekTo = _position;
      } else if (_lastSeekTarget > Duration.zero &&
          _lastSeekTargetSongId == song?.id) {
        reloadSeekTo = _lastSeekTarget;
      } else {
        reloadSeekTo = null;
      }
      // 装载窗口里记下的 seek 落点是「当时的意图」，已被后来的播放推进越过；
      // 重载既然以暂停位置为锚，就不能再在 [_setUrlAndPlay] 里把它二次落地。
      _pendingSeek = null;
      _pendingSeekSongId = null;
      // 重载路径（冷启动恢复还没装载好 / completed 重播 / 上次装载被取消 /
      // idle）此前直接满音量起播，绕过了下方暂停淡入的 0.01 起步与 500ms 斜坡。
      // 这里在同一开关下按相同轨迹淡入；交叉淡化进行中不抢 setVolume 通道。
      final fadeEnabled = await SettingsRepository().getPauseFadeEnabled();
      if (!_isPlaybackRequestCurrent(playbackRequest) || _isDisposed) return;
      final fadeReload =
          fadeEnabled &&
          _audioService != null &&
          !_crossfadeStarting &&
          _audioService?.isCrossfading != true;
      int? fadeToken;
      if (fadeReload) {
        // 与正常恢复一致：先同步清中断/通话/duck 标记并取消在途 duck 斜坡；
        // 打开音量保护，阻止 setUrl 收尾/晚到响度在装载与斜坡期间写满音量。
        _audioService!.prepareUserResumeFade();
        _beginResumeFadeGuard();
        fadeToken = ++_fadeToken;
      }
      final result = await _resolveAndPlayCurrentSong(
        seekTo: reloadSeekTo,
        playbackRequest: playbackRequest,
        fadeInOnPlay: fadeReload,
      );
      if (fadeReload) {
        // 解析失败/被抢占时先解除保护，再按需还原低音量；成功则保持保护到
        // 斜坡结束（避免 AutoMix 实测响度等路径在斜坡窗口内把音量写回满值）。
        // 带代次清理：旧重载收尾不能误清新重载已建立的保护。
        if (!result.succeeded ||
            !_isPlaybackRequestCurrent(playbackRequest) ||
            _isDisposed) {
          _clearResumeFadeGuard(reloadToken: reloadFadeToken);
        }
      }
      if (!_isPlaybackRequestCurrent(playbackRequest) || _isDisposed) {
        if (fadeReload &&
            fadeToken != null &&
            fadeToken == _fadeToken &&
            reloadFadeToken == _resumeFadeGuardToken) {
          await _restoreReloadFadeVolume();
        }
        return;
      }
      if (!result.succeeded) {
        if (fadeReload &&
            fadeToken != null &&
            fadeToken == _fadeToken &&
            reloadFadeToken == _resumeFadeGuardToken) {
          await _restoreReloadFadeVolume();
        }
        if (!_isPlaybackRequestCurrent(playbackRequest) || _isDisposed) return;
        _isPlaying = false;
        // 网络/API 类失败同样转自愈会话（恢复播放被中断时静默重试）。
        _failResolution(_currentSong, _resolveErrorText(_currentSong));
        notifyListeners();
        _updateNotification();
      } else if (fadeReload && fadeToken != null) {
        await _runResumeFadeInRamp(
          target: _audioService!.player,
          token: fadeToken,
          playbackRequest: playbackRequest,
          resolveTargetVolume: () =>
              (_audioService!.activePlaybackVolumeTarget as num).toDouble(),
          label: '重载淡入收尾',
        );
        _clearResumeFadeGuard(reloadToken: reloadFadeToken);
        if (!_isPlaybackRequestCurrent(playbackRequest) || _isDisposed) {
          if (fadeToken == _fadeToken &&
              reloadFadeToken == _resumeFadeGuardToken) {
            await _restoreReloadFadeVolume();
          }
          return;
        }
      }
      _saveState();
      if (notifyRoom && result.succeeded) {
        _notifyPlaybackStateToRoom(true);
      }
      return;
    }
    // 交叉淡化进行中：不跑淡入循环，直接 play（已在播时是 no-op）。
    // 淡入循环会以 50ms 步进与淡化斜坡抢 setVolume 通道：交叉点前写旧歌
    // 会让渐出的旧歌音量回升，交叉点后写捕获的旧实例会把刚淡入的新歌
    // 压回低位——听感正是"渐出渐入反过来"。pause() 已先 abortCrossfade，
    // 此处斜坡仍在跑，守卫必须为只读（不能 abort，否则淡化被取消）。
    if (_crossfadeStarting || _audioService?.isCrossfading == true) {
      // ignore: avoid_print
      print('[Fade] resume 跳过淡入：淡化进行中');
      if (!_isPlaybackRequestCurrent(playbackRequest)) return;
      await _audioService?.playCommand();
      if (!_isPlaybackRequestCurrent(playbackRequest)) return;
      _completionReadyRequest = playbackRequest;
      _saveState();
      if (notifyRoom) {
        _notifyPlaybackStateToRoom(true);
      }
      return;
    }
    final fadeEnabled = await SettingsRepository().getPauseFadeEnabled();
    if (!_isPlaybackRequestCurrent(playbackRequest) || _isDisposed) return;
    if (fadeEnabled && _audioService != null) {
      // v3 修复：先同步清中断/通话/duck 标记并取消在途 duck 斜坡，再读目标音量。
      // 否则：1) focusDuckFactor 仍为 0.5 时淡入终点只有半音量；2) 随后
      // playCommand() 的 _clearInterruptionFlags 会启动 150ms 还原斜坡把刚设的
      // 0.01 拉回满值，听感「恢复播放没有淡入」。
      _audioService!.prepareUserResumeFade();
      // 恢复淡入期间禁止异步响度路径把音量写回正常值，避免打断 0.01 → 目标斜坡。
      _beginResumeFadeGuard();
      // 伴唱/duck/音量均衡衰减统一由 AudioService 计算，上层不再自行拼公式。
      final targetVolume = _originalTrackVolume;
      final startVolume = _resumeFadeStartVolume(targetVolume);
      final token = ++_fadeToken;
      // 同 pause()：捕获实例，避免循环中途活动播放器被交叉淡化换掉
      final target = _audioService!.player;
      try {
        // 先设置低音量再播放，避免突然出声。
        // 必须 await：just_audio 的 setVolume 内部先 await _platform 才发平台调用，
        // 若不等待，紧随其后的原生 setVolumeRamp（直接走 MethodChannel）会先到，
        // 迟到的 setVolume(0.01) 在原生 cancelVolumeRamp() 把斜坡取消，音量停在
        // 0.01 → 播放无声；Dart 本地却继续升到 1.0 → 再暂停时首步 setVolume 突然出声。
        await target.setVolume(startVolume);
        if (token != _fadeToken ||
            !_isPlaybackRequestCurrent(playbackRequest) ||
            _isDisposed) {
          return;
        }
        // 不 await play()：避免 play() 的 Future 阻塞导致淡入代码不执行
        _audioService!.playCommand();
        _completionReadyRequest = playbackRequest;
        // 淡入：逐步提升音量到目标值（与重载恢复共用同一斜坡与守卫）
        await _runResumeFadeInRamp(
          target: target,
          token: token,
          playbackRequest: playbackRequest,
          resolveTargetVolume: () =>
              (_audioService!.activePlaybackVolumeTarget as num).toDouble(),
          label: '暂停淡入收尾',
        );
      } finally {
        _clearResumeFadeGuard(reloadToken: reloadFadeToken);
      }
    } else {
      await _audioService?.playCommand();
      _completionReadyRequest = playbackRequest;
    }
    if (!_isPlaybackRequestCurrent(playbackRequest) || _isDisposed) return;
    _saveState();
    // 用户主动恢复播放：通告房间
    if (notifyRoom) {
      _notifyPlaybackStateToRoom(true);
    }
  }

  /// 恢复淡入斜坡：10 步 × 50ms 从淡入起点升到有效目标音量。
  ///
  /// 正常恢复与「resume → 重载」共用；目标通过 [resolveTargetVolume] 每次读取
  /// AudioService 的单一事实源，装载/斜坡期间才落定的响度衰减会被自动采用。
  /// 每步检查 token、请求代次与销毁态，被 pause()/新淡入/新请求/切歌抢占时立即停手。
  Future<bool> _runResumeFadeInRamp({
    required dynamic target,
    required int token,
    required int playbackRequest,
    required double Function() resolveTargetVolume,
    required String label,
  }) async {
    const steps = 10;
    const stepMs = 50; // 10步 x 50ms = 500ms
    final service = _audioService;
    var targetVolume = resolveTargetVolume();
    var nativeTargetVolume = targetVolume;
    // Android 原生斜坡：起播瞬间用 1 次平台调用交给原生 Handler 分步写
    // ExoPlayer 音量，避免 10 次 setVolume 平台往返在封面放大动画窗口抢帧；
    // 不支持的平台（Windows/Web/测试默认）仍走逐帧 Dart 写，行为与既有测试一致。
    var nativeRamp = false;
    final fromVolume = (target.volume as num).toDouble();
    if (service != null && service.supportsNativeResumeVolumeRamp == true) {
      try {
        nativeRamp =
            await service.startNativeResumeVolumeRamp(
              fromVolume: fromVolume,
              toVolume: targetVolume,
              steps: steps,
              durationMs: steps * stepMs,
            ) ==
            true;
      } catch (_) {
        nativeRamp = false;
      }
      if (nativeRamp &&
          (token != _fadeToken ||
              !_isPlaybackRequestCurrent(playbackRequest) ||
              _isDisposed)) {
        service.cancelNativeResumeVolumeRamp();
        return false;
      }
      if (nativeRamp) {
        // 原生已接管真实音量；Dart 侧仅同步可读音量供暂停/抢占读取。
        service.setResumeFadeVolumeLocal(fromVolume);
      }
    }
    var superseded = false;
    for (int i = 1; i <= steps; i++) {
      await Future.delayed(const Duration(milliseconds: stepMs));
      // 被更新的 fade / 暂停抢占：停止淡入，但**不能连房间通告一起吞掉**。
      // pause() 无论淡出是否被抢占都会走到末尾的上报，resume() 原先直接
      // return，房主的「恢复播放」在淡入被抢占时对房间不可见 → 听众永远停在
      // 暂停（上报不对称；见 RoomSession._reconcileOwnerPlaybackState）。
      if (token != _fadeToken ||
          !_isPlaybackRequestCurrent(playbackRequest) ||
          _isDisposed) {
        superseded = true;
        break;
      }
      final currentTarget = resolveTargetVolume();
      if (nativeRamp && (currentTarget - nativeTargetVolume).abs() > 1e-6) {
        // 斜坡中途响度衰减才落定（如晚到的 AutoMix 实测）：原生斜坡的
        // toVolume 已固定，取消它并回退 Dart 逐步写，避免收尾跳到新目标。
        service!.cancelNativeResumeVolumeRamp();
        nativeRamp = false;
        nativeTargetVolume = currentTarget;
      }
      targetVolume = currentTarget;
      if (nativeRamp) {
        service!.setResumeFadeVolumeLocal(targetVolume * i / steps);
      } else {
        target.setVolume(targetVolume * i / steps);
      }
    }
    final finalTargetVolume = resolveTargetVolume();
    // 仅因请求失效/销毁而中止且本次淡入 token 仍有效时，才由本协程取消
    // 原生斜坡；token 已变说明 pause()/新淡入/新请求已接管并会取消旧斜坡，
    // 这里再发 cancel 会误杀新淡入刚启动的原生斜坡。
    if (nativeRamp &&
        !_isDisposed &&
        token == _fadeToken &&
        (superseded || !_isPlaybackRequestCurrent(playbackRequest))) {
      service!.cancelNativeResumeVolumeRamp();
    }
    if (!superseded && token == _fadeToken) {
      targetVolume = finalTargetVolume;
      if (nativeRamp && (finalTargetVolume - nativeTargetVolume).abs() > 1e-6) {
        service!.cancelNativeResumeVolumeRamp();
        nativeRamp = false;
      }
    }
    // 取证：淡入收尾会把音量一次性拉到最终有效目标。
    // ignore: avoid_print
    print(
      '[VolAudit] $label superseded=$superseded '
      'tokenOk=${token == _fadeToken} '
      '目标=${targetVolume.toStringAsFixed(3)} '
      '播放器当前=${target.volume.toStringAsFixed(3)}',
    );
    if (!superseded && token == _fadeToken) {
      if (nativeRamp) {
        service!.setResumeFadeVolumeLocal(targetVolume);
      } else {
        target.setVolume(targetVolume);
      }
      return true;
    }
    return false;
  }

  /// 开启恢复淡入音量保护（普通恢复与重载恢复共用）。
  void _beginResumeFadeGuard() {
    _resumeFadeGuardActive = true;
    try {
      _resumeFadeGuardServiceToken =
          _audioService?.beginUserResumeFadeVolumeGuard() as int?;
    } catch (_) {
      _resumeFadeGuardServiceToken = null;
    }
  }

  /// 解除恢复淡入的音量保护。
  ///
  /// [reloadToken] 非空表示调用方是某次恢复淡入的收尾协程，只能清自己的；
  /// 不传表示新请求/暂停/切歌/交叉淡化等抢占者强制清理。传给 AudioService
  /// 的代次保证迟到的旧收尾无法清掉新淡入刚建立的保护。
  void _clearResumeFadeGuard({int? reloadToken}) {
    if (!_resumeFadeGuardActive) return;
    if (reloadToken != null && reloadToken != _resumeFadeGuardToken) return;
    _resumeFadeGuardActive = false;
    final serviceToken = _resumeFadeGuardServiceToken;
    _resumeFadeGuardServiceToken = null;
    if (serviceToken == null) return;
    try {
      _audioService?.endUserResumeFadeVolumeGuard(serviceToken);
    } catch (_) {}
  }

  /// 重载解析失败/被取消时低音量可能留在播放器上，还原到当前用户音量。
  Future<void> _restoreReloadFadeVolume() async {
    try {
      await _audioService?.setVolume(_volume);
    } catch (_) {}
  }

  Future<void> seek(Duration position, {bool forceNotify = false}) async {
    // 拖动进度条：中止淡化（AudioService.seek 内部也会中止，这里同步清掉
    // 预加载状态，避免拖回中段后仍按旧的"即将播完"判定起播下一首）
    _resetCrossfadePrepared();
    // CSCC 时长计时：seek 按墙钟计时，跳过的区间本就不计时；此处仅重新起表，
    // 避免把 seek 落地耗时算进播放时长。
    ListenReportService.instance.onSeek();
    // 云端播放历史同口径重新起表。
    PlayHistorySyncService.instance.onSeek();
    // 听歌统计同口径重新起表。
    ListenStatsRecordService.instance.onSeek();
    // 立即更新位置，让 UI（进度条、歌词行高亮、滚动）即时响应
    // 否则要等 just_audio positionStream 触发，会有一帧的滞后，
    // 导致拖动 slider 后歌词不跟随。
    if (_position != position) {
      _updatePosition(position);
      notifyListeners();
    }
    // 记录 seek 目标：高音质慢网下看门狗误判换源时，[_stallRecoveryPosition]
    // 用它续播，而不是被清零的平台位置缓存（从 0:00 重播）。
    _lastSeekTarget = position;
    _lastSeekTargetSongId = _currentSong?.id;
    // 用户主动拖动进度：立即通告房间。必须在平台 await **之前**同步触发——
    // 房间侧的抑制窗口（suppressPlaybackNotify）只覆盖 awaited 调用期间，
    // 放在 await 之后会逃出窗口，被当成用户操作上报（房主回声 / 成员自激）。
    // [forceNotify]：进度条松手是用户的显式动作，即使此刻恰有远端纠偏在途
    // （抑制窗口开启）也必须让一起听层感知——否则听众的「拖动即脱离」会被
    // 静默吞掉并被纠偏拉回（实测复现）。
    _notifySeekToRoom(position.inMilliseconds, force: forceNotify);
    // seek 落点需重新缓冲：高音质流再缓冲耗时与 CDN 限速在速率采样上同形，
    // 不开启宽限期会被看门狗误判限速并换源（表现为进度被重置）。
    // 与 [_setUrlAndPlay] 的 [_armRateCheckGrace] 同口径，并重置采样基线。
    _armRateCheckGrace(position);
    _rateCheckPos = position;
    _rateCheckTime = DateTime.now();
    _rateCheckSeenPlay = false;
    // 装载窗口（loading/idle）内 fork 的 just_audio 会静默丢弃 seek，并清掉在途
    // initialPosition（见铁律 18）。先把落点记账，等本次装载成功后再补一次平台
    // seek（见 [_setUrlAndPlay]），避免拖动进度条被回弹到恢复位置。
    if (_processingState == just_audio.ProcessingState.loading ||
        _processingState == just_audio.ProcessingState.idle) {
      _pendingSeek = position;
      _pendingSeekSongId = _currentSong?.id;
    }
    await _audioService?.seek(position);
    _saveState();
    // 同步进度到 Lyricon（仅 enabled 时推送，避免无意义 IPC；
    // seek 由用户拖动进度条或切歌/上一首/下一首触发，频率自然不高，无需额外节流）
    if (LyriconProviderService.instance.enabled) {
      try {
        LyriconProviderService.instance.seekTo(position.inMilliseconds);
        // seekTo 已即时推送落点，刷新周期推送节流时间戳。
        _lastLyriconPositionPushAt = DateTime.now();
      } catch (_) {}
    }
    // seek 后立即同步通知/小组件进度（频率天然低），并重置节流时间戳，
    // 使新位置立即反映到媒体通知进度条。
    _lastNotificationUpdate = null;
    _updateNotification();
  }

  Future<_PlaybackRequestResult> _resolveAndPlayCurrentSong({
    Duration? seekTo,
    bool play = true,
    int? playbackRequest,
    bool fadeInOnPlay = false,
  }) async {
    final request = playbackRequest ?? _issuePlaybackRequest();
    final song = _currentSong;
    final timer = Stopwatch()..start();
    _logPlaybackEvent(
      'resolve.begin',
      request: request,
      song: song,
      outcome: play ? 'play' : 'prepare',
    );
    try {
      final accepted = await _resolveAndPlayCurrentSongImpl(
        seekTo: seekTo,
        play: play,
        playbackRequest: request,
        fadeInOnPlay: fadeInOnPlay,
      );
      final result = !_isPlaybackRequestCurrent(request)
          ? _PlaybackRequestResult.canceled
          : accepted
          ? play
                ? _PlaybackRequestResult.accepted
                : _PlaybackRequestResult.prepared
          : _PlaybackRequestResult.failed;
      _logPlaybackEvent(
        'resolve.end',
        request: request,
        song: song,
        elapsed: timer.elapsed,
        outcome: result.name,
      );
      return result;
    } catch (error) {
      _logPlaybackEvent(
        'resolve.end',
        request: request,
        song: song,
        elapsed: timer.elapsed,
        outcome: 'exception',
        error: error,
        retryable: false,
      );
      return _isPlaybackRequestCurrent(request)
          ? _PlaybackRequestResult.failed
          : _PlaybackRequestResult.canceled;
    }
  }

  Future<bool> _resolveAndPlayCurrentSongImpl({
    Duration? seekTo,
    bool play = true,
    required int playbackRequest,
    bool fadeInOnPlay = false,
  }) async {
    final request = playbackRequest;
    if (_currentSong == null) return false;
    if (!_isPlaybackRequestCurrent(request)) return false;
    final requestedSongId = _currentSong!.id;

    if (_currentSong!.isOnline) {
      // 可选扩展：播放前解析本地已持久化的音频（默认关闭）
      final song = _currentSong!;
      final localAudioResolver = PlayerProvider.resolveLocalAudioPath;
      String? cachedPath;
      if (localAudioResolver != null) {
        cachedPath = await localAudioResolver(song.id, _audioQuality.value);
        if (!_isPlaybackRequestCurrent(request) ||
            _currentSong?.id != requestedSongId) {
          return false;
        }
      }
      if (cachedPath != null) {
        // 命中本地已持久化音频，直接播放本地文件
        _actualPlayingQuality = _audioQuality.value;
        final loaded = await _setUrlAndPlay(
          Uri.file(cachedPath).toString(),
          seekTo: seekTo,
          playAfter: play,
          playbackRequest: request,
          fadeInOnPlay: fadeInOnPlay,
        );
        if (!loaded || !_isPlaybackRequestCurrent(request)) return false;
        // 异步获取高潮时间（不阻塞播放）
        _fetchClimaxData();
        return true;
      }

      // 缓存未命中：需要 URL 来播放
      // 已有 url 但它是按旧音质预取的（切换过音质）→ 同样要重新解析，
      // 否则会静默沿用旧音质的链接。
      final prefetchedQuality = _prefetchedUrlQuality[song.id];
      final cachedUrlStale =
          song.url != null &&
          prefetchedQuality != null &&
          prefetchedQuality != _audioQuality.value;
      if (song.url == null || cachedUrlStale) {
        // URL 不存在，需要解析
        if (!await KugouApiClient().isLoggedInWhenReady()) {
          // 仅用户主动播放（play=true）才提示登录。play=false 是启动恢复等
          // 静默路径：启动早期登录 token 可能尚未从存储加载完成、本地服务器
          // 也未必就绪，此刻误判未登录会误弹「请先登录」。改为静默跳过，
          // 待用户点击播放时用已就绪的状态重新校验（届时仍会正确判断）。
          // v31：登录提示只属于仍在途的请求——等待期被顶替则静默作罢；
          // play=false 路径与代次由上层复审，不需要任何提示。
          if (play && _isPlaybackRequestCurrent(request)) {
            onLoginRequired?.call();
          }
          return false;
        }

        // 确保本地 API 服务器已启动（所有酷狗 API 走本地随机端口）
        // 冷启动时 MethodChannel 可能尚未注册，导致 KugouApiServer.start() 失败，
        // 此处做二次兜底检查，避免 API 请求因服务器未就绪而全部失败
        await _ensureApiServerReady();
        if (!_isPlaybackRequestCurrent(request) ||
            _currentSong?.id != requestedSongId) {
          return false;
        }

        _isResolvingUrl = true;
        notifyListeners();

        final urlResolveTimer = Stopwatch()..start();
        PlaybackUrlLocalFailure? localApiFailure;
        _logPlaybackEvent(
          'url.resolve.begin',
          request: request,
          song: _currentSong,
          outcome: 'online',
        );
        try {
          final result = await KugouApiClient().getSongUrlWithFallback(
            _currentSong!.id,
            quality: _audioQuality.value,
            albumId: _currentSong!.albumId,
            albumAudioId: _currentSong!.albumAudioId,
            onLocalFailure: (failure) => localApiFailure = failure,
          );
          if (!_isPlaybackRequestCurrent(request) ||
              _currentSong?.id != requestedSongId) {
            // 这一支在 `_isResolvingUrl = true` 之后、共享收尾（下方 `notifyListeners`）
            // 之前，必须自己收口：否则标志永久卡 true —— `playback_status_feedback`
            // 会常驻「正在解析播放链接」，交叉淡化的跳过理由也一直成立。
            _isResolvingUrl = false;
            notifyListeners();
            return false;
          }

          if (result != null && result.url.isNotEmpty) {
            _logPlaybackEvent(
              'url.resolve.end',
              request: request,
              song: _currentSong,
              elapsed: urlResolveTimer.elapsed,
              outcome: 'resolved',
            );
            _actualPlayingQuality = result.quality;
            _prefetchedUrlQuality[_currentSong!.id] = result.quality;
            _warnQualityDowngrade(_audioQuality.value, result.quality);
            final resolvedSong = _currentSong!.copyWith(url: result.url);
            _currentSong = resolvedSong;
            _playlist[_currentIndex] = resolvedSong;
            // 可选扩展：播放源开始后回调（默认关闭）
            PlayerProvider.onPlaybackSourceStarted?.call(
              _currentSong!,
              result.quality,
              result.url,
            );
          } else {
            _logPlaybackEvent(
              'url.resolve.end',
              request: request,
              song: _currentSong,
              elapsed: urlResolveTimer.elapsed,
              outcome: localApiFailure?.name ?? 'no_url',
            );
            // 复位 + 通知都要自己做：跳过下方共享收尾后，顶栏那枚胶囊靠的就是
            // 这次 notify 才会从「解析中」的状态里回到真实档位。
            _isResolvingUrl = false;
            notifyListeners();
            // 拿不到播放地址：先尝试曲库 MV 音轨兜底（成功即已接管播放）
            if (await _tryMvAudioFallback(
              _currentSong,
              request: request,
              fadeInOnPlay: fadeInOnPlay,
            )) {
              return true;
            }
            return false;
          }
        } catch (e) {
          _logPlaybackEvent(
            'url.resolve.end',
            request: request,
            song: _currentSong,
            elapsed: urlResolveTimer.elapsed,
            outcome: 'exception',
            error: e,
          );
          _isResolvingUrl = false;
          notifyListeners();
          if (await _tryMvAudioFallback(
            _currentSong,
            request: request,
            fadeInOnPlay: fadeInOnPlay,
          )) {
            return true;
          }
          return false;
        }
      } else {
        // URL 已存在（预取过），可选扩展：播放源开始后回调（默认关闭）
        PlayerProvider.onPlaybackSourceStarted?.call(
          song,
          _audioQuality.value,
          song.url!,
        );
      }
    }

    _isResolvingUrl = false;
    notifyListeners();

    // 云盘歌曲封面内嵌在音频中：切歌后同样异步提取（URL 已就绪时）
    final curSong = _currentSong;
    if (curSong != null && curSong.isCloud && curSong.artworkUri == null) {
      final curUrl = curSong.url;
      if (curUrl != null && curUrl.isNotEmpty) {
        _extractCloudArtwork(curSong, curUrl);
      }
    }

    if (_audioService != null) {
      final playbackUrl = await _resolvePlaybackUrl(
        _currentSong!,
        playbackRequest: request,
        playAfter: play,
      );
      if (!_isPlaybackRequestCurrent(request) ||
          _currentSong?.id != requestedSongId) {
        return false;
      }
      if (playbackUrl != null && playbackUrl.isNotEmpty) {
        // 把解析后的真实路径回写到 song（适用于本地 content:// URI）
        if (!_currentSong!.isOnline) {
          _currentSong = _currentSong!.copyWith(localPath: playbackUrl);
          _playlist[_currentIndex] = _currentSong!;
          notifyListeners();
        }
        final loaded = await _setUrlAndPlay(
          playbackUrl,
          seekTo: seekTo,
          playAfter: play,
          playbackRequest: request,
          fadeInOnPlay: fadeInOnPlay,
        );
        if (!loaded || !_isPlaybackRequestCurrent(request)) return false;
      } else {
        // 网络/API 类失败由自愈会话接管（自动重试 / toast）。
        _failResolution(_currentSong, _resolveErrorText(_currentSong));
        notifyListeners();
        return false;
      }
    } else {
      // 引擎未就绪属确定性状态错误，维持常驻提示。
      _resolveError = '音频引擎尚未就绪';
      notifyListeners();
      return false;
    }

    // 异步获取高潮时间（不阻塞播放）
    _fetchClimaxData();

    return true;
  }

  /// 确保本地 API 服务器已就绪（随机端口，见 KugouApiServer.currentPort）。
  ///
  /// 冷启动时 main() 中的 KugouApiServer.start() 可能因 MethodChannel 尚未注册
  /// 而失败（MissingPluginException），导致后续所有 API 请求因连接被拒绝而失败。
  /// 此方法在播放流程中做二次兜底：探测端口，若不通则重新尝试启动。
  Future<void> _ensureApiServerReady() async {
    if (kIsWeb || !Platform.isAndroid) return;
    final port = KugouApiServer.currentPort;
    if (port <= 0) {
      await KugouApiServer.start();
      return;
    }
    // 快速探测端口是否可用
    try {
      final socket = await Socket.connect(
        '127.0.0.1',
        port,
        timeout: const Duration(milliseconds: 500),
      );
      await socket.close();
      return; // 服务器已就绪
    } catch (_) {
      // 端口不通，尝试重新启动
    }
    try {
      await KugouApiServer.start();
    } catch (_) {}
  }

  /// 异步获取当前歌曲的高潮时间数据。
  ///
  /// 调用酷狗 /song/climax 接口，获取高潮起止时间后更新 [_currentSong]。
  /// 不阻塞播放流程，失败时静默忽略。
  Future<void> _fetchClimaxData() async {
    final song = _currentSong;
    final playbackRequest = _diagnosticPlaybackRequest;
    if (song == null || !song.isOnline) return;
    if (playbackRequest == null ||
        !_isPlaybackRequestCurrent(playbackRequest)) {
      return;
    }
    if (song.climaxStart != null) return;
    try {
      final climax = await KugouApiClient().getSongClimax(
        song.id,
        albumAudioId: song.albumAudioId,
      );
      if (_isDisposed || !_isPlaybackRequestCurrent(playbackRequest)) return;
      if (climax == null) return;
      final startMs = double.tryParse(climax.startTime ?? '');
      final endMs = double.tryParse(climax.endTime ?? '');
      if (startMs == null || endMs == null) return;
      if (_currentSong?.id != song.id) return;
      // API 返回毫秒，转为秒存储
      _currentSong = song.copyWith(
        climaxStart: startMs / 1000.0,
        climaxEnd: endMs / 1000.0,
      );
      final idx = _playlist.indexWhere((s) => s.id == song.id);
      if (idx >= 0) _playlist[idx] = _currentSong!;
      notifyListeners();
    } catch (_) {
      // 静默忽略，高潮数据非必需
    }
  }

  Future<void> next({bool autoPlay = true}) async {
    if (_playlist.isEmpty) return;
    await _audioService?.resetAutomixRate(_speed);
    _automixPlan = null;
    _automixPlanSongId = null;
    // 一起听路由：听众拦截（进度由房主控制），房主切到房间歌单相邻曲目并上报
    final guestBlocked = onRoomGuestSkipBlocked;
    if (guestBlocked != null && guestBlocked()) return;
    final ownerSkip = onRoomOwnerSkip;
    if (ownerSkip != null && ownerSkip(forward: true)) return;
    final playbackRequest = _issuePlaybackRequest();
    _logPlaybackEvent(
      'action.next',
      request: playbackRequest,
      song: _currentSong,
      outcome: autoPlay ? 'play' : 'prepare',
    );
    _resetAbnormalRetry();

    // 可选扩展：播放源停止回调（默认关闭）
    if (_currentSong != null && _currentSong!.isOnline) {
      PlayerProvider.onPlaybackSourceStopped?.call(_currentSong!.id);
    }

    // 心动模式：剩余队列不足时先按推荐补货，避免走「已是最后一首」的停播分支。
    await _heartbeatMaybeRefill();

    // 已到末尾且非列表循环,停止播放(不静默跳到下一首)。
    // 单曲循环例外：手动"下一首"必须能切歌（自动重播由 _handlePlaybackCompleted
    // 负责，这里不再拦截）——多首歌时经下方循环绕回队首，仅一首时重播当前曲，
    // 与"上一首"按钮的绕回行为对称
    if (_currentIndex >= _playlist.length - 1 && _loopMode != AppLoopMode.all) {
      if (_loopMode != AppLoopMode.one) {
        // 非循环模式停在最后一首：切不动，给一次原生 Toast 反馈
        // （列表循环会绕回队首、单曲循环会重播当前曲，均不提示）。
        if (shouldHintQueueEnd(
          loopMode: _loopMode.name,
          currentIndex: _currentIndex,
          playlistLength: _playlist.length,
        )) {
          showToast('已经是最后一首了');
        }
        await _audioService?.pause();
        return;
      }
      if (_playlist.length == 1) {
        await _seekInternally(Duration.zero);
        if (autoPlay) await _audioService?.playCommand();
        return;
      }
    }

    final startIndex = _currentIndex;
    // 自动跳过无法获取播放链接的歌曲，直到找到可播放的或全部试过
    for (int i = 0; i < _playlist.length; i++) {
      final nextIndex = (_currentIndex + 1) % _playlist.length;
      // 绕回起点：所有歌曲都试过了。md3 fork：live 跳过只推游标不动
      // _currentSong，全部试完仍失败时把游标锁回与 _currentSong 一致的
      // 起播位（解析失败落定曲的路径本来就一致，不碰），避免队列高亮/
      // 末尾判定/下次 crossfade 目标拿到脱钩索引。
      if (nextIndex == startIndex) {
        if (_currentSong == null ||
            _playlist[_currentIndex].id != _currentSong!.id) {
          _currentIndex = startIndex;
        }
        break;
      }

      // 过滤 Live/现场版本——只推进游标（下一轮 +1 从这里继续），不动
      // 播放状态/历史/通知。
      if (_skipLiveEnabled && isLiveSong(_playlist[nextIndex])) {
        _currentIndex = nextIndex;
        continue;
      }

      _currentIndex = nextIndex;
      _currentSong = _playlist[nextIndex];
      _clearResolveError();
      // 诊断日志：next 切歌
      // ignore: avoid_print
      print('[D切歌] next: _currentIndex=$_currentIndex');
      _updatePosition(Duration.zero); // 切歌时重置位置，避免恢复时跳到上一首的进度
      _recordHistory(_currentSong!);
      _updateNotification();
      _saveState();

      final result = await _resolveAndPlayCurrentSong(
        play: autoPlay,
        playbackRequest: playbackRequest,
      );
      if (!_isPlaybackRequestCurrent(playbackRequest)) return;
      if (result.succeeded) {
        // 切歌后刷新通知栏：投屏场景下 play=false 不会触发 playingStream 回调刷新通知，
        // 需要在此显式刷新，避免 MediaSession 封面停留在上一首。
        _updateNotification();
        notifyListeners();
        return;
      }
      // 无法获取链接，继续尝试下一首。
      // 网络类失败不在此进会话——链内重试由本循环承担，避免请求风暴。
      _failResolution(
        _currentSong,
        _resolveErrorText(_currentSong),
        stayOnFailure: false,
      );

      // 非列表循环模式下，到末尾就停止尝试
      if (_currentIndex >= _playlist.length - 1 &&
          _loopMode != AppLoopMode.all) {
        break;
      }
    }

    // 所有歌曲都试过仍失败：队尾这首若属网络类，转入静默自愈（只 toast
    // 一次），不留常驻红色条；确定性失败照旧展示。
    _failResolution(_currentSong, _resolveErrorText(_currentSong));

    _updateNotification();
    notifyListeners();
  }

  Future<void> previous({bool autoPlay = true}) async {
    if (_playlist.isEmpty) return;
    await _audioService?.resetAutomixRate(_speed);
    _automixPlan = null;
    _automixPlanSongId = null;
    // 一起听路由：听众拦截（进度由房主控制），房主切到房间歌单相邻曲目并上报
    final guestBlocked = onRoomGuestSkipBlocked;
    if (guestBlocked != null && guestBlocked()) return;
    final ownerSkip = onRoomOwnerSkip;
    if (ownerSkip != null && ownerSkip(forward: false)) return;
    final playbackRequest = _issuePlaybackRequest();
    _logPlaybackEvent(
      'action.previous',
      request: playbackRequest,
      song: _currentSong,
      outcome: autoPlay ? 'play' : 'prepare',
    );
    _resetAbnormalRetry();

    // 可选扩展：播放源停止回调（默认关闭）
    if (_currentSong != null && _currentSong!.isOnline) {
      PlayerProvider.onPlaybackSourceStopped?.call(_currentSong!.id);
    }

    final startIndex = _currentIndex;
    int prevIndex = _currentIndex;
    for (int i = 0; i < _playlist.length; i++) {
      prevIndex = prevIndex > 0 ? prevIndex - 1 : _playlist.length - 1;
      if (prevIndex == startIndex) {
        if (_loopMode == AppLoopMode.all) break;
        await _seekInternally(Duration.zero);
        return;
      }

      // 过滤 Live/现场版本——只回退游标继续往前找，不动播放状态。
      if (_skipLiveEnabled && isLiveSong(_playlist[prevIndex])) continue;

      _currentIndex = prevIndex;
      _currentSong = _playlist[prevIndex];
      _clearResolveError();
      _updatePosition(Duration.zero);
      _recordHistory(_currentSong!);

      final result = await _resolveAndPlayCurrentSong(
        play: autoPlay,
        playbackRequest: playbackRequest,
      );
      if (result.succeeded) {
        // 切歌后刷新通知栏封面（投屏场景下 play=false 不会触发 playingStream 回调）
        _updateNotification();
        _saveState();
        return;
      }
      if (!_isPlaybackRequestCurrent(playbackRequest)) return;
      // 网络类失败不进会话（链内重试由本循环承担），只登记失败态。
      _failResolution(
        _currentSong,
        _resolveErrorText(_currentSong),
        stayOnFailure: false,
      );
    }
    // 整圈都失败：末曲若属网络类转静默自愈，只 toast 一次。
    _failResolution(_currentSong, _resolveErrorText(_currentSong));
    _saveState();
    notifyListeners();
  }

  Future<void> playSongAt(int index, {bool autoPlay = true}) async {
    if (index < 0 || index >= _playlist.length) return;
    // 过滤 Live/现场——点中 live 曲时自动移到下一个非 live 曲（全部 live
    // 照常播）；重入目标必为非 live，环形一圈必停，无死循环。
    if (_skipLiveEnabled && isLiveSong(_playlist[index])) {
      final start = _liveFilteredStartIndex(_playlist, index);
      if (start != index) return playSongAt(start, autoPlay: autoPlay);
    }
    await _audioService?.resetAutomixRate(_speed);
    _automixPlan = null;
    _automixPlanSongId = null;
    final playbackRequest = _issuePlaybackRequest();
    _logPlaybackEvent(
      'action.select_queue_item',
      request: playbackRequest,
      song: _playlist[index],
      outcome: 'play',
    );
    _resetAbnormalRetry();

    // 一起听房主：房间歌单外的曲目交由守卫拦截（上一曲/下一曲等自动续播不经此入口）
    if (onRoomOwnerInterceptPlayback?.call(_playlist[index]) ?? false) return;

    // 可选扩展：播放源停止回调（默认关闭）
    if (_currentSong != null && _currentSong!.isOnline) {
      PlayerProvider.onPlaybackSourceStopped?.call(_currentSong!.id);
    }

    _currentIndex = index;
    _currentSong = _playlist[index];
    _clearResolveError();
    // 诊断日志：切歌目标
    // ignore: avoid_print
    print('[D切歌] playSongAt index=$index 实际_currentIndex=$_currentIndex');
    _updatePosition(Duration.zero);
    _recordHistory(_currentSong!);
    _saveState();
    notifyListeners();

    final result = await _resolveAndPlayCurrentSong(
      playbackRequest: playbackRequest,
      play: autoPlay,
    );
    if (!_isPlaybackRequestCurrent(playbackRequest)) return;
    if (!result.succeeded) {
      // 网络/API 类失败转后台自愈：不弹「歌曲无法播放」窗、不自动跳下一首。
      final recovering = _failResolution(
        _currentSong,
        _resolveErrorText(_currentSong),
      );
      if (!recovering) {
        final failedSong = _currentSong!;
        _showUnplayableSongDialog(failedSong);
        // 听书付费章节失败不自动跳下一曲：整专辑大概率连续付费，
        // 自动切会疯狂刷日志且无意义，由用户手动选择。
        if (_playlist.length > 1 && !failedSong.isLongAudio) {
          await next(autoPlay: autoPlay);
        }
      }
    } else {
      // 切歌后显式刷新通知/MediaSession 元数据（与 next()/previous() 同口径）：
      // 不依赖 durationStream 的 null→ready 间接事件兜底，避免封面停留在旧歌。
      _updateNotification();
    }
  }

  Future<void> clearPlaylist() async {
    // 清空是强制停止语义：先让所有尚未完成的解析/装载请求失效，再 stop。
    // 同时置用户暂停闩锁：清空后队列已空，内部自动恢复（焦点 GAIN / 通话
    // 挂断）不得再有任何起播动作，直到用户显式点播新内容。
    _userPaused = true;
    _invalidatePlaybackRequest(
      source: _PlaybackRequestCancellationSource.userStop,
    );
    _queueRevision++;
    // —— CSCC：清空播放列表 = 用户主动停止播放 ——
    // 必须早于下方 `_currentSong = null`：否则随后触发的切歌边沿
    // （_handleListenReportSongChange）会把它记成「切换下一首」，`stopped` 语义丢失。
    // 幂等：onSongEnded 首行 `tracker.end()` 在无活动段时直接返回，故不会重复上报。
    // ignore: discarded_futures
    ListenReportService.instance.onSongEnded(reason: PlaybackEndReason.stopped);
    // 云端播放历史同边沿结账（service 内部同样幂等）。
    // ignore: discarded_futures
    PlayHistorySyncService.instance.onSongEnded(
      reason: PlaybackEndReason.stopped,
    );
    _resetCrossfadePrepared();
    // 清空播放列表 = 停止播放：伴唱轨也要一起停掉（否则伴奏继续响）。
    await _exitAccompanySilently();
    // 可选扩展：播放源停止回调（默认关闭）
    if (_currentSong != null && _currentSong!.isOnline) {
      PlayerProvider.onPlaybackSourceStopped?.call(_currentSong!.id);
    }

    await _audioService?.stop();
    _playlist = [];
    _originalPlaylist = [];
    // 队列清空 = 停止播放：来源歌单标记一并清除（clearState 同步移除持久化键）。
    _setPlayingSource(null);
    _currentIndex = -1;
    _currentSong = null;
    _isPlaying = false;
    _updatePosition(Duration.zero);
    _duration = null;
    _clearResolveError();
    _observeStateWrite(_stateRepo.clearState(), 'clear');
    _updateNotification();
    notifyListeners();
  }

  Future<void> appendPlaylist(List<Song> songs) async {
    final newSongs = <Song>[];
    for (final song in songs) {
      if (!_playlist.any((s) => s.id == song.id)) {
        newSongs.add(song);
        _playlist.add(song);
      }
    }
    if (newSongs.isNotEmpty) {
      _queueRevision++;
      _resetCrossfadePrepared();
    }
    notifyListeners();
    // 队列结构已变化：持久化队列本体
    if (newSongs.isNotEmpty) {
      _savePlaylistIfChanged();
    }

    if (newSongs.isNotEmpty) {
      if (_audioService != null) {
        // 异步把 content:// 全部解析为真实路径后建 source
        final resolvedSongs = await _resolveLocalPathsForBatch(newSongs);
        final sources = resolvedSongs
            .map((song) => _createAudioSource(song))
            .toList();
        await _audioService.addAllAudioSources(sources);
        // 回写真实路径到 _playlist
        for (final song in resolvedSongs) {
          final idx = _playlist.indexWhere((s) => s.id == song.id);
          if (idx >= 0) _playlist[idx] = song;
        }
        notifyListeners();
      }
      _prefetchNextSongs(_currentIndex);
    }
  }

  /// 更新播放列表中指定歌曲的字段（用于 NAS 按需下载后回写 localPath）。
  /// 不重建 audio_service 队列，避免打断当前播放。
  void updateSongInPlaylist(Song updatedSong) {
    final idx = _playlist.indexWhere((s) => s.id == updatedSong.id);
    if (idx < 0) return;
    _playlist[idx] = updatedSong;
    // 如果更新的是当前歌曲，同步更新 _currentSong
    if (idx == _currentIndex) {
      _currentSong = updatedSong;
    }
    notifyListeners();
  }

  /// 在当前播放歌曲之后插入歌曲（"下一首播放"功能）。
  ///
  /// - 不在播放列表中的歌曲：新增并插入到当前歌曲之后，同步 audio_service 队列。
  /// - 已在播放列表中的歌曲：移动到当前歌曲之后（不重复添加），仅调整 Dart 端
  ///   顺序，不重建 audio_service 队列（与 [reorderPlaylist] 策略一致，避免
  ///   打断当前播放；切歌走 _currentIndex/_playlist，不依赖 audio_service 队列）。
  Future<void> insertAfterCurrent(List<Song> songs) async {
    if (songs.isEmpty) return;
    if (_playlist.isEmpty || _currentIndex < 0) {
      // 播放列表为空，直接追加
      await appendPlaylist(songs);
      return;
    }

    final currentId = _playlist[_currentIndex].id;
    final newSongs = <Song>[]; // 不在列表中：需新增
    final moveSongs = <Song>[]; // 已在列表中：需移动
    for (final song in songs) {
      // 当前正在播放的歌曲本身就是"当前"，无需移动
      if (song.id == currentId) continue;
      if (_playlist.any((s) => s.id == song.id)) {
        moveSongs.add(song);
      } else {
        newSongs.add(song);
      }
    }
    if (newSongs.isEmpty && moveSongs.isEmpty) return;
    _queueRevision++;
    _resetCrossfadePrepared();

    // 1. 先从 _playlist 移除待移动歌曲（稍后统一插回当前歌曲之后）
    if (moveSongs.isNotEmpty) {
      final moveIds = moveSongs.map((s) => s.id).toSet();
      _playlist.removeWhere((s) => moveIds.contains(s.id));
    }

    // 2. 重新定位当前歌曲索引（前面被移除的歌曲会使当前歌曲前移）
    int curIdx = _playlist.indexWhere((s) => s.id == currentId);
    if (curIdx < 0) curIdx = _playlist.isEmpty ? 0 : _playlist.length - 1;
    final insertIndex = curIdx + 1;

    // 3. 插入：新增歌曲在前，移动歌曲在后，保持调用顺序
    _playlist.insertAll(insertIndex, [...newSongs, ...moveSongs]);

    // 4. 当前歌曲本身未移动，但其前后增删歌曲会改变索引，按 id 重新定位
    _currentIndex = _playlist.indexWhere((s) => s.id == currentId);
    if (_currentIndex < 0) _currentIndex = 0;

    // 5. 同步 _originalPlaylist：把新增+移动的歌曲插到当前歌曲之后
    if (moveSongs.isNotEmpty) {
      final moveIds = moveSongs.map((s) => s.id).toSet();
      _originalPlaylist.removeWhere((s) => moveIds.contains(s.id));
    }
    final origCurIdx = _originalPlaylist.indexWhere((s) => s.id == currentId);
    final origInsert = origCurIdx >= 0
        ? (origCurIdx + 1).clamp(0, _originalPlaylist.length)
        : _originalPlaylist.length;
    _originalPlaylist.insertAll(origInsert, [...newSongs, ...moveSongs]);

    notifyListeners();
    // 队列结构已变化：持久化队列本体
    _savePlaylistIfChanged();

    // 6. audio_service 队列同步：仅对新增歌曲插入 source。
    //    移动歌曲不重建队列（Dart 端顺序已正确，切歌走 _currentIndex）。
    if (_audioService != null && _currentSong != null && newSongs.isNotEmpty) {
      final resolvedSongs = await _resolveLocalPathsForBatch(newSongs);
      // 回写真实路径到 _playlist（newSongs 占据 insertIndex 起的位置）
      for (int i = 0; i < resolvedSongs.length; i++) {
        final idx = insertIndex + i;
        if (idx < _playlist.length) {
          _playlist[idx] = resolvedSongs[i];
        }
      }
      // 逐个插入到 audio_service 队列，不打断当前播放
      for (int i = 0; i < resolvedSongs.length; i++) {
        final source = _createAudioSource(resolvedSongs[i]);
        await _audioService.insertAudioSourceAt(insertIndex + i, source);
      }
      notifyListeners();
    }
    _prefetchNextSongs(_currentIndex);
  }

  /// 从播放列表中删除指定索引的歌曲。
  ///
  /// 同步更新 _playlist / _originalPlaylist / _currentIndex。
  /// 底层 audio_service 队列的处理策略：
  /// - 删除非当前歌曲：**不重建** audio_service 队列，避免打断当前播放。
  ///   音频结束事件由 _handlePlaybackCompleted 监听，所有跳转/切歌都使用
  ///   Dart 端 _playlist + _resolveAndPlayCurrentSong，不依赖 audio_service
  ///   内部队列，因此陈旧的内部队列不会造成问题。
  /// - 删除当前歌曲：必须重建 audio_service 队列并加载新当前歌曲。
  /// - 列表清空：停止 audio_service。
  /// 边界处理：
  /// - 列表为空：清空所有播放状态
  /// - 删除的是当前播放歌曲：自动切到同索引位置的新歌
  /// - 删除的在当前歌曲之前：_currentIndex 前移
  /// - 删除的在当前歌曲之后：索引不变
  Future<void> removeFromPlaylist(int index) async {
    if (index < 0 || index >= _playlist.length) return;

    _queueRevision++;
    _resetCrossfadePrepared();
    final removedSong = _playlist[index];
    final wasCurrent = index == _currentIndex;

    // 1. 维护 Dart 端列表
    _playlist.removeAt(index);

    // 同步 _originalPlaylist（shuffle 关闭时用于还原原始顺序）
    final origIndex = _originalPlaylist.indexWhere(
      (s) => s.id == removedSong.id,
    );
    if (origIndex != -1) _originalPlaylist.removeAt(origIndex);

    // 2. 维护当前播放索引
    if (_playlist.isEmpty) {
      // —— CSCC：队列被删空 = 用户主动停止播放 ——
      // 必须早于下方 `_currentSong = null`（理由同 clearPlaylist）。
      // ignore: discarded_futures
      ListenReportService.instance.onSongEnded(
        reason: PlaybackEndReason.stopped,
      );
      // 云端播放历史同边沿结账。
      // ignore: discarded_futures
      PlayHistorySyncService.instance.onSongEnded(
        reason: PlaybackEndReason.stopped,
      );
      _currentIndex = -1;
      _currentSong = null;
      _isPlaying = false;
      _updatePosition(Duration.zero);
      _duration = null;
      _clearResolveError();
    } else if (wasCurrent) {
      // 删除的就是当前播放歌曲：跳到（原 index 处的）新歌
      // index 可能在删除后越界，需要 clamp
      _currentIndex = index.clamp(0, _playlist.length - 1);
      _currentSong = _playlist[_currentIndex];
      _clearResolveError();
    } else if (index < _currentIndex) {
      // 删除的在当前歌曲之前：索引前移
      _currentIndex--;
    }

    // 3. 同步底层 audio_service 队列
    if (_audioService == null) {
      // 无 audio_service（初始化未完成），仅更新 Dart 端状态
    } else if (_playlist.isEmpty) {
      // 列表清空：停止播放
      await _audioService!.stop();
      _updateNotification();
    } else if (wasCurrent) {
      // 删除的是当前播放歌曲：先解析新当前歌曲的 URL，再重建队列播放
      if (_currentSong != null &&
          _currentSong!.isOnline &&
          _currentSong!.url == null) {
        try {
          final result = await KugouApiClient().getSongUrlWithFallback(
            _currentSong!.id,
            quality: _audioQuality.value,
            albumId: _currentSong!.albumId,
            albumAudioId: _currentSong!.albumAudioId,
          );
          if (result != null && result.url.isNotEmpty) {
            _actualPlayingQuality = result.quality;
            final resolvedSong = _currentSong!.copyWith(url: result.url);
            _currentSong = resolvedSong;
            _playlist[_currentIndex] = resolvedSong;
          }
        } catch (_) {}
      }
      // 重建前先批量解析本地 content://，避免 just_audio 加载失败
      final resolvedPlaylist = await _resolveLocalPathsForBatch(_playlist);
      for (
        int i = 0;
        i < resolvedPlaylist.length && i < _playlist.length;
        i++
      ) {
        _playlist[i] = resolvedPlaylist[i];
      }
      if (_currentIndex >= 0 && _currentIndex < _playlist.length) {
        _currentSong = _playlist[_currentIndex];
      }
      final sources = _playlist.map(_createAudioSource).toList();
      final loaded = await _runAudioSourceLoad(
        () => _audioService!.setPlaylist(
          sources,
          startIndex: _currentIndex >= 0 ? _currentIndex : 0,
        ),
        request: _diagnosticPlaybackRequest,
        song: _currentSong,
        entry: 'queue_rebuild',
      );
      if (loaded) {
        await _audioService!.seek(Duration.zero);
        await _audioService!.playCommand();
      }
    }
    // else: 删除非当前歌曲，不动 audio_service，避免打断当前播放
    _updateNotification();
    // 队列结构已变化：持久化队列本体
    _savePlaylistIfChanged();

    notifyListeners();
  }

  /// 重排播放列表中的歌曲顺序。
  ///
  /// 参数遵循 Flutter ReorderableListView 的约定：当 oldIndex < newIndex
  /// 时，newIndex 需要 -1 才是实际插入位置。
  ///
  /// 只更新 Dart 端 _playlist / _originalPlaylist / _currentIndex，
  /// **不重建** audio_service 队列。
  /// 原理：项目所有切歌逻辑（_handlePlaybackCompleted → next() →
  /// _resolveAndPlayCurrentSong）都使用 Dart 端 _currentIndex 和 _currentSong
  /// 加载 URL，不依赖 audio_service 内部队列。audio_service 当前正在播放的
  /// source 不会因为 _playlist 顺序变化而失效，重建反而会打断当前播放。
  Future<void> reorderPlaylist(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= _playlist.length) return;

    // ReorderableListView 的 newIndex 在 oldIndex 之前时需 -1 的标准处理
    if (oldIndex < newIndex) newIndex -= 1;
    if (oldIndex == newIndex) return;
    if (newIndex < 0 || newIndex >= _playlist.length) return;

    _queueRevision++;
    _resetCrossfadePrepared();
    // 1. 维护 Dart 端列表
    final song = _playlist.removeAt(oldIndex);
    _playlist.insert(newIndex, song);

    // 同步 _originalPlaylist：按相同偏移量调整
    final origOld = _originalPlaylist.indexWhere((s) => s.id == song.id);
    if (origOld != -1) {
      _originalPlaylist.removeAt(origOld);
      final origNew = origOld.clamp(0, _originalPlaylist.length);
      _originalPlaylist.insert(origNew, song);
    }

    // 2. 维护当前播放索引
    if (oldIndex == _currentIndex) {
      // 拖动的是当前播放歌曲：索引跟随到新位置
      _currentIndex = newIndex;
    } else if (oldIndex < _currentIndex && newIndex >= _currentIndex) {
      // 当前歌曲被「向后挤」一位
      _currentIndex--;
    } else if (oldIndex > _currentIndex && newIndex <= _currentIndex) {
      // 当前歌曲被「向前挤」一位
      _currentIndex++;
    }

    // 3. 不重建 audio_service 队列，避免打断当前播放
    _updateNotification();
    // 队列结构已变化：持久化队列本体
    _savePlaylistIfChanged();
    notifyListeners();
  }

  /// 按维度重排整个播放队列（真实重排：后续「下一首」也按新顺序走）。
  ///
  /// 与歌单页的排序口径一致（标题按 displayName 大小写无关比较、时长按
  /// Duration 比较），但队列的排序结果会写回 _playlist / _originalPlaylist，
  /// 因为队列的顺序本身就是播放顺序。
  ///
  /// 不重建 audio_service 队列：当前正在播放的 source 与列表顺序无关，
  /// 因此当前歌曲不会被打断（与 [reorderPlaylist] 同一原理）。
  Future<void> sortPlaylist(PlaylistSortBy by, {bool ascending = true}) async {
    // 「播放顺序」就是当前顺序，无需重排
    if (by == PlaylistSortBy.queue || _playlist.length < 2) return;

    final currentId = _currentSong?.id;
    _queueRevision++;
    _resetCrossfadePrepared();
    final sorted = List<Song>.from(_playlist);
    sorted.sort((a, b) {
      final int cmp;
      switch (by) {
        case PlaylistSortBy.title:
          cmp = a.displayName.toLowerCase().compareTo(
            b.displayName.toLowerCase(),
          );
          break;
        case PlaylistSortBy.duration:
          cmp = a.duration.compareTo(b.duration);
          break;
        case PlaylistSortBy.queue:
          cmp = 0;
          break;
      }
      return ascending ? cmp : -cmp;
    });

    _playlist = sorted;
    // 排序后的顺序成为新的「原始顺序」：关闭随机播放时回到这个顺序
    _originalPlaylist = List.from(sorted);
    _currentIndex = currentId == null
        ? -1
        : _playlist.indexWhere((s) => s.id == currentId);
    if (_currentIndex < 0) _currentIndex = _playlist.isEmpty ? -1 : 0;

    _updateNotification();
    // 队列结构已变化：持久化队列本体
    _savePlaylistIfChanged();
    notifyListeners();
  }

  /// 批量删除队列中的歌曲（编辑模式的「删除」/「全选后删除」）。
  ///
  /// 不含当前播放歌曲时只维护 Dart 端列表，不触碰 audio_service，
  /// 当前播放不中断；含当前播放歌曲时，先摘掉其余歌曲，再走
  /// [removeFromPlaylist] 复用「删除当前歌曲」的重建与续播逻辑。
  Future<void> removeManyFromPlaylist(Set<String> songIds) async {
    if (songIds.isEmpty || _playlist.isEmpty) return;

    final currentId = _currentSong?.id;
    final removingCurrent = currentId != null && songIds.contains(currentId);
    final others = removingCurrent
        ? songIds.where((id) => id != currentId).toSet()
        : songIds;

    if (others.isNotEmpty) {
      _queueRevision++;
      _resetCrossfadePrepared();
      _playlist.removeWhere((s) => others.contains(s.id));
      _originalPlaylist.removeWhere((s) => others.contains(s.id));
      _currentIndex = currentId == null
          ? -1
          : _playlist.indexWhere((s) => s.id == currentId);
      if (_currentIndex < 0) _currentIndex = _playlist.isEmpty ? -1 : 0;
    }

    if (removingCurrent) {
      await removeFromPlaylist(_currentIndex);
      return;
    }

    _updateNotification();
    // 队列结构已变化：持久化队列本体
    _savePlaylistIfChanged();
    notifyListeners();
  }

  /// 撤销条用：把此前删除的（原索引, 歌曲）对按原位恢复回播放队列。
  ///
  /// 恢复语义：
  /// - 按 index 升序逐个 insert 回 `_playlist`；原索引越界（期间又有增删）
  ///   时 clamp 到当前长度；
  /// - 插入点 ≤ 当前播放索引时当前索引右移，**不打断当前播放**；
  /// - audio_service 队列同步逐个 insertAudioSourceAt（与 insertAfterCurrent
  ///   同策略，不重建队列）；队列在删除时被清空（当前歌为空）则整体重加，
  ///   不自动起播；
  /// - `_originalPlaylist` 同索引恢复（仅用于退出随机时还原顺序，
  ///   期间发生过重排时位置可能有微小漂移，可接受）。
  Future<void> restorePlaylistEntries(
    List<({int index, Song song})> entries,
  ) async {
    if (entries.isEmpty) return;
    final sorted = [...entries]..sort((a, b) => a.index.compareTo(b.index));
    final queueWasEmpty = _playlist.isEmpty;
    final added = <Song>[];

    for (final e in sorted) {
      // 防重复插入（同 id 已在队列中就跳过该条）
      if (_playlist.any((s) => s.id == e.song.id)) continue;
      final idx = e.index.clamp(0, _playlist.length);
      _playlist.insert(idx, e.song);
      final oidx = e.index.clamp(0, _originalPlaylist.length);
      _originalPlaylist.insert(oidx, e.song);
      added.add(e.song);
      // 插入点在当前播放之前（含正中）：当前索引右移
      if (_currentIndex >= 0 && idx <= _currentIndex) _currentIndex++;
    }
    if (added.isEmpty) return;

    _queueRevision++;
    _resetCrossfadePrepared();
    notifyListeners();
    // 队列结构已变化：持久化队列本体
    _savePlaylistIfChanged();

    if (_audioService != null) {
      if (queueWasEmpty || _currentSong == null) {
        // 删除时队列被清空过：audio_service 队列已停空，整体重加（不起播）
        final resolved = await _resolveLocalPathsForBatch(added);
        final sources = resolved.map(_createAudioSource).toList();
        await _audioService!.addAllAudioSources(sources);
        // 回写真实路径
        for (final song in resolved) {
          final idx = _playlist.indexWhere((s) => s.id == song.id);
          if (idx >= 0) _playlist[idx] = song;
        }
      } else {
        // 逐个插入到 audio_service 队列（_playlist 已就位，按最终索引插），
        // 不打断当前播放
        for (final song in added) {
          final idx = _playlist.indexWhere((s) => s.id == song.id);
          if (idx < 0) continue;
          final resolved = await _resolveLocalPathsForBatch([song]);
          final target = resolved.isNotEmpty ? resolved.first : song;
          final ridx = _playlist.indexWhere((s) => s.id == song.id);
          if (ridx >= 0) _playlist[ridx] = target;
          await _audioService!.insertAudioSourceAt(
            ridx >= 0 ? ridx : idx,
            _createAudioSource(target),
          );
        }
      }
      notifyListeners();
      _prefetchNextSongs(_currentIndex);
    }
  }

  /// 直接设定循环模式（MCP 等程序化调用用；UI 仍走 toggleLoopMode/cyclePlayMode）。
  Future<void> setLoopMode(AppLoopMode mode) => _applyLoopMode(mode);

  /// 直接设定随机播放开关（已是目标态时为空操作）。
  Future<void> setShuffle(bool enabled) {
    if (_shuffleEnabled == enabled) return Future<void>.value();
    return toggleShuffle();
  }

  Future<void> toggleLoopMode() async {
    switch (_loopMode) {
      case AppLoopMode.off:
        await _applyLoopMode(AppLoopMode.all);
        break;
      case AppLoopMode.all:
        await _applyLoopMode(AppLoopMode.one);
        break;
      case AppLoopMode.one:
        await _applyLoopMode(AppLoopMode.off);
        break;
    }
  }

  /// 合并后的播放模式循环（播放器底部只有一个模式按钮）：
  /// 不循环 → 列表循环 → 单曲循环 → 随机播放 → 心动 → 列表循环。
  ///
  /// 随机播放视作「列表循环 + 打乱顺序」，因此进入随机时同时把 loopMode
  /// 置为 all，退出随机时恢复原始列表顺序。随机之后是心动（推荐接管队列），
  /// 心动再按一次回到列表循环并还原进入前的歌单。
  Future<void> cyclePlayMode() => _enqueueModeSwitch(_cyclePlayModeNow);

  Future<void> _cyclePlayModeNow() async {
    if (_heartbeatEnabled) {
      // 心动 → 列表循环：交还补货槽位、还原歌单，再回到列表循环
      await _setHeartbeatNow(false);
      await _applyLoopMode(AppLoopMode.all);
      return;
    }
    if (_shuffleEnabled) {
      // 随机 → 心动：先恢复原始顺序并关掉循环，再接管队列按推荐续播
      await toggleShuffle();
      await _applyLoopMode(AppLoopMode.off);
      await _setHeartbeatNow(true);
      return;
    }
    switch (_loopMode) {
      case AppLoopMode.off:
        await _applyLoopMode(AppLoopMode.all);
        break;
      case AppLoopMode.all:
        await _applyLoopMode(AppLoopMode.one);
        break;
      case AppLoopMode.one:
        // 单曲循环 → 随机播放
        await _applyLoopMode(AppLoopMode.all);
        await toggleShuffle();
        break;
    }
  }

  /// 长按模式键直选目标播放模式（与 [cyclePlayMode] 走同一条串行切换队列）。
  Future<void> selectPlayMode(PlayerPlayMode target) =>
      _enqueueModeSwitch(() => _selectPlayModeNow(target));

  Future<void> _selectPlayModeNow(PlayerPlayMode target) async {
    if (target == currentPlayMode) return;
    switch (target) {
      case PlayerPlayMode.heartbeat:
        if (_shuffleEnabled) await toggleShuffle();
        await _applyLoopMode(AppLoopMode.off);
        await _setHeartbeatNow(true);
        break;
      case PlayerPlayMode.shuffle:
        if (_heartbeatEnabled) await _setHeartbeatNow(false);
        await _applyLoopMode(AppLoopMode.all);
        if (!_shuffleEnabled) await toggleShuffle();
        break;
      case PlayerPlayMode.off:
      case PlayerPlayMode.all:
      case PlayerPlayMode.one:
        if (_heartbeatEnabled) await _setHeartbeatNow(false);
        if (_shuffleEnabled) await toggleShuffle();
        await _applyLoopMode(switch (target) {
          PlayerPlayMode.off => AppLoopMode.off,
          PlayerPlayMode.one => AppLoopMode.one,
          _ => AppLoopMode.all,
        });
        break;
    }
  }

  Future<void> _applyLoopMode(AppLoopMode mode) async {
    // 循环模式决定"下一首是谁"，预加载结果作废
    _resetCrossfadePrepared();
    _loopMode = mode;
    // just_audio 的 LoopMode 始终保持 off：应用层通过 _handlePlaybackCompleted
    // 完全控制循环行为（one 从头重播、all 列表循环、off 播完即停）。
    // 若设成 one/all，单 source 下 just_audio 会自动循环且不触发 completed，
    // 导致 _handlePlaybackCompleted 不被调用，表现为单曲循环。
    if (_audioService != null) {
      await _audioService.setLoopMode(just_audio.LoopMode.off);
    }
    // 一起听房主：播放模式变化同步房间（cyclePlayMode 的链式调用会产生
    // 连续多次上报，服务端 last-write-wins，可接受）
    onRoomPlayModeChanged?.call(roomPlayModeValue);
    _saveState();
    notifyListeners();
    // 同步到 MediaSession/SMTC：Windows 媒体浮层的循环按钮高亮随 loopMode
    // 变化，切换后立即回写，否则要等下一次切歌/播放态翻转才刷新。
    _updateNotification();
  }

  Future<void> toggleShuffle() async {
    // 列表顺序即将改变，预加载结果作废
    _resetCrossfadePrepared();
    _queueRevision++;
    _shuffleEnabled = !_shuffleEnabled;
    // just_audio 的 shuffleMode 始终保持 false：应用层通过打乱 _playlist
    // （Dart List）控制播放顺序，不依赖 just_audio 的 shuffle。若开启
    // just_audio shuffle，多 source 场景下其内部 advancing 顺序与应用层
    // _currentIndex/_currentSong 不一致。
    if (_audioService != null) {
      await _audioService.setShuffleModeEnabled(false);
    }
    if (_shuffleEnabled) {
      final currentSong = _currentSong;
      final remaining = _playlist
          .where((s) => s.id != currentSong?.id)
          .toList();
      remaining.shuffle();
      // currentSong 可能为 null，使用 collection-if 条件添加
      _playlist = [if (currentSong != null) currentSong, ...remaining];
      _currentIndex = 0;
    } else {
      final currentSong = _currentSong;
      _playlist = List.from(_originalPlaylist);
      if (currentSong != null) {
        _currentIndex = _playlist.indexWhere((s) => s.id == currentSong.id);
        if (_currentIndex < 0) _currentIndex = 0;
      }
    }
    // 一起听房主：播放模式变化同步房间（cyclePlayMode 的链式调用会产生
    // 连续多次上报，服务端 last-write-wins，可接受）
    onRoomPlayModeChanged?.call(roomPlayModeValue);
    _savePlaylistIfChanged();
    notifyListeners();
    // 随机开关也会改变循环按钮语义（随机视作「列表循环+打乱」），同步给 SMTC。
    _updateNotification();
  }

  /// [persist] 为 false 时跳过 SharedPreferences 落盘（常驻音量条拖动中的高频
  /// 路径：每帧写盘没有必要），仅下发到 audio service；松手后由调用方再以
  /// `persist: true` 调一次。默认 true，行为与旧调用方完全一致。
  Future<void> setVolume(double volume, {bool persist = true}) async {
    final target = volume.clamp(0.0, 1.0);
    // Direct PCM 的 unity 音量档：AudioTrack 的 track volume 必须为 1.0，
    // 否则 AudioFlinger 会对样本施加增益、bit-perfect 判定必然不通过。
    // 用户意图先记下（退出该档时恢复），实际按 1.0 下发。
    if (OutputModeCoordinator.instance.forceUnityVolume) {
      OutputModeCoordinator.instance.rememberUserVolume(target);
      _volume = 1.0;
      await _audioService?.setVolume(1.0);
      notifyListeners();
      return;
    }
    _volume = target;
    await _audioService?.setVolume(_volume);
    // 持久化应用内音量（重启保留）
    if (persist) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setDouble('player_volume', _volume);
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> setSpeed(double speed) async {
    _speed = speed.clamp(0.25, 4.0);
    await _audioService?.setSpeed(_speed);
    // 硬解：倍速非 1.0 必须立即让路；回到 1.0 时允许恢复（播放中会挂起到下一首）。
    await AudioOffloadService.instance.refresh(immediate: _speed != 1.0);
    notifyListeners();
  }

  void setAudioQuality(AudioQuality quality) {
    if (_audioQuality == quality) return;
    _audioQuality = quality;
    _prefetchedUrlQuality.clear();
    _actualPlayingQuality = null;
    // 手动切换：写入当前网络对应的音质键（设置页两套音质模型）
    SettingsRepository().setQualityForNetwork(_isWifiNetwork, quality.value);
    notifyListeners();
    _applyQualityToCurrent();
  }

  // ==== 伴唱（伴奏轨）====

  /// 原曲当前应输出的有效音量（单一事实源在 AudioService）。
  ///
  /// 已包含用户音量、伴唱原曲占比、焦点 duck 与**音量均衡负增益衰减**；
  /// 上层暂停淡出收尾、恢复淡入终点必须直接读取此值，避免自行重算漏掉衰减
  /// 导致响歌淡入冲到 100% 后再被压低。
  double get _originalTrackVolume {
    final serviceTarget = _audioService?.activePlaybackVolumeTarget;
    if (serviceTarget is num) return serviceTarget.toDouble();
    return _volume;
  }

  /// 恢复淡入起点：常规 0.01；深衰减使目标低于 0.01 时取目标本身，避免起点过冲。
  double _resumeFadeStartVolume(double targetVolume) {
    if (targetVolume <= 0) return 0.0;
    return targetVolume < 0.01 ? targetVolume : 0.01;
  }

  /// 切换伴唱模式：开启（按当前伴奏来源）或关闭。
  ///
  /// 两种来源：
  /// - [AccompanySource.online]：酷狗匹配另一条伴奏曲目并行播放。要求当前是
  ///   在线歌曲且带 `albumAudioId`（匹配接口的必需入参）。
  /// - [AccompanySource.onDevice]：本机实时分离。**不触网、不要求 albumAudioId**，
  ///   本地歌/匹配不到的在线歌都能用；前提是安装包带模型（`available`）。
  Future<void> toggleAccompany() async {
    // 功能总开关关闭时不响应（按钮已隐藏，这里是防止其它入口/旧状态误触发）。
    if (!SettingsRepository.accompanyFeatureEnabled.value) return;
    if (_accompanyBusy) return;
    if (accompanyActive) {
      await stopAccompany();
      return;
    }
    // 与硬件解码播放互斥：offload 时 PCM 不经过应用进程，分离拿不到样本。
    if (AudioOffloadService.instance.effective) {
      showToast('请先关闭「硬件解码播放」再使用伴唱');
      return;
    }
    // lite 包无端侧分离：来源只可能是在线伴奏，走下面的在线分支。
    if (kStemSeparationAvailable &&
        SettingsRepository.accompanySource.value == AccompanySource.onDevice) {
      await _startOnDeviceAccompany();
      return;
    }
    final song = _currentSong;
    if (song == null || !song.isOnline) {
      showToast('当前歌曲暂不支持伴唱');
      return;
    }
    final mixId = song.albumAudioId;
    if (mixId == null || mixId.isEmpty) {
      showToast('该歌曲暂无伴奏数据');
      return;
    }
    _accompanyBusy = true;
    accompanyLoadingNotifier.value = true;
    try {
      final accompany = await KugouApiClient().getAudioAccompany(
        hash: song.id,
        mixId: mixId,
        // 酷狗 fileName 口径为 "歌手 - 歌名"（无扩展名），作匹配提示
        fileName: '${song.artist} - ${song.displayName}',
      );
      if (accompany == null || !accompany.hasMatch) {
        showToast('未找到匹配的伴奏');
        return;
      }
      final url = await KugouApiClient().getSongUrlWithFallback(
        accompany.hash!,
        quality: _audioQuality.value,
      );
      if (url == null || url.url.isEmpty) {
        showToast('伴奏加载失败');
        return;
      }
      // 伴唱固定为纯伴奏（mix 恒 1.0）：两路同时出声时各自 AudioTrack 的
      // 排队深度不同，媒体位置对齐到 0 也消不掉这层物理延迟差，混音比例
      // 一旦小于 1 就必然听到错位。因此不再提供比例调节。
      final started = await _audioService?.startAccompany(
        url.url,
        mix: AccompanyMix.accompanyOnly,
        position: _position,
        speed: _speed,
      );
      if (started != true) {
        showToast('伴奏加载失败');
        return;
      }
      _accompanyMix = AccompanyMix.accompanyOnly;
      _accompanySongId = song.id;
      accompanyActiveNotifier.value = true;
      notifyListeners();
    } catch (e) {
      // ignore: avoid_print
      print('[Accompany] 开启失败: $e');
      showToast('伴奏加载失败');
    } finally {
      _accompanyBusy = false;
      accompanyLoadingNotifier.value = false;
    }
  }

  /// 开启端侧分离伴唱（第二条途径）。
  ///
  /// 不触网、不依赖 `albumAudioId`：分离作用在**当前正在播的那条轨道**上，
  /// 与原曲来自哪里（在线 / 本地 / 远程）无关。
  ///
  /// 失败原因都要说清楚，因为这几条在用户侧看不出区别：
  /// - 平台不支持（非 Android）；
  /// - 安装包不带模型（公开树 / tv flavor）；
  /// - 原生侧拒绝开启。
  Future<void> _startOnDeviceAccompany() async {
    if (!StemSeparationService.instance.available) {
      showToast('端侧分离不可用（安装包不含模型或平台不支持）');
      return;
    }
    if (_currentSong == null) {
      showToast('当前没有正在播放的歌曲');
      return;
    }
    _accompanyBusy = true;
    accompanyLoadingNotifier.value = true;
    try {
      // 用当前记录的比例（用户上次调过就沿用），而不是硬编码纯伴奏。
      var started =
          await _audioService?.startStemSeparation(mix: _stemMix) ?? false;
      if (!started) {
        // 首次开启可能赶上模型还在加载：再等一次 init 后重试一遍
        final ready = await StemSeparationService.instance.init();
        if (ready) {
          started =
              await _audioService?.startStemSeparation(mix: _stemMix) ?? false;
        }
      }
      if (!started) {
        showToast('端侧分离开启失败');
        return;
      }
      _accompanyStem = true;
      _accompanySongId = _currentSong?.id;
      accompanyActiveNotifier.value = true;
      notifyListeners();
      // 让 offload 立刻让路（它是「分离拿不到 PCM」的另一半保证）
      unawaited(AudioOffloadService.instance.refresh(immediate: true));
    } catch (e) {
      // ignore: avoid_print
      print('[Accompany] 端侧分离开启失败: $e');
      showToast('端侧分离开启失败');
    } finally {
      _accompanyBusy = false;
      accompanyLoadingNotifier.value = false;
    }
  }

  /// 关闭伴唱：停掉伴奏轨 / 关掉端侧分离，原曲音量恢复满值。
  Future<void> stopAccompany() async {
    if (!accompanyActive) return;
    _accompanyMix = null;
    _accompanyStem = false;
    _accompanySongId = null;
    await _audioService?.stopAccompany();
    await _audioService?.stopStemSeparation();
    if (_isDisposed) return;
    accompanyActiveNotifier.value = false;
    notifyListeners();
    unawaited(AudioOffloadService.instance.refresh());
  }

  /// 内部：切歌等场景下静默退出伴唱（不 toast）。
  Future<void> _exitAccompanySilently() async {
    if (!accompanyActive) return;
    _accompanyMix = null;
    _accompanyStem = false;
    _accompanySongId = null;
    await _audioService?.stopAccompany();
    await _audioService?.stopStemSeparation();
    if (_isDisposed) return;
    accompanyActiveNotifier.value = false;
    notifyListeners();
    unawaited(AudioOffloadService.instance.refresh());
  }

  /// 设置 / 取消睡眠定时。
  /// [duration] 为 null 表示取消；非 null 表示 duration 后自动暂停播放。
  void setSleepTimer(Duration? duration) {
    _sleepTimerTicker?.cancel();
    _sleepTimerTicker = null;
    // mode 表达倒计时进行中；到点后的 endOfTrack 等待态由 ticker 分支设置。
    // 「关闭定时」(null) 连同到点等待态与勾选偏好一起清掉。
    _sleepTimerMode = duration == null
        ? SleepTimerMode.off
        : SleepTimerMode.countdown;
    if (duration == null) {
      _stopAfterTimerEnds = false;
      _sleepTimerEndTime = null;
      // notifier 更新延迟到帧后，脱离本地调用所处的路由切换同步帧，
      // 避免与 ModalScope 等 InheritedElement 的 deactivate 竞态（_dependents 断言）
      _scheduleSleepNotifier(null);
      notifyListeners();
      return;
    }
    _sleepTimerEndTime = DateTime.now().add(duration);
    _scheduleSleepNotifier(duration);
    _sleepTimerTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      final end = _sleepTimerEndTime;
      if (end == null) return;
      final left = end.difference(DateTime.now());
      if (left <= Duration.zero) {
        // 到点：勾选了「播完当前歌曲」则不打断，进入等待态；否则照旧暂停
        _sleepTimerTicker?.cancel();
        _sleepTimerTicker = null;
        _sleepTimerEndTime = null;
        _scheduleSleepNotifier(null);
        if (_stopAfterTimerEnds) {
          _sleepTimerMode = SleepTimerMode.endOfTrack;
          notifyListeners();
        } else {
          _sleepTimerMode = SleepTimerMode.off;
          _audioService?.pause();
          notifyListeners();
          // 「结束后减少待机耗电」：到点即走退出序列（回调内先 stopForAppExit
          // 停播落盘，再停本地服务并结束任务），不保留后台播放。
          if (_killBackgroundOnTimerEnd) _triggerSleepTimerExit();
        }
      } else {
        // 每秒只刷新独立通道的剩余时间，不触发全量 notifyListeners
        // （避免所有 watch<PlayerProvider> 的整页/列表项随秒重建）。
        // 值以 post-frame 落地：与可能同时进行的 route 切换（切歌 pop/重建）
        // 解耦，避免 InheritedElement 的 _dependents 断言竞态。
        _scheduleSleepNotifier(left);
      }
    });
    notifyListeners();
  }

  /// 设置 / 取消「定时结束后播完当前歌曲」偏好。
  ///
  /// 启用后：下一个到点的定时不再立即暂停，而是进入
  /// [SleepTimerMode.endOfTrack] 等待态，等定时到点那一刻正在播放的这首
  /// 自然播完再暂停。取消时同时撤销已到点的等待态（回到无定时状态，
  /// 但不打断播放）。
  void setStopAfterCurrentTrack(bool enabled) {
    _stopAfterTimerEnds = enabled;
    if (!enabled && _sleepTimerMode == SleepTimerMode.endOfTrack) {
      _sleepTimerMode = SleepTimerMode.off;
    }
    notifyListeners();
  }

  /// 设置 / 取消「结束后减少待机耗电」偏好（仅内存态）。
  ///
  /// 持久化由定时关闭弹层写入 SettingsRepository；定时本身不跨进程存续，
  /// 内存字段在弹层切换时同步即足够新鲜（冷启动回读见 showSleepTimerSheet）。
  void setKillBackgroundOnTimerEnd(bool enabled) {
    _killBackgroundOnTimerEnd = enabled;
    notifyListeners();
  }

  /// 到点触发「结束后减少待机耗电」的退出序列。
  ///
  /// 回调由壳层注入（见 [onSleepTimerExit]），内部先 stopForAppExit
  /// （停播 + 落盘）再停本地服务并结束任务，Provider 不重复停播。
  /// 未注入时静默跳过，保持原有的仅暂停行为。
  void _triggerSleepTimerExit() {
    final exit = onSleepTimerExit;
    if (exit == null) return;
    // ignore: discarded_futures
    unawaited(exit());
  }

  /// 延迟一帧更新睡眠定时剩余时间 notifier。
  ///
  /// 直接同步赋值会在调用者（bottom sheet onTap 打开/关闭路由）的同步帧内
  /// 触发 ValueListenableBuilder 重建其子树；若该帧恰逢 ModalScope/Theme 等
  /// InheritedElement 被 pop/deactivate，会触发 Flutter 的
  /// `InheritedElement._dependents.isEmpty` 断言。改用 post-frame 回调，
  /// 把通知与路由生命周期帧解耦。
  void _scheduleSleepNotifier(Duration? value) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // 回调可能排到 dispose 之后（定时器刚设置就退出 App / 测试 teardown），
      // 那时 notifier 已失效，赋值会命中 ChangeNotifier 的
      // "used after being disposed" 断言。此处与其余 7 处做法一致：先看弃用标记。
      if (_isDisposed) return;
      sleepTimerRemainingNotifier.value = value;
    });
  }

  Future<void> _applyQualityToCurrent() async {
    final playbackRequest = _issuePlaybackRequest();
    final song = _currentSong;
    if (song == null || !song.isOnline) return;
    if (_audioService == null) return;

    final wasPlaying = _audioService!.playing;
    final savedPosition = _audioService!.position;
    _isResolvingUrl = true;
    _resolveError = null;
    notifyListeners();

    try {
      final apiClient = KugouApiClient();
      final result = await apiClient.getSongUrlWithFallback(
        song.id,
        quality: _audioQuality.value,
        albumId: song.albumId,
        albumAudioId: song.albumAudioId,
      );
      if (!_isPlaybackRequestCurrent(playbackRequest) ||
          _currentSong?.id != song.id) {
        return;
      }

      if (result == null || result.url.isEmpty) {
        _isResolvingUrl = false;
        _resolveError = _resolveErrorText(song);
        notifyListeners();
        return;
      }

      _actualPlayingQuality = result.quality;
      _warnQualityDowngrade(_audioQuality.value, result.quality);
      final resolvedSong = song.copyWith(url: result.url);
      _currentSong = resolvedSong;
      if (_playlist.isNotEmpty && _currentIndex >= 0) {
        _playlist[_currentIndex] = resolvedSong;
      } else {
        _playlist
          ..clear()
          ..add(resolvedSong);
        _currentIndex = 0;
      }
      _isResolvingUrl = false;
      notifyListeners();

      if (_audioService != null) {
        // 同 playOnlinePlaylist:_playlist 中其他歌曲 url 仍为 null,
        // 用 setUrl 只切当前歌曲,避免 just_audio_web 的 null check 异常
        await _setUrlAndPlay(
          result.url,
          seekTo: savedPosition,
          playAfter: wasPlaying,
          playbackRequest: playbackRequest,
        );
      }
    } catch (e) {
      if (!_isPlaybackRequestCurrent(playbackRequest) || _isDisposed) return;
      _isResolvingUrl = false;
      _resolveError = e.toString();
      notifyListeners();
    }
  }

  DateTime? _lastNotificationUpdate;

  void _updateNotificationPosition() {
    if (_isDisposed) return;
    // 拦截条件与平台间隔都收在纯策略里（platform 差异是本节最贵的一条教训）：
    //
    // - **Android**：暂停时不推 + 播放中 30s 一次。原因见下方原注释——系统会
    //   按 elapsed 自己推进通知进度，勤推只会让 SystemUI 高频重建卡片。
    // - **Windows**：1s 一次。SMTC **不会**自己推进时间轴，30s 一次会让播控中心、
    //   任务栏进度条与第三方歌词工具（TaskbarLyrics / AF Media Bar）看到
    //   「冻结 30 秒、然后猛跳一下」，按 Position 取歌词行的工具会一直停在同一句。
    //
    // 判据与间隔统一由 [shouldPushNotificationPosition] / [notificationPositionInterval]
    // 给出，单元测试在 test/core/services/notification_position_gate_test.dart。
    final now = DateTime.now();
    if (!shouldPushNotificationPosition(
      isPlaying: _isPlaying,
      lastPush: _lastNotificationUpdate,
      now: now,
    )) {
      return;
    }
    _lastNotificationUpdate = now;
    // Windows 每秒只走轻量时间轴推送：全量 updateNotification 会触发原生
    // `DisplayUpdater.Update()` 重建媒体卡片，播控中心封面随之每秒闪烁。
    // 其它平台维持全量推送（30s 一次基线校正，系统自己外推进度）。
    // 平台口径用 defaultTargetPlatform，与 notification_position_gate 一致，
    // 避免 Platform.isWindows 在 flutter test 宿主上恒真。
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
      final song = _currentSong;
      if (song == null) return;
      MediaNotificationService.updateNotificationPosition(
        position: _position,
        duration: _duration ?? song.duration,
        isPlaying: _isPlaying,
      );
      return;
    }
    _updateNotification();
  }

  /// 手动选歌无法播放时，弹出提示对话框（提供查看 MV 和评论的入口）。
  /// 通过 [appNavigatorKey] 获取全局 context，不依赖具体 widget 重建。
  void _showUnplayableSongDialog(Song song) {
    final ctx = appNavigatorKey.currentContext;
    if (ctx == null) return;
    showDialog(
      context: ctx,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('歌曲无法播放'),
        content: Text('「${song.displayName}」暂时无法播放，将切换到下一首'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('关闭'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(dialogCtx);
              Navigator.push(
                ctx,
                MaterialPageRoute(builder: (_) => MvPlayerPage(song: song)),
              );
            },
            child: const Text('去看MV'),
          ),
          // 与列表长按菜单同一谓词：本地歌曲开启「关闭本地音乐评论区」时不提供入口
          if (showsCommentsFor(song))
            TextButton(
              onPressed: () {
                Navigator.pop(dialogCtx);
                showSongCommentsSheet(ctx, song);
              },
              child: const Text('看评论'),
            ),
          // 成绩单依赖 album_audio_id（本地歌曲缺席该字段时隐藏入口）
          if (song.albumAudioId != null && song.albumAudioId!.isNotEmpty)
            TextButton(
              onPressed: () {
                Navigator.pop(dialogCtx);
                showSongRankingSheet(ctx, song);
              },
              child: const Text('看成绩单'),
            ),
          // 伴奏匹配同样依赖 album_audio_id（与看成绩单同门控）；
          // 伴唱功能总开关关闭时连入口一起隐藏。
          if (song.albumAudioId != null &&
              song.albumAudioId!.isNotEmpty &&
              SettingsRepository.accompanyFeatureEnabled.value)
            TextButton(
              onPressed: () {
                Navigator.pop(dialogCtx);
                showSongAccompanySheet(ctx, song);
              },
              child: const Text('获取伴奏'),
            ),
        ],
      ),
    );
  }

  /// 预取队列中后续歌曲封面到原生本地缓存（方案B）。
  /// 切歌前把接下来数首的封面下载到缓存，切换时命中缓存秒显，根治封面空档。
  void _prefetchUpcomingCovers() {
    try {
      if (_playlist.isEmpty || _currentIndex < 0) return;
      final urls = <String?>[];
      // 预取接下来 3 首（含环回，贴合常见循环播放）
      for (int i = 1; i <= 3; i++) {
        if (_playlist.length <= 1) break;
        final idx = (_currentIndex + i) % _playlist.length;
        if (idx == _currentIndex) break;
        final s = _playlist[idx];
        // 仅在线歌走网络；本地歌封面本就秒读
        if (s.isOnline) urls.add(s.artworkUri);
      }
      if (urls.isNotEmpty) {
        MediaNotificationService.prefetchCover(urls);
      }
    } catch (_) {}
  }

  void _updateNotification() {
    if (_isDisposed) return;
    final song = _currentSong;
    if (song == null) return;
    // 方案B：切歌后预取队列后续歌曲封面，下一首切换时命中缓存秒显
    _prefetchUpcomingCovers();
    // Check favorite status from FavoritesProvider via global context
    bool isFavorited = false;
    try {
      final ctx = appNavigatorKey.currentContext;
      if (ctx != null) {
        isFavorited = ctx.read<FavoritesProvider>().isFavorite(song.id);
      }
    } catch (_) {}
    _pushNotification(song, isFavorited);
    // 在线歌曲封面偶现失效：原生端每次临时用 HttpURLConnection 下载封面，
    // 覆盖网络波动/防泄漏链失败时 MediaSession 只剩 http ART_URI 而无 bitmap，
    // 锁屏/车机多数只读 bitmap 所以「封面没传过去」。这里优先把已本地缓存的
    // 封面 file:// 路径补发给原生，从源头规避对网络的临时依赖。
    if (song.isOnline &&
        song.artworkUri != null &&
        PlayerProvider.resolveLocalArtworkPath != null) {
      _pushNotificationWithCachedArtwork(song, isFavorited);
    }
    // 同步更新桌面小组件（封面由原生侧从 MediaSession 缓存同步，无需传路径）。
    // 播放模式/收藏态只被概念版 4×1 卡片消费，旧组件忽略。
    HomeWidgetService.updateWidget(
      title: song.displayName,
      artist: song.artist,
      isPlaying: _isPlaying,
      position: _position,
      duration: _duration ?? Duration.zero,
      loopMode: _loopMode.name,
      shuffleEnabled: _shuffleEnabled,
      isFavorited: isFavorited,
    );
  }

  /// 在线歌曲封面优先使用本地缓存路径（由宿主注入的封面读取实现负责缓存）。
  /// 命中后原生端按 file:// 图片直接解码，不依赖网络；未缓存/失败时静默，
  /// 沿用原 artUrl。缓存封面解析是异步 IO，fire-and-forget 不阻塞播放主流程。
  void _pushNotificationWithCachedArtwork(Song song, bool isFavorited) {
    PlayerProvider.resolveLocalArtworkPath!(song.id)
        .then((cached) {
          if (cached == null || cached.isEmpty) {
            // 封面链路日志：本地未缓存封面，沿用原 artUrl
            debugPrint('[PlayerProvider] 封面无本地缓存，沿用原图源');
            return;
          }
          if (_currentSong?.id != song.id) {
            // 封面链路日志：缓存解析完成但已切歌，丢弃避免跨歌错配
            debugPrint(
              '[PlayerProvider] 封面缓存解析完成但已切歌，丢弃 '
              'track=${_diagnosticTrackIdentity(song)}',
            );
            return;
          }
          final url = cached.startsWith('file://') ? cached : 'file://$cached';
          // 封面链路日志：命中本地缓存，改为下发 file:// 封面路径
          debugPrint(
            '[PlayerProvider] 封面命中本地缓存并下发 '
            'track=${_diagnosticTrackIdentity(song)} source=local',
          );
          _pushNotification(song, isFavorited, artUrlOverride: url);
        })
        .catchError((e) {
          // 封面链路日志：缓存封面解析异常，回退原逻辑
          debugPrint('[PlayerProvider] 封面缓存解析异常: $e');
        });
  }

  /// 统一下发通知/MediaSession 元数据。artUrlOverride 非空时优先用作封面源。
  void _pushNotification(
    Song song,
    bool isFavorited, {
    String? artUrlOverride,
  }) {
    final artUrl = artUrlOverride ?? song.artworkUri;
    // 封面链路日志：记录最终下发给原生的封面源（便于区分是否走本地缓存/在线 URL）
    debugPrint(
      '[PlayerProvider] 下发通知封面 '
      'source=${artUrlOverride != null ? 'local' : 'song_metadata'}',
    );
    MediaNotificationService.updateNotification(
      songId: song.id,
      // 使用 displayName 剥离 .mp3 等扩展名，与 _createAudioSource 行为保持一致
      title: song.displayName,
      artist: song.artist,
      artUrl: artUrl,
      // 本地歌曲传递文件路径，供原生侧提取内嵌封面
      fallbackFilePath: song.localPath,
      isPlaying: _isPlaying,
      position: _position,
      // 时长优先级：平台回报的 _duration（最准，含变码率）> Song.duration
      // （曲目元数据自带的总时长）。
      //
      // 为什么必须兜底：切歌瞬间 durationStream 还没给出新值，_duration 是 null；
      // 若向 SMTC 发 0，Windows 侧时间轴要么被跳过、要么 EndTime 停上一首。
      // 第三方任务栏歌词工具从 EndTime 取曲长做歌词候选打分与进度换算，
      // 拿到 0 就取不到词。Song.duration 在在线/本地两侧都有值，是可靠的兜底。
      duration: _duration ?? song.duration,
      desktopLyricEnabled: DesktopLyricService.instance.enabled,
      isFavorited: isFavorited,
      loopMode: _loopMode.name,
      shuffleEnabled: _shuffleEnabled,
      // 专辑/专辑歌手：Windows 侧发布到 SMTC，供第三方任务栏歌词工具做
      // 歌曲身份与歌词匹配（Android 现有实现忽略这两个字段）。
      album: song.album,
      albumArtist: song.artist,
      // 实际倍速：不发时外部工具一律按 1.0x 外推时间轴，倍速播放歌词会漂移。
      playbackRate: _speed,
    );
  }

  /// Public method to refresh notification (called when favorite state changes)
  void refreshNotification() {
    _updateNotification();
  }

  void _recordHistory(Song song) {
    HistoryRepository().addHistory(song);
  }

  just_audio.UriAudioSource _createAudioSource(Song song) {
    // 在线歌曲 / WebDAV 用 url 流式播放；本地 / FTP 用已下载的本地路径。
    // 远程歌曲的 localPath 可能为 null（WebDAV），用旧写法会得到空 URL。
    final playbackUrl = resolvePlaybackUrlForSource(song);
    // 远程歌曲鉴权头：仅 WebDAV 且配置缓存命中时非空（经 just_audio 本地代理附加）
    final headers = buildPlaybackHeaders(
      remoteType: song.remoteType,
      remoteSourceId: song.remoteSourceId,
    );
    // 本地歌曲的 artworkUri 是 local:// 或 content:// 格式，
    // just_audio 无法加载这些 URI 作为封面；系统通知封面由
    // AudioPlaybackService 通过 fallbackFilePath 提取内嵌封面处理
    final effectiveArtUri = song.isOnline && song.artworkUri != null
        ? Uri.parse(song.artworkUri!)
        : null;
    if (kIsWeb) {
      return createAudioSourceWeb(
        id: song.id,
        url: playbackUrl ?? '',
        // 使用 displayName 剥离 .mp3 等扩展名，避免系统通知栏/锁屏显示后缀
        title: song.displayName,
        artist: song.artist,
        album: song.album,
        artUri: effectiveArtUri,
        headers: headers,
      );
    }
    return createAudioSource(
      id: song.id,
      url: playbackUrl ?? '',
      // 使用 displayName 剥离 .mp3 等扩展名，避免系统通知栏/锁屏显示后缀
      title: song.displayName,
      artist: song.artist,
      album: song.album,
      artUri: effectiveArtUri,
      headers: headers,
    );
  }

  /// 把 [Song] 转为可播放的 `file://` 或绝对路径 URL。
  ///
  /// **关键**：本地音乐在 MediaStore 中以 `content://media/...` 形式存在，
  /// 而 `just_audio.setUrl` 不支持 `content://` 协议，会导致
  /// "播放没声音"。这里通过原生 MethodChannel 把 `content://` 解析为
  /// 真实文件路径（命中 MediaStore.DATA 字段或拷贝到 App 缓存）。
  ///
  /// 解析结果会回写到 song 的 `localPath`（去掉 `content://` 前缀后的真实路径），
  /// 后续切歌/重播时无需重新解析。
  Future<String?> _resolvePlaybackUrl(
    Song song, {
    int? playbackRequest,
    bool playAfter = true,
  }) async {
    final timer = Stopwatch()..start();
    _logPlaybackEvent(
      'source.resolve.begin',
      request: playbackRequest ?? _diagnosticPlaybackRequest,
      song: song,
      source: song.isOnline ? 'online' : 'local',
    );
    try {
      if (Platform.isWindows &&
          !song.isOnline &&
          playbackRequest != null &&
          await _removeMissingLocalSong(
            song,
            playbackRequest,
            playAfter: playAfter,
          )) {
        _logPlaybackEvent(
          'source.resolve.end',
          request: playbackRequest,
          song: song,
          elapsed: timer.elapsed,
          outcome: 'local_missing_removed',
        );
        return null;
      }
      final resolved = await _resolvePlaybackUrlImpl(song);
      _logPlaybackEvent(
        'source.resolve.end',
        request: playbackRequest ?? _diagnosticPlaybackRequest,
        song: song,
        source: song.isOnline ? 'online' : 'local',
        elapsed: timer.elapsed,
        outcome: resolved == null || resolved.isEmpty
            ? 'unavailable'
            : 'resolved',
      );
      return resolved;
    } catch (error) {
      _logPlaybackEvent(
        'source.resolve.end',
        request: playbackRequest ?? _diagnosticPlaybackRequest,
        song: song,
        source: song.isOnline ? 'online' : 'local',
        elapsed: timer.elapsed,
        outcome: 'exception',
        error: error,
      );
      rethrow;
    }
  }

  /// 仅确认 Windows 本机文件的“不存在”错误；离线网络盘、未挂载磁盘、
  /// SAF/远程源和权限错误均保留，不能将“暂时读不到”当作删除。
  Future<bool> _isMissingWindowsLocalFile(Song song) async {
    if (!Platform.isWindows ||
        song.isOnline ||
        song.remoteType != SongRemoteType.none)
      return false;
    final raw = song.localPath;
    if (raw == null || raw.isEmpty) return false;
    String path;
    try {
      path = raw.startsWith('file:')
          ? Uri.parse(raw).toFilePath(windows: true)
          : raw;
    } on FormatException {
      return false;
    } on UnsupportedError {
      return false;
    }
    // UNC/无盘符路径不作自动移除，避免网络或挂载状态变化导致误删队列。
    if (!RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(path)) return false;
    try {
      final file = await File(path).open();
      await file.close();
      return false;
    } on FileSystemException catch (error) {
      final code = error.osError?.errorCode;
      if (code != 2 && code != 3) return false;
      return Directory(path.substring(0, 3)).exists();
    }
  }

  /// 缺失歌曲只从播放队列移除；库索引和磁盘文件不动。
  /// 使用新播放请求续播，让旧解析/恢复流程自然取消，避免重复切歌。
  Future<bool> _removeMissingLocalSong(
    Song song,
    int request, {
    required bool playAfter,
  }) async {
    if (!await _isMissingWindowsLocalFile(song)) return false;
    if (!_isPlaybackRequestCurrent(request) || _currentSong?.id != song.id)
      return true;
    final revision = _queueRevision;
    final snapshot = List<Song>.from(_playlist);
    final missing = <String>{song.id};
    for (final item in snapshot) {
      if (missing.contains(item.id)) continue;
      if (await _isMissingWindowsLocalFile(item)) missing.add(item.id);
    }
    if (!_isPlaybackRequestCurrent(request) || revision != _queueRevision)
      return true;
    final nextIndex = snapshot
        .take(_currentIndex)
        .where((s) => !missing.contains(s.id))
        .length;
    _issuePlaybackRequest();
    _playlist.removeWhere((s) => missing.contains(s.id));
    _originalPlaylist.removeWhere((s) => missing.contains(s.id));
    _queueRevision++;
    _resetCrossfadePrepared();
    _isResolvingUrl = false;
    _logPlaybackEvent(
      'queue.local_missing',
      request: request,
      song: song,
      outcome: 'removed',
      resources: {'removedSongs': missing.length},
    );
    if (_playlist.isEmpty) {
      await clearPlaylist();
    } else {
      // 先保存干净队列；新当前曲及游标由 playSongAt 同步并持久化。
      _savePlaylistIfChanged();
      await playSongAt(
        nextIndex.clamp(0, _playlist.length - 1),
        autoPlay: playAfter,
      );
    }
    return true;
  }

  Future<String?> _resolvePlaybackUrlImpl(Song song) async {
    // 远程歌曲：WebDAV 直接返回 HTTP URL（播放时由 _createAudioSource 附加鉴权头）；
    // FTP 需先按需下载到本地缓存（just_audio 不支持 ftp://）。
    if (song.remoteType == SongRemoteType.webdav) return song.url;
    if (song.remoteType == SongRemoteType.ftp) {
      final cfg = RemoteStorageRepository.peekConfig(song.remoteSourceId);
      if (cfg == null) return null;
      final cache = await RemoteDownloadCache.create(config: cfg);
      final cached = await cache.ensureDownloaded(
        cfg.id,
        _remotePathFromUrl(song.url),
      );
      return (cached == null || cached.isEmpty)
          ? null
          : Uri.file(cached).toString();
    }
    if (song.isOnline) return song.url;
    final raw = song.localPath;
    if (raw == null || raw.isEmpty) return null;
    // 非 content:// 协议：直接当本地路径用（兼容旧的绝对路径/SMB 路径等）
    if (!raw.startsWith('content://')) {
      // just_audio 的 setUrl / AudioSource.uri 需要完整的 URI，
      // 裸路径 /storage/emulated/0/... 会导致 "No host specified in URI" 错误。
      // 这里把绝对路径转换为 file:// URI。
      //
      // Windows 端注意：绝对路径形如 `C:\Music\a.mp3`，**不以 `/` 开头**。
      // 只判`startsWith('/')` 会把裸盘符路径原样丢给 setUrl，just_audio_windows
      // （WinRT MediaPlayer）解析不了 → Windows 本地音乐全部打不开。
      if (raw.startsWith('/') || looksLikeWindowsAbsolutePath(raw)) {
        return Uri.file(raw).toString();
      }
      return raw;
    }
    try {
      final resolved = await MediaStoreService.resolveLocalPath(raw);
      if (resolved == null || resolved.isEmpty) {
        debugPrint('[PlayerProvider] 解析本地内容 URI 失败');
        return null;
      }
      // resolved 是真实文件路径，同样需要转换为 file:// URI
      if (resolved.startsWith('/') || looksLikeWindowsAbsolutePath(resolved)) {
        final fileUri = Uri.file(resolved).toString();
        debugPrint('[PlayerProvider] 本地内容 URI 解析完成');
        return fileUri;
      }
      debugPrint('[PlayerProvider] 本地内容 URI 解析完成');
      return resolved;
    } catch (e) {
      debugPrint('[PlayerProvider] resolvePlaybackUrl 异常: ${e.runtimeType}');
      return null;
    }
  }

  /// 批量解析一组本地音乐（仅对 `content://` URI 调用原生 MethodChannel）。
  ///
  /// 用于在 `appendPlaylist` / `insertAfterCurrent` / `removeFromPlaylist` 等
  /// 一次性构建多 source 的入口，避免对每首歌的 `content://` 漏解析而传给
  /// `just_audio` 导致"播放没声音"。
  ///
  /// 在线歌曲保持原样不动。解析失败的本地歌曲保留原 `content://`（让上层
  /// `setPlaylist` 静默失败，避免阻塞整体流程）。
  Future<List<Song>> _resolveLocalPathsForBatch(List<Song> songs) async {
    final result = <Song>[];
    for (final song in songs) {
      if (song.isOnline) {
        result.add(song);
        continue;
      }
      // 远程歌曲走统一解析：WebDAV 返回 url（播放时附加鉴权头，无需改字段）；
      // FTP 触发按需下载并把下载到的本地路径回写 localPath。
      if (song.remoteType != SongRemoteType.none) {
        final resolved = await _resolvePlaybackUrl(song);
        if (resolved != null && resolved.isNotEmpty) {
          result.add(
            song.remoteType == SongRemoteType.webdav
                ? song
                : song.copyWith(localPath: resolved),
          );
        } else {
          result.add(song);
        }
        continue;
      }
      final raw = song.localPath;
      if (raw == null || raw.isEmpty) {
        result.add(song);
        continue;
      }
      // 非 content:// 的裸路径也需要转换为 file:// URI
      if (!raw.startsWith('content://')) {
        if (raw.startsWith('/') && !raw.startsWith('file://')) {
          result.add(song.copyWith(localPath: Uri.file(raw).toString()));
        } else {
          result.add(song);
        }
        continue;
      }
      final resolved = await _resolvePlaybackUrl(song);
      if (resolved != null && resolved != raw) {
        result.add(song.copyWith(localPath: resolved));
      } else {
        result.add(song);
      }
    }
    return result;
  }

  /// 监听自身 notifyListeners：检测 currentSong 变化时推送 Lyricon。
  ///
  /// PlayerProvider 没有专门的切歌回调（playSong / next / previous / playSongAt
  /// 等多处都会切歌），用 addListener 监听自身是最小侵入方式。
  /// 每次 notifyListeners（含 position tick）都会触发本方法，但首行 short-circuit
  /// 仅做一次字符串比较，开销可忽略。
  void _handleLyriconSongChange() {
    if (!LyriconProviderService.instance.enabled) return;
    final song = _currentSong;
    // 去重键必须包含元数据，不能只用 id：
    // 一起听跟随端起播只有 hash，标题先被推成「未知歌曲」；随后富化回写
    // （updateCurrentSongMetadata，**id 不变**）若仅比 id 就会被拦掉，
    // Lyricon 永久停在占位标题。加入 title/artist/cover 后，元数据一变即重推；
    // 同时 position tick 场景三者均不变，原有防抖语义不受影响。
    final sig = buildLyriconSongSignature(song);
    // 签名相同（含都为 null）则不处理，避免高频 tick 触发重复推送
    if (sig == _lastLyriconSongSig) return;
    _lastLyriconSongSig = sig;
    _pushLyriconSongChange(song);
  }

  // 记录上次的 enabled 状态，只在 disabled→enabled 边界触发重推，
  // 避免断开/超时等保持 enabled 的事件反复触发歌词重推
  bool _lyriconWasEnabled = false;

  /// 歌词源面板应用/恢复版本后：清掉推送去重键，让词幕重取新版本歌词。
  ///
  /// 身份比对放在异步块里（本地歌曲要先等匹配记忆就绪），不一致时不打扰。
  void _handleLyricSelectionChanged() {
    final song = _currentSong;
    if (song == null) return;
    final changed = LyricSelectionController.instance.identity;
    if (changed == null || changed.isEmpty) return;
    unawaited(() async {
      try {
        await SongMatchRepository().ensureLoaded();
      } catch (_) {
        // 匹配记忆不可用时按无匹配口径比对
      }
      if (_isDisposed) return;
      final identity = resolveLyricIdentity(
        song,
        match: matchInfoForSong(song),
      );
      if (identity.key != changed) return;
      _lastLyriconSongSig = null;
      _handleLyriconSongChange();
    }());
  }

  /// 上次 Lyricon 连接状态（用于检测「断开 → 重连成功」边界，重推当前歌曲）。
  LyriconConnectionState _lastLyriconState = LyriconConnectionState.disabled;

  /// Lyricon 状态变化时：
  /// - enabled 从 false→true（auto_restored / connected）→ 重置 _lastLyriconSongSig 重推。
  /// - 首次连接和断开重连进入 connected 时均补推，避免连接前的首曲推送丢失。
  void _handleLyriconEnabledChanged() {
    final enabled = LyriconProviderService.instance.enabled;
    final state = LyriconProviderService.instance.state;
    if (enabled && !_lyriconWasEnabled) {
      _lyriconWasEnabled = true;
      _lastLyriconState = state;
      _lastLyriconSongSig = null;
      _lastLyriconPositionPushAt = null;
      _handleLyriconSongChange();
    } else if (!enabled) {
      _lyriconWasEnabled = false;
      _lastLyriconState = LyriconConnectionState.disabled;
    } else if (_lastLyriconState != state) {
      _lastLyriconState = state;
      if (state == LyriconConnectionState.connected) {
        debugPrint('[LyriconDebug] connection ready: repush current song');
        _lastLyriconSongSig = null;
        _handleLyriconSongChange();
      }
    }
  }

  /// 拉取歌词 → 解析 → 推送 Lyricon onSongChanged。
  ///
  /// 参考 [DesktopLyricService._onTick] / [_fetchLyricFor] 的模式：
  /// - 通过 appNavigatorKey.currentContext 拿 KugouProvider
  /// - 调 kugou.getLyric 拉 LRC（Task 15 双请求会同时拉 KRC）
  /// - 统一走 parseLyricOffMainThread（内部 LyricParserChain.parse 自动识别
  ///   KRC/LRC/纯文本，超 32KB 移入 isolate）
  /// - 推送 LyriconProviderService.instance.onSongChanged
  ///
  /// 竞态处理：每次切歌自增 _lyriconFetchToken，异步结果过期则丢弃，
  /// 避免快速切歌时旧歌词覆盖新歌词。
  Future<void> _pushLyriconSongChange(Song? song) async {
    if (!LyriconProviderService.instance.enabled) return;
    final token = ++_lyriconFetchToken;
    try {
      List<LyricLine> lines = const [];
      if (song != null) {
        // 这首歌自己的匹配记录：hash 精确检索 + 单曲偏好「使用在线歌词」
        // 云盘歌曲同样可持有匹配记忆（云盘 hash 非官方 hash）
        await SongMatchRepository().ensureLoaded();
        final matchInfo = matchInfoForSong(song);
        final preferOnlineLyrics = matchInfo?.preferOnlineLyrics == true;
        // 歌词身份统一派生（手动选版以同一身份为键，与播放页/桌面歌词同源）
        final identity = resolveLyricIdentity(song, match: matchInfo);

        // 本地歌曲优先读取内嵌歌词；单曲偏好开启时跳过，直接走在线。
        // 云盘歌曲无本地文件，跳过内嵌读取。
        if (!song.isOnline && !song.isCloud && !preferOnlineLyrics) {
          final localPath = song.localPath;
          if (localPath != null && localPath.isNotEmpty) {
            String filePath = localPath;
            if (filePath.startsWith('file://')) {
              filePath = Uri.parse(filePath).toFilePath();
            }
            final embedded = song.localLyrics?.isNotEmpty == true
                ? song.localLyrics
                : await LocalLyricLoader.loadForAudioAsync(filePath);
            if (embedded != null && embedded.isNotEmpty) {
              lines = await parseLyricOffMainThread(embedded);
            }
          }
        }

        // 内嵌歌词为空（或偏好在线）时从酷狗 API 获取
        if (lines.isEmpty) {
          final ctx = appNavigatorKey.currentContext;
          if (ctx != null && ctx.mounted) {
            try {
              final kugou = ctx.read<KugouProvider>();
              // 歌词身份由 LyricIdentity 统一派生：与播放页/桌面歌词同源，
              // 用户手动选的版本才对 Lyricon 推送同样生效。
              final lyric = await kugou.getLyric(
                identity.hash,
                songName: identity.searchName,
                fmt: 'lrc',
                localIdentity: identity.localIdentity,
                durationMs: identity.durationMs,
                albumAudioId: identity.albumAudioId,
              );
              if (token != _lyriconFetchToken) return;
              final text = lyric?.displayLyric;
              final translationText = lyric?.translatedContent;
              final romaText = lyric?.romaContent;
              if (text != null && text.isNotEmpty) {
                // 与本地内嵌歌词分支一致：统一走 parseLyricOffMainThread，
                // 超长 KRC（含翻译/罗马音可达上百 KB）移入 isolate，避免切歌瞬间卡主线程。
                lines = await parseLyricOffMainThread(
                  text,
                  translationText: translationText,
                  romaText: romaText,
                );
              }
            } catch (_) {}
          }
        }
      }
      if (token != _lyriconFetchToken) return;
      // 传入当前播放进度和状态，让 Lyricon 能立即触发歌词渲染
      // （Lyricon 推荐调用顺序：setSong → setPosition → setPlaybackState）
      await LyriconProviderService.instance.onSongChanged(
        song,
        lines,
        positionMs: _position.inMilliseconds,
        isPlaying: _isPlaying,
      );
      // onSongChanged 已带当前位置，刷新周期推送节流时间戳。
      _lastLyriconPositionPushAt = DateTime.now();
    } catch (_) {}
  }

  /// —— CSCC：进程终止前的兜底结算 ——
  ///
  /// 缺口：`PlaybackDurationTracker` 是**纯内存**的，进程一退，当前这段未上报的
  /// 收听时长就永久丢失（此前 `dispose()` 与生命周期回调都只保存播放状态、不上报）。
  ///
  /// **为何不在 `paused` / `inactive` 触发**：本应用是音乐播放器，UI 退到后台后音乐
  /// **继续播放**（前台服务保活，且项目没有「后台播放」开关）。若在 paused 上报 `end`，
  /// 会把**正在进行**的收听错误切断，而音乐仍在播、tracker 已被清空 →
  /// 后续时长反而全部丢失。故只在 `detached`（引擎即将销毁）与 `dispose()` 触发。
  ///
  /// 局限：这是**尽力而为**。上报需经 Dart → 本地 Rust 服务 → 酷狗上游两跳，
  /// 进程若被立即杀死，请求可能来不及发出。要彻底消除丢失需周期性 checkpoint，
  /// 但那会碎片化片段，且缺少合适的 `state` 语义（参考实现只文档化了「完整播放」）。
  void _flushListenReportOnExit() {
    final tracker = ListenReportService.instance.tracker;
    if (tracker.isTracking) {
      // ignore: discarded_futures
      ListenReportService.instance.onSongEnded(
        reason: PlaybackEndReason.stopped,
      );
    }
    // 云端播放历史同样在退出前结账：阈值内直接上传，失败落 pending 队列
    // （持久化，下次启动补传），进程被杀也不丢记录。
    // ignore: discarded_futures
    PlayHistorySyncService.instance.onSongEnded(
      reason: PlaybackEndReason.stopped,
    );
    // 听歌统计同样在退出前结账：段只在内存里，不结算这次收听就永久丢失
    // （本地库写入无网络跳数，比上报链路更容易赶在进程退出前落地）。
    // ignore: discarded_futures
    ListenStatsRecordService.instance.onSongEnded(
      reason: PlaybackEndReason.stopped,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _logPlaybackEvent(
      'app.state',
      request: _diagnosticPlaybackRequest,
      song: _currentSong,
      outcome: state.name,
    );
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _isAppBackgrounded = true;
      _idleKeepaliveEligible = state == AppLifecycleState.paused;
      if (_idleKeepaliveEligible) {
        _syncIdleKeepaliveStopTimer();
      } else {
        _idleKeepaliveStopTimer?.cancel();
        _idleKeepaliveStopTimer = null;
        _idleKeepaliveStopTimerGeneration++;
      }
      // App 进入后台或即将被杀死，立即保存播放状态
      _saveState();
      _saveDebounce?.cancel();
      // 播放历史防抖落盘兜底：后台时把内存中的历史/计数立即写盘
      HistoryRepository().flush();
      // 后台失败兜底：切歌失败（挂后台网络受限）时启动周期重试，网络恢复即续播
      _startRetryFailedTimer();
      // 仅 detached（进程即将终止）才结算收听段。
      // paused / inactive 时音乐仍在后台播放，此处结算会把正在进行的收听错误切断。
      if (state == AppLifecycleState.detached) {
        _flushListenReportOnExit();
      }
    } else if (state == AppLifecycleState.resumed) {
      // 回到前台：停止兜底定时器，立即重试一次失败的当前歌曲
      _isAppBackgrounded = false;
      _idleKeepaliveEligible = false;
      _idleKeepaliveStopTimer?.cancel();
      _idleKeepaliveStopTimer = null;
      _idleKeepaliveStopTimerGeneration++;
      _stopRetryFailedTimer();
      _retryFailedPlayback();
    }
  }

  Future<void> _syncIdleKeepaliveStopTimer() async {
    final generation = ++_idleKeepaliveStopTimerGeneration;
    _idleKeepaliveStopTimer?.cancel();
    _idleKeepaliveStopTimer = null;
    if (_isPlaying || !_idleKeepaliveEligible || _isDisposed) return;
    final prefs = await SharedPreferences.getInstance();
    final minutes = prefs.getInt('settings_idle_keepalive_stop_minutes') ?? 10;
    if (generation != _idleKeepaliveStopTimerGeneration ||
        minutes <= 0 ||
        _isPlaying ||
        !_idleKeepaliveEligible ||
        _isDisposed) {
      return;
    }
    _idleKeepaliveStopTimer = Timer(Duration(minutes: minutes), () async {
      if (generation != _idleKeepaliveStopTimerGeneration ||
          _isPlaying ||
          !_idleKeepaliveEligible ||
          _isDisposed) {
        return;
      }
      await MediaNotificationService.hideNotification();
    });
  }

  void refreshIdleKeepaliveStopTimer() {
    _syncIdleKeepaliveStopTimer();
  }

  @override
  void notifyListeners() {
    if (_isDisposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _logPlaybackResourceSnapshot();
    _isDisposed = true;
    _idleKeepaliveStopTimer?.cancel();
    _idleKeepaliveStopTimer = null;
    _idleKeepaliveStopTimerGeneration++;
    _playbackDiagnosticSampleTimer?.cancel();
    _playbackDiagnosticSampleTimer = null;
    _invalidatePlaybackRequest(
      source: _PlaybackRequestCancellationSource.providerDispose,
    );
    // 进程即将销毁：兜底结算当前收听段（详见 _flushListenReportOnExit）。
    // 放在最前 —— 后续会取消各订阅、dispose notifier，先结算更安全。
    _flushListenReportOnExit();
    _saveState(); // 退出时立即保存
    _saveDebounce?.cancel();
    _connectivitySub?.cancel();
    _connectivitySub = null;
    _stopRetryFailedTimer();
    WidgetsBinding.instance.removeObserver(this);
    removeListener(_handleLyriconSongChange);
    removeListener(_handleListenReportSongChange);
    LyriconProviderService.instance.removeListener(
      _handleLyriconEnabledChanged,
    );
    LyricSelectionController.instance.removeListener(
      _handleLyricSelectionChanged,
    );
    if (_outputModeListener != null) {
      OutputModeCoordinator.instance.removeListener(_outputModeListener!);
      _outputModeListener = null;
    }
    // 硬解服务注销：单例持有本 provider 的回调闭包，不摘除会把 provider 钉住。
    AudioOffloadService.instance.removeListener(_onOffloadChanged);
    SpectrumService.instance.onCaptureStateChanged = null;
    _positionSubscription?.cancel();
    _durationSubscription?.cancel();
    _playingSubscription?.cancel();
    _playerStateSubscription?.cancel();
    _sequenceStateSubscription?.cancel();
    _playerErrorSubscription?.cancel();
    _speedSubscription?.cancel();
    _crossfadeSubscription?.cancel();
    _crossfadeSubscription = null;
    _playStartGraceTimer?.cancel();
    _playStartGraceTimer = null;
    _sleepTimerTicker?.cancel();
    _sleepTimerTicker = null;
    sleepTimerRemainingNotifier.dispose();
    positionNotifier.dispose();
    crossfadeActiveNotifier.dispose();
    automixHintNotifier.dispose();
    accompanyActiveNotifier.dispose();
    accompanyLoadingNotifier.dispose();
    // 摘掉注册到 AudioService 的自动恢复回调，避免销毁后的 provider 被闭包钉住。
    final service = _audioService;
    if (service is AudioService && service.autoResumeRequest != null) {
      service.autoResumeRequest = null;
    }
    super.dispose();
  }
}

class AudioServiceLoader {
  static Future<dynamic> Function()? _testOverride;

  /// 测试入口：注入替代加载器（传 null 清空），避免宿主环境实际构造
  /// just_audio（Windows 上加载平台实现可能挂起）。生产环境恒为 null。
  @visibleForTesting
  static void setTestOverride(Future<dynamic> Function()? loader) {
    _testOverride = loader;
  }

  static Future<dynamic> load() async {
    final override = _testOverride;
    if (override != null) return override();
    return AudioService();
  }
}

/// 选择「流式 source」使用的播放 URL（纯逻辑，便于单测回归）。
///
/// - 在线歌曲 / WebDAV：直接用 `song.url` 流式播放
///   （WebDAV 的 `localPath` 无意义，为空会得到空 URL 导致播放失败）；
/// - 本地 / FTP：优先已下载的本地路径 `localPath`，回退 `song.url`。
@visibleForTesting
String? resolvePlaybackUrlForSource(Song song) {
  return song.isOnline || song.remoteType == SongRemoteType.webdav
      ? song.url
      : song.localPath ?? song.url;
}

/// 从远程歌曲 URL 提取远程绝对路径（ftp://host:port/a/b.mp3 → /a/b.mp3）。
///
/// FTP 的 RETR 需要服务器上的绝对路径，`Uri.parse` 的 `path` 恰好满足
/// （如 `ftp://h:21/music/a.mp3` → `/music/a.mp3`）。
String _remotePathFromUrl(String? url) {
  if (url == null || url.isEmpty) return '';
  final parsed = Uri.tryParse(url);
  if (parsed == null) return '';
  return parsed.path.isEmpty ? '/' : parsed.path;
}

just_audio.UriAudioSource createAudioSourceWeb({
  required String id,
  required String url,
  required String title,
  String? artist,
  String? album,
  Uri? artUri,
  Map<String, String>? headers,
}) {
  return createAudioSource(
    id: id,
    url: url,
    title: title,
    artist: artist,
    album: album,
    artUri: artUri,
    headers: headers,
  );
}

/// 判断持久化状态恢复出的歌曲是否应跳过。
///
/// 只针对外部调用歌曲（id 前缀 `external_`）：其 `localPath` 指向私有缓存拷贝，
/// 文件可能已被缓存清理（见维护要点）或系统清空，恢复会得到无法播放的
/// 「幽灵歌曲」。在线歌曲的 URL 过期、普通本地歌曲被删除均为既有容忍场景，
/// 保持原行为不扩大变更面。
bool shouldSkipRestoredSong(Song song) {
  if (song.isOnline) return false;
  if (!song.id.startsWith('external_')) return false;
  final path = song.localPath;
  return path == null || path.isEmpty || !File(path).existsSync();
}

/// 队列末尾「切不动下一首」的提示判定（供 [PlayerProvider.next] 使用）。
///
/// 列表循环会绕回队首、单曲循环会重播当前曲，两者都不存在「切不动」，
/// 故只有非循环模式（off）下已停在最后一首时才提示。
///
/// [loopMode] 取 `AppLoopMode.name`（'off' / 'one' / 'all'）。
bool shouldHintQueueEnd({
  required String loopMode,
  required int currentIndex,
  required int playlistLength,
}) {
  if (loopMode != 'off') return false;
  if (playlistLength <= 0) return false;
  return currentIndex >= playlistLength - 1;
}

/// 构造 Lyricon 推送的去重签名（`null` 表示无当前歌）。
///
/// **为什么签名必须含元数据而不只是 id**：一起听跟随端起播时只有 hash 身份，
/// `RoomSong.toSong()` 把空标题兜底成「未知歌曲」先推给了 Lyricon；真实元数据
/// 由后台富化补齐后经 `updateCurrentSongMetadata` 回写，而该回写**刻意保持 id
/// 不变**（避免打断播放）。若去重只看 id，这次回写会被判为「无变化」直接拦掉，
/// Lyricon 就会整首歌停在占位标题。
///
/// 用 `\u0000` 作分隔符：它是不会出现在正常歌曲元数据里的控制字符，
/// 避免「标题结尾 + 歌手开头」拼出与其他歌相同的串而产生误判。
String? buildLyriconSongSignature(Song? song) {
  if (song == null) return null;
  return '${song.id}\u0000${song.title}\u0000${song.artist}\u0000'
      '${song.artworkUri ?? ''}';
}

/// Lyricon 周期位置推送的墙钟节流判定：首次放行，之后满 1s 才放行。
///
/// 墙钟回拨（elapsed 为负）时也放行，避免系统校时后长时间不推送。
/// 单独抽成纯函数便于单测锁住 1s 门限（2s 会让第三方歌词肉眼发涩，不要降）。
bool shouldPushLyriconPosition(DateTime now, DateTime? lastPushAt) {
  if (lastPushAt == null) return true;
  final elapsed = now.difference(lastPushAt);
  return elapsed.isNegative || elapsed >= kLyriconPositionPushInterval;
}

/// Lyricon 位置兜底校正周期：原生 Auto PlaybackState 会插值平滑，1s 足够。
const Duration kLyriconPositionPushInterval = Duration(seconds: 1);

/// 判定是否为 Windows 绝对路径（盘符 `C:\` / `C:/`，或 UNC `\\server\share`）。
///
/// 用于本地音乐播放 URL 构造：`just_audio` 的 `setUrl` 需要带 scheme 的完整 URI，
/// 裸路径会失败。Android 路径 `/storage/emulated/0/...` 以 `/` 开头即可识别，
/// 但 Windows 路径 `C:\Music\a.mp3` **不以 `/` 开头** —— 只判 `startsWith('/')`
/// 会让裸盘符路径直接进 `setUrl`，导致 Windows 端本地音乐全部"打不开"。
///
/// 刻意不引入 `dart:io` 的 [Platform]：本函数需在纯 Dart 单测里直接验证，
/// 且 Android 侧读到盘符形态本身就是异常数据，交给 [Uri.file] 也不会更糟。
///
/// 公开可见是为了让 `test/providers/player_provider_windows_local_url_test.dart`
/// 锁住该判定 —— 它一旦回退成只看 `/` 开头，Windows 本地音乐立刻全废。
bool looksLikeWindowsAbsolutePath(String path) {
  if (path.length >= 3 &&
      path[1] == ':' &&
      (path[2] == kBackslash || path[2] == '/') &&
      _isAsciiLetter(path.codeUnitAt(0))) {
    return true;
  }
  // UNC：\\server\share
  return path.startsWith(kUncPrefix);
}

/// 反斜杠字符常量（避免在文档注释里出现裸反斜杠导致的转义歧义）。
const String kBackslash = '\\';

/// UNC 前缀 `\\`。
const String kUncPrefix = '\\\\';

bool _isAsciiLetter(int codeUnit) =>
    (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
    (codeUnit >= 0x61 && codeUnit <= 0x7A);
