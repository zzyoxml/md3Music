package com.ryanheise.just_audio;

import android.content.Context;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.AudioManager;
import android.media.audiofx.AudioEffect;
import android.media.audiofx.Equalizer;
import android.media.audiofx.LoudnessEnhancer;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import androidx.media3.common.C;
import androidx.media3.decoder.alac.AlacAudioRenderer;
import androidx.media3.decoder.alac.AlacLibrary;
import androidx.media3.decoder.flac.FlacLibrary;
import androidx.media3.decoder.flac.LibflacAudioRenderer;
import androidx.media3.exoplayer.AudioFocusManager;
import androidx.media3.exoplayer.DefaultLivePlaybackSpeedControl;
import androidx.media3.exoplayer.DefaultLoadControl;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.ExoPlaybackException;
import androidx.media3.exoplayer.LivePlaybackSpeedControl;
import androidx.media3.exoplayer.LoadControl;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MediaMetadata;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.PlaybackParameters;
import androidx.media3.common.Player;
import androidx.media3.common.Player.PositionInfo;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.common.Timeline;
import androidx.media3.common.Tracks;
import androidx.media3.common.TrackSelectionParameters;
import androidx.media3.common.TrackSelectionParameters.AudioOffloadPreferences;
import androidx.media3.common.AudioAttributes;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.datasource.HttpDataSource;
import androidx.media3.exoplayer.audio.DefaultAudioSink;
import androidx.media3.exoplayer.NoSampleRenderer;
import androidx.media3.exoplayer.Renderer;
import androidx.media3.exoplayer.RenderersFactory;
import androidx.media3.session.MediaSession;
import androidx.media3.session.MediaSessionService;
import androidx.media3.session.CommandButton;
import androidx.media3.session.SessionCommand;
import androidx.media3.session.SessionResult;
import com.google.common.util.concurrent.Futures;
import com.google.common.util.concurrent.ListenableFuture;
import androidx.media3.extractor.DefaultExtractorsFactory;
import androidx.media3.common.Metadata;
import androidx.media3.common.Format;
import androidx.media3.exoplayer.metadata.MetadataOutput;
import androidx.media3.extractor.metadata.icy.IcyHeaders;
import androidx.media3.extractor.metadata.icy.IcyInfo;
import androidx.media3.exoplayer.source.ClippingMediaSource; // Deprecated
// For some reason, this import triggers the [deprecation] warning, despite the
// warnings being suppressed at each use.
// import androidx.media3.exoplayer.source.ConcatenatingMediaSource; // Deprecated
import androidx.media3.exoplayer.source.MediaSource; // Deprecated
import androidx.media3.exoplayer.source.ProgressiveMediaSource; // Deprecated
import androidx.media3.exoplayer.source.ShuffleOrder;
import androidx.media3.exoplayer.source.ShuffleOrder.DefaultShuffleOrder;
import androidx.media3.exoplayer.source.SilenceMediaSource; // Deprecated
import androidx.media3.common.TrackGroup;
import androidx.media3.exoplayer.dash.DashMediaSource; // Deprecated
import androidx.media3.exoplayer.hls.HlsMediaSource; // Deprecated
import androidx.media3.exoplayer.trackselection.TrackSelectionArray;
import androidx.media3.datasource.DataSource;
import androidx.media3.datasource.DataSpec;
import androidx.media3.datasource.TransferListener;
import androidx.media3.datasource.DefaultDataSource;
import androidx.media3.datasource.DefaultHttpDataSource;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.util.Util;
import io.flutter.Log;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.EventChannel.EventSink;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodChannel.MethodCallHandler;
import io.flutter.plugin.common.MethodChannel.Result;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.concurrent.CopyOnWriteArrayList;

public class AudioPlayer implements MethodCallHandler, Player.Listener, MetadataOutput {
    public static final int ERROR_ABORT = 10000000;

    static final String TAG = "AudioPlayer";

    private static Random random = new Random();

    private final Context context;
    private final MethodChannel methodChannel;
    private final BetterEventChannel eventChannel;
    private final BetterEventChannel dataEventChannel;
    // MD3Music fork: 音频焦点原始事件通道（Media3 AudioFocusManager 转发）
    private final BetterEventChannel focusEventChannel;
    // MD3Music fork（D8）：音频模式（通话）变化事件通道，转发 AudioManager 模式值。
    private final BetterEventChannel callModeEventChannel;
    // MD3Music fork（无缝衔接·边缘静音）：实际跳过时长通知通道。
    private final BetterEventChannel gaplessEventChannel;
    // 同一份跳过记录也可按序号拉取。部分机型/生命周期里 EventChannel 的瞬时事件会丢失，
    // Dart 轮询这份单调递增的记录作为可靠兜底；序号同时用于两路去重。
    private long edgeSilenceNoticeSerial = 0;
    private long edgeSilenceNoticeSkippedMs = 0;
    private long edgeSilenceNoticePostedAtMs = 0;
    // MD3Music fork: 焦点事件监听引用（dispose 时按同一引用注销）
    private AudioFocusManager.AudioFocusEventListener focusEventListener;
    // MD3Music fork（D8）：API 31+ 音频模式监听引用（dispose 时注销）。
    private AudioManager.OnModeChangedListener modeChangedListener;

    private ProcessingState processingState;
    private long updatePosition;
    private long updateTime;
    private long bufferedPosition;
    private Long seekPos;
    private Result prepareResult;
    private Result playResult;
    private Result seekResult;
    private Map<String, MediaSource> mediaSources = new HashMap<String, MediaSource>();
    private IcyInfo icyInfo;
    private IcyHeaders icyHeaders;
    private AudioAttributes pendingAudioAttributes;
    private LoadControl loadControl;
    private boolean offloadSchedulingEnabled;
    private AudioOffloadPreferences audioOffloadPreferences;
    private boolean useLazyPreparation;
    private LivePlaybackSpeedControl livePlaybackSpeedControl;
    private List<Object> rawAudioEffects;
    private List<AudioEffect> audioEffects = new ArrayList<AudioEffect>();
    private Map<String, AudioEffect> audioEffectsMap = new HashMap<String, AudioEffect>();
    private int lastPlaylistLength = 0;
    private Map<String, Object> pendingPlaybackEvent;

    private ExoPlayer player;

    /// MD3Music fork（音量均衡）：本实例的 PCM 增益归一 sink。
    ///
    /// 每个 AudioPlayer 各持一份（main / aux / accompany），交叉淡化时两路是两首不同
    /// 的歌、响度不同，必须能分别下发增益 —— 原来的全局 INSTANCES 广播做不到这一点，
    /// 会把新歌的增益套到正在淡出的旧歌上。
    private volatile NormalizationGainAudioSink normalizationSink;

    /// 尚未落地到 sink 的目标增益（dB，正数=放大、负数=衰减）与斜坡时长。
    /// sink 在 buildAudioSink 时才创建，Dart 侧可能先到；建好后在这里补发。
    private volatile double pendingNormalizationGainDb = 0.0;
    private volatile int pendingNormalizationRampMs = 0;
    /// 无缝衔接下一首在原生曲目边界启用的增益；null 表示未预约。
    private volatile Double pendingNextNormalizationGainDb = null;

    /// MD3Music fork（AutoMix EQ）：本实例的三频段过渡 EQ 处理器与待下发目标（dB）。
    /// 处理器在 buildAudioSink 时创建（每个 AudioPlayer 独立），Dart 侧先到时在这里补发。
    private volatile AutoMixEqProcessor automixEqProcessor;
    private volatile float[] pendingAutomixEqDb = new float[] {0f, 0f, 0f};

    /// MD3Music fork（无缝衔接·跳过首尾静音）：一个播放器可能建立多个 sink
    /// （默认 MediaCodec 渲染器、ALAC 前置渲染器和 FLAC 扩展渲染器各一个）。
    /// 每个 sink 有自己的 PCM 处理器，必须全部登记并广播开关，不能只更新最后建成的那个。
    private final List<EdgeSilenceAudioProcessor> edgeSilenceProcessors =
            new CopyOnWriteArrayList<>();
    private volatile boolean pendingEdgeSilenceSkipEnabled = false;

    /// MD3Music fork（D4）：本实例是否配置了 handleAudioFocus（主播放器 true；
    /// aux / 伴唱 false）。owner 认领据此过滤 aux。
    private boolean audioFocusManaged = false;

    /// MD3Music fork（P1-1）：暴露内部播放器给进程级焦点注册表（FocusRegistry）。
    ExoPlayer getExoPlayer() {
      return player;
    }

    /// MD3Music fork（D4）：是否配置了焦点管理（供 FocusRegistry 认领过滤）。
    boolean isFocusManaged() {
      return audioFocusManaged;
    }

    /// MD3Music fork（D4）：是否真正起播（pwr 且 READY），owner 替换判据之一。
    boolean isReallyPlaying() {
      return player != null && player.isPlaying();
    }

    /// MD3Music fork（D4）：owner 实例真实焦点账本；player 缺失视为未持焦点。
    boolean ownerHasAudioFocus() {
      return player != null && player.hasAudioFocus();
    }

    /// MD3Music fork（D2b）：owner 代发「只申请焦点、不改 pwr」的请求。
    void requestOwnerFocusOnly() {
      if (player != null) {
        player.requestAudioFocusOnly();
      }
    }

    /// MD3Music fork（D1）：播放器就绪后应用一次焦点配置（合并去重）。
    private void applyFocusConfigIfReady() {
      if (player != null) {
        player.applyFocusConfig();
      }
    }

    /// 读取系统 AudioManager（懒取）。
    private AudioManager getAudioManager() {
      return (AudioManager) context.getSystemService(Context.AUDIO_SERVICE);
    }

    /// MD3Music fork（D8 / P0-5）：注册/注销音频模式监听。API<31 无该监听器，由 Dart 轮询兜底。
    /// 返回原生监听当前是否处于可用状态（API 31+ 且注册成功 = true），供 Dart 决定是否启用兜底轮询。
    private boolean setCallModeWatch(boolean enabled) {
      if (enabled) {
        if (Util.SDK_INT < 31) return false;
        if (modeChangedListener == null) {
          try {
            final AudioManager am = getAudioManager();
            if (am == null) return false;
            modeChangedListener = mode -> callModeEventChannel.success(mode);
            am.addOnModeChangedListener(new Handler(Looper.getMainLooper())::post, modeChangedListener);
          } catch (Throwable t) {
            modeChangedListener = null;
            return false;
          }
        }
        return true;
      }
      if (modeChangedListener != null) {
        try {
          getAudioManager().removeOnModeChangedListener(modeChangedListener);
        } catch (Throwable ignored) {}
        modeChangedListener = null;
      }
      return false;
    }

    // MD3Music fork v71：播放器侧水位（拒旧用），进程内只增不减；代次本身由
    // SessionMetadataGeneration.next() 进程级发放，禁止依赖 AudioPlaybackService 实例字段自增
    //（Service 重建会回退，导致新请求被这里的 `generation < latest` 静默拒绝）。
    private volatile long latestExternalMetadataGeneration;
    private PendingSessionMetadataUpdate pendingSessionMetadataUpdate;
    // MD3Music fork: 音量均衡（响度归一）增益装饰器。在 buildAudioSink 时创建，
    // 通过 setNormalizationGain(gainDb) 对当前曲目设固定线性增益（可放大/衰减）。
    private NormalizationGainAudioSink normalizationGainSink;
    private Integer audioSessionId;
    private Integer errorCode;
    private String errorMessage;
    private Integer currentIndex;
    private final Handler handler = new Handler(Looper.getMainLooper());
    /**
     * 暂停恢复淡入的原生音量斜坡（单次平台调用，避免 Dart 侧 10×50ms setVolume
     * 平台通道往返与封面放大动画抢帧）。任意普通 setVolume / pause / load /
     * dispose 会取消它，防止抢占后旧斜坡继续写音量。
     */
    private Runnable activeVolumeRamp;
    private int volumeRampGeneration = 0;

    /** 本曲累计下载/读取的音频数据字节（歌曲信息页实时码率用）。换歌时重置。 */
    private long transferredBytes = 0;
    private final TransferListener transferListener = new TransferListener() {
        @Override
        public void onTransferInitializing(DataSource dataSource, DataSpec dataSpec, boolean isNetwork) {}
        @Override
        public void onTransferStart(DataSource dataSource, DataSpec dataSpec, boolean isNetwork) {}
        @Override
        public void onBytesTransferred(DataSource dataSource, DataSpec dataSpec, boolean isNetwork, int bytesTransferred) {
            transferredBytes += bytesTransferred;
        }
        @Override
        public void onTransferEnd(DataSource dataSource, DataSpec dataSpec, boolean isNetwork) {}
    };
    private final Runnable bufferWatcher = new Runnable() {
        @Override
        public void run() {
            if (player == null) {
                return;
            }

            long newBufferedPosition = player.getBufferedPosition();
            if (newBufferedPosition != bufferedPosition) {
                // This method updates bufferedPosition.
                broadcastImmediatePlaybackEvent();
            }
            switch (player.getPlaybackState()) {
            case Player.STATE_BUFFERING:
                handler.postDelayed(this, 200);
                break;
            case Player.STATE_READY:
                if (player.getPlayWhenReady()) {
                    handler.postDelayed(this, 500);
                } else {
                    // 暂停态无需周期轮询；播放态/缓冲态事件会重新启动观察。
                }
                break;
            default:
                // Stop watching buffer
            }
        }
    };

    public AudioPlayer(
        final Context applicationContext,
        final BinaryMessenger messenger,
        final String id,
        Map<?, ?> audioLoadConfiguration,
        List<Object> rawAudioEffects,
        Map<?, ?> audioOffloadPreferences,
        Boolean offloadSchedulingEnabled,
        boolean useLazyPreparation
    ) {
        this(applicationContext, messenger, id, audioLoadConfiguration, rawAudioEffects,
                audioOffloadPreferences, offloadSchedulingEnabled, useLazyPreparation, true);
    }

    /// MD3Music fork（方向1·单一媒体会话）：新增 [createMediaSession] 开关。
    /// 默认 true：正常播放器创建媒体3会话。后台 headless 引擎的播放器传 false，
    /// 不创建 media3 会话，使系统仅暴露「前台 UI 播放器」一个会话，
    /// 杜绝「媒体卡片暂停/播放与 app 内 UI 状态不同步」（跨引擎双播放器）。
    public AudioPlayer(
        final Context applicationContext,
        final BinaryMessenger messenger,
        final String id,
        Map<?, ?> audioLoadConfiguration,
        List<Object> rawAudioEffects,
        Map<?, ?> audioOffloadPreferences,
        Boolean offloadSchedulingEnabled,
        boolean useLazyPreparation,
        boolean createMediaSession
    ) {
        this.createMediaSession = createMediaSession;
        // MD3Music fork（诊断·方向1）：打印每个播放器实例构造，定位"第二个播放器"来源
        Log.i("AudioFocusFork", "AudioPlayer ctor id=" + id
                + " createMediaSession=" + createMediaSession
                + " sMediaSessionEnabled=" + sMediaSessionEnabled
                + " stack=" + (new Throwable().getStackTrace().length > 5
                    ? new Throwable().getStackTrace()[4].getClassName() + "." + new Throwable().getStackTrace()[4].getMethodName()
                    : "?"));
        this.context = applicationContext;
        this.rawAudioEffects = rawAudioEffects;
        this.offloadSchedulingEnabled = offloadSchedulingEnabled != null ? offloadSchedulingEnabled : false;
        this.useLazyPreparation = useLazyPreparation;
        // MD3Music fork: 媒体3会话 ID 用唯一值（默认空串会被 SESSION_ID_TO_SESSION_MAP
        // 判重冲突）。基于 Flutter 传入的 player id 加全局递增序号，保证同进程多播放器不撞。
        sessionId = "md3music-" + id + "-" + (SESSION_ID_COUNTER.incrementAndGet());

        if (audioOffloadPreferences != null) {
            this.audioOffloadPreferences = new AudioOffloadPreferences.Builder()
                .setIsGaplessSupportRequired((Boolean)audioOffloadPreferences.get("isGaplessSupportRequired"))
                .setIsSpeedChangeSupportRequired((Boolean)audioOffloadPreferences.get("isSpeedChangeSupportRequired"))
                .setAudioOffloadMode((Integer)audioOffloadPreferences.get("audioOffloadMode"))
                .build();
        } else {
            final int offloadMode = offloadSchedulingEnabled
                ? AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_ENABLED
                : AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_DISABLED;
            this.audioOffloadPreferences = new AudioOffloadPreferences.Builder()
                .setIsGaplessSupportRequired(!offloadSchedulingEnabled)
                .setIsSpeedChangeSupportRequired(!offloadSchedulingEnabled)
                .setAudioOffloadMode(offloadMode)
                .build();
        }

        methodChannel = new MethodChannel(messenger, "com.ryanheise.just_audio.methods." + id);
        methodChannel.setMethodCallHandler(this);
        eventChannel = new BetterEventChannel(messenger, "com.ryanheise.just_audio.events." + id);
        dataEventChannel = new BetterEventChannel(messenger, "com.ryanheise.just_audio.data." + id);
        // MD3Music fork: 订阅 Media3 的原始音频焦点事件（duck/pause/gain 均由
        // AudioFocusManager.handlePlatformAudioFocusChange 转发，先于自动处理发出），
        // 供 Dart 层做三模式决策（保持音量 / 降音量恢复 / 暂停恢复）。
        focusEventChannel = new BetterEventChannel(
                messenger, "com.ryanheise.just_audio.focus_events." + id);
        focusEventListener = focusChange -> focusEventChannel.success(focusChange);
        AudioFocusManager.addAudioFocusEventListener(focusEventListener);
        // MD3Music fork（D8）：音频模式（通话）事件通道。
        callModeEventChannel = new BetterEventChannel(
                messenger, "com.ryanheise.just_audio.call_mode_events." + id);
        gaplessEventChannel = new BetterEventChannel(
                messenger, "com.ryanheise.just_audio.gapless_events." + id);
        processingState = ProcessingState.idle;
        if (audioLoadConfiguration != null) {
            Map<?, ?> loadControlMap = (Map<?, ?>)audioLoadConfiguration.get("androidLoadControl");
            if (loadControlMap != null) {
                DefaultLoadControl.Builder builder = new DefaultLoadControl.Builder()
                    .setBufferDurationsMs(
                        (int)((getLong(loadControlMap.get("minBufferDuration")))/1000),
                        (int)((getLong(loadControlMap.get("maxBufferDuration")))/1000),
                        (int)((getLong(loadControlMap.get("bufferForPlaybackDuration")))/1000),
                        (int)((getLong(loadControlMap.get("bufferForPlaybackAfterRebufferDuration")))/1000)
                    )
                    .setPrioritizeTimeOverSizeThresholds((Boolean)loadControlMap.get("prioritizeTimeOverSizeThresholds"))
                    .setBackBuffer((int)((getLong(loadControlMap.get("backBufferDuration")))/1000), false);
                if (loadControlMap.get("targetBufferBytes") != null) {
                    builder.setTargetBufferBytes((Integer)loadControlMap.get("targetBufferBytes"));
                }
                loadControl = builder.build();
            }
            Map<?, ?> livePlaybackSpeedControlMap = (Map<?, ?>)audioLoadConfiguration.get("androidLivePlaybackSpeedControl");
            if (livePlaybackSpeedControlMap != null) {
                DefaultLivePlaybackSpeedControl.Builder builder = new DefaultLivePlaybackSpeedControl.Builder()
                    .setFallbackMinPlaybackSpeed((float)((double)((Double)livePlaybackSpeedControlMap.get("fallbackMinPlaybackSpeed"))))
                    .setFallbackMaxPlaybackSpeed((float)((double)((Double)livePlaybackSpeedControlMap.get("fallbackMaxPlaybackSpeed"))))
                    .setMinUpdateIntervalMs(((getLong(livePlaybackSpeedControlMap.get("minUpdateInterval")))/1000))
                    .setProportionalControlFactor((float)((double)((Double)livePlaybackSpeedControlMap.get("proportionalControlFactor"))))
                    .setMaxLiveOffsetErrorMsForUnitSpeed(((getLong(livePlaybackSpeedControlMap.get("maxLiveOffsetErrorForUnitSpeed")))/1000))
                    .setTargetLiveOffsetIncrementOnRebufferMs(((getLong(livePlaybackSpeedControlMap.get("targetLiveOffsetIncrementOnRebuffer")))/1000))
                    .setMinPossibleLiveOffsetSmoothingFactor((float)((double)((Double)livePlaybackSpeedControlMap.get("minPossibleLiveOffsetSmoothingFactor"))));
                livePlaybackSpeedControl = builder.build();
            }
        }
    }

    private void startWatchingBuffer() {
        handler.removeCallbacks(bufferWatcher);
        handler.post(bufferWatcher);
    }

    private void setAudioSessionId(int audioSessionId) {
        if (audioSessionId == C.AUDIO_SESSION_ID_UNSET) {
            this.audioSessionId = null;
        } else {
            this.audioSessionId = audioSessionId;
        }
        clearAudioEffects();
        if (this.audioSessionId != null) {
            for (Object rawAudioEffect : rawAudioEffects) {
                Map<?, ?> json = (Map<?, ?>)rawAudioEffect;
                // 单个效果挂载失败不得中断本方法：它由 ensurePlayerInitialized() 在
                // `if (player == null)` 块内调用，而 player 已在该块前段赋值。一旦此处抛出，
                // 块内其后的 player.addListener(this) 与 buildAndHostMediaSession() 会被
                // **永久**跳过（后续调用因 player != null 不再进入该块）→ Player.Listener
                // 从未注册 → onPlaybackStateChanged 不触发 → load() 挂上的 prepareResult
                // 永不 resolve，Dart 侧 setAudioSource 卡到 15s 超时后放弃，play 命令永远
                // 发不出来（表现为「已 READY 且缓冲完毕，但 pwr 恒为 false、无声」）。
                // 实测联想 TB710FU（Android 16）上 AudioEffect 无法绑定 generateAudioSessionId()
                // 生成的 session id。效果属增强项，挂不上不该影响播放。
                try {
                    AudioEffect audioEffect = decodeAudioEffect(rawAudioEffect, this.audioSessionId);
                    if ((Boolean)json.get("enabled")) {
                        audioEffect.setEnabled(true);
                    }
                    audioEffects.add(audioEffect);
                    audioEffectsMap.put((String)json.get("type"), audioEffect);
                } catch (Exception e) {
                    android.util.Log.w("AudioFocusFork",
                            "audio effect '" + json.get("type") + "' attach failed: " + e);
                }
            }
        }
        enqueuePlaybackEvent();
    }

    @Override
    public void onAudioSessionIdChanged(int audioSessionId) {
        setAudioSessionId(audioSessionId);
        broadcastPendingPlaybackEvent();
    }

    @Override
    public void onMetadata(Metadata metadata) {
        for (int i = 0; i < metadata.length(); i++) {
            final Metadata.Entry entry = metadata.get(i);
            if (entry instanceof IcyInfo) {
                icyInfo = (IcyInfo) entry;
                broadcastImmediatePlaybackEvent();
            }
        }
    }

    @Override
    public void onTracksChanged(Tracks tracks) {
        for (int i = 0; i < tracks.getGroups().size(); i++) {
            TrackGroup trackGroup = tracks.getGroups().get(i).getMediaTrackGroup();

            for (int j = 0; j < trackGroup.length; j++) {
                Metadata metadata = trackGroup.getFormat(j).metadata;

                if (metadata != null) {
                    for (int k = 0; k < metadata.length(); k++) {
                        final Metadata.Entry entry = metadata.get(k);
                        if (entry instanceof IcyHeaders) {
                            icyHeaders = (IcyHeaders) entry;
                            broadcastImmediatePlaybackEvent();
                        }
                    }
                }
            }
        }
    }

    private boolean updatePositionIfChanged() {
        if (player == null) return false;
        if (!player.getPlayWhenReady() || processingState != ProcessingState.ready) {
            if (getCurrentPosition() == updatePosition) return false;
        }
        updatePosition = getCurrentPosition();
        updateTime = System.currentTimeMillis();
        return true;
    }

    private void updatePosition() {
        updatePosition = getCurrentPosition();
        updateTime = System.currentTimeMillis();
    }

    @Override
    public void onPositionDiscontinuity(PositionInfo oldPosition, PositionInfo newPosition, int reason) {
        updatePosition();
        switch (reason) {
        case Player.DISCONTINUITY_REASON_AUTO_TRANSITION:
        case Player.DISCONTINUITY_REASON_SEEK:
            updateCurrentIndex();
            break;
        }
        broadcastImmediatePlaybackEvent();
    }

    @Override
    public void onTimelineChanged(Timeline timeline, int reason) {
        if (updateCurrentIndex()) {
            broadcastImmediatePlaybackEvent();
        }
        if (player.getPlaybackState() == Player.STATE_ENDED) {
            try {
                if (player.getPlayWhenReady()) {
                    if (lastPlaylistLength == 0 && player.getMediaItemCount() > 0) {
                        player.seekTo(0, 0L);
                    } else if (player.hasNextMediaItem()) {
                        player.seekToNextMediaItem();
                    }
                } else {
                    if (player.getCurrentMediaItemIndex() < player.getMediaItemCount()) {
                        player.seekTo(player.getCurrentMediaItemIndex(), 0L);
                    }
                }
            } catch (Exception e) {
                e.printStackTrace();
            }
        }
        lastPlaylistLength = player.getMediaItemCount();
    }

    @Override
    public void onMediaItemTransition(MediaItem mediaItem, int reason) {
        PendingSessionMetadataUpdate update = pendingSessionMetadataUpdate;
        if (update == null) return;
        pendingSessionMetadataUpdate = null;
        doApplySessionTitleArtistAndLyricInfo(
                update.expectedMediaId,
                update.generation,
                update.title,
                update.artist,
                update.lyricInfo,
                update.btTitle,
                update.btArtist,
                update.retryCount + 1);
    }

    private boolean updateCurrentIndex() {
        Integer newIndex = player.getCurrentMediaItemIndex();
        // newIndex is never null.
        // currentIndex is sometimes null.
        if (!newIndex.equals(currentIndex)) {
            currentIndex = newIndex;
            return true;
        }
        return false;
    }

