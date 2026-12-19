package org.blink.app.capture

import android.content.Context
import android.media.MediaCodec
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Environment
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * Writes encoded AVC access units to MP4. MediaMuxer is created, configured,
 * written, stopped and released on one dedicated owner thread.
 */
internal class RecordingMuxerSink(context: Context) : EncodedFrameSink {
    private sealed interface Command {
        data class Configure(val width: Int, val height: Int, val csd0: ByteArray, val csd1: ByteArray?) : Command
        data class Frame(val bytes: ByteArray, val ptsUs: Long, val flags: Int) : Command
    }

    private val closed = AtomicBoolean(false)
    private val running = AtomicBoolean(true)
    private val queue = ArrayBlockingQueue<Command>(FRAME_QUEUE_CAPACITY + 1)
    private val queuedFrames = AtomicInteger(0)
    private val droppedFrames = AtomicLong(0)
    private val framesWritten = AtomicLong(0)
    private val ready = CountDownLatch(1)
    private val writerFinished = CountDownLatch(1)
    private val finalizedSuccessfully = AtomicBoolean(false)
    private val outputDir = context.getExternalFilesDir(Environment.DIRECTORY_MOVIES)
        ?: File(context.filesDir, "recordings")
    // Millisecond timestamps can collide when a user stops and starts rapidly.
    private val outputFile = File(outputDir, "BLink-${System.currentTimeMillis()}-${System.nanoTime()}.mp4")

    @Volatile private var writerFailed = false
    @Volatile private var initFailure: Throwable? = null
    @Volatile private var formatQueued = false
    @Volatile private var waitingForKeyFrame = true
    @Volatile private var writer: Thread? = null
    private var lastPtsUs = -1L

    init {
        check(outputDir.exists() || outputDir.mkdirs()) { "Could not create recording directory" }
        writer = Thread({ writeLoop() }, "B-Link-MP4-writer").apply {
            isDaemon = true
            start()
        }
        if (!ready.await(2, TimeUnit.SECONDS)) {
            running.set(false)
            runCatching { writer?.join(300) }
            throw IllegalStateException("Timed out while initializing MP4 writer")
        }
        initFailure?.let { throw IllegalStateException("Could not initialize MP4 recording", it) }
    }

    @Synchronized
    override fun onFormat(format: MediaFormat) {
        check(!closed.get()) { "Recording is closed" }
        check(!writerFailed) { "MP4 writer has failed" }
        check(!formatQueued) { "Recording format was already configured" }
        require(format.getString(MediaFormat.KEY_MIME) == MediaFormat.MIMETYPE_VIDEO_AVC)
        val width = format.getInteger(MediaFormat.KEY_WIDTH)
        val height = format.getInteger(MediaFormat.KEY_HEIGHT)
        require(width in 2..8192 && height in 2..8192) { "Invalid AVC recording dimensions" }
        val csd0 = copyBuffer(format.getByteBuffer("csd-0"))
            ?: throw IllegalArgumentException("AVC format is missing csd-0")
        val csd1 = copyBuffer(format.getByteBuffer("csd-1"))
        val command = Command.Configure(width, height, csd0, csd1)
        if (!queue.offer(command)) {
            csd0.fill(0)
            csd1?.fill(0)
            throw IllegalStateException("MP4 writer queue is full while configuring the stream")
        }
        formatQueued = true
    }

