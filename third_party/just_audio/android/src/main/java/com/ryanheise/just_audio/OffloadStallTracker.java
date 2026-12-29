package com.ryanheise.just_audio;

/**
 * MD3Music fork：offload 播放头停滞判定器（纯逻辑，不依赖 Android API，便于 JVM 单测）。
 *
 * <p>背景（issue #319）：部分机型在蓝牙 A2DP 下对 AAC-LC 做 offload 时，AudioTrack 缓冲被
 * 灌满后 HAL 停止消费且不上报播放错误，耳机完全无声。正常 offload 播放中只要还有未播数据，
 * {@code AudioTrack.getPlaybackHeadPosition()} 就会持续推进；连续一段时间纹丝不动即可判为停滞。
 */
public final class OffloadStallTracker {

    /** 连续无进展判为停滞的阈值：取 5s 既避开瞬时抖动，又避免长时间静音。 */
    static final long STALL_TIMEOUT_MS = 5_000L;

    private final long stallTimeoutMs;
    private boolean tracking;
    private long lastHeadFrames;
    private long lastProgressAtMs;

    public OffloadStallTracker() {
        this(STALL_TIMEOUT_MS);
    }

    public OffloadStallTracker(long stallTimeoutMs) {
        this.stallTimeoutMs = stallTimeoutMs;
    }

    /**
     * 喂入一次采样并返回是否判定停滞。
     *
     * @param shouldMonitor 当前是否满足「offload 正在播放、AudioTrack 处于 PLAYING、非 EOS 阶段
     *                      且仍有待播数据」；不满足时清空基准，暂停/缓冲/EOS 等待均不误判
     * @param headFrames    当前播放头帧位置
     * @param nowMs         单调时钟毫秒（如 {@code SystemClock.elapsedRealtime()}）
     */
    public boolean update(boolean shouldMonitor, long headFrames, long nowMs) {
        if (!shouldMonitor) {
            reset();
            return false;
        }
        if (!tracking || headFrames != lastHeadFrames || nowMs < lastProgressAtMs) {
            tracking = true;
            lastHeadFrames = headFrames;
            lastProgressAtMs = nowMs;
            return false;
        }
        return nowMs - lastProgressAtMs >= stallTimeoutMs;
    }

    public void reset() {
        tracking = false;
        lastHeadFrames = 0L;
        lastProgressAtMs = 0L;
    }
}
