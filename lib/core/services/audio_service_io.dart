import 'dart:async';

import 'music_haptics_service.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        debugPrint,
        defaultTargetPlatform,
        kIsWeb,
        visibleForTesting;
import 'package:just_audio/just_audio.dart';
import 'package:audio_session/audio_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diagnostic_logger.dart';
import '../../services/kugou_api/kugou_models.dart'
    show loudnessForUrl, warmLoudnessCache;
import 'automix/automix_planner.dart';
import 'automix/automix_phase_lock.dart';
import 'accompany_mix.dart';
import 'stem_separation_service.dart';
import 'playback_command_dispatcher.dart';
import 'volume_normalization_service.dart';

/// 短暂失去音频焦点（如来电、语音助手等临时中断）时的处理策略。
enum AudioFocusInterruptionMode {
  /// 保持当前音量与播放状态：不暂停、不降音量、不做任何响应。
  keepPlaying,

  /// 暂停播放，重新获得焦点后自动恢复（仅恢复被中断打断的播放，不覆盖用户主动暂停）。
  pauseAndResume,

  /// 临时降低音量（降到 [AudioService] 的 duck 音量），重新获得焦点后恢复原音量。
  duckAndRestore,
}

/// 原生进程级焦点策略（与 AudioFocusManager.FocusPolicy 一一对应，P1-1 收敛）。
enum FocusPolicy {
  /// Media3 默认行为（保留备查；当前用户模式不再映射到它）。
  native,

  /// 只转发原始焦点事件、原生只记账本，不执行 player command、不 abandon；
  /// 暂停 / 保持 / 恢复全部由 Dart 层唯一执行者完成。
  dartManaged,

  /// 不申请焦点（原「忽略音频焦点」：不 request、不持有、不响应内置处理）。
  ignore,
}

/// 纯函数：按「是否忽略焦点 + 中断模式」映射原生进程级焦点策略。
///
/// 无副作用、不触碰播放器，便于单测；与原生 `FocusRegistry`/`AudioFocusManager`
/// 的策略口径保持一致。三模式统一 `dartManaged`（原生只记账本 + 转发，决策由
/// Dart 唯一执行）；忽略开关映射 `ignore`。
@visibleForTesting
FocusPolicy mapFocusPolicy({
  required bool ignoreAudioFocus,
  required AudioFocusInterruptionMode mode,
}) {
  if (ignoreAudioFocus) return FocusPolicy.ignore;
  return FocusPolicy.dartManaged;
}

/// 焦点 / 通话事件分类（D6 纯函数输入）。
enum FocusEventKind {
  /// 通话开始（蜂窝接通 / VoIP 进入通话态）。
  callStart,

  /// 通话结束（音频模式回到 NORMAL）。
  callEnd,

  /// 永久抢占（另开音乐 App / 视频通话等，focusChange=-1）。
  loss,

  /// 短暂中断（导航播报 / 提示音 / 微信语音，-2 / -3）。
  transient,

  /// 短暂中断结束（focusChange=+1）。
  gain,

  /// 无事件。
  none,
}

/// 焦点决策动作（纯逻辑层，便于单测）；副作用由服务层翻译执行。
sealed class FocusAction {
  const FocusAction();
}

/// 不做任何响应：保持当前音量与播放状态。
class FocusNone extends FocusAction {
  const FocusNone();
}

/// 永久丢失后暂停：清中断标记，不自动恢复。
class FocusPausePermanent extends FocusAction {
  const FocusPausePermanent();
}

/// 短暂中断暂停：置 `_pausedByInterruption`，GAIN 时可自动恢复。
class FocusPauseForInterruption extends FocusAction {
  const FocusPauseForInterruption();
}

/// 通话暂停：置 `_pausedByCall`，挂断（且用户未手动操作）后自动恢复。
class FocusPauseForCall extends FocusAction {
  const FocusPauseForCall();
}

/// 短暂中断结束，恢复被中断暂停的播放（走 playCommand 自愈链）。
class FocusResume extends FocusAction {
  const FocusResume();
}

/// 通话结束，恢复通话暂停的播放（走 playCommand 自愈链）。
class FocusResumeAfterCall extends FocusAction {
  const FocusResumeAfterCall();
}

/// duck：把输出目标乘 [kDuckVolumeRatio]（150ms 短斜坡，Dart 统一音量）。
class FocusDuck extends FocusAction {
  const FocusDuck();
}

/// duck 结束：还原中断前记录的目标音量。
class FocusRestoreVolume extends FocusAction {
  const FocusRestoreVolume();
}

/// duck 降音量的相对比例（当前音量的 0.5 倍）。
const double kDuckVolumeRatio = 0.5;

/// 暂停/停止**生效之后**是否允许把音量补回目标值。
///
/// 背景（issue #254）：`abortCrossfade(keepVolume: true)` 会刻意跳过音量恢复，
/// 以免暂停前让音量先弹上去；但此前没有任何后续补写，于是「淡出/淡化中被暂停 →
/// 再点播放」会永久停在一个接近 0 的音量上：playing=true、进度在走、却完全无声，
/// 反复点播放也修不回来（「暂停淡入淡出」默认关闭，恢复播放不写音量）。
///
/// 判据只有一条：交叉淡化斜坡正在推进时**必须**沉默——斜坡与外部 setVolume
/// 抢同一个通道就是切歌爆音 / 音量忽大忽小的来源（见 startCrossfade 的
/// VolAudit 取证）。其余时刻补写都安全：此时要么已经暂停/停止（不可闻），
/// 要么本来就该是目标音量（幂等）。
@visibleForTesting
bool canRestoreVolumeAfterSilence({required bool crossfading}) => !crossfading;

/// 通话模式兜底轮询门控（P0-5 纯逻辑，便于单测）。
///
/// 仅当「请求了监听 + 未探测到原生 OnModeChangedListener + 播放中或通话暂停态」
/// 时需要 2s 轮询：API 31+ 原生可用时永不轮询；暂停且非通话暂停时停表；
/// 通话暂停态（`pausedByCall`）保留轮询，等待模式回 NORMAL 后自动恢复。
@visibleForTesting
bool shouldPollCallMode({
  required bool watchRequested,
  required bool nativeWatchAvailable,
  required bool playing,
  required bool pausedByCall,
}) => watchRequested && !nativeWatchAvailable && (playing || pausedByCall);

/// 通话模式兜底轮询控制器（P0-5）：替代常驻 Timer.periodic + 回调早退。
///
/// 只有 [sync] 判定需要时才创建 2s 周期 Timer；任何状态变化（播放态 /
/// 通话暂停标记 / 原生能力）都重新 sync，不再需要的瞬间立刻停表。
class CallModePollController {
  CallModePollController({
    required this.onPoll,
    this.interval = const Duration(seconds: 2),
  });

  final void Function() onPoll;
  final Duration interval;
  Timer? _timer;

  bool get isPolling => _timer != null;

