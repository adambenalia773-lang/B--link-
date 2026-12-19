package org.blink.app.capture

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.os.Build
import android.os.SystemClock
import android.util.Log
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.min

/** Captures eligible app playback with Android AudioPlaybackCapture and streams AAC-LC. */
internal class AudioPlaybackStreamer(
    private val projection: MediaProjection,
    private val sink: NativeBLinkVideoSink,
    private val bitrate: Int,
    private val enhancementEnabled: Boolean,
    private val onStatus: (String) -> Unit
) : AutoCloseable {
    private val running = AtomicBoolean(true)
    private val sentFrames = AtomicLong(0)
    private val sentBytes = AtomicLong(0)
    private val droppedFrames = AtomicLong(0)
    @Volatile private var recorder: AudioRecord? = null
    private val worker = Thread({ runCapture() }, "B-Link-AAC-playback-capture").apply {
        isDaemon = true
        start()
    }

    private fun runCapture() {
        var codec: MediaCodec? = null
        var localRecorder: AudioRecord? = null
        var codecConfigured = false
        var codecConfig: ByteArray? = null
        var lastConfigSentAtMs = 0L
        var lastStatsAtMs = SystemClock.elapsedRealtime()
        var lastStatsSentBytes = 0L
        var lastStatsSentFrames = 0L
        var lastStatsDropped = 0L
        var samplesSubmitted = 0L
        var lastEnhancerStats: PcmAudioEnhancer.Stats? = null
        val sampleRate = SAMPLE_RATE
        val channels = CHANNELS
        val frameBytes = channels * 2 // PCM 16-bit
        val enhancer = if (enhancementEnabled) PcmAudioEnhancer(sampleRate, channels) else null
        val basePtsUs = SystemClock.elapsedRealtimeNanos() / 1000L
        try {
            check(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                "التقاط صوت التطبيقات يتطلب Android 10 أو أحدث."
            }
            val playbackConfig = AudioPlaybackCaptureConfiguration.Builder(projection)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                .build()
            val audioFormat = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(sampleRate)
                .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                .build()
            val minimum = AudioRecord.getMinBufferSize(
                sampleRate, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT
            )
            check(minimum > 0) { "تعذر تحديد حجم مخزن التقاط الصوت." }
            val record = AudioRecord.Builder()
                .setAudioFormat(audioFormat)
                // Avoid doubling device minimums unnecessarily: that can add a full
                // extra hardware buffer before AAC even reaches the network sender.
                .setBufferSizeInBytes(max(minimum, SAMPLE_RATE * CHANNELS * 2 * CAPTURE_BUFFER_MS / 1000))
                .setAudioPlaybackCaptureConfig(playbackConfig)
                .build()
            check(record.state == AudioRecord.STATE_INITIALIZED) {
                "لم يتمكن Android من تهيئة التقاط صوت التطبيقات."
            }
            localRecorder = record
            recorder = record

            val mediaFormat = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, sampleRate, channels).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, bitrate.coerceIn(48_000, 256_000))
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 8192)
            }
            val createdCodec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
            codec = createdCodec
            createdCodec.configure(mediaFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            createdCodec.start()
            record.startRecording()
            onStatus("بدأ التقاط صوت التطبيقات: AAC-LC · 48 kHz · ستيريو · ${bitrate / 1000} kbps" +
                if (enhancementEnabled) " · وضوح ديناميكي وحماية من التشويه مفعّلان" else " · المعالجة الصوتية متوقفة")

            val info = MediaCodec.BufferInfo()
            while (running.get()) {
                val activeCodec = codec ?: break
                val inputIndex = activeCodec.dequeueInputBuffer(8_000)
                if (inputIndex >= 0) {
                    val input = activeCodec.getInputBuffer(inputIndex)
                    if (input == null) {
                        activeCodec.queueInputBuffer(inputIndex, 0, 0, basePtsUs, 0)
                        throw IllegalStateException("AAC encoder returned a null input buffer")
                    } else {
                        input.clear()
                        input.order(java.nio.ByteOrder.LITTLE_ENDIAN)
                        val requested = min(input.remaining(), 4096) / frameBytes * frameBytes
                        val read = record.read(input, requested, AudioRecord.READ_BLOCKING)
                        if (!running.get()) break
                        if (read > 0) {
                            val aligned = read - (read % frameBytes)
                            if (aligned > 0) {
                                val pts = basePtsUs + (samplesSubmitted * 1_000_000L / sampleRate)
                                samplesSubmitted += aligned / frameBytes
                                if (enhancer != null) lastEnhancerStats = enhancer.process(input, aligned)
                                activeCodec.queueInputBuffer(inputIndex, 0, aligned, pts, 0)
                            } else {
                                activeCodec.queueInputBuffer(inputIndex, 0, 0, basePtsUs, 0)
                            }
                        } else if (read == 0) {
                            activeCodec.queueInputBuffer(inputIndex, 0, 0, basePtsUs + (samplesSubmitted * 1_000_000L / sampleRate), 0)
                            Thread.sleep(5)
                        } else {
                            activeCodec.queueInputBuffer(inputIndex, 0, 0, basePtsUs, 0)
                            throw IllegalStateException("AudioRecord.read failed: $read")
                        }
                    }
                }

                while (true) {
                    val outputIndex = activeCodec.dequeueOutputBuffer(info, 0)
                    if (outputIndex == MediaCodec.INFO_TRY_AGAIN_LATER) break
                    if (outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val csd = activeCodec.outputFormat.getByteBuffer("csd-0")
                        if (csd != null) {
                            codecConfig?.fill(0)
                            codecConfig = copyRemaining(csd)
                            codecConfigured = sendCodecConfig(codecConfig, sink, sampleRate, channels)
                            lastConfigSentAtMs = SystemClock.elapsedRealtime()
                            if (!codecConfigured) onStatus("تعذر إرسال إعدادات ترميز الصوت؛ ستتم إعادة المحاولة تلقائياً.")
                        }
                        continue
                    }
                    if (outputIndex < 0) continue
                    try {
                        val output = activeCodec.getOutputBuffer(outputIndex)
                        if (info.size > 0 && output != null &&
                            (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                            val now = SystemClock.elapsedRealtime()
                            val config = codecConfig
                            // Repeat AAC codec config every few seconds so a lost UDP config
                            // packet does not leave the receiver permanently silent.
                            if (config != null && (!codecConfigured || now - lastConfigSentAtMs >= CONFIG_REPEAT_INTERVAL_MS)) {
                                codecConfigured = sendCodecConfig(config, sink, sampleRate, channels)
                                lastConfigSentAtMs = now
                            }
                            if (!codecConfigured) {
                                droppedFrames.incrementAndGet()
                            } else {
                                output.position(info.offset)
                                output.limit(info.offset + info.size)
                                val encoded = ByteArray(info.size)
                                output.get(encoded)
                                try {
                                    if (sink.sendAudio(encoded, info.presentationTimeUs, sampleRate, channels, false)) {
                                        sentFrames.incrementAndGet()
                                        sentBytes.addAndGet(info.size.toLong())
                                    } else {
                                        droppedFrames.incrementAndGet()
                                    }
                                } finally { encoded.fill(0) }
                            }
                        }
                    } finally {
                        activeCodec.releaseOutputBuffer(outputIndex, false)
                    }
                }
                val statsNow = SystemClock.elapsedRealtime()
                val statsElapsed = statsNow - lastStatsAtMs
                if (statsElapsed >= 5000L) {
                    val bytesNow = sentBytes.get()
                    val framesNow = sentFrames.get()
                    val droppedNow = droppedFrames.get()
                    val kbps = (bytesNow - lastStatsSentBytes) * 8L / statsElapsed
                    val fps = (framesNow - lastStatsSentFrames) * 1000L / statsElapsed
                    val lost = droppedNow - lastStatsDropped
                    val enhancement = lastEnhancerStats?.let {
                        " · كسب المعالجة ${"%.1f".format(java.util.Locale.ROOT, 20.0 * kotlin.math.log10(it.appliedGain.toDouble().coerceAtLeast(0.001)))} dB · الذروة ${(it.outputPeak * 100).toInt()}%"
                    }.orEmpty()
                    onStatus("جودة الصوت الصادر: نحو $kbps kbps · $fps إطار AAC/ث · $lost إطاراً فشل إرساله محلياً خلال آخر 5 ثوانٍ$enhancement")
                    lastStatsAtMs = statsNow
                    lastStatsSentBytes = bytesNow
                    lastStatsSentFrames = framesNow
                    lastStatsDropped = droppedNow
                }
            }
        } catch (error: Throwable) {
            if (running.get()) {
                Log.e(TAG, "System-audio capture stopped", error)
                onStatus("تعذر نقل صوت التطبيقات: ${error.message ?: "خطأ غير معروف"}")
            }
        } finally {
            running.set(false)
            recorder = null
            runCatching { localRecorder?.stop() }
            runCatching { localRecorder?.release() }
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            codecConfig?.fill(0)
            Log.i(TAG, "AAC stream ended; sent=${sentFrames.get()}, dropped=${droppedFrames.get()}")
            if (sentFrames.get() > 0) onStatus("توقف نقل الصوت. أُرسلت ${sentFrames.get()} حزمة AAC وفُقدت ${droppedFrames.get()}.")
        }
    }

    private fun sendCodecConfig(config: ByteArray?, target: NativeBLinkVideoSink, rate: Int, channelCount: Int): Boolean {
        if (config == null || config.isEmpty()) return false
        return target.sendAudio(config, 0L, rate, channelCount, true)
    }

    private fun copyRemaining(source: ByteBuffer): ByteArray {
        val view = source.duplicate()
        val result = ByteArray(view.remaining())
        view.get(result)
        return result
    }

    override fun close() {
        if (!running.compareAndSet(true, false)) return
        runCatching { recorder?.stop() }
        worker.interrupt()
        if (Thread.currentThread() !== worker) runCatching { worker.join(500) }
    }

    companion object {
        private const val TAG = "B-Link-Audio"
        private const val SAMPLE_RATE = 48_000
        private const val CHANNELS = 2
        private const val CAPTURE_BUFFER_MS = 40
        private const val CONFIG_REPEAT_INTERVAL_MS = 3000L
    }
}