    @Override
    public void onPlaybackStateChanged(int playbackState) {
        switch (playbackState) {
        case Player.STATE_READY:
            if (player.getPlayWhenReady())
                updatePosition();
            processingState = ProcessingState.ready;
            errorCode = null;
            errorMessage = null;
            broadcastImmediatePlaybackEvent();
            if (prepareResult != null) {
                Map<String, Object> response = new HashMap<>();
                response.put("duration", getDuration() == C.TIME_UNSET ? null : (1000 * getDuration()));
                prepareResult.success(response);
                prepareResult = null;
                if (pendingAudioAttributes != null) {
                    player.setAudioAttributes(pendingAudioAttributes, false);
                    audioFocusManaged = false;
                    pendingAudioAttributes = null;
                }
            }
            if (seekResult != null) {
                completeSeek();
            }
            break;
        case Player.STATE_BUFFERING:
            updatePositionIfChanged();
            if (processingState != ProcessingState.buffering && processingState != ProcessingState.loading) {
                processingState = ProcessingState.buffering;
                errorCode = null;
                errorMessage = null;
                broadcastImmediatePlaybackEvent();
            }
            startWatchingBuffer();
            break;
        case Player.STATE_ENDED:
            if (processingState != ProcessingState.completed) {
                updatePosition();
                processingState = ProcessingState.completed;
                errorCode = null;
                errorMessage = null;
                broadcastImmediatePlaybackEvent();
            }
            if (prepareResult != null) {
                Map<String, Object> response = new HashMap<>();
                response.put("duration", getDuration() == C.TIME_UNSET ? null : (1000 * getDuration()));
                prepareResult.success(response);
                prepareResult = null;
                if (pendingAudioAttributes != null) {
                    player.setAudioAttributes(pendingAudioAttributes, false);
                    audioFocusManaged = false;
                    pendingAudioAttributes = null;
                }
            }
            if (playResult != null) {
                playResult.success(new HashMap<String, Object>());
                playResult = null;
            }
            break;
        }
    }

    /// MD3Music fork（阶段6·修复「媒体卡片暂停/播放 vs app 内 UI 不同步」）：
    /// 系统媒体卡片/线控按钮经媒体3会话直接驱动 ExoPlayer 的 playWhenReady，
    /// 不经过 onMethodCall，原有 enqueuePlaybackEvent 链路不会触发，
    /// 导致 Dart 端 playing 状态停留在旧值 → 音频已停、app 内进度仍在假走
    /// （反之媒体卡片播放时 app 内仍显示暂停）。
    /// 此处监听 playWhenReady/isPlaying 变化：
    /// 1) 广播播放事件（位置/缓冲等）；
    /// 2) 关键：把 playing 状态经 data 通道推给 Dart。Dart 端
    ///    playerDataMessageStream 解析 map['playing'] 才会更新
    ///    _playerEventSubject.playing —— 仅广播 event 通道不会改 playing 标志。
    @Override
    public void onEvents(Player player, Player.Events events) {
        if (events.contains(Player.EVENT_PLAY_WHEN_READY_CHANGED)
                && player.getPlayWhenReady()) {
            startWatchingBuffer();
        }
        if (events.contains(Player.EVENT_PLAY_WHEN_READY_CHANGED)
                || events.contains(Player.EVENT_IS_PLAYING_CHANGED)) {
            updatePosition();
            broadcastImmediatePlaybackEvent();
            try {
                java.util.Map<String, Object> data = new java.util.HashMap<>();
                data.put("playing", player.getPlayWhenReady());
                dataEventChannel.success(data);
                Log.i("AudioFocusFork", "onEvents push playing=" + player.getPlayWhenReady()
                        + " sessionId=" + sessionId);
            } catch (Exception e) {
                Log.w("AudioFocusFork", "onEvents push playing failed: " + e);
            }
        }
    }

    @Override
    public void onPlayerError(PlaybackException error) {
        // MD3Music fork: 硬解初始化/写入失败（Media3 对这两个码会自动关掉 offload 重试，
        // 见 ExoPlayerImplInternal 的可恢复错误恢复路径）。这里只做记录与状态上报，
        // 不改既有错误上报语义：Dart 侧据状态显示「本曲已回落软解」。
        try {
            if (error != null
                    && (error.errorCode == PlaybackException.ERROR_CODE_AUDIO_TRACK_OFFLOAD_INIT_FAILED
                        || error.errorCode == PlaybackException.ERROR_CODE_AUDIO_TRACK_OFFLOAD_WRITE_FAILED)) {
                AudioOffloadController.onFailed();
            }
        } catch (Throwable ignored) { }
        // MD3Music fork: 完整异常信息写入 USB 日志环（随诊断 usb.log 导出）。
        // 仅向 Dart 传 getMessage() 会丢 cause 链/堆栈（如 32bit FLAC code=2
        // TYPE_UNEXPECTED 无法定位）。截断到 3000 字符防止环形缓冲刷屏。
        try {
            StringBuilder sb = new StringBuilder();
            sb.append("onPlayerError: ").append(error.getClass().getName())
              .append(" errorCode=").append(error.errorCode)
              .append(" msg=").append(error.getMessage());
            Throwable cause = error.getCause();
            int depth = 0;
            while (cause != null && depth < 6) {
                sb.append("\n  caused by: ").append(cause.getClass().getName())
                  .append(": ").append(cause.getMessage());
                cause = cause.getCause();
                depth++;
            }
            String stack = android.util.Log.getStackTraceString(error);
            if (stack.length() > 3000) stack = stack.substring(0, 3000) + "\n…(truncated)";
            sb.append('\n').append(stack);
            UsbAudioSinkController.logE("ExoPlayerError", sb.toString());
        } catch (Exception ignored) { }
        final Integer httpStatusCode = findHttpStatusCode(error);
        final String errorMessage = httpStatusCode == null
                ? error.getMessage()
                : (error.getMessage() == null ? "" : error.getMessage())
                    + " [http_status=" + httpStatusCode + "]";
        if (error instanceof ExoPlaybackException) {
            final ExoPlaybackException exoError = (ExoPlaybackException)error;
            switch (exoError.type) {
            case ExoPlaybackException.TYPE_SOURCE:
                Log.e(TAG, "TYPE_SOURCE: " + exoError.getSourceException().getMessage());
                break;

            case ExoPlaybackException.TYPE_RENDERER:
                Log.e(TAG, "TYPE_RENDERER: " + exoError.getRendererException().getMessage());
                break;

            case ExoPlaybackException.TYPE_UNEXPECTED:
                Log.e(TAG, "TYPE_UNEXPECTED: " + exoError.getUnexpectedException().getMessage());
                break;

            default:
                Log.e(TAG, "default ExoPlaybackException: " + exoError.getUnexpectedException().getMessage());
            }
            // Dart 侧需要 Media3 的原因码区分可恢复网络错误与确定性格式错误；
            // ExoPlaybackException.type 仍通过 details 保留，供诊断使用。
            Map<String, Object> details = mapOf(
                "index", currentIndex,
                "type", exoError.type
            );
            if (httpStatusCode != null) details.put("httpStatusCode", httpStatusCode);
            sendError(error.errorCode, errorMessage, details);
        } else {
            Log.e(TAG, "default PlaybackException: " + error.getMessage());
            Map<String, Object> details = mapOf("index", currentIndex);
            if (httpStatusCode != null) details.put("httpStatusCode", httpStatusCode);
            sendError(error.errorCode, errorMessage, details);
        }
    }

    /** 从Media3异常链提取HTTP状态码，不记录URL、响应体或鉴权信息。 */
    private Integer findHttpStatusCode(Throwable error) {
        Throwable current = error;
        for (int depth = 0; current != null && depth < 12; depth++) {
            if (current instanceof HttpDataSource.InvalidResponseCodeException) {
                return ((HttpDataSource.InvalidResponseCodeException) current).responseCode;
            }
            Throwable cause = current.getCause();
            if (cause == current) break;
            current = cause;
        }
        return null;
    }

    private void completeSeek() {
        seekPos = null;
        seekResult.success(new HashMap<String, Object>());
        seekResult = null;
    }

    /**
     * MD3Music fork（伴唱）：必须在 ExoPlayer 初始化前生效的两个开关。
     *
     * <p>返回 true 表示已处理并已回 result，调用方不要再走常规 onMethodCall 流程。
     */
    private boolean handlePreInitMethodCall(MethodCall call, Result result) {
        switch (call.method) {
        case "setSilentSession": {
            Boolean silent = (Boolean) call.argument("silent");
            setSilentSession(silent != null && silent);
            result.success(new HashMap<String, Object>());
            return true;
        }
        case "setSharedAudioSessionId": {
            Object rawSession = call.argument("sessionId");
            Integer sharedSession = rawSession == null ? null : ((Number) rawSession).intValue();
            setSharedAudioSessionId(sharedSession);
            result.success(new HashMap<String, Object>());
            return true;
        }
        default:
            return false;
        }
    }

    @Override
    public void onMethodCall(final MethodCall call, final Result result) {
        // MD3Music fork（伴唱）：这两个开关必须赶在 ensurePlayerInitialized 之前生效——
        // 静默会话要跳过 MediaSession 创建（否则会在媒体栈里多出第二个会话），
        // 共享 session id 也必须赶在 AudioTrack 创建前落地。
        if (handlePreInitMethodCall(call, result)) return;
        ensurePlayerInitialized();

        try {
            switch (call.method) {
            case "load":
                Long initialPosition = getLong(call.argument("initialPosition"));
                Integer initialIndex = call.argument("initialIndex");
                Map<?, ?> audioSourceMap = call.argument("audioSource");
                MediaSource[] children = getAudioSourcesArray(audioSourceMap.get("children"));
                ShuffleOrder shuffleOrder = decodeShuffleOrder(mapGet(audioSourceMap, "shuffleOrder"));
                load(Arrays.asList(children), shuffleOrder,
                        initialPosition == null ? C.TIME_UNSET : initialPosition / 1000,
                        initialIndex, result);
                break;
            case "play":
                play(result);
                break;
            case "pause":
                pause();
                result.success(new HashMap<String, Object>());
                break;
            case "setVolume":
                setVolume((float) ((double) ((Double) call.argument("volume"))));
                result.success(new HashMap<String, Object>());
                break;
            case "setVolumeRamp": {
                float from = call.argument("from") instanceof Number
                        ? ((Number) call.argument("from")).floatValue() : 0f;
                float to = call.argument("to") instanceof Number
                        ? ((Number) call.argument("to")).floatValue() : 1f;
                int steps = call.argument("steps") instanceof Number
                        ? ((Number) call.argument("steps")).intValue() : 10;
                int durationMs = call.argument("durationMs") instanceof Number
                        ? ((Number) call.argument("durationMs")).intValue() : 500;
                startVolumeRamp(from, to, steps, durationMs);
                result.success(new HashMap<String, Object>());
                break;
            }
            case "cancelVolumeRamp":
                cancelVolumeRamp();
                result.success(new HashMap<String, Object>());
                break;
            case "setNormalizationGain": {
                // MD3Music fork（音量均衡）：逐播放器的 PCM 归一增益。
                //
                // 为什么不用 AndroidLoudnessEnhancer：平台效果是「受控抬升 + 动态压缩」，
                // 参数/可用性随 ROM 变，不能表达精确线性增益；而 setVolume 上限是 1，
                // 两者都做不到「安静歌抬起来」。这里统一走 AudioSink 的 PCM 缩放。
                Object rawGain = call.argument("gainDb");
                Object rawRamp = call.argument("rampMs");
                double gainDb = rawGain instanceof Number
                        ? ((Number) rawGain).doubleValue() : 0.0;
                int rampMs = rawRamp instanceof Number
                        ? ((Number) rawRamp).intValue() : 0;
                setNormalizationGain(gainDb, rampMs);
                result.success(new HashMap<String, Object>());
                break;
            }
            case "setNextNormalizationGain": {
                // 仅预约给无缝衔接的下一首；null 取消预约，不影响当前轨。
                Object rawGain = call.argument("gainDb");
                if (rawGain instanceof Number) {
                    setNextNormalizationGain(((Number) rawGain).doubleValue());
                } else {
                    clearNextNormalizationGain();
                }
                result.success(new HashMap<String, Object>());
                break;
            }
            case "getGaplessSilenceNotice": {
                Map<String, Object> notice = new HashMap<>();
                notice.put("serial", edgeSilenceNoticeSerial);
                notice.put("skippedMs", edgeSilenceNoticeSkippedMs);
                notice.put("ageMs", edgeSilenceNoticeSerial == 0 ? -1L
                        : Math.max(0L, SystemClock.elapsedRealtime() - edgeSilenceNoticePostedAtMs));
                result.success(notice);
                break;
            }
            case "setAutomixEq": {
                // MD3Music fork（AutoMix EQ）：三频段过渡 EQ（dB），逐播放器下发。
                Object rawLow = call.argument("low");
                Object rawMid = call.argument("mid");
                Object rawHigh = call.argument("high");
                double low = rawLow instanceof Number ? ((Number) rawLow).doubleValue() : 0.0;
                double mid = rawMid instanceof Number ? ((Number) rawMid).doubleValue() : 0.0;
                double high = rawHigh instanceof Number ? ((Number) rawHigh).doubleValue() : 0.0;
                setAutomixEq(low, mid, high);
                result.success(new HashMap<String, Object>());
                break;
            }
            case "setForceWillPauseWhenDucked":
                // MD3Music fork: 三模式「保持播放与音量」时把 duck 事件转为 pause 语义，
                // 由 Dart 侧对抗自动 pause，保持音量不变。
                Boolean force = (Boolean) call.argument("force");
                android.util.Log.i("AudioFocusFork", "setForcedWillPauseWhenDucked=" + force);
                AudioFocusManager.setForcedWillPauseWhenDucked(force);
                applyFocusConfigIfReady();
                result.success(new HashMap<String, Object>());
                break;
            case "setFocusConfig": {
                // MD3Music fork（D1）：一次性合并下发策略 + forced WPD；Dart 单次通道调用，
                // 原生只走一轮脏标记合并，避免两轮 abandon→request。
                String cfgPolicyName = (String) call.argument("policy");
                AudioFocusManager.FocusPolicy cfgPolicy = parseFocusPolicy(cfgPolicyName);
                Boolean cfgForce = (Boolean) call.argument("forceWillPauseWhenDucked");
                android.util.Log.i("AudioFocusFork",
                    "setFocusConfig policy=" + cfgPolicy + " forceWpd=" + cfgForce);
                AudioFocusManager.setFocusConfig(cfgPolicy, Boolean.TRUE.equals(cfgForce));
                applyFocusConfigIfReady();
                result.success(new HashMap<String, Object>());
                break;
            }
            case "setFocusPolicy":
                // MD3Music fork（P1-1 / D1）：下发进程级焦点策略（NATIVE / DART_MANAGED / IGNORE）。
                // 旧的三个 static 标志（忽略 / 保持播放 / Dart 托管短暂中断）已收敛为该策略。
                String policyName = (String) call.argument("policy");
                AudioFocusManager.FocusPolicy focusPolicy = parseFocusPolicy(policyName);
                android.util.Log.i("AudioFocusFork", "setFocusPolicy=" + focusPolicy);
                AudioFocusManager.setFocusPolicy(focusPolicy);
                applyFocusConfigIfReady();
                result.success(new HashMap<String, Object>());
                break;
            case "reacquireOwnerFocus":
                // MD3Music fork（D2b）：active=aux 失焦后再次播放，由 owner 代发焦点请求。
                FocusRegistry.reacquireOwnerFocus();
                result.success(new HashMap<String, Object>());
                break;
            case "claimRestoredSession":
                // MD3Music fork v70（冷启动恢复认领）：恢复完成（paused、未走过 play()）
                // 即认领活跃播放器/会话身份，见 claimRestoredSession()。
                result.success(claimRestoredSession());
                break;
            case "getAudioMode":
                // MD3Music fork（D8）：读取当前音频模式（0=NORMAL, 2=IN_CALL, 3=IN_COMMUNICATION）。
                result.success(getAudioManager().getMode());
                break;
            case "setCallModeWatch": {
                // MD3Music fork（D8 / P0-5）：注册/注销音频模式监听（API 31+）；低版本由 Dart 轮询兜底。
                // 返回是否成功启用原生监听，Dart 只在原生不可用时才启用 2s 兜底轮询。
                Boolean enabled = (Boolean) call.argument("enabled");
                result.success(setCallModeWatch(Boolean.TRUE.equals(enabled)));
                break;
            }
            case "getSourceFormat":
                result.success(getSourceFormat());
                break;
            case "getTransferStats": {
                Map<String, Object> s = new HashMap<>();
                s.put("totalBytes", transferredBytes);
                s.put("positionMs", player.getCurrentPosition());
                result.success(s);
                break;
            }
            case "setSpeed":
                setSpeed((float) ((double) ((Double) call.argument("speed"))));
                result.success(new HashMap<String, Object>());
                break;
            case "setPitch":
                setPitch((float) ((double) ((Double) call.argument("pitch"))));
                result.success(new HashMap<String, Object>());
                break;
            case "setSkipSilence":
                setSkipSilenceEnabled((Boolean) call.argument("enabled"));
                result.success(new HashMap<String, Object>());
                break;
            case "setEdgeSilenceSkip":
                setEdgeSilenceSkip(Boolean.TRUE.equals(call.argument("enabled")));
                result.success(new HashMap<String, Object>());
                break;
            case "setLoopMode":
                setLoopMode((Integer) call.argument("loopMode"));
                result.success(new HashMap<String, Object>());
                break;
            case "setShuffleMode":
                setShuffleModeEnabled((Integer) call.argument("shuffleMode") == 1);
                result.success(new HashMap<String, Object>());
                break;
            case "setShuffleOrder":
                setShuffleOrder(call.argument("audioSource"));
                result.success(new HashMap<String, Object>());
                break;
            case "setAutomaticallyWaitsToMinimizeStalling":
                result.success(new HashMap<String, Object>());
                break;
            case "setCanUseNetworkResourcesForLiveStreamingWhilePaused":
                result.success(new HashMap<String, Object>());
                break;
            case "setPreferredPeakBitRate":
                result.success(new HashMap<String, Object>());
                break;
            case "seek":
                Long position = getLong(call.argument("position"));
                Integer index = call.argument("index");
                seek(position == null ? C.TIME_UNSET : position / 1000, index, result);
                break;
            case "concatenatingInsertAll":
                if (((String)call.argument("id")).length() == 0) {
                    player.addMediaSources(call.argument("index"), getAudioSources(call.argument("children"))); 
                    player.setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                    result.success(new HashMap<String, Object>());
                } else {
                    concatenating(call.argument("id"))
                        .addMediaSources(call.argument("index"), getAudioSources(call.argument("children")), handler, () -> result.success(new HashMap<String, Object>()));
                    concatenating(call.argument("id"))
                        .setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                }
                break;
            case "concatenatingRemoveRange":
                if (((String)call.argument("id")).length() == 0) {
                    player.removeMediaItems(call.argument("startIndex"), call.argument("endIndex"));
                    player.setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                    result.success(new HashMap<String, Object>());
                } else {
                    concatenating(call.argument("id"))
                        .removeMediaSourceRange(call.argument("startIndex"), call.argument("endIndex"), handler, () -> result.success(new HashMap<String, Object>()));
                    concatenating(call.argument("id"))
                        .setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                }
                break;
            case "concatenatingMove":
                if (((String)call.argument("id")).length() == 0) {
                    player.moveMediaItem(call.argument("currentIndex"), call.argument("newIndex"));
                    player.setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                    result.success(new HashMap<String, Object>());
                } else {
                    concatenating(call.argument("id"))
                        .moveMediaSource(call.argument("currentIndex"), call.argument("newIndex"), handler, () -> result.success(new HashMap<String, Object>()));
                    concatenating(call.argument("id"))
                        .setShuffleOrder(decodeShuffleOrder(call.argument("shuffleOrder")));
                }
                break;
            case "setAndroidAudioAttributes":
                setAudioAttributes(call.argument("contentType"), call.argument("flags"), call.argument("usage"));
                result.success(new HashMap<String, Object>());
                break;
            case "audioEffectSetEnabled":
                audioEffectSetEnabled(call.argument("type"), call.argument("enabled"));
                result.success(new HashMap<String, Object>());
                break;
            case "androidLoudnessEnhancerSetTargetGain":
                loudnessEnhancerSetTargetGain(call.argument("targetGain"));
                result.success(new HashMap<String, Object>());
                break;
            case "androidEqualizerGetParameters":
                result.success(equalizerAudioEffectGetParameters());
                break;
            case "androidEqualizerBandSetGain":
                equalizerBandSetGain(call.argument("bandIndex"), call.argument("gain"));
                result.success(new HashMap<String, Object>());
                break;
            default:
                result.notImplemented();
                break;
            }
        } catch (IllegalStateException e) {
            e.printStackTrace();
            result.error("Illegal state: " + e.getMessage(), e.toString(), null);
        } catch (Exception e) {
            e.printStackTrace();
            result.error("Error: " + e, e.toString(), null);
        } finally {
            broadcastPendingPlaybackEvent();
        }
    }

    private ShuffleOrder decodeShuffleOrder(List<Integer> indexList) {
        int[] shuffleIndices = new int[indexList.size()];
        for (int i = 0; i < shuffleIndices.length; i++) {
            shuffleIndices[i] = indexList.get(i);
        }
        return new DefaultShuffleOrder(shuffleIndices, random.nextLong());
    }

    @SuppressWarnings("deprecation")
    private androidx.media3.exoplayer.source.ConcatenatingMediaSource concatenating(final Object index) {
        return (androidx.media3.exoplayer.source.ConcatenatingMediaSource)mediaSources.get((String)index);
    }

    @SuppressWarnings("deprecation")
    private void setShuffleOrder(final Object json) {
        Map<?, ?> map = (Map<?, ?>)json;
        String id = mapGet(map, "id");
        MediaSource mediaSource = mediaSources.get(id);
        if (mediaSource == null) return;
        switch ((String)mapGet(map, "type")) {
        case "concatenating":
            androidx.media3.exoplayer.source.ConcatenatingMediaSource concatenatingMediaSource = (androidx.media3.exoplayer.source.ConcatenatingMediaSource)mediaSource;
            concatenatingMediaSource.setShuffleOrder(decodeShuffleOrder(mapGet(map, "shuffleOrder")));
            List<Object> children = mapGet(map, "children");
            for (Object child : children) {
                setShuffleOrder(child);
            }
            break;
        case "looping":
            setShuffleOrder(mapGet(map, "child"));
            break;
        }
    }

    private MediaSource getAudioSource(final Object json) {
        Map<?, ?> map = (Map<?, ?>)json;
        String id = (String)map.get("id");
        MediaSource mediaSource = mediaSources.get(id);
        if (mediaSource == null) {
            mediaSource = decodeAudioSource(map);
            mediaSources.put(id, mediaSource);
        }
        return mediaSource;
    }

    private DefaultExtractorsFactory buildExtractorsFactory(Map<?, ?> options) {
        DefaultExtractorsFactory extractorsFactory = new DefaultExtractorsFactory();
        boolean constantBitrateSeekingEnabled = true;
        boolean constantBitrateSeekingAlwaysEnabled = false;
        int mp3Flags = 0;
        if (options != null) {
            Map<?, ?> androidExtractorOptions = (Map<?, ?>)options.get("androidExtractorOptions");
            if (androidExtractorOptions != null) {
                constantBitrateSeekingEnabled = (Boolean)androidExtractorOptions.get("constantBitrateSeekingEnabled");
                constantBitrateSeekingAlwaysEnabled = (Boolean)androidExtractorOptions.get("constantBitrateSeekingAlwaysEnabled");
                mp3Flags = (Integer)androidExtractorOptions.get("mp3Flags");
            }
        }
        extractorsFactory.setConstantBitrateSeekingEnabled(constantBitrateSeekingEnabled);
        extractorsFactory.setConstantBitrateSeekingAlwaysEnabled(constantBitrateSeekingAlwaysEnabled);
        extractorsFactory.setMp3ExtractorFlags(mp3Flags);
        return extractorsFactory;
    }

    @SuppressWarnings("deprecation")
    private MediaSource decodeAudioSource(final Object json) {
        Map<?, ?> map = (Map<?, ?>)json;
        String id = (String)map.get("id");
        switch ((String)map.get("type")) {
        case "progressive":
            MediaItem.Builder mediaItemBuilder = new MediaItem.Builder()
                    .setUri(Uri.parse((String)map.get("uri")))
                    .setTag(id);
            // MD3Music fork：把 AudioSource.uri tag 里的 title/artist/album/artUri
            // 映射进 MediaItem.mediaMetadata（原实现只 setTag(id)，mediaMetadata 为空），
            // 使媒体会话（Lyricon autoSync / SystemUI 通知栏）能读到封面 artUri。
            applyPlayerTag(mediaItemBuilder, map.get("tag"));
            return new ProgressiveMediaSource.Factory(buildDataSourceFactory(mapGet(map, "headers")), buildExtractorsFactory(mapGet(map, "options")))
                    .createMediaSource(mediaItemBuilder.build());
        case "dash":
            MediaItem.Builder dashItemBuilder = new MediaItem.Builder()
                    .setUri(Uri.parse((String)map.get("uri")))
                    .setMimeType(MimeTypes.APPLICATION_MPD)
                    .setTag(id);
            applyPlayerTag(dashItemBuilder, map.get("tag"));
            return new DashMediaSource.Factory(buildDataSourceFactory(mapGet(map, "headers")))
                    .createMediaSource(dashItemBuilder.build());
        case "hls":
            MediaItem.Builder hlsItemBuilder = new MediaItem.Builder()
                    .setUri(Uri.parse((String)map.get("uri")))
                    .setMimeType(MimeTypes.APPLICATION_M3U8)
                    .setTag(id);
            applyPlayerTag(hlsItemBuilder, map.get("tag"));
            return new HlsMediaSource.Factory(buildDataSourceFactory(mapGet(map, "headers")))
                    .createMediaSource(hlsItemBuilder.build());
        case "silence":
            return new SilenceMediaSource.Factory()
                    .setDurationUs(getLong(map.get("duration")))
                    .setTag(id)
                    .createMediaSource();
        case "concatenating":
            return new androidx.media3.exoplayer.source.ConcatenatingMediaSource(
                    false, // isAtomic
                    (Boolean)map.get("useLazyPreparation"),
                    decodeShuffleOrder(mapGet(map, "shuffleOrder")),
                    getAudioSourcesArray(map.get("children")));
        case "clipping":
            Long start = getLong(map.get("start"));
            Long end = getLong(map.get("end"));
            return new ClippingMediaSource(getAudioSource(map.get("child")),
                    start != null ? start : 0,
                    end != null ? end : C.TIME_END_OF_SOURCE);
        case "looping":
            Integer count = (Integer)map.get("count");
            MediaSource looperChild = getAudioSource(map.get("child"));
            MediaSource[] looperChildren = new MediaSource[count];
            for (int i = 0; i < looperChildren.length; i++) {
                looperChildren[i] = looperChild;
            }
            return new androidx.media3.exoplayer.source.ConcatenatingMediaSource(looperChildren);
        default:
            throw new IllegalArgumentException("Unknown AudioSource type: " + map.get("type"));
        }
    }