  void sync({
    required bool watchRequested,
    required bool nativeWatchAvailable,
    required bool playing,
    required bool pausedByCall,
  }) {
    final needed = shouldPollCallMode(
      watchRequested: watchRequested,
      nativeWatchAvailable: nativeWatchAvailable,
      playing: playing,
      pausedByCall: pausedByCall,
    );
    if (needed) {
      _timer ??= Timer.periodic(interval, (_) => onPoll());
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

/// 纯函数：按事件分类、三模式与当前中断标记，返回应执行的动作。
///
/// 无副作用、不触碰播放器；服务层只负责把返回的动作翻译为播放器调用，
/// 使三模式矩阵可独立单测。
///
/// 通话级中断（[FocusEventKind.callStart]/[callEnd]）独立于三模式：忽略开关
/// 不豁免通话；其余事件在忽略模式下一律不响应。
@visibleForTesting
FocusAction classifyFocusAction({
  required FocusEventKind kind,
  required AudioFocusInterruptionMode mode,
  required bool ignore,
  required bool playing,
  required bool pausedByInterruption,
  required bool duckedByInterruption,
  required bool pausedByCall,
}) {
  if (ignore &&
      kind != FocusEventKind.callStart &&
      kind != FocusEventKind.callEnd) {
    return const FocusNone();
  }
  switch (kind) {
    case FocusEventKind.callStart:
      return playing ? const FocusPauseForCall() : const FocusNone();
    case FocusEventKind.callEnd:
      return (pausedByCall && !playing)
          ? const FocusResumeAfterCall()
          : const FocusNone();
    case FocusEventKind.none:
      return const FocusNone();
    case FocusEventKind.loss:
      // 永久抢占：三模式都暂停，且不置可自动恢复标记。即便当前未播放，
      // 只要此前是被中断/通话暂停（TRANSIENT→暂停后又收到 LOSS）也返回 PausePermanent：
      // 执行层在 !playing 时只清标不放音，避免残留标记在之后 GAIN 误恢复（矩阵 #8）。
      return playing ||
              pausedByInterruption ||
              duckedByInterruption ||
              pausedByCall
          ? const FocusPausePermanent()
          : const FocusNone();
    case FocusEventKind.transient:
      if (!playing) return const FocusNone();
      switch (mode) {
        case AudioFocusInterruptionMode.keepPlaying:
          return const FocusNone();
        case AudioFocusInterruptionMode.pauseAndResume:
          return const FocusPauseForInterruption();
        case AudioFocusInterruptionMode.duckAndRestore:
          return const FocusDuck();
      }
    case FocusEventKind.gain:
      switch (mode) {
        case AudioFocusInterruptionMode.keepPlaying:
          return const FocusNone();
        case AudioFocusInterruptionMode.pauseAndResume:
          // 通话优先：仍处于通话暂停态时不因中断 GAIN 自动恢复。
          return pausedByInterruption && !playing && !pausedByCall
              ? const FocusResume()
              : const FocusNone();
        case AudioFocusInterruptionMode.duckAndRestore:
          // 通话暂停态不因中断 GAIN 还原 duck 音量（恢复走通话结束链路）。
          return duckedByInterruption && !pausedByCall
              ? const FocusRestoreVolume()
              : const FocusNone();
      }
  }
}

/// 中断「自动恢复」的有效期上限。
///
/// 超过这个时长才到达的 GAIN（焦点归还）一律视为陈旧事件，放弃自动恢复：
/// 息屏进入 Doze 后 Dart 定时器与平台通道事件会被冻结、推迟，亮屏瞬间集中
/// 放行；若仍按事件语义自动恢复，「后台暂停 → 息屏深睡 → 唤醒」后就会被
/// 一条迟到的事件重新拉起播放（唤醒自动起播）。正常短暂中断（导航播报、
/// 短提示音）结束几秒内就会恢复，5 分钟足够覆盖；超过则保持暂停，等用户
/// 显式点播放。
const Duration kInterruptionAutoResumeMaxAge = Duration(minutes: 5);

/// 纯函数：判断一次中断暂停（`TRANSIENT`）的自动恢复是否已过期。
///
/// [pausedAt] 为进入中断暂停的时刻；为 null 代表没有记录（保守按「未过期」
/// 放行，保持既有行为）。时间回拨（此刻早于 [pausedAt]）同样视为未过期。
@visibleForTesting
bool isInterruptionAutoResumeStale({DateTime? pausedAt, DateTime? now}) {
  if (pausedAt == null) return false;
  final current = now ?? DateTime.now();
  return current.difference(pausedAt) > kInterruptionAutoResumeMaxAge;
}

/// 通话暂停期间的存活心跳周期（见 [isCallAutoResumeStale]）。
const Duration kCallAliveHeartbeatInterval = Duration(minutes: 1);

/// 最后一次存活心跳距今超过该窗口 → 判定通话结束后的自动恢复已过期。
const Duration kCallAliveFreshWindow = Duration(minutes: 3);

/// 纯函数：按「最后一次存活心跳」判断通话结束后的自动恢复是否已过期。
///
/// 通话暂停不按「通话了多久」一刀切（真实长通话挂断后照常自动续播）：
/// 只要应用醒着，心跳每分钟刷新一次，永远不会过期；而通话早已结束、应用在
/// 深睡冻结时心跳会停在入睡前——唤醒后补放的迟到 callEnd 因此被判过期。
/// [lastAliveAt] 为 null 代表没有心跳记录（保守按「未过期」放行）。
@visibleForTesting
bool isCallAutoResumeStale({DateTime? lastAliveAt, DateTime? now}) {
  if (lastAliveAt == null) return false;
  final current = now ?? DateTime.now();
  return current.difference(lastAliveAt) > kCallAliveFreshWindow;
}

/// —— 交叉淡化（crossfade）纯逻辑层 ——

/// 交叉淡化的等功率（equal-power）增益。[t] 为淡化进度（0 = 刚开始，1 = 完成）。
///
/// 用 cos/sin 而非线性斜坡：两路互不相关的音频叠加时功率相加，线性淡化在中点
/// 幅度只有 0.5+0.5，听感上是一个约 -3dB 的音量塌陷。cos/sin 让
/// outGain² + inGain² 恒为 1，整段淡化的响度保持平稳。
({double outGain, double inGain}) crossfadeGains(double t) {
  final clamped = t.clamp(0.0, 1.0);
  final angle = clamped * math.pi / 2;
  return (outGain: math.cos(angle), inGain: math.sin(angle));
}

/// 交叉淡化某一进度下两路的实际输出音量。
///
/// 每路必须使用**自己的**音量均衡衰减（[outgoingAtten] / [incomingAtten]），
/// 再乘等功率增益、用户音量与 duck 因子。禁止在淡出/淡入之间互换衰减，
/// 否则响度偏大的一路会淡到满音量，收尾时才被突然压低。
({double outVolume, double inVolume}) crossfadeDeckVolumes({
  required double t,
  required double userVolume,
  required double outgoingAtten,
  required double incomingAtten,
  double duckFactor = 1.0,
}) {
  final gains = crossfadeGains(t);
  return (
    outVolume: userVolume * outgoingAtten * duckFactor * gains.outGain,
    inVolume: userVolume * incomingAtten * duckFactor * gains.inGain,
  );
}

/// 当前 position tick 应进入的 crossfade 阶段。
enum CrossfadePhase {
  /// 什么都不做。
  idle,

  /// 解析下一首播放地址并加载到备用播放器预缓冲（不出声）。
  prepare,

  /// 立即开始双路音量斜坡。
  start,
}

/// 预加载提前量：真正开始淡化之前多留这么久用于解析链接 + 缓冲 + 入场 seek。
const Duration kCrossfadePrepareLead = Duration(seconds: 10);

/// 曲子短于 `crossfadeDuration * 2 + kCrossfadeMinTailroom` 时不做叠加
/// （否则淡化会吃掉大半首歌）。
const Duration kCrossfadeMinTailroom = Duration(seconds: 2);

/// 「当前歌曲」在淡化进度到达该比例时切给新歌（0.5 = 等响度交叉点）。
///
/// 一开始就切会让界面/歌词写着下一首、而听到的主体还是正在淡出的上一首；
/// 等到彻底淡完才切又会让歌词明显滞后。取中点：哪首声音大就显示哪首。
const double kCrossfadeCrossoverProgress = 0.5;

/// 按当前播放进度决定 crossfade 阶段。
///
/// [enabled] 由调用方汇总所有前置条件（设置开关、平台、循环模式、
/// 是否列表末尾、USB 独占是否开启等）；本函数只负责时间轴上的判断。
CrossfadePhase decideCrossfadePhase({
  required Duration position,
  required Duration? duration,
  required Duration crossfadeDuration,
  required bool enabled,
  required bool prepared,
  required bool fading,
}) {
  if (!enabled || fading) return CrossfadePhase.idle;
  if (crossfadeDuration <= Duration.zero) return CrossfadePhase.idle;
  if (duration == null || duration <= Duration.zero) return CrossfadePhase.idle;
  if (duration < crossfadeDuration * 2 + kCrossfadeMinTailroom) {
    return CrossfadePhase.idle;
  }
  final remaining = duration - position;
  // 已经越过结尾（异常/兜底路径）：交给原有 completed 流程处理
  if (remaining <= Duration.zero) return CrossfadePhase.idle;
  if (remaining <= crossfadeDuration) {
    // 到点了。预加载没来得及完成就先补一次 prepare，下一 tick 再开始。
    return prepared ? CrossfadePhase.start : CrossfadePhase.prepare;
  }
  if (!prepared && remaining <= crossfadeDuration + kCrossfadePrepareLead) {
    return CrossfadePhase.prepare;
  }
  return CrossfadePhase.idle;
}

/// 单个播放器的音量均衡（响度归一）状态。
///
/// 每个 AudioPlayer 各一份：交叉淡化/伴唱时同时有多路在出声，响度与增益必须
/// 各算各的，不能共用一个字段。
class _VnState {
  /// 曲目响度（口径见 [AudioService.applyMeasuredLoudness]：实测为未加权 RMS 窗口值）。
  double? lufs;

  /// 采样峰值（dBFS），null = 未知。
  double? peakDb;

  /// 最近一次算出的目标增益（dB，正=放大、负=衰减）。
  double gainDb = 0.0;

  /// 需要折进 setVolume 的衰减倍率（只在 gainDb<0 时 ≠1）。
  double get attenLinear =>
      gainDb < 0 ? math.pow(10, gainDb / 20).toDouble() : 1.0;

  /// 需要交给 PCM 增益的放大值（只在 gainDb>0 时 ≠0）。
  ///
  /// 放大**不能**折进音量：ExoPlayer / MediaPlayer 的音量上限是 1。
  double get boostDb => gainDb > 0 ? gainDb : 0.0;
}

/// 音频焦点 / 音频会话管理。
///
/// 关键设计：
/// - [_pausedByInterruption]：标记“暂停是由音频焦点丢失引起的”。
///   仅在这种情况下才在重新获得焦点时自动恢复播放，
///   避免覆盖用户主动的暂停。
/// - 区分临时中断（pause / unknown → 之后会自动恢复）和永久丢失
///   （如电话来电、强制中断），后者由 audio_session 标记 `dispose` 状态。
/// - 交叉淡化需要两路音频同时出声，因此内部持有**两个** [AudioPlayer]
///   （主 + 辅），轮流承担"当前歌曲"。对外暴露的所有 stream 都从
///   [_activePlayer] 转发，上层（PlayerProvider）一次订阅、角色互换时无需重连。
class AudioService {
  static final AudioService _instance = AudioService._internal();

  factory AudioService() => _instance;

  AudioService._internal() {
    _mainPlayer = _createPlayer();
    _activePlayer = _mainPlayer;
    _bindActiveStreams();
    _watchSessionIds(_mainPlayer);
    _restoreVolumeNormalizationFromPrefs();
  }

  /// 启动时从持久化设置恢复音量均衡开关/参考响度并应用（不依赖打开设置页）。
  Future<void> _restoreVolumeNormalizationFromPrefs() async {
    try {
      // 预热历史响度缓存（url→响度），使历史回放也能取到响度。
      await warmLoudnessCache();
      final prefs = await SharedPreferences.getInstance();
      _vnEnabled =
          prefs.getBool('settings_volume_normalization_enabled') ?? false;
      _vnReferenceLufs =
          (prefs.getDouble('settings_volume_normalization_lufs') ??
                  VolumeNormalizationService.defaultReferenceLufs)
              .clamp(-20.0, -8.0);
      await _applyNormalizationGainActive();
    } catch (_) {}
  }

  /// 创建播放器实例。[aux] 为交叉淡化用的辅播放器。
  static AudioPlayer _createPlayer({bool aux = false}) => AudioPlayer(
    // 关闭 just_audio 内置的中断处理（handleInterruptions=false）：
    // 所有音频焦点策略统一由本服务按 AudioFocusInterruptionMode 处理，
    // 避免两套逻辑叠加导致重复暂停/恢复。
    handleInterruptions: false,
    // MD3Music fork: 关闭 just_audio 对 audio_session 的自动激活。
    // 焦点由 Media3 的 AudioFocusManager 唯一管理（handleAudioFocus=true），
    // audio_session 保持 setActive(false)；否则播放时会重新激活 audio_session
    // 抢回焦点，与 Media3 交替 request/abandon 导致播放反复暂停。
    handleAudioSessionActivation: false,
    // 辅播放器不下发 AndroidAudioAttributes → fork 的 Java 侧永不执行
    // player.setAudioAttributes(attrs, /* handleAudioFocus */ true)，
    // 因此辅播放器**不请求音频焦点**：否则同一个 app 的第二次焦点请求会让
    // 主播放器收到 AUDIOFOCUS_LOSS，淡出的那一路会被 Media3 直接掐掉。
    androidApplyAudioAttributes: !aux,
    // MD3Music fork: 辅播放器与主播放器由同一个 MediaSession host 收敛；原生侧
    // 每个播放器各自生成 audioSessionId（伴唱轨需要时由 Dart 侧显式共享，
    // 见 setSharedAudioSessionId）。
    androidAuxPlayer: aux,
    // 音量均衡：**不再注入 AndroidLoudnessEnhancer**。
    // 它本质是「受控抬升 + 动态压缩」的平台效果，参数/可用性随 ROM 变，无法表达
    // 精确线性增益，还会污染音色；而 setVolume 上限是 1，做不到放大。
    // 现在正负增益统一由各播放器自己的 PCM 增益（AudioSink 装饰器 / Windows
    // AudioGraph 出口）施加，见 _applyNormalizationGainTo。
    // Hi-Res 码率可达 ~4600kbps，30s 缓冲区（~17MB）在高码率下极易耗尽，
    // 导致播放到 ~60s 时反复进入 rebuffer 死循环（进度条在 1:00~1:01 弹跳、
    // 无声音）。恢复 maxBuffer 到 60s 并加大 rebuffer 恢复窗口到 5s，
    // 确保高码率流有足够的缓冲余量应对网络波动。
    audioLoadConfiguration: AudioLoadConfiguration(
      androidLoadControl: AndroidLoadControl(
        minBufferDuration: Duration(seconds: 15),
        maxBufferDuration: Duration(seconds: 60),
        bufferForPlaybackDuration: Duration(seconds: 2),
        bufferForPlaybackAfterRebufferDuration: Duration(seconds: 5),
      ),
    ),
    // 注意：关闭 float 输出由 fork Java 侧统一处理
  );

  /// 主播放器：始终存在，是音频焦点与 MediaSession 的持有者。
  late final AudioPlayer _mainPlayer;

  /// 辅播放器：首次交叉淡化时才创建（未开启该功能的用户零开销）。
  AudioPlayer? _auxPlayer;

  /// 伴唱播放器：开启伴唱模式时才创建（未开启的用户零开销）。
  ///
  /// 与 [_auxPlayer] 是**不同的角色**：辅播放器用于交叉淡化（会接管
  /// 「当前歌曲」），伴唱播放器只作为一路并行出声的背景轨——它不抢系统
  /// 媒体会话（native 侧置静默会话角色），因此通知栏/媒体卡片/锁屏始终
  /// 跟随原曲。
  AudioPlayer? _accompanyPlayer;

  /// 伴唱混音状态（null = 在线伴唱未开启）。
  ///
  /// 伴唱固定为**纯伴奏**：非 null 时主播放器静音、伴奏轨按用户音量出声。
  /// 不再有比例调节（两路同时出声必然错位，见 [AccompanyMix] 的说明）。
  AccompanyMix? _accompanyMix;

  /// 端侧分离是否已开启（**只有一条输出管线**，没有第二路播放器）。
  ///
  /// 与 [_accompanyMix] 互斥：同一时刻只有一种伴奏来源。之所以分开存，是因为
  /// 端侧模式下主播放器**不能被折减音量**（它就是那条唯一的输出），若复用
  /// [_accompanyMix] 的 `originalVolumeScale = 0` 就会把原曲压成静音、
  /// 却又没有人补上伴奏。
  bool _stemActive = false;

  /// 端侧分离是否已开启。
  bool get stemSeparationActive => _stemActive;

  /// 伴唱模式是否已开启（在线伴奏轨 或 端侧分离）。
  bool get accompanyActive => _accompanyMix != null || _stemActive;

  /// 当前伴唱混音比例（在线伴奏未开启时返回 null）。
  AccompanyMix? get accompanyMix => _accompanyMix;

  /// 原曲在伴唱模式下的音量占比。
  ///
  /// - 未开启伴唱：1.0
  /// - 在线伴唱（纯伴奏）：0.0（原曲静音，让位给独立的伴奏轨）
  /// - 端侧分离：1.0 —— 分离发生在同一条输出管线里，混音由处理器完成，
  ///   上层**不能再折减**原曲音量。
  ///
  /// 上层（PlayerProvider 的淡入淡出收尾）直写播放器音量时必须乘上这个值，
  /// 否则暂停淡出收尾会把原曲音量拉回满值，纯伴奏就破了。
  double get originalVolumeScale => _accompanyMix == null ? 1.0 : 0.0;

  /// 焦点中断 duck 因子（duck 中为 0.5，否则 1.0）；上层直写播放器音量时一并乘。
  double get focusDuckFactor => _duckFactor;

  /// 当前承担"当前歌曲"的播放器，对外 stream / position / duration 的来源。
  late AudioPlayer _activePlayer;

  /// 当前活动播放器的队列源。每次 [setPlaylist] 新建一个实例：
  /// 一个 ConcatenatingAudioSource 不能同时 attach 到两个播放器上。
  ConcatenatingAudioSource? _activeSource;

  /// 多源队列模式（setPlaylist）；单曲 setUrl 模式下为 false。
  /// 无缝衔接只在单曲模式追加下一首，不接管多源队列。
  bool get usesMultiSourcePlaylist => _activeSource != null;

  /// 用户设置的音量（0..1）。淡化斜坡以它为上限。
  double _userVolume = 1.0;

  // ── 音量均衡（响度归一）状态与增益应用 ──

  /// 逐播放器的归一状态（main / aux / accompany 各一份）。
  ///
  /// **为什么必须逐播放器**：交叉淡化期间两路是**两首不同的歌**、响度不同。
  /// 旧实现把响度/衰减/增强器都放成单份字段 + 全局广播给所有 AudioSink，
  /// 结果新歌的增益会盖到正在淡出的旧歌上；更致命的是正增益只挂在主播放器的
  /// AndroidLoudnessEnhancer 上——辅播放器出声时根本没有放大通路，
  /// 这就是「只能压低、安静歌抬不起来」的直接原因。
  final Map<AudioPlayer, _VnState> _vnStates = {};

  _VnState _vnStateOf(AudioPlayer p) =>
      _vnStates.putIfAbsent(p, () => _VnState());

  /// 当前活动播放器的归一状态。
  _VnState get _vnActive => _vnStateOf(_activePlayer);

  /// 音量均衡开关。
  bool _vnEnabled = false;

  /// 参考响度（LUFS），默认 -14。
  double _vnReferenceLufs = VolumeNormalizationService.defaultReferenceLufs;

  /// Android 上正、负归一增益都只走 PCM：无缝换轨由原生 sink 连续完成，
  /// 音量衰减若折进 setVolume，就会在新曲已出声后才由 Dart 改写，造成瞬间变响。
  bool get _pcmCarriesFullNormalizationGain =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  double _vnAttenuationFor(AudioPlayer p) =>
      _pcmCarriesFullNormalizationGain ? 1.0 : _vnStateOf(p).attenLinear;

  double _vnPcmGainDbFor(_VnState st) =>
      _pcmCarriesFullNormalizationGain ? st.gainDb : st.boostDb;

  /// 设置当前曲目的响度元数据并重新计算增益。
  ///
  /// [immediate] 只在「刚换好声源、还没出声」时为 true（起播头几十毫秒就该是目标
  /// 增益）；运行中（异步实测晚到）走 150ms 斜坡，避免突然变响。
  Future<void> setTrackLoudness({double? lufs, double? peakDb}) async {
    final st = _vnActive;
    st.lufs = lufs;
    st.peakDb = peakDb;
    await _applyNormalizationGainActive(immediate: true);
  }

  /// 音量均衡开关/参考响度变化时，对当前曲目重新计算并应用增益。
  Future<void> setVolumeNormalization({
    bool? enabled,
    double? referenceLufs,
  }) async {
    if (enabled != null) _vnEnabled = enabled;
    if (referenceLufs != null) _vnReferenceLufs = referenceLufs;
    await _applyNormalizationGainActive();
    if (_hasGaplessNormalizationReservation) {
      await _pushGaplessNormalizationReservation();
    }
  }

  /// 音量均衡（响度归一）当前是否开启。
  ///
  /// 供「硬件解码播放」让路判定读取：音量均衡会对样本施加增益，与 audio offload
  /// 的「逐字节直通解码器」互斥，开启时必须让硬解让路。
  bool get volumeNormalizationEnabled => _vnEnabled;

  /// 用 AutoMix 实测响度（+ 采样峰值）补上缺失的上游响度。
  ///
  /// **为什么需要**：真机上酷狗 `/song/url` 不返回响度字段，响度恒为 null，
  /// 「音量均衡」拿不到任何数据 → 相邻曲目的原始响度差原样透出，实测可达 13.7 dB
  /// （用户报的「切歌时音量突然变大」）。AutoMix 分析每首歌时会实测响度与峰值，
  /// 在分析完成时（起播后几秒）回调这里补上。
  ///
  /// **口径说明（重要）**：AutoMix 的 `loudnessDbfs` 是「曲首窗口、未加权 RMS 的
  /// 90 分位」，**不是** BS.1770 的 LUFS（两者通常差 1~3 dB，且窗口不代表整曲）。
  /// 这里沿用它是因为本地链路没有更好的测量源；K 加权改造未做，不要把它当作
  /// 严格的 LUFS 等价物。
  ///
  /// **peakDb** 是同一窗口内的采样峰值（dBFS），用于 `calcGainDb` 的峰值钳位：
  /// 只有拿到 peak 才允许 >0 dB 的正增益（防止放大削波）。
  ///
  /// 上游已提供权威响度时不覆盖；[measuredDbfs] 非法或不合理时静默忽略。
  Future<void> applyMeasuredLoudness(
    double? measuredDbfs, {
    double? peakDb,
  }) async {
    // MD3Music fork 在淡化起点就 promote incoming（新歌成为活动播放器），
    // 因此任何时刻「当前歌曲」都在 _activePlayer 上，不能再按旧的
    // 「淡化中新歌在 standby」假设选目标，否则实测响度会写到正在淡出的旧歌。
    final target = _activePlayer;
    final st = _vnStateOf(target);
    if (st.lufs != null) return;
    final lufs = VolumeNormalizationService.loudnessFromMeasuredDbfs(
      measuredDbfs,
    );
    if (lufs == null) return;
    st.lufs = lufs;
    st.peakDb = peakDb;
    // ignore: avoid_print
    print(
      '[音量均衡] 采用 AutoMix 实测响度 ${lufs.toStringAsFixed(1)}dBFS'
      '（未加权 RMS 窗口值，非 LUFS）'
      ' peak=${peakDb == null ? '未知（不放大）' : '${peakDb.toStringAsFixed(1)}dBFS'}'
      ' 参考 ${_vnReferenceLufs.toStringAsFixed(1)}',
    );
    // _applyNormalizationGainTo 只更新增益状态与 PCM 增益、不直接写音量；
    // 交叉淡化斜坡每步会读取该播放器最新的 attenLinear，终态也会取当前目标。
    await _applyNormalizationGainTo(target);
  }

  /// 音量均衡对**活动播放器**的衰减倍率（gainDb<0 时折进音量）。
  ///
  /// 正增益不在这里：ExoPlayer / MediaPlayer 的音量上限是 1，放大只能走 PCM 增益。
  double get _vnAttenLinear => _vnAttenuationFor(_activePlayer);

  /// 计算 [p] 当前应生效的归一增益（dB）；未开启或无响度时为 0（旁路）。
  double _normalizationGainDbFor(AudioPlayer p) {
    if (!_vnEnabled) return 0;
    final st = _vnStateOf(p);
    return VolumeNormalizationService.calcGainDb(
      lufs: st.lufs,
      peakDb: st.peakDb,
      referenceLufs: _vnReferenceLufs,
    );
  }

  /// 把增益下发给 [p]：负增益折进音量（兼容路径），正增益走该播放器自己的 PCM 增益。
  ///
  /// [immediate] = 起播前/换曲时用，PCM 侧不建斜坡（否则头几十毫秒偏轻）；
  /// 运行中（异步响度晚到、开关切换）用 150ms 斜坡，避免突然变响/爆音。
  Future<void> _applyNormalizationGainTo(
    AudioPlayer p, {
    bool immediate = false,
  }) async {
    final st = _vnStateOf(p);
    final gainDb = _normalizationGainDbFor(p);
    final prev = st.gainDb;
    st.gainDb = gainDb;
    // Android 把正、负增益都交给 PCM（含原生无缝边界原子切换）；其它平台保留
    // 正增益走 PCM、负增益折进 setVolume 的旧分工。
    final pcmGainDb = _vnPcmGainDbFor(st);
    try {
      await p.setNormalizationGain(pcmGainDb, rampMs: immediate ? 0 : 150);
    } catch (e) {
      // ignore: avoid_print
      print('[音量均衡] PCM 增益下发失败: $e');
    }
    if ((gainDb - prev).abs() >= 0.3) {
      // ignore: avoid_print
      print(
        '[音量均衡] ${identical(p, _mainPlayer) ? 'main' : (identical(p, _auxPlayer) ? 'aux' : 'accompany')} '
        'lufs=${st.lufs?.toStringAsFixed(1) ?? '--'} '
        'peak=${st.peakDb?.toStringAsFixed(1) ?? '--'} '
        'gain=${gainDb.toStringAsFixed(2)}dB '
        '（PCM ${pcmGainDb.toStringAsFixed(2)}dB + 音量衰减 ${_vnAttenuationFor(p).toStringAsFixed(3)}）',
      );
    }
    // 活动播放器的增益变了，伴唱轨要跟着变（见 [_syncAccompanyPcmGain]）。
    if (identical(p, _activePlayer)) await _syncAccompanyPcmGain();
  }

  /// 把活动播放器的**放大**部分同步给伴唱轨。
  ///
  /// 旧的 LoudnessEnhancer 挂在共享 audioSession 上，伴唱轨（[setSharedAudioSessionId]
  /// 共享同一 session）被动地一起被放大；改成逐播放器 PCM 增益后没人替它放大，
  /// 结果是「主轨抬了 X dB、伴奏还是原样」→ 歌词轨与伴奏轨比例失衡。
  /// 衰减仍走音量（[_applyVolumes] 里两边都用 `_vnAttenLinear`），这里只同步放大。
  Future<void> _syncAccompanyPcmGain({bool immediate = false}) async {
    final accompany = _accompanyPlayer;
    if (accompany == null || _accompanyMix == null) return;
    try {
      await accompany.setNormalizationGain(
        _vnPcmGainDbFor(_vnActive),
        rampMs: immediate ? 0 : 150,
      );
    } catch (e) {
      // ignore: avoid_print
      print('[音量均衡] 伴唱轨 PCM 增益下发失败: $e');
    }
  }

  Future<void> _applyNormalizationGainActive({bool immediate = false}) async {
    if (_crossfading) {
      // 淡化期间晚到的实测值属于「刚起播的新歌」，只落 standby 槽；
      // 不改写正在淡出的活动播放器（两路各读自己的状态，这里只是不发新值）。
      return;
    }
    await _applyNormalizationGainTo(_activePlayer, immediate: immediate);
    // 恢复淡入窗口（装载/起播/斜坡或暂停恢复斜坡）内禁止任何路径把音量
    // 写回正常值：低音量起点由播放器回落，后续由 PlayerProvider 的斜坡统一升到目标。
    if (_resumeFadeVolumeGuardToken != 0) return;
    // 伴唱开启时由 _applyVolumes 统一下发两路（音量要按比例折减）。
    if (_accompanyMix != null) {
      await _applyVolumes();
      return;
    }
    // 非淡化中才落音量衰减，避免打断跨 fade 的斜坡
    if (!_crossfading) {
      await _activePlayer.setVolume(_userVolume * _vnAttenLinear);
    }
  }

  AudioPlayer get player => _activePlayer;

  /// 已分配的播放引擎数量，用于低频诊断快照。
  int get diagnosticPlayerCount => _auxPlayer == null ? 1 : 2;
  String get diagnosticActiveEngine =>
      _activePlayer == _mainPlayer ? 'main' : 'aux';

  // —— 对外 stream：从 _activePlayer 转发 ——
  // just_audio 的这些流都是 ValueStream（订阅即回放当前值），
  // 因此角色互换后重新订阅能立刻拿到新播放器的 position/duration/playing。
  final _positionCtl = StreamController<Duration>.broadcast();
  final _durationCtl = StreamController<Duration?>.broadcast();
  final _playingCtl = StreamController<bool>.broadcast();
  final _playerStateCtl = StreamController<PlayerState>.broadcast();
  final _sequenceStateCtl = StreamController<SequenceState?>.broadcast();
  final _speedCtl = StreamController<double>.broadcast();
  final List<StreamSubscription<dynamic>> _activeSubs = [];

  void _bindActiveStreams() {
    for (final sub in _activeSubs) {
      // ignore: discarded_futures
      sub.cancel();
    }
    _activeSubs.clear();
    final p = _activePlayer;
    void ignoreError(Object _) {}
    _activeSubs.addAll(<StreamSubscription<dynamic>>[
      p.positionStream.listen(_positionCtl.add, onError: ignoreError),
      // 主播放器位置前进时也校正伴唱轨：伴唱轨自身在 loading / paused 时
      // positionStream 不发事件，只靠伴唱侧回调会漏掉「原曲走了、伴奏没走」
      // 这一类静默错位。
      p.positionStream.listen((_) => _resyncAccompany(), onError: ignoreError),
      p.durationStream.listen(_durationCtl.add, onError: ignoreError),
      p.playingStream.listen(_forwardPlaying, onError: ignoreError),
      p.playerStateStream.listen(_playerStateCtl.add, onError: ignoreError),
      p.sequenceStateStream.listen(_sequenceStateCtl.add, onError: ignoreError),
      p.speedStream.listen(_speedCtl.add, onError: ignoreError),
    ]);
    // 角色互换（交叉淡化）后活动播放器可能变化：按当前播放态重新校准
    // 通话模式兜底轮询（P0-5）。
    _syncCallModePoll();
  }

  /// 转发 playing。淡化刚开始时会短暂读到 `false`：`play()` 在 Dart 层是
  /// 先 add(playing:true) 再异步落到 playingSubject，而角色互换紧随其后，
  /// 重新订阅时回放到的可能还是互换前的 false。淡化期间新播放器必然在播，
  /// 直接吞掉这个瞬时 false，避免上层出现「暂停一帧」（通知栏闪、WakeLock 抖动）。
  /// 淡化中被真正暂停的路径都会先 [abortCrossfade] 清掉标志，不受影响。
  void _forwardPlaying(bool playing) {
    if (!playing && _crossfading) return;
    _playingCtl.add(playing);
    // P0-5：播放态变化驱动通话监听——起播时补测原生监听能力（首次起播时
    // 播放器才真正激活，API 31+ 才能返回 true）；轮询 Timer 只在
    // 「原生不可用且播放中/通话暂停」时存在，暂停即停表。
    if (!_callModeWatchRequested) return;
    if (playing && !_nativeCallModeWatchAvailable) {
      unawaited(_probeNativeCallModeWatch());
    }
    _syncCallModePoll();
  }

  Stream<Duration> get positionStream => _positionCtl.stream;

  Stream<Duration?> get durationStream => _durationCtl.stream;

  Stream<bool> get playingStream => _playingCtl.stream;

  Stream<PlayerState> get playerStateStream => _playerStateCtl.stream;

  ProcessingState get processingState => _activePlayer.processingState;

  Stream<SequenceState?> get sequenceStateStream => _sequenceStateCtl.stream;

  Stream<double> get speedStream => _speedCtl.stream;

  bool get playing => _activePlayer.playing;

  Duration get position => _activePlayer.position;

  Duration? get duration => _activePlayer.duration;

  double get speed => _activePlayer.speed;

  /// Android 音频会话 ID，供均衡器绑定使用。
  /// just_audio 0.9.x 在播放器初始化后才会有值。
  int? get androidAudioSessionId => _mainPlayer.androidAudioSessionId;

  /// 主 / 辅播放器各自的 audio session ID（已就绪、去重）。
  ///
  /// 主辅播放器**不共用会话**（见 fork 内 AudioPlayer.ensurePlayerInitialized
  /// 注释：共用会话时 MIUI 会让两路音量斜坡串台），因此均衡器必须为每个 id 各挂
  /// 一个实例，淡化全程两路才都走音效。
  List<int> get androidAudioSessionIds {
    final ids = <int>[];
    final aux = _auxPlayer;
    for (final p in <AudioPlayer>[_mainPlayer, if (aux != null) aux]) {
      final id = p.androidAudioSessionId;
      if (id != null && id != 0 && !ids.contains(id)) ids.add(id);
    }
    return ids;
  }

  /// [androidAudioSessionIds] 变化时广播：辅播放器首次创建、
  /// 或某个播放器的平台重新激活换了 id（此时旧 id 上的音效需要重绑）。
  final _sessionIdsCtl = StreamController<List<int>>.broadcast();
  Stream<List<int>> get androidAudioSessionIdsStream => _sessionIdsCtl.stream;

  final List<StreamSubscription<int?>> _sessionIdSubs = [];

  void _watchSessionIds(AudioPlayer p) {
    _sessionIdSubs.add(
      p.androidAudioSessionIdStream.listen((_) {
        if (!_sessionIdsCtl.isClosed)
          _sessionIdsCtl.add(androidAudioSessionIds);
      }, onError: (Object _) {}),
    );
  }

  /// 是否完全忽略音频焦点：开启后不响应焦点事件（导航 / 另开播放器等），
  /// 但**不豁免通话级中断**（接通电话仍暂停，见 [FocusEventKind.callStart]）。
  bool _ignoreAudioFocus = false;
  bool get ignoreAudioFocus => _ignoreAudioFocus;
  void setIgnoreAudioFocus(bool value) {
    _ignoreAudioFocus = value;
    // 切开关：清中断 / 通话暂停标记（duck 中先还原音量再清标记），不自动恢复播放。
    _clearInterruptionFlags(restoreDuckVolume: true);
    debugPrint(
      '[AudioFocus] mode switched ignore=$value '
      'mode=${_interruptionMode.name}',
    );
    _syncNativeFocusFlags();
  }

  /// 短暂失去音频焦点时的处理策略（默认：暂停后恢复）。
  AudioFocusInterruptionMode _interruptionMode =
      AudioFocusInterruptionMode.pauseAndResume;
  AudioFocusInterruptionMode get interruptionMode => _interruptionMode;
  void setInterruptionMode(AudioFocusInterruptionMode mode) {
    _interruptionMode = mode;
    // 切模式：清中断 / 通话暂停标记（duck 中先还原音量再清标记），不自动恢复播放；
    // 通话中切模式不清 [_pausedByCall]（用户通话状态优先）。
    _clearInterruptionFlags(restoreDuckVolume: true, keepCallFlag: true);
    debugPrint(
      '[AudioFocus] mode switched mode=${mode.name} '
      'ignore=$_ignoreAudioFocus',
    );
    _syncNativeFocusFlags();
  }

  /// 同步 native 进程级焦点策略（Media3 AudioFocusManager，P1-1 / D1 收敛）。
  ///
  /// 只发给主播放器：fork 的 Java 侧策略是全进程单点持有，
  /// 辅播放器本身也不请求焦点，重复下发没有意义。
  ///
  /// 三模式统一 `dartManaged`：原生只记账本 + 转发事件，决策由 Dart 唯一执行；
  /// 忽略开关映射 `ignore`。
  ///
  /// forced willPauseWhenDucked：所有非 ignore 模式都传 true——系统对 MAY_DUCK
  /// 请求派发 LOSS_TRANSIENT 事件（而非系统级自动 duck 音量），duck 由 Dart 统一
  /// 用音量目标乘 0.5 实现。
  void _syncNativeFocusFlags() {
    final policy = mapFocusPolicy(
      ignoreAudioFocus: _ignoreAudioFocus,
      mode: _interruptionMode,
    );
    // D1：合并配置单次下发（policy + forceWpd），原生只走一轮脏标记合并，
    // 避免两轮 abandon→request。
    // ignore: discarded_futures
    _mainPlayer.setFocusConfig(policy.name, !_ignoreAudioFocus);
  }

  /// Media3 AudioFocusManager 原始焦点事件订阅（真实系统事件，先于 Media3
  /// 自动 duck/pause 处理发出）。keepPlaying 模式据此对抗自动暂停。
  ///
  /// 焦点永远由主播放器持有（辅播放器 androidApplyAudioAttributes=false，
  /// 不请求焦点），所以事件源固定是主播放器，不随角色互换改变。
  StreamSubscription<int>? _media3FocusSub;

  /// 通话模式监听（D8 / P0-5）：API 31+ 走原生 OnModeChangedListener（零轮询）；
  /// 仅低版本或原生监听不可用时才按播放态启停 2s 兜底轮询。
  StreamSubscription<int>? _callModeSub;
  late final CallModePollController _callModePoll = CallModePollController(
    onPoll: () => unawaited(_pollCallMode()),
  );
  bool _callModeWatchRequested = false;
  bool _nativeCallModeWatchAvailable = false;
  bool _callModeCapabilityProbeInFlight = false;
  int _lastCallMode = 0; // AudioManager.MODE_NORMAL

  Future<void> init() async {
    await _mainPlayer.setLoopMode(LoopMode.off);
    await _configureAudioSession();
    // MD3Music fork: 焦点事件源改为 Media3 AudioFocusManager 转发
    // （audio_session 的 interruptionEventStream 已停用，见 _configureAudioSession）
    _media3FocusSub = _mainPlayer.audioFocusChangeStream.listen(
      _handleMedia3FocusChange,
    );
    await _startCallModeWatch();
  }

  /// AudioManager 模式值：2=MODE_IN_CALL, 3=MODE_IN_COMMUNICATION（同等暂停）。
  bool _isCallMode(int mode) => mode == 2 || mode == 3;

  Future<void> _startCallModeWatch() async {
    _callModeWatchRequested = true;
    try {
      _callModeSub = _mainPlayer.callModeChangeStream.listen(_onCallModeEvent);
    } catch (_) {
      // 事件流不可用：仅靠轮询兜底。
    }
    // 原生监听能力探测：活跃播放器 + API 31+ 返回 true；API<31 / 通道异常返回
    // false。init 时播放器通常尚未激活（idle）返回 false，等首次起播事件
    // （_forwardPlaying(true)）再探测一次，成功后立刻停掉兜底轮询。
    await _probeNativeCallModeWatch();
  }

  /// 探测原生 OnModeChangedListener 是否可用，并按结果同步兜底轮询。
  Future<void> _probeNativeCallModeWatch() async {
    if (!_callModeWatchRequested ||
        _nativeCallModeWatchAvailable ||
        _callModeCapabilityProbeInFlight) {
      _syncCallModePoll();
      return;
    }
    _callModeCapabilityProbeInFlight = true;
    try {
      final available = await _mainPlayer.setCallModeWatch(true);
      if (available) _nativeCallModeWatchAvailable = true;
    } catch (_) {
      // 探测失败：保持轮询兜底。
    } finally {
      _callModeCapabilityProbeInFlight = false;
    }
    _syncCallModePoll();
  }

  /// 按「原生是否可用 + 播放态 + 通话暂停态」启停 2s 兜底轮询（P0-5）。
  void _syncCallModePoll() {
    _callModePoll.sync(
      watchRequested: _callModeWatchRequested,
      nativeWatchAvailable: _nativeCallModeWatchAvailable,
      playing: _activePlayer.playing,
      pausedByCall: _pausedByCall,
    );
  }

  Future<void> _pollCallMode() async {
    try {
      final mode = await _mainPlayer.getAudioMode();
      if (mode != null) _onCallModeEvent(mode);
    } catch (_) {}
  }

  void _onCallModeEvent(int mode) {
    if (mode == _lastCallMode) return;
    final wasCall = _isCallMode(_lastCallMode);
    _lastCallMode = mode;
    final isCall = _isCallMode(mode);
    if (isCall && !wasCall) {
      debugPrint('[CallMode] mode=$mode → callStart');
      // 统一走纯函数决策：未播放 / 原本暂停时 no-op（不置 _pausedByCall）。
      final action = classifyFocusAction(
        kind: FocusEventKind.callStart,
        mode: _interruptionMode,
        ignore: _ignoreAudioFocus,
        playing: _activePlayer.playing,
        pausedByInterruption: _pausedByInterruption,
        duckedByInterruption: _duckedByInterruption,
        pausedByCall: _pausedByCall,
      );
      _executeFocusAction(action);
    } else if (!isCall && wasCall && mode == 0) {
      // callEnd 仅在音频模式回到 NORMAL(0) 时判定；其它非通话 mode 不误触发恢复。
      debugPrint('[CallMode] mode=$mode → callEnd');
      final action = classifyFocusAction(
        kind: FocusEventKind.callEnd,
        mode: _interruptionMode,
        ignore: _ignoreAudioFocus,
        playing: _activePlayer.playing,
        pausedByInterruption: _pausedByInterruption,
        duckedByInterruption: _duckedByInterruption,
        pausedByCall: _pausedByCall,
      );
      _executeFocusAction(action);
    }
  }

  /// 是否因为短暂中断而暂停（pauseAndResume 模式）。GAIN 时可自动恢复。
  bool _pausedByInterruption = false;

  /// 是否处于 duck（被短暂压低音量）状态；目标音量由 [_duckFactor] 乘到各音量计算点。
  bool _duckedByInterruption = false;

  /// 是否因为通话（蜂窝接通 / VoIP）而暂停。挂断且用户未手动操作时自动恢复。
  bool _pausedByCall = false;

  /// 进入中断暂停 / 通话暂停的时刻：用于 [isInterruptionAutoResumeStale]
  /// 判定迟到的 GAIN 是否已过期（深睡唤醒后集中放行的陈旧事件）。
  DateTime? _interruptionPausedAt;
  DateTime? _callPausedAt;

  /// 通话暂停期间的存活心跳（见 [isCallAutoResumeStale]）：
  /// 周期 [kCallAliveHeartbeatInterval]，记录最后一次按时触发的时刻。
  Timer? _callAliveTimer;
  DateTime? _callAliveAt;

  void _startCallAliveHeartbeat() {
    _stopCallAliveHeartbeat();
    final now = DateTime.now();
    _callAliveAt = now;
    _callAliveTimer = Timer.periodic(kCallAliveHeartbeatInterval, (_) {
      final tickNow = DateTime.now();
      final last = _callAliveAt;
      // 深睡冻结后补放的迟到 tick（间隔远超周期）不刷新心跳：否则会把
      // 「其实已经睡了很久」伪装成刚刚还活着，过期判定失效。
      if (last != null &&
          tickNow.difference(last) > kCallAliveHeartbeatInterval * 2) {
        return;
      }
      _callAliveAt = tickNow;
    });
  }

  void _stopCallAliveHeartbeat() {
    _callAliveTimer?.cancel();
    _callAliveTimer = null;
    _callAliveAt = null;
  }

  /// 用户主动暂停代次：每次 [pause] / [stop] 自增。
  ///
  /// [_handleMedia3FocusChange] 在异步查询通话模式前捕获该代次，返回后若已
  /// 变化说明期间用户已暂停——该焦点事件直接作废，不能在用户暂停之后再把
  /// `_pausedByInterruption` 置位（否则下一条 GAIN 会把用户暂停的播放器自动
  /// 拉起）。
  int _userPauseEpoch = 0;

  /// duck 因子：duck 中为 [kDuckVolumeRatio]，否则 1.0。
  double get _duckFactor => _duckedByInterruption ? kDuckVolumeRatio : 1.0;

  /// 上层注册的「焦点 GAIN / 通话挂断自动恢复」回调。
  ///
  /// PlayerProvider 启动时注册为自己的 `resume()`，让自动恢复复用暂停淡入
  /// （低音量起步 → playCommand → 500ms 斜坡）。未注册时退回 [playCommand]
  /// 直接满音量起播（旧行为）。
  Future<void> Function()? autoResumeRequest;

  /// 用户主动恢复淡入前调用：同步清掉全部中断/通话/duck 标记并取消在途 duck
  /// 斜坡，但不写音量。这样：
  /// 1) 上层紧接着读 [focusDuckFactor] 得到 1.0，不会把 duck 目标 0.5 当作淡入终点；
  /// 2) 随后 [playCommand] 里的 [_clearInterruptionFlags] 不会再启动 150ms 还原
  ///    斜坡，与 500ms 淡入抢同一个 setVolume 通道。
  void prepareUserResumeFade() {
    _cancelDuckRampAndClearFlags();
  }

  /// 当前活动播放器是否支持原生音量斜坡（仅 Android just_audio fork）。
  bool get supportsNativeResumeVolumeRamp =>
      _activePlayer.supportsNativeVolumeRamp;

  /// 启动恢复淡入的原生斜坡（单次平台调用，原生 Handler 按步写 ExoPlayer 音量）。
  /// 不支持的平台/环境返回 false，由上层回退到 Dart 逐步 setVolume。
  Future<bool> startNativeResumeVolumeRamp({
    required double fromVolume,
    required double toVolume,
    required int steps,
    required int durationMs,
  }) async {
    if (!supportsNativeResumeVolumeRamp) return false;
    try {
      return await _activePlayer.startVolumeRamp(
        from: fromVolume,
        to: toVolume,
        steps: steps,
        durationMs: durationMs,
      );
    } catch (_) {
      return false;
    }
  }

  /// 淡入斜坡逻辑步进：原生斜坡接管真实音量后，这里只同步 Dart 侧可读音量
  /// （供暂停/抢占读取当前斜坡值），不发起平台通道调用。
  void setResumeFadeVolumeLocal(double volume) {
    _activePlayer.setVolumeLocal(volume);
  }

  /// 取消原生斜坡（被暂停/新淡入/新请求抢占时）。
  void cancelNativeResumeVolumeRamp() {
    // ignore: discarded_futures
    _activePlayer.cancelVolumeRamp();
  }

  /// 恢复淡入窗口音量保护（普通恢复与重载恢复共用，按代次管理）。
  ///
  /// 非 0 时 [_applyNormalizationGainActive] 只更新增益状态与 PCM 增益，
  /// 不把活动播放器写回正常音量，避免覆盖 0.01 起点或斜坡中途的采样值；
  /// 旧淡入不得清掉新淡入建立的保护。
  int _resumeFadeVolumeGuardToken = 0;
  int _nextResumeFadeVolumeGuardToken = 0;

  /// 开启恢复淡入音量保护并返回代次，必须用同一代次调用
  /// [endUserResumeFadeVolumeGuard] 才能解除。
  int beginUserResumeFadeVolumeGuard() {
    final token = ++_nextResumeFadeVolumeGuardToken;
    _resumeFadeVolumeGuardToken = token;
    return token;
  }

  /// 按代次解除恢复淡入音量保护；旧代次不会清掉新保护。
  void endUserResumeFadeVolumeGuard(int token) {
    if (_resumeFadeVolumeGuardToken == token) {
      _resumeFadeVolumeGuardToken = 0;
    }
  }

  /// 取消在途 duck 斜坡并清掉全部中断 / 通话标记（不写音量）。
  ///
  /// 用于暂停 / 停止：紧跟着就会静音或进入暂停态，`_restoreVolumeAfterSilence()`
  /// 会在静音态写回目标音量；这里若再起 150ms 斜坡，用户快速点恢复时旧斜坡会
  /// 延续进淡入窗口把音量拉到满值（听感「恢复播放没有淡入」）。
  void _cancelDuckRampAndClearFlags({bool keepCallFlag = false}) {
    _duckRampToken++;
    _pausedByInterruption = false;
    _duckedByInterruption = false;
    _interruptionPausedAt = null;
    if (!keepCallFlag) {
      _pausedByCall = false;
      _callPausedAt = null;
      _stopCallAliveHeartbeat();
    }
    _syncCallModePoll();
  }

  /// 清中断标记；duck 中先还原音量再清。[keepCallFlag] 为 true 时保留通话暂停标记。
  void _clearInterruptionFlags({
    required bool restoreDuckVolume,
    bool keepCallFlag = false,
  }) {
    if (restoreDuckVolume && _duckedByInterruption) {
      // ignore: discarded_futures
      _restoreDuckVolume();
    }
    _pausedByInterruption = false;
    _duckedByInterruption = false;
    _interruptionPausedAt = null;
    if (!keepCallFlag) {
      _pausedByCall = false;
      _callPausedAt = null;
      _stopCallAliveHeartbeat();
    }
    _syncCallModePoll();
  }

  /// Media3 焦点事件入口（Android AudioManager 原始 focusChange 值）：
  /// 1=GAIN, -1=LOSS, -2=LOSS_TRANSIENT, -3=LOSS_TRANSIENT_CAN_DUCK。
  ///
  /// 本方法只做翻译：事件到来时异步查一次当前音频模式（计划第二保险，失败回退缓存），
  /// 先消化 mode 变化（进通话→callStart；回 NORMAL→callEnd），再按模式分类事件，
  /// 交 [classifyFocusAction] 纯函数决策，最后由 [_executeFocusAction] 执行副作用。
  /// 暂停/恢复一律作用于 [_activePlayer]：交叉淡化后活动播放器可能是辅播放器，
  /// 而焦点事件仍从主播放器来。
  Future<void> _handleMedia3FocusChange(int focusChange) async {
    // 用户暂停代次：await 查通话模式期间若用户暂停（pause/stop 自增代次），
    // 这条在途焦点事件必须作废——否则它会在暂停清标之后重新置位
    // `_pausedByInterruption`，下一条 GAIN 就把用户暂停的播放器自动拉起。
    final pauseEpochBefore = _userPauseEpoch;
    int mode = _lastCallMode;
    try {
      final queried = await _mainPlayer.getAudioMode();
      if (queried != null) mode = queried;
    } catch (_) {
      // 查询失败：回退缓存模式。
    }
    if (pauseEpochBefore != _userPauseEpoch) {
      debugPrint(
        '[AudioFocus] event=$focusChange dropped: 用户暂停已接管'
        ' (epoch $pauseEpochBefore→$_userPauseEpoch)',
      );
      return;
    }
    if (mode != _lastCallMode) {
      // 分类前先消化 mode 变化：进入通话 / 离开通话。
      _onCallModeEvent(mode);
    }
    final kind = _classifyFocusEvent(focusChange, mode);
    final action = classifyFocusAction(
      kind: kind,
      mode: _interruptionMode,
      ignore: _ignoreAudioFocus,
      playing: _activePlayer.playing,
      pausedByInterruption: _pausedByInterruption,
      duckedByInterruption: _duckedByInterruption,
      pausedByCall: _pausedByCall,
    );
    // D7：结构化日志，分支与状态一并留痕。
    debugPrint(
      '[AudioFocus] event=$focusChange callMode=$mode '
      'mode=${_interruptionMode.name} '
      'policy=${mapFocusPolicy(ignoreAudioFocus: _ignoreAudioFocus, mode: _interruptionMode).name} '
      'playing=${_activePlayer.playing} pausedByInt=$_pausedByInterruption '
      'ducked=$_duckedByInterruption pausedByCall=$_pausedByCall '
      'action=${action.runtimeType}',
    );
    _executeFocusAction(action);
  }

  /// 焦点事件分类：通话态优先归 callStart；其余按 focusChange 值映射。
  FocusEventKind _classifyFocusEvent(int focusChange, int callMode) {
    if (_isCallMode(callMode)) {
      // 通话态到达的 GAIN(+1) 只记 none（不动作）：通话中点播成功后收到的
      // 系统 GAIN 不能再被当成 callStart 二次暂停；其余通话事件仍归 callStart。
      return focusChange == 1 ? FocusEventKind.none : FocusEventKind.callStart;
    }
    switch (focusChange) {
      case 1:
        return FocusEventKind.gain;
      case -1:
        return FocusEventKind.loss;
      case -2:
      case -3:
        return FocusEventKind.transient;
      default:
        return FocusEventKind.none;
    }
  }

  /// 执行焦点决策动作（副作用翻译层）。
  void _executeFocusAction(FocusAction action) {
    switch (action) {
      case FocusNone():
        return;
      case FocusPausePermanent():
        // 永久抢占：暂停 + 清全部自动恢复标记，不自动恢复。
        // ignore: discarded_futures
        _pauseForFocus(clearFlags: true);
        return;
      case FocusPauseForInterruption():
        // ignore: discarded_futures
        _pauseForFocus(clearFlags: false);
        _pausedByInterruption = true;
        _interruptionPausedAt = DateTime.now();
        return;
      case FocusPauseForCall():
        // ignore: discarded_futures
        _pauseForFocus(clearFlags: false);
        _pausedByInterruption = false;
        _interruptionPausedAt = null;
        // 通话暂停前若在 duck，先还原音量再置通话标记。
        _restoreDuckVolumeIfDucked();
        _pausedByCall = true;
        _callPausedAt = DateTime.now();
        _startCallAliveHeartbeat();
        _syncCallModePoll();
        return;
      case FocusResume():
        _pausedByInterruption = false;
        final interruptedAt = _interruptionPausedAt;
        _interruptionPausedAt = null;
        if (isInterruptionAutoResumeStale(pausedAt: interruptedAt)) {
          // 深睡唤醒后集中放行的陈旧 GAIN：不自动起播，保持暂停。
          debugPrint(
            '[AudioFocus] 忽略陈旧的中断恢复事件（暂停已超过 '
            '${kInterruptionAutoResumeMaxAge.inMinutes} 分钟），保持暂停',
          );
          _syncCallModePoll();
          return;
        }
        // 恢复走 playCommand() 自愈链（含命令派发错误归属与伴唱轨跟随），
        // 不再裸调 _activePlayer.play()。
        // ignore: discarded_futures
        _resumeActiveAfterInterruption();
        return;
      case FocusResumeAfterCall():
        _pausedByCall = false;
        // 以最后一次存活心跳为准（无心跳记录时退回进入通话暂停的时刻）：
        // 真实长通话期间心跳持续刷新→不过期；深睡冻结期间心跳停摆→过期。
        final callAliveAt = _callAliveAt ?? _callPausedAt;
        _callPausedAt = null;
        _stopCallAliveHeartbeat();
        _syncCallModePoll();
        if (isCallAutoResumeStale(lastAliveAt: callAliveAt)) {
          // 深睡唤醒后集中放行的陈旧 callEnd：不自动起播，保持暂停。
          debugPrint(
            '[AudioFocus] 忽略陈旧的通话结束恢复事件（存活心跳已超时 '
            '${kCallAliveFreshWindow.inMinutes} 分钟），保持暂停',
          );
          return;
        }
        // ignore: discarded_futures
        _resumeActiveAfterInterruption();
        return;
      case FocusDuck():
        // ignore: discarded_futures
        _enterDuck();
        return;
      case FocusRestoreVolume():
        // ignore: discarded_futures
        _restoreDuckVolume();
        return;
    }
  }

  /// 焦点 / 通话路径暂停：先收淡化（keepVolume），暂停后做不可闻音量还原。
  Future<void> _pauseForFocus({required bool clearFlags}) async {
    // 任何动作前先 abortCrossfade(keepVolume:true)，避免被淡出的那一路继续响；
    // 不立即拉满 incoming，防止「切歌时音量突然变大」。
    abortCrossfade(keepVolume: true);
    if (_activePlayer.playing) {
      // ignore: discarded_futures
      await _activePlayer.pause();
    }
    // 伴唱轨同步暂停：否则伴奏继续响，表现为「暂停后还有伴奏声」。
    final accompany = _accompanyPlayer;
    if (accompany != null && _accompanyMix != null) {
      try {
        await accompany.pause();
      } catch (_) {}
    }
    if (clearFlags) {
      // LOSS 永久抢占：先还原 duck 满音量（清 duck 标记前），再清全部自动恢复标记；
      // 否则 _restoreVolumeAfterSilence 仍按 duckFactor=0.5 写，清标后没人写回 → 永久 0.5。
      if (_duckedByInterruption) {
        await _restoreDuckVolume();
      }
      _pausedByInterruption = false;
      _duckedByInterruption = false;
      _pausedByCall = false;
      _interruptionPausedAt = null;
      _callPausedAt = null;
      _stopCallAliveHeartbeat();
    }
    _syncCallModePoll();
    // 暂停已生效：不可闻时把音量放回目标值（issue #254 残留态修复）。
    await _restoreVolumeAfterSilence();
  }

  /// duck 独立斜坡 token：避免与交叉淡化斜坡 / abort 补偿斜坡抢占同一音量通道。
  int _duckRampToken = 0;

  /// 进入 duck：150ms 短斜坡把主路 + 伴唱路压到 [kDuckVolumeRatio]。
  Future<void> _enterDuck() async {
    if (_duckedByInterruption) return; // 嵌套 TRANSIENT 幂等
    _duckedByInterruption = true;
    await _rampDuckVolumes();
  }

  /// 退出 duck：150ms 短斜坡还原目标音量。
  Future<void> _restoreDuckVolume() async {
    if (!_duckedByInterruption) return;
    _duckedByInterruption = false;
    await _rampDuckVolumes();
  }

  /// 按当前 [_duckFactor] 把主路 + 伴唱路平滑到目标音量（150ms / 6 步）。
  ///
  /// 独立 token 与交叉淡化斜坡互斥：淡化推进中活动播放器音量由 crossfade 斜坡持有，
  /// 这里只跟随伴唱路；淡化结束后由 [_applyVolumes] / 收尾斜坡对齐活动路。
  Future<void> _rampDuckVolumes() async {
    final token = ++_duckRampToken;
    final mix = _accompanyMix;
    final originalTarget =
        (mix == null
            ? _userVolume * _vnAttenLinear
            : mix
                  .volumes(userVolume: _userVolume, attenuation: _vnAttenLinear)
                  .original) *
        _duckFactor;
    final accompanyTarget =
        (mix == null
            ? 0.0
            : mix
                  .volumes(userVolume: _userVolume, attenuation: 1.0)
                  .accompany) *
        _duckFactor;
    final active = _crossfading ? null : _activePlayer;
    final accompany = _accompanyPlayer;
    // 每路初始音量与目标在循环前捕获一次：绝对插值不能每步再从当前值折返，
    // 否则 6 步只走到目标约 66%（duck 压不到 50%、还原也回不满）。
    final ramps = <({AudioPlayer p, double from, double target})>[
      if (active != null)
        (p: active, from: active.volume, target: originalTarget),
      if (accompany != null)
        (p: accompany, from: accompany.volume, target: accompanyTarget),
    ];
    const steps = 6;
    const ms = 150;
    final stepMs = (ms / steps).round();
    for (var i = 1; i <= steps; i++) {
      if (token != _duckRampToken) return;
      final k = i / steps;
      for (final r in ramps) {
        try {
          // 最后一步精确写入目标，避免浮点残留。
          final v = i == steps ? r.target : r.from + (r.target - r.from) * k;
          await r.p.setVolume(v);
        } catch (_) {}
      }
      await Future<void>.delayed(Duration(milliseconds: stepMs));
    }
  }

  /// duck 中先还原音量（清标记前调用）；非 duck 空操作。
  void _restoreDuckVolumeIfDucked() {
    if (_duckedByInterruption) {
      // ignore: discarded_futures
      _restoreDuckVolume();
    }
  }

  /// 中断结束后恢复当前活动播放器：内部走 [playCommand] 自愈链，
  /// 避免绕过命令派发 / 错误归属 / 伴唱轨跟随；恢复后由 owner 重新申请焦点。
  /// D2b：由焦点 owner（主播放器）代发一次「只申请焦点、不改播放状态」的请求；
  /// owner 已持有焦点时原生为空操作。点播 / 恢复 / 起播兜底统一走这里。
  void _reacquireOwnerFocus() {
    // ignore: discarded_futures
    _mainPlayer.reacquireOwnerFocus();
  }

  Future<void> _resumeActiveAfterInterruption() async {
    final handler = autoResumeRequest;
    if (handler != null) {
      try {
        // 焦点 GAIN / 通话挂断的自动恢复也必须走上层 resume()：那里才有
        // 「暂停淡入淡出」的 0.01 起步 + 500ms 斜坡；此前直调 playCommand()
        // 会以暂停时已还原的满音量直接起播，听感是恢复没有淡入。
        await handler();
        return;
      } catch (e) {
        // 上层回调异常不吞掉自动恢复：回退旧路径。
        // ignore: avoid_print
        print('[AudioFocus] autoResumeRequest 失败，回退 playCommand: $e');
      }
    }
    await playCommand();
    // D2b：active=aux 失焦后再次播放，由 owner 代发一次焦点请求。
    _reacquireOwnerFocus();
  }

  Future<void> _configureAudioSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
      // MD3Music fork: 停用 audio_session 的音频焦点请求（setActive(false)）。
      // 焦点由 Media3 的 AudioFocusManager 唯一持有（handleAudioFocus=true），
      // 原始事件经 just_audio fork 转发到 audioFocusChangeStream；避免双焦点
      // 内斗（Media3 与 audio_session 交替 request/abandon 导致播放反复暂停）。
      // 拔耳机由 Media3 的 becomingNoisy 自动暂停（不标记可自动恢复）。
      await session.setActive(false);
    } catch (e) {
      // P2-2: 焦点/会话配置失败必须留痕，否则无法用 logcat 排障
      // ignore: avoid_print
      print('[AudioFocus] configure audio session failed: $e');
    }
  }

  Future<void> play() async {
    // 用户主动播放：清除中断 / 通话暂停标记（避免后续无关 GAIN 误恢复）；
    // duck 中先还原音量再清标记。
    _clearInterruptionFlags(restoreDuckVolume: true);
    await _activePlayer.play();
    await _playAccompany();
    // D2b：用户点播后由 owner 代发一次焦点请求（owner 已持有焦点时为空操作）。
    _reacquireOwnerFocus();
  }

  /// 派发播放命令后立即返回；底层Future会持续到暂停/曲目结束，不能阻塞切歌流程。
  /// 异步错误仍由本方法接收，并交给当前调用方按播放请求归属处理。
  Future<void> playCommand({
    void Function(Object error, StackTrace stackTrace)? onError,
  }) async {
    // 矩阵 #7：用户中断中 / 通话中点播接管——清中断、通话暂停标记并还原 duck 音量。
    _clearInterruptionFlags(restoreDuckVolume: true);
    final player = _activePlayer;
    await dispatchPlaybackCommand(
      player.play(),
      onError: (error, stackTrace) {
        DiagnosticLogger.instance.e(
          '[Playback] play command future failed: ${error.runtimeType}',
        );
        try {
          onError?.call(error, stackTrace);
        } catch (callbackError) {
          DiagnosticLogger.instance.e(
            '[Playback] play error handler failed: ${callbackError.runtimeType}',
          );
        }
      },
    );
    // 伴唱轨同步恢复：原曲起播后伴奏也必须跟上，否则两路时轴分叉。
    await _playAccompany();
    // D2b：点播接管后由 owner 代发一次焦点请求（owner 已持有焦点时为空操作）。
    _reacquireOwnerFocus();
  }

  /// 伴唱轨跟随原曲起播（伴唱未开启时是空操作）。
  Future<void> _playAccompany() async {
    final player = _accompanyPlayer;
    if (player == null || _accompanyMix == null) return;
    // 起播前再对齐一次 session id：输出通路重建后活动播放器可能换了 session。
    await _shareActiveAudioSession(player);
    try {
      if (!player.playing) {
        // ignore: discarded_futures
        player.play();
      }
    } catch (_) {}
  }

  Future<void> pause() async {
    // 用户主动暂停：清全部自动恢复标记（含通话暂停标记——通话中用户点暂停，
    // 挂断后不再自动恢复）；中断引起的暂停不在 GAIN 时自动恢复。
    // 不在这里起 duck 还原斜坡：紧跟着就会暂停，下面的 _restoreVolumeAfterSilence()
    // 会在静音态直接写回目标音量；若起 150ms 斜坡，用户快速点恢复时旧斜坡会延续
    // 进淡入窗口把音量拉到满值（听感「恢复播放没有淡入」）。
    // 注意：用户主动暂停**不释放**焦点（原生侧不 abandon）。
    // 代次自增先于任何 await：在途的异步焦点事件（await getAudioMode 跨越本
    // 次暂停的）回来后据此作废，不会在清标之后重新置位中断暂停标记。
    _userPauseEpoch++;
    _cancelDuckRampAndClearFlags();
    // 淡化进行中被暂停：先收掉正在淡出的那一路，否则它会继续响。
    // keepVolume：紧接着就 pause，恢复音量只会让淡入中的一路先"升上去"再停
    // （用户实测报的「点暂停时音量突然变大」）。
    abortCrossfade(keepVolume: true);
    await _activePlayer.pause();
    // 伴唱轨同步暂停：否则伴奏继续响，表现为「暂停后还有伴奏声」。
    final accompany = _accompanyPlayer;
    if (accompany != null && _accompanyMix != null) {
      try {
        await accompany.pause();
      } catch (_) {}
    }
    // MD3Music fork（issue #254）：暂停已生效，此时把音量放回目标值是**不可闻**的，
    // 但能让下一次恢复播放一定有正确音量。此前这里（以及下面的 seek 起手）留下的
    // 半截淡出音量是单向的：abortCrossfade(keepVolume:true) 故意不恢复，
    // PlayerProvider 的恢复淡入又在默认关闭「暂停淡入淡出」时不写音量，
    // 于是「淡化/淡出中被暂停 → 再点播放」得到 playing=true、进度在走、
    // 却完全无声，且反复点播放也修不回来（再没有代码会写这个音量）。
    // keepVolume 的原意只是「别在暂停前让音量弹上去」，放到暂停之后执行即两全。
    await _restoreVolumeAfterSilence();
  }

  /// 静音状态下把音量恢复到目标值（幂等；不涉及斜坡，不会产生可闻跳变）。
  ///
  /// 与 [startCrossfade] 的斜坡互斥：斜坡推进中写音量会与斜坡抢同一个通道
  /// （正是切歌爆音/音量忽大忽小的来源），因此淡化中不做任何事，交给斜坡收尾。
  Future<void> _restoreVolumeAfterSilence() async {
    if (!canRestoreVolumeAfterSilence(crossfading: _crossfading)) return;
    try {
      await _applyVolumes();
    } catch (_) {}
  }

  Future<void> stop() async {
    // 用户主动停止：清全部中断 / 通话 / duck 标记并取消在途 duck 斜坡；
    // 停止后由下方 _restoreVolumeAfterSilence() 在静音态写回目标音量（无需 150ms 斜坡）。
    // 停止后不因残留标记被后续 GAIN 误恢复（矩阵 #6 / §4.1）。
    _userPauseEpoch++;
    _cancelDuckRampAndClearFlags();
    abortCrossfade(keepVolume: true);
    await _mainPlayer.stop();
    final aux = _auxPlayer;
    if (aux != null) await aux.stop();
    // 停止后同样把音量放回目标值（静音状态下的写入不可闻），否则下一次起播
    // 会带着上一轮被打断的淡出音量（同 pause() 的 issue #254 残留态）。
    await _restoreVolumeAfterSilence();
    // 停止播放即结束伴唱会话（伴唱状态由上层另行清理）。
    final accompany = _accompanyPlayer;
    if (accompany != null) {
      _accompanyMix = null;
      try {
        await accompany.stop();
      } catch (_) {}
    }
    // 端侧分离也要一起关掉，否则下次起播会带着旧的流式状态
    if (_stemActive) {
      _stemActive = false;
      await StemSeparationService.instance.setEnabled(false);
    }
  }

  Future<void> seek(Duration position) async {
    abortCrossfade();
    await _activePlayer.seek(position);
    // 伴唱轨同步定位：两路必须指向同一时刻，否则歌词与伴奏错位。
    await _seekAccompany(position);
    // 端侧分离：seek 后必须让模型丢弃旧音频的流式状态。
    //
    // 主路径已经在原生侧做了（`DefaultAudioSink.flush()` 补调
    // `audioProcessingPipeline.flush()` → `StemSeparateProcessor.onFlush()`
    // → `session.flush()` 置重置标志）。这里再显式调一次是**兜底**：
    // 个别 ROM / 低版本上 `onPositionReset` 未必走同一条路径，而残留旧状态
    // 的后果是「拖动进度后分离失效 + 串音」，很难让用户自行恢复。
    // 该调用幂等且极廉价（原生只置一个 volatile 标志），重复调用无副作用。
    if (_stemActive) {
      await StemSeparationService.instance.reset();
    }
  }

  // ==== 伴唱（伴奏轨）====

  /// 伴唱播放器（懒创建）。
  ///
  /// 用 `_createPlayer(aux: true)` 的同款配置：`androidApplyAudioAttributes: false`
  /// → 不请求音频焦点（否则同 app 的第二次焦点请求会让主播放器收到
  /// AUDIOFOCUS_LOSS，把正在播的原曲掐掉）。
  ///
  /// 额外在 native 侧置「静默会话」角色（[AudioPlayer.setSilentSession]）：
  /// 伴唱只出声、不进系统媒体会话，通知栏/媒体卡片/锁屏始终跟随原曲。
  /// 同时通过 setSharedAudioSessionId 共享活动播放器的 audioSessionId：没有自己的
  /// MediaSession 时，小米/HyperOS 会在原曲出声时把伴奏轨自动 duck 到无声；挂到
  /// 主播放器已关联 MediaSession 的 session 上（hasUid=true）即可避免。
  AudioPlayer _accompanyInstance() {
    final existing = _accompanyPlayer;
    if (existing != null) return existing;
    final player = _createPlayer(aux: true);
    _accompanyPlayer = player;
    // 主轨若裁掉首尾静音，伴唱必须用同一规则，避免两路时间轴错位。
    // ignore: discarded_futures
    player.setEdgeSilenceSkip(_edgeSilenceSkipEnabled);
    _watchSessionIds(player);
    // 静默会话标志必须在第一次 play() 之前下发，否则 native 的 play() 已经
    // 把本实例设为系统活跃会话（通知栏会跳到伴奏）。
    // ignore: discarded_futures
    player.setSilentSession(true);
    // 伴唱轨位置漂移校正：两路各自解码会缓慢错开，超阈值即重新对齐。
    _accompanyDriftSub = player.positionStream.listen(
      _onAccompanyPosition,
      onError: (Object _) {},
    );
    // 伴唱轨 ready 后补发被 loading 吞掉的 seek（just_audio 在 loading 态
    // 静默丢弃 seek），并立即做一次对齐校正。
    _accompanyStateSub = player.playerStateStream.listen(
      _onAccompanyState,
      onError: (Object _) {},
    );
    return player;
  }

  StreamSubscription<Duration>? _accompanyDriftSub;

  StreamSubscription<PlayerState>? _accompanyStateSub;

  /// 让伴唱轨共享当前活动播放器的 audioSessionId。
  ///
  /// 伴唱轨是「静默会话」（不建 MediaSession）；小米/HyperOS 会在原曲出声时把
  /// 这条没有 MediaSession 关联的 AudioTrack 直接 duck 到无声 —— 表现正是
  /// 「原曲暂停时伴奏正常、原曲一播放就听不见伴奏」。挂到活动播放器已与
  /// MediaSession 关联的 session 上（hasUid=true）即可避免；同时均衡器/音量
  /// 均衡对两路继续共用同一条 effect 链。
  ///
  /// 必须在 AudioTrack 创建前（setUrl / play 之前）下发。
  Future<void> _shareActiveAudioSession(AudioPlayer player) async {
    final id = _activePlayer.androidAudioSessionId;
    if (id == null || id == 0) return;
    try {
      await player.setSharedAudioSessionId(id);
    } catch (_) {}
  }

  /// 伴唱轨装载期间被丢弃的 seek 目标（loading 态 seek 不生效）。
  ///
  /// ready 后补发，避免「拖动进度条后伴奏停在旧位置」。
  Duration? _pendingAccompanySeek;

  /// 伴唱轨装载后是否还需要一次「就绪对齐」。
  ///
  /// 只在首次 ready 时消费一次；**不能**每次 ready 都强制 seek —— seek 会让
  /// 播放器回到 buffering（isPlaying=false → 重新 startRenderers），ready 后又
  /// 强制 seek，形成 seek→buffering→ready→seek 风暴（实测 14s 内 7000+ 次
  /// isPlaying 抖动、AudioSink 反复 pause/play，伴奏听起来就是没声）。
  bool _accompanyNeedsInitialAlign = false;

  /// 最近一次下发伴唱 seek 的时间，用于抑制 seek 风暴。
  DateTime? _accompanyLastSeekAt;

  /// 诊断日志节流（排查「伴奏总比原曲慢」）。
  DateTime? _lastAccompanySyncLogAt;

  /// 伴唱轨播放倍速基准（用户倍速，不含同步校正）。
  double _accompanyBaseSpeed = 1.0;

  /// 已下发给伴唱轨的倍速（用于去重，避免每个位置事件都发通道）。
  double _accompanyAppliedSpeed = 1.0;

  /// 由主播放器位置推算伴唱目标位置（夹在 0..伴奏时长 内）。
  ///
  /// 注意这里必须夹到**伴奏轨**的时长，不是主曲时长：伴奏常常比原曲短
  /// （纯伴奏少掉片头/片尾），用主曲时长上界会让 seek 目标定到伴奏末尾之外
  /// ——seek 被平台丢弃或跳到结尾，表现就是「怎么调都不准」。
  ///
  /// 不再叠加任何「同步偏移」：两路各自 AudioTrack 的排队深度不同，这层物理
  /// 延迟差无法用媒体位置修正；偏移与自动对齐体系已整体移除，只保留媒体位置
  /// 对齐 + 倍速追赶的漂移校正。
  Duration _accompanyTarget(Duration mainPos) {
    var target = mainPos;
    if (target < Duration.zero) target = Duration.zero;
    final dur = _accompanyPlayer?.duration;
    if (dur != null && target > dur) target = dur;
    return target;
  }

  /// 触发一次「跳转对齐」的最小偏差。
  ///
  /// 不能按 50ms 持续追：每次 seek 本身要停顿 300~400ms，追 50ms 会变成
  /// 「跳→落后→再跳」的无限切进度。阈值必须明显高于 seek 停顿，这里取
  /// 800ms：阈值以下的残差交给倍速追赶（无停顿），更大的偏差（拖进度条、
  /// 长时间卡顿/暂停恢复）才值得付一次 seek 的代价。
  static const int _kAccompanyJumpThresholdMs = 800;

  /// 向前跳转的提前量（伴奏落后时）。
  ///
  /// seek 会让伴唱轨停顿约 350~400ms（MediaCodec flush + 重新预滚）；真机日志
  /// 实测「跳转前 drift=1504、跳转后 drift=90」，说明停顿约 390ms。取 400ms，
  /// 跳完的残差接近 0，剩下的交给倍速追赶抹平。
  static const int _kAccompanyJumpLeadMs = 400;

  /// 两次跳转的最小间隔，避免 seek 后位置尚未刷新时连续再跳。
  static const Duration _kAccompanySeekCooldown = Duration(seconds: 2);

  /// 倍速追赶的死区（毫秒）：残差小于该值视为已对齐，立刻恢复原速。
  ///
  /// 取 10ms：真机日志里位置取样非常稳定（残差长期恒定在同一个整数），说明
  /// 读数噪声远小于此；旧值 40ms 会把残差钉在 39ms 不再收敛，正是「总是差
  /// 一点、伴奏偏后」的来源。
  static const int _kAccompanySpeedDeadbandMs = 10;

  /// 倍速追赶的期望追平时间（毫秒）：按「残差 / 该时间」换算追赶比例。
  ///
  /// 越小的值追得越猛。600ms 让 100ms 的残差直接顶到 [_kAccompanyCatchUpMaxRatio]，
  /// 几十毫秒的残差则只轻微加速，从而在 1~2 秒内收敛且不产生可闻的持续变速。
  static const int _kAccompanyCatchUpWindowMs = 600;

  /// 倍速追赶的最大比例（相对用户倍速）。
  ///
  /// just_audio 在 Android 侧用 Sonic 做时间拉伸（音高不变），但仍取 12% 上限：
  /// 过大的比率会让伴奏音色发闷；12% 已能把 800ms 内的残差在数秒内抹平。
  static const double _kAccompanyCatchUpMaxRatio = 0.12;

  /// 倍速追赶的最小比例：越过死区后至少加速/减速这么多，避免边缘抖动。
  static const double _kAccompanyCatchUpMinRatio = 0.01;

  /// 诊断：每秒最多打印一次两路位置/漂移/倍速（定位固定滞后还是逐渐变慢）。
  void _logAccompanySync(
    AudioPlayer main,
    AudioPlayer player,
    Duration accompanyPos,
  ) {
    final now = DateTime.now();
    final last = _lastAccompanySyncLogAt;
    if (last != null && now.difference(last) < const Duration(seconds: 1))
      return;
    _lastAccompanySyncLogAt = now;
    final drift = main.position.inMilliseconds - accompanyPos.inMilliseconds;
    // ignore: avoid_print
    print(
      '[AccompanySync] main=${main.position.inMilliseconds} '
      'acc=${accompanyPos.inMilliseconds} drift=$drift '
      'speed(main=${main.speed},acc=${player.speed}) '
      'ready=${player.processingState} pwr=${player.playing}',
    );
  }

  /// 每 5 秒最多打印一次各路 AudioTrack 排队深度（诊断）。
  DateTime? _lastOutputLatencyLogAt;

  Future<void> _logAccompanyOutputLatency() async {
    final now = DateTime.now();
    final last = _lastOutputLatencyLogAt;
    if (last != null && now.difference(last) < const Duration(seconds: 5))
      return;
    _lastOutputLatencyLogAt = now;
    try {
      final snapshot = await MusicHapticsService.instance
          .queryOutputLatencyTracks();
      final raw = await MusicHapticsService.instance.queryOutputLatencyRaw();
      // ignore: avoid_print
      print('[AccompanyLatency] tracks=${snapshot ?? "unavailable"}');
      // ignore: avoid_print
      print('[AccompanyLatencyRaw] ${raw ?? "unavailable"}');
    } catch (_) {
      // 诊断失败不影响播放
    }
  }

  /// 下发伴唱倍速（去重）。
  void _applyAccompanySpeed(AudioPlayer player, double speed) {
    final target = speed.clamp(0.25, 4.0);
    if ((target - _accompanyAppliedSpeed).abs() < 1e-3) return;
    _accompanyAppliedSpeed = target;
    // ignore: discarded_futures
    player.setSpeed(target).catchError((Object _) {});
  }

  /// 用倍速把残差追平（无 seek 停顿）。
  ///
  /// [driftMs] 为「目标位置 − 伴奏当前位置」：正值 = 伴奏落后 → 加速追赶；
  /// 负值 = 伴奏超前 → 减速等待。比例按残差线性换算并夹在
  /// [minRatio] ~ [_kAccompanyCatchUpMaxRatio] 之间，落入
  /// [_kAccompanySpeedDeadbandMs] 死区即恢复原速。
  ///
  /// 相比 seek：不打断解码、不产生 300~400ms 的停顿，因此可以反复微调；
  /// 相比固定小比例（旧版 ±6%）：残差越大追得越快，收敛时间更短。
  void _applyAccompanyCatchUp(AudioPlayer player, int driftMs) {
    final abs = driftMs.abs();
    if (abs <= _kAccompanySpeedDeadbandMs) {
      _applyAccompanySpeed(player, _accompanyBaseSpeed);
      return;
    }
    // 量化到 1% 步进：位置流每 ~100ms 来一次，不量化会让每个事件都重新下发
    // setSpeed，反复重建 Sonic 处理器反而制造抖动。
    final rawRatio = (abs / _kAccompanyCatchUpWindowMs).clamp(
      _kAccompanyCatchUpMinRatio,
      _kAccompanyCatchUpMaxRatio,
    );
    final ratio = (rawRatio * 100).round() / 100.0;
    final target = driftMs > 0
        ? _accompanyBaseSpeed * (1 + ratio)
        : _accompanyBaseSpeed * (1 - ratio);
    _applyAccompanySpeed(player, target);
  }

  /// 计算跳转目标：伴奏落后（drift > 0）时向前多推 [_kAccompanyJumpLeadMs]，
  /// 补偿 seek 后的停顿；向后跳不额外推。
  ///
  /// 上界同样必须用**伴奏轨**时长（理由见 [_accompanyTarget]）：这里已经叠加了
  /// 400ms 提前量，再用主曲时长裁剪更容易把目标顶到伴奏范围之外。
  Duration _accompanyJumpTarget(Duration target, int driftMs) {
    var t = driftMs > 0
        ? target + const Duration(milliseconds: _kAccompanyJumpLeadMs)
        : target;
    if (t < Duration.zero) t = Duration.zero;
    final dur = _accompanyPlayer?.duration;
    if (dur != null && t > dur) t = dur;
    return t;
  }

  /// 偏差超过阈值时安排一次跳转（带冷却）。返回 true 表示已发起 seek。
  bool _jumpAccompanyIfNeeded(AudioPlayer player, int driftMs) {
    if (driftMs.abs() <= _kAccompanyJumpThresholdMs) return false;
    final now = DateTime.now();
    final last = _accompanyLastSeekAt;
    if (last != null && now.difference(last) < _kAccompanySeekCooldown) {
      return false;
    }
    _accompanyLastSeekAt = now;
    _applyAccompanySpeed(player, _accompanyBaseSpeed);
    return true;
  }

  /// 伴唱轨 ready：补发挂起的 seek；装载后的首次 ready 再做一次对齐。
  void _onAccompanyState(PlayerState state) {
    if (state.processingState != ProcessingState.ready) return;
    final pending = _pendingAccompanySeek;
    if (pending != null) {
      _pendingAccompanySeek = null;
      final player = _accompanyPlayer;
      if (player != null) {
        // ignore: discarded_futures
        player.seek(pending).catchError((Object _) {});
      }
    }
    // 装载后的首次对齐：偏差大时用一次 seek（装载期主曲已经走了近 1s），
    // 否则直接交给倍速校正。
    if (_accompanyNeedsInitialAlign) {
      _accompanyNeedsInitialAlign = false;
      _alignAccompanyAfterLoad();
    }
  }

  /// 装载完成后的首次对齐（只执行一次）。
  void _alignAccompanyAfterLoad() {
    final player = _accompanyPlayer;
    final main = _activePlayer;
    if (player == null) return;
    if (!accompanyCanResync(
      ready: player.processingState == ProcessingState.ready,
    )) {
      return;
    }
    if (!main.playing) return;
    final mainPos = main.position;
    final accPos = player.position;
    _logAccompanySync(main, player, accPos);
    final target = _accompanyTarget(mainPos);
    final driftMs = (target - accPos).inMilliseconds;
    if (_jumpAccompanyIfNeeded(player, driftMs)) {
      final jump = _accompanyJumpTarget(target, driftMs);
      // ignore: avoid_print
      print(
        '[AccompanySync] initial jump → target=${jump.inMilliseconds} '
        'acc=${accPos.inMilliseconds} drift=$driftMs',
      );
      // ignore: discarded_futures
      player.seek(jump).catchError((Object _) {});
      return;
    }
    // 未超跳转阈值：交给倍速追赶，不再做固定 ±6% 变速。
    _applyAccompanyCatchUp(player, driftMs);
  }

  /// 伴唱轨位置漂移校正。
  ///
  /// 两路各自解码、各自推进，位置会缓慢错开（起播点不同、缓冲时机不同）。
  /// 普通漂移用倍速微调追赶（无停顿）；只有偏差极大（拖进度条/长时间卡顿）
  /// 才做一次 seek。主播放器是基准，绝不动它。
  void _onAccompanyPosition(Duration _) {
    // 不要用事件里携带的位置：positionStream 有 ~100ms 的投递间隔，拿旧位置
    // 跟主播放器当前位置比会平白多算出 ~100ms 且永远达不到「不算漂移」的稳态。
    // 直接读两路的 player.position（同一时刻取样）才是真实偏差。
    _resyncAccompany();
  }

  /// 实际执行漂移校正。
  ///
  /// 伴唱轨未 ready 时**跳过**：just_audio 的 seek 在 loading 态被静默丢弃，
  /// 由 [_onAccompanyState] 在 ready 后补做。
  void _resyncAccompany() {
    final mix = _accompanyMix;
    if (mix == null) return;
    final player = _accompanyPlayer;
    if (player == null) return;
    if (!accompanyCanResync(
      ready: player.processingState == ProcessingState.ready,
    )) {
      return;
    }
    final main = _activePlayer;
    if (!main.playing) return;
    // 两路都在同一时刻取样，避免用事件里的旧位置制造假漂移。
    final mainPos = main.position;
    final accompanyPos = player.position;
    _logAccompanySync(main, player, accompanyPos);
    final target = _accompanyTarget(mainPos);
    final driftMs = (target - accompanyPos).inMilliseconds;
    if (_jumpAccompanyIfNeeded(player, driftMs)) {
      final jump = _accompanyJumpTarget(target, driftMs);
      // ignore: avoid_print
      print(
        '[AccompanySync] jump → target=${jump.inMilliseconds} '
        'acc=${accompanyPos.inMilliseconds} drift=$driftMs',
      );
      // ignore: discarded_futures
      player.seek(jump).catchError((Object _) {});
      return;
    }
    // 阈值内：用倍速追赶剩余残差（无 seek 停顿），追平后自动恢复原速。
    _applyAccompanyCatchUp(player, driftMs);
  }

  /// 开启伴唱：装载伴奏 URL 并从 [position] 起播，与原曲并行出声。
  ///
  /// [mix] 为伴奏占比（0 = 纯原曲，1 = 纯伴奏）。
  /// 返回 false 表示装载失败（调用方据此 toast 并保持原状）。
  Future<bool> startAccompany(
    String url, {
    required AccompanyMix mix,
    required Duration position,
    double speed = 1.0,
  }) async {
    try {
      final player = _accompanyInstance();
      // 复用伴唱轨时也要重新对齐活动播放器的 session id（输出通路重建后会变）。
      await _shareActiveAudioSession(player);
      // 伴唱轨不参与响度归一（另一首歌，响度不同），但倍速要跟原曲一致，
      // 否则两路的时间轴会逐渐分叉。这里同时记下同步校正用的基准倍速。
      final baseSpeed = speed.clamp(0.25, 4.0);
      await player.setSpeed(baseSpeed);
      _accompanyBaseSpeed = baseSpeed;
      _accompanyAppliedSpeed = baseSpeed;
      // 复用伴唱轨时先清掉上一首的挂起 seek（否则会 seek 到旧位置）。
      _pendingAccompanySeek = null;
      // 装载后只做一次阈值对齐；seek 冷却清零（新会话允许一次校正）。
      _accompanyNeedsInitialAlign = true;
      _accompanyLastSeekAt = null;
      _lastAccompanySyncLogAt = null;
      var initialPos = position;
      if (initialPos < Duration.zero) initialPos = Duration.zero;
      final loadStart = DateTime.now();
      await player.setUrl(
        url,
        headers: const {},
        // 定位交给平台层 prepare 阶段一次性生效，避免 seek 竞态（同 setUrl）。
        initialPosition: initialPos,
      );
      // ignore: avoid_print
      print(
        '[AccompanySync] load=${DateTime.now().difference(loadStart).inMilliseconds}ms '
        'target=${initialPos.inMilliseconds} '
        'mainNow=${_activePlayer.position.inMilliseconds}',
      );
      _accompanyMix = mix;
      // 伴唱轨不参与响度归一（它没有自己的测量），但要跟随活动播放器的**放大**
      // 部分：旧实现靠共享 session 上的 LoudnessEnhancer 被动放大，现在必须显式同步。
      await _syncAccompanyPcmGain(immediate: true);
      await _applyVolumes();
      // 只有原曲正在播放时才让伴奏轨起播：暂停态下点击开启伴唱，伴奏必须
      // 保持静音就位，等用户恢复播放时由 `play()` / `_playAccompany()` 一起启动。
      if (_activePlayer.playing) {
        // 不 await play()：它的 Future 直到播放结束/暂停才完成。
        // ignore: discarded_futures
        player.play();
      }
      // 不要在这里再强制 seek：seek 会把刚起播的伴奏打回 buffering，
      // 若与「ready 后强制对齐」叠加会形成反复 seek 的风暴（伴奏始终没声）。
      // 首次 ready 由 _onAccompanyState 按漂移阈值做一次对齐即可。
      return true;
    } catch (e) {
      // ignore: avoid_print
      print('[Accompany] 装载失败: $e');
      await stopAccompany();
      return false;
    }
  }

  /// 开启端侧分离（只有一条输出管线，不需要第二路播放器）。
  ///
  /// 与 [startAccompany] 互斥：先确保在线伴奏轨已停掉，避免两条伴奏来源叠加。
  ///
  /// 返回 false 表示原生侧没接受（模型缺失 / 未就绪 / 算力不足），调用方据此
  /// toast 并保持原状。
  Future<bool> startStemSeparation({required double mix}) async {
    // 同一条输出不允许两种伴奏来源并存
    if (_accompanyMix != null) await stopAccompany();
    await StemSeparationService.instance.setMix(mix);
    final ok = await StemSeparationService.instance.setEnabled(true);
    if (!ok) return false;
    _stemActive = true;
    _ensureStemStatsPoller();
    await _applyVolumes();
    return true;
  }

  /// 分离期间每 2s 拉一次原生统计。
  ///
  /// 存在的意义：卡音是**间歇性**的，事后问「刚才卡了没」无法定位；而
  /// `skippedFrames` / `droppedBlocks` 的增长是欠载的硬指标。只有把这两个
  /// 量在播放中持续记录下来，真机上出了问题才有据可查（这正是上一轮
  /// 「一卡一卡」排查时最缺的东西）。
  void _ensureStemStatsPoller() {
    _stemStatsTimer?.cancel();
    _stemStatsTimer = Timer.periodic(const Duration(seconds: 2), (t) async {
      if (!_stemActive) {
        t.cancel();
        _stemStatsTimer = null;
        return;
      }
      await StemSeparationService.instance.refreshStats();
    });
  }

  Timer? _stemStatsTimer;

  /// 关闭端侧分离。
  Future<void> stopStemSeparation() async {
    _stemStatsTimer?.cancel();
    _stemStatsTimer = null;
    if (!_stemActive) {
      // 幂等：即便状态没置上也要把原生侧关掉（防止异常退出后残留）
      await StemSeparationService.instance.setEnabled(false);
      return;
    }
    _stemActive = false;
    await StemSeparationService.instance.setEnabled(false);
    await _applyVolumes();
  }

  /// 端侧分离的伴奏占比（0 = 纯原曲，1 = 纯伴奏）。
  Future<void> setStemMix(double mix) async {
    if (!_stemActive) return;
    await StemSeparationService.instance.setMix(mix);
  }

  /// 关闭伴唱：停掉伴奏轨，原曲音量恢复满值。
  Future<void> stopAccompany() async {
    _accompanyMix = null;
    _pendingAccompanySeek = null;
    _accompanyNeedsInitialAlign = false;
    _accompanyLastSeekAt = null;
    _lastAccompanySyncLogAt = null;
    final player = _accompanyPlayer;
    if (player != null) {
      try {
        await player.pause();
      } catch (_) {}
    }
    await _applyVolumes();
  }

  /// 伴唱轨与主播放器同步 seek。
  ///
  /// 伴唱轨未 ready（loading / idle）时**挂起**目标位置而不是直接 seek：
  /// `just_audio.seek()` 在 loading 态被静默丢弃（fork `just_audio.dart`
  /// 的 `case ProcessingState.loading: return;`），发过去也是白发。挂起后由
  /// [_onAccompanyState] 在 ready 时补发。
  Future<void> _seekAccompany(Duration position) async {
    final player = _accompanyPlayer;
    if (player == null || _accompanyMix == null) return;
    final target = _accompanyTarget(position);
    if (!accompanyCanResync(
      ready: player.processingState == ProcessingState.ready,
    )) {
      _pendingAccompanySeek = target;
      return;
    }
    _pendingAccompanySeek = null;
    // 用户主动 seek 已经完成两路对齐，取消装载后的首次对齐，并记一次冷却，
    // 避免位置上报尚未刷新时又被判定为漂移、立刻再 seek 一次。
    _accompanyNeedsInitialAlign = false;
    _accompanyLastSeekAt = DateTime.now();
    try {
      await player.seek(target);
    } catch (_) {}
  }

  /// 按当前音量下发两路的音量（在线伴唱固定纯伴奏：原曲静音、伴奏满音量）。
  ///
  /// 端侧分离走单条输出，原曲音量保持正常（混音在处理器里做，这里不折减）。
  /// 未开启任何伴唱时退化为改动前的单路行为（`_userVolume × 响度衰减`）。
  Future<void> _applyVolumes() async {
    final mix = _accompanyMix;
    final originalTarget =
        (mix == null
            ? _userVolume * _vnAttenLinear
            : mix
                  .volumes(userVolume: _userVolume, attenuation: _vnAttenLinear)
                  .original) *
        _duckFactor;
    final accompanyTarget =
        (mix == null
            ? 0.0
            : mix
                  .volumes(userVolume: _userVolume, attenuation: 1.0)
                  .accompany) *
        _duckFactor;
    try {
      if (!_crossfading) {
        await _activePlayer.setVolume(originalTarget);
      }
    } catch (_) {}
    final player = _accompanyPlayer;
    if (player != null && mix != null) {
      try {
        await player.setVolume(accompanyTarget);
      } catch (_) {}
    }
  }

  /// 当前活动播放器应输出的有效音量（已含原曲/伴唱占比、duck 与音量均衡衰减）。
  ///
  /// 上层暂停淡出收尾、恢复淡入终点、重载淡入终点必须读取这个单一事实源，
  /// 不能再自行用「用户音量 × 占比 × duck」重算，否则会漏掉音量均衡负增益。
  double get activePlaybackVolumeTarget => _activePlayerVolumeTarget;

  /// 非活动/待回收播放器（交叉淡化另一路）自己的有效音量。
  ///
  /// 不含伴唱混音（伴唱轨独立），只按该播放器自己的均衡衰减与全局 duck 计算；
  /// 与 [activePlaybackVolumeTarget] 不同，绝不能拿活动播放器的目标去写它。
  double _deckVolumeTarget(AudioPlayer p) =>
      _userVolume * _vnAttenuationFor(p) * _duckFactor;

  /// 伴唱模式下活动播放器的目标音量（含音量均衡衰减与 duck 因子）。
  double get _activePlayerVolumeTarget =>
      ((_accompanyMix == null
          ? _userVolume * _vnAttenLinear
          : (_accompanyMix!
                .volumes(userVolume: _userVolume, attenuation: _vnAttenLinear)
                .original)) *
      _duckFactor);

  /// 加载单源 URL。
  ///
  /// [initialPosition] 与 [setPlaylist] 同口径：交给平台层在 prepare 阶段
  /// 一次性定位，**不存在 seek 竞态**。传 null/zero 表示从头播。
  /// **不要**改成「加载后轮询等 ready 再 seek()」：`just_audio.seek()` 在
  /// `ProcessingState.loading` 时静默丢弃，超时分支落在这个状态就会从头播。
  Future<void> setUrl(
    String url, {
    double? loudnessLufs,
    double? loudnessPeakDb,
    Duration? initialPosition,
    dynamic tag,
  }) async {
    abortCrossfade();
    // 单曲模式不走 ConcatenatingAudioSource；下次 setPlaylist 会重新设置。
    _activeSource = null;
    // 音量均衡响度：歌曲未带响度时，回退查「url → 响度」缓存（KugouPlayUrl 解析时记录）
    if (loudnessLufs == null) {
      final cached = loudnessForUrl(url);
      loudnessLufs = cached?.lufs;
      loudnessPeakDb = cached?.peak;
    }
    _vnActive.lufs = loudnessLufs;
    _vnActive.peakDb = loudnessPeakDb;
    await _activePlayer.setUrl(
      url,
      headers: const {},
      initialPosition: initialPosition ?? Duration.zero,
      tag: tag,
    );
    await _applyNormalizationGainActive(immediate: true);
  }

  /// 设置用户音量（0..1）。淡化斜坡以它为上限。
  Future<void> setVolume(double volume) async {
    _userVolume = volume.clamp(0.0, 1.0);
    // 淡化中不要打断斜坡：新音量在斜坡结束时自然生效
    // 叠加音量均衡的衰减倍率（响歌压低）
    if (_crossfading) {
      // 取证：用户报「切歌时音量突然变大」，需要能区分「外部改音量被忽略」
      // 与「外部绕开这里直接写播放器」。这条日志是前者的判据。
      // ignore: avoid_print
      print('[VolAudit] setVolume(${_userVolume.toStringAsFixed(3)}) 淡化中被忽略');
      return;
    }
    // 伴唱开启时原曲音量要按比例折减（_applyVolumes 统一下发两路）。
    if (_accompanyMix != null) {
      await _applyVolumes();
      return;
    }
    await _activePlayer.setVolume(_userVolume * _vnAttenLinear * _duckFactor);
  }

  /// [initialPosition] 在平台层 prepare 时一次性定位，**不存在 seek 竞态**。
  ///
  /// 必须用它而不是「加载完再 `seek()`」：`just_audio.seek()` 在
  /// `ProcessingState.loading` 时**直接 return 静默丢弃**（见 just_audio.dart
  /// `seek()` 的 switch），因此依赖「等 ready 再 seek」的写法仍会偶发失效
  /// （Media3 在未播放时不保证自行进入 ready）。见铁律 18。
  Future<void> setPlaylist(
    List<UriAudioSource> sources, {
    int startIndex = 0,
    Duration? initialPosition,
  }) async {
    abortCrossfade();
    // 每次新建实例：一个 ConcatenatingAudioSource 不能同时 attach 到两个
    // 播放器上，而活动播放器会在交叉淡化时互换。
    final playlistSource = ConcatenatingAudioSource(children: []);
    if (sources.isNotEmpty) {
      playlistSource.addAll(sources);
    }
    _activeSource = playlistSource;
    await _activePlayer.setAudioSource(
      playlistSource,
      initialIndex: startIndex,
      initialPosition: initialPosition ?? Duration.zero,
    );
  }

  Future<void> addAudioSource(UriAudioSource source) async {
    await _activeSource?.add(source);
  }

  Future<void> addAllAudioSources(List<UriAudioSource> sources) async {
    await _activeSource?.addAll(sources);
  }

  /// 在指定位置插入音频源，不打断当前播放。
  /// 用于"下一首播放"等需要在队列中间插入的场景。
  Future<void> insertAudioSourceAt(int index, UriAudioSource source) async {
    await _activeSource?.insert(index, source);
  }

  /// 串行化原生无缝队列的修改，避免清尾与追加重叠时按过期索引移除。
  Future<void> _gaplessQueue = Future<void>.value();
  bool _edgeSilenceSkipEnabled = false;
  bool _hasGaplessNormalizationReservation = false;
  double? _gaplessNormalizationLufs;
  double? _gaplessNormalizationPeakDb;

  /// 把为下一首解析好的响度按当前均衡设置折算，并预约到原生曲目边界。
  /// 开关/参考值变化时也调用它，覆盖之前预约的旧增益。
  Future<void> _pushGaplessNormalizationReservation() async {
    if (!_pcmCarriesFullNormalizationGain ||
        !_hasGaplessNormalizationReservation) {
      return;
    }
    final gainDb = _vnEnabled
        ? VolumeNormalizationService.calcGainDb(
            lufs: _gaplessNormalizationLufs,
            peakDb: _gaplessNormalizationPeakDb,
            referenceLufs: _vnReferenceLufs,
          )
        : 0.0;
    try {
      await _activePlayer.setNextNormalizationGain(gainDb);
    } catch (e) {
      // ignore: avoid_print
      print('[Gapless] 下一首归一增益预约失败: $e');
    }
  }

  Future<void> _clearGaplessNormalizationReservation() async {
    _hasGaplessNormalizationReservation = false;
    _gaplessNormalizationLufs = null;
    _gaplessNormalizationPeakDb = null;
    if (!_pcmCarriesFullNormalizationGain) return;
    try {
      await _activePlayer.setNextNormalizationGain(null);
    } catch (e) {
      // ignore: avoid_print
      print('[Gapless] 清除下一首归一增益预约失败: $e');
    }
  }

  Future<void> _serializeGapless(Future<void> Function() action) {
    final result = _gaplessQueue.then((_) => action());
    _gaplessQueue = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  /// 无缝衔接：只把下一首追加到当前活动播放器的原生播放列表。
  /// 先把已经播过的项从队首清掉，再把索引之后的残留项清掉，保证原生队列
  /// 始终只有「当前这一首 + 最多一首预排」。不清理已播项的话，列表循环
  /// 绕回第一首后队列会永久增长，而且实际 currentIndex 会与应用层索引脱节。
  /// 由上层校验 token 后调用。
  Future<void> appendGaplessNext(
    String url, {
    dynamic tag,
    double? loudnessLufs,
    double? loudnessPeakDb,
  }) {
    return _serializeGapless(() async {
      final player = _activePlayer;
      var current = player.currentIndex;
      if (current == null) return;
      if (current > 0) {
        // 只移除当前项之前的项，不会移除正在出声的项，不打断当前曲。
        await player.removeAudioSourceRange(0, current);
        // removeRange 完成后当前项就是队首。
        current = 0;
      }
      final total = player.audioSources.length;
      if (total > current + 1) {
        await player.removeAudioSourceRange(current + 1, total);
      }
      await player.addAudioSource(AudioSource.uri(Uri.parse(url), tag: tag));
      _hasGaplessNormalizationReservation = true;
      _gaplessNormalizationLufs = loudnessLufs;
      _gaplessNormalizationPeakDb = loudnessPeakDb;
      await _pushGaplessNormalizationReservation();
    });
  }

  /// 收拢无缝预排队列：只保留当前曲，移除已播项及未消费的预排项。
  /// 不打断正在播的这一首；移除已播项也避免它留在原生列表里被后续操作误用。
  Future<void> clearGaplessNext() {
    return _serializeGapless(() async {
      await _clearGaplessNormalizationReservation();
      final player = _activePlayer;
      var current = player.currentIndex;
      if (current == null) return;
      final total = player.audioSources.length;
      if (total > current + 1) {
        await player.removeAudioSourceRange(current + 1, total);
      }
      if (current > 0) {
        await player.removeAudioSourceRange(0, current);
      }
    });
  }

  /// 无缝衔接的 PCM 边缘静音裁剪开关；下发到所有可能的输出轨。
  /// 辅轨/伴唱轨若晚创建也必须继承，否则裁剪后的主轨会和未裁剪的伴奏错位。
  Future<void> setEdgeSilenceSkipEnabled(bool enabled) async {
    _edgeSilenceSkipEnabled = enabled;
    final players = <AudioPlayer>{
      _mainPlayer,
      if (_auxPlayer != null) _auxPlayer!,
      if (_accompanyPlayer != null) _accompanyPlayer!,
    };
    for (final player in players) {
      try {
        await player.setEdgeSilenceSkip(enabled);
      } catch (e) {
        // ignore: avoid_print
        print('[Gapless] 跳过首尾静音开关下发失败: $e');
      }
    }
  }

  Future<void> setSpeed(double speed) async {
    await _activePlayer.setSpeed(speed);
    // 辅播放器同步倍速，避免淡入的那一首用回默认 1.0
    final aux = _auxPlayer;
    if (aux != null && aux != _activePlayer) {
      try {
        await aux.setSpeed(speed);
      } catch (_) {}
    }
    // 伴唱轨同步倍速：两路时间轴必须同速，否则越播越错位。
    final accompany = _accompanyPlayer;
    if (accompany != null && _accompanyMix != null) {
      final base = speed.clamp(0.25, 4.0);
      // 用户改倍速时重置同步校正基准（避免把 ±6% 的追赶倍速当成新基准）。
      _accompanyBaseSpeed = base;
      _accompanyAppliedSpeed = base;
      try {
        await accompany.setSpeed(base);
      } catch (_) {}
    }
  }

  Future<void> seekToNext() async {
    abortCrossfade();
    await _activePlayer.seekToNext();
  }

  Future<void> seekToPrevious() async {
    abortCrossfade();
    await _activePlayer.seekToPrevious();
  }

  Future<void> setLoopMode(LoopMode mode) async {
    await _activePlayer.setLoopMode(mode);
  }

  Future<void> setShuffleModeEnabled(bool enabled) async {
    await _activePlayer.setShuffleModeEnabled(enabled);
  }

  /// MD3Music fork v70（冷启动恢复认领）：冷启动恢复上次播放（paused）后，让原生把
  /// 恢复出来的实例设为活跃播放器/会话宿主（对齐 play() 激活序，但不置 playWhenReady）。
  /// 见 AudioPlayer.claimRestoredSession（just_audio fork）。
  Future<bool> claimRestoredSession() async {
    try {
      return await _activePlayer.claimRestoredSession();
    } catch (_) {
      return false;
    }
  }

  // ===================== 交叉淡化（crossfade） =====================

  /// 竞态 token：每次新的淡化/中止自增，进行中的斜坡循环检测到过期即中止。
  int _crossfadeToken = 0;
  bool _crossfading = false;

  /// 外部可订阅的 crossfade 状态流（sync 广播）。
  /// 供 EqualizerService 在小米设备上实现旁路：淡化开始前置位 true、结束复位 false，
  /// bypass 先于出声。
  final _crossfadingCtl = StreamController<bool>.broadcast();
  Stream<bool> get crossfadingStream => _crossfadingCtl.stream;

  /// 正在淡出的播放器（淡化结束或中止时回收）。
  AudioPlayer? _fadingOutPlayer;

  /// 正在淡入的播放器（中点前被中止时要把它收掉）。
  AudioPlayer? _fadingInPlayer;

  /// 是否已经过了交叉点（活动播放器已切给新歌）。
  bool _crossedOver = false;

  /// 已经 [prepareCrossfade] 成功、等待起播的播放器。
  AudioPlayer? _preparedPlayer;
  int _crossfadePrepareGeneration = 0;
  Future<void> _crossfadePrepareTail = Future<void>.value();

  /// 备用播放器当前的 automix 起始变速倍率（1.0 = 未变速）。
  ///
  /// 只是**过渡起点**的倍率：过渡内由 [startCrossfade] 的速率包络把它线性
  /// 收回 1.0（下一首不再整首变速），结束/中止后复位为 1.0。
  /// 手动切歌时仍由上层调 [resetAutomixRate] 兜底。
  double _preparedAutomixRate = 1.0;

  /// 备用播放器实际准备好的入场位置（对拍时为 incoming 首拍）。
  Duration _preparedCrossfadeStart = Duration.zero;

  /// 过渡内速率包络与收尾使用的用户倍速基准（prepare 时记录）。
  double _crossfadeUserSpeed = 1.0;

  double get preparedAutomixRate => _preparedAutomixRate;

  Duration get preparedCrossfadeStart => _preparedCrossfadeStart;

  /// abortCrossfade 里 fire-and-forget 的 retire 链（pause→seek0→恢复音量）。
  /// prepareCrossfade 复用同一播放器前必须先等它收尾：否则迟到的
  /// setVolume(_userVolume) 可能落在 prepare 的 setVolume(0) 之后，
  /// 新歌以全音量起播再被斜坡压回——听感像淡化反向的开端。
  Future<void>? _retireInFlight;

  bool get isCrossfading => _crossfading;

  void _setCrossfading(bool v) {
    if (_crossfading == v) return;
    _crossfading = v;
    _crossfadingCtl.add(v);
  }

  /// 当前不承担"当前歌曲"的那个播放器（首次使用时创建辅播放器）。
  AudioPlayer _standbyPlayer() {
    if (_activePlayer == _mainPlayer) {
      final existing = _auxPlayer;
      if (existing != null) return existing;
      final aux = _createPlayer(aux: true);
      _auxPlayer = aux;
      // ignore: discarded_futures
      aux.setEdgeSilenceSkip(_edgeSilenceSkipEnabled);
      // 辅播放器有独立会话，它的 id 一就绪就要通知均衡器去挂第二个实例
      _watchSessionIds(aux);
      return aux;
    }
    return _mainPlayer;
  }

  /// 把 [url] 加载到备用播放器并预缓冲，音量 0、不出声。
  ///
  /// 返回 true 表示可以随后立即调用 [startCrossfade]。
  /// [title]/[artist]/[artUri]：新歌元数据，加载到备用播放器时带 artUri，
  Future<bool> prepareCrossfade(
    String url, {
    double speed = 1.0,
    String? id,
    String? title,
    String? artist,
    String? artUri,
    double? loudnessLufs,
    double? loudnessPeakDb,
    double automixRate = 1.0,
    Duration incomingStart = Duration.zero,
  }) async {
    _preparedAutomixRate = automixRate;
    _preparedCrossfadeStart = Duration.zero;
    _crossfadeUserSpeed = speed;
    final generation = ++_crossfadePrepareGeneration;
    final previous = _crossfadePrepareTail;
    final turn = Completer<void>();
    _crossfadePrepareTail = turn.future;
    await previous;
    try {
      if (generation != _crossfadePrepareGeneration || _crossfading) {
        return false;
      }
      // 与 setUrl 同口径：调用方未传响度时回退查「url → 响度」缓存，
      // 避免 standby 衰减恒为 1.0、响歌淡入到满音量后收尾才被压低。
      if (loudnessLufs == null) {
        final cached = loudnessForUrl(url);
        loudnessLufs = cached?.lufs;
        loudnessPeakDb = cached?.peak;
      }
      final standby = _standbyPlayer();
      // 淡入段响度即正确：预加载时把新歌的响度/峰值写进 **standby 自己的状态**，
      // 再把增益下发到 standby 的 PCM 出口。活动播放器的状态完全不受影响
      //（旧实现的「存旧衰减 → 覆盖 → 还原」三步在这里彻底消失）。
      final standbyState = _vnStateOf(standby);
      standbyState.lufs = loudnessLufs;
      standbyState.peakDb = loudnessPeakDb;
      // 上一次 abort 留下的 retire 链（pause→seek0→恢复音量）若还在飞，
      // 必须先等它收尾再把这个播放器重新拉去当淡入方——否则 retire 末尾的
      // setVolume(_userVolume) 会落在下面的 setVolume(0) 之后，新歌以全音量
      // 起播再被斜坡压回，听感像淡化反向。
      final retire = _retireInFlight;
      if (retire != null) {
        _retireInFlight = null;
        await retire;
        if (generation != _crossfadePrepareGeneration) return false;
      }
      final isAux = standby != _mainPlayer;
      // ignore: avoid_print
      print('[Crossfade] 预加载到${isAux ? '辅' : '主'}播放器 …');
      await standby.setVolume(0);
      if (generation != _crossfadePrepareGeneration) {
        await _releaseStaleCrossfadePreparation(standby);
        return false;
      }
      // 新曲从平坦 EQ 起播（上一轮残留的过渡 EQ 不能带进来）
      try {
        await standby.setAutomixEq(0, 0, 0);
      } catch (_) {}
      await standby.setLoopMode(LoopMode.off);
      // automix 变速叠加在用户倍速之上；两端都钳在 just_audio 支持的区间内
      await standby.setSpeed((speed * automixRate).clamp(0.25, 4.0));
      if (generation != _crossfadePrepareGeneration) {
        await _releaseStaleCrossfadePreparation(standby);
        return false;
      }
      // setUrl 在加载完成后才返回，返回即可立即起播
      // 用带 artUri 的 AudioSource 加载：MediaSession 仅在 onMediaItemTransition 时
      // 同步系统封面（SystemUI 从 artUri 下载显示）；setUrl 无 artUri 时通知栏缺失封面，
      // 而 applySessionMetadata 的 bitmap 经 replaceMediaItem 注入不触发 MediaSession 同步。
      // 刻意不带 id（与 _setUrlAndPlay 口径一致）：framework MEDIA_ID 保持空串由
      // vivo hook 补 title|artist 身份，与 lrc_change extras 的 meidia_id 匹配口径一致。
      final artUriParsed = artUri != null ? Uri.tryParse(artUri) : null;
      final loaded = await standby.setAudioSource(
        AudioSource.uri(
          Uri.parse(url),
          tag: {
            'title': title ?? '',
            'artist': artist,
            'album': null,
            'artUri': artUriParsed?.toString(),
          },
        ),
      );
      if (generation != _crossfadePrepareGeneration) {
        await _releaseStaleCrossfadePreparation(standby);
        return false;
      }
      // 源已加载（sink 已建好）再下发新歌增益：这一路是淡入方，PCM 侧不建斜坡，
      // 淡入的第一帧就该是新歌自己的响度。旧歌的增益在它自己的播放器上，
      // 不受影响 —— 这就是「交叉淡化两路分不开」的修法。
      await _applyNormalizationGainTo(standby, immediate: true);
      if (generation != _crossfadePrepareGeneration) {
        await _releaseStaleCrossfadePreparation(standby);
        return false;
      }
      // 对拍入场相位：起播前（0 音量、未播放）把下一首定位到首拍。
      // 失败时回到 0s 并记录实际起点，由上层把计划降级为平滑过渡。
      if (incomingStart > Duration.zero) {
        try {
          await standby.seek(incomingStart);
          if (generation != _crossfadePrepareGeneration) {
            await _releaseStaleCrossfadePreparation(standby);
            return false;
          }
          final pos = standby.position;
          _preparedCrossfadeStart = pos > Duration.zero ? pos : Duration.zero;
        } catch (e) {
          // ignore: avoid_print
          print('[Crossfade] incoming 入场 seek 失败，回退 0s: $e');
          _preparedCrossfadeStart = Duration.zero;
          try {
            await standby.seek(Duration.zero);
          } catch (_) {}
        }
      }
      _preparedPlayer = standby;
      // ignore: avoid_print
      print('[Crossfade] 预加载完成 dur=${loaded?.inSeconds}s');
      return true;
    } catch (e) {
      if (generation == _crossfadePrepareGeneration) {
        _preparedPlayer = null;
      }
      // ignore: avoid_print
      print('[Crossfade] prepare 失败: $e');
      return false;
    } finally {
      turn.complete();
    }
  }

  Future<void> _releaseStaleCrossfadePreparation(AudioPlayer player) async {
    try {
      await player.pause();
      await player.seek(Duration.zero);
      // 用**这个播放器自己**的衰减还原，不能用活动播放器的（旧实现的错配：
      // 收回 standby 时套上的是正在播放那首歌的衰减值）。
      await player.setVolume(_deckVolumeTarget(player));
    } catch (_) {}
  }

  /// 丢弃已预加载但尚未使用的备用播放器状态（手动切歌等场景）。
  void discardPreparedCrossfade() {
    _crossfadePrepareGeneration++;
    _preparedPlayer = null;
    _preparedCrossfadeStart = Duration.zero;
  }

  /// 把活动播放器速率复位到用户速度（手动切歌 / 上一首 / 关闭 automix 时调用）。
  Future<void> resetAutomixRate(double userSpeed) async {
    _preparedAutomixRate = 1.0;
    _crossfadeUserSpeed = userSpeed;
    try {
      await _activePlayer.setSpeed(userSpeed);
    } catch (_) {}
  }

  /// 启动交叉淡化：备用播放器以 0 音量起播 → 新歌等功率渐入、旧歌等功率渐出
  /// → 把活动播放器切给新歌并回调 [onCrossover] → 结束后回收旧播放器。
  ///
  /// 进度**按两路真实播放位置推进**（content 积分反演，取较小者），墙钟只做
  /// 卡死/超时兜底：缓冲时斜坡停在原地，不会跑到声音前面。
  ///
  /// AutoMix 速率包络：outgoing 1.0→[outgoingRateEnd]、incoming
  /// [incomingRateStart]→1.0，按 160ms 节流下发 setSpeed；结束/中止后两路都
  /// 复位到 [userSpeed]（下一首不再整首变速）。
  ///
  /// [automixEq] = true 时按进度下发三频段 EQ（低频交接），结束/中止归零。
  ///
  /// 必须先 [prepareCrossfade] 成功。[targetVolume] 是斜坡上限（用户音量）。
  Future<void> startCrossfade({
    required Duration duration,
    required double targetVolume,
    double outgoingRateEnd = 1.0,
    double incomingRateStart = 1.0,
    double userSpeed = 1.0,
    bool automixEq = false,
    bool phaseLockEnabled = false,
    void Function()? onCrossover,
  }) async {
    final incoming = _preparedPlayer;
    if (incoming == null || _crossfading) return;
    final outgoing = _activePlayer;
    if (incoming == outgoing) return;
    _preparedPlayer = null;
    _userVolume = targetVolume;
    _crossfadeUserSpeed = userSpeed;
    final token = ++_crossfadeToken;
    _setCrossfading(true);
    _crossedOver = true; // MD3Music fork：fade 起点即视为已过交叉点，循环内不再切换
    _fadingOutPlayer = outgoing;
    _fadingInPlayer = incoming;
    final tempoActive =
        (outgoingRateEnd - 1.0).abs() >= kAutomixRateEpsilon ||
        (incomingRateStart - 1.0).abs() >= kAutomixRateEpsilon ||
        phaseLockEnabled;
    final tempoNote = tempoActive
        ? ' tempo out→${outgoingRateEnd.toStringAsFixed(3)}'
              ' in←${incomingRateStart.toStringAsFixed(3)}'
        : '';
    // ignore: avoid_print
    print(
      '[Crossfade] start dur=${duration.inMilliseconds}ms vol=$targetVolume'
      '$tempoNote',
    );
    try {
      await incoming.setVolume(0);
      if (token != _crossfadeToken) return;
      // 以本次参数为准再下发一次起始倍率：prepare 时用的是当时的计划，
      // 迟到降级可能把计划从 beatmatch 退回 fallback（起始倍率变了）。
      try {
        await incoming.setSpeed(
          (userSpeed * incomingRateStart).clamp(0.25, 4.0),
        );
      } catch (_) {}
      if (token != _crossfadeToken) return;
      // 过渡起点的两路媒体位置：进度 = 位置相对它们的消耗量（play 前取）。
      final outStartPos = outgoing.position;
      final inStartPos = incoming.position;
      // 不 await play()：它的 Future 直到播放结束/暂停才完成
      // ignore: discarded_futures
      incoming.play();
      // MD3Music fork（方案A·fade 起点切歌）：起播后立即把活动播放器切给新歌（incoming），
      // 使对外的 currentSong/媒体卡片/蓝牙歌词/Lyricon 在 fade 一开始就基于下一首，
      // 避免切歌后媒体卡片/歌词卡在旧歌（原实现等到交叉点 t=0.5 才切）。
      _promoteIncoming(incoming, onCrossover);
      // D2b：起播后由 owner 代发一次焦点请求（owner 已持有焦点时为空操作）。
      _reacquireOwnerFocus();

      // D5 候选④兜底：起播后延迟复查，若新歌未真正起播（DO_NOT_PLAY 把 pwr 压回
      // false），由 owner 重新申请焦点并再触发一次播放自愈。
      // ignore: discarded_futures
      Future.delayed(const Duration(milliseconds: 300), () {
        if (token != _crossfadeToken) return;
        if (!incoming.playing) {
          debugPrint('[Crossfade] 候选④兜底：incoming 未起播，reacquire + 重发 play');
          _reacquireOwnerFocus();
          // ignore: discarded_futures
          incoming.play();
        }
      });

      final steps = (duration.inMilliseconds / 100).clamp(20, 80).round();
      final stepMs = (duration.inMilliseconds / steps).round();
      final totalMs = duration.inMilliseconds;
      final fadeSec = totalMs / 1000.0;
      final started = DateTime.now();
      final outLabel = outgoing == _mainPlayer ? 'main' : 'aux';
      final inLabel = incoming == _mainPlayer ? 'main' : 'aux';
      // 两路衰减始终按播放器实例读取自己的 _VnState（_vnStateOf），
      // 不能用 active/standby：incoming 已在起播时 promote 成 active，
      // 再按角色取会把两首的衰减互换，响歌淡入冲顶后收尾才被压低。
      int loggedQuartile = -1;
      // —— 真实位置进度 + 速率包络状态 ——
      var lastP = 0.0;
      var lastAdvanceAt = started;
      var lastRateWriteAt = DateTime.fromMillisecondsSinceEpoch(0);
      var sentOutRate = 1.0;
      var sentInRate = incomingRateStart;
      var tempoBroken = false;
      var lastEqP = -1.0;
      var abnormal = '';
      final phaseLock = phaseLockEnabled ? AutomixPhaseLock() : null;

      void writeEq(double p) {
        if (!automixEq) return;
        // 进度每走 ~2% 下发一次（8s 过渡约 50 次 / 160ms），与 AM++ EQ 包络同曲线
        if (p - lastEqP < 0.02 && p < 1.0) return;
        lastEqP = p;
        final outEq = automixOutgoingEqAt(p);
        final inEq = automixIncomingEqAt(p);
        // ignore: discarded_futures
        outgoing.setAutomixEq(outEq.low, outEq.mid, outEq.high);
        // ignore: discarded_futures
        incoming.setAutomixEq(inEq.low, inEq.mid, inEq.high);
      }

      Future<void> writeDeckSpeed(
        AudioPlayer p,
        double rate,
        String label,
      ) async {
        if (tempoBroken) return;
        try {
          await p.setSpeed((userSpeed * rate).clamp(0.25, 4.0));
        } catch (e) {
          tempoBroken = true;
          // ignore: avoid_print
          print(
            '[Automix] 变速下发失败（$label rate=${rate.toStringAsFixed(3)}），'
            '降级为只做增益淡化: $e',
          );
          // 两路立刻回到用户倍速，避免半路卡在中间倍率上
          try {
            await outgoing.setSpeed(userSpeed.clamp(0.25, 4.0));
          } catch (_) {}
          try {
            await incoming.setSpeed(userSpeed.clamp(0.25, 4.0));
          } catch (_) {}
        }
      }

      void writeRates(double p, {bool force = false, DateTime? at}) {
        if (!tempoActive || tempoBroken) return;
        final now = at ?? DateTime.now();
        if (!force && now.difference(lastRateWriteAt).inMilliseconds < 160) {
          return;
        }
        final elapsed = Duration(
          milliseconds: now.difference(started).inMilliseconds,
        );
        final outRate = automixRateAt(
          p,
          startRate: 1.0,
          endRate: outgoingRateEnd,
        );
        final nominalInRate = automixRateAt(
          p,
          startRate: incomingRateStart,
          endRate: 1.0,
        );
        final inRate =
            phaseLock?.rateAt(
              nominalRate: nominalInRate,
              progress: p,
              at: elapsed,
            ) ??
            nominalInRate;
        var wrote = false;
        if (force || (outRate - sentOutRate).abs() >= kAutomixRateEpsilon) {
          sentOutRate = outRate;
          wrote = true;
          // ignore: discarded_futures
          writeDeckSpeed(outgoing, outRate, 'out');
        }
        if (force || (inRate - sentInRate).abs() >= kAutomixRateEpsilon) {
          sentInRate = inRate;
          wrote = true;
          // ignore: discarded_futures
          writeDeckSpeed(incoming, inRate, 'in');
        }
        if (wrote) lastRateWriteAt = now;
      }

      while (true) {
        await Future<void>.delayed(Duration(milliseconds: stepMs));
        if (token != _crossfadeToken) {
          // 取证：斜坡被中止 = 有别的路径（abortCrossfade / 已过交叉点的暂停收尾 /
          // 手动切歌）接管了这两个播放器。若用户听到「音量突然变大」，
          // 这条日志与紧随其后的 VolAudit 一起能定位是谁写的音量。
          // ignore: avoid_print
          print(
            '[Crossfade] ⚠ 斜坡被中止（token 失效）'
            ' t=${(DateTime.now().difference(started).inMilliseconds / (totalMs <= 0 ? 1 : totalMs)).clamp(0.0, 1.0).toStringAsFixed(2)}',
          );
          return;
        }
        // —— P0-3：进度锚定两路真实播放位置 ——
        // 不再用墙钟当进度：缓冲/卡顿时墙钟继续走，音量会跑到声音前面。
        // 两路各自按速率包络的 content 积分反演进度，取较小者（慢的一路说了算）。
        final outElapsedSec =
            (outgoing.position - outStartPos).inMicroseconds / 1e6;
        final inElapsedSec =
            (incoming.position - inStartPos).inMicroseconds / 1e6;
        final pOut = automixProgressFromElapsed(
          elapsedSec: outElapsedSec,
          durationSec: fadeSec,
          startRate: 1.0,
          endRate: outgoingRateEnd,
        );
        final pIn = automixProgressFromElapsed(
          elapsedSec: inElapsedSec,
          durationSec: fadeSec,
          startRate: incomingRateStart,
          endRate: 1.0,
        );
        final rawT = pOut < pIn ? pOut : pIn;
        // 进度只允许前进：个别播放器 completed 时位置回零会让 t 瞬间掉回 0，
        // 音量/速率反向跳变。卡住不前由下面的 stall 兜底收尾。
        final t = rawT < lastP ? lastP : rawT;
        final now = DateTime.now();
        if (t > lastP + 0.0005) {
          lastP = t;
          lastAdvanceAt = now;
        }
        final wallMs = now.difference(started).inMilliseconds;
        if (phaseLock != null && pOut > 0.01 && pIn > 0.01) {
          final expectedInElapsed = automixContent(
            fadeSec,
            pOut,
            startRate: incomingRateStart,
            endRate: 1.0,
          );
          phaseLock.update(
            errorSec: inElapsedSec - expectedInElapsed,
            at: Duration(milliseconds: wallMs),
          );
        }
        final stalled = now.difference(lastAdvanceAt).inMilliseconds > 900;
        final timedOut = totalMs > 0 && wallMs > totalMs + 1500;
        final leadEndedEarly =
            outgoing.processingState == ProcessingState.completed && pIn < 0.9;
        if (stalled || timedOut || leadEndedEarly) {
          abnormal = leadEndedEarly
              ? 'leadEnded'
              : (stalled ? 'stalled' : 'timeout');
          // ignore: avoid_print
          print(
            '[Crossfade] ⚠ 过渡异常提前收尾（$abnormal） '
            'p=${t.toStringAsFixed(3)} wall=${wallMs}ms',
          );
          break;
        }
        final gains = crossfadeDeckVolumes(
          t: t,
          userVolume: targetVolume,
          outgoingAtten: _vnAttenuationFor(outgoing),
          incomingAtten: _vnAttenuationFor(incoming),
          duckFactor: _duckFactor,
        );
        final rampOut = gains.outVolume;
        final rampIn = gains.inVolume;
        // 不 await：每步两次 MethodChannel 调用，串行 await 会把步长拉长
        // ignore: discarded_futures
        outgoing.setVolume(rampOut);
        // ignore: discarded_futures
        incoming.setVolume(rampIn);
        writeRates(t, at: now);
        writeEq(t);
        final quartile = (t * 8).floor();
        if (quartile != loggedQuartile) {
          loggedQuartile = quartile;
          // 期望值必须与上面**实际下发**的值同源（含衰减），否则衰减 ≠ 1 时
          // 偏差检测会误报。
          final expectedOut = rampOut;
          final expectedIn = rampIn;
          // 读回**实际**音量与曲线期望值比对（volume 是同步 getter，零开销）。
          // 偏差过大 = 有别的代码路径在同一时间往这两个播放器写音量
          // （暂停淡入/淡出循环、音量滑块、abort 收尾、归一化增益下发等），
          // 斜坡被外来音量覆盖正是切歌爆音的头号嫌疑。
          // 必须留证据再动手，不靠猜。
          final actualOut = outgoing.volume;
          final actualIn = incoming.volume;
          final outDrift = (actualOut - expectedOut).abs();
          final inDrift = (actualIn - expectedIn).abs();
          final driftNote = (outDrift > 0.1 || inDrift > 0.1)
              ? ' ⚠音量偏差 out实际=${actualOut.toStringAsFixed(2)}'
                    ' in实际=${actualIn.toStringAsFixed(2)}'
              : '';
          final rateNote = tempoActive
              ? ' rateOut=${sentOutRate.toStringAsFixed(3)}'
                    ' rateIn=${sentInRate.toStringAsFixed(3)}'
              : '';
          final phaseNote = phaseLock != null
              ? ' phaseErr=${phaseLock.lastErrorSec.toStringAsFixed(3)}'
                    ' lock=${phaseLock.trusted ? "on" : "off"}'
              : '';
          // ignore: avoid_print
          print(
            '[Crossfade] t=${t.toStringAsFixed(3)} '
            '$outLabel(out)=${expectedOut.toStringAsFixed(2)} '
            '$inLabel(in)=${expectedIn.toStringAsFixed(2)}'
            '$rateNote$phaseNote$driftNote',
          );
        }
        if (t >= 1.0) break;
      }
      if (token != _crossfadeToken) return;
      // 过渡结束/异常收尾：两路速率复位到用户倍速（下一首不再整首变速）。
      if (tempoActive) {
        try {
          await outgoing.setSpeed(userSpeed.clamp(0.25, 4.0));
        } catch (_) {}
        try {
          await incoming.setSpeed(userSpeed.clamp(0.25, 4.0));
        } catch (_) {}
        // ignore: avoid_print
        print('[Automix] 速率已复位 userSpeed=${userSpeed.toStringAsFixed(3)}');
      }
      if (automixEq) {
        try {
          await outgoing.setAutomixEq(0, 0, 0);
        } catch (_) {}
        try {
          await incoming.setAutomixEq(0, 0, 0);
        } catch (_) {}
      }
      _preparedAutomixRate = 1.0;
      // 用 _userVolume 而非入口捕获的 targetVolume：斜坡进行中用户调过音量
      // 时（AudioService.setVolume 淡化中只更新 _userVolume 提前返回），
      // 结束以最新音量收尾，否则会回跳淡化开始时的旧音量
      // ignore: avoid_print
      print(
        '[Crossfade] 收尾 setVolume 后 activeIsMain=' +
            (_activePlayer == _mainPlayer).toString(),
      );
      // 活动播放器即将换给 incoming：衰减/增益都在各自的 _VnState 里，
      // 换指针即生效（旧实现需要手工「升格」standby 槽，已在逐播放器状态里消失）。
      if (abnormal.isNotEmpty) {
        // 异常收尾（卡死/超时/lead 提前结束）用 150ms 补偿斜坡，
        // 避免音量一步跳到满（同 abort 收尾口径）。
        await _rampVolumeTo(incoming, _activePlayerVolumeTarget, token);
      } else {
        await incoming.setVolume(_activePlayerVolumeTarget);
      }
      await _retireFadedPlayer(outgoing);
      // ignore: avoid_print
      print(
        '[Crossfade] 收尾 retire 后 activeIsMain=' +
            (_activePlayer == _mainPlayer).toString(),
      );
      // ignore: avoid_print
      print('[Crossfade] done');
    } catch (e) {
      // ignore: avoid_print
      print('[Crossfade] start 失败: $e');
    } finally {
      if (token == _crossfadeToken) {
        _setCrossfading(false);
        _fadingOutPlayer = null;
        _fadingInPlayer = null;
      }
    }
  }

  /// 交叉点：把活动播放器切给淡入方，对外 stream 改为跟随新歌，
  /// 并让上层同步「当前歌曲」账目（界面 / 歌词 / 通知栏）。
  void _promoteIncoming(AudioPlayer incoming, void Function()? onCrossover) {
    _crossedOver = true;
    _activePlayer = incoming;
    _bindActiveStreams();
    // ignore: avoid_print
    print('[Crossfade] crossover：当前歌曲切给新歌');
    try {
      onCrossover?.call();
    } catch (e) {
      // ignore: avoid_print
      print('[Crossfade] crossover 回调失败: $e');
    }
  }

  /// 中止进行中的淡化。幂等，没有淡化在进行时是空操作。
  ///
  /// 分两种情形，决定「保留哪一首」：
  /// - 已过交叉点：上层账目已经是新歌，收掉旧歌。
  /// - 未过交叉点：上层账目还在旧歌上，收掉那个已经静音起播的新歌，
  ///   让旧歌继续播下去（看到的和听到的都还是它）。旧歌之后自然播完时
  ///   走原有 completed → next() 流程。
  ///
  /// [keepVolume]：调用方**紧接着就要让播放器停声**（`pause()` / `stop()`）时置 true。
  /// 此时恢复音量毫无意义 —— 只会让淡入中的一路先"音量升上去"再停，
  /// 听感就是用户报的「点暂停时音量突然变大」。恢复播放由 `resume()` 的
  /// 淡入流程负责（它会从 0.01 重新淡入到目标音量），不需要这里兜。
  void abortCrossfade({bool keepVolume = false}) {
    if (!_crossfading) return;
    _crossfadeToken++;
    final outgoing = _fadingOutPlayer;
    final incoming = _fadingInPlayer;
    final crossed = _crossedOver;
    _setCrossfading(false);
    _fadingOutPlayer = null;
    _fadingInPlayer = null;
    // 取证：abort 的收尾会把已 promote 的 incoming 音量拉回正常（见下方），
    // 中途接管时正是用户报的「切歌时音量突然变大」。必须知道**是谁**在淡化中途
    // 调了它（实测 t≈0.54 被 `pause()` 路径打断），才能判断这次中断是否必要。
    final caller = StackTrace.current
        .toString()
        .split('\n')
        .skip(1)
        .take(3)
        .map((l) {
          final m = RegExp(
            r'\((?:(?:package|dart):[^)]*?/)?([^/)]+\.dart(?::\d+)?)',
          ).firstMatch(l);
          return m?.group(1) ?? l.trim().split(' ').first;
        })
        .join(' <- ');
    // ignore: avoid_print
    print('[Crossfade] aborted crossed=$crossed 调用方: $caller');
    // 复位两路速率：过渡中途被打断时，淡入方不能带着对拍倍率继续整首播。
    // keepVolume 的 pause/stop 路径也要复位（恢复播放后仍在这首歌上）。
    final resumeSpeed = _crossfadeUserSpeed.clamp(0.25, 4.0);
    _preparedAutomixRate = 1.0;
    if (outgoing != null) {
      try {
        // ignore: discarded_futures
        outgoing.setSpeed(resumeSpeed).catchError((Object _) {});
      } catch (_) {}
    }
    if (incoming != null) {
      try {
        // ignore: discarded_futures
        incoming.setSpeed(resumeSpeed).catchError((Object _) {});
      } catch (_) {}
    }
    // 过渡 EQ 同样复位（两路都回平坦），避免中断后残留某段衰减
    if (outgoing != null) {
      try {
        // ignore: discarded_futures
        outgoing.setAutomixEq(0, 0, 0);
      } catch (_) {}
    }
    if (incoming != null) {
      try {
        // ignore: discarded_futures
        incoming.setAutomixEq(0, 0, 0);
      } catch (_) {}
    }
    final discard = crossed ? outgoing : incoming;
    if (discard != null && discard != _activePlayer) {
      // 记录 in-flight 的 retire 链，prepareCrossfade 复用该播放器前 await 它
      final future = _retireFadedPlayer(discard);
      _retireInFlight = future;
      // 收尾后仅在未被更新的 retire 覆盖时清指针
      // ignore: discarded_futures
      future.whenComplete(() {
        if (identical(_retireInFlight, future)) _retireInFlight = null;
      });
    }
    // 已过交叉点：活动播放器已经是 incoming（新歌）。衰减/增益跟着各自的播放器
    // 状态走，不需要再手工搬一次（旧的「升格 standby 槽」在这里已无意义）。
    // 调用方马上要停声：不恢复音量（见 [keepVolume] 的说明）
    if (keepVolume) return;
    // 收尾**绝不能一步 setVolume**：实测 abort 常发生在淡化中途（t≈0.54），
    // 此时 incoming 音量还在斜坡低位（约 0.72），一步拉到满就是用户听到的
    // 「点暂停/切歌时音量突然变大」。改为 150ms 的补偿斜坡 —— 快速但连续。
    final rampToken = _crossfadeToken;
    // ignore: discarded_futures
    _rampVolumeTo(_activePlayer, _activePlayerVolumeTarget, rampToken);
  }

  /// 把播放器音量从**当前值**平滑升降到 [target]（默认 150ms / 6 步）。
  ///
  /// 专供 abort 收尾：`abortCrossfade` 会在淡化中途被 `pause()` / `setUrl()` 等
  /// 路径打断，此时淡入方音量还在斜坡低位，直接 `setVolume(target)` 会造成
  /// 「切歌时音量突然变大」（真机实测 12:46:58，t=0.54 处 incoming 0.72 → 1.00）。
  ///
  /// [token] 是抢占保护：期间若又开始新的淡化或再次 abort，立即停手，
  /// 否则会把音量写到已经换过角色的播放器上。
  Future<void> _rampVolumeTo(
    AudioPlayer p,
    double target,
    int token, {
    int ms = 150,
  }) async {
    final from = p.volume;
    if (!from.isFinite || (from - target).abs() < 0.01) {
      try {
        await p.setVolume(target);
      } catch (_) {}
      return;
    }
    const steps = 6;
    final stepMs = (ms / steps).round();
    for (var i = 1; i <= steps; i++) {
      if (token != _crossfadeToken) return;
      await Future<void>.delayed(Duration(milliseconds: stepMs));
      if (token != _crossfadeToken) return;
      try {
        await p.setVolume(from + (target - from) * i / steps);
      } catch (_) {
        return;
      }
    }
  }

  /// 回收淡出结束的播放器：pause + seek(0)，**绝不 stop()**。
  ///
  /// stop() 会让 ExoPlayer 进入 STATE_IDLE，Media3 的 AudioFocusManager 随即
  /// abandonAudioFocus（见 fork 内 AudioFocusManager.shouldHandleAudioFocus：
  /// 只有 STATE_IDLE 才放弃焦点）。主播放器一旦放弃焦点，
  /// audioFocusChangeStream 就再也收不到系统事件，整套三模式焦点策略失效。
  /// pause 时状态仍是 READY，焦点保留。
  Future<void> _retireFadedPlayer(AudioPlayer p) async {
    try {
      await p.pause();
      await p.seek(Duration.zero);
    } catch (_) {}
    // 恢复它**自己**的音量，供下次作为淡入方使用。
    // 不能用活动播放器的目标：两首响度不同，拿新歌的衰减写旧歌会让下一次
    // 预加载/回收后的音量错位。
    try {
      await p.setVolume(_deckVolumeTarget(p));
    } catch (_) {}
    // 复位速率：被回收的这一路可能停在过渡中间倍率上
    try {
      await p.setSpeed(_crossfadeUserSpeed.clamp(0.25, 4.0));
    } catch (_) {}
    // 复位过渡 EQ（被回收的这一路可能停在过渡中间增益上）
    try {
      await p.setAutomixEq(0, 0, 0);
    } catch (_) {}
  }

  Future<void> dispose() async {
    abortCrossfade();
    // 释放前先关分离，避免原生侧还挂着 processor 的 hook
    if (_stemActive) {
      _stemActive = false;
      await StemSeparationService.instance.setEnabled(false);
    }
    await _media3FocusSub?.cancel();
    await _callModeSub?.cancel();
    _callModeSub = null;
    _callModeWatchRequested = false;
    _nativeCallModeWatchAvailable = false;
    _callModePoll.dispose();
    _stopCallAliveHeartbeat();
    try {
      // ignore: discarded_futures
      _mainPlayer.setCallModeWatch(false);
    } catch (_) {}
    await _accompanyDriftSub?.cancel();
    _accompanyDriftSub = null;
    await _accompanyStateSub?.cancel();
    _accompanyStateSub = null;
    for (final sub in _activeSubs) {
      await sub.cancel();
    }
    _activeSubs.clear();
    for (final sub in _sessionIdSubs) {
      await sub.cancel();
    }
    _sessionIdSubs.clear();
    await _sessionIdsCtl.close();
    await _crossfadingCtl.close();
    // 退出焦点体系：策略复位为 ignore（原生侧不再 request/持有）；
    // 原生 AudioPlayer.dispose 不再各自复位静态量。
    // ignore: discarded_futures
    _mainPlayer.setFocusConfig(FocusPolicy.ignore.name, false);
    await _auxPlayer?.dispose();
    await _accompanyPlayer?.dispose();
    await _mainPlayer.dispose();
  }
}

UriAudioSource createAudioSource({
  required String id,
  required String url,
  required String title,
  String? artist,
  String? album,
  Uri? artUri,
  Map<String, String>? headers,
}) {
  return AudioSource.uri(
    Uri.parse(url),
    // 远程歌曲（WebDAV）的鉴权头，经 just_audio 本地代理附加到播放请求
    headers: headers,
    tag: {
      'id': id,
      'title': title,
      'artist': artist,
      'album': album,
      'artUri': artUri?.toString(),
    },
  );
}
