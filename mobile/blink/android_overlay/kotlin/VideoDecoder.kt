package com.blink.blink

import android.graphics.SurfaceTexture
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import java.util.concurrent.LinkedBlockingQueue

/** H.264 decoder drawing straight into a Flutter texture. */
class VideoDecoder(private val texture: SurfaceTexture) {
    private val mime = MediaFormat.MIMETYPE_VIDEO_AVC
    private var codec: MediaCodec? = null
    private var surface: Surface? = null
    private val freeInputs = LinkedBlockingQueue<Int>()
    private val thread = HandlerThread("blink-vdec").also { it.start() }
    private val handler = Handler(thread.looper)

    fun configure(w: Int, h: Int) {
        releaseCodec()
        texture.setDefaultBufferSize(w, h)
        val s = Surface(texture)
        surface = s
        val fmt = MediaFormat.createVideoFormat(mime, w, h).apply {
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, w * h)
            if (Build.VERSION.SDK_INT >= 30) setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
            setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
            setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
            setInteger(MediaFormat.KEY_PRIORITY, 0)
            // Vendor switches; unknown keys are ignored by other decoders.
            setInteger("vendor.qti-ext-dec-low-latency.enable", 1)
            setInteger("vendor.low-latency.enable", 1)
        }
        val c = MediaCodec.createDecoderByType(mime)
        c.setCallback(object : MediaCodec.Callback() {
            override fun onInputBufferAvailable(codec: MediaCodec, index: Int) {
                freeInputs.offer(index)
            }

            override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                try { codec.releaseOutputBuffer(index, info.size > 0) } catch (_: Exception) {}
            }

            override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) {
                Log.e("BlinkVDec", "codec error", e)
            }

            override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {}
        }, handler)
        c.configure(fmt, s, null, 0)
        c.start()
        codec = c
    }

    /** False means "no free input buffer / bad frame": the viewer must wait for a key frame. */
    fun feed(data: ByteArray, ptsUs: Long): Boolean {
        val c = codec ?: return false
        val idx = freeInputs.poll(8, java.util.concurrent.TimeUnit.MILLISECONDS) ?: return false
        return try {
            val ib = c.getInputBuffer(idx) ?: return false
            if (ib.capacity() < data.size) {
                c.queueInputBuffer(idx, 0, 0, ptsUs, 0)
                return false
            }
            ib.clear()
            ib.put(data)
            c.queueInputBuffer(idx, 0, data.size, ptsUs, 0)
            true
        } catch (e: Exception) {
            Log.w("BlinkVDec", "feed", e)
            false
        }
    }

    private fun releaseCodec() {
        try { codec?.stop() } catch (_: Exception) {}
        try { codec?.release() } catch (_: Exception) {}
        codec = null
        freeInputs.clear()
        try { surface?.release() } catch (_: Exception) {}
        surface = null
    }

    fun release() {
        releaseCodec()
        thread.quitSafely()
    }
}