    /// MD3Music fork（方向2配套）：standby（活跃播放器之外）预加载时按下 tag 的会话元数据，
    /// 暂存到 [heldSessionTagMetadata]，等 play() 激活本实例时一次性补写。否则阴影会话
    /// 在预加载阶段就会拿到下一首的标题/封面，原子岛（shadow 会话的持有方）会提前
    /// 显示还没开始播的歌。mediaId 不按下：它是源自身的身份，declare 时就写。
    private Map<?, ?> heldSessionTagMetadata;
    /// 本实例是否真正播放过（play() 触发过）。shadow 保活只保留「播过」的实例。
    private boolean everPlayed;
    /// MD3Music fork v69：当前 item 属于哪首歌的身份锚点（Dart mediaTag 的 songKey = Song.id）。
    /// 与 tag 里 metadata 同一生命周期：applyPlayerTag（非 shadow 分支）与
    /// reApplyHeldSessionTagMetadata 写入；旧源/不带 songKey 的源为 null（回落旧逻辑）。
    private volatile String taggedSongKey;

    private static String extractSongKey(Map<?, ?> tagMap) {
        Object v = tagMap == null ? null : tagMap.get("songKey");
        return v == null ? null : String.valueOf(v);
    }

    private void applyPlayerTag(MediaItem.Builder builder, Object tagObj) {
        if (!(tagObj instanceof Map<?, ?>)) return;
        Map<?, ?> tagMap = (Map<?, ?>)tagObj;
        // just_audio 顶层 map.id 是 AudioSource 的内部实例 ID，不是歌曲 ID。
        // 播放器传入的稳定 Song.id 位于 tag.id。
        String tagMediaId = (String)tagMap.get("id");
        if (tagMediaId != null && !tagMediaId.isEmpty()) {
            builder.setMediaId(tagMediaId);
        }
        if (SHADOW_SESSION_MODE && sActivePlayer != null && sActivePlayer != this) {
            heldSessionTagMetadata = tagMap;
            return;
        }
        // v69：songKey 与 metadata 同批生效（shadow 分支按住的 tag 在激活补写时再取）。
        taggedSongKey = extractSongKey(tagMap);
        MediaMetadata.Builder metadata = new MediaMetadata.Builder();
        applyTagMetadataFields(metadata, tagMap);
        builder.setMediaMetadata(metadata.build());
    }

    /// 提取 tag 中的标题/艺术家/专辑/封面 URI 写进 MediaMetadata.Builder
    /// （applyPlayerTag 与 play() 激活补写共用）。字段缺失则保留 item 原值。
    private static void applyTagMetadataFields(MediaMetadata.Builder metadata, Map<?, ?> tagMap) {
        String title = (String)tagMap.get("title");
        if (title != null && !title.isEmpty()) metadata.setTitle(title);
        String artist = (String)tagMap.get("artist");
        if (artist != null && !artist.isEmpty()) metadata.setArtist(artist);
        String album = (String)tagMap.get("album");
        if (album != null && !album.isEmpty()) metadata.setAlbumTitle(album);
        // MD3Music fork: 补齐上方注释承诺的 artUri 映射——切歌过渡瞬间会话元数据
        // 即带封面 URI，SystemUI/vivo 原子随身听可立即取封面，不必等后台封面
        // 线程注入（预取未命中时封面空档可达数秒）。
        String artUri = (String)tagMap.get("artUri");
        if (artUri != null && !artUri.isEmpty()) {
            metadata.setArtworkUri(android.net.Uri.parse(artUri));
        }
    }

    /// play() 激活本实例时补写按住的 tag 元数据（与活跃元数据相同值由调用方后续
    /// 推送幂等合并；镜像未覆盖到时，此写入保证跨fade 交叉点元数据即刻正确）。
    /// 与原值一致时不替换，避免多余的 MediaItem 替换事件。
    private void reApplyHeldSessionTagMetadata() {
        Map<?, ?> tagMap = heldSessionTagMetadata;
        heldSessionTagMetadata = null;
        if (tagMap == null || player == null) return;
        // v69：shadow 激活时 songKey 跟着按住的 tag 一起生效（放在下面幂等 early-return 之前）。
        taggedSongKey = extractSongKey(tagMap);
        try {
            androidx.media3.common.MediaItem cur = player.getCurrentMediaItem();
            if (cur == null) return;
            MediaMetadata m = cur.mediaMetadata;
            String curTitle = m.title != null ? m.title.toString() : null;
            String curArtist = m.artist != null ? m.artist.toString() : null;
            String title = (String)tagMap.get("title");
            String artist = (String)tagMap.get("artist");
            if (equalsOrBothNull(curTitle, title) && equalsOrBothNull(curArtist, artist)) return;
            MediaMetadata.Builder metadata = m.buildUpon();
            applyTagMetadataFields(metadata, tagMap);
            androidx.media3.common.MediaItem updated =
                    cur.buildUpon().setMediaMetadata(metadata.build()).build();
            player.replaceMediaItem(player.getCurrentMediaItemIndex(), updated);
        } catch (Exception e) {
            Log.w("AudioFocusFork", "reApplyHeldSessionTagMetadata failed: " + e);
        }
    }

    private MediaSource[] getAudioSourcesArray(final Object json) {
        List<MediaSource> mediaSources = getAudioSources(json);
        MediaSource[] mediaSourcesArray = new MediaSource[mediaSources.size()];
        mediaSources.toArray(mediaSourcesArray);
        return mediaSourcesArray;
    }

    private List<MediaSource> getAudioSources(final Object json) {
        if (!(json instanceof List)) throw new RuntimeException("List expected: " + json);
        List<?> audioSources = (List<?>)json;
        List<MediaSource> mediaSources = new ArrayList<MediaSource>();
        for (int i = 0 ; i < audioSources.size(); i++) {
            mediaSources.add(getAudioSource(audioSources.get(i)));
        }
        return mediaSources;
    }

    private AudioEffect decodeAudioEffect(final Object json, int audioSessionId) {
        Map<?, ?> map = (Map<?, ?>)json;
        String type = (String)map.get("type");
        switch (type) {
        case "AndroidLoudnessEnhancer":
            if (Build.VERSION.SDK_INT < 19)
                throw new RuntimeException("AndroidLoudnessEnhancer requires minSdkVersion >= 19");
            int targetGain = (int)Math.round((((Double)map.get("targetGain")) * 100.0)); // target gain needs to be provided in milliBel, the user provides the value in deciBel
            LoudnessEnhancer loudnessEnhancer = new LoudnessEnhancer(audioSessionId);
            loudnessEnhancer.setTargetGain(targetGain);
            return loudnessEnhancer;
        case "AndroidEqualizer":
            Equalizer equalizer = new Equalizer(0, audioSessionId);
            return equalizer;
        default:
            throw new IllegalArgumentException("Unknown AudioEffect type: " + map.get("type"));
        }
    }

    private void clearAudioEffects() {
        for (Iterator<AudioEffect> it = audioEffects.iterator(); it.hasNext();) {
            AudioEffect audioEffect = it.next();
            audioEffect.release();
            it.remove();
        }
        audioEffectsMap.clear();
    }

    private DataSource.Factory buildDataSourceFactory(Map<?, ?> headers) {
        final Map<String, String> stringHeaders = castToStringMap(headers);
        String userAgent = null;
        if (stringHeaders != null) {
            userAgent = stringHeaders.remove("User-Agent");
            if (userAgent == null) {
                userAgent = stringHeaders.remove("user-agent");
            }
        }
        if (userAgent == null) {
            userAgent = Util.getUserAgent(context, "just_audio");
        }
        DefaultHttpDataSource.Factory httpDataSourceFactory = new DefaultHttpDataSource.Factory()
            .setUserAgent(userAgent)
            .setAllowCrossProtocolRedirects(true)
            .setTransferListener(transferListener);
        if (stringHeaders != null && stringHeaders.size() > 0) {
            httpDataSourceFactory.setDefaultRequestProperties(stringHeaders);
        }
        return new DefaultDataSource.Factory(context, httpDataSourceFactory);
    }

    private void load(final List<MediaSource> mediaSources, ShuffleOrder shuffleOrder, final long initialPosition, final Integer initialIndex, final Result result) {
        cancelVolumeRamp();
        currentIndex = initialIndex != null ? initialIndex : 0;
        transferredBytes = 0;  // 换歌重置传输统计（歌曲信息页实时码率）
        // ExoPlayer.stop() 在部分 Android/厂商实现中会清掉 playWhenReady。
        // 换源发生在自动续播时，Dart 层仍保持 playing=true；如果不保存这
        // 个播放意图，新源会进入 READY 但停在 pwr=false，进度看似继续而无声。
        final boolean shouldPlayWhenReady = player.getPlayWhenReady();
        // MD3Music fork（issue #254）：换源前是否处于 IDLE——用于识别「被外部
        // 控制器 stop() 拆成 IDLE」的畸形态（详见下方恢复分支）。
        final boolean wasIdleBeforeLoad =
                player.getPlaybackState() == Player.STATE_IDLE;
        switch (processingState) {
        case idle:
            break;
        case loading:
            abortExistingConnection(false);
            player.stop();
            break;
        default:
            player.stop();
            break;
        }
        prepareResult = result;
        updatePosition();
        processingState = ProcessingState.loading;
        errorCode = null;
        errorMessage = null;
        enqueuePlaybackEvent();
        int windowIndex = initialIndex != null ? initialIndex : 0;
        player.setMediaSources(mediaSources, windowIndex, initialPosition);
        player.setShuffleOrder(shuffleOrder);
        player.prepare();
        if (shouldPlayWhenReady) {
            // prepare 后恢复，避免被 setMediaSources/stop 的内部状态覆盖。
            player.setPlayWhenReady(true);
        } else if (wasIdleBeforeLoad && everPlayed && !silentSession) {
            // MD3Music fork（issue #254 · 死锁自愈）：换源前播放器处于 IDLE 且本实例
            // 播过——说明它不是「从未播放的新实例」，而是被外部控制器 stop() 拆成了
            // IDLE（桌面小部件 KEYCODE_MEDIA_STOP / MediaSessionCompat.onStop）。
            // 此时 shouldPlayWhenReady 取到 false 并不代表用户想暂停，而是 stop()
            // 抹掉了播放意图；若不恢复，新源会停在 BUFFERING 且 pwr 永远 false
            // （requestAudioFocus 不再发生），形成「UI 在走、系统无声、resume 全失效」
            // 的死锁。Dart 之所以在 stop 之后仍继续调 load，正是因为它认为在播。
            Log.i("AudioFocusFork", "load(): 换源前处于 IDLE（曾被外部 stop）"
                    + " → 恢复播放意图 (issue #254)");
            player.setPlayWhenReady(true);
        }
    }

    private void ensurePlayerInitialized() {
        if (player == null) {
            // MD3Music fork: 硬解能力探测需要 AudioManager，在此注入 application context
            // （Kotlin 插件注册时也会注入一次，两处幂等）。
            AudioOffloadCapabilities.attachContext(context);
            // MD3Music fork: 子类化 DefaultRenderersFactory 并 override buildAudioSink()，
            // 注入 USB 独占输出拦截层（UsbAudioSinkController.wrap）。
            // 包装器始终存在（未开启独占时完全透传），因此运行时开关无需重建 ExoPlayer。
            // 注意：本机 Media3 为 1.4.1，buildAudioSink 签名只有 3 个参数（无 enableOffload）。
            var drf = new DefaultRenderersFactory(context) {
                @Override
                public AudioSink buildAudioSink(
                        Context ctx, boolean enableFloatOutput, boolean enableAudioTrackPlaybackParams) {
                    // MD3Music fork: 自建 DefaultAudioSink（参数与 super.buildAudioSink 逐项一致，
                    // 见 DefaultRenderersFactory:640-646），仅追加蝰蛇母带处理链。
                    // float 输出在本 fork 恒为关闭（drf.setEnableAudioFloatOutput(false)），
                    // 处理链输入恒为 16bit PCM；链位于 silence-skip/sonic 之前。
                    // MD3Music fork（AutoMix EQ）：每播放器独立的三频段过渡 EQ，
                    // 创建后补发 Dart 侧可能先到的目标增益。
                    AutoMixEqProcessor automixEq = new AutoMixEqProcessor();
                    automixEq.setTarget(
                            pendingAutomixEqDb[0],
                            pendingAutomixEqDb[1],
                            pendingAutomixEqDb[2]);
                    automixEqProcessor = automixEq;
                    // MD3Music fork（无缝衔接·跳过首尾静音）：在 AutoMix EQ 后、
                    // 交给声卡前拿最终 PCM 判静音；关闭时零拷贝旁路。
                    EdgeSilenceAudioProcessor edgeSilence = new EdgeSilenceAudioProcessor();
                    edgeSilenceProcessors.add(edgeSilence);
                    edgeSilence.setEnabled(pendingEdgeSilenceSkipEnabled);
                    edgeSilence.setTransitionSkipListener(
                            AudioPlayer.this::onEdgeSilenceSkipped);
                    AudioSink defaultSink = new DefaultAudioSink.Builder(ctx)
                            .setEnableFloatOutput(enableFloatOutput)
                            .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                            // MD3Music fork: 抗卡顿档加深 PCM 缓冲（默认 250~750ms 在后台
                            // 高负载下余量不够），「Direct PCM + 低延迟」档仍用 Media3 默认值。
                            // 见 AdaptiveAudioTrackBufferSizeProvider 的取舍说明。
                            .setAudioTrackBufferSizeProvider(
                                    new AdaptiveAudioTrackBufferSizeProvider())
                            .setAudioProcessorChain(
                                    new DefaultAudioSink.DefaultAudioProcessorChain(
                                            // MD3Music fork: 端侧人声/伴奏分离放在链首。
                                            // 分离结果再进蝰蛇母带，音效作用于「伴奏」而不是原曲；
                                            // 未启用时逐字节透传，不影响 USB 独占的 bit-perfect。
                                            new StemSeparateProcessor(),
                                            new ViperMasterProcessor(),
                                            // MD3Music fork（AutoMix EQ）：作用于前述
                                            // 处理链之后的 16bit PCM。
                                            automixEq,
                                            // MD3Music fork（无缝衔接）：只剪每首歌首尾静音。
                                            edgeSilence))
                            // MD3Music fork: 硬件解码播放（offload）能力收窄 + 实际状态回报。
                            // provider 只用「设备能力探测快照 + 机型黑名单」收窄，不随开关变化
                            // （否则改开关后要等一次渲染器 enable 才生效，表现为开关没反应）；
                            // listener 把 AudioTrack 是否真的 offload、是否进入休眠调度
                            // 收敛成状态，供设置页「硬件解码播放」页展示。
                            .setAudioOffloadSupportProvider(
                                    AudioOffloadController.policyProvider(ctx))
                            .setExperimentalAudioOffloadListener(
                                    AudioOffloadController.listener())
                            .build();
                    // MD3Music fork: 系统 Direct PCM 档的拦截层。必须放在
                    // UsbAudioSinkController.wrap 之内（即更靠近 delegate），因为
                    // DirectPcmSink.configure 记录的格式应是 delegate 实际收到的格式；
                    // 且 DirectPcmController 需要 AudioManager 才能探测原生输出率。
                    DirectPcmController.attachContext(ctx);
                    // MD3Music fork（音量均衡）：增益装饰器由本实例持有，逐播放器独立。
                    // 起播前的设定用 rampMs=0 立即生效（避免头几十毫秒偏轻/偏响）。
                    NormalizationGainAudioSink normSink = NormalizationGainAudioSink.wrap(
                            UsbAudioSinkController.wrapUsbOnly(defaultSink, ctx));
                    normSink.setNormalizationGainDb(pendingNormalizationGainDb, 0);
                    Double nextGainDb = pendingNextNormalizationGainDb;
                    if (nextGainDb != null) normSink.setNextNormalizationGainDb(nextGainDb);
                    normalizationSink = normSink;
                    DirectPcmSink directPcmSink = new DirectPcmSink(normSink);
                    // ExoPlayer 的 gapless 换曲不 flush sink，只通知 handleDiscontinuity。
                    // 把该时机交给静音处理器，才能在上一首末尾完成收尾而不剪曲中停顿。
                    directPcmSink.setOnDiscontinuity(() -> {
                        // 先让归一化装饰器在边界切到预约增益，下一首首个 buffer
                        // 进入处理链时即已缩放；静音处理器的收尾紧随其后。
                        normSink.onTrackBoundary();
                        edgeSilence.onTrackBoundary();
                    });
                    return directPcmSink;
                }

                /** 供扩展渲染器（libflac，P0-5）复用同一 USB 拦截 sink 构建逻辑。 */
                public AudioSink buildUsbAudioSinkForExtension() {
                    return buildAudioSink(context, false, false);
                }
            };
            // MD3Music fork: float 输出曾用于让 24/32bit 高规格音频走高解析，
            // 但实测部分设备 stereo float 播放异常（速度加快/音高变高）。
            // 结论：统一关闭 float 输出，由 ExoPlayer 默认把 24/32bit 整数 PCM 降为 16bit
            // （ToInt16PcmAudioProcessor），任何设备都能正确播放。
            drf.setEnableAudioFloatOutput(false);
            RenderersFactory renderersFactory = (eventHandler, videoListener, audioListener, textOutput, metadataOutput) -> {
                Renderer[] defaultRenderers = drf.createRenderers(
                        eventHandler, videoListener, audioListener, textOutput, metadataOutput);
                // MD3Music fork: P0-5 —— 追加 libflac 扩展渲染器（输入缓冲可增长，无 64KB 上限），
                // 仅当 c2 解码器标记「超出能力」（FLAC 且 maxInputSize>65536，见
                // MediaCodecAudioRenderer.supportsFormatInternal）时被 TrackSelector 选中；
                // 其余格式仍优先走 MediaCodec（数组序在前 + 能力更高）。
                boolean flacExtensionAvailable = FlacLibrary.isAvailable();
                if (flacExtensionAvailable) {
                    android.util.Log.i("UsbDiag", "flac extension renderer enabled");
                }
                // MD3Music fork: 追加 libalac 扩展渲染器（Apple 无损 m4a）。
                // Android 平台与 media3 1.x 都不提供 ALAC 解码器，设备 MediaCodec 也没有
                // audio/alac 条目 —— 不加这个渲染器，ALAC 的 m4a 会「能解析出轨道但静默无声」
                // （issue #249）。
                //
                // **必须排在 MediaCodec 之前**（与 flac 相反）：TrackSelector 在多个渲染器
                // 同报 FORMAT_HANDLED 时取数组序靠前的；而 MediaCodecAudioRenderer 对
                // audio/alac 会「声称支持但初始化失败」（实测 logcat：
                // `code=4003 MediaCodecAudioRenderer error, format=audio/alac,
                // format_supported=YES`）。FLAC 不需要抢占，是因为超出缓冲的 FLAC 会被
                // MediaCodec 判为不支持、自然落到扩展渲染器上。
                // AlacAudioRenderer.supportsFormatInternal 只认 audio/alac，其余格式一律
                // 返回 UNSUPPORTED_TYPE，因此前置不会影响任何其它格式的选择。
                boolean alacExtensionAvailable = AlacLibrary.isAvailable();
                if (alacExtensionAvailable) {
                    android.util.Log.i("UsbDiag", "alac extension renderer enabled (前置)");
                }
                int extra = 1
                        + (flacExtensionAvailable ? 1 : 0)
                        + (alacExtensionAvailable ? 1 : 0);
                Renderer[] allRenderers = new Renderer[defaultRenderers.length + extra];
                int cursor = 0;
                if (alacExtensionAvailable) {
                    allRenderers[cursor++] = new AlacAudioRenderer(
                            eventHandler,
                            audioListener,
                            drf.buildUsbAudioSinkForExtension());
                }
                System.arraycopy(defaultRenderers, 0, allRenderers, cursor, defaultRenderers.length);
                cursor += defaultRenderers.length;
                allRenderers[cursor++] = new ObserverRenderer();
                if (flacExtensionAvailable) {
                    allRenderers[cursor++] = new LibflacAudioRenderer(
                            eventHandler,
                            audioListener,
                            drf.buildUsbAudioSinkForExtension());
                }
                return allRenderers;
            };
            ExoPlayer.Builder builder = new ExoPlayer.Builder(context, renderersFactory);
            builder.setUseLazyPreparation(useLazyPreparation);
            // MD3Music fork: 启用拔耳机（有线拔出 / 蓝牙断开）自动暂停。
            // 默认 handleAudioBecomingNoisy=false，不会注册 ACTION_AUDIO_BECOMING_NOISY
            // 广播接收器 → ExoPlayer 收不到 becomingNoisy 事件，拔耳机无法暂停。
            // 这里在构建期统一开启，主/辅（交叉淡化）播放器均生效。
            builder.setHandleAudioBecomingNoisy(true);
            if (loadControl != null) {
                builder.setLoadControl(loadControl);
            }
            if (livePlaybackSpeedControl != null) {
                builder.setLivePlaybackSpeedControl(livePlaybackSpeedControl);
            }
            player = builder.build();
            // MD3Music fork: 渲染器停喂自愈 —— USB 独占下渲染循环一旦停喂（实测
            // hbCount 冻结且无错误抛出），USB 队列持续空转无声。从 sink 侧唯一能
            // 唤醒渲染器的手段是 seek（onPositionReset → 重新预滚）。seek 必须经
            // 主线程分发（ExoPlayer 线程约定）；STATE_READY 门禁避免在切歌/结束
            // 过渡期误触发。控制器侧已有 2.5s 阈值 + 8s 冷却 + 3 次上限。
            UsbAudioSinkController.setStallRecoveryListener(() -> {
                Handler main = new Handler(Looper.getMainLooper());
                main.post(() -> {
                    ExoPlayer p = player;
                    if (p == null || p.getPlaybackState() != Player.STATE_READY) return;
                    try {
                        p.seekTo(Math.max(0, p.getCurrentPosition()));
                    } catch (RuntimeException e) {
                        android.util.Log.w("UsbAudioSinkCtrl", "stall recovery seek failed: " + e);
                    }
                });
            }, AudioPlayer.this);
            // MD3Music fork: 固定 audioSessionId，使 Media3 MediaSession 与 AudioTrack
            // 关联。系统（小米等）按「AudioTrack 的 audioSessionId 是否与 MediaSession
            // 关联」判定播放器可识别性（hasUid）：未关联时独占型中断（如 B 站视频
            // GAIN）会对本播放器强制 interruptMusicPlayback 直接暂停，忽略开关与
            // 三模式均无法阻止。固定 id 须在 AudioTrack 创建前设置（此时尚未播放），
            // MediaSession（下方创建）自动同步该 id 到系统。
            try {
                AudioManager am = (AudioManager) context.getSystemService(Context.AUDIO_SERVICE);
                if (am != null && android.os.Build.VERSION.SDK_INT >= 21) {
                    // MD3Music fork（伴唱）：Dart 侧已指定共享 session id 时优先采用，
                    // 让伴唱轨挂到主播放器的 MediaSession 上（hasUid=true）。
                    Integer fixed = sharedAudioSessionId;
                    player.setAudioSessionId(
                            fixed != null && fixed != 0 ? fixed : am.generateAudioSessionId());
                }
            } catch (Exception e) {
                android.util.Log.w("AudioFocusFork", "setAudioSessionId failed: " + e);
            }
            player.setTrackSelectionParameters(
                player.getTrackSelectionParameters()
                    .buildUpon()
                    // MD3Music fork: 硬解偏好由进程级开关翻译而来（默认 DISABLED，
                    // 与改动前行为一致）；开关变化经 setGlobalAudioOffloadEnabled 下发。
                    .setAudioOffloadPreferences(buildOffloadPrefs())
                    .build()
            );
            setAudioSessionId(player.getAudioSessionId());
            player.addListener(this);
            // MD3Music fork（阶段6·收敛单一会话）：登记本实例，供跨实例释放非活跃会话
            registerPlayer(this);
            // MD3Music fork: 创建 Media3 MediaSession 关联 ExoPlayer。
            // 小米等系统按「播放器是否关联 MediaSession」判定是否自动 duck
            // （hasUid=false → 系统绕过 app 直接 VolumeShaper duck，三模式收不到事件）。
            // 关联后系统识别播放器、不自动 duck，焦点事件正常进入 AudioFocusManager。
            // 焦点仍由 ExoPlayer 的 AudioFocusManager 管理（handleAudioFocus=true），
            // MediaSession 仅作关联标识（不请求焦点、不绑定通知栏）。
            // MD3Music fork（方向1）：createMediaSession=false（headless 播放器）或进程级
            // 媒体会话开关关闭时，整体跳过建会话，使系统只暴露前台 UI 播放器的一个媒体会话，
            // 杜绝跨引擎播放/暂停不同步。
            // MD3Music fork（伴唱·静默会话）：伴唱轨不建自己的 MediaSession（它改为共享
            // 活动播放器的 audio session id，靠对方的会话拿到 hasUid），否则媒体栈里会
            // 多出第二个会话、通知栏可能跳到伴奏。
            if (createMediaSession && sMediaSessionEnabled && !silentSession) {
                buildAndHostMediaSession();
            }
        }
    }