    @Synchronized
    override fun onFrame(data: ByteArray, presentationTimeUs: Long, flags: Int) {
        if (closed.get() || writerFailed || !formatQueued || data.isEmpty()) return
        if ((flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) return
        val keyFrame = (flags and MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0
        if (waitingForKeyFrame && !keyFrame) {
            droppedFrames.incrementAndGet()
            return
        }
        val currentQueued = queuedFrames.incrementAndGet()
        if (currentQueued > FRAME_QUEUE_CAPACITY) {
            queuedFrames.decrementAndGet()
            waitingForKeyFrame = true
            droppedFrames.incrementAndGet()
            return
        }
        val pts = if (presentationTimeUs > lastPtsUs) presentationTimeUs else lastPtsUs + 1L
        val copy = data.copyOf()
        if (!queue.offer(Command.Frame(copy, pts, if (keyFrame) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0))) {
            queuedFrames.decrementAndGet()
            copy.fill(0)
            waitingForKeyFrame = true
            droppedFrames.incrementAndGet()
            return
        }
        lastPtsUs = pts
        if (keyFrame) waitingForKeyFrame = false
    }

    private fun writeLoop() {
        var muxer: MediaMuxer? = null
        var videoTrack = -1
        var started = false
        try {
            muxer = MediaMuxer(outputFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            ready.countDown()
            while (running.get() || queue.isNotEmpty()) {
                val command = queue.poll(100, TimeUnit.MILLISECONDS) ?: continue
                when (command) {
                    is Command.Configure -> {
                        try {
                            check(videoTrack == -1) { "MP4 format was configured more than once" }
                            val mediaFormat = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, command.width, command.height)
                            mediaFormat.setByteBuffer("csd-0", ByteBuffer.wrap(command.csd0))
                            command.csd1?.let { mediaFormat.setByteBuffer("csd-1", ByteBuffer.wrap(it)) }
                            videoTrack = muxer.addTrack(mediaFormat)
                            muxer.start()
                            started = true
                        } finally {
                            command.csd0.fill(0)
                            command.csd1?.fill(0)
                        }
                    }
                    is Command.Frame -> {
                        queuedFrames.decrementAndGet()
                        try {
                            check(started && videoTrack >= 0) { "MP4 sample arrived before muxer start" }
                            val info = MediaCodec.BufferInfo().apply {
                                set(0, command.bytes.size, command.ptsUs, command.flags)
                            }
                            muxer.writeSampleData(videoTrack, ByteBuffer.wrap(command.bytes), info)
                            framesWritten.incrementAndGet()
                        } finally {
                            command.bytes.fill(0)
                        }
                    }
                }
            }
        } catch (error: InterruptedException) {
            Thread.currentThread().interrupt()
            writerFailed = true
        } catch (error: Throwable) {
            writerFailed = true
            initFailure = error
        } finally {
            ready.countDown()
            while (true) {
                when (val command = queue.poll() ?: break) {
                    is Command.Frame -> {
                        queuedFrames.decrementAndGet()
                        command.bytes.fill(0)
                    }
                    is Command.Configure -> {
                        command.csd0.fill(0)
                        command.csd1?.fill(0)
                    }
                }
            }
            try {
                if (started) muxer?.stop()
            } catch (_: Throwable) {
                writerFailed = true
            }
            try {
                muxer?.release()
            } catch (_: Throwable) {
                writerFailed = true
            }
            if (framesWritten.get() == 0L || writerFailed || !started) {
                runCatching { outputFile.delete() }
            } else {
                finalizedSuccessfully.set(true)
            }
            writerFinished.countDown()
        }
    }

    @Synchronized
    override fun close() {
        // Serialize shutdown with onFormat/onFrame. Without this, the writer
        // could observe an empty queue and exit between a callback's closed
        // check and its queue.offer(), leaving an unwiped frame behind.
        if (!closed.compareAndSet(false, true)) return
        running.set(false)
        val activeWriter = writer
        if (activeWriter != null && Thread.currentThread() !== activeWriter) {
            // Do not interrupt a MediaMuxer write: the owner thread drains queued
            // samples and finalizes the MP4 container before releasing the file.
            runCatching { activeWriter.join(CLOSE_JOIN_MS) }
        }
    }

    fun outputPath(): String = outputFile.absolutePath
    fun isFinalizedSuccessfully(): Boolean = writerFinished.count == 0L && finalizedSuccessfully.get()
    fun recordedFrames(): Long = framesWritten.get()
    fun droppedRecordingFrames(): Long = droppedFrames.get()

    private fun copyBuffer(source: ByteBuffer?): ByteArray? {
        if (source == null) return null
        val duplicate = source.duplicate()
        if (!duplicate.hasRemaining()) return null
        return ByteArray(duplicate.remaining()).also { duplicate.get(it) }
    }

    private companion object {
        const val FRAME_QUEUE_CAPACITY = 8
        const val CLOSE_JOIN_MS = 2_500L
    }
}

/** Fans encoder callbacks to live transport and optional local recorder. */
internal class CompositeEncodedFrameSink(
    private val primary: EncodedFrameSink?,
    private val recorder: RecordingMuxerSink?
) : EncodedFrameSink {
    override fun onFormat(format: MediaFormat) {
        primary?.onFormat(format)
        runCatching { recorder?.onFormat(format) }.onFailure { runCatching { recorder?.close() } }
    }

    override fun onFrame(data: ByteArray, presentationTimeUs: Long, flags: Int) {
        primary?.onFrame(data, presentationTimeUs, flags)
        runCatching { recorder?.onFrame(data, presentationTimeUs, flags) }.onFailure { runCatching { recorder?.close() } }
    }

    override fun close() {
        try { primary?.close() } finally { recorder?.close() }
    }

    fun recordingPath(): String? = recorder?.outputPath()
    fun completedRecordingPath(): String? = recorder?.takeIf { it.isFinalizedSuccessfully() }?.outputPath()
}
