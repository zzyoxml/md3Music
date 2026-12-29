package com.ryanheise.just_audio;

import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

/**
 * {@link OffloadStallTracker} 纯逻辑单测（issue #319：offload 灌满缓冲后 HAL 停读静默）。
 */
public class OffloadStallTrackerTest {

    @Test
    public void progressingHeadNeverStalls() {
        OffloadStallTracker tracker = new OffloadStallTracker();
        for (int second = 0; second <= 60; second++) {
            assertFalse(tracker.update(true, second * 44100L, second * 1000L));
        }
    }

    @Test
    public void continuousZeroProgressTriggersAtTimeout() {
        OffloadStallTracker tracker = new OffloadStallTracker();
        long timeout = OffloadStallTracker.STALL_TIMEOUT_MS;
        assertFalse(tracker.update(true, 1024L, 0L));
        assertFalse(tracker.update(true, 1024L, timeout - 1L));
        assertTrue(tracker.update(true, 1024L, timeout));
    }

    @Test
    public void headAdvanceResetsStallClock() {
        OffloadStallTracker tracker = new OffloadStallTracker();
        long timeout = OffloadStallTracker.STALL_TIMEOUT_MS;
        assertFalse(tracker.update(true, 0L, 0L));
        assertFalse(tracker.update(true, 0L, timeout - 1000L));
        // 播放头推进一点后再次停住：应从最后一次推进时刻重新计时，而非沿用首次采样时刻。
        assertFalse(tracker.update(true, 2048L, timeout - 500L));
        assertFalse(tracker.update(true, 2048L, timeout - 500L + timeout - 1L));
        assertTrue(tracker.update(true, 2048L, timeout - 500L + timeout));
    }

    @Test
    public void pauseOrEosWaitResetsBaseline() {
        OffloadStallTracker tracker = new OffloadStallTracker();
        long timeout = OffloadStallTracker.STALL_TIMEOUT_MS;
        assertFalse(tracker.update(true, 512L, 0L));
        assertFalse(tracker.update(true, 512L, timeout - 1000L));
        // 暂停 / EOS 排入 / 非 offload 态（shouldMonitor=false）不累计停滞。
        assertFalse(tracker.update(false, 512L, timeout - 500L));
        assertFalse(tracker.update(true, 512L, timeout + 10_000L));
        assertFalse(tracker.update(true, 512L, timeout + 10_000L + timeout - 1L));
        assertTrue(tracker.update(true, 512L, timeout + 10_000L + timeout));
    }

    @Test
    public void clockRollbackDoesNotImmediatelyFalseTrigger() {
        OffloadStallTracker tracker = new OffloadStallTracker();
        long timeout = OffloadStallTracker.STALL_TIMEOUT_MS;
        assertFalse(tracker.update(true, 100L, 20_000L));
        assertFalse(tracker.update(true, 100L, 10_000L));
        assertFalse(tracker.update(true, 100L, 10_000L + timeout - 1L));
        assertTrue(tracker.update(true, 100L, 10_000L + timeout));
    }

    @Test
    public void resetClearsLatchedObservation() {
        OffloadStallTracker tracker = new OffloadStallTracker();
        long timeout = OffloadStallTracker.STALL_TIMEOUT_MS;
        assertFalse(tracker.update(true, 0L, 0L));
        assertTrue(tracker.update(true, 0L, timeout));
        tracker.reset();
        assertFalse(tracker.update(true, 0L, timeout + 1L));
    }
}