    /// MD3Music fork（方向1）：构建并接线媒体3会话（ID / sessionActivity / 自定义命令 callback），
    /// 归入 host 服务，并把本实例设为活跃播放器。仅在 createMediaSession==true 时由
    /// ensurePlayerInitialized 调用；headless 播放器不建会话，保持 mediaSession=null。
    private void buildAndHostMediaSession() {
        MediaSession.Builder sessionBuilder = new MediaSession.Builder(context, player);
            // MD3Music fork（阶段6修复）：点击媒体3 now-playing 通知卡片回到 App。
            // 用 App 的 launch intent 作为 sessionActivity，使通知 contentIntent 有效。
            try {
                android.content.Intent launch =
                        context.getPackageManager().getLaunchIntentForPackage(context.getPackageName());
                if (launch != null) {
                    // MD3Music fork v21（车机卡片）：媒体卡片/通知点击走这里——携带深链
                    // 标记，由 MainActivity 在投屏虚拟屏上识别并直达全屏歌词（手机主屏
                    // 维持旧行为）。
                    launch.putExtra("md3_open_lyric_fullscreen", true);
                    android.app.PendingIntent activityIntent = android.app.PendingIntent.getActivity(
                            context, 0, launch,
                            android.app.PendingIntent.FLAG_UPDATE_CURRENT
                                    | android.app.PendingIntent.FLAG_IMMUTABLE);
                    sessionBuilder.setSessionActivity(activityIntent);
                }
            } catch (Exception e) {
                Log.w("AudioFocusFork", "setSessionActivity failed: " + e);
            }
            // MD3Music fork: 用唯一会话 ID，避免默认空串被 SESSION_ID_TO_SESSION_MAP 判重冲突
            sessionBuilder.setId(sessionId);
            // MD3Music fork: 处理媒体3自定义命令（阶段4，自研交互迁往媒体3）。
            // 通知栏自定义按钮（桌面歌词/收藏）经 onCustomCommand 到达，转发给 App 处理。
            sessionBuilder.setCallback(activeSessionCallback = new MediaSession.Callback() {
                @Override
                public MediaSession.ConnectionResult onConnect(
                        MediaSession session, MediaSession.ControllerInfo controller) {
                    // MD3Music fork: 让自定义命令（桌面歌词/收藏）对所有 controller 可用，
                    // 否则内部媒体通知 controller 的 customLayout 会把它们过滤成禁用/移除，
                    // 通知栏自定义按钮无法渲染（阶段4）。
                    // MD3Music fork v48：Builder() 起底是空集——上面三个 add 会把默认全量
                    // 授权替换成仅 3 条，导致 legacy 控制器（vivo 原子随身听等）的
                    // setRating / PLAY_MODE 自定义命令在 MediaSessionLegacyStub 的
                    // isSessionCommandAvailable 门被静默丢弃（真机实证：岛按钮不灰但点了
                    // 无反应）。这里显式补两条岛链路必需命令：
                    // - COMMAND_CODE_SESSION_SET_RATING：岛心形收藏（HeartRating）；
                    // - VMM_ACTION_PLAY_MODE：岛循环模式切换（1=列表/2=单曲/3=随机）。
                    MediaSession.ConnectionResult.AcceptedResultBuilder builder =
                            new MediaSession.ConnectionResult.AcceptedResultBuilder(session);
                    androidx.media3.session.SessionCommands.Builder cmdBuilder =
                            new androidx.media3.session.SessionCommands.Builder();
                    cmdBuilder.add(CMD_TOGGLE_DESKTOP_LYRIC);
                    cmdBuilder.add(CMD_TOGGLE_FAVORITE);
                    cmdBuilder.add(CMD_TOGGLE_TRANSLATION);
                    cmdBuilder.add(androidx.media3.session.SessionCommand
                            .COMMAND_CODE_SESSION_SET_RATING);
                    cmdBuilder.add(new androidx.media3.session.SessionCommand(
                            VMM_ACTION_PLAY_MODE, new android.os.Bundle()));
                    builder.setAvailableSessionCommands(cmdBuilder.build());
                    return builder.build();
                }
                // MD3Music fork（阶段6·修复媒体卡片上一首/下一首）：
                // App 队列为自维护（不走 media3 时间线），原生 seekToNext/seekToPrevious
                // 直接驱动 ExoPlayer 时间线会与 App 队列脱节（上一首变成「从头重播」当前曲）。
                // 这里拦截原生 PREVIOUS/NEXT 命令，转发给 App 的上一首/下一首逻辑，
                // 并返回 RESULT_INFO_SKIPPED 阻止 media3 默认 seek（info 级非 error，SystemUI 静默）。
                @Override
                public @SessionResult.Code int onPlayerCommandRequest(
                        MediaSession session, MediaSession.ControllerInfo controller,
                        @Player.Command int playerCommand) {
                    final CustomActionListener listener = sCustomActionListener;
                    Log.i("AudioFocusFork", "onPlayerCommandRequest command=" + playerCommand
                            + " playWhenReady=" + player.getPlayWhenReady()
                            + " listener=" + (listener != null));
                    if (listener == null) {
                        // 默认实现即返回 RESULT_SUCCESS，此处直接返回等价
                        return SessionResult.RESULT_SUCCESS;
                    }
                    switch (playerCommand) {
                        case Player.COMMAND_PLAY_PAUSE:
                            // 系统通知/媒体键/锁屏/蓝牙的播放暂停：先把明确意图送回
                            // PlayerProvider（暂停会取消旧请求；恢复走 resume() 重建
                            // 播放请求，满足 Issue #190），并**阻止 Media3 在 Dart 决策
                            // 前直接执行默认 play/pause**（返回非 RESULT_SUCCESS 的
                            // info 级结果，media3 的 queueSessionTaskWithPlayerCommand
                            // / dispatchSessionTaskWithPlayerCommand 在非 SUCCESS 时
                            // 不跑默认任务，SystemUI 不把它当错误）。
                            // 原因（暂停淡入淡出）：
                            // - PLAY：暂停收尾已把原生音量还原为满值，Media3 原生
                            //   play 会先满音量出声，Dart resume() 随后才 setVolume(0.01)
                            //   淡入，听感是「恢复播放没有淡入」；
                            // - PAUSE：Media3 原生 pause 立即生效，Dart pause() 的 500ms
                            //   淡出循环作用在已暂停的播放器上，听感是「暂停没有淡出」。
                            // 播放/暂停时机（含淡入淡出）统一由 Dart PlayerProvider 控制。
                            if (player.getPlayWhenReady()) {
                                Log.i("AudioFocusFork", "onPlayerCommandRequest PAUSE -> App intent, defer native pause");
                                listener.onPause();
                            } else {
                                Log.i("AudioFocusFork", "onPlayerCommandRequest PLAY -> App intent, defer native play");
                                listener.onPlay();
                            }
                            return SessionResult.RESULT_INFO_SKIPPED;
                        case Player.COMMAND_SEEK_TO_NEXT:
                        case Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM:
                            Log.i("AudioFocusFork", "onPlayerCommandRequest SEEK_TO_NEXT -> App next");
                            listener.onNext();
                            return SessionResult.RESULT_INFO_SKIPPED;
                        case Player.COMMAND_SEEK_TO_PREVIOUS:
                        case Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM:
                            Log.i("AudioFocusFork", "onPlayerCommandRequest SEEK_TO_PREVIOUS -> App previous");
                            listener.onPrevious();
                            return SessionResult.RESULT_INFO_SKIPPED;
                        default:
                            // 默认实现即返回 RESULT_SUCCESS，此处直接返回等价
                            return SessionResult.RESULT_SUCCESS;
                    }
                }
                @Override
                public ListenableFuture<SessionResult> onCustomCommand(
                        MediaSession session, final MediaSession.ControllerInfo controller,
                        SessionCommand customCommand, android.os.Bundle args) {
                    final CustomActionListener listener = sCustomActionListener;
                    if (customCommand != null && listener != null) {
                        String action = customCommand.customAction;
                        if (CMD_TOGGLE_DESKTOP_LYRIC.customAction.equals(action)) {
                            listener.onToggleDesktopLyric();
                        } else if (CMD_TOGGLE_FAVORITE.customAction.equals(action)) {
                            listener.onToggleFavorite();
                        } else if (VMM_ACTION_PLAY_MODE.equals(action)) {
                            // MD3Music fork v45：原子随身听循环模式切换。
                            // v48：协议 extras 用 Long 装 LOOP_MODE——getInt 读 Long 拿 0，
                            // 按 Number 取值容忍两种类型。
                            android.os.Bundle modeArgs = args != null ? args : new android.os.Bundle();
                            Object modeRaw = modeArgs.get(VMM_KEY_LOOP_MODE);
                            int mode = modeRaw instanceof Number
                                    ? ((Number) modeRaw).intValue() : 1;
                            listener.onPlayMode(mode);
                        }
                    }
                    return Futures.immediateFuture(new SessionResult(SessionResult.RESULT_SUCCESS));
                }

                // MD3Music fork v45：原子随身听心形收藏——岛经 setRating 发
                // HeartRating，转发 App 自有收藏切换（此前未覆写 → 岛报
                // ERROR_NOT_SUPPORTED，心形点击无反应）。HeartRating 是
                // androidx.media3.common 的顶级类（非 Rating 嵌套类）。
                // v50 修复"只能收藏不能取消"：旧条件 isHeart()==true 才转发，
                // 岛发的取消（heart=false）被静默丢弃。岛发的是目标态，App 侧
                // 是 toggle——与 Dart 推送的当前镜像（sVivoFavHeart）不一致才
                // 切一次，一致则 no-op（岛状态过期时防误切）；镜像未知(null)
                // 时尽力切换。
                @Override
                public ListenableFuture<SessionResult> onSetRating(
                        MediaSession session, MediaSession.ControllerInfo controller,
                        String mediaId, androidx.media3.common.Rating rating) {
                    final CustomActionListener listener = sCustomActionListener;
                    if (listener != null
                            && rating instanceof androidx.media3.common.HeartRating) {
                        androidx.media3.common.HeartRating heart =
                                (androidx.media3.common.HeartRating) rating;
                        // MD3Music fork v64：岛发的是"目标态"（红心=true，取消=false）。
                        // 未评级（isRated=false）不携带任何意图 → 直接忽略，避免误取消。
                        if (!heart.isRated()) {
                            return Futures.immediateFuture(
                                    new SessionResult(SessionResult.RESULT_SUCCESS));
                        }
                        boolean want = heart.isHeart();
                        Boolean current = sVivoFavHeart;
                        // 镜像未知(null) → 按目标态直接设置；已知且一致 → no-op
                        // （岛侧镜像过期时的保护，避免 toggle 语义误切）。
                        if (current == null || current.booleanValue() != want) {
                            listener.onSetFavorite(want);
                        }
                    }
                    return Futures.immediateFuture(new SessionResult(SessionResult.RESULT_SUCCESS));
                }
            });
            mediaSession = sessionBuilder.build();
            // MediaSession 可由交叉淡化预加载创建，不在构造时抢占活跃播放器或归入 host。
            // 只有 play() 才确定活跃会话；保留延迟到达的自定义按钮状态。
            applyPendingSessionCustomActions();
    }

    // MD3Music fork: 关联系统的 MediaSession（见 ensurePlayerInitialized）
    private MediaSession mediaSession;

    // MD3Music fork（方向1）：是否创建媒体3会话。后台 headless 引擎播放器为 false → 不建会话
    private final boolean createMediaSession;

    // MD3Music fork（方向1）：进程级「媒体3会话总开关」。headless 引擎创建时由原生置 false，
    // 前台 UI 引擎置 true；配合 createMediaSession 双条件，确保系统只暴露前台 UI 播放器的一个会话。
    private static volatile boolean sMediaSessionEnabled = true;

    // MD3Music fork（伴唱·静默会话）：本播放器是否为「背景伴唱」角色。
    //
    // 伴唱播放器（伴奏轨）与主播放器**同时出声**，但它不应出现在系统媒体会话里：
    // play() 的 syncSingleSessionToHost 会把本实例的会话设为唯一 host 会话并
    // release 其它会话 —— 若伴唱播放器走这条路径，通知栏/媒体卡片会切成伴奏，
    // 锁屏与桌面歌词也跟着跳到伴奏轨。
    //
    // 置 true 后：play() 不改写 sActivePlayer、不收敛会话归属、不构建 MediaSession，
    // 系统侧始终只有主播放器那一个会话（与原曲一致）。
    private boolean silentSession = false;

    /// MD3Music fork（伴唱·共享 audioSessionId）：本播放器应使用的固定 session id。
    /// null = 自行生成。伴唱轨由 Dart 侧传入主播放器的 session id，使其 AudioTrack
    /// 与主播放器的 MediaSession 关联（hasUid 判定），避免系统在原曲出声时
    /// 把这条「没有 MediaSession」的伴奏 AudioTrack 自动 duck 到无声。
    private volatile Integer sharedAudioSessionId;

    /// MD3Music fork（伴唱·静默会话）：切换本播放器的静默会话角色。
    /// 由 Dart 侧 setSilentSession 下发；播放器未就绪时 Dart 侧会缓存并补发。
    public void setSilentSession(boolean silent) {
        this.silentSession = silent;
        android.util.Log.i("AudioFocusFork", "setSilentSession=" + silent
                + " sessionId=" + sessionId);
    }

    /// MD3Music fork（伴唱·共享 audioSessionId）：指定本播放器使用的 session id。
    ///
    /// 必须在 AudioTrack 创建前（load/prepare 前）下发；播放器尚未初始化时只记字段，
    /// 由 ensurePlayerInitialized 在创建 ExoPlayer 时采用。已初始化但还没开始播放时
    /// 也允许直接设置（ExoPlayer 会在下一次 sink configure 生效）。
    public void setSharedAudioSessionId(Integer sessionId) {
        this.sharedAudioSessionId = sessionId;
        android.util.Log.i("AudioFocusFork", "setSharedAudioSessionId=" + sessionId
                + " playerReady=" + (player != null));
        if (player != null && sessionId != null && sessionId != 0) {
            try {
                player.setAudioSessionId(sessionId);
            } catch (Exception e) {
                android.util.Log.w("AudioFocusFork", "shareAudioSessionId apply failed: " + e);
            }
        }
    }

    /// 由 App 设置：headless 引擎传 false（禁用媒体会话），前台 UI 引擎传 true。
    public static void setMediaSessionEnabled(boolean enabled) {
        sMediaSessionEnabled = enabled;
    }

    // ==== MD3Music fork: 硬件解码播放（audio offload）总开关 ====
    //
    // 为什么是「进程级静态开关 + 广播」而不是 per-player 通道方法：
    // 1) 与本 fork 既有做法一致（setMediaSessionEnabled / NormalizationGainAudioSink
    //    .setGlobalGainDb 都是静态广播），不污染 just_audio 上游 Dart API；
    // 2) 主播放器、交叉淡化辅播放器、以及 headless 引擎的播放器都能被一次调用覆盖；
    // 3) 新创建的播放器在 ensurePlayerInitialized 里按同一静态标志初始化，不存在漏配。
    //
    // 只改 TrackSelectionParameters 即可让 Media3 重选轨并重建 AudioTrack
    // （TrackSelectorResult.isEquivalent 会比较 rendererConfigurations，其中含
    // offloadModePreferred），因此**不需要重建播放器**。代价是一次极短的 sink 重配断音，
    // 所以 Dart 侧把「恢复硬解」安排在换源点生效。

    /// 由 App（Kotlin 插件）下发：是否请求硬解。返回最新状态快照。
    public static Map<String, Object> setGlobalAudioOffloadEnabled(boolean enabled) {
        AudioOffloadController.setEffective(enabled);
        AudioPlayer[] snapshot;
        synchronized (sPlayers) {
            snapshot = sPlayers.toArray(new AudioPlayer[0]);
        }
        for (AudioPlayer p : snapshot) {
            try {
                p.applyAudioOffloadPreferences();
            } catch (Throwable t) {
                Log.w(TAG, "apply offload to player failed: " + t);
            }
        }
        return AudioOffloadController.status();
    }

    /// 把当前静态开关翻译成 TrackSelectionParameters 下发（幂等；值未变时 Media3 内部短路）。
    private void applyAudioOffloadPreferences() {
        if (player == null) {
            // 播放器尚未初始化：ensurePlayerInitialized 会按同一静态标志补发。
            return;
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            applyAudioOffloadPreferencesOnMain();
        } else {
            handler.post(this::applyAudioOffloadPreferencesOnMain);
        }
    }

    private void applyAudioOffloadPreferencesOnMain() {
        final ExoPlayer p = player;
        if (p == null) return;
        try {
            p.setTrackSelectionParameters(
                    p.getTrackSelectionParameters()
                            .buildUpon()
                            .setAudioOffloadPreferences(buildOffloadPrefs())
                            .build());
        } catch (Throwable t) {
            Log.w(TAG, "applyAudioOffloadPreferences failed: " + t);
        }
    }

    /**
     * 构造当前的 offload 偏好。
     *
     * <p>关闭态一律 DISABLED（即便构造期参数误传了 ENABLED，也以本开关为准，
     * 避免「开关关了却仍在硬解」的悖论）。
     *
     * <p>开启态：mode=ENABLED，两个约束都取 false，理由：
     * <ul>
     *   <li>{@code isGaplessSupportRequired=false}：本 App 全走「单源 + 换源切歌」，
     *       不做 gapless 播放列表；设为 true 会让 API 29–32 上绝大多数带 encoder delay
     *       的 MP3 永久失去 offload（DefaultTrackSelector#rendererSupportsOffload）；</li>
     *   <li>{@code isSpeedChangeSupportRequired=false}：该字段是**约束**而非能力开关，
     *       设 true 会在多数设备把 offload 直接关死（社区 issue #1110）；变速保护由
     *       Dart 侧「倍速≠1.0 即让路」承担。</li>
     * </ul>
     */
    private AudioOffloadPreferences buildOffloadPrefs() {
        final boolean on = AudioOffloadController.isEffective();
        return new AudioOffloadPreferences.Builder()
                .setIsGaplessSupportRequired(false)
                .setIsSpeedChangeSupportRequired(false)
                .setAudioOffloadMode(on
                        ? AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_ENABLED
                        : AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_DISABLED)
                .build();
    }

    // MD3Music fork: 媒体3会话唯一 ID（构造时生成）与全局递增计数器（避免 SESSION_ID 判重冲突）
    private final String sessionId;
    private static final java.util.concurrent.atomic.AtomicInteger SESSION_ID_COUNTER =
            new java.util.concurrent.atomic.AtomicInteger(0);

    // ==== MD3Music fork: 运行时给媒体3会话注入封面/元数据 ====
    // 媒体3 会话自身无元数据，播放中会被 SystemUI 提为控制中心顶层 → 无封面/无标题。
    // 这里用官方正规 API `Player.replaceMediaItem(index, newItem)`（同 uri 仅更新 metadata、
    // 不打断播放），把 App 下载好的封面+标题写进当前 MediaItem，供 AudioPlaybackService 调用。
    private static volatile AudioPlayer sActivePlayer;

    // ==== MD3Music fork: 媒体3会话归属 MediaSessionService（渲染 now playing 通知） ====
    // 原生 App 的 MD3MusicMediaSessionService 创建后注册为本 host；fork 自建的媒体3
    // 会话随后加入该服务，由 media3 的 MediaNotificationManager + DefaultMediaNotificationProvider
    // 生成系统 now playing 通知（阶段1「媒体3 通知栏上线」）。
    private static volatile MediaSessionService sSessionHost;

    /// 由 App 的 MediaSessionService 在 onCreate 注册 / onDestroy 注销。
    /// 注册时若有已创建的会话立即补入（服务晚于会话创建的情况）。
    // MD3Music fork（阶段6·收敛单一会话）：进程内所有 AudioPlayer 实例清单，
    // 用于确保任意时刻只保留「当前活跃播放器」的一个媒体3会话，其余实例的会话被释放，
    // 杜绝 SystemUI 在多个 media3 会话间竞争顶层导致「卡片不更新/标题封面丢失」。
    private static final java.util.List<AudioPlayer> sPlayers =
            java.util.Collections.synchronizedList(new java.util.ArrayList<AudioPlayer>());

    private static void registerPlayer(AudioPlayer p) {
        synchronized (sPlayers) { if (!sPlayers.contains(p)) sPlayers.add(p); }
    }

    private static void unregisterPlayer(AudioPlayer p) {
        synchronized (sPlayers) { sPlayers.remove(p); }
    }

    /// 由 App 的 MediaSessionService 在 onCreate 注册 / onDestroy 注销。
    /// 注册时若有已创建的会话立即补入（服务晚于会话创建的情况）。
    public static void setMediaSessionServiceHost(MediaSessionService host) {
        sSessionHost = host;
        ensureActiveSessionHosted();
        notifyActiveMediaSessionHost();
    }

    /// 供 MediaSessionService.onGetSession 返回当前活跃（或任一）媒体3会话。
    // 宿主仅用于衔接冷绑定 token；不创建播放器、不改变活跃实例的选择规则。
    public interface ActiveMediaSessionHost {
        void onActiveMediaSessionChanged(MediaSession session);
    }

    private MediaSession.Callback activeSessionCallback;

    public static MediaSession.Callback getActiveMediaSessionCallback() {
        AudioPlayer p = sActivePlayer;
        return p != null ? p.activeSessionCallback : null;
    }

    private static void notifyActiveMediaSessionHost() {
        MediaSessionService host = sSessionHost;
        if (host instanceof ActiveMediaSessionHost) {
            ((ActiveMediaSessionHost) host).onActiveMediaSessionChanged(getActiveMediaSession());
        }
    }

    /// 供 MediaSessionService.onGetSession 返回当前活跃的媒体3会话。
    public static MediaSession getActiveMediaSession() {
        AudioPlayer p = sActivePlayer;
        return p != null ? p.mediaSession : null;
    }

    /// MD3Music fork（P1-1）：返回当前活跃播放器（供 FocusRegistry 判读共享焦点状态）。
    public static AudioPlayer getActivePlayer() {
        return sActivePlayer;
    }

    /// MD3Music fork：通道策略名 → FocusPolicy；空值 / 未识别回退 NATIVE。
    static AudioFocusManager.FocusPolicy parseFocusPolicy(String name) {
        if (name == null) return AudioFocusManager.FocusPolicy.NATIVE;
        switch (name) {
            case "dartManaged":
                return AudioFocusManager.FocusPolicy.DART_MANAGED;
            case "ignore":
                return AudioFocusManager.FocusPolicy.IGNORE;
            case "native":
                return AudioFocusManager.FocusPolicy.NATIVE;
            default:
                return AudioFocusManager.FocusPolicy.NATIVE;
        }
    }

    /// MD3Music fork: 是否已有活跃的媒体3会话通知（1001）在承载前台。
    /// 判据：活跃会话存在，且其播放器状态不是 STATE_IDLE。供 AudioPlaybackService
    /// 决定是否还需要发布 1002 保活通知；为 true 时 1002 属冗余，不再发布。
    public static boolean hasActiveMediaNotification() {
        AudioPlayer p = sActivePlayer;
        if (p == null || p.mediaSession == null) return false;
        final ExoPlayer pl = p.player;
        if (pl == null) return false;
        try {
            return pl.getPlaybackState() != Player.STATE_IDLE;
        } catch (Throwable ignore) {
            return false;
        }
    }

    /// MD3Music fork: 进程内是否有任意播放器处于「播放意图且未结束 / 未 idle」。
    /// 判定不依赖 isNowPlaying 这类不可靠字段：遍历实例清单，任一实例
    /// getPlayWhenReady() 且播放状态不属于 STATE_IDLE / STATE_ENDED 即视为
    /// 有活跃播放。供 SwipeExitPolicy 作为最高优先级闸门：播放中一律不执行划掉退出。
    public static boolean isAnyPlaybackActive() {
        AudioPlayer[] snapshot;
        synchronized (sPlayers) {
            snapshot = sPlayers.toArray(new AudioPlayer[0]);
        }
        for (AudioPlayer p : snapshot) {
            final ExoPlayer pl = p == null ? null : p.player;
            if (pl == null) continue;
            try {
                final int state = pl.getPlaybackState();
                if (pl.getPlayWhenReady()
                        && state != Player.STATE_IDLE
                        && state != Player.STATE_ENDED) {
                    return true;
                }
            } catch (Throwable ignore) {
                // 单个实例状态读取失败不影响其余实例的判定
            }
        }
        return false;
    }

    /// shadow 播放态镜像的总开关（方向3）：仅 vivo/iQOO 上为 true。由 media3
    /// legacy stub 查询；开启时 stub 把活跃会话的 PlaybackState 同步给 shadow
    /// 会话，否则岛/锁屏媒体控件在淡化切歌后因 shadow 停在 paused 而整块消失
    /// （真机 6.0.5 修复版实测：会话保活+元数据镜像后仍会消失，缺的就是播放态）。
    public static boolean isShadowPlaybackMirrorEnabled() {
        return SHADOW_SESSION_MODE;
    }

    /// 诊断辅助：shadow 播放态镜像每次广播打一行 logcat，便于真机核对链路在工作
    /// （预期现象：淡化收尾后岛/锁屏继续显示新歌并走进度）。
    public static void logShadowPlaybackSync(
            androidx.media3.session.legacy.PlaybackStateCompat state) {
        Log.i("AudioFocusFork", "shadow playback mirror: state=" + state.getState()
                + " pos=" + state.getPosition() + " speed=" + state.getPlaybackSpeed());
    }

    // ==== MD3Music fork（方向2·shadow 会话保活，2026-10-16） ====
    // vivo 原子随身听（vivomusicmix）在冷启动时经 MediaBrowserServiceCompat 绑定本 App
    // 的媒体会话，之后把该 MediaControllerCompat 常驻钉在**首个会话对象**上：交叉淡化
    // 切换活跃播放器时若把旧会话 release()，其 Binder 死亡而原子岛不会重连（真机实测
    // 表现为第二首起歌词/标题/封面全部失效，直到重启 App；关闭交叉淡化立即恢复）。
    // 因此仅 vivo/iQOO 机型（SHADOW_SESSION_MODE）：
    //   1) 收敛时不 release 非活跃播放器的会话，改为保留（shadow 会话）；
    //   2) 元数据镜像链路（updateActiveSession* 三处）把与活跃会话同一份内容写入
    //      shadow，使原子岛持有的旧会话始终携带当前曲目的标题/艺术家/封面/LyricInfo，
    //      且 MediaSessionCompat.resendVivoLrcChange 的静态广播会同时抵达 shadow；
    //   3) standby 预加载时按住 tag 的元数据（applyPlayerTag hold），play() 激活时
    //      一次性补写——避免 shadow 在预加载阶段提前显示下一首的标题。
    // 非 vivo 机型保持原 release 行为（保证系统 Sessions Stack 干净）。
    private static final boolean SHADOW_SESSION_MODE = isShadowSessionBrand();

