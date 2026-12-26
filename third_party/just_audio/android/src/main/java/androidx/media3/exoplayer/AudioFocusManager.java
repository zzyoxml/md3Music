/*
 * Copyright (C) 2018 The Android Open Source Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package androidx.media3.exoplayer;

import static androidx.media3.common.util.Assertions.checkNotNull;
import static java.lang.annotation.ElementType.TYPE_USE;

import android.content.Context;
import android.media.AudioManager;
import android.os.Handler;
import androidx.annotation.IntDef;
import androidx.annotation.Nullable;
import androidx.annotation.RequiresApi;
import androidx.annotation.VisibleForTesting;
import androidx.media.AudioAttributesCompat;
import androidx.media.AudioFocusRequestCompat;
import androidx.media.AudioManagerCompat;
import androidx.media3.common.AudioAttributes;
import androidx.media3.common.C;
import androidx.media3.common.Player;
import androidx.media3.common.util.Assertions;
import androidx.media3.common.util.Log;
import androidx.media3.common.util.Util;
import java.lang.annotation.Documented;
import java.lang.annotation.Retention;
import java.lang.annotation.RetentionPolicy;
import java.lang.annotation.Target;
import org.checkerframework.checker.nullness.qual.MonotonicNonNull;

/** Manages requesting and responding to changes in audio focus. */
// MD3Music fork: 由 package-private 改为 public，供 just_audio 注册焦点事件监听。
public final class AudioFocusManager {

  /** Interface to allow AudioFocusManager to give commands to a player. */
  public interface PlayerControl {
    /**
     * Called when the volume multiplier on the player should be changed.
     *
     * @param volumeMultiplier The new volume multiplier.
     */
    void setVolumeMultiplier(float volumeMultiplier);

    /**
     * Called when a command must be executed on the player.
     *
     * @param playerCommand The command that must be executed.
     */
    void executePlayerCommand(@PlayerCommand int playerCommand);
  }

  /**
   * Player commands. One of {@link #PLAYER_COMMAND_DO_NOT_PLAY}, {@link
   * #PLAYER_COMMAND_WAIT_FOR_CALLBACK} or {@link #PLAYER_COMMAND_PLAY_WHEN_READY}.
   */
  @Documented
  @Retention(RetentionPolicy.SOURCE)
  @Target(TYPE_USE)
  @IntDef({
    PLAYER_COMMAND_DO_NOT_PLAY,
    PLAYER_COMMAND_WAIT_FOR_CALLBACK,
    PLAYER_COMMAND_PLAY_WHEN_READY,
  })
  public @interface PlayerCommand {}

  /** Do not play, because audio focus is lost or denied. */
  public static final int PLAYER_COMMAND_DO_NOT_PLAY = -1;

  /** Do not play now, because of a transient focus loss. */
  public static final int PLAYER_COMMAND_WAIT_FOR_CALLBACK = 0;

  /** Play freely, because audio focus is granted or not applicable. */
  public static final int PLAYER_COMMAND_PLAY_WHEN_READY = 1;

  /** Audio focus state. */
  @Documented
  @Retention(RetentionPolicy.SOURCE)
  @Target(TYPE_USE)
  @IntDef({
    AUDIO_FOCUS_STATE_NOT_REQUESTED,
    AUDIO_FOCUS_STATE_NO_FOCUS,
    AUDIO_FOCUS_STATE_HAVE_FOCUS,
    AUDIO_FOCUS_STATE_LOSS_TRANSIENT,
    AUDIO_FOCUS_STATE_LOSS_TRANSIENT_DUCK
  })
  private @interface AudioFocusState {}

  /** Audio focus has not been requested yet. */
  private static final int AUDIO_FOCUS_STATE_NOT_REQUESTED = 0;

  /** No audio focus is currently being held. */
  private static final int AUDIO_FOCUS_STATE_NO_FOCUS = 1;

  /** The requested audio focus is currently held. */
  private static final int AUDIO_FOCUS_STATE_HAVE_FOCUS = 2;

  /** Audio focus has been temporarily lost. */
  private static final int AUDIO_FOCUS_STATE_LOSS_TRANSIENT = 3;

  /** Audio focus has been temporarily lost, but playback may continue with reduced volume. */
  private static final int AUDIO_FOCUS_STATE_LOSS_TRANSIENT_DUCK = 4;

