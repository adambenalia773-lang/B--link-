import org.blink.app.capture.NativeVideoTransport;

/** Sends deterministic H.264-shaped fixtures through the real JNI/C++ secure sender. */
public final class JniStreamHarness {
    static byte[] fixture(int size, int seed, int nalType) {
        byte[] out = new byte[size];
        for (int i = 0; i < size; i++) out[i] = (byte) ((i * 31 + seed) & 0xff);
        out[0] = 0; out[1] = 0; out[2] = 0; out[3] = 1; out[4] = (byte) nalType;
        return out;
    }
    public static void main(String[] args) {
        NativeVideoTransport transport = new NativeVideoTransport();
        long handle = transport.nativeConnect("127.0.0.1", Integer.parseInt(args[0]), args[1]);
        if (handle == 0) throw new AssertionError("nativeConnect returned zero");
        try {
            if (!transport.nativeSetFormat(handle, 640, 360, fixture(52, 4, 0x67)))
                throw new AssertionError("codec configuration send failed");
            if (!transport.nativeSendFrame(handle, fixture(8500, 8, 0x65), 33333L, true))
                throw new AssertionError("IDR access unit send failed");
            if (!transport.nativeSendFrame(handle, fixture(2100, 12, 0x41), 66666L, false))
                throw new AssertionError("delta access unit send failed");
            System.out.println("JNI_NATIVE_STREAM_SEND_PASS video_frames=2 codec_config=1");
        } finally {
            transport.nativeClose(handle);
        }
    }
}
