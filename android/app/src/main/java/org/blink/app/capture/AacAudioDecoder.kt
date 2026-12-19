package org.blink.app.capture

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max

/** Bounded AAC-LC decoder feeding a low-latency streaming AudioTrack. */
internal class AacAudioDecoder(
    private val onStatus: (String) -> Unit
) : AutoCloseable {
    private val thread = HandlerThread("B-Link-AAC-decoder").apply { start() }
    private val handler = Handler(thread.looper)
    private val closed = AtomicBoolean(false)
    private val pending = AtomicInteger(0)
    private val dropped = AtomicLong(0)
    private val decoded = AtomicLong(0)
    private val maxPending = 8
    private val freshnessGate = AudioFrameFreshnessGate(MAX_AUDIO_LATENESS_US)
    private var cachedCodecConfig: ByteArray? = null
    private var lastStatsAtMs = 0L
    private var lastStatsDecoded = 0L
    private var lastStatsDropped = 0L
    @Volatile private var muted = false
    @Volatile private var volume = 0.85f
    private var codec: MediaCodec? = null
    private var track: AudioTrack? = null
    private var sampleRate = 0
    private var channels = 0

    fun configure(rate: Int, channelCount: Int, codecData: ByteArray) {
        val copy = codecData.copyOf()
        if (!handler.post {
            try {
                if (closed.get()) return@post
                require(rate in 8000..96000 && channelCount in 1..2)
                require(copy.isNotEmpty() && copy.size <= 64) { "Invalid AAC codec configuration" }
                if (sampleRate == rate && channels == channelCount && cachedCodecConfig?.contentEquals(copy) == true) {
                    return@post // Periodic resync config must not restart an already matching decoder.
                }
                // A new codec configuration begins a new PTS domain. Invalidate callbacks
                // from the old stream before resetting the freshness window.
                freshnessGate.reset()
                releaseDecoder()
                val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, rate, channelCount).apply {
                    setByteBuffer("csd-0", ByteBuffer.wrap(copy))
                    setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 4096)
                    if (Build.VERSION.SDK_INT >= 24) setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                }
                val createdDecoder = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
                codec = createdDecoder
                createdDecoder.configure(format, null, null, 0)
                createdDecoder.start()
                sampleRate = rate
                channels = channelCount
                cachedCodecConfig = copy.copyOf()
                createTrack(rate, channelCount)
                onStatus("استقبال الصوت جاهز: AAC-LC · ${rate / 1000} kHz · ${if (channelCount == 2) "ستيريو" else "أحادي"}")
            } catch (error: Exception) {
                releaseDecoder()
                onStatus("تعذر تهيئة فك ترميز الصوت: ${error.message}")
                Log.e(TAG, "AAC decoder configuration failed", error)
            } finally { copy.fill(0) }
        }) copy.fill(0)
    }

    fun queueFrame(ptsUs: Long, data: ByteArray) {
        if (data.isEmpty() || closed.get()) return
        val streamGeneration = freshnessGate.currentGeneration()
        if (!freshnessGate.observe(ptsUs, streamGeneration)) {
            dropped.incrementAndGet()
            return
        }
        val count = pending.incrementAndGet()
        if (count > maxPending) {
            pending.decrementAndGet()
            dropped.incrementAndGet()
            return
        }
        val copy = data.copyOf()
        if (!handler.post {
            try {
                if (closed.get()) return@post
                // A callback from a previous PTS domain must never enter a newly configured codec.
                if (!freshnessGate.isFresh(ptsUs, streamGeneration)) {
                    dropped.incrementAndGet()
                    return@post
                }
                val active = codec ?: return@post
                val inputIndex = active.dequeueInputBuffer(10_000)
                if (inputIndex < 0) {
                    dropped.incrementAndGet()
                    return@post
                }
                val input = active.getInputBuffer(inputIndex)
                if (input == null || copy.size > input.capacity()) {
                    active.queueInputBuffer(inputIndex, 0, 0, ptsUs, 0)
                    dropped.incrementAndGet()
                    return@post
                }
                input.clear()
                input.put(copy)
                active.queueInputBuffer(inputIndex, 0, copy.size, ptsUs, 0)
                drainOutput(active)
            } catch (error: Exception) {
                dropped.incrementAndGet()
                onStatus("حدث خطأ أثناء فك صوت AAC: ${error.message}")
                Log.w(TAG, "AAC frame decode failed", error)
            } finally {
                copy.fill(0)
                pending.decrementAndGet()
            }
        }) {
            copy.fill(0)
            pending.decrementAndGet()
            dropped.incrementAndGet()
        }
    }

    fun setMuted(value: Boolean) {
        muted = value
        handler.post { track?.setVolume(if (value) 0f else volume) }
    }

    fun setVolume(value: Float) {
        volume = value.coerceIn(0f, 1f)
        handler.post { track?.setVolume(if (muted) 0f else volume) }
    }

    private fun createTrack(rate: Int, channelCount: Int) {
        val mask = if (channelCount == 2) AudioFormat.CHANNEL_OUT_STEREO else AudioFormat.CHANNEL_OUT_MONO
        val minBuffer = AudioTrack.getMinBufferSize(rate, mask, AudioFormat.ENCODING_PCM_16BIT)
        check(minBuffer > 0) { "AudioTrack rejected the PCM output format" }
        val builder = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .build())
            .setAudioFormat(AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(rate)
                .setChannelMask(mask)
                .build())
            .setTransferMode(AudioTrack.MODE_STREAM)
        if (Build.VERSION.SDK_INT >= 26) builder.setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
        // Keep at least the platform minimum, but avoid buffering 100-200 ms
        // unnecessarily on devices that support a smaller low-latency track.
        val targetBufferBytes = rate * channelCount * 2 * TARGET_TRACK_BUFFER_MS / 1000
        builder.setBufferSizeInBytes(max(minBuffer, targetBufferBytes))
        val createdTrack = builder.build()
        track = createdTrack
        createdTrack.setVolume(if (muted) 0f else volume)
        createdTrack.play()
    }

    private fun drainOutput(active: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        while (true) {
            val outputIndex = active.dequeueOutputBuffer(info, 0)
            if (outputIndex == MediaCodec.INFO_TRY_AGAIN_LATER) break
            if (outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                val format = active.outputFormat
                val actualRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                val actualChannels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                if (actualRate != sampleRate || actualChannels != channels) {
                    runCatching {
                        releaseTrack()
                        sampleRate = actualRate
                        channels = actualChannels.coerceIn(1, 2)
                        createTrack(sampleRate, channels)
                    }.onFailure { onStatus("تعذر مطابقة مخرج الصوت: ${it.message}") }
                }
                continue
            }
            if (outputIndex < 0) break
            try {
                if (info.size > 0) {
                    val output = active.getOutputBuffer(outputIndex)
                    if (output != null) {
                        output.position(info.offset)
                        output.limit(info.offset + info.size)
                        if (!muted) {
                            if (track == null) createTrack(sampleRate, channels)
                            val currentTrack = track
                            if (currentTrack != null) {
                                var remaining = info.size
                                while (remaining > 0 && !closed.get()) {
                                    val written = currentTrack.write(output, remaining, AudioTrack.WRITE_BLOCKING)
                                    if (written <= 0) {
                                        throw IllegalStateException("AudioTrack.write failed: $written")
                                    }
                                    remaining -= written
                                }
                            }
                        }
                        decoded.incrementAndGet()
                        reportDecodeStats()
                    }
                }
            } finally { active.releaseOutputBuffer(outputIndex, false) }
        }
    }

    private fun reportDecodeStats() {
        val now = SystemClock.elapsedRealtime()
        if (lastStatsAtMs == 0L) {
            lastStatsAtMs = now
            lastStatsDecoded = decoded.get()
            lastStatsDropped = dropped.get()
            return
        }
        val elapsed = now - lastStatsAtMs
        if (elapsed < 4000L) return
        val frames = decoded.get() - lastStatsDecoded
        val lost = dropped.get() - lastStatsDropped
        val fps = frames * 1000L / elapsed
        onStatus("جودة الصوت المستلم: $fps إطار AAC/ث · $lost إطاراً أسقطه طابور فك الترميز خلال آخر 4 ثوانٍ")
        lastStatsAtMs = now
        lastStatsDecoded = decoded.get()
        lastStatsDropped = dropped.get()
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        freshnessGate.reset() // Invalidate callbacks queued before shutdown.
        handler.post { releaseDecoder() }
        thread.quitSafely()
    }

    private fun releaseDecoder() {
        runCatching { codec?.stop() }
        runCatching { codec?.release() }
        codec = null
        releaseTrack()
        cachedCodecConfig?.fill(0)
        cachedCodecConfig = null
        sampleRate = 0
        channels = 0
    }

    private fun releaseTrack() {
        runCatching { track?.pause(); track?.flush(); track?.stop(); track?.release() }
        track = null
    }

    companion object {
        private const val TAG = "B-Link-Audio"
        private const val MAX_AUDIO_LATENESS_US = 80_000L
        private const val TARGET_TRACK_BUFFER_MS = 50
    }
}