  /**
   * Audio focus types. One of {@link #AUDIOFOCUS_NONE}, {@link #AUDIOFOCUS_GAIN}, {@link
   * #AUDIOFOCUS_GAIN_TRANSIENT}, {@link #AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK} or {@link
   * #AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE}.
   */
  @Documented
  @Retention(RetentionPolicy.SOURCE)
  @Target(TYPE_USE)
  @IntDef({
    AUDIOFOCUS_NONE,
    AUDIOFOCUS_GAIN,
    AUDIOFOCUS_GAIN_TRANSIENT,
    AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK,
    AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE
  })
  private @interface AudioFocusGain {}

  /**
   * @see AudioManager#AUDIOFOCUS_NONE
   */
  @SuppressWarnings("InlinedApi")
  private static final int AUDIOFOCUS_NONE = AudioManager.AUDIOFOCUS_NONE;

  /**
   * @see AudioManager#AUDIOFOCUS_GAIN
   */
  private static final int AUDIOFOCUS_GAIN = AudioManager.AUDIOFOCUS_GAIN;

  /**
   * @see AudioManager#AUDIOFOCUS_GAIN_TRANSIENT
   */
  private static final int AUDIOFOCUS_GAIN_TRANSIENT = AudioManager.AUDIOFOCUS_GAIN_TRANSIENT;

  /**
   * @see AudioManager#AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK
   */
  private static final int AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK =
      AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK;

  /**
   * @see AudioManager#AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE
   */
  @SuppressWarnings("InlinedApi")
  private static final int AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE =
      AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE;

  // D7：logcat 过滤串保留 AudioFocusMgr（计划文档约定）。
  private static final String TAG = "AudioFocusMgr";

  private static final float VOLUME_MULTIPLIER_DUCK = 0.2f;
  private static final float VOLUME_MULTIPLIER_DEFAULT = 1.0f;

  /** MD3Music fork: 原始音频焦点变化事件监听（真实系统事件，含 duck/pause/gain）。 */
  public interface AudioFocusEventListener {
    void onAudioFocusChanged(int focusChange);
  }

  /** MD3Music fork: 全局焦点事件监听器（支持多播放器，各自转发到自己的 Dart 通道）。 */
  private static final java.util.List<AudioFocusEventListener> audioFocusEventListeners =
      new java.util.concurrent.CopyOnWriteArrayList<>();

  /** MD3Music fork: 注册焦点事件监听。 */
  public static void addAudioFocusEventListener(AudioFocusEventListener listener) {
    if (listener != null && !audioFocusEventListeners.contains(listener)) {
      audioFocusEventListeners.add(listener);
    }
  }

  /** MD3Music fork: 注销焦点事件监听。 */
  public static void removeAudioFocusEventListener(AudioFocusEventListener listener) {
    audioFocusEventListeners.remove(listener);
  }

  /** MD3Music fork: 强制 willPauseWhenDucked 的值；null 恢复默认（按 contentType 判断）。 */
  @Nullable private static volatile Boolean forcedWillPauseWhenDucked;

  /**
   * MD3Music fork（D1）：配置（策略 / forced WPD）变更脏标记。
   * 同一轮内两次 setter 只触发一次 {@link #applyFocusConfig()}（一轮 abandon→request），
   * 避免切模式时重复重建焦点请求。
   */
  private static volatile boolean configDirty = true;

  /** MD3Music fork: 设置强制 willPauseWhenDucked；传 null 恢复默认。 */
  public static void setForcedWillPauseWhenDucked(@Nullable Boolean force) {
    if (forcedWillPauseWhenDucked == null ? force != null
        : !forcedWillPauseWhenDucked.equals(force)) {
      forcedWillPauseWhenDucked = force;
      configDirty = true;
    }
  }

  /**
   * MD3Music fork（P1-1）：进程级音频焦点策略。旧的三个 static 标志（忽略 / 保持播放 /
   * Dart 托管短暂中断）收敛为单一策略枚举，由 Dart 侧按用户设置统一下发，原生单点持有。
   */
  public enum FocusPolicy {
    /** Media3 默认焦点行为（仅「降音量后自动恢复」模式使用）。 */
    NATIVE,
    /** 只转发原始焦点事件，原生不执行任何 player command、不 abandon 焦点；
     *  暂停 / 保持 / 恢复等决策全部由 Dart 层唯一执行者完成。 */
    DART_MANAGED,
    /** 不申请焦点（原「忽略音频焦点」）：不 request、不持有、不响应内置处理。 */
    IGNORE,
  }

