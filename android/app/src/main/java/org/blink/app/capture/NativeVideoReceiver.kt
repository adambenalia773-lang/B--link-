package org.blink.app.capture

import java.util.concurrent.atomic.AtomicLong

/** Native authenticated BLP receiver. Callbacks arrive on its dedicated native worker thread. */
class NativeVideoReceiver(
    private val listener: Listener,
    port: Int,
    pairingCode: String
) : AutoCloseable {
    interface Listener {
        fun onState(state: String)
        fun onVideoConfig(width: Int, height: Int, codecSpecificData: ByteArray)
        fun onVideoFrame(ptsUs: Long, keyFrame: Boolean, data: ByteArray)
        fun onAudioConfig(sampleRate: Int, channels: Int, codecSpecificData: ByteArray)
        fun onAudioFrame(ptsUs: Long, data: ByteArray)
    }

    private val handle = AtomicLong(nativeStartReceiver(port, pairingCode, this))

    init { check(handle.get() != 0L) { "Native receiver failed to start" } }

    // These methods are invoked from the C++ receiver thread. Implementations must be thread-safe.
    fun onNativeState(state: String) = listener.onState(state)
    fun onNativeVideoConfig(width: Int, height: Int, data: ByteArray) =
        listener.onVideoConfig(width, height, data)
    fun onNativeVideoFrame(ptsUs: Long, keyFrame: Boolean, data: ByteArray) =
        listener.onVideoFrame(ptsUs, keyFrame, data)
    fun onNativeAudioConfig(sampleRate: Int, channels: Int, data: ByteArray) =
        listener.onAudioConfig(sampleRate, channels, data)
    fun onNativeAudioFrame(ptsUs: Long, data: ByteArray) = listener.onAudioFrame(ptsUs, data)

    /** Replaces the one-time pairing code without interrupting an established video session. */
    @Synchronized
    fun rotatePairingCode(newCode: String): Boolean {
        val current = handle.get()
        if (current == 0L) return false
        return nativeRotatePairingCode(current, newCode)
    }

    /** Send a bounded authenticated multi-pointer touch event to the paired screen source. */
    @Synchronized
    fun sendControl(payload: ByteArray): Boolean {
        if (payload.isEmpty() || payload.size > 320) return false
        val current = handle.get()
        return current != 0L && nativeSendControl(current, payload)
    }

    @Synchronized
    override fun close() {
        val current = handle.getAndSet(0L)
        if (current != 0L) nativeStopReceiver(current)
    }

    private external fun nativeStartReceiver(port: Int, pairingCode: String, callback: NativeVideoReceiver): Long
    private external fun nativeRotatePairingCode(handle: Long, pairingCode: String): Boolean
    private external fun nativeSendControl(handle: Long, payload: ByteArray): Boolean
    private external fun nativeStopReceiver(handle: Long)

    companion object {
        init { System.loadLibrary("blink_native") }
    }
}
