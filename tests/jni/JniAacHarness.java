import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.blink.app.capture.NativeVideoReceiver;
import org.blink.app.capture.NativeVideoTransport;

/** Carries real FFmpeg AAC-LC access units through the encrypted Noise/BLP JNI path. */
public final class JniAacHarness {
    public static void main(String[] args) throws Exception {
        int port = Integer.parseInt(args[0]);
        Path configPath = Path.of(args[1]);
        List<byte[]> expectedFrames = new ArrayList<>();
        for (int i = 2; i < args.length; i++) expectedFrames.add(Files.readAllBytes(Path.of(args[i])));
        if (expectedFrames.size() < 8) throw new AssertionError("expected at least eight real AAC access units");

        byte[] expectedConfig = Files.readAllBytes(configPath);
        String code = "31415926535897932384";
        CountDownLatch receivedConfig = new CountDownLatch(1);
        CountDownLatch receivedFrames = new CountDownLatch(expectedFrames.size());
        AtomicInteger frameIndex = new AtomicInteger();
        AtomicReference<String> error = new AtomicReference<>();
        NativeVideoReceiver receiver = new NativeVideoReceiver(new NativeVideoReceiver.Listener() {
            @Override public void onState(String state) { }
            @Override public void onVideoConfig(int width, int height, byte[] data) { }
            @Override public void onVideoFrame(long ptsUs, boolean keyFrame, byte[] data) { }
            @Override public void onAudioConfig(int sampleRate, int channels, byte[] data) {
                if (sampleRate != 48000 || channels != 2 || !Arrays.equals(expectedConfig, data))
                    error.compareAndSet(null, "AAC-LC codec configuration changed in encrypted transport");
                receivedConfig.countDown();
            }
            @Override public void onAudioFrame(long ptsUs, byte[] data) {
                int index = frameIndex.getAndIncrement();
                if (index >= expectedFrames.size()) {
                    error.compareAndSet(null, "receiver delivered too many AAC frames");
                } else {
                    if (!Arrays.equals(expectedFrames.get(index), data))
                        error.compareAndSet(null, "AAC access-unit bytes changed at index " + index);
                    long expectedPts = index * 21333L;
                    if (ptsUs != expectedPts)
                        error.compareAndSet(null, "AAC PTS mismatch at index " + index + ": " + ptsUs);
                }
                receivedFrames.countDown();
            }
        });
        long receiverHandle = receiver.nativeStartReceiver(port, code, receiver);
        NativeVideoTransport sender = new NativeVideoTransport();
        long senderHandle = 0;
        try {
            senderHandle = sender.nativeConnect("127.0.0.1", port, code);
            if (senderHandle == 0) throw new AssertionError("AAC sender failed to pair");
            if (!sender.nativeSendAudio(senderHandle, expectedConfig, 0L, 48000, 2, true))
                throw new AssertionError("AAC codec configuration send failed");
            if (!receivedConfig.await(3, TimeUnit.SECONDS)) throw new AssertionError("AAC codec config callback timed out");
            for (int i = 0; i < expectedFrames.size(); i++) {
                if (!sender.nativeSendAudio(senderHandle, expectedFrames.get(i), i * 21333L, 48000, 2, false))
                    throw new AssertionError("AAC frame send failed at index " + i);
            }
            if (!receivedFrames.await(5, TimeUnit.SECONDS))
                throw new AssertionError("timed out waiting for real AAC access units; received=" + frameIndex.get());
            if (error.get() != null) throw new AssertionError(error.get());
            System.out.println("JNI_REAL_AAC_ACCESS_UNITS_PASS frames=" + expectedFrames.size() +
                " config_bytes=" + expectedConfig.length + " exact_payloads=true 48kHz_stereo_AAC-LC");
        } finally {
            if (senderHandle != 0) sender.nativeClose(senderHandle);
            receiver.nativeStopReceiver(receiverHandle);
            Arrays.fill(expectedConfig, (byte) 0);
            for (byte[] frame : expectedFrames) Arrays.fill(frame, (byte) 0);
        }
    }
}
