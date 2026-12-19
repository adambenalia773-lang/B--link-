package org.blink.app.capture

/**
 * Serializes sender keyframe recovery state across the MediaCodec callback thread
 * and the single native-send worker. A keyframe only clears recovery after its
 * encrypted UDP submission has actually succeeded.
 */
internal class VideoRecoveryGate(initiallyWaiting: Boolean = false) {
    private var waitingForKeyFrame = initiallyWaiting

    @Synchronized
    fun requiresKeyFrame(): Boolean = waitingForKeyFrame

    /** Queue-time admission. While recovering, dependent pictures are discarded. */
    @Synchronized
    fun shouldQueue(keyFrame: Boolean): Boolean = !waitingForKeyFrame || keyFrame

    /** Worker-time admission closes the race with an earlier queued send failure. */
    @Synchronized
    fun shouldSend(keyFrame: Boolean): Boolean = !waitingForKeyFrame || keyFrame

    /** Returns true only when the stream newly enters recovery. */
    @Synchronized
    fun enterRecovery(): Boolean {
        val transitioned = !waitingForKeyFrame
        waitingForKeyFrame = true
        return transitioned
    }

    /** Returns true when a failed send newly enters recovery. */
    @Synchronized
    fun onSendResult(keyFrame: Boolean, success: Boolean): Boolean {
        if (!success) {
            val transitioned = !waitingForKeyFrame
            waitingForKeyFrame = true
            return transitioned
        }
        if (keyFrame) waitingForKeyFrame = false
        return false
    }
}
