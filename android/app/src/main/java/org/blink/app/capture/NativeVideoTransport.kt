package org.blink.app.capture

/** JNI boundary to the existing BLP/Noise C++ transport. */
internal class NativeVideoTransport {
    external fun nativeConnect(host: String, port: Int, pairingCode: String): Long
    external fun nativeSetFormat(handle: Long, width: Int, height: Int, codecSpecificData: ByteArray): Boolean
    external fun nativeSendFrame(handle: Long, frame: ByteArray, ptsUs: Long, keyFrame: Boolean): Boolean
    external fun nativeSendAudio(handle: Long, frame: ByteArray, ptsUs: Long, sampleRate: Int, channels: Int, codecConfig: Boolean): Boolean
    external fun nativePollControl(handle: Long): ByteArray?
    external fun nativeReconnectCount(handle: Long): Int
    external fun nativeClose(handle: Long)

    companion object {
        init { System.loadLibrary("blink_native") }
    }
}