  /** MD3Music fork: 当前进程级焦点策略；默认 NATIVE（Media3 默认行为）。 */
  private static volatile FocusPolicy policy = FocusPolicy.NATIVE;

  /** MD3Music fork（D1）：策略是否变化才置脏，避免启动同步 / 重复调用多一轮 abandon→request。 */
  private static volatile boolean lastPolicySet;

  /** MD3Music fork: 下发进程级焦点策略。 */
  public static void setFocusPolicy(FocusPolicy focusPolicy) {
    final FocusPolicy next = focusPolicy == null ? FocusPolicy.NATIVE : focusPolicy;
    if (!lastPolicySet || policy != next) {
      policy = next;
      configDirty = true;
    }
    lastPolicySet = true;
  }

  /**
   * MD3Music fork（D1）：一次性合并下发策略 + forced WPD。Dart 侧单次通道调用，
   * 原生只走一轮脏标记合并，避免 policy / forced 两次 setter 各触发一轮 abandon→request。
   */
  public static void setFocusConfig(FocusPolicy focusPolicy, boolean forceWillPauseWhenDucked) {
    final FocusPolicy nextPolicy = focusPolicy == null ? FocusPolicy.NATIVE : focusPolicy;
    final Boolean nextForce = forceWillPauseWhenDucked;
    boolean changed = !lastPolicySet || policy != nextPolicy;
    if (forcedWillPauseWhenDucked == null ? nextForce != null
        : !forcedWillPauseWhenDucked.equals(nextForce)) {
      changed = true;
    }
    policy = nextPolicy;
    forcedWillPauseWhenDucked = nextForce;
    lastPolicySet = true;
    if (changed) {
      configDirty = true;
    }
  }

  /** MD3Music fork: 读取当前进程级焦点策略（供自愈判据与排障日志使用）。 */
  public static FocusPolicy getFocusPolicy() {
    return policy;
  }

  private final AudioManager audioManager;
  private final AudioFocusListener focusListener;
  @Nullable private PlayerControl playerControl;
  @Nullable private AudioAttributes audioAttributes;

  private @AudioFocusState int audioFocusState;
  private @AudioFocusGain int focusGainToRequest;
  private float volumeMultiplier = VOLUME_MULTIPLIER_DEFAULT;

  // MD3Music fork（D1）：updateAudioFocus 入口记录的最新播放意图 / 状态，
  // 供 applyFocusConfig 在配置变更后判断是否需要立即重申请焦点。
  private boolean lastPlayWhenReady;
  private @Player.State int lastPlaybackState = Player.STATE_IDLE;
  /** 上一次构建焦点请求时使用的 WPD 值；变化时重建请求对象。 */
  @Nullable private Boolean lastBuiltWpd;

  // MD3Music fork: 改用 AudioFocusRequestCompat（自动携带 ACCEPTS_DUCKING）
  private @MonotonicNonNull AudioFocusRequestCompat audioFocusRequestCompat;
  private boolean rebuildAudioFocusRequest;

  /**
   * Constructs an AudioFocusManager to automatically handle audio focus for a player.
   *
   * @param context The current context.
   * @param eventHandler A {@link Handler} to for the thread on which the player is used.
   * @param playerControl A {@link PlayerControl} to handle commands from this instance.
   */
  public AudioFocusManager(Context context, Handler eventHandler, PlayerControl playerControl) {
    this.audioManager =
        checkNotNull(
            (AudioManager) context.getApplicationContext().getSystemService(Context.AUDIO_SERVICE));
    this.playerControl = playerControl;
    this.focusListener = new AudioFocusListener(eventHandler);
    this.audioFocusState = AUDIO_FOCUS_STATE_NOT_REQUESTED;
  }

  /** Gets the current player volume multiplier. */
  public float getVolumeMultiplier() {
    return volumeMultiplier;
  }

