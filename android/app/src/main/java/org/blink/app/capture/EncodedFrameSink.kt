package org.blink.app.capture

import android.content.Context
import android.media.MediaFormat
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.OutputStreamWriter

/** Consumer seam: a future JNI transport can implement this without changing capture. */
interface EncodedFrameSink : AutoCloseable {
    fun onFormat(format: MediaFormat)
    fun onFrame(data: ByteArray, presentationTimeUs: Long, flags: Int)
}

/** Safe first-stage sink. Files remain in app-private storage; nothing is broadcast. */
class PrivateH264FileSink(context: Context) : EncodedFrameSink {
    private val stamp = System.currentTimeMillis()
    private val videoFile = File(context.filesDir, "capture-$stamp.h264")
    private val indexFile = File(context.filesDir, "capture-$stamp.csv")
    private val video = BufferedOutputStream(FileOutputStream(videoFile))
    private val index = OutputStreamWriter(FileOutputStream(indexFile))

    init { index.write("pts_us,size,flags\n") }

    @Synchronized
    override fun onFormat(format: MediaFormat) {
        index.write("# format=${format.getString(MediaFormat.KEY_MIME)},width=${format.getInteger(MediaFormat.KEY_WIDTH)},height=${format.getInteger(MediaFormat.KEY_HEIGHT)}\n")
        index.flush()
    }

    @Synchronized
    override fun onFrame(data: ByteArray, presentationTimeUs: Long, flags: Int) {
        video.write(data)
        index.write("$presentationTimeUs,${data.size},$flags\n")
    }

    @Synchronized
    override fun close() {
        runCatching { video.flush(); video.close() }
        runCatching { index.flush(); index.close() }
    }

    fun videoPath(): String = videoFile.absolutePath
}
