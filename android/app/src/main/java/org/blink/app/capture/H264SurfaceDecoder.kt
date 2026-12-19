package org.blink.app.capture

import android.media.MediaCodec
import android.media.MediaFormat
import android.util.Log
import android.view.Surface
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/** Decoder health sampled every ~2 s for the viewer's statistics overlay. */
internal data class DecoderStats(val fps: Double, val dropped: Long, val decodeMs: Double)

/**
 * Single-threaded low-latency H.264 decoder feeding a Surface. Frames that arrive
 * while the decoder is overloaded are dropped; dependent pictures are ignored
 * until a new IDR frame arrives.
 */
internal class H264SurfaceDecoder(
    private val surface: Surface,
    private val onStats: (DecoderStats) -> Unit = {},
    private val onStatus: (String) -> Unit
) : AutoCloseable {
    private val thread = HandlerThread("B-Link-H264-decoder").apply { start() }
    private val handler = Handler(thread.looper)
    private val closed = AtomicBoolean(false)
    private val pendingFrames = AtomicInteger(0)
    private val droppedFrames = AtomicLong(0)
    private val requireKeyFrame = AtomicBoolean(true)
    private val maxQueuedFrames = 3
    private var decoder: MediaCodec? = null
    private var width = 0
    private var height = 0
    private var waitingForKeyFrame = true
    private var decodedFrames = 0L
    private var statsWindowStartMs = 0L
    private var statsWindowFrames = 0L
    private var decodeMsAverage = 0.0

    fun configure(newWidth: Int, newHeight: Int, codecData: ByteArray) {
        val configurationCopy = codecData.copyOf()
        val posted = handler.post {
            var sps: ByteArray? = null
            var pps: ByteArray? = null
            try {
                if (closed.get()) return@post
                require(newWidth in 2..8192 && newHeight in 2..8192)
                val foundSps = findNal(configurationCopy, 7)
                val foundPps = findNal(configurationCopy, 8)
                require(foundSps != null && foundPps != null) { "H.264 configuration is missing SPS or PPS" }
                sps = foundSps
                pps = foundPps
                releaseDecoder()
                val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, newWidth, newHeight)
                format.setByteBuffer("csd-0", ByteBuffer.wrap(foundSps))
                format.setByteBuffer("csd-1", ByteBuffer.wrap(foundPps))
                format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 4 * 1024 * 1024)
                if (android.os.Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                format.setInteger(MediaFormat.KEY_PRIORITY, 0)
                // Hint the codec to run at its high-performance clock for real-time playback.
                format.setInteger(MediaFormat.KEY_OPERATING_RATE, 120)
                val createdDecoder = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                decoder = createdDecoder
                createdDecoder.configure(format, surface, null, 0)
                createdDecoder.start()
                createdDecoder.setVideoScalingMode(MediaCodec.VIDEO_SCALING_MODE_SCALE_TO_FIT)
                width = newWidth
                height = newHeight
                waitingForKeyFrame = true
                requireKeyFrame.set(true)
                onStatus("المفكّك جاهز: ${width}×${height} · زمن منخفض · في انتظار إطار مفتاحي")
            } catch (error: Exception) {
                releaseDecoder()
                onStatus("تعذر تجهيز فك ترميز الفيديو: ${error.message}")
                Log.e(TAG, "Could not configure H.264 decoder", error)
            } finally {
                sps?.fill(0)
                pps?.fill(0)
                configurationCopy.fill(0)
            }
        }
        if (!posted) configurationCopy.fill(0)
    }

    fun queueFrame(ptsUs: Long, keyFrame: Boolean, data: ByteArray) {
        if (data.isEmpty() || closed.get()) return
        // MediaCodec owns its input buffer only during queueInputBuffer; copy so the
        // JNI callback can return immediately and release its Java byte array.
        if (requireKeyFrame.get() && !keyFrame) {
            droppedFrames.incrementAndGet()
            return
        }
        val queued = pendingFrames.incrementAndGet()
        if (queued > maxQueuedFrames) {
            pendingFrames.decrementAndGet()
            droppedFrames.incrementAndGet()
            requireKeyFrame.set(true)
            return
        }
        val copy = data.copyOf()
        if (!handler.post {
            try {
                if (closed.get()) return@post
                val codec = decoder ?: return@post
                if ((waitingForKeyFrame || requireKeyFrame.get()) && !keyFrame) {
                    droppedFrames.incrementAndGet()
                    return@post
                }
                val inputIndex = codec.dequeueInputBuffer(INPUT_WAIT_US)
                if (inputIndex < 0) {
                    droppedFrames.incrementAndGet()
                    waitingForKeyFrame = true
                    requireKeyFrame.set(true)
                    return@post
                }
                val input = codec.getInputBuffer(inputIndex) ?: run {
                    droppedFrames.incrementAndGet()
                    waitingForKeyFrame = true
                    requireKeyFrame.set(true)
                    return@post
                }
                input.clear()
                if (copy.size > input.remaining()) {
                    droppedFrames.incrementAndGet()
                    codec.queueInputBuffer(inputIndex, 0, 0, ptsUs, 0)
                    waitingForKeyFrame = true
                    requireKeyFrame.set(true)
                    return@post
                }
                input.put(copy)
                val submittedNs = SystemClock.elapsedRealtimeNanos()
                codec.queueInputBuffer(inputIndex, 0, copy.size, ptsUs, 0)
                if (keyFrame) {
                    waitingForKeyFrame = false
                    requireKeyFrame.set(false)
                }
                drainOutput(codec, submittedNs)
            } catch (error: Exception) {
                droppedFrames.incrementAndGet()
                waitingForKeyFrame = true
                requireKeyFrame.set(true)
                onStatus("خطأ لحظي في فك الفيديو · في انتظار إطار مفتاحي جديد")
                Log.w(TAG, "Dropping H.264 frame after decoder error", error)
            } finally {
                copy.fill(0)
                pendingFrames.decrementAndGet()
            }
        }) {
            copy.fill(0)
            pendingFrames.decrementAndGet()
            droppedFrames.incrementAndGet()
        }
    }

    private fun drainOutput(codec: MediaCodec, submittedNs: Long) {
        val info = MediaCodec.BufferInfo()
        // Wait briefly for the first picture so it is shown now, not when the next frame arrives
        // (a static screen would otherwise keep its newest frame stuck inside the codec).
        var waitUs = OUTPUT_WAIT_US
        while (true) {
            val index = codec.dequeueOutputBuffer(info, waitUs)
            waitUs = 0L
            @Suppress("DEPRECATION")
            if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED || index == MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED) continue
            if (index < 0) break
            codec.releaseOutputBuffer(index, true)
            decodedFrames++
            // Submit-to-display time on this device (network delay is not included).
            val decodeMs = (SystemClock.elapsedRealtimeNanos() - submittedNs) / 1_000_000.0
            decodeMsAverage = if (decodeMsAverage == 0.0) decodeMs else decodeMsAverage * 0.9 + decodeMs * 0.1
            val now = SystemClock.elapsedRealtime()
            if (statsWindowStartMs == 0L) {
                statsWindowStartMs = now
                statsWindowFrames = decodedFrames
            } else if (now - statsWindowStartMs >= 2000L) {
                val elapsedMs = now - statsWindowStartMs
                val fps = (decodedFrames - statsWindowFrames) * 1000.0 / elapsedMs
                onStats(DecoderStats(fps, droppedFrames.get(), decodeMsAverage))
                onStatus(String.format(Locale.US, "استقبال الفيديو · %.1f إطار/ث · إطارات مُسقطة: %d", fps, droppedFrames.get()))
                statsWindowStartMs = now
                statsWindowFrames = decodedFrames
            }
        }
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        handler.post { releaseDecoder() }
        thread.quitSafely()
    }

    private fun releaseDecoder() {
        runCatching { decoder?.stop() }
        runCatching { decoder?.release() }
        decoder = null
        width = 0
        height = 0
        waitingForKeyFrame = true
        requireKeyFrame.set(true)
    }

    private fun findNal(data: ByteArray, nalType: Int): ByteArray? {
        val starts = ArrayList<Pair<Int, Int>>()
        var i = 0
        while (i + 3 < data.size) {
            val prefix = when {
                data[i] == 0.toByte() && data[i + 1] == 0.toByte() &&
                    data[i + 2] == 0.toByte() && data[i + 3] == 1.toByte() -> 4
                data[i] == 0.toByte() && data[i + 1] == 0.toByte() &&
                    data[i + 2] == 1.toByte() -> 3
                else -> 0
            }
            if (prefix != 0) {
                starts.add(i to prefix)
                i += prefix
            } else i++
        }
        for (index in starts.indices) {
            val (start, prefix) = starts[index]
            val nalStart = start + prefix
            val end = if (index + 1 < starts.size) starts[index + 1].first else data.size
            if (nalStart < end && (data[nalStart].toInt() and 0x1f) == nalType) {
                return data.copyOfRange(start, end)
            }
        }
        return null
    }

    companion object {
        private const val TAG = "B-Link"
        private const val INPUT_WAIT_US = 6_000L
        private const val OUTPUT_WAIT_US = 5_000L
    }
}