  /**
   * Sets audio attributes that should be used to manage audio focus.
   *
   * <p>Call {@link #updateAudioFocus(boolean, int)} to update the audio focus based on these
   * attributes.
   *
   * @param audioAttributes The audio attributes or {@code null} if audio focus should not be
   *     managed automatically.
   */
  public void setAudioAttributes(@Nullable AudioAttributes audioAttributes) {
    if (!Util.areEqual(this.audioAttributes, audioAttributes)) {
      this.audioAttributes = audioAttributes;
      focusGainToRequest = convertAudioAttributesToFocusGain(audioAttributes);
      Assertions.checkArgument(
          focusGainToRequest == AUDIOFOCUS_GAIN || focusGainToRequest == AUDIOFOCUS_NONE,
          "Automatic handling of audio focus is only available for USAGE_MEDIA and USAGE_GAME.");
    }
  }

  /**
   * Called by the player to abandon or request audio focus based on the desired player state.
   *
   * @param playWhenReady The desired value of playWhenReady.
   * @param playbackState The desired playback state.
   * @return A {@link PlayerCommand} to execute on the player.
   */
  public @PlayerCommand int updateAudioFocus(
      boolean playWhenReady, @Player.State int playbackState) {
    // MD3Music fork（D1）：记录最新播放意图 / 状态，供 applyFocusConfig 判读。
    lastPlayWhenReady = playWhenReady;
    lastPlaybackState = playbackState;
    // MD3Music fork: 忽略模式（「允许与其他应用同时播放音频」）——彻底退出焦点
    // 体系：不申请、不持有、不响应。此前 ignore 只跳过了内置响应（不 duck/暂停/
    // abandon），但切歌（setMediaItem 的 IDLE 态 abandon + play 的 request GAIN）
    // 仍会向系统发焦点请求，把 B 站等其它持有者踢成 LOSS 并暂停（issue #229，
    // HarmonyOS 真机 logcat：abandon → request req=1 → removeFocus → 对方 -1）。
    // 主动权在我们：入口拦截后共存模式下永远不发生 request，其它 app 不受影响。
    // 若切模式前已持焦点，此处补一次 abandon 干净退出；状态置 NOT_REQUESTED，
    // 后续 release/abandonAudioFocusIfHeld 均为空操作。拔耳机 becomingNoisy、
    // 车机/蓝牙 MediaSession 路由不依赖音频焦点，均不受影响。
    if (policy == FocusPolicy.IGNORE) {
      abandonAudioFocusIfHeld();
      setAudioFocusState(AUDIO_FOCUS_STATE_NOT_REQUESTED);
      return PLAYER_COMMAND_PLAY_WHEN_READY;
    }
    if (!shouldHandleAudioFocus(playbackState)) {
      // IDLE：放弃焦点，原生不写 suppression / WAIT_FOR_CALLBACK。
      abandonAudioFocusIfHeld();
      setAudioFocusState(AUDIO_FOCUS_STATE_NOT_REQUESTED);
      return PLAYER_COMMAND_PLAY_WHEN_READY;
    }
    if (playWhenReady) {
      return requestAudioFocus();
    }
    // DART_MANAGED（三模式统一）：pwr=false 直接 PLAY_WHEN_READY——不再写
    // suppression / WAIT_FOR_CALLBACK；暂停 / 保持 / 恢复全部由 Dart 决策。
    // NATIVE 分支保留备查（当前用户模式不再映射到它）。
    if (policy == FocusPolicy.DART_MANAGED) {
      return PLAYER_COMMAND_PLAY_WHEN_READY;
    }
    switch (audioFocusState) {
      case AUDIO_FOCUS_STATE_NO_FOCUS:
        return PLAYER_COMMAND_DO_NOT_PLAY;
      case AUDIO_FOCUS_STATE_LOSS_TRANSIENT:
        return PLAYER_COMMAND_WAIT_FOR_CALLBACK;
      default:
        return PLAYER_COMMAND_PLAY_WHEN_READY;
    }
  }

