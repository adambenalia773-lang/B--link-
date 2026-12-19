#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/android/content" "$TMP/android/media" "$TMP/android/os" "$TMP/org/blink/app/capture"
cat > "$TMP/android/content/Context.kt" <<'KOTLIN'
package android.content
import java.io.File
open class Context {
    val filesDir = File(System.getProperty("java.io.tmpdir"), "blink-recorder-test").apply { mkdirs() }
    fun getExternalFilesDir(type: String?): File? = File(filesDir, type ?: "").apply { mkdirs() }
}
KOTLIN
cat > "$TMP/android/os/Environment.kt" <<'KOTLIN'
package android.os
object Environment { const val DIRECTORY_MOVIES = "Movies" }
KOTLIN
cat > "$TMP/android/media/Media.kt" <<'KOTLIN'
package android.media
import java.io.File
import java.nio.ByteBuffer
class MediaFormat private constructor(private val values: MutableMap<String, Any>) {
    fun getString(key: String): String? = values[key] as? String
    fun getInteger(key: String): Int = values[key] as Int
    fun getByteBuffer(key: String): ByteBuffer? = (values[key] as? ByteBuffer)?.duplicate()
    fun setByteBuffer(key: String, value: ByteBuffer) { values[key] = value }
    companion object {
        const val KEY_MIME="mime"; const val KEY_WIDTH="width"; const val KEY_HEIGHT="height"
        const val MIMETYPE_VIDEO_AVC="video/avc"
        fun createVideoFormat(mime: String, width: Int, height: Int) =
            MediaFormat(mutableMapOf(KEY_MIME to mime, KEY_WIDTH to width, KEY_HEIGHT to height))
        fun fixture() = MediaFormat(mutableMapOf(
            KEY_MIME to MIMETYPE_VIDEO_AVC, KEY_WIDTH to 640, KEY_HEIGHT to 480,
            "csd-0" to ByteBuffer.wrap(byteArrayOf(1, 2, 3)),
            "csd-1" to ByteBuffer.wrap(byteArrayOf(4, 5, 6))
        ))
    }
}
class MediaCodec {
    class BufferInfo { var offset=0; var size=0; var pts=0L; var flags=0
        fun set(offset:Int,size:Int,pts:Long,flags:Int) { this.offset=offset; this.size=size; this.pts=pts; this.flags=flags }
    }
    companion object { const val BUFFER_FLAG_KEY_FRAME=1; const val BUFFER_FLAG_CODEC_CONFIG=2 }
}
class MediaMuxer(path:String, format:Int) {
    init { File(path).createNewFile(); checkThread() }
    fun addTrack(format:MediaFormat):Int { checkThread(); State.addTracks++; return 0 }
    fun start() { checkThread(); State.starts++ }
    fun writeSampleData(track:Int, data:ByteBuffer, info:MediaCodec.BufferInfo) {
        checkThread()
        if (State.failOnWrite) error("simulated storage write failure")
        State.samples++
    }
    fun stop() { checkThread(); State.stops++ }
    fun release() { checkThread(); State.releases++ }
    private fun checkThread() {
        val current = Thread.currentThread().id
        synchronized(State) {
            if (State.ownerThread == null) State.ownerThread = current
            else if (State.ownerThread != current) State.sameThread = false
        }
    }
    object OutputFormat { const val MUXER_OUTPUT_MPEG_4=0 }
    object State {
        @Volatile var ownerThread:Long?=null
        @Volatile var sameThread=true
        @Volatile var addTracks=0; @Volatile var starts=0; @Volatile var samples=0
        @Volatile var stops=0; @Volatile var releases=0
        @Volatile var failOnWrite=false
    }
}
KOTLIN
cat > "$TMP/org/blink/app/capture/RecorderTest.kt" <<'KOTLIN'
package org.blink.app.capture
import android.content.Context
import android.media.MediaCodec
import android.media.MediaFormat
import android.media.MediaMuxer
fun main() {
    val recorder = RecordingMuxerSink(Context())
    recorder.onFormat(MediaFormat.fixture())
    recorder.onFrame(byteArrayOf(8, 8), 10L, 0) // A delta frame cannot start an MP4 track.
    recorder.onFrame(byteArrayOf(1, 2, 3), 20L, MediaCodec.BUFFER_FLAG_KEY_FRAME)
    recorder.onFrame(byteArrayOf(4, 5), 30L, 0)
    recorder.close()
    recorder.close()
    check(recorder.recordedFrames() == 2L) { "Expected 2 recorded frames, got ${recorder.recordedFrames()}" }
    check(recorder.droppedRecordingFrames() == 1L) { "Initial non-keyframe was not rejected" }
    check(recorder.isFinalizedSuccessfully()) { "Completed recording was not marked finalized" }
    check(MediaMuxer.State.sameThread) { "MediaMuxer methods crossed writer threads" }
    check(MediaMuxer.State.addTracks == 1 && MediaMuxer.State.starts == 1)
    check(MediaMuxer.State.samples == 2 && MediaMuxer.State.stops == 1 && MediaMuxer.State.releases == 1)

    MediaMuxer.State.failOnWrite = true
    val failedRecorder = RecordingMuxerSink(Context())
    failedRecorder.onFormat(MediaFormat.fixture())
    failedRecorder.onFrame(byteArrayOf(9, 9), 100L, MediaCodec.BUFFER_FLAG_KEY_FRAME)
    failedRecorder.close()
    check(!failedRecorder.isFinalizedSuccessfully()) { "Writer failure was incorrectly reported as a saved MP4" }
    check(!java.io.File(failedRecorder.outputPath()).exists()) { "Incomplete MP4 was not deleted" }
    println("RECORDING_MUXER_THREAD_OWNERSHIP: PASS (single thread, keyframe start, orderly close, write-failure cleanup)")
}
KOTLIN
kotlinc "$TMP/android/content/Context.kt" "$TMP/android/os/Environment.kt" "$TMP/android/media/Media.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/EncodedFrameSink.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/RecordingMuxerSink.kt" \
  "$TMP/org/blink/app/capture/RecorderTest.kt" -include-runtime -d "$TMP/recording-test.jar"
java -jar "$TMP/recording-test.jar"