    private static boolean isShadowSessionBrand() {
        try {
            final String manufacturer = android.os.Build.MANUFACTURER;
            final String brand = android.os.Build.BRAND;
            if (manufacturer != null
                    && manufacturer.toLowerCase(java.util.Locale.US).contains("vivo")) {
                return true;
            }
            if (brand != null) {
                final String lb = brand.toLowerCase(java.util.Locale.US);
                if (lb.contains("vivo") || lb.contains("iqoo")) return true;
            }
        } catch (Exception ignore) {}
        return false;
    }

    /// shadow 会话镜像：把与活跃播放器同一份元数据写入其它存活播放器的会话。
    /// 仅 SHADOW_SESSION_MODE 生效；走与活跃会话相同的 applySession* 守卫
    /// （generation 防旧帧 + 幂等跳过），不额外引入写入路径差异。
    private static void mirrorSessionMetadata(
            final String expectedMediaId, final long generation,
            final String title, final String artist, final Bitmap art, final String artUri) {
        if (!SHADOW_SESSION_MODE) return;
        final AudioPlayer active = sActivePlayer;
        if (active == null) return;
        final AudioPlayer[] snapshot;
        synchronized (sPlayers) { snapshot = sPlayers.toArray(new AudioPlayer[0]); }
        for (final AudioPlayer other : snapshot) {
            if (other == null || other == active || other.mediaSession == null) continue;
            try {
                other.applySessionMetadata(
                        expectedMediaId, generation, title, artist, art, artUri);
            } catch (Exception ignore) {}
        }
    }

    private static void mirrorSessionTitleArtist(
            final String expectedMediaId, final long generation,
            final String title, final String artist) {
        if (!SHADOW_SESSION_MODE) return;
        final AudioPlayer active = sActivePlayer;
        if (active == null) return;
        final AudioPlayer[] snapshot;
        synchronized (sPlayers) { snapshot = sPlayers.toArray(new AudioPlayer[0]); }
        for (final AudioPlayer other : snapshot) {
            if (other == null || other == active || other.mediaSession == null) continue;
            try {
                other.applySessionTitleArtist(expectedMediaId, generation, title, artist);
            } catch (Exception ignore) {}
        }
    }

    private static void mirrorSessionTitleArtistAndLyricInfo(
            final String expectedMediaId, final long generation,
            final String title, final String artist, final String lyricInfo,
            final String btTitle, final String btArtist) {
        if (!SHADOW_SESSION_MODE) return;
        final AudioPlayer active = sActivePlayer;
        if (active == null) return;
        final AudioPlayer[] snapshot;
        synchronized (sPlayers) { snapshot = sPlayers.toArray(new AudioPlayer[0]); }
        for (final AudioPlayer other : snapshot) {
            if (other == null || other == active || other.mediaSession == null) continue;
            try {
                other.applySessionTitleArtistAndLyricInfo(
                        expectedMediaId, generation, title, artist, lyricInfo, btTitle, btArtist);
            } catch (Exception ignore) {}
        }
    }

    /// 幂等地把活跃会话加入已注册的 host（重复加入会抛 IllegalArgumentException）。
    /// MD3Music fork（方向1·安全收敛）：再把「非活跃播放器」的会话从 host 移除（不 release
    /// 播放器、不置 null），使系统仅暴露当前活跃播放器的一个会话。调用方保证 sActivePlayer
    /// 是真正在播放的播放器（play/ensurePlayerInitialized 后），避免误移除。
    private static void ensureActiveSessionHosted() {
        AudioPlayer p = sActivePlayer;
        MediaSessionService host = sSessionHost;
        if (host == null || p == null || p.mediaSession == null) return;
        try {
            if (!host.isSessionAdded(p.mediaSession)) {
                host.addSession(p.mediaSession);
            }
        } catch (Exception e) {
            Log.w("AudioFocusFork", "ensureActiveSessionHosted addSession failed: " + e);
        }
        // 移除其他实例的会话（仅 remove，不 release）：系统卡片/媒体键只跟随活跃会话
        synchronized (sPlayers) {
            for (AudioPlayer other : sPlayers) {
                if (other == null || other == p) continue;
                MediaSession ms = other.mediaSession;
                if (ms == null) continue;
                try {
                    if (host.isSessionAdded(ms)) host.removeSession(ms);
                    if (SHADOW_SESSION_MODE) {
                        // MD3Music fork（方向2·shadow 会话保活）：vivo 原子随身听把控制器
                        // 钉在冷启动绑定的首个会话上（release 后 Binder 死亡且不会重连），
                        // 已播放过的实例（everPlayed）保留会话对象不释放，由 mirror 链路
                        // 持续同步元数据；从未播放过的实例（如纯备用播放器）仍 release，
                        // 避免系统栈里多出一张空会话卡片。
                        if (!other.everPlayed) {
                            try { ms.release(); } catch (Exception ignore) {}
                            other.mediaSession = null;
                        }
                    } else {
                        // MD3Music fork：彻底 release 非活跃会话，从系统 Sessions Stack 注销，
                        // 使 SystemUI/媒体卡片只跟随当前活跃播放器的一个会话（避免旧歌会话
                        // 干扰导致封面不更新/显示旧歌）。
                        try { ms.release(); } catch (Exception ignore) {}
                        other.mediaSession = null;
                    }
                } catch (Exception ignore) {}
            }
        }
    }

    /// MD3Music fork（方向1）：play() 权威收敛点。把本实例会话设为唯一 host 会话，
    /// 其余实例的会话仅从 host 移除（不 release 播放器/会话对象），使系统只跟随本播放器。
    /// 由 play() 在 sActivePlayer=this 之后调用。
    private void syncSingleSessionToHost() {
        MediaSessionService host = sSessionHost;
        if (host == null || mediaSession == null) return;
        notifyActiveMediaSessionHost();
        try {
            if (!host.isSessionAdded(mediaSession)) host.addSession(mediaSession);
        } catch (Exception e) {
            Log.w("AudioFocusFork", "syncSingleSessionToHost addSession failed: " + e);
        }
        synchronized (sPlayers) {
            for (AudioPlayer other : sPlayers) {
                if (other == null || other == this) continue;
                MediaSession ms = other.mediaSession;
                if (ms == null) continue;
                try {
                    if (host.isSessionAdded(ms)) host.removeSession(ms);
                    if (SHADOW_SESSION_MODE) {
                        // MD3Music fork（方向2·shadow 会话保活）：同 ensureActiveSessionHosted
                        // —— vivo 上保留已播放过的实例的会话（mirror 养着），未播放过的
                        // 仍 release；其余机型按原注释 release（见上方）。
                        if (!other.everPlayed) {
                            try { ms.release(); } catch (Exception ignore) {}
                            other.mediaSession = null;
                        }
                    } else {
                        // MD3Music fork：play() 收敛时同样彻底 release 非活跃会话，从系统
                        // Sessions Stack 注销，避免跨fade 角色互换后多个 md3music 会话残留在
                        // 系统栈里干扰 SystemUI/媒体卡片（显示旧歌封面）。该播放器下次 play()
                        // 时会按 createMediaSession 重建会话（见 play()）。
                        try { ms.release(); } catch (Exception ignore) {}
                        other.mediaSession = null;
                    }
                } catch (Exception ignore) {}
            }
        }
    }

    /// MD3Music fork v50：Dart 推送岛状态回显（循环模式 1/2/3 + 当前曲红心），存静态
    /// 后立即重发一次会话 metadata——岛端 onMetadataChanged 才会读到新值。播放器未
    /// 就绪时静态值由下一次 applySessionMetadata（切歌/封面注入）自然带上。
    public static void updateVivoIslandState(int loopMode, Boolean heart) {
        sVivoLoopMode = loopMode;
        sVivoFavHeart = heart;
        republishAllVivoIsland();
    }

    /// v50：无参版（MainActivity.onResume 兜底用）——按最近一次 Dart 推送的
    /// 状态原样重发，触发岛端 onMetadataChanged 刷新源/控制器。
    public static void republishVivoIslandState() {
        republishAllVivoIsland();
    }

    /// v50：活跃会话 + shadow 会话一并重发（审查 P1 修复）——岛可能钉在冷启动
    /// 绑定的首个会话上（交叉淡化换活跃会话后仍在旧会话读 metadata），只重发
    /// 活跃会话会让这类岛收不到回显。对每个 everPlayed 实例幂等重发，全部同
    /// main looper 串行。
    private static void republishAllVivoIsland() {
        AudioPlayer p = sActivePlayer;
        if (p != null) {
            p.republishVivoIslandMetadata();
        }
        synchronized (sPlayers) {
            for (AudioPlayer other : sPlayers) {
                if (other == null || other == p || !other.everPlayed) continue;
                try {
                    other.republishVivoIslandMetadata();
                } catch (Throwable ignore) {
                    // 单个 shadow 会话失败不影响其余（同本文件 mirror 系列口径）。
                }
            }
        }
    }

    /// v50：把当前会话 metadata 原地重发（只改 overallRating 与 extras，不动播放）。
    /// 与 applySessionMetadata 同机制（replaceMediaItem 同 uri 只更新 metadata），
    /// v45 起真机验证不打断播放。
    private void republishVivoIslandMetadata() {
        try {
            MediaItem cur = player.getCurrentMediaItem();
            if (cur == null) return;
            androidx.media3.common.MediaMetadata.Builder mb = cur.mediaMetadata.buildUpon();
            if (sVivoFavHeart != null) {
                mb.setOverallRating(new androidx.media3.common.HeartRating(sVivoFavHeart));
            }
            android.os.Bundle extras = cur.mediaMetadata.extras != null
                    ? new android.os.Bundle(cur.mediaMetadata.extras)
                    : new android.os.Bundle();
            if (sVivoLoopMode >= 1) {
                extras.putLong(VMM_KEY_LOOP_MODE, sVivoLoopMode);
            }
            mb.setExtras(extras);
            int index = player.getCurrentMediaItemIndex();
            player.replaceMediaItem(index, cur.buildUpon().setMediaMetadata(mb.build()).build());
        } catch (Exception e) {
            Log.w("AudioFocusFork", "republishVivoIslandMetadata failed: " + e);
        }
    }

    /// 由 AudioPlaybackService 封面加载成功后调用（同进程），把封面/标题注入媒体3会话。
    public static void updateActiveSessionMetadata(
            String expectedMediaId,
            long generation,
            String title,
            String artist,
            Bitmap art,
            String artUri) {
        updateActiveSessionMetadata(
                expectedMediaId, generation, title, artist, art, artUri, null);
    }

    /// MD3Music fork v69：带 onApplied 回调的重载——只有真正通过代次 + songKey 身份校验并
    /// 落笔（replaceMediaItem 成功）后才回调；被 Discard stale 的旧歌任务不回调，兜底注入
    /// 据此决定是否写桌面小组件封面（防旧封面借同一窗口写进小组件）。回调在 player 线程执行。
    public static void updateActiveSessionMetadata(
            String expectedMediaId,
            long generation,
            String title,
            String artist,
            Bitmap art,
            String artUri,
            Runnable onApplied) {
        AudioPlayer p = sActivePlayer;
        if (p != null) {
            p.applySessionMetadata(
                    expectedMediaId, generation, title, artist, art, artUri, onApplied);
        } else {
            // v42（元数据先行）：播放器未就绪——暂存为 pending，play() 时回放。
            // v70：补代次守卫（与 updateActiveSessionTitleArtist 的 pending-lite 同口径）——
            // 旧歌迟到的推送（封面线程/延迟刷新/兜底注入）不得覆盖已暂存的新歌快照。
            PendingMetadata cur = sPendingMetadata;
            if (cur == null || generation >= cur.generation) {
                Log.w("AudioFocusFork", "updateActiveSessionMetadata: no active AudioPlayer, pending");
                sPendingMetadata = new PendingMetadata(
                        expectedMediaId, generation, title, artist, art, artUri);
            } else {
                Log.w("AudioFocusFork", "updateActiveSessionMetadata: no active AudioPlayer, pending stale gen="
                        + generation + " < " + cur.generation + " → skip");
            }
        }
        mirrorSessionMetadata(expectedMediaId, generation, title, artist, art, artUri);
    }

    /** v42：早到元数据的暂存快照（单份，后到覆盖先到——恢复链只关心最新一份）。 */
    private static volatile PendingMetadata sPendingMetadata;

    private static final class PendingMetadata {
        final String expectedMediaId;
        final long generation;
        final String title;
        final String artist;
        final Bitmap art;
        final String artUri;

        PendingMetadata(String expectedMediaId, long generation, String title,
                String artist, Bitmap art, String artUri) {
            this.expectedMediaId = expectedMediaId;
            this.generation = generation;
            this.title = title;
            this.artist = artist;
            this.art = art;
            this.artUri = artUri;
        }
    }

    /** v42：活跃播放器就位时回放 pending 元数据（一次即清，防止陈旧覆盖后续推送）。 */
    private void applyPendingSessionMetadataIfAny() {
        PendingMetadata pending = sPendingMetadata;
        if (pending == null) return;
        sPendingMetadata = null;
        Log.i("AudioFocusFork", "applying pending session metadata: " + pending.title);
        try {
            applySessionMetadata(pending.expectedMediaId, pending.generation,
                    pending.title, pending.artist, pending.art, pending.artUri);
        } catch (Throwable t) {
            Log.w("AudioFocusFork", "apply pending metadata failed: " + t);
        }
    }

    /// 仅更新媒体3会话稳定标题/艺术家（不重压缩封面）。
    public static void updateActiveSessionTitleArtist(
            String expectedMediaId, long generation, String title, String artist) {
        updateActiveSessionTitleArtist(expectedMediaId, generation, title, artist,
                /* prewrite= */ false, null);
    }

    /// MD3Music fork v67：prewrite=true 的先行变体——切歌瞬间新歌 metadata 早于
    /// setUrl 到达（item 还是上一首），宽松 item 身份校验、仅保留 generation 守卫，
    /// 让车机/岛在切歌当场看到新歌名（此前先行总被身份校验挡掉 → 车机"很久才
    /// 切换、一直显示上一首"）。写进旧 item 的标题会在 setUrl 后由 Dart MediaItem
    /// 覆盖；解析失败时由自愈推送纠正。
    ///
    /// v68（修「切歌时新歌名到位后旧信息回闪一次」）：先行快照必须整份属于新歌。
    /// v67 只改 title/artist、把上一首的 artworkData/artworkUri/albumTitle 原样继承，
    /// 系统（通知栏/锁屏/控制中心/车机）在「取新歌播放地址」的整个窗口里拿到的都是
    /// 「新歌名 + 旧封面/旧专辑」的混合态 —— 观感就是标题先跳到下一首、随后旧的
    /// 封面信息又闪一次。此处同时下发新歌 artUri 并清掉继承的封面位图。
    public static void prewriteActiveSessionTitleArtist(
            String expectedMediaId, long generation, String title, String artist,
            String artUri) {
        updateActiveSessionTitleArtist(expectedMediaId, generation, title, artist,
                /* prewrite= */ true, artUri);
    }

    /// 兼容旧口径（无封面源）：行为等同 artUri=null，仍会清掉继承的旧封面。
    public static void prewriteActiveSessionTitleArtist(
            String expectedMediaId, long generation, String title, String artist) {
        prewriteActiveSessionTitleArtist(expectedMediaId, generation, title, artist, null);
    }

    private static void updateActiveSessionTitleArtist(
            String expectedMediaId, long generation, String title, String artist,
            boolean prewrite) {
        updateActiveSessionTitleArtist(expectedMediaId, generation, title, artist,
                prewrite, null);
    }

    private static void updateActiveSessionTitleArtist(
            String expectedMediaId, long generation, String title, String artist,
            boolean prewrite, String artUri) {
        AudioPlayer p = sActivePlayer;
        if (p != null) {
            p.applySessionTitleArtist(
                    expectedMediaId, generation, title, artist, prewrite, artUri);
            // v43（审查 P1）：活跃播放器已存在，任何滞留 pending 都是陈旧的——清。
            sPendingMetadata = null;
        } else {
            // v42：标题/歌手早到同样暂存。v43：加代次守卫——旧歌的 lite pending
            // 不得阻止新歌（generation 更大）的标题覆盖，否则岛/锁屏会短暂显示
            // 上一首的歌名（"错信息卡片"比"无信息卡片"更扎眼）。
            Log.w("AudioFocusFork", "updateActiveSessionTitleArtist: no active AudioPlayer, pending-lite");
            PendingMetadata cur = sPendingMetadata;
            if (cur == null || generation >= cur.generation) {
                sPendingMetadata = new PendingMetadata(
                        expectedMediaId, generation, title, artist, null, null);
            }
        }
        mirrorSessionTitleArtist(expectedMediaId, generation, title, artist);
    }

    /// 写媒体3 MediaItem 的 MediaMetadata（标题/艺术家/内嵌封面位图）。
    /// 位图转 JPEG 字节经 setArtworkData 下发，使其成为系统 MEDIA_KEY_ART；异常静默。
    /// ExoPlayer 必须在创建它的 Looper 线程访问，因此先派发到 player 所在线程执行。
    private void applySessionMetadata(
            final String expectedMediaId,
            final long generation,
            final String title,
            final String artist,
            final Bitmap art,
            final String artUri) {
        applySessionMetadata(expectedMediaId, generation, title, artist, art, artUri, null);
    }

    private void applySessionMetadata(
            final String expectedMediaId,
            final long generation,
            final String title,
            final String artist,
            final Bitmap art,
            final String artUri,
            final Runnable onApplied) {
        try {
            final androidx.media3.common.Player p = player;
            if (p == null) return;
            Handler handler = new Handler(p.getApplicationLooper());
            if (!registerExternalMetadataGeneration(generation)) return;
            handler.post(() -> doApplySessionMetadata(
                    expectedMediaId, generation, title, artist, art, artUri, onApplied));
        } catch (Exception e) {
            Log.w("AudioFocusFork", "applySessionMetadata dispatch failed: " + e);
        }
    }

    /// 阶段3：仅更新媒体3会话 标题/艺术家（不重压缩封面）。
    /// ExoPlayer 必须在创建它的 Looper 线程访问，先派发到 player 所在线程执行。
    private void applySessionTitleArtist(
            final String expectedMediaId,
            final long generation,
            final String title,
            final String artist) {
        applySessionTitleArtist(expectedMediaId, generation, title, artist, false);
    }

    private void applySessionTitleArtist(
            final String expectedMediaId,
            final long generation,
            final String title,
            final String artist,
            final boolean prewrite) {
        applySessionTitleArtist(expectedMediaId, generation, title, artist, prewrite, null);
    }

    private void applySessionTitleArtist(
            final String expectedMediaId,
            final long generation,
            final String title,
            final String artist,
            final boolean prewrite,
            final String artUri) {
        try {
            final androidx.media3.common.Player p = player;
            if (p == null) return;
            Handler handler = new Handler(p.getApplicationLooper());
            if (!registerExternalMetadataGeneration(generation)) return;
            handler.post(() -> doApplySessionTitleArtist(
                    expectedMediaId, generation, title, artist, prewrite, artUri));
        } catch (Exception e) {
            Log.w("AudioFocusFork", "applySessionTitleArtist dispatch failed: " + e);
        }
    }

    /// 在 player 线程只更新 Title/Artist；与现有值相同则跳过，避免无谓的 MediaItem 替换事件。
    private void doApplySessionTitleArtist(
            String expectedMediaId, long generation, String title, String artist) {
        doApplySessionTitleArtist(expectedMediaId, generation, title, artist, false, null);
    }

    private void doApplySessionTitleArtist(
            String expectedMediaId, long generation, String title, String artist,
            boolean prewrite) {
        doApplySessionTitleArtist(expectedMediaId, generation, title, artist, prewrite, null);
    }

    private void doApplySessionTitleArtist(
            String expectedMediaId, long generation, String title, String artist,
            boolean prewrite, String artUri) {
        try {
            if (!isExternalMetadataGenerationCurrent(generation)) return;
            MediaItem cur = player.getCurrentMediaItem();
            if (cur == null) return;
            // v67：prewrite（切歌先行）只认 generation 守卫——切歌瞬间 item 还是
            // 上一首，严格身份比对会把新歌标题当"不匹配数据"丢弃（车机因此
            // "很久才切换、一直显示上一首"）。常规路径保持严格校验。
            if (!prewrite && !matchesExpectedMediaItem(cur, expectedMediaId, title, artist)) {
                logDiscardedIdentity("title/artist", cur, expectedMediaId);
                return;
            }
            MediaMetadata m = cur.mediaMetadata;
            String curTitle = m.title != null ? m.title.toString() : null;
            String curArtist = m.artist != null ? m.artist.toString() : null;
            MediaMetadata.Builder mb = m.buildUpon();
            if (title != null && !title.isEmpty()) mb.setTitle(title);
            if (artist != null && !artist.isEmpty()) mb.setArtist(artist);
            if (prewrite) {
                // v68（修「切歌时新歌名到位后旧信息回闪一次」）：先行快照必须整份
                // 属于新歌。v67 只改 title/artist，artworkData / artworkUri /
                // albumTitle 全部继承自上一首 item —— 系统在「取新歌播放地址」的
                // 整个窗口里显示的是「新歌名 + 旧封面/旧专辑」的混合态，观感就是
                // 标题先跳到下一首、随后旧信息又闪一次。
                //
                // ⚠️ 清封面**只允许在真实换歌时做**：showNotification 每次刷新
                // （点红心、播放态变化、定位推送…）都会走这条 prewrite，若不分场
                // 景就清，会把当前曲已注入的封面反复抹掉（用户观感是封面随机消失，
                // 比回闪更糟）。判据用 title/artist 是否变化——换歌时新歌名必不同。
                boolean sameSongIdentity =
                        equalsOrBothNull(curTitle, title)
                                && equalsOrBothNull(curArtist, artist);
                String targetArtUri = (artUri == null || artUri.isEmpty()) ? null : artUri;
                boolean currentArtUriMatches =
                        m.artworkUri != null
                                && m.artworkUri.toString().equals(targetArtUri);
                if (sameSongIdentity) {
                    // 同一首：仅当「有新 uri 且当前没有该 uri」时补写，绝不清空。
                    if (targetArtUri == null || currentArtUriMatches) {
                        logSessionMetadataStage(
                                "prewrite-skip-same-song", generation, expectedMediaId,
                                title, m);
                        return;
                    }
                    mb.setArtworkUri(android.net.Uri.parse(targetArtUri));
                } else {
                    // 真实换歌：清掉继承的旧封面位图与旧专辑；有新歌 artUri 就写上，
                    // 让系统立刻去取新图（取不到只是空封面，不会显示成上一首的）。
                    mb.setArtworkData(null, MediaMetadata.PICTURE_TYPE_FRONT_COVER);
                    if (targetArtUri != null) {
                        mb.setArtworkUri(android.net.Uri.parse(targetArtUri));
                    } else {
                        mb.setArtworkUri(null);
                    }
                    if (m.albumTitle != null) mb.setAlbumTitle(null);
                }
            } else if (equalsOrBothNull(curTitle, title)
                    && equalsOrBothNull(curArtist, artist)) {
                return;
            }
            // MD3Music fork v66：先行的轻量 metadata 不得携带上一首的歌词键。
            // 车机（JoviInCar）读 extras 的 ucar 整段 LRC 自行滚动——若保留旧词，
            // 中间态会呈现"新歌标题 + 旧歌歌词"的错位（真机：歌词与声音不同步
            // 复发，伴随换源重试时中间态被拉长）。此处仅在标题/艺术家变化（=切歌
            // 先行）时执行（相同则上面已早退）；清键后由歌词就绪路径
            // doApplySessionTitleArtistAndLyricInfo 按新曲补回。移除键 ≠ 写负
            // 状态，不触发车机"负状态永久单行"铁律。
            android.os.Bundle extras = m.extras != null
                    ? new android.os.Bundle(m.extras)
                    : new android.os.Bundle();
            extras.remove(SESSION_LYRIC_INFO_KEY);
            extras.remove(UCAR_LYRICS_WHOLE);
            extras.remove(UCAR_LYRICS_STATUS);
            mb.setExtras(extras);
            MediaMetadata committed = mb.build();
            logSessionMetadataStage(
                    prewrite ? "prewrite" : "title-artist",
                    generation, expectedMediaId, title, committed);
            player.replaceMediaItem(
                    player.getCurrentMediaItemIndex(),
                    cur.buildUpon().setMediaMetadata(committed).build());
        } catch (Exception e) {
            Log.w("AudioFocusFork", "doApplySessionTitleArtist failed: " + e);
        }
    }

    /// MD3Music fork v68：给「兜底注入」调用方读的当前元数据代次。
    /// 语义：返回活跃播放器目前认可的最新代次；没有活跃播放器时返回 -1（=未知）。
    /// v69 修正：必须**在提交兜底任务时**（主线程）读取并随任务透传，不能等任务完成时
    /// 再读——完成时读到的已经是最新代次，旧歌任务会借新代次通过代次守卫（v68 的
    /// 「完成时取当前代次」等于把守卫又关掉了，是「通知切歌回闪旧歌名」的入口之一）。
    /// 跨歌兜底写入另由 songKey 身份比对（matchesExpectedMediaItem）兜底。
    public static long currentMetadataGeneration() {
        AudioPlayer p = sActivePlayer;
        if (p == null) return -1L;
        return p.latestExternalMetadataGeneration;
    }

    /// MD3Music fork v71：领取进程级单调会话代次。
    /// AudioPlaybackService 每次真换歌只调用一次（同歌刷新不得推进，否则会误杀自己的封面线程）；
    /// 代次不随 Service 实例重建回退，保证新请求永远 >= 播放器侧水位。
    public static long nextSessionMetadataGeneration() {
        return SessionMetadataGeneration.next();
    }