  /**
   * MD3Music fork（D1）：配置（策略 / forced WPD）变更后的一次性 apply。
   *
   * 合并去重：同一轮内两次 setter 只走一轮 abandon→request；旧状态非
   * NOT_REQUESTED/NO_FOCUS 先 abandon 并复位账本；旧 DUCK 状态显式把
   * volumeMultiplier 复位 1.0；新策略非 IGNORE 且正在播（pwr 且非 IDLE）立即重申请；
   * 切入 IGNORE 无条件 abandon + NOT_REQUESTED；request 失败置 NO_FOCUS。
   */
  void applyFocusConfig() {
    if (!configDirty) {
      return;
    }
    configDirty = false;
    if (audioFocusState != AUDIO_FOCUS_STATE_NOT_REQUESTED
        && audioFocusState != AUDIO_FOCUS_STATE_NO_FOCUS) {
      abandonAudioFocusIfHeld();
      setAudioFocusState(AUDIO_FOCUS_STATE_NOT_REQUESTED);
    }
    if (audioFocusState == AUDIO_FOCUS_STATE_LOSS_TRANSIENT_DUCK) {
      volumeMultiplier = VOLUME_MULTIPLIER_DEFAULT;
    }
    if (policy == FocusPolicy.IGNORE) {
      abandonAudioFocusIfHeld();
      setAudioFocusState(AUDIO_FOCUS_STATE_NOT_REQUESTED);
      return;
    }
    if (lastPlayWhenReady && lastPlaybackState != Player.STATE_IDLE) {
      requestAudioFocus();
    }
  }

  /**
   * Called when the manager is no longer required. Audio focus will be released without making any
   * calls to the {@link PlayerControl}.
   */
  public void release() {
    playerControl = null;
    abandonAudioFocusIfHeld();
    setAudioFocusState(AUDIO_FOCUS_STATE_NOT_REQUESTED);
  }

  // Internal methods.

  @VisibleForTesting
  /* package */ AudioManager.OnAudioFocusChangeListener getFocusListener() {
    return focusListener;
  }

  private boolean shouldHandleAudioFocus(@Player.State int playbackState) {
    return playbackState != Player.STATE_IDLE && focusGainToRequest == AUDIOFOCUS_GAIN;
  }

  /**
   * MD3Music fork（issue #254）：当前是否**真的持有**音频焦点。
   *
   * <p>为什么需要它：{@code stop()} 会调 {@code updateAudioFocus(pwr, STATE_IDLE)}，
   * 而 {@link #shouldHandleAudioFocus} 对 IDLE 返回 false → {@link #abandonAudioFocusIfHeld()}
   * 把焦点放掉（系统焦点栈变空），**但 playWhenReady 保持 true 不变**。
   * 于是「pwr=true + playbackSuppressionReason=NONE + 无焦点」成为一个
   * 用 pwr / suppression 都发现不了的畸形状态：此后 play() 走 pwr=true 的
   * early-return 分支，再也没人去 requestAudioFocus，系统侧永远没有活跃
   * AudioTrack（真机 2026-11-28 日志：14:33:24.285 abandon 之后直到静默
   * 都没有第二次 requestAudioFocus）。
   *
   * <p>因此判断「要不要补一次 setPlayWhenReady」只能看焦点是否真的在手，
   * 不能看 pwr 或 suppression。
   *
   * <p><b>注意</b>：调用方必须先排除「忽略焦点」模式——该模式本来就不持有焦点
   * （每次 updateAudioFocus 都直接 abandon 并返回 PLAY_WHEN_READY），
   * 若只看本方法会误判成「焦点丢失」并反复下发 setPlayWhenReady。
   */
  public boolean hasAudioFocus() {
    return audioFocusState == AUDIO_FOCUS_STATE_HAVE_FOCUS;
  }

  /** MD3Music fork（issue #254）：是否处于「忽略音频焦点」模式（不申请/不持有）。 */
  public static boolean isAudioFocusIgnored() {
    return policy == FocusPolicy.IGNORE;
  }

