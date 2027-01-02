package com.blink.blink

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface

/**
 * H.264 hardware encoder fed by a Surface (the VirtualDisplay draws into it).
 * Output is Annex-B; every key frame is prefixed with SPS/PPS so a decoder can
 * start from any key frame.
 */
class VideoEncoder(private val onFrame: (ByteArray, Boolean, Long) -> Unit) {
    private var codec: MediaCodec? = null
    private var config: ByteArray? = null
    private val thread = HandlerThread("blink-venc").also { it.start() }
    private val handler = Handler(thread.looper)

    var inputSurface: Surface? = null
        private set

    companion object {
        private const val TAG = "BlinkVEnc"
        private const val MIME = MediaFormat.MIMETYPE_VIDEO_AVC

        /** Even size, long side <= maxSide, and supported by the device encoder. */
        fun fitSize(w: Int, h: Int, maxSide: Int): Pair<Int, Int> {
            var scale = minOf(1.0, maxSide.toDouble() / maxOf(w, h))
            val caps = try {
                val c = MediaCodec.createEncoderByType(MIME)
                val v = c.codecInfo.getCapabilitiesForType(MIME).videoCapabilities
                c.release()
                v
            } catch (e: Exception) {
                null
            }
            repeat(8) {
                val fw = (w * scale).toInt() and 1.inv()
                val fh = (h * scale).toInt() and 1.inv()
                if (caps == null || caps.isSizeSupported(fw, fh)) return Pair(fw, fh)
                scale *= 0.85
            }
            return Pair((w * scale).toInt() and 1.inv(), (h * scale).toInt() and 1.inv())
        }
    }

    private fun format(w: Int, h: Int, fps: Int, kbps: Int, extras: Boolean): MediaFormat =
        MediaFormat.createVideoFormat(MIME, w, h).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, kbps * 1000)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 6)
            // Surface input ignores KEY_FRAME_RATE: cap 90/120 Hz screens here.
            setFloat("max-fps-to-encoder", fps.toFloat())
            setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
            setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
            setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
            if (extras) {
                setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
                setInteger(MediaFormat.KEY_PRIORITY, 0) // real-time
                if (Build.VERSION.SDK_INT >= 30) setInteger(MediaFormat.KEY_LATENCY, 1)
                // A static screen produces no frames; repeat the last one so a
                // new viewer is never left waiting.
                setLong("repeat-previous-frame-after", 500_000L)
            }
        }

    private val callback = object : MediaCodec.Callback() {
        override fun onInputBufferAvailable(codec: MediaCodec, index: Int) {}

        override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
            try {
                val buf = codec.getOutputBuffer(index)
                if (buf != null && info.size > 0) {
                    val bytes = ByteArray(info.size)
                    buf.position(info.offset)
                    buf.limit(info.offset + info.size)
                    buf.get(bytes)
                    if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                        config = bytes
                    } else {
                        val key = info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0
                        val cfg = config
                        val out = if (key && cfg != null) cfg + bytes else bytes
                        onFrame(out, key, info.presentationTimeUs)
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "output", e)
            } finally {
                try { codec.releaseOutputBuffer(index, false) } catch (_: Exception) {}
            }
        }

        override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) {
            Log.e(TAG, "codec error", e)
        }

        override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {}
    }

    fun start(width: Int, height: Int, fps: Int, kbps: Int) {
        var c = MediaCodec.createEncoderByType(MIME)
        c.setCallback(callback, handler)
        try {
            c.configure(format(width, height, fps, kbps, true), null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        } catch (e: Exception) {
            // Some encoders reject CBR / latency hints: retry with the basics.
            Log.w(TAG, "configure with extras failed, retrying plain", e)
            c.release()
            c = MediaCodec.createEncoderByType(MIME)
            c.setCallback(callback, handler)
            c.configure(format(width, height, fps, kbps, false), null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        }
        inputSurface = c.createInputSurface()
        c.start()
        codec = c
    }

    fun requestKeyFrame() {
        try {
            codec?.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0) })
        } catch (e: Exception) {
            Log.w(TAG, "key frame request failed", e)
        }
    }

    fun setBitrate(kbps: Int) {
        try {
            codec?.setParameters(Bundle().apply { putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, kbps * 1000) })
        } catch (e: Exception) {
            Log.w(TAG, "bitrate change failed", e)
        }
    }

    fun stop() {
        try { codec?.stop() } catch (_: Exception) {}
        try { codec?.release() } catch (_: Exception) {}
        codec = null
        try { inputSurface?.release() } catch (_: Exception) {}
        inputSurface = null
        thread.quitSafely()
    }
}
