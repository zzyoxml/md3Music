package com.ryanheise.just_audio;

import java.util.concurrent.atomic.AtomicLong;

/// MD3Music fork：会话元数据「代次」的进程级单调分配器。
///
/// 播放器随 FlutterEngine 常驻，AudioPlaybackService 却会独立销毁重建。代次若放在
/// Service 实例里自增，重建后从 0 重计就会小于播放器记住的水位，标题与封面更新
/// 会被一直拒绝，直到切过足够多首歌才恢复。
public final class SessionMetadataGeneration {
    private static final AtomicLong NEXT = new AtomicLong(0);

    private SessionMetadataGeneration() {}

    public static long next() {
        return NEXT.incrementAndGet();
    }

    /// generation <= 0 表示不限代次；等于水位是同一首歌的重复刷新，小于则为旧任务。
    static boolean isAcceptedByWatermark(long generation, long latest) {
        return generation <= 0 || generation >= latest;
    }
}
