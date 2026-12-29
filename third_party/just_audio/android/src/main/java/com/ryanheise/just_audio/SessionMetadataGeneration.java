package com.ryanheise.just_audio;

import java.util.concurrent.atomic.AtomicLong;

/// MD3Music fork v71：会话元数据「代次」的进程级单调分配器。
///
/// 代次只允许由这里发放，不得放在 `AudioPlaybackService` 实例字段里自增：
/// 播放器 `AudioPlayer` / `latestExternalMetadataGeneration` 随 FlutterEngine
/// 在进程内常驻，而 `AudioPlaybackService` 会被系统或 idle keepalive 独立销毁重建。
/// 若重建后的 Service 从 0 重新计数（1、2、3…），会长期小于播放器侧的旧水位，
/// `registerExternalMetadataGeneration` 会静默拒绝 prewrite / 封面位图注入 /
/// lyricInfo 刷新，直到服务侧计数重新追平旧水位——表现就是「偶发不补传 MediaSession 封面，
/// 手动切歌几次后才恢复」。
///
/// 进程内严格递增即可同时满足：
/// 1. Service 重建后领取到的代次必然大于旧水位，新请求不会被误拒；
/// 2. 旧歌迟到的任务仍携带更小的代次，被 `isAcceptedByWatermark` 拒掉（v69/v70 回闪防线不变）。
public final class SessionMetadataGeneration {

    private static final AtomicLong NEXT = new AtomicLong(0);

    private SessionMetadataGeneration() {}

    /// 领取下一个代次：进程内严格递增、只增不减（进程重启自然归零，此时播放器水位也是 0）。
    public static long next() {
        return NEXT.incrementAndGet();
    }

    /// 代次守卫判定（与 `AudioPlayer.registerExternalMetadataGeneration` 同口径）：
    /// - `generation <= 0`：历史特例（不限代次，如 requestCarLyricResubmit / 无活跃播放器时的 -1）；
    /// - 否则仅接受 `generation >= latest`：等号表示同一代次内的重复刷新/补全，小于水位视为旧任务丢弃。
    public static boolean isAcceptedByWatermark(long generation, long latest) {
        return generation <= 0 || generation >= latest;
    }
}