  // MD3Music fork（D2b）：包可见，供 owner 侧「只申请焦点、不改 pwr」的代发接口调用。
  @PlayerCommand int requestAudioFocus() {
    // D2b：IGNORE 模式下 owner 代发（reacquire / 起播兜底）也不得穿透到系统申请焦点。
    if (policy == FocusPolicy.IGNORE) {
      setAudioFocusState(AUDIO_FOCUS_STATE_NOT_REQUESTED);
      return PLAYER_COMMAND_PLAY_WHEN_READY;
    }
    if (audioFocusState == AUDIO_FOCUS_STATE_HAVE_FOCUS) {
      return PLAYER_COMMAND_PLAY_WHEN_READY;
    }
    int requestResult = Util.SDK_INT >= 26 ? requestAudioFocusV26() : requestAudioFocusDefault();
    // D7：request 结果留痕（granted / delayed / failed），定位候选④「拿回 DO_NOT_PLAY」。
    if (requestResult == AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
      Log.i(TAG, "requestAudioFocus granted");
      setAudioFocusState(AUDIO_FOCUS_STATE_HAVE_FOCUS);
      return PLAYER_COMMAND_PLAY_WHEN_READY;
    } else if (requestResult == AudioManager.AUDIOFOCUS_REQUEST_DELAYED) {
      Log.i(TAG, "requestAudioFocus delayed");
      setAudioFocusState(AUDIO_FOCUS_STATE_NO_FOCUS);
      return PLAYER_COMMAND_DO_NOT_PLAY;
    } else {
      Log.w(TAG, "requestAudioFocus failed result=" + requestResult);
      setAudioFocusState(AUDIO_FOCUS_STATE_NO_FOCUS);
      return PLAYER_COMMAND_DO_NOT_PLAY;
    }
  }

  private void abandonAudioFocusIfHeld() {
    if (audioFocusState == AUDIO_FOCUS_STATE_NO_FOCUS
        || audioFocusState == AUDIO_FOCUS_STATE_NOT_REQUESTED) {
      return;
    }
    if (Util.SDK_INT >= 26) {
      abandonAudioFocusV26();
    } else {
      abandonAudioFocusDefault();
    }
  }

  private int requestAudioFocusDefault() {
    return audioManager.requestAudioFocus(
        focusListener,
        Util.getStreamTypeForAudioUsage(checkNotNull(audioAttributes).usage),
        focusGainToRequest);
  }

  @RequiresApi(26)
  private int requestAudioFocusV26() {
    boolean willPauseWhenDucked = willPauseWhenDucked();
    boolean wpdChanged = !java.util.Objects.equals(willPauseWhenDucked, lastBuiltWpd);
    if (audioFocusRequestCompat == null || rebuildAudioFocusRequest || wpdChanged) {
      // MD3Music fork: willPauseWhenDucked 跟随 forced（Dart 三模式）：
      // - forced=true（保持/暂停）：true → 系统对 MAY_DUCK 请求发 LOSS_TRANSIENT
      //   （pause 语义）而非系统级自动 duck（VolumeShaper）。事件可达 Media3
      //   AudioFocusManager → Dart 三模式（keepPlaying 对抗 / pauseAndResume 暂停恢复）。
      // - forced=false（降音量恢复）：false → 系统级自动 duck（0.2→恢复），无需事件。
      // Android 15+ 对 willPauseWhenDucked=false 的持有者直接 applyVolumeShaper，
      // 不派发任何焦点事件——故「降音量后自动恢复」完全依赖系统行为。
      AudioFocusRequestCompat.Builder builder =
          new AudioFocusRequestCompat.Builder(focusGainToRequest);
      builder.setAudioAttributes(AudioAttributesCompat.wrap(
          checkNotNull(audioAttributes).getAudioAttributesV21().audioAttributes));
      builder.setOnAudioFocusChangeListener(focusListener);
      builder.setWillPauseWhenDucked(willPauseWhenDucked);
      AudioFocusRequestCompat compat = builder.build();
      audioFocusRequestCompat = compat;
      rebuildAudioFocusRequest = false;
      lastBuiltWpd = willPauseWhenDucked;
      return AudioManagerCompat.requestAudioFocus(audioManager, compat);
    }
    return AudioManagerCompat.requestAudioFocus(audioManager, audioFocusRequestCompat);
  }

  private void abandonAudioFocusDefault() {
    audioManager.abandonAudioFocus(focusListener);
  }

  @RequiresApi(26)
  private void abandonAudioFocusV26() {
    if (audioFocusRequestCompat != null) {
      AudioManagerCompat.abandonAudioFocusRequest(audioManager, audioFocusRequestCompat);
    }
  }