    /// MD3Music fork v68（切歌元数据时序取证）：统一格式打一行，使一次 logcat 就能
    /// 判定「混合态回闪」（stage=prewrite 但 hasArt=1 / album 非空）与「旧快照回闪」
    /// （stage=transition 出现旧 title）究竟是哪一条。限次：与 stop/disableRenderer
    /// 的取证探针同款策略，避免自动切歌刷屏。
    private static void logSessionMetadataStage(
            String stage, long generation, String expectedMediaId, String title,
            MediaMetadata snapshot) {
        if (sessionStageLogCount >= 40) return;
        sessionStageLogCount++;
        boolean hasArt = snapshot != null && snapshot.artworkData != null;
        boolean hasArtUri = snapshot != null && snapshot.artworkUri != null;
        CharSequence album = snapshot != null ? snapshot.albumTitle : null;
        CharSequence snapshotTitle = snapshot != null ? snapshot.title : null;
        Log.i("AudioFocusFork", "SessionMeta stage=" + stage
                + " gen=" + generation
                + " expectedIdHash=" + (expectedMediaId == null ? 0 : expectedMediaId.hashCode())
                + " title=" + title
                + " snapshotTitle=" + snapshotTitle
                + " hasArt=" + hasArt
                + " hasArtUri=" + hasArtUri
                + " album=" + album);
    }

    /// 取证计数：主线程（APS 推送）与 player 线程（onMediaItemTransition）都会走到，
    /// volatile 只保证可见性；这里不是精确计数，只做「限次」用途。
    private static volatile int sessionStageLogCount;

    /// MD3Music fork v71：代次被拒日志限次（原先静默 return，现场只能靠「缺了一段日志」反推）。
    private static volatile int sessionGenDropLogCount;

    private static boolean equalsOrBothNull(String a, String b) {
        return a == null ? b == null : a.equals(b);
    }

    private synchronized boolean registerExternalMetadataGeneration(long generation) {
        if (!SessionMetadataGeneration.isAcceptedByWatermark(
                generation, latestExternalMetadataGeneration)) {
            if (sessionGenDropLogCount < 40) {
                sessionGenDropLogCount++;
                Log.w("AudioFocusFork", "SessionMeta dropped reason=stale-gen gen=" + generation
                        + " latest=" + latestExternalMetadataGeneration);
            }
            return false;
        }
        if (generation <= 0) return true;
        latestExternalMetadataGeneration = generation;
        return true;
    }

    private boolean isExternalMetadataGenerationCurrent(long generation) {
        return generation <= 0 || generation == latestExternalMetadataGeneration;
    }

    private boolean matchesExpectedMediaItem(
            MediaItem item, String expectedMediaId, String expectedTitle, String expectedArtist) {
        if (expectedMediaId == null || expectedMediaId.isEmpty()
                || expectedMediaId.equals(item.mediaId)) {
            return true;
        }
        // MD3Music fork v69：mediaTag 带 songKey 后，item 的身份以 songKey 为准——空 mediaId
        // 不能再无条件放行：上一首遗留的兜底封面注入（injectCover）完成时会盖着「当前」
        // 代次通过代次守卫，若这里也放行就会把旧歌 title/artist/封面写回新歌 item，
        // 通知标题即「先显示新歌名 → 短暂回闪旧歌名 → 再回新歌名」。
        String tagKey = taggedSongKey;
        if (tagKey != null) {
            if (expectedMediaId.equals(tagKey)) return true;
            // 过渡态：showNotification 的 prewrite 已把「上一首 item」的 title/artist 写成
            // 新歌，setUrl 还没把新 item 换上来（taggedSongKey 仍是上一首）。此时新歌自己的
            // 刷新/封面线程先到是合法写入——按 title+artist 一致放行；旧歌的迟到写入
            // title/artist 与新歌不符，仍会被拒。
            MediaMetadata md = item.mediaMetadata;
            String curTitle = md.title != null ? md.title.toString() : "";
            String curArtist = md.artist != null ? md.artist.toString() : "";
            return expectedTitle != null
                    && !expectedTitle.isEmpty()
                    && expectedTitle.equals(curTitle)
                    && (expectedArtist == null
                            || expectedArtist.isEmpty()
                            || expectedArtist.equals(curArtist));
        }
        // MD3Music fork: 蓝牙歌词场景 item 无业务 mediaId（hash=0）且源不带 songKey（老口径）
        // 时保持原放行逻辑；否则 title 已被歌词行改写、与真实歌名不符，会被误判为串歌而丢弃。
        if (item.mediaId == null || item.mediaId.isEmpty()) return true;
        // just_audio / ExoPlayer may retain an internal MediaItem.mediaId even when the player
        // tag carries the business Song.id. The public protocol permits title+artist fallback.
        MediaMetadata metadata = item.mediaMetadata;
        String currentTitle = metadata.title != null ? metadata.title.toString() : "";
        String currentArtist = metadata.artist != null ? metadata.artist.toString() : "";
        if (item.mediaId.isEmpty() && currentTitle.isEmpty() && currentArtist.isEmpty()) {
            // A freshly loaded just_audio MediaItem has no platform identity until this bridge
            // writes it for the first time. Generation ownership above still rejects old songs.
            return true;
        }
        return expectedTitle != null
                && !expectedTitle.isEmpty()
                && expectedTitle.equals(currentTitle)
                && (expectedArtist == null
                        || expectedArtist.isEmpty()
                        || expectedArtist.equals(currentArtist));
    }

    private static void logDiscardedIdentity(
            String role, MediaItem item, String expectedMediaId) {
        Log.i("AudioFocusFork", "Discard stale " + role
                + " expectedMediaIdHash="
                + (expectedMediaId == null ? 0 : expectedMediaId.hashCode())
                + " actualMediaIdHash="
                + (item.mediaId == null ? 0 : item.mediaId.hashCode()));
    }

    // ==== MD3Music fork: 给媒体3会话下发 LyricInfo extras（阶段3b） ====
    // 自定义会话把整首歌词 JSON 写进 MediaSession 元数据 extras.lyricInfo，供
    // ColorOS 桌面歌词 / LyricInfo 模块等第三方系统读取。这里让媒体3会话的
    // MediaItem.mediaMetadata.extras 同样携带该字段，为后续移除自定义会话做准备。
    private static final String SESSION_LYRIC_INFO_KEY = "lyricInfo";

    // ==== MD3Music fork: Vivo 车载歌词注入（ucar 车联投屏 + vivomusicmix 原子随身听） ====
    // 随 lyricInfo 一起写进 MediaItem.mediaMetadata.extras。media3 会把 extras 原样
    // 并入 framework MediaMetadataCompat，车机按 PlaybackState 进度自行滚动整段 LRC。
    // 铁律（VIVO_CAR_LYRICS_GUIDE）：无歌词时不写任何字段（负状态 = 车机永久单行），
    // 绝不写 LYRICS_LINE（单行模式信号）。
    private static final String UCAR_LYRICS_WHOLE = "ucar.media.metadata.LYRICS_WHOLE";
    private static final String UCAR_LYRICS_STATUS = "ucar.media.metadata.LYRICS_STATUS";
    // ==== MD3Music fork（CarWith 逐句歌词，2026-11）====
    // 小米 CarWith 车机侧（CarWith_4.0.20 反汇编 + 真车实测）的取词优先级：
    // LYRICS_WHOLE 整首（车机按 PlaybackState 进度自己排行）> LYRICS_LINE 当前句兜底。
    // LYRICS_STATUS 只认 0（有词）；写 1/2/3 会被车机判成「无词」直接收掉歌词。
    // 标准框架键 android.media.metadata.LYRICS 值同整首，是车机最稳的取法。
    // 这四键只在 sCarWithConnected==true 时写；断开时一律 remove 回到上游形态
    // （上面 vivo 那条「无歌词不写负状态、绝不写 LYRICS_LINE」的铁律只约束断开/非 CarWith 路径）。
    private static final String UCAR_LYRICS_LINE = "ucar.media.metadata.LYRICS_LINE";
    private static final String FRAMEWORK_LYRICS_KEY = "android.media.metadata.LYRICS";
    /// MD3Music fork（CarWith）：整首歌词字符上限。超限发**空串**。原因：车机读的是
    /// 一整个 metadata Binder 事务，同一份里还装着 lyricInfo 整首 JSON 与封面位图，
    /// 整包超限丢的是整个 metadata（标题/封面一起没了），而不是只丢歌词。取一个保守
    /// 值 ~200K 字符（UTF-16 约 400KB，叠加 JSON 与位图仍明显低于 Binder 单进程
    /// 1MB 缓冲区）。
    private static final int CAR_LYRICS_WHOLE_MAX_CHARS = 200_000;
    /// MD3Music fork（CarWith）：门控位（由 Kotlin CarWithState/AudioPlaybackService
    /// 现读连接态后赋值）。false 时本文件所有 CarWith 新增逻辑不生效，代码路径与
    /// 断开现状逐字节一致。**签名与包名逐字锁定，Kotlin 侧直接引用。**
    public static volatile boolean sCarWithConnected;
    /// MD3Music fork（CarWith）：当前逐句歌词文本（updateCarLyricLine 写入；
    /// enabled=false 时清空）。doApplySessionTitleArtistAndLyricInfo 提交时读它写
    /// LYRICS_LINE，并把它的变化算进「要不要提交」的去重判定。
    private static volatile String sCarLyricLine;
    /// MD3Music fork（CarWith）：活跃实例未就位时收到的逐句歌词推送标记。
    /// play()/活跃认领路径消费后清位——否则注入全卡在 pending（规格 §一 封面段第 4 点）。
    private static volatile boolean sCarLyricResubmitPending;
    // v40：support_event 的写入收敛到通用转换路径（LegacyConversions /
    // legacy MediaSessionCompat 两份常量），本类不再按歌词有无增删能力位。

    /**
     * 从 lyricInfo JSON 提取可用于 Vivo 车机的整段 LRC：
     * 取 "lyric" 字段，并把 ELRC 词级时间标签 {@code <mm:ss.xxx>} 过滤成纯行级 LRC
     * （车机 LRC 解析器会把词级标签当文本渲染）。无歌词返回 null。
     *
     * MD3Music fork 修复（2026-09-23）：非中文歌曲车机定位到翻译行而非原文行。
     * lyricInfo 的 lyric 字段开启翻译推送时（includeTranslation）每行原文后追加
     * 同时间戳翻译行；车机 LRC 解析对同时间戳行取「最后一行」作主句高亮，
     * 于是英文/日文歌的当前行永远落在中文翻译上（原文反而被当次行淡显）。
     * 修复：按时间戳去重只保留首行（原文），翻译不推给车机。
     */
    public static String extractCarLyricsFromLyricInfo(String lyricInfo) {
        if (lyricInfo == null || lyricInfo.isEmpty()) return null;
        try {
            org.json.JSONObject json = new org.json.JSONObject(lyricInfo);
            String lyric = json.optString("lyric", null);
            if (lyric == null || lyric.isEmpty()) return null;
            // 去词级时间标签：<mm:ss.xxx> / <m:ss.x> 等
            String lrc = lyric.replaceAll("<\\d{1,2}:\\d{1,2}(?:\\.\\d{1,3})?>", "");
            // 同时间戳去重：原文在前、翻译在后（同戳追加），只保留原文行
            lrc = keepFirstLinePerTimestamp(lrc);
            return lrc.trim().isEmpty() ? null : lrc.trim();
        } catch (Exception e) {
            Log.w("AudioFocusFork", "extractCarLyricsFromLyricInfo failed: " + e);
            return null;
        }
    }

    /** LRC 行首时间标签：[mm:ss(.frac)]，分钟可三位数（超长曲目）。 */
    private static final java.util.regex.Pattern LRC_LINE_TAG_PATTERN =
            java.util.regex.Pattern.compile(
                    "^\\s*\\[(\\d{1,3}):(\\d{1,2}(?:\\.\\d{1,3})?)\\]");

    /**
     * 同时间戳去重：保留每个时间戳的首个 LRC 行（原文），丢弃其后同戳行（翻译）。
     * 时间戳按毫秒归一（[00:12.5] 与 [00:12.050] 视为同一时间）。
     * 无时间标签的行（元数据/空行）原样保留。
     */
    static String keepFirstLinePerTimestamp(String lrc) {
        if (lrc == null || lrc.indexOf('\n') < 0 && !LRC_LINE_TAG_PATTERN.matcher(lrc).find()) {
            return lrc;
        }
        java.util.Set<Long> seen = new java.util.HashSet<>();
        StringBuilder out = new StringBuilder(lrc.length());
        for (String raw : lrc.split("\n", -1)) {
            java.util.regex.Matcher m = LRC_LINE_TAG_PATTERN.matcher(raw);
            if (m.find()) {
                long minutes = Long.parseLong(m.group(1));
                String[] secParts = m.group(2).split("\\.", 2);
                long seconds = Long.parseLong(secParts[0]);
                long millis = secParts.length > 1 ? fracToMillis(secParts[1]) : 0L;
                long key = minutes * 60_000L + seconds * 1_000L + millis;
                if (!seen.add(key)) continue; // 同时间戳后续行（翻译行）丢弃
            }
            if (out.length() > 0) out.append('\n');
            out.append(raw);
        }
        return out.toString();
    }

    /** 小数毫秒段 ".5" / ".05" / ".050" → 500 / 50 / 50 ms（补齐三位精度）。 */
    private static long fracToMillis(String frac) {
        try {
            String padded = (frac + "000").substring(0, 3);
            return Long.parseLong(padded);
        } catch (NumberFormatException e) {
            return 0L;
        }
    }

    // ==== MD3Music fork（CarWith 逐句歌词，2026-11）：提交侧状态与入口 ====
    // 上一次「真正提交进 extras」时的连接态与当前句。carStateChanged 用它做逐句
    // 去重：内容没变的 tick 不重发（防 Binder 风暴）；连接态翻转或换句必须重发，
    // 断开时这一次重发负责把连着时写过的四个键 remove 掉、回到上游形态。
    private static volatile boolean sLastCommittedCarConnected;
    private static volatile String sLastCommittedCarLine = "";
    // 封面按 mediaId 缓存（仅连着车机时写入/使用）：逐句重发的某些次不带 artwork，
    // 主机收到会把封面冲掉（规格 §一 封面段第 5 点）。同一首用上一张补回；
    // mediaId 变了不补（新歌的封面由 APS 注入链自己带来）。
    private static volatile String sCarArtCacheMediaId;
    private static volatile byte[] sCarArtCacheJpeg;

    /// MD3Music fork（CarWith）：逐句歌词推送入口。由原生 AudioPlaybackService
    /// .applyCarWithLyricLine 调用（连接态已由调用方现读刷进 sCarWithConnected，
    /// 本方法不再自行判连接）。enabled=false 时清空当前句。每次推送都安排一次
    /// 元数据重提交，走既有 replaceMediaItem 合批路径（规格 §一：歌词键写入与
    /// 清除合进同一次提交，且「只有歌词行变化也要强制重发一次元数据」）。
    /// **签名逐字锁定，Kotlin 侧直接引用。**
    public static void updateCarLyricLine(boolean enabled, String lyric) {
        sCarLyricLine = enabled ? (lyric != null ? lyric : "") : "";
        AudioPlayer p = sActivePlayer;
        if (p != null) {
            p.requestCarLyricResubmit();
        } else {
            // 活跃实例还没就位（冷启动/连车唤醒 play() 早退那条）：置 pending，
            // 由 play()/认领路径消费。丢推送会让车机停在旧句直到下次切歌。
            sCarLyricResubmitPending = true;
            Log.i("AudioFocusFork", "updateCarLyricLine: no active player, resubmit pending");
        }
    }

    /// 把「当前句变了要重提交」落到既有的 lyricInfo 合批提交路径上：以当前 item 的
    /// title/artist/lyricInfo 原值再提交一次——titleChanged/lyricChanged 自然为
    /// false，靠 carStateChanged 穿过去重。派发到 player 所在线程执行。
    private void requestCarLyricResubmit() {
        sCarLyricResubmitPending = false;
        final androidx.media3.common.Player pl = player;
        if (pl == null) return;
        try {
            Handler handler = new Handler(pl.getApplicationLooper());
            handler.post(() -> {
                try {
                    MediaItem cur = player.getCurrentMediaItem();
                    if (cur == null) return;
                    android.os.Bundle ex = cur.mediaMetadata.extras;
                    String lyric = ex == null ? null : ex.getString(SESSION_LYRIC_INFO_KEY);
                    CharSequence t = cur.mediaMetadata.title;
                    CharSequence a = cur.mediaMetadata.artist;
                    doApplySessionTitleArtistAndLyricInfo(
                            cur.mediaId, 0,
                            t == null ? null : t.toString(),
                            a == null ? null : a.toString(),
                            lyric, null, null, 0);
                } catch (Exception e) {
                    Log.w("AudioFocusFork", "car lyric resubmit failed: " + e);
                }
            });
        } catch (Exception e) {
            Log.w("AudioFocusFork", "requestCarLyricResubmit dispatch failed: " + e);
        }
    }

    /// MD3Music fork（CarWith·活跃实例认领）：冷启动/连车唤醒时 play() 在
    /// playWhenReady==true 处早退，sActivePlayer 没人赋值，updateCarLyricLine 的
    /// 注入全部卡在 pending（规格 §一 封面段第 4 点，vivo 侧 v42 同类问题）。
    /// 只在「活跃位为空或指向已失效实例」时认领——正常换活跃播放器仍走 play()
    /// 主路径的权威收敛，不与此冲突。伴唱轨由调用方挡掉。
    private void claimActiveInstanceForCarWith() {
        AudioPlayer cur = sActivePlayer;
        if (cur == this) {
            if (sCarLyricResubmitPending) requestCarLyricResubmit();
            return;
        }
        if (cur != null && cur.everPlayed && cur.player != null) return;
        Log.i("AudioFocusFork", "claimActiveInstanceForCarWith: sActivePlayer="
                + (cur == null ? "null" : "stale"));
        sActivePlayer = this;
        FocusRegistry.tryClaimOwner(this);
        if (createMediaSession && mediaSession == null) {
            buildAndHostMediaSession();
        }
        syncSingleSessionToHost();
        // 规格 §一 封面段第 4 点的主诉求就是这条链：早到的封面/标题快照
        // （sPendingMetadata，由 APS updateActiveSessionMetadata 暂存）与早到的
        // 逐句歌词 pending，认领后立刻回放，注入不再卡 pending。
        applyPendingSessionMetadataIfAny();
        if (sCarLyricResubmitPending) requestCarLyricResubmit();
    }

    /// MD3Music fork v70（冷启动恢复认领）：冷启动恢复上次播放列表后（paused，从未走过
    /// play()）把恢复出来的实例设为活跃播放器/会话宿主——对齐 play() 主路径的激活序，
    /// 只是不置 playWhenReady。此前 sActivePlayer 恒为 null：
    ///   - APS 的所有元数据推送（标题/封面/LyricInfo）只能落进单槽 sPendingMetadata，
    ///     其中 updateActiveSessionMetadata 的 pending 分支无代次守卫（旧歌快照可覆盖）；
    ///   - currentMetadataGeneration() 恒为 -1（<=0），代次守卫全部放行；
    ///   - getActiveMediaSession()/getActiveMediaSessionCallback() 为空 → 媒体键不走
    ///     本会话的 onPlayerCommandRequest 拦截（播放/暂停、上一首/下一首被系统默认路径吞掉）；
    ///   - play() 时才一次性回放 pending —— 旧歌快照可能借机写回会话（切歌标题回闪）。
    /// 恢复完成即认领后，冷启动暂停态与正常暂停态走同一条（v69 已修）的元数据/身份路径。
    private boolean claimRestoredSession() {
        if (silentSession) return false;
        AudioPlayer cur = sActivePlayer;
        if (cur == this) {
            applyPendingSessionMetadataIfAny();
            return true;
        }
        if (cur != null && cur.everPlayed && cur.player != null) return false;
        Log.i("AudioFocusFork", "claimRestoredSession: sActivePlayer="
                + (cur == null ? "null" : "stale"));
        sActivePlayer = this;
        FocusRegistry.tryClaimOwner(this);
        if (createMediaSession && mediaSession == null) {
            buildAndHostMediaSession();
        }
        syncSingleSessionToHost();
        applyPendingSessionMetadataIfAny();
        if (sCarLyricResubmitPending) requestCarLyricResubmit();
        return true;
    }

    /// MD3Music fork（CarWith）：走会话的三层转发强制重发一次 legacy metadata
    /// （MediaSession → MediaSessionImpl → MediaSessionLegacyStub）。会话未
    /// 建/已释放时静默跳过——下一次正常 metadata 提交会带上歌词键。
    private void forceLegacyMetadataBroadcast() {
        MediaSession ms = mediaSession;
        if (ms == null) return;
        try {
            ms.forceLegacyMetadataBroadcast();
        } catch (Throwable t) {
            Log.w("AudioFocusFork", "forceLegacyMetadataBroadcast failed: " + t);
        }
    }


    /// 根因3修复：一次 replaceMediaItem 同时更新 标题/艺术家 与 extras.lyricInfo，
    /// 消除 performMetadataRefresh 的两次紧邻提交（OPlus 防抖窗口会丢弃第二次，
    /// 日志表现为 "within debounce period, ignore"，导致首曲 hasLyric=false）。
    public static void updateActiveSessionTitleArtistAndLyricInfo(
            String expectedMediaId,
            long generation,
            String title,
            String artist,
            String lyricInfo,
            String btTitle,
            String btArtist) {
        AudioPlayer p = sActivePlayer;
        if (p != null) {
            p.applySessionTitleArtistAndLyricInfo(
                    expectedMediaId, generation, title, artist, lyricInfo, btTitle, btArtist);
        } else {
            Log.w("AudioFocusFork", "updateActiveSessionTitleArtistAndLyricInfo: no active AudioPlayer");
        }
        mirrorSessionTitleArtistAndLyricInfo(
                expectedMediaId, generation, title, artist, lyricInfo, btTitle, btArtist);
    }

    // ==== MD3Music fork: 媒体3自定义命令（阶段4，自研 action 迁往媒体3） ====
    // 桌面歌词开关、收藏以 media3 自定义 Command 承载：App 把状态/图标推给
    // setActiveSessionCustomActions，渲染为通知栏按钮；点击经 onCustomCommand 回传 App。
    // 上一首/下一首不再用自定义按钮：改由拦截原生 seekToPrevious/seekToNext 命令
    // （onPlayerCommandRequest）转发 App 队列逻辑，见 buildAndHostMediaSession。
    public interface CustomActionListener {
        void onToggleDesktopLyric();
        void onToggleFavorite();
        // MD3Music fork v64：vivo 原子随身听 ❤️ 收藏——岛经 setRating 发
        // HeartRating，带的是"目标态"（true=收藏/false=取消）而不是 toggle 意图。
        // 按目标态落地，避免 toggle 语义在岛侧镜像过期时误切（收藏了却取消不掉）。
        void onSetFavorite(boolean favorite);
        // MD3Music fork（阶段·修复媒体卡片上一首/下一首）：
        // 原生 PREVIOUS/NEXT 命令拦截后回调，走 App 自有切歌逻辑。
        void onPrevious();
        void onNext();
        // MD3Music fork v45：vivo 原子随身听循环模式按钮——岛发
        // vivomusicmix.media.action.PLAY_MODE（extras 带目标 LOOP_MODE 1/2/3）。
        void onPlayMode(int loopMode);
        void onPause();
        // Issue #190：Media3 媒体卡片/锁屏/蓝牙的恢复播放必须回传 App，
        // 否则原生只改 playWhenReady，Dart 侧播放请求仍为空。
        void onPlay();
    }

    private static volatile CustomActionListener sCustomActionListener;
    private static volatile SessionCustomActionsState sPendingSessionCustomActions;

    private static final class SessionCustomActionsState {
        final boolean desktopLyricEnabled;
        final boolean isFavorited;
        final boolean hasTranslation;
        final int translationIconResId;
        final int desktopLyricOnIcon;
        final int desktopLyricOffIcon;
        final int favoriteOnIcon;
        final int favoriteOffIcon;

        SessionCustomActionsState(
                boolean desktopLyricEnabled,
                boolean isFavorited,
                boolean hasTranslation,
                int translationIconResId,
                int desktopLyricOnIcon,
                int desktopLyricOffIcon,
                int favoriteOnIcon,
                int favoriteOffIcon) {
            this.desktopLyricEnabled = desktopLyricEnabled;
            this.isFavorited = isFavorited;
            this.hasTranslation = hasTranslation;
            this.translationIconResId = translationIconResId;
            this.desktopLyricOnIcon = desktopLyricOnIcon;
            this.desktopLyricOffIcon = desktopLyricOffIcon;
            this.favoriteOnIcon = favoriteOnIcon;
            this.favoriteOffIcon = favoriteOffIcon;
        }
    }

    private void applyPendingSessionCustomActions() {
        SessionCustomActionsState state = sPendingSessionCustomActions;
        if (state == null) return;
        applySessionCustomActions(
                state.desktopLyricEnabled,
                state.isFavorited,
                state.hasTranslation,
                state.translationIconResId,
                state.desktopLyricOnIcon,
                state.desktopLyricOffIcon,
                state.favoriteOnIcon,
                state.favoriteOffIcon);
    }

    // 用 new Bundle() 而非 Bundle.EMPTY：后者要求 API 26+，本项目 minSdk 为 24/25。
    private static final SessionCommand CMD_TOGGLE_DESKTOP_LYRIC =
            new SessionCommand("com.md3music.toggle_desktop_lyric", new android.os.Bundle());
    private static final SessionCommand CMD_TOGGLE_FAVORITE =
            new SessionCommand("com.md3music.toggle_favorite", new android.os.Bundle());
    // MD3Music fork: ColorOS-Live-Lyrics-Bridge 公开翻译切换动作（LYRIC_INFO 协议）。
    // Bridge 在 SystemUI 侧按该 action 定位 OPlus 锁屏翻译按钮并接管点击；未安装 Bridge
    // 时点击经 onCustomCommand 到达，default 分支返回 RESULT_SUCCESS 安全忽略。
    private static final SessionCommand CMD_TOGGLE_TRANSLATION =
            new SessionCommand(
                    "io.github.andrealtb.lockscreenlyrics.action.TOGGLE_TRANSLATION",
                    new android.os.Bundle());
    // MD3Music fork v45：vivo 原子随身听循环模式——岛经 media3 自定义命令发
    // PLAY_MODE（extras 带目标 LOOP_MODE 1=列表/2=单曲/3=随机）。
    public static final String VMM_ACTION_PLAY_MODE = "vivomusicmix.media.action.PLAY_MODE";
    public static final String VMM_KEY_LOOP_MODE = "vivomusicmix.media.metadata.LOOP_MODE";

