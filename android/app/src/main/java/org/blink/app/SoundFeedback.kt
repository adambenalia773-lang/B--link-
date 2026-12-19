package org.blink.app

import android.media.AudioManager
import android.media.ToneGenerator

/** Small local UI tones; these are not remote-system-audio capture. */
class SoundFeedback {
    private var tone: ToneGenerator? = runCatching {
        ToneGenerator(AudioManager.STREAM_NOTIFICATION, 55)
    }.getOrNull()

    fun connected(enabled: Boolean) {
        if (enabled) tone?.startTone(ToneGenerator.TONE_PROP_ACK, 110)
    }

    fun disconnected(enabled: Boolean) {
        if (enabled) tone?.startTone(ToneGenerator.TONE_PROP_NACK, 140)
    }

    fun close() {
        tone?.release()
        tone = null
    }
}
