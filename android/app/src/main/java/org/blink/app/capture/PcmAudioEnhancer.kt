package org.blink.app.capture

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Low-cost stereo-linked loudness enhancer for signed 16-bit little-endian PCM.
 * It combines a gentle DC/rumble filter, smoothed automatic gain, compression,
 * and a soft peak limiter. It never intentionally raises output above -0.2 dBFS.
 */
internal class PcmAudioEnhancer(
    private val sampleRate: Int = 48_000,
    private val channels: Int = 2
) {
    data class Stats(
        val inputRms: Float,
        val outputRms: Float,
        val inputPeak: Float,
        val outputPeak: Float,
        val appliedGain: Float
    )

    private val previousInput = FloatArray(channels)
    private val previousOutput = FloatArray(channels)
    private val filtered = FloatArray(channels)
    private val raw = FloatArray(channels)
    private var envelopePower = 0.02f * 0.02f
    private var gain = 1f
    private val highPassAlpha = exp((-2.0 * Math.PI * 42.0 / sampleRate).toFloat().toDouble()).toFloat()
    private val attackCoefficient = exp((-1.0 / (sampleRate * 0.012)).toFloat().toDouble()).toFloat()
    private val releaseCoefficient = exp((-1.0 / (sampleRate * 0.280)).toFloat().toDouble()).toFloat()
    private val gainAttackCoefficient = exp((-1.0 / (sampleRate * 0.025)).toFloat().toDouble()).toFloat()
    private val gainReleaseCoefficient = exp((-1.0 / (sampleRate * 0.420)).toFloat().toDouble()).toFloat()

    init {
        require(sampleRate in 8_000..96_000)
        require(channels in 1..2)
    }

    /** Processes [lengthBytes] from offset zero without changing the buffer's position. */
    fun process(buffer: ByteBuffer, lengthBytes: Int): Stats {
        require(lengthBytes >= 0 && lengthBytes <= buffer.capacity()) { "Invalid PCM byte count" }
        require(lengthBytes % (channels * 2) == 0) { "PCM input must contain complete audio frames" }
        buffer.order(ByteOrder.LITTLE_ENDIAN)
        val frames = lengthBytes / (channels * 2)
        if (frames == 0) return Stats(0f, 0f, 0f, 0f, gain)

        var inputPowerSum = 0.0
        var outputPowerSum = 0.0
        var inputPeak = 0f
        var outputPeak = 0f
        for (frame in 0 until frames) {
            val base = frame * channels * 2
            var linkedPower = 0f
            for (channel in 0 until channels) {
                val value = buffer.getShort(base + channel * 2).toFloat() / 32768f
                raw[channel] = value
                inputPeak = max(inputPeak, abs(value))
                val highPassed = highPassAlpha * (previousOutput[channel] + value - previousInput[channel])
                previousInput[channel] = value
                previousOutput[channel] = highPassed
                filtered[channel] = highPassed
                linkedPower += highPassed * highPassed
            }
            linkedPower /= channels
            val coefficient = if (linkedPower > envelopePower) attackCoefficient else releaseCoefficient
            envelopePower = coefficient * envelopePower + (1f - coefficient) * linkedPower
            val estimatedRms = sqrt(max(envelopePower, 0.00001f))
            // Lift quiet content by up to ~9 dB while allowing loud content to be attenuated.
            val desiredGain = (TARGET_RMS / max(estimatedRms, 0.012f)).coerceIn(MIN_GAIN, MAX_GAIN)
            val gainCoefficient = if (desiredGain < gain) gainAttackCoefficient else gainReleaseCoefficient
            gain = gainCoefficient * gain + (1f - gainCoefficient) * desiredGain

            for (channel in 0 until channels) {
                var sample = filtered[channel] * gain * MAKEUP_GAIN
                val magnitude = abs(sample)
                if (magnitude > COMPRESSOR_THRESHOLD) {
                    val compressed = COMPRESSOR_THRESHOLD +
                        (magnitude - COMPRESSOR_THRESHOLD) / COMPRESSOR_RATIO
                    sample = if (sample < 0f) -compressed else compressed
                }
                sample = softLimit(sample)
                outputPeak = max(outputPeak, abs(sample))
                outputPowerSum += sample.toDouble() * sample.toDouble()
                val pcm = (sample.coerceIn(-1f, 0.999969f) * 32768f).toInt()
                    .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
                buffer.putShort(base + channel * 2, pcm.toShort())
                inputPowerSum += raw[channel].toDouble() * raw[channel].toDouble()
            }
        }
        val sampleCount = frames.toDouble() * channels
        return Stats(
            inputRms = sqrt(inputPowerSum / sampleCount).toFloat(),
            outputRms = sqrt(outputPowerSum / sampleCount).toFloat(),
            inputPeak = inputPeak,
            outputPeak = outputPeak,
            appliedGain = gain
        )
    }

    private fun softLimit(value: Float): Float {
        val magnitude = abs(value)
        if (magnitude <= LIMIT_START) return value
        val limited = LIMIT_START + (1f - LIMIT_START) *
            (1f - exp(-((magnitude - LIMIT_START) / (1f - LIMIT_START)).toDouble()).toFloat())
        return if (value < 0f) -min(limited, MAX_OUTPUT_PEAK) else min(limited, MAX_OUTPUT_PEAK)
    }

    companion object {
        private const val TARGET_RMS = 0.165f
        private const val MIN_GAIN = 0.62f
        private const val MAX_GAIN = 2.8f
        private const val MAKEUP_GAIN = 1.32f
        private const val COMPRESSOR_THRESHOLD = 0.58f
        private const val COMPRESSOR_RATIO = 2.8f
        private const val LIMIT_START = 0.88f
        private const val MAX_OUTPUT_PEAK = 0.978f
    }
}
