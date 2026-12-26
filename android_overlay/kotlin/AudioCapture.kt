package com.blink.blink

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.projection.MediaProjection
import android.util.Log

/**
 * Captures what the phone is playing (Android 10+, only apps that allow
 * capture) and encodes it as AAC-LC 48 kHz stereo. Packets are raw AAC frames
 * of 1024 samples (~21 ms); the 2-byte AudioSpecificConfig is reported once.
 */
class AudioCapture(
    private val projection: MediaProjection,
    private val onPacket: (ByteArray, Long) -> Unit,
    private val onConfig: (ByteArray) -> Unit,
) {
    companion object {
        const val SAMPLE_RATE = 48000
        const val CHANNELS = 2
        private const val TAG = "BlinkAudioCap"
    }

    @Volatile private var running = false
    private var thread: Thread? = null

    @SuppressLint("MissingPermission")
    fun start() {
        val cfg = AudioPlaybackCaptureConfiguration.Builder(projection)
            .addMatchingUsage(android.media.AudioAttributes.USAGE_MEDIA)
            .addMatchingUsage(android.media.AudioAttributes.USAGE_GAME)
            .addMatchingUsage(android.media.AudioAttributes.USAGE_UNKNOWN)
            .build()
        val fmt = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(SAMPLE_RATE)
            .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
            .build()
        val minBuf = AudioRecord.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT)
        val rec = AudioRecord.Builder()
            .setAudioFormat(fmt)
            .setBufferSizeInBytes(maxOf(minBuf, 8192) * 2)
            .setAudioPlaybackCaptureConfig(cfg)
            .build()

        val enc = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        val ef = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, SAMPLE_RATE, CHANNELS).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, 128_000)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
        }
        enc.configure(ef, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        enc.start()
        rec.startRecording()
        running = true
        thread = Thread({ loop(rec, enc) }, "blink-audio").also { it.start() }
    }

    private fun loop(rec: AudioRecord, enc: MediaCodec) {
        val pcm = ByteArray(4096) // 1024 stereo frames
        val info = MediaCodec.BufferInfo()
        var ptsUs = 0L
        try {
            while (running) {
                val n = rec.read(pcm, 0, pcm.size, AudioRecord.READ_BLOCKING)
                if (n <= 0) continue
                val idx = enc.dequeueInputBuffer(10_000)
                if (idx >= 0) {
                    val ib = enc.getInputBuffer(idx)!!
                    ib.clear()
                    ib.put(pcm, 0, n)
                    enc.queueInputBuffer(idx, 0, n, ptsUs, 0)
                    ptsUs += (n / 4) * 1_000_000L / SAMPLE_RATE
                }
                while (true) {
                    val oi = enc.dequeueOutputBuffer(info, 0)
                    if (oi < 0) break
                    val ob = enc.getOutputBuffer(oi)
                    if (ob != null && info.size > 0) {
                        val bytes = ByteArray(info.size)
                        ob.position(info.offset)
                        ob.limit(info.offset + info.size)
                        ob.get(bytes)
                        if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) onConfig(bytes)
                        else onPacket(bytes, info.presentationTimeUs)
                    }
                    enc.releaseOutputBuffer(oi, false)
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "loop", e)
        } finally {
            try { rec.stop() } catch (_: Exception) {}
            rec.release()
            try { enc.stop() } catch (_: Exception) {}
            enc.release()
        }
    }

    fun stop() {
        running = false
        thread?.join(500)
        thread = null
    }
}