    // MD3Music fork v50：原子随身听状态回显源（Dart 权威 → AudioPlaybackService 转推）。
    // 岛只在 metadata 变化时读 LOOP_MODE（岛端 c0.l0）来显示并计算下一次点击；此前
    // extras 取自 media3 player 的 repeat/shuffle（Dart 自管队列下恒为列表循环），岛
    // 永远收到 1 → 每次点击都发"单曲"（真机症状：循环模式只能切到单曲循环）。
    // sVivoLoopMode 0=未推送（发布时跳过）；sVivoFavHeart null=未知（跳过 RATING）。
    public static volatile int sVivoLoopMode = 0;
    public static volatile Boolean sVivoFavHeart = null;

    /// 由 App 注册，接收媒体3通知按钮触发的自定义命令。
    public static void setCustomActionListener(CustomActionListener listener) {
        sCustomActionListener = listener;
    }

    /// 由 App 在元数据/开关变化时推送媒体3通知栏的自定义按钮（图标按开/关态切换）。
    /// 阶段6：下一首已改回原生按钮，这里保留收藏/桌面歌词两个固定自定义按钮。
    /// hasTranslation=true 时追加 ColorOS 翻译切换按钮（仅 Bridge 消费，播放器不处理
    /// 其回调）；翻译图标缺省用模块自带（未新增 ic_translation）。
    public static void setActiveSessionCustomActions(
            boolean desktopLyricEnabled,
            boolean isFavorited,
            boolean hasTranslation,
            int translationIconResId,
            int desktopLyricOnIcon,
            int desktopLyricOffIcon,
            int favoriteOnIcon,
            int favoriteOffIcon) {
        SessionCustomActionsState state = new SessionCustomActionsState(
                desktopLyricEnabled, isFavorited, hasTranslation, translationIconResId,
                desktopLyricOnIcon, desktopLyricOffIcon, favoriteOnIcon, favoriteOffIcon);
        sPendingSessionCustomActions = state;
        AudioPlayer p = sActivePlayer;
        if (p != null) {
            p.applySessionCustomActions(
                    state.desktopLyricEnabled, state.isFavorited, state.hasTranslation,
                    state.translationIconResId, state.desktopLyricOnIcon,
                    state.desktopLyricOffIcon, state.favoriteOnIcon, state.favoriteOffIcon);
        } else {
            Log.i("AudioFocusFork", "deferred custom action update until active AudioPlayer is created");
        }
    }

    private void applySessionCustomActions(
            final boolean desktopLyricEnabled,
            final boolean isFavorited,
            final boolean hasTranslation,
            final int translationIconResId,
            final int desktopLyricOnIcon,
            final int desktopLyricOffIcon,
            final int favoriteOnIcon,
            final int favoriteOffIcon) {
        try {
            final androidx.media3.common.Player p = player;
            if (p == null || mediaSession == null) return;
            Handler handler = new Handler(p.getApplicationLooper());
            handler.post(() -> {
                try {
                    // MD3Music fork（阶段6）：下一首改回 media3 原生按钮（自动渲染）。
                    // 收藏放在自定义布局首位，确保 SystemUI 的有限按钮槽位优先显示
                    // “我喜欢”；翻译仍保留在布局中，供 Bridge 按 command 识别并接管。
                    java.util.List<CommandButton> layout = new java.util.ArrayList<>(3);
                    layout.add(new CommandButton.Builder()
                            .setSessionCommand(CMD_TOGGLE_FAVORITE)
                            .setDisplayName("收藏")
                            .setIconResId(isFavorited ? favoriteOnIcon : favoriteOffIcon)
                            .setEnabled(true)
                            .build());
                    layout.add(new CommandButton.Builder()
                            .setSessionCommand(CMD_TOGGLE_DESKTOP_LYRIC)
                            .setDisplayName("桌面歌词")
                            .setIconResId(desktopLyricEnabled ? desktopLyricOnIcon : desktopLyricOffIcon)
                            .setEnabled(true)
                            .build());
                    if (hasTranslation) {
                        layout.add(new CommandButton.Builder()
                                .setSessionCommand(CMD_TOGGLE_TRANSLATION)
                                .setDisplayName("歌词翻译")
                                .setIconResId(translationIconResId)
                                .setEnabled(true)
                                .build());
                    }
                    mediaSession.setCustomLayout(layout);
                    // MD3Music fork: 自定义按钮 layout 变化不会自动重渲染 now playing 通知，
                    // 需让承载服务按最新 layout 强制刷新一次（见 MediaSessionService.refreshNotification）。
                    MediaSessionService host = sSessionHost;
                    if (host != null) {
                        host.refreshNotification(mediaSession);
                    }
                } catch (Exception e) {
                    Log.w("AudioFocusFork", "applySessionCustomActions failed: " + e);
                }
            });
        } catch (Exception e) {
            Log.w("AudioFocusFork", "applySessionCustomActions dispatch failed: " + e);
        }
    }

    /// ExoPlayer 必须在创建它的 Looper 线程访问，先派发到 player 所在线程执行。
    private void applySessionTitleArtistAndLyricInfo(
            final String expectedMediaId,
            final long generation,
            final String title,
            final String artist,
            final String lyricInfo,
            final String btTitle,
            final String btArtist) {
        try {
            final androidx.media3.common.Player p = player;
            if (p == null) return;
            Handler handler = new Handler(p.getApplicationLooper());
            if (!registerExternalMetadataGeneration(generation)) return;
            handler.post(() -> doApplySessionTitleArtistAndLyricInfo(
                    expectedMediaId, generation, title, artist, lyricInfo, btTitle, btArtist, 0));
        } catch (Exception e) {
            Log.w("AudioFocusFork", "applySessionTitleArtistAndLyricInfo dispatch failed: " + e);
        }
    }

    /// 在 player 线程一次性提交 title/artist + extras.lyricInfo。
    /// 跳过逻辑：仅当稳定 title/artist 与 lyricInfo 均未变化才 return。
    private void doApplySessionTitleArtistAndLyricInfo(
            String expectedMediaId,
            long generation,
            String title,
            String artist,
            String lyricInfo,
            String btTitle,
            String btArtist,
            int retryCount) {
        try {
            if (!isExternalMetadataGenerationCurrent(generation)) return;
            MediaItem cur = player.getCurrentMediaItem();
            if (cur == null) {
                deferSessionMetadataUpdate(
                        expectedMediaId, generation, title, artist, lyricInfo, btTitle, btArtist,
                        retryCount);
                return;
            }
            if (!matchesExpectedMediaItem(cur, expectedMediaId, title, artist)) {
                deferSessionMetadataUpdate(
                        expectedMediaId, generation, title, artist, lyricInfo, btTitle, btArtist,
                        retryCount);
                return;
            }
            MediaMetadata m = cur.mediaMetadata;
            String curTitle = m.title != null ? m.title.toString() : null;
            String curArtist = m.artist != null ? m.artist.toString() : null;
            String writeTitle = (btTitle != null && !btTitle.isEmpty()) ? btTitle : title;
            String writeArtist = (btArtist != null && !btArtist.isEmpty()) ? btArtist : artist;
            android.os.Bundle currentExtras = m.extras;
            String currentLyric = currentExtras != null
                    ? currentExtras.getString(SESSION_LYRIC_INFO_KEY) : null;
            String incomingLyric = (lyricInfo == null || lyricInfo.isEmpty()) ? null : lyricInfo;

            boolean titleChanged =
                    !(equalsOrBothNull(curTitle, writeTitle) && equalsOrBothNull(curArtist, writeArtist));
            boolean lyricChanged = !((incomingLyric == null && currentLyric == null)
                    || (incomingLyric != null && incomingLyric.equals(currentLyric)));
            // MD3Music fork（CarWith）：逐句歌词变化也算进 changed 判定。Kotlin 侧
            // 每换一句推 updateCarLyricLine → requestCarLyricResubmit 用原值再提交，
            // 若只看 title/lyricInfo 会被上面的去重吞掉，车机永远收不到逐句更新。
            // 比较基准是「上次真正提交进 extras」的值而非 sCarLyricLine 现值：
            // 内容没变的 tick 依旧跳过（防 Binder 风暴），连接态翻转或换句必重发。
            String carLineNow = sCarLyricLine == null ? "" : sCarLyricLine;
            boolean carStateChanged =
                    sCarWithConnected != sLastCommittedCarConnected
                            || (sCarWithConnected && !carLineNow.equals(sLastCommittedCarLine));
            if (!titleChanged && !lyricChanged && !carStateChanged) return;

            MediaMetadata.Builder mb = m.buildUpon();
            if (writeTitle != null && !writeTitle.isEmpty()) mb.setTitle(writeTitle);
            if (writeArtist != null && !writeArtist.isEmpty()) mb.setArtist(writeArtist);
            // MD3Music fork（CarWith）：逐句重发也不许「空手」——本份没带 artwork 时
            // 按 mediaId 用缓存补回上一张，否则主机收到这份会把封面冲掉（mediaId
            // 变了不补）。已在 item 自带 artworkData 的情况下 buildUpon 原样保留，
            // 无需处理。
            if (sCarWithConnected && m.artworkData == null
                    && cur.mediaId != null && cur.mediaId.equals(sCarArtCacheMediaId)
                    && sCarArtCacheJpeg != null) {
                mb.setArtworkData(sCarArtCacheJpeg, MediaMetadata.PICTURE_TYPE_FRONT_COVER);
            }
            android.os.Bundle newExtras = currentExtras != null
                    ? new android.os.Bundle(currentExtras)
                    : new android.os.Bundle();
            if (incomingLyric == null) {
                newExtras.remove(SESSION_LYRIC_INFO_KEY);
            } else {
                newExtras.putString(SESSION_LYRIC_INFO_KEY, incomingLyric);
            }
            // MD3Music fork: Vivo 车载歌词注入（随 lyricInfo 同步写入）。
            // 无整段歌词时移除字段（铁律：不写负状态，否则车机永久退回单行）。
            String carLrc = extractCarLyricsFromLyricInfo(incomingLyric);
            if (carLrc == null || carLrc.isEmpty()) {
                newExtras.remove(UCAR_LYRICS_WHOLE);
                newExtras.remove(UCAR_LYRICS_STATUS);
                // MD3Music fork v40：能力位（support_event）不再随歌词有无增删——
                // 它描述的是 App 能力而非当前曲目内容；无歌词歌随后会由通用转换
                // 路径（LegacyConversions/MediaSessionCompat 常量）无条件补写。
            } else {
                newExtras.putString(UCAR_LYRICS_WHOLE, carLrc);
                newExtras.putLong(UCAR_LYRICS_STATUS, 0L);
            }
            // ==== MD3Music fork（CarWith）：四条歌词键与 vivo 两键合进同一次提交 ====
            // 连着：四键全写；整首为空也写空串（跳过会让车机停在上一句），
            //   超上限发空串（见 CAR_LYRICS_WHOLE_MAX_CHARS 注释：整包超限丢的
            //   是整个 metadata，不是只丢歌词）。LYRICS_STATUS 恒写 0——规格实测
            //   写 1/2/3 会被车机当「无词」直接收掉歌词，无词歌靠 WHOLE="" +
            //   LINE 空维持「不卡住」（§九 复验点 3）。连着时覆盖上面 vivo 分支
            //   的同名两键（键名相同，值以 CarWith 口径为准）。
            // 断开：删 CarWith 专有的两条键（LINE 与框架 LYRICS——vivo 语义从不写
            //   它们，删掉即清掉「连着时写过」的残留，对纯 vivo 断开态是空操作）。
            //   WHOLE/STATUS 不在这删：上面 vivo 分支刚按既有语义重算过（有词写
            //   原值、无词删），这里若再删就改变断开时的既有 vivo 行为（铁律）。
            //   断开后第一次提交完成，extras 键集合与从未连过 CarWith 完全一致。
            if (sCarWithConnected) {
                String whole = carLrc == null ? "" : carLrc;
                if (whole.length() > CAR_LYRICS_WHOLE_MAX_CHARS) whole = "";
                newExtras.putString(UCAR_LYRICS_WHOLE, whole);
                newExtras.putString(FRAMEWORK_LYRICS_KEY, whole);
                newExtras.putString(UCAR_LYRICS_LINE, carLineNow);
                newExtras.putLong(UCAR_LYRICS_STATUS, 0L);
            } else {
                newExtras.remove(UCAR_LYRICS_LINE);
                newExtras.remove(FRAMEWORK_LYRICS_KEY);
            }
            MediaMetadata updated = mb.setExtras(newExtras).build();
            // MD3Music fork（ColorOS 17 锁屏歌词协议 §7）：部分 ColorOS 上
            // MediaMetadata.Builder(existing) 会丢 bitmap 状态——封面丢失时
            // 锁屏岛可能不渲染 lyricInfo。检测到封面丢失时改用空 typed Builder
            // 按类型复制字段重建（协议口径），只补回 artworkData，不联网补封面、
            // 不用缓存封面覆盖当前歌曲。
            if (m.artworkData != null && updated.artworkData == null) {
                MediaMetadata.Builder restore = new MediaMetadata.Builder();
                if (m.title != null) restore.setTitle(m.title);
                if (m.artist != null) restore.setArtist(m.artist);
                if (m.albumTitle != null) restore.setAlbumTitle(m.albumTitle);
                if (m.albumArtist != null) restore.setAlbumArtist(m.albumArtist);
                if (m.artworkUri != null) restore.setArtworkUri(m.artworkUri);
                if (m.displayTitle != null) restore.setDisplayTitle(m.displayTitle);
                if (m.subtitle != null) restore.setSubtitle(m.subtitle);
                if (m.description != null) restore.setDescription(m.description);
                if (m.genre != null) restore.setGenre(m.genre);
                if (m.composer != null) restore.setComposer(m.composer);
                if (m.writer != null) restore.setWriter(m.writer);
                if (m.trackNumber != null) restore.setTrackNumber(m.trackNumber);
                if (m.discNumber != null) restore.setDiscNumber(m.discNumber);
                if (m.durationMs != null) restore.setDurationMs(m.durationMs);
                if (m.mediaType != null) restore.setMediaType(m.mediaType);
                if (writeTitle != null && !writeTitle.isEmpty()) restore.setTitle(writeTitle);
                if (writeArtist != null && !writeArtist.isEmpty()) restore.setArtist(writeArtist);
                restore.setExtras(newExtras);
                restore.setArtworkData(m.artworkData, MediaMetadata.PICTURE_TYPE_FRONT_COVER);
                updated = restore.build();
            }
            // 日志放在封面重建**之后**：它记录的是最终提交给 media3 的快照，
            // 若在重建前调用，ColorOS 丢封面的场景里会打出一个 hasArt=false 的
            // 旧值，与真正提交的内容不符（上面重建分支正是为此存在）。
            logSessionMetadataStage(
                    carStateChanged && !titleChanged && !lyricChanged
                            ? "lyric-only" : "title-artist-lyric",
                    generation, expectedMediaId, writeTitle, updated);
            player.replaceMediaItem(
                    player.getCurrentMediaItemIndex(),
                    cur.buildUpon().setMediaMetadata(updated).build());
            sLastCommittedCarConnected = sCarWithConnected;
            sLastCommittedCarLine = sCarWithConnected ? carLineNow : "";
            if (carStateChanged && !titleChanged && !lyricChanged) {
                // 仅歌词行/连接态变化：media3 的 MediaMetadata.equals 不比 extras
                // （stub 里 legacyLyricInfo 的专门对比就是为此加的），这类提交不会
                // 触发 onMediaMetadataChanged → legacy 去重把整次吞掉，legacy 控制
                // 器（CarWith 主机）永远不重读。必须强制补发一次；断开翻转时同样
                // 需要这一次，负责把连着时写进 framework 顶层的 LINE/LYRICS 残留
                // 冲掉（WHOLE/STATUS 按 vivo 既有语义由 vivo 分支自行处理）。
                forceLegacyMetadataBroadcast();
            }
            Log.d("AudioFocusFork", "doApplySessionTitleArtistAndLyricInfo OK hasLyricInfo="
                    + (incomingLyric != null)
                    + " titleChanged=" + titleChanged + " lyricChanged=" + lyricChanged
                    + " carStateChanged=" + carStateChanged);
        } catch (Exception e) {
            Log.w("AudioFocusFork", "doApplySessionTitleArtistAndLyricInfo failed: " + e);
        }
    }

    private void deferSessionMetadataUpdate(
            String expectedMediaId,
            long generation,
            String title,
            String artist,
            String lyricInfo,
            String btTitle,
            String btArtist,
            int retryCount) {
        if (retryCount >= 12 || !isExternalMetadataGenerationCurrent(generation)) {
            Log.i("AudioFocusFork", "drop deferred lyricInfo after retries=" + retryCount);
            return;
        }
        pendingSessionMetadataUpdate = new PendingSessionMetadataUpdate(
                expectedMediaId, generation, title, artist, lyricInfo, btTitle, btArtist, retryCount);
        PendingSessionMetadataUpdate expected = pendingSessionMetadataUpdate;
        Log.i("AudioFocusFork", "deferred lyricInfo retry=" + retryCount);
        Handler handler = new Handler(player.getApplicationLooper());
        handler.postDelayed(() -> {
            if (pendingSessionMetadataUpdate != expected) return;
            pendingSessionMetadataUpdate = null;
            doApplySessionTitleArtistAndLyricInfo(
                    expected.expectedMediaId, expected.generation, expected.title, expected.artist,
                    expected.lyricInfo, expected.btTitle, expected.btArtist,
                    expected.retryCount + 1);
        }, 120L);
    }

    private static final class PendingSessionMetadataUpdate {
        final String expectedMediaId;
        final long generation;
        final String title;
        final String artist;
        final String lyricInfo;
        final String btTitle;
        final String btArtist;
        final int retryCount;

        PendingSessionMetadataUpdate(
                String expectedMediaId,
                long generation,
                String title,
                String artist,
                String lyricInfo,
                String btTitle,
                String btArtist,
                int retryCount) {
            this.expectedMediaId = expectedMediaId;
            this.generation = generation;
            this.title = title;
            this.artist = artist;
            this.lyricInfo = lyricInfo;
            this.btTitle = btTitle;
            this.btArtist = btArtist;
            this.retryCount = retryCount;
        }
    }

    /// 在 player 所在线程执行「替换当前 MediaItem 的 MediaMetadata」。
    private void doApplySessionMetadata(
            String expectedMediaId,
            long generation,
            String title,
            String artist,
            Bitmap art,
            String artUri,
            Runnable onApplied) {
        try {
            if (!isExternalMetadataGenerationCurrent(generation)) return;
            MediaItem cur = player.getCurrentMediaItem();
            if (cur == null) return;
            if (!matchesExpectedMediaItem(cur, expectedMediaId, title, artist)) {
                logDiscardedIdentity("artwork", cur, expectedMediaId);
                return;
            }
            int index = player.getCurrentMediaItemIndex();
            MediaMetadata.Builder mb = cur.mediaMetadata.buildUpon();
            if (title != null && !title.isEmpty()) mb.setTitle(title);
            if (artist != null && !artist.isEmpty()) mb.setArtist(artist);
            // MD3Music fork v50：红心回显——岛读 metadata RATING 的 heart 位点亮红心
            // 按钮（岛端 c0.l0；melodist/YTM 补丁同款）。null=未知时不写。
            if (sVivoFavHeart != null) {
                mb.setOverallRating(new androidx.media3.common.HeartRating(sVivoFavHeart));
            }
            // MD3Music fork：注入 artworkUri（Lyricon autoSync / 外部读取封面用），
            // 通知栏封面仍用 artworkData（bitmap，稳定，避免 artUri 异步加载闪烁）。
            if (artUri != null && !artUri.isEmpty()) {
                mb.setArtworkUri(android.net.Uri.parse(artUri));
            }
            if (art != null) {
                // MD3Music fork：bitmap 可能已被 AudioPlaybackService.onDestroy 回收
                // （服务被拒自停重建），此时跳过封面位图，仅保留 title/artist，避免
                // "Can't compress a recycled bitmap" 异常导致整次注入失败。
                if (art.isRecycled()) {
                    Log.w("AudioFocusFork", "applySessionMetadata: art recycled, skip artwork");
                } else {
                ByteArrayOutputStream baos = new ByteArrayOutputStream();
                art.compress(Bitmap.CompressFormat.JPEG, 90, baos);
                mb.setArtworkData(baos.toByteArray(), MediaMetadata.PICTURE_TYPE_FRONT_COVER);
                // MD3Music fork（CarWith）：封面按 mediaId 缓存（仅连着车机时留档，
                // 断开不缓存、不残留）。逐句重发有些一次不带 artwork，主机收到会
                // 冲掉封面（规格 §一 封面段第 5 点）——同一首用这一张补回去。
                if (sCarWithConnected) {
                    sCarArtCacheMediaId = cur.mediaId;
                    sCarArtCacheJpeg = baos.toByteArray();
                }
                }
            } else if (sCarWithConnected
                    && cur.mediaMetadata.artworkData == null
                    && cur.mediaId != null
                    && cur.mediaId.equals(sCarArtCacheMediaId)
                    && sCarArtCacheJpeg != null) {
                // 本份 metadata 不带 artwork 且不是「item 原本自带」——同一首用缓存
                // 补回上一张；mediaId 变了不补（新歌封面由注入链自己带来）。
                mb.setArtworkData(sCarArtCacheJpeg, MediaMetadata.PICTURE_TYPE_FRONT_COVER);
            }
            // 封面和循环模式一次发布，保留已写入的歌词和其他扩展字段。
            android.os.Bundle originalExtras = cur.mediaMetadata.extras;
            android.os.Bundle loopExtras = originalExtras == null
                    ? new android.os.Bundle() : new android.os.Bundle(originalExtras);
            loopExtras.putLong(VMM_KEY_LOOP_MODE,
                    sVivoLoopMode >= 1 ? sVivoLoopMode
                    : player.getShuffleModeEnabled() ? 3
                    : player.getRepeatMode() == androidx.media3.common.Player.REPEAT_MODE_ONE ? 2 : 1);
            MediaMetadata committedArt = mb.setExtras(loopExtras).build();
            logSessionMetadataStage(
                    "artwork", generation, expectedMediaId, title, committedArt);
            player.replaceMediaItem(index,
                    cur.buildUpon().setMediaMetadata(committedArt).build());
            Log.d("AudioFocusFork", "applySessionMetadata OK title=" + title + " art=" + (art != null)
                    + " onMainThread=" + (Thread.currentThread() == Looper.getMainLooper().getThread()));
            if (onApplied != null) {
                try {
                    onApplied.run();
                } catch (Exception e) {
                    Log.w("AudioFocusFork", "applySessionMetadata onApplied failed: " + e);
                }
            }
        } catch (Exception e) {
            Log.w("AudioFocusFork", "applySessionMetadata failed: " + e);
        }
    }

    private void setAudioAttributes(int contentType, int flags, int usage) {
        AudioAttributes.Builder builder = new AudioAttributes.Builder();
        builder.setContentType(contentType);
        builder.setFlags(flags);
        builder.setUsage(usage);
        //builder.setAllowedCapturePolicy((Integer)json.get("allowedCapturePolicy"));
        AudioAttributes audioAttributes = builder.build();
        if (processingState == ProcessingState.loading) {
            // audio attributes should be set either before or after loading to
            // avoid an ExoPlayer glitch.
            pendingAudioAttributes = audioAttributes;
        } else {
            // MD3Music fork: handleAudioFocus=true 让 Media3 请求音频焦点。
            // 系统自动 duck（VolumeShaper）只发生在无焦点管理的播放器上；
            // Media3 接管后原始焦点事件经 AudioFocusManager 转发给 Dart 三模式决策。
            player.setAudioAttributes(audioAttributes, true);
            audioFocusManaged = true;
        }
    }

    private void audioEffectSetEnabled(String type, boolean enabled) {
        audioEffectsMap.get(type).setEnabled(enabled);
    }

    private void loudnessEnhancerSetTargetGain(double targetGain) {
        int targetGainMillibels = (int)Math.round(targetGain * 100.0); // target gain needs to be provided in milliBel, the user provides the value in deciBel
        ((LoudnessEnhancer)audioEffectsMap.get("AndroidLoudnessEnhancer")).setTargetGain(targetGainMillibels);
    }

    private Map<String, Object> equalizerAudioEffectGetParameters() {
        Equalizer equalizer = (Equalizer)audioEffectsMap.get("AndroidEqualizer");
        ArrayList<Object> rawBands = new ArrayList<>();
        for (short i = 0; i < equalizer.getNumberOfBands(); i++) {
            rawBands.add(mapOf(
                "index", i,
                "lowerFrequency", (double)equalizer.getBandFreqRange(i)[0] / 1000.0, // returns a value in milliHertz, we want Hertz
                "upperFrequency", (double)equalizer.getBandFreqRange(i)[1] / 1000.0, // returns a value in milliHertz, we want Hertz
                "centerFrequency", (double)equalizer.getCenterFreq(i) / 1000.0, // returns a value in milliHertz, we want Hertz
                "gain", equalizer.getBandLevel(i) / 100.0 // returns a value in milliBel, we want deciBel
            ));
        }
        return mapOf(
            "parameters", mapOf(
                "minDecibels", equalizer.getBandLevelRange()[0] / 100.0, // returns a value in milliBel, we want deciBel
                "maxDecibels", equalizer.getBandLevelRange()[1] / 100.0, // returns a value in milliBel, we want deciBel
                "bands", rawBands
            )
        );
    }

    private void equalizerBandSetGain(int bandIndex, double gain) {
        ((Equalizer)audioEffectsMap.get("AndroidEqualizer")).setBandLevel((short)bandIndex, (short)(Math.round(gain * 100.0))); // target gain needs to be provided in milliBel, the user provides the value in deciBel
    }

    /// Creates an event based on the current state.
    private Map<String, Object> createPlaybackEvent() {
        final Map<String, Object> event = new HashMap<String, Object>();
        Long duration = getDuration() == C.TIME_UNSET ? null : (1000 * getDuration());
        bufferedPosition = player != null ? player.getBufferedPosition() : 0L;
        event.put("processingState", processingState.ordinal());
        event.put("updatePosition", 1000 * updatePosition);
        event.put("updateTime", updateTime);
        event.put("bufferedPosition", 1000 * Math.max(updatePosition, bufferedPosition));
        event.put("icyMetadata", collectIcyMetadata());
        event.put("duration", duration);
        event.put("currentIndex", currentIndex);
        event.put("androidAudioSessionId", audioSessionId);
        event.put("errorCode", errorCode);
        event.put("errorMessage", errorMessage);
        return event;
    }

