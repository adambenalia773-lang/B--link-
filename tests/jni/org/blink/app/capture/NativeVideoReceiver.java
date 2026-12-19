package org.blink.app.capture;

/** Host-JVM declaration matching android/app/.../NativeVideoReceiver.kt for JNI testing. */
public final class NativeVideoReceiver {
    public interface Listener {
        void onState(String state);
        void onVideoConfig(int width, int height, byte[] data);
        void onVideoFrame(long ptsUs, boolean keyFrame, byte[] data);
        void onAudioConfig(int sampleRate, int channels, byte[] data);
        void onAudioFrame(long ptsUs, byte[] data);
    }
    private final Listener listener;
    public NativeVideoReceiver(Listener listener) { this.listener = listener; }
    static { System.loadLibrary("blink_native"); }
    public native long nativeStartReceiver(int port, String pairingCode, NativeVideoReceiver callback);
    public native boolean nativeRotatePairingCode(long handle, String newCode);
    public native boolean nativeSendControl(long handle, byte[] payload);
    public native void nativeStopReceiver(long handle);
    public void onNativeState(String state) { listener.onState(state); }
    public void onNativeVideoConfig(int width, int height, byte[] data) { listener.onVideoConfig(width, height, data); }
    public void onNativeVideoFrame(long ptsUs, boolean keyFrame, byte[] data) {
        listener.onVideoFrame(ptsUs, keyFrame, data);
    }
    public void onNativeAudioConfig(int sampleRate, int channels, byte[] data) {
        listener.onAudioConfig(sampleRate, channels, data);
    }
    public void onNativeAudioFrame(long ptsUs, byte[] data) { listener.onAudioFrame(ptsUs, data); }
}
