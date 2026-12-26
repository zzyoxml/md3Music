package com.ryanheise.just_audio;

import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

/** 会话元数据代次进程级分配器单元测试（Service 重建不回退 / 旧任务仍被拒）。 */
public class SessionMetadataGenerationTest {

  @Test
  public void nextIsStrictlyIncreasingAcrossServiceRecreation() {
    long first = SessionMetadataGeneration.next();
    long second = SessionMetadataGeneration.next();
    long third = SessionMetadataGeneration.next();
    assertTrue(first < second);
    assertTrue(second < third);

    // 模拟 AudioPlaybackService 被销毁重建：新实例必须领取到比旧水位更大的代次，
    // 而不是从 0/1 重新计数被 registerExternalMetadataGeneration 永久拒绝。
    long afterServiceRecreate = SessionMetadataGeneration.next();
    assertTrue(afterServiceRecreate > third);
    assertTrue(SessionMetadataGeneration.isAcceptedByWatermark(afterServiceRecreate, third));
  }

  @Test
  public void staleGenerationRejectedWhileEqualAndNewerAccepted() {
    long latest = 5;
    // 旧 Service 实例第一次通知发出的 gen=1：小于播放器侧旧水位 → 拒绝（本 bug 的形态）
    assertFalse(SessionMetadataGeneration.isAcceptedByWatermark(1, latest));
    // 同一代次内的重复刷新/补全放行
    assertTrue(SessionMetadataGeneration.isAcceptedByWatermark(latest, latest));
    // 新歌代次严格更大 → 放行
    assertTrue(SessionMetadataGeneration.isAcceptedByWatermark(latest + 1, latest));
  }

  @Test
  public void nonPositiveGenerationKeepsLegacyBypass() {
    // 历史特例：0（requestCarLyricResubmit）与 -1（无活跃播放器）保持直接放行
    assertTrue(SessionMetadataGeneration.isAcceptedByWatermark(0, 100));
    assertTrue(SessionMetadataGeneration.isAcceptedByWatermark(-1, 100));
  }
}