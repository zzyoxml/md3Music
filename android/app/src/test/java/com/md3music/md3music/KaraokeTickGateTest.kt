package com.md3music.md3music

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class KaraokeTickGateTest {
    @Test
    fun activePlayingOnScreenSchedulesTick() {
        assertTrue(
            KaraokeTickGate.shouldSchedule(
                karaokeActive = true,
                karaokePaused = false,
                screenOn = true,
            )
        )
    }

    @Test
    fun screenOffStopsTickEvenWhenPlaying() {
        assertFalse(
            KaraokeTickGate.shouldSchedule(
                karaokeActive = true,
                karaokePaused = false,
                screenOn = false,
            )
        )
    }

    @Test
    fun pausedOrInactiveNeverSchedules() {
        assertFalse(
            KaraokeTickGate.shouldSchedule(
                karaokeActive = true,
                karaokePaused = true,
                screenOn = true,
            )
        )
        assertFalse(
            KaraokeTickGate.shouldSchedule(
                karaokeActive = false,
                karaokePaused = false,
                screenOn = true,
            )
        )
    }
}