    // Broadcast the pending playback event if it was set.
    private void broadcastPendingPlaybackEvent() {
        if (pendingPlaybackEvent != null) {
            eventChannel.success(pendingPlaybackEvent);
            pendingPlaybackEvent = null;
        }
    }

    // Set a pending playback event that should be broadcast at
    // a later time. If we're in a Flutter method call, it will
    // be broadcast just before that method call returns. If
    // we're in an asynchronous callback, it is up to the caller
    // to eventually broadcast that event via
    // broadcastPendingPlaybackEvent.
    //
    // If this is called multiple times before
    // broadcastPendingPlaybackEvent, only the last event is
    // broadcast.
    private void enqueuePlaybackEvent() {
        pendingPlaybackEvent = createPlaybackEvent();
    }

    // Broadcasts a new event immediately.
    private void broadcastImmediatePlaybackEvent() {
        enqueuePlaybackEvent();
        broadcastPendingPlaybackEvent();
    }

    private Map<String, Object> collectIcyMetadata() {
        final Map<String, Object> icyData = new HashMap<>();
        if (icyInfo != null) {
            final Map<String, String> info = new HashMap<>();
            info.put("title", icyInfo.title);
            info.put("url", icyInfo.url);
            icyData.put("info", info);
        }
        if (icyHeaders != null) {
            final Map<String, Object> headers = new HashMap<>();
            headers.put("bitrate", icyHeaders.bitrate);
            headers.put("genre", icyHeaders.genre);
            headers.put("name", icyHeaders.name);
            headers.put("metadataInterval", icyHeaders.metadataInterval);
            headers.put("url", icyHeaders.url);
            headers.put("isPublic", icyHeaders.isPublic);
            icyData.put("headers", headers);
        }
        return icyData;
    }

    private long getCurrentPosition() {
        if (processingState == ProcessingState.idle || processingState == ProcessingState.loading) {
            long pos = player.getCurrentPosition();
            if (pos < 0) pos = 0;
            return pos;
        } else if (seekPos != null && seekPos != C.TIME_UNSET) {
            return seekPos;
        } else {
            return player.getCurrentPosition();
        }
    }

    private long getDuration() {
        if (processingState == ProcessingState.idle || processingState == ProcessingState.loading || player == null) {
            return C.TIME_UNSET;
        } else {
            return player.getDuration();
        }
    }

    private void sendError(int errorCode, String errorMsg, Object details) {
        sendError(errorCode, errorMsg, details, true);
    }

    private void sendError(int errorCode, String errorMsg, Object details, boolean switchToIdle) {
        eventChannel.error(String.valueOf(errorCode), errorMsg, details);
        this.errorCode = errorCode;
        this.errorMessage = errorMsg;
        if (switchToIdle) {
            processingState = ProcessingState.idle;
        }
        broadcastImmediatePlaybackEvent();
        if (prepareResult != null) {
            prepareResult.error(String.valueOf(errorCode), errorMsg, details);
            prepareResult = null;
        }
    }

    private String getLowerCaseExtension(Uri uri) {
        // Until ExoPlayer provides automatic detection of media source types, we
        // rely on the file extension. When this is absent, as a temporary
        // workaround we allow the app to supply a fake extension in the URL
        // fragment. e.g.  https://somewhere.com/somestream?x=etc#.m3u8
        String fragment = uri.getFragment();
        String filename = fragment != null && fragment.contains(".") ? fragment : uri.getPath();
        return filename.replaceAll("^.*\\.", "").toLowerCase();
    }

    public void play(Result result) {
        everPlayed = true;
        if (player.getPlayWhenReady()) {
            // MD3Music fork（CarWith·活跃实例认领，2026-11）：连车唤醒/冷恢复时
            // 播放器往往已经自行处于 playWhenReady=true，这里过去的 early return
            // 让 sActivePlayer 从未被赋值（spec §一 封面段第 4 点：注入全卡在
            // pending）。只在本实例真正在播且活跃位空/已失效时认领；伴唱轨永不
            // 认领；断开时不动任何既有状态（门控保证 vivo 场景行为不变）。
            if (sCarWithConnected && !silentSession) claimActiveInstanceForCarWith();
            // MD3Music fork（issue #254 · 恢复播放无效的粘滞态）：pwr=true **不等于**
            // 「真的在播」，也**不能**用 playbackSuppressionReason 判断。
            //
            // 真机时间线（SU8M / Android 8.0 / MT6737M，2026-11-28）：
            //   24.285  abandonAudioFocus()   ← stop() 传 IDLE 触发放弃焦点，焦点栈变空
            //   24.302  player: state=2 pwr=true        ← pwr 仍是 true
            //   24.334  startRenderers QUICK pwr=true suppression=0  ← 抑制是 NONE
            //   24.348  sink.pause()          ← 13ms 后被暂停
            //   之后 5 秒再无任何 play，直到无声
            // 也就是说状态是「pwr=true + suppression=NONE + 焦点已丢」——用前两个
            // 字段都看不出异常，而 pwr=true 又恰好命中本分支的 early return，
            // 于是再也没人 requestAudioFocus。
            //
            // 上一版按 suppression != NONE 判断，在真机上恒为假、完全没生效。
            // 正确的判据只有一个：**焦点是否真的在手**（hasAudioFocus）。
            // P1-1（F3）：判据走进程级 FocusRegistry——主播放器 / 焦点 owner 读共享
            // 焦点状态；aux 不申请焦点，不再被要求自己持焦点，避免在空转实例上
            // 反复自愈（要按两次播放 / 起了但没声）。
            // 丢焦点时补一次 setPlayWhenReady(true)：它会先走
            // AudioFocusManager.updateAudioFocus 重新申请，拿到即恢复出声；
            // 仍拿不到则退回 pwr=false，Dart 侧据此正确显示暂停。
            if (!AudioFocusManager.isAudioFocusIgnored() && !FocusRegistry.hasAudioFocusFor(this)) {
                Log.w("AudioFocusFork", "play(): audio focus lost (pwr="
                        + player.getPlayWhenReady()
                        + " suppression=" + player.getPlaybackSuppressionReason()
                        + " state=" + player.getPlaybackState()
                        + ") → re-requesting audio focus");
                player.setPlayWhenReady(true);
            }
            result.success(new HashMap<String, Object>());
            return;
        }
        // MD3Music fork（伴唱·静默会话）：伴唱播放器只出声、不进系统媒体会话。
        // 走常规路径会让 syncSingleSessionToHost 把伴奏会话设为唯一 host 会话并
        // release 主播放器的会话 —— 通知栏/媒体卡片会切成伴奏，锁屏与桌面歌词错位。
        // 因此这里既不改写 sActivePlayer，也不构建/收敛 MediaSession。
        if (silentSession) {
            if (playResult != null) {
                playResult.success(new HashMap<String, Object>());
            }
            playResult = result;
            player.setPlayWhenReady(true);
            updatePosition();
            if (processingState == ProcessingState.completed && playResult != null) {
                playResult.success(new HashMap<String, Object>());
                playResult = null;
            }
            return;
        }
        // MD3Music fork: 真正开始播放时把当前实例设为活跃播放器，
        // 使封面/歌词/自定义按钮注入（updateActiveSessionMetadata 等）落到真正播放的会话，
        // 避免多播放器并存时 sActivePlayer 指向占位/最后一个创建的播放器。
        sActivePlayer = this;
        // D4：主播放器尝试认领进程级焦点 owner；aux（静默会话）不进入此路径。
        FocusRegistry.tryClaimOwner(this);
        // MD3Music fork（issue #254 · IDLE 死锁自愈）：pwr=false 且**播放器处于 IDLE**
        // 是一种必须救回来的畸形态。
        //
        // 真机死锁链（SU8M / Android 8.0，2026-11-28）：
        //   桌面系统媒体小部件发 KEYCODE_MEDIA_STOP
        //     → MediaSessionLegacyStub.onStop → player.stop()
        //     → ExoPlayer 进 IDLE + abandonAudioFocus()（焦点栈清空）
        //   此后每次 play/resume：
        //     load() 取 shouldPlayWhenReady = getPlayWhenReady() = false
        //     → setMediaSources + prepare() → BUFFERING，但 pwr 没人置 true
        //     → 本方法走到这里时 state 仍是 IDLE/BUFFERING 且 pwr=false
        //     → 只调 setPlayWhenReady(true)：IDLE 态下 updateAudioFocus 的
        //       shouldHandleAudioFocus(IDLE)=false → **不申请焦点**
        //     → 结果 requestAudioFocus 计数恒为 1、pwr=true 心跳仅 1 次，永久无声。
        //
        // 关键点：IDLE 态下单纯 setPlayWhenReady(true) 不会申请焦点，必须先
        // prepare() 把状态推出 IDLE。这里先 prepare（已 prepared 时是空操作），
        // 再 setPlayWhenReady(true)，让 updateAudioFocus 能在非 IDLE 状态下
        // 真正 requestAudioFocus。
        if (player.getPlaybackState() == Player.STATE_IDLE
                && !player.getCurrentTimeline().isEmpty()) {
            Log.w("AudioFocusFork", "play(): player is IDLE with a timeline"
                    + " → prepare() before setPlayWhenReady (issue #254)");
            try {
                player.prepare();
            } catch (RuntimeException e) {
                Log.w("AudioFocusFork", "play(): prepare from IDLE failed: " + e);
            }
        }
        // MD3Music fork v42（元数据先行）：连车唤醒等冷恢复场景，Dart 恢复早期推的
        // 元数据先于播放器实例到达（updateActiveSessionMetadata no active AudioPlayer
        // ×3 实锤），被丢后岛在窗口期弹"无信息卡片"。此处回放 pending 快照，
        // 保证会话激活前元数据已就位——岛弹卡即有歌名/封面。
        applyPendingSessionMetadataIfAny();
        // MD3Music fork（CarWith）：本实例刚成为活跃位，消费早到的逐句歌词 pending。
        if (sCarLyricResubmitPending) requestCarLyricResubmit();
        // MD3Music fork：跨fade 角色互换时本播放器的会话可能已被 syncSingleSessionToHost
        // release（从系统注销），play 时若已释放则重建，保证系统始终有当前活跃播放器的会话。
        if (createMediaSession && mediaSession == null) {
            buildAndHostMediaSession();
        }
        // MD3Music fork（方向1）：play 是权威收敛点——把本实例会话设为唯一 host 会话，
        // 其余实例的会话仅从 host 移除（不 release 播放器/会话对象），使系统只跟随本播放器。
        syncSingleSessionToHost();
        // MD3Music fork（方向2配套）：本实例刚从 standby 激活，补写按住的预加载元数据，
        // 交叉点瞬间会话标题/封面即为新歌（等不到后续 pipeline 推送）。
        reApplyHeldSessionTagMetadata();
        if (playResult != null) {
            playResult.success(new HashMap<String, Object>());
        }
        playResult = result;
        player.setPlayWhenReady(true);
        updatePosition();
        if (processingState == ProcessingState.completed && playResult != null) {
            playResult.success(new HashMap<String, Object>());
            playResult = null;
        }
    }

    public void pause() {
        cancelVolumeRamp();
        if (!player.getPlayWhenReady()) return;
        player.setPlayWhenReady(false);
        updatePosition();
        enqueuePlaybackEvent();
        if (playResult != null) {
            playResult.success(new HashMap<String, Object>());
            playResult = null;
        }
    }

    public void setVolume(final float volume) {
        // 普通音量写入（暂停淡出、新淡入起点、duck/静音恢复等）接管后取消旧斜坡。
        cancelVolumeRamp();
        player.setVolume(volume);
    }

    /** 取消进行中的原生音量斜坡（线程安全：仅主线程 Handler 调度）。 */
    private void cancelVolumeRamp() {
        volumeRampGeneration++;
        if (activeVolumeRamp != null) {
            handler.removeCallbacks(activeVolumeRamp);
            activeVolumeRamp = null;
        }
    }

    /**
     * 按 [durationMs] 分 [steps] 步从 [from] 平滑升/降到 [to]。
     * 每步直接写 ExoPlayer 音量，不再经过 Dart 平台通道；普通 setVolume /
     * pause / load / dispose 会自动取消后续步进。
     */
    private void startVolumeRamp(
            final float from,
            final float to,
            final int steps,
            final int durationMs) {
        cancelVolumeRamp();
        if (player == null) return;
        final int totalSteps = Math.max(1, steps);
        final long stepMs = Math.max(1L, durationMs / totalSteps);
        final float clampedFrom = Math.max(0f, Math.min(1f, from));
        final float clampedTo = Math.max(0f, Math.min(1f, to));
        final int generation = volumeRampGeneration;
        final int[] currentStep = {0};
        final Runnable[] holder = new Runnable[1];
        player.setVolume(clampedFrom);
        holder[0] = new Runnable() {
            @Override
            public void run() {
                if (generation != volumeRampGeneration || player == null) return;
                currentStep[0]++;
                float value = currentStep[0] >= totalSteps
                        ? clampedTo
                        : clampedFrom + (clampedTo - clampedFrom)
                                * currentStep[0] / totalSteps;
                player.setVolume(Math.max(0f, Math.min(1f, value)));
                if (currentStep[0] >= totalSteps) {
                    activeVolumeRamp = null;
                } else {
                    handler.postDelayed(this, stepMs);
                }
            }
        };
        activeVolumeRamp = holder[0];
        handler.postDelayed(holder[0], stepMs);
    }

    /**
     * MD3Music fork（音量均衡）：设置本播放器的 PCM 归一增益。
     *
     * <p>与 [setVolume] 的分工：音量是「用户音量」，只能衰减（0..1）；归一增益是
     * 「曲目间响度对齐」，可正可负，作用在解码后的 PCM 上（AudioSink 装饰器）。
     *
     * @param gainDb 目标增益（dB），正=放大、负=衰减；Dart 侧目前只把正增益交给这里
     * @param rampMs 斜坡时长，0 = 立即生效（起播前设定）
     */
    public void setNormalizationGain(final double gainDb, final int rampMs) {
        pendingNormalizationGainDb = gainDb;
        pendingNormalizationRampMs = rampMs;
        final NormalizationGainAudioSink sink = normalizationSink;
        if (sink != null) {
            sink.setNormalizationGainDb(gainDb, rampMs);
        }
    }

    /** 为原生无缝衔接的下一首预约归一增益（dB）；在曲目边界前不改当前轨。 */
    public void setNextNormalizationGain(final double gainDb) {
        pendingNextNormalizationGainDb = gainDb;
        final NormalizationGainAudioSink sink = normalizationSink;
        if (sink != null) sink.setNextNormalizationGainDb(gainDb);
    }

    /** 取消尚未消费的下一首增益预约。 */
    public void clearNextNormalizationGain() {
        pendingNextNormalizationGainDb = null;
        final NormalizationGainAudioSink sink = normalizationSink;
        if (sink != null) sink.clearNextNormalizationGainDb();
    }

    /**
     * MD3Music fork（AutoMix EQ）：设置本播放器的三频段过渡 EQ 增益（dB）。
     *
     * <p>只在 AutoMix 交叉淡化期间由 Dart 侧按进度下发；结束/中止会归零。
     * 处理器尚未创建时先记到 pendingAutomixEqDb，buildAudioSink 创建后补发。
     */
    public void setAutomixEq(final double lowDb, final double midDb, final double highDb) {
        pendingAutomixEqDb = new float[] {(float) lowDb, (float) midDb, (float) highDb};
        final AutoMixEqProcessor eq = automixEqProcessor;
        if (eq != null) {
            eq.setTarget((float) lowDb, (float) midDb, (float) highDb);
        }
    }

    /**
     * MD3Music fork（无缝衔接·跳过首尾静音）：开关每个播放器自己的 PCM 截边处理器。
     * sink 尚未创建时先记 pending，buildAudioSink 时补发。
     */
    public void setEdgeSilenceSkip(final boolean enabled) {
        pendingEdgeSilenceSkipEnabled = enabled;
        for (EdgeSilenceAudioProcessor processor : edgeSilenceProcessors) {
            processor.setEnabled(enabled);
        }
    }

    /** Gapless edge trimming reports on the audio thread; deliver on the platform thread. */
    private void onEdgeSilenceSkipped(long skippedFrames, int sampleRate) {
        if (skippedFrames <= 0 || sampleRate <= 0) return;
        final long skippedMs = Math.round(skippedFrames * 1000.0 / sampleRate);
        if (skippedMs <= 0) return;
        handler.post(() -> {
            edgeSilenceNoticeSerial++;
            edgeSilenceNoticeSkippedMs = skippedMs;
            edgeSilenceNoticePostedAtMs = SystemClock.elapsedRealtime();
            Map<String, Object> event = new HashMap<>();
            event.put("serial", edgeSilenceNoticeSerial);
            event.put("skippedMs", skippedMs);
            gaplessEventChannel.success(event);
        });
    }

    /**
     * 读取当前曲目的「源格式」（TrackGroup 中媒体轨道本身的 Format），用于歌曲信息页。
     * 与解码输出格式（AudioSink.configure 的 inputFormat）不同：源格式保留歌曲原始位深
     * （如 FLAC 24bit → bitsPerSample=24），而解码输出可能被降为 16bit。
     */
    public Map<String, Object> getSourceFormat() {
        Map<String, Object> m = new HashMap<>();
        m.put("hasData", false);
        try {
            Tracks tracks = player.getCurrentTracks();
            if (tracks != null && !tracks.getGroups().isEmpty()) {
                for (Tracks.Group group : tracks.getGroups()) {
                    if (group.getType() != C.TRACK_TYPE_AUDIO) continue;
                    Format f = group.getMediaTrackGroup().getFormat(0);
                    if (f == null) continue;
                    m.put("hasData", true);
                    m.put("sampleRate", f.sampleRate > 0 ? f.sampleRate : 0);
                    m.put("channelCount", f.channelCount > 0 ? f.channelCount : 0);
                    m.put("bitrate", f.bitrate > 0 ? f.bitrate : 0);
                    m.put("pcmEncoding", f.pcmEncoding);
                    // 编码短名（FLAC/MP3/AAC/…），供 USB 独占格式链「源文件」行展示
                    m.put("codec", codecShortName(f.sampleMimeType, f.codecs));
                    Log.i(TAG, "getSourceFormat: rate=" + f.sampleRate + " ch=" + f.channelCount
                            + " bitrate=" + f.bitrate + " pcmEnc=" + f.pcmEncoding
                            + " mime=" + f.sampleMimeType + " codec=" + m.get("codec"));
                    break;
                }
            }
        } catch (Exception e) {
            Log.e(TAG, "getSourceFormat failed: " + e.getMessage());
        }
        return m;
    }

    /**
     * sampleMimeType → 编码短名（FLAC/MP3/AAC/OPUS/…），供 UI「源文件」行展示。
     * OGG 容器内用 codecs 字符串区分 Opus/Vorbis；无法识别时回退 mime 原值。
     */
    private static String codecShortName(String mime, String codecs) {
        if (mime == null || mime.isEmpty()) return "";
        final String m = mime.toLowerCase();
        final String cs = codecs != null ? codecs.toLowerCase() : "";
        if (m.contains("flac")) return "FLAC";
        if (m.contains("mpeg") || m.contains("mp3")) return "MP3";
        if (m.contains("mp4a") || m.contains("aac")) return "AAC";
        if (m.contains("opus")) return "OPUS";
        if (m.contains("vorbis") || m.equals("audio/ogg") || m.contains("application/ogg")) {
            return cs.contains("opus") ? "OPUS" : "OGG";
        }
        if (m.contains("alac")) return "ALAC";
        if (m.contains("ape") || m.contains("monkey")) return "APE";
        if (m.contains("wav") || m.contains("wave") || m.contains("pcm")) return "WAV";
        if (m.contains("ec-3") || m.contains("ac3") || m.contains("eac3")) return "AC3";
        if (m.contains("amr")) return "AMR";
        if (m.contains("dsd") || m.contains("dsf") || m.contains("dff")) return "DSD";
        return mime;
    }

    public void setSpeed(final float speed) {
        PlaybackParameters params = player.getPlaybackParameters();
        if (params.speed == speed) return;
        player.setPlaybackParameters(new PlaybackParameters(speed, params.pitch));
        if (player.getPlayWhenReady())
            updatePosition();
        enqueuePlaybackEvent();
    }

    public void setPitch(final float pitch) {
        PlaybackParameters params = player.getPlaybackParameters();
        if (params.pitch == pitch) return;
        player.setPlaybackParameters(new PlaybackParameters(params.speed, pitch));
        enqueuePlaybackEvent();
    }

    public void setSkipSilenceEnabled(final boolean enabled) {
        player.setSkipSilenceEnabled(enabled);
    }

    public void setLoopMode(final int mode) {
        player.setRepeatMode(mode);
    }

    public void setShuffleModeEnabled(final boolean enabled) {
        player.setShuffleModeEnabled(enabled);
    }

    public void seek(final long position, final Integer index, final Result result) {
        if (processingState == ProcessingState.idle || processingState == ProcessingState.loading) {
            result.success(new HashMap<String, Object>());
            return;
        }
        abortSeek();
        seekPos = position;
        seekResult = result;
        try {
            int windowIndex = index != null ? index : player.getCurrentMediaItemIndex();
            player.seekTo(windowIndex, position);
        } catch (RuntimeException e) {
            seekResult = null;
            seekPos = null;
            throw e;
        }
    }

    public void dispose() {
        cancelVolumeRamp();
        if (processingState == ProcessingState.loading) {
            abortExistingConnection(true);
        }
        if (playResult != null) {
            playResult.success(new HashMap<String, Object>());
            playResult = null;
        }
        mediaSources.clear();
        clearAudioEffects();
        if (player != null) {
            player.release();
            player = null;
            processingState = ProcessingState.idle;
            broadcastImmediatePlaybackEvent();
        }
        eventChannel.endOfStream();
        dataEventChannel.endOfStream();
        // MD3Music fork: 注销焦点事件监听并关闭通道
        if (focusEventListener != null) {
            AudioFocusManager.removeAudioFocusEventListener(focusEventListener);
            focusEventListener = null;
        }
        // MD3Music fork（D8）：注销音频模式监听并关闭通道。
        if (modeChangedListener != null) {
            getAudioManager().removeOnModeChangedListener(modeChangedListener);
            modeChangedListener = null;
        }
        callModeEventChannel.endOfStream();
        // MD3Music fork（阶段6·收敛单一会话）：注销实例登记。
        unregisterPlayer(this);
        // P1-1：不再在 dispose 各自复位进程级焦点策略——策略由 Dart 侧在最后一个
        // AudioService dispose 时显式置回 NATIVE；这里只释放本实例持有的焦点 owner
        // 归属，避免残留指向已销毁实例。
        FocusRegistry.clearOwner(this);
        focusEventChannel.endOfStream();
        gaplessEventChannel.endOfStream();
        // MD3Music fork: 释放 MediaSession（与 player 关联）
        if (mediaSession != null) {
            mediaSession.release();
            mediaSession = null;
        }
        // MD3Music fork: 硬解状态跟着播放器一起清（避免设置页残留上一实例的「正在硬解」）
        AudioOffloadController.onPlayerReleased();
        // MD3Music fork（v35 泄漏防线）：停喂自愈静态监听按 identity 释放——
        // 静态滞留已 dispose 实例（含 context 引用）在无下次播放创建时永不释放。
        UsbAudioSinkController.clearStallRecoveryListenerIfCurrent(this);
        // MD3Music fork: 本播放器销毁后清空活跃引用，避免注入至过期会话
        if (sActivePlayer == this) {
            sActivePlayer = null;
            notifyActiveMediaSessionHost();
        }
        // MD3Music fork v43（审查 P1）：dispose 一并清 pending 元数据——
        // 单槽持有 ~1MB 位图，播放器销毁后不再有正确的消费时机，滞留即泄漏向。
        sPendingMetadata = null;
    }

    private void abortSeek() {
        if (seekResult != null) {
            try {
                seekResult.success(new HashMap<String, Object>());
            } catch (RuntimeException e) {
                // Result already sent
            }
            seekResult = null;
            seekPos = null;
        }
    }

    private void abortExistingConnection(boolean switchToIdle) {
        sendError(ERROR_ABORT, "Connection aborted", null, switchToIdle);
    }

    // Dart can't distinguish between int sizes so
    // Flutter may send us a Long or an Integer
    // depending on the number of bits required to
    // represent it.
    public static Long getLong(Object o) {
        return (o == null || o instanceof Long) ? (Long)o : Long.valueOf(((Integer)o).intValue());
    }

    @SuppressWarnings("unchecked")
    static <T> T mapGet(Object o, String key) {
        if (o instanceof Map) {
            return (T) ((Map<?, ?>)o).get(key);
        } else {
            return null;
        }
    }

    static Map<String, Object> mapOf(Object... args) {
        Map<String, Object> map = new HashMap<>();
        for (int i = 0; i < args.length; i += 2) {
            map.put((String)args[i], args[i + 1]);
        }
        return map;
    }

    static Map<String, String> castToStringMap(Map<?, ?> map) {
        if (map == null) return null;
        Map<String, String> map2 = new HashMap<>();
        for (Object key : map.keySet()) {
            map2.put((String)key, (String)map.get(key));
        }
        return map2;
    }

    enum ProcessingState {
        idle,
        loading,
        buffering,
        ready,
        completed
    }

    public class ObserverRenderer extends NoSampleRenderer {
        private long lastPosUs = 0L;
        private int consecutivePosCount = 0;

        @Override
        public void render(long positionUs, long elapsedRealtimeUs) {
            if (positionUs == lastPosUs) {
                consecutivePosCount++;
            } else {
                if (consecutivePosCount >= 3) {
                    handler.post(() -> {
                        if (updatePositionIfChanged()) {
                            broadcastImmediatePlaybackEvent();
                        }
                    });
                }
                consecutivePosCount = 0;
            }
            lastPosUs = positionUs;
        }

        @Override
        public String getName() {
            return "ObserverRenderer";
        }
    }
}
