package org.blink.app.capture;
/** Host-JVM test declaration matching the Android Kotlin JNI class. */
public final class NativeVideoTransport {
    static { System.loadLibrary("blink_native"); }
    public native long nativeConnect(String host, int port, String pairingCode);
    public native boolean nativeSetFormat(long handle, int width, int height, byte[] codecSpecificData);
    public native boolean nativeSendFrame(long handle, byte[] frame, long ptsUs, boolean keyFrame);
    public native boolean nativeSendAudio(long handle, byte[] frame, long ptsUs, int sampleRate, int channels, boolean codecConfig);
    public native byte[] nativePollControl(long handle);
    public native void nativeClose(long handle);
}