  private boolean willPauseWhenDucked() {
    // MD3Music fork: 支持外部强制（Dart 三模式「保持播放与音量」将 duck 转为 pause 语义，
    // 由 Dart 侧对抗自动 pause，实现音量不变）。
    Boolean force = forcedWillPauseWhenDucked;
    if (force != null) {
      return force;
    }
    return audioAttributes != null && audioAttributes.contentType == C.AUDIO_CONTENT_TYPE_SPEECH;
  }

  /**
   * Converts {@link AudioAttributes} to one of the audio focus request.
   *
   * <p>This follows the class Javadoc of {@link AudioFocusRequest}.
   *
   * @param audioAttributes The audio attributes associated with this focus request.
   * @return The type of audio focus gain that should be requested.
   */
  private static @AudioFocusGain int convertAudioAttributesToFocusGain(
      @Nullable AudioAttributes audioAttributes) {
    if (audioAttributes == null) {
      // Don't handle audio focus. It may be either video only contents or developers
      // want to have more finer grained control. (e.g. adding audio focus listener)
      return AUDIOFOCUS_NONE;
    }

    switch (audioAttributes.usage) {
        // USAGE_VOICE_COMMUNICATION_SIGNALLING is for DTMF that may happen multiple times
        // during the phone call when AUDIOFOCUS_GAIN_TRANSIENT is requested for that.
        // Don't request audio focus here.
      case C.USAGE_VOICE_COMMUNICATION_SIGNALLING:
        return AUDIOFOCUS_NONE;

        // Javadoc says 'AUDIOFOCUS_GAIN: Examples of uses of this focus gain are for music
        // playback, for a game or a video player'
      case C.USAGE_GAME:
      case C.USAGE_MEDIA:
        return AUDIOFOCUS_GAIN;

        // Special usages: USAGE_UNKNOWN shouldn't be used. Request audio focus to prevent
        // multiple media playback happen at the same time.
      case C.USAGE_UNKNOWN:
        Log.w(
            TAG,
            "Specify a proper usage in the audio attributes for audio focus"
                + " handling. Using AUDIOFOCUS_GAIN by default.");
        return AUDIOFOCUS_GAIN;

        // Javadoc says 'AUDIOFOCUS_GAIN_TRANSIENT: An example is for playing an alarm, or
        // during a VoIP call'
      case C.USAGE_ALARM:
      case C.USAGE_VOICE_COMMUNICATION:
        return AUDIOFOCUS_GAIN_TRANSIENT;

        // Javadoc says 'AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK: Examples are when playing
        // driving directions or notifications'
      case C.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE:
      case C.USAGE_ASSISTANCE_SONIFICATION:
      case C.USAGE_NOTIFICATION:
      case C.USAGE_NOTIFICATION_COMMUNICATION_DELAYED:
      case C.USAGE_NOTIFICATION_COMMUNICATION_INSTANT:
      case C.USAGE_NOTIFICATION_COMMUNICATION_REQUEST:
      case C.USAGE_NOTIFICATION_EVENT:
      case C.USAGE_NOTIFICATION_RINGTONE:
        return AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK;

        // Javadoc says 'AUDIOFOCUS_GAIN_EXCLUSIVE: This is typically used if you are doing
        // audio recording or speech recognition'.
        // Assistant is considered as both recording and notifying developer
      case C.USAGE_ASSISTANT:
        return AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE;

        // Special usages:
      case C.USAGE_ASSISTANCE_ACCESSIBILITY:
        if (audioAttributes.contentType == C.AUDIO_CONTENT_TYPE_SPEECH) {
          // Voice shouldn't be interrupted by other playback.
          return AUDIOFOCUS_GAIN_TRANSIENT;
        }
        return AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK;
      default:
        Log.w(TAG, "Unidentified audio usage: " + audioAttributes.usage);
        return AUDIOFOCUS_NONE;
    }
  }

  private void setAudioFocusState(@AudioFocusState int audioFocusState) {
    if (this.audioFocusState == audioFocusState) {
      return;
    }
    this.audioFocusState = audioFocusState;

    float volumeMultiplier =
        (audioFocusState == AUDIO_FOCUS_STATE_LOSS_TRANSIENT_DUCK)
            ? AudioFocusManager.VOLUME_MULTIPLIER_DUCK
            : AudioFocusManager.VOLUME_MULTIPLIER_DEFAULT;
    if (this.volumeMultiplier == volumeMultiplier) {
      return;
    }
    this.volumeMultiplier = volumeMultiplier;
    if (playerControl != null) {
      playerControl.setVolumeMultiplier(volumeMultiplier);
    }
  }

