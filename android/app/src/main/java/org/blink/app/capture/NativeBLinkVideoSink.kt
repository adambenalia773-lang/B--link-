package org.blink.app.capture

import android.media.MediaCodec
import android.media.MediaFormat
import android.util.Log
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicInteger
import android.os.SystemClock

/**
 * Encrypted, best-effort H.264 sender. A single bounded worker keeps UDP/JNI work
 * off MediaCodec's callback thread. On queue overflow it drops dependent frames
 * until the next keyframe and resends the cached codec configuration first.
 */
internal class NativeBLinkVideoSink(
    host: String,
    port: Int,
    pairingCode: String,
    private val onKeyFrameNeeded: () -> Unit = {}
) : EncodedFrameSink {
    private val transport = NativeVideoTransport()
    // Keep only a very small amount of video ahead of the live edge. At 30 fps
    // this bounds sender-side waiting to roughly 67 ms; overload enters IDR recovery.
    private val queue = ArrayBlockingQueue<Runnable>(2)
    private val executor = ThreadPoolExecutor(1, 1, 0L, TimeUnit.MILLISECONDS, queue) { runnable ->
        Thread(runnable, "B-Link-secure-video").apply { isDaemon = true }
    }
    private val connected = CountDownLatch(1)
    private val connectionError = AtomicReference<Throwable?>(null)
    @Volatile private var handle = 0L
    private val nativeStateLock = Any()
    private var width = 0
    private var height = 0
    private var codecConfig: ByteArray? = null
    @Volatile private var codecConfigNeedsSend = false
    private val recoveryGate = VideoRecoveryGate()
    private val sentFrames = AtomicLong(0L)
    private val droppedFrames = AtomicLong(0L)
    private val sendFailures = AtomicLong(0L)
    private val lastSuccessfulSendElapsedMs = AtomicLong(0L)
    private val reconnectCount = AtomicInteger(0)
    @Volatile private var closed = false

    private class WipingByteArrayOutputStream : ByteArrayOutputStream() {
        fun wipe() { buf.fill(0); reset() }
    }

    /** Owns short-lived encoded buffers and wipes them whether run or discarded. */
    private class SensitiveTask(
        private val buffers: List<ByteArray>,
        val isVideoFrame: Boolean = false,
        private val action: () -> Unit
    ) : Runnable {
        private val consumed = java.util.concurrent.atomic.AtomicBoolean(false)

        override fun run() {
            if (!consumed.compareAndSet(false, true)) return
            try { action() } finally { wipeBuffers() }
        }

        fun cancel() {
            if (consumed.compareAndSet(false, true)) wipeBuffers()
        }

        private fun wipeBuffers() {
            buffers.forEach { it.fill(0) }
        }
    }

    init {
        executor.execute {
            var lastError: Throwable? = null
            // A receiver may still be opening or the Wi-Fi route may be settling.
            // Retry the encrypted handshake with bounded exponential backoff while
            // keeping MediaProjection setup alive; never downgrade to cleartext.
            val delaysMs = longArrayOf(0L, 750L, 1_500L, 3_000L, 6_000L, 10_000L)
            for ((attempt, delayMs) in delaysMs.withIndex()) {
                if (closed) break
                if (delayMs > 0L) try { Thread.sleep(delayMs) } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    break
                }
                try {
                    val newHandle = transport.nativeConnect(host, port, pairingCode)
                    check(newHandle != 0L) { "Native secure connection returned an invalid handle" }
                    synchronized(nativeStateLock) {
                        if (closed) transport.nativeClose(newHandle) else handle = newHandle
                    }
                    lastError = null
                    break
                } catch (error: Throwable) {
                    lastError = error
                    Log.w(TAG, "Secure pairing attempt ${attempt + 1}/${delaysMs.size} failed", error)
                }
            }
            if (handle == 0L && !closed) {
                connectionError.set(lastError ?: IllegalStateException("أُلغي الاقتران الآمن"))
            }
            connected.countDown()
        }
    }

    fun awaitConnected(timeout: Long, unit: TimeUnit) {
        check(connected.await(timeout, unit)) { "انتهت مهلة الاقتران بالمستقبل. تأكد أن الجهازين على الشبكة نفسها وأن الرمز لم تنتهِ صلاحيته." }
        connectionError.get()?.let { throw IllegalStateException("تعذر إنشاء جلسة مشفّرة مع المستقبل", it) }
        check(handle != 0L) { "الجلسة المشفّرة غير متاحة" }
    }

    /** Non-blocking read from the native authenticated-control queue. */
    @Synchronized
    fun pollControl(): ByteArray? {
        if (closed) return null
        val current = handle
        if (current == 0L) return null
        return runCatching { transport.nativePollControl(current) }.getOrNull()
    }

    @Synchronized
    override fun onFormat(format: MediaFormat) {
        if (closed || handle == 0L) return
        width = format.getInteger(MediaFormat.KEY_WIDTH)
        height = format.getInteger(MediaFormat.KEY_HEIGHT)
        val config = WipingByteArrayOutputStream()
        try {
            appendCsd(config, format.getByteBuffer("csd-0"))
            appendCsd(config, format.getByteBuffer("csd-1"))
            if (config.size() == 0) {
                Log.e(TAG, "Encoder supplied no AVC codec-specific data; stream cannot be decoded yet")
                return
            }
            val configBytes = config.toByteArray()
            try {
                codecConfig?.fill(0)
                codecConfig = configBytes.copyOf()
                codecConfigNeedsSend = true
                val formatWidth = width
                val formatHeight = height
                val formatConfig = configBytes.copyOf()
                queueOrRecover(SensitiveTask(listOf(formatConfig)) {
                    val configured = try {
                        transport.nativeSetFormat(handle, formatWidth, formatHeight, formatConfig)
                    } catch (error: Throwable) {
                        Log.w(TAG, "Native codec-configuration send threw", error)
                        false
                    }
                    codecConfigNeedsSend = !configured
                    if (!configured) {
                        sendFailures.incrementAndGet()
                        Log.e(TAG, "Failed to send encrypted H.264 codec configuration")
                        enterRecovery()
                    }
                }, isKeyFrame = false, includeConfig = false)
            } finally { configBytes.fill(0) }
        } finally { config.wipe() }
    }

    @Synchronized
    override fun onFrame(data: ByteArray, presentationTimeUs: Long, flags: Int) {
        if (closed || handle == 0L || data.isEmpty()) return
        if ((flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) {
            // The encoder may repeat codec configuration in-band. Keep it as config,
            // not as a timed picture, and normalize it through the format callback.
            val copy = data.copyOf()
            codecConfig?.fill(0)
            codecConfig = copy.copyOf()
            codecConfigNeedsSend = true
            val formatWidth = width
            val formatHeight = height
            queueOrRecover(SensitiveTask(listOf(copy)) {
                val configured = try {
                    transport.nativeSetFormat(handle, formatWidth, formatHeight, copy)
                } catch (error: Throwable) {
                    Log.w(TAG, "Native in-band codec-configuration send threw", error)
                    false
                }
                codecConfigNeedsSend = !configured
                if (!configured) {
                    sendFailures.incrementAndGet()
                    Log.e(TAG, "Failed to send in-band AVC codec configuration")
                    enterRecovery()
                }
            }, isKeyFrame = false, includeConfig = false)
            return
        }
        if (codecConfig == null) {
            droppedFrames.incrementAndGet()
            Log.e(TAG, "Dropping H.264 picture because encoder codec configuration is not available")
            return
        }
        val keyFrame = (flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
        if (!recoveryGate.shouldQueue(keyFrame)) {
            droppedFrames.incrementAndGet()
            return
        }
        val frame = data.copyOf()
        queueOrRecover(SensitiveTask(listOf(frame), isVideoFrame = true) {
            // A prior queued frame may fail after this task has entered the queue.
            // Re-check recovery on the serialized sender worker before sending.
            if (!recoveryGate.shouldSend(keyFrame)) {
                droppedFrames.incrementAndGet()
                return@SensitiveTask
            }
            if (keyFrame && codecConfigNeedsSend) {
                val latestConfig = synchronized(this) {
                    val cached = codecConfig?.copyOf()
                    if (cached != null && width > 0 && height > 0) Triple(width, height, cached) else null
                }
                if (latestConfig == null) {
                    droppedFrames.incrementAndGet()
                    enterRecovery()
                    return@SensitiveTask
                }
                val restored = try {
                    transport.nativeSetFormat(handle, latestConfig.first, latestConfig.second, latestConfig.third)
                } catch (error: Throwable) {
                    Log.w(TAG, "Could not restore H.264 codec configuration before keyframe", error)
                    false
                } finally {
                    latestConfig.third.fill(0)
                }
                codecConfigNeedsSend = !restored
                if (!restored) {
                    sendFailures.incrementAndGet()
                    droppedFrames.incrementAndGet()
                    enterRecovery()
                    return@SensitiveTask
                }
            }
            val sent = try {
                transport.nativeSendFrame(handle, frame, presentationTimeUs, keyFrame)
            } catch (error: Throwable) {
                Log.w(TAG, "Native video send threw at frame ${sentFrames.get()}", error)
                false
            }
            if (recoveryGate.onSendResult(keyFrame, sent)) requestKeyFrameSafely()
            if (!sent) {
                sendFailures.incrementAndGet()
                droppedFrames.incrementAndGet()
                Log.w(TAG, "Encrypted video datagram send failed at frame ${sentFrames.get()}")
            } else {
                sentFrames.incrementAndGet()
                lastSuccessfulSendElapsedMs.set(SystemClock.elapsedRealtime())
            }
        }, isKeyFrame = keyFrame, includeConfig = true)
    }

    /** Sends a small AAC access unit directly through the authenticated session. */
    @Synchronized
    fun sendAudio(data: ByteArray, ptsUs: Long, sampleRate: Int, channels: Int, codecConfig: Boolean): Boolean {
        if (closed || handle == 0L || data.isEmpty()) return false
        return try {
            transport.nativeSendAudio(handle, data, ptsUs, sampleRate, channels, codecConfig)
        } catch (error: Throwable) {
            Log.w(TAG, "Encrypted AAC audio send failed", error)
            false
        }
    }

    /** Call after MediaCodec has stopped, so no more callbacks can arrive. */
    @Synchronized
    override fun close() {
        if (closed) return
        closed = true
        clearQueuedTasks() // discard stale queued pictures and wipe their owned buffers
        codecConfig?.fill(0)
        codecConfig = null
        codecConfigNeedsSend = false
        synchronized(nativeStateLock) {
            // Keep nativeClose on the same single worker as connect/send. Calling it
            // concurrently could delete a NativeSender while another JNI call uses it.
            runCatching {
                executor.execute {
                    val current = handle
                    handle = 0L
                    if (current != 0L) transport.nativeClose(current)
                }
            }.onFailure { error ->
                Log.e(TAG, "Could not queue native sender shutdown", error)
            }
            closed = true
        }
        executor.shutdown()
        // Do not use shutdownNow(): it can remove the queued nativeClose task if a
        // connect/send call is still in progress, leaking the native session handle.
        // Native connect/send/close are serialized on this worker. Do not wait here:
        // close() can be reached from Android lifecycle callbacks and must return promptly.
        // shutdown() drains the queued nativeClose task after any in-flight send/connect.
        Log.i(TAG, "Encrypted video sink closed; native cleanup queued; sent frames=${sentFrames.get()}")
    }

    private fun enterRecovery() {
        if (recoveryGate.enterRecovery()) requestKeyFrameSafely()
    }

    private fun requestKeyFrameSafely() {
        try {
            onKeyFrameNeeded()
        } catch (error: Throwable) {
            Log.w(TAG, "Could not request an encoder keyframe during transport recovery", error)
        }
    }

    fun snapshot(): VideoTransportSnapshot {
        refreshReconnectCountOnSenderWorker()
        return VideoTransportSnapshot(
            queueDepth = queue.size,
            queueCapacity = queue.size + queue.remainingCapacity(),
            droppedFrames = droppedFrames.get(),
            sendFailures = sendFailures.get(),
            sentFrames = sentFrames.get(),
            lastSuccessfulSendElapsedMs = lastSuccessfulSendElapsedMs.get(),
            reconnectCount = reconnectCount.get()
        )
    }

    /** JNI handle inspection is serialized with connect/send/close to prevent use-after-free. */
    private fun refreshReconnectCountOnSenderWorker() {
        if (closed) return
        try {
            executor.execute {
                val current = handle
                if (!closed && current != 0L) {
                    runCatching { transport.nativeReconnectCount(current) }
                        .onSuccess(reconnectCount::set)
                        .onFailure { Log.w(TAG, "Could not read reconnect counter", it) }
                }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            // A saturated/closing queue must never affect the live video path.
        }
    }

    private fun queueOrRecover(task: SensitiveTask, isKeyFrame: Boolean, includeConfig: Boolean) {
        if (closed) { task.cancel(); return }
        if (!recoveryGate.shouldQueue(isKeyFrame)) {
            task.cancel()
            if (includeConfig) droppedFrames.incrementAndGet()
            return
        }

        val recovering = recoveryGate.requiresKeyFrame() && isKeyFrame && includeConfig
        if (recovering && !queueCodecConfig("before keyframe")) {
            // The queue may still contain stale dependent pictures. Wipe them and
            // retry configuration once before giving up on this IDR.
            clearQueuedTasks()
            enterRecovery()
            if (closed || !queueCodecConfig("after clearing stale frames")) {
                task.cancel()
                if (!closed && includeConfig) droppedFrames.incrementAndGet()
                return
            }
        }

        if (executeSensitive(task, cancelOnReject = false)) {
            return
        }

        // The bounded queue is full. Drop queued dependent pictures, wiping their
        // buffers, then retry only a keyframe with codec configuration.
        clearQueuedTasks()
        enterRecovery()
        if (!isKeyFrame || !includeConfig || closed) {
            task.cancel()
            if (includeConfig) droppedFrames.incrementAndGet()
            return
        }
        if (!queueCodecConfig("after queue overflow") || !executeSensitive(task, cancelOnReject = false)) {
            task.cancel()
            droppedFrames.incrementAndGet()
            clearQueuedTasks()
            enterRecovery()
            return
        }
    }

    private fun queueCodecConfig(context: String): Boolean {
        val config = codecConfig?.copyOf() ?: return false
        val formatWidth = width
        val formatHeight = height
        if (formatWidth <= 0 || formatHeight <= 0) {
            config.fill(0)
            return false
        }
        val restore = SensitiveTask(listOf(config)) {
            val restored = try {
                transport.nativeSetFormat(handle, formatWidth, formatHeight, config)
            } catch (error: Throwable) {
                Log.w(TAG, "Codec configuration restore threw: $context", error)
                false
            }
            codecConfigNeedsSend = !restored
            if (!restored) {
                sendFailures.incrementAndGet()
                enterRecovery()
                Log.e(TAG, "Could not restore codec configuration $context")
            }
        }
        return executeSensitive(restore)
    }

    private fun executeSensitive(task: SensitiveTask, cancelOnReject: Boolean = true): Boolean {
        return try {
            executor.execute(task)
            true
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            // A frame task may be retried after stale queued frames are cleared.
            // Keep its owned buffers alive until the caller either retries or cancels it.
            if (cancelOnReject) task.cancel()
            false
        }
    }

    private fun clearQueuedTasks() {
        while (true) {
            val queued = queue.poll() ?: break
            val task = queued as? SensitiveTask ?: continue
            task.cancel()
            if (task.isVideoFrame) droppedFrames.incrementAndGet()
        }
    }

    private fun appendCsd(out: WipingByteArrayOutputStream, source: ByteBuffer?) {
        if (source == null) return
        val buffer = source.duplicate()
        val bytes = ByteArray(buffer.remaining())
        buffer.get(bytes)
        if (bytes.isEmpty()) return
        try {
            val hasStartCode = bytes.size >= 3 && bytes[0] == 0.toByte() && bytes[1] == 0.toByte() &&
                (bytes[2] == 1.toByte() || (bytes.size >= 4 && bytes[2] == 0.toByte() && bytes[3] == 1.toByte()))
            if (!hasStartCode) out.write(byteArrayOf(0, 0, 0, 1))
            out.write(bytes)
        } finally { bytes.fill(0) }
    }

    companion object { private const val TAG = "B-Link" }
}
