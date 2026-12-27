package com.kupod.musicdisk

import kotlin.math.PI
import kotlin.math.pow
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LoudnessMeterTest {

    private fun LoudnessMeter.sine(rate: Int, channels: Int, dbfs: Double, seconds: Int) {
        val amplitude = 10.0.pow(dbfs / 20)
        for (i in 0 until rate * seconds) {
            val v = amplitude * sin(2 * PI * 1000 * i / rate)
            repeat(channels) { add(v) }
        }
    }

    /** EBU Tech 3341 第 1、2 項：立體聲 1kHz 正弦波的響度等於其 dBFS。 */
    @Test
    fun stereoSineMatchesReferenceAtCommonSampleRates() {
        for (rate in listOf(44100, 48000, 96000)) {
            for (level in listOf(-23.0, -33.0)) {
                val meter = LoudnessMeter(rate, 2)
                meter.sine(rate, 2, level, 20)
                val result = meter.result()!!
                assertEquals("$rate Hz", level, result.lufs, 0.1)
                assertEquals(level, result.peakDb, 0.1)
            }
        }
    }

    /** EBU Tech 3341 第 3 項：前後的安靜段落由相對門限排除。 */
    @Test
    fun quietPassagesAreGated() {
        val meter = LoudnessMeter(48000, 2)
        meter.sine(48000, 2, -36.0, 10)
        meter.sine(48000, 2, -23.0, 60)
        meter.sine(48000, 2, -36.0, 10)
        assertEquals(-23.0, meter.result()!!.lufs, 0.1)
    }

    /** 單聲道的能量只有立體聲的一半。 */
    @Test
    fun monoIsThreeDbLower() {
        val meter = LoudnessMeter(44100, 1)
        meter.sine(44100, 1, -20.0, 10)
        assertEquals(-23.0, meter.result()!!.lufs, 0.1)
    }

    @Test
    fun silenceAndTooShortAudioHaveNoLoudness() {
        val silent = LoudnessMeter(44100, 2)
        repeat(44100 * 4) { silent.add(0.0) }
        assertNull(silent.result())

        val short = LoudnessMeter(44100, 2)
        repeat(44100 / 5) { short.add(0.5) }
        assertNull(short.result())
    }
}
