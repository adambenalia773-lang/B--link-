package com.blink.blink

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaFormat
import android.util.Log
import java.nio.ByteBuffer
import java.util.concurrent.LinkedBlockingDeque
import java.util.concurrent.TimeUnit

/**
 * Decodes AAC packets and plays them. Latency is bounded the same way as the
 * Dart reference (AudioJitterBuffer): above MAX_QUEUE packets the oldest are
 * dropped down to TARGET_QUEUE.
 */
class AudioPlayer {
    companion object {
        private const val TARGET_QUEUE = 4
        private const val MAX_QUEUE = 12
        private const val TAG = "BlinkAudioPlay"
    }

    private val queue = LinkedBlockingDeque<ByteArray>()
    @Volatile private var running = false
    private var thread: Thread? = null

    fun start(sampleRate: Int, channels: Int, csd0: ByteArray) {
        val fmt = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, sampleRate, channels).apply {
            setByteBuffer("csd-0", ByteBuffer.wrap(csd0))
        }
        val dec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        dec.configure(fmt, null, null, 0)
        dec.start()

        val mask = if (channels == 1) AudioFormat.CHANNEL_OUT_MONO else AudioFormat.CHANNEL_OUT_STEREO
        val minBuf = AudioTrack.getMinBufferSize(sampleRate, mask, AudioFormat.ENCODING_PCM_16BIT)
        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(mask)
                    .build()
            )
            .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(maxOf(minBuf * 2, 16384))
            .build()
        track.play()
        running = true
        thread = Thread({ loop(dec, track) }, "blink-aplay").also { it.start() }
    }

    fun feed(packet: ByteArray) {
        queue.addLast(packet)
        if (queue.size > MAX_QUEUE) {
            while (queue.size > TARGET_QUEUE) queue.pollFirst()
        }
    }

    private fun loop(dec: MediaCodec, track: AudioTrack) {
        val info = MediaCodec.BufferInfo()
        var pts = 0L
        try {
            while (running) {
                val p = queue.poll(20, TimeUnit.MILLISECONDS)
                if (p != null) {
                    val idx = dec.dequeueInputBuffer(10_000)
                    if (idx >= 0) {
                        val ib = dec.getInputBuffer(idx)!!
                        ib.clear()
                        ib.put(p)
                        dec.queueInputBuffer(idx, 0, p.size, pts, 0)
                        pts += 21_333
                    }
                }
                while (true) {
                    val oi = dec.dequeueOutputBuffer(info, 0)
                    if (oi < 0) break
                    val ob = dec.getOutputBuffer(oi)
                    if (ob != null && info.size > 0) {
                        val pcm = ByteArray(info.size)
                        ob.position(info.offset)
                        ob.limit(info.offset + info.size)
                        ob.get(pcm)
                        track.write(pcm, 0, pcm.size)
                    }
                    dec.releaseOutputBuffer(oi, false)
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "loop", e)
        } finally {
            try { track.stop() } catch (_: Exception) {}
            track.release()
            try { dec.stop() } catch (_: Exception) {}
            dec.release()
        }
    }

    fun release() {
        running = false
        thread?.join(500)
        thread = null
        queue.clear()
    }
}
