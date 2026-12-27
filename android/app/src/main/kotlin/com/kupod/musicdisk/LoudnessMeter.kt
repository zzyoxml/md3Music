package com.kupod.musicdisk

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.pow
import kotlin.math.tan

/**
 * ITU-R BS.1770 / EBU R128 整曲響度（integrated LUFS）與取樣峰值。
 *
 * 逐格餵入、只留每 100ms 的能量，整首歌不必放進記憶體。
 */
class LoudnessMeter(sampleRate: Int, private val channels: Int) {

    /** [lufs] 為整曲響度；[peakDb] 為取樣峰值（dBFS）。 */
    data class Result(val lufs: Double, val peakDb: Double)

    // K 加權兩級濾波，係數依取樣率即時推導（標準只列出 48kHz 的數值）。
    private val shelf = shelfCoefficients(sampleRate)
    private val highPass = highPassCoefficients(sampleRate)
    private val state = DoubleArray(channels * 4)
    private val weights = DoubleArray(channels) { channelWeight(it, channels) }

    private val stepFrames = sampleRate / 10
    private val steps = ArrayList<Double>(3000)
    private var stepEnergy = 0.0
    private var framesInStep = 0
    private var channel = 0
    private var peak = 0.0

    init {
        require(sampleRate >= 8000 && channels > 0)
    }

    /** 依聲道交錯順序逐一餵入 [-1, 1] 的樣本。 */
    fun add(sample: Double) {
        val magnitude = abs(sample)
        if (magnitude > peak) peak = magnitude
        val weight = weights[channel]
        if (weight > 0) {
            val base = channel * 4
            val y = filter(highPass, base + 2, filter(shelf, base, sample))
            stepEnergy += weight * y * y
        }
        if (++channel < channels) return
        channel = 0
        if (++framesInStep == stepFrames) {
            steps.add(stepEnergy / stepFrames)
            stepEnergy = 0.0
            framesInStep = 0
        }
    }

    /** 不足 400ms 或全程靜音時沒有可用的響度，回傳 null。 */
    fun result(): Result? {
        // 400ms 視窗、每 100ms 前進一次（重疊 75%）。
        val blocks = (0..steps.size - 4).map { i ->
            (steps[i] + steps[i + 1] + steps[i + 2] + steps[i + 3]) / 4
        }.filter { it > 0 && toLufs(it) > ABSOLUTE_GATE }
        if (blocks.isEmpty() || peak <= 0) return null
        val relativeGate = toLufs(blocks.average()) - 10
        val gated = blocks.filter { toLufs(it) > relativeGate }
        if (gated.isEmpty()) return null
        return Result(toLufs(gated.average()), 20 * log10(peak))
    }

    // Transposed direct form II。
    private fun filter(c: DoubleArray, at: Int, x: Double): Double {
        val y = c[0] * x + state[at]
        state[at] = c[1] * x - c[3] * y + state[at + 1]
        state[at + 1] = c[2] * x - c[4] * y
        return y
    }

    private companion object {
        const val ABSOLUTE_GATE = -70.0

        fun shelfCoefficients(sampleRate: Int): DoubleArray {
            val k = tan(PI * 1681.974450955533 / sampleRate)
            val q = 0.7071752369554196
            val vh = 10.0.pow(3.999843853973347 / 20)
            val vb = vh.pow(0.4996667741545416)
            val a0 = 1 + k / q + k * k
            return doubleArrayOf(
                (vh + vb * k / q + k * k) / a0,
                2 * (k * k - vh) / a0,
                (vh - vb * k / q + k * k) / a0,
                2 * (k * k - 1) / a0,
                (1 - k / q + k * k) / a0,
            )
        }

        fun highPassCoefficients(sampleRate: Int): DoubleArray {
            val k = tan(PI * 38.13547087602444 / sampleRate)
            val q = 0.5003270373238773
            val a0 = 1 + k / q + k * k
            return doubleArrayOf(
                1.0, -2.0, 1.0,
                2 * (k * k - 1) / a0,
                (1 - k / q + k * k) / a0,
            )
        }

        fun toLufs(energy: Double) = -0.691 + 10 * log10(energy)

        /** 5.1：低音聲道不計，環繞聲道加權 1.41。 */
        fun channelWeight(index: Int, channels: Int): Double = when {
            channels != 6 || index < 3 -> 1.0
            index == 3 -> 0.0
            else -> 1.41
        }
    }
}
