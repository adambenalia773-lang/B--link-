package org.blink.app.capture

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.max
import kotlin.math.sin

private fun pcmSine(amplitude: Int, frames: Int, frequency: Double = 440.0): ByteBuffer {
    val buffer = ByteBuffer.allocateDirect(frames * 4).order(ByteOrder.LITTLE_ENDIAN)
    for (i in 0 until frames) {
        val value = (sin(2.0 * PI * frequency * i / 48_000.0) * amplitude).toInt().toShort()
        buffer.putShort(value)
        buffer.putShort(value)
    }
    buffer.position(0)
    return buffer
}

fun main() {
    val quiet = pcmSine(950, 4096)
    val quietEnhancer = PcmAudioEnhancer()
    var quietStats = quietEnhancer.process(quiet, quiet.capacity())
    check(quietStats.outputRms > quietStats.inputRms * 1.20f) {
        "Quiet programme audio should gain audible loudness without clipping: $quietStats"
    }
    check(quietStats.outputPeak < 0.98f)

    val loud = pcmSine(30_000, 4096)
    val loudStats = PcmAudioEnhancer().process(loud, loud.capacity())
    check(loudStats.outputPeak <= 0.9781f) { "Peak limiter must keep output below -0.2 dBFS: $loudStats" }
    check(loudStats.outputRms > 0.10f) { "Loud programme audio should remain present" }

    val silence = ByteBuffer.allocateDirect(4096).order(ByteOrder.LITTLE_ENDIAN)
    val silenceStats = PcmAudioEnhancer().process(silence, silence.capacity())
    check(silenceStats.outputPeak == 0f && silenceStats.outputRms == 0f) { "Silence must remain silent" }

    val dc = ByteBuffer.allocateDirect(48_000 * 4).order(ByteOrder.LITTLE_ENDIAN)
    repeat(48_000) { dc.putShort(8_000.toShort()); dc.putShort(8_000.toShort()) }
    val dcStats = PcmAudioEnhancer().process(dc, dc.capacity())
    val tailRms = run {
        var total = 0.0
        val startFrame = 40_000
        for (frame in startFrame until 48_000) {
            val l = dc.getShort(frame * 4).toDouble() / 32768.0
            val r = dc.getShort(frame * 4 + 2).toDouble() / 32768.0
            total += l * l + r * r
        }
        kotlin.math.sqrt(total / ((48_000 - startFrame) * 2)).toFloat()
    }
    check(tailRms < 0.006f) { "DC/rumble filter should remove a sustained DC offset: $tailRms ($dcStats)" }

    val oddLengthRejected = runCatching {
        PcmAudioEnhancer().process(ByteBuffer.allocateDirect(7), 7)
    }.isFailure
    check(oddLengthRejected) { "Partial stereo PCM frames must be rejected" }
    check(max(quietStats.appliedGain, loudStats.appliedGain).isFinite())

    println("PCM_AUDIO_ENHANCER: PASS (quiet gain, loud peak limiting, exact silence, DC rejection and frame alignment)")
}