  private void handlePlatformAudioFocusChange(int focusChange) {
    // D7：日志先于策略分派，统一 DART_MANAGED 后原生日志不能丢。
    Log.i(TAG, "focusChange=" + focusChange + " policy=" + policy
        + " willPauseWhenDucked=" + willPauseWhenDucked() + " state=" + audioFocusState);
    // MD3Music fork: 先把原始焦点事件转发给外部（just_audio 的 Dart 层做三模式决策），
    // 再继续 Media3 内置的自动处理（duck/pause）。事件与自动处理并存：
    // Dart 层可据此覆盖 Media3 的默认行为（如「保持播放与音量」对抗 duck）。
    for (AudioFocusEventListener listener : audioFocusEventListeners) {
      listener.onAudioFocusChanged(focusChange);
    }
    // MD3Music fork（P1-1 / D2）：按进程级策略分派。
    // - IGNORE：彻底退出焦点体系，不 duck / 不暂停 / 不 abandon；
    // - DART_MANAGED：只记账本 + 转发事件，原生不执行 player command、不做
    //   系统 duck；GAIN→HAVE_FOCUS，LOSS→abandon+NO_FOCUS，TRANSIENT/CAN_DUCK→
    //   只写 LOSS_TRANSIENT（不动 volumeMultiplier）；暂停 / 保持 / 恢复由 Dart 决策；
    // - NATIVE：走 Media3 内置 duck / pause 处理（保留备查，当前用户模式不映射）。
    if (policy == FocusPolicy.IGNORE) {
      return;
    }
    if (policy == FocusPolicy.DART_MANAGED) {
      switch (focusChange) {
        case AudioManager.AUDIOFOCUS_GAIN:
          setAudioFocusState(AUDIO_FOCUS_STATE_HAVE_FOCUS);
          return;
        case AudioManager.AUDIOFOCUS_LOSS:
          abandonAudioFocusIfHeld();
          setAudioFocusState(AUDIO_FOCUS_STATE_NO_FOCUS);
          return;
        case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT:
        case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK:
          // 只记短暂丢失账本：不写 DUCK 状态、不改 volumeMultiplier。
          setAudioFocusState(AUDIO_FOCUS_STATE_LOSS_TRANSIENT);
          return;
        default:
          Log.w(TAG, "Unknown focus change type: " + focusChange);
      }
      return;
    }
    switch (focusChange) {
      case AudioManager.AUDIOFOCUS_GAIN:
        setAudioFocusState(AUDIO_FOCUS_STATE_HAVE_FOCUS);
        executePlayerCommand(PLAYER_COMMAND_PLAY_WHEN_READY);
        return;
      case AudioManager.AUDIOFOCUS_LOSS:
        executePlayerCommand(PLAYER_COMMAND_DO_NOT_PLAY);
        abandonAudioFocusIfHeld();
        setAudioFocusState(AUDIO_FOCUS_STATE_NO_FOCUS);
        return;
      case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT:
      case AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK:
        if (focusChange == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT || willPauseWhenDucked()) {
          executePlayerCommand(PLAYER_COMMAND_WAIT_FOR_CALLBACK);
          setAudioFocusState(AUDIO_FOCUS_STATE_LOSS_TRANSIENT);
        } else {
          setAudioFocusState(AUDIO_FOCUS_STATE_LOSS_TRANSIENT_DUCK);
        }
        return;
      default:
        Log.w(TAG, "Unknown focus change type: " + focusChange);
    }
  }

  private void executePlayerCommand(@PlayerCommand int playerCommand) {
    if (playerControl != null) {
      playerControl.executePlayerCommand(playerCommand);
    }
  }

  // Internal audio focus listener.

  private class AudioFocusListener implements AudioManager.OnAudioFocusChangeListener {
    private final Handler eventHandler;

    public AudioFocusListener(Handler eventHandler) {
      this.eventHandler = eventHandler;
    }

    @Override
    public void onAudioFocusChange(int focusChange) {
      eventHandler.post(() -> handlePlatformAudioFocusChange(focusChange));
    }
  }
}
