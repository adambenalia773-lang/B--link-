# H.264 secure-stream milestone (2026-12-16)

## Implemented in the working tree

- `core/transport/video_stream.hpp`: H.264 access-unit packetizer, conservative 1100-byte plaintext fragments, bounded four-frame reassembler, metadata consistency checks and keyframe recovery after frame-ID gaps.
- `tools/blink.cpp`: `video-receive <port> <output.h264> [sessions] [bind-ip]`, using the existing Noise/BLP session and writing recovered codec configuration/access units to an elementary stream.
- Android source: MediaProjection foreground service, MediaCodec AVC encoder, receiver IP/port/code fields, bounded serial sender queue, codec-config-before-picture ordering, and keyframe recovery after queue overflow.
- JNI bridge: `nativeConnect`, `nativeSetFormat`, `nativeSendFrame`, and `nativeClose` call the existing C++ secure transport. There is no plaintext UDP sender path.
- Android CMake/Gradle wiring expects an ABI-matched `libsodium.so` under `android/app/src/main/jniLibs/<ABI>/`.

## Linux verification performed

1. `tests/integration/video_stream_test.cpp` passed. Two independent UDP sockets performed Noise pairing and transferred fragmented synthetic H.264-shaped codec configuration and access units through authenticated BLP records. One intermediate frame ID was intentionally absent; the dependent delta access unit was discarded and the next keyframe recovered the stream. Output access-unit bytes matched the fixtures exactly. This is a loopback transport test, not an H.264 decode test.
2. JNI source compiled as a host shared library against the installed JDK headers and libsodium.
3. A Java host-JVM harness loaded that native library, called the same JNI methods as the Android Kotlin class, connected to `blink video-receive` over UDP, and sent one codec-configuration access unit, one IDR-shaped fixture and one delta-shaped fixture.
4. Receiver output: 10,652 bytes. Expected fixture output: 10,652 bytes. SHA-256 on both sides: `659f60a5a3687ce23cc3511ebf64f48b3ff5df89013028e9c83ecf3114371b5b`. All bytes matched.
5. The existing virtual-endpoint file-transfer simulation passed separately: two process identities on 127.0.0.2/127.0.0.3, two handshakes, byte-identical files, and replay/tamper/plaintext probes rejected.
6. The 300-case Noise differential test and synthetic PCAP auditor tests passed in their prior run. The newly added video integration and host-JVM/JNI tests also passed individually.

## Not verified / remaining gates

- The Android Gradle/CMake build was not run: the workspace has no Android SDK/NDK, Gradle installation or Android ABI libsodium binaries.
- No APK was built or installed. MediaProjection, MediaCodec output, JNI loading on Android, ARM64 linking and Android foreground-service behavior have not been tested on a phone.
- The sender uses UDP best-effort delivery. It does not retransmit video packets or receive remote keyframe-request feedback. After packet loss, the receiver waits for a future keyframe (configured at a two-second interval) before resuming dependent pictures.
- The receiver is a CLI file writer, not a live display or Android/TV rendering application.
- The initial JNI fixtures are deterministic H.264-shaped byte sequences, not real encoded pictures. The later FFmpeg/libx264 Annex-B loopback test described below validates a real encoded H.264 stream and successful FFmpeg decoding, but not Android MediaCodec.
- This does not establish real Wi-Fi, Wi-Fi Direct, hotspot range, throughput or two-physical-device behavior.

## Receiver-side JNI and Android decoder source (additional work)

Added `blink_receiver_jni.cpp`, which runs the existing Noise/BLP `Responder` in a native worker, authenticates/decrypts records, reassembles bounded H.264 access units, and calls Java/Kotlin callbacks for codec configuration, frames and connection state. Added `NativeVideoReceiver.kt`, `H264SurfaceDecoder.kt` and `ReceiverActivity.kt`; the Android UI displays a local address/port and a ten-minute random pairing code, then decodes received H.264 to a `SurfaceView`.

Host validation: `tests/jni/jni_bidirectional_receiver.py` compiles both native JNI translation units against the host JDK and libsodium, runs a Java receiver callback object and a JNI sender, and verifies codec configuration (52 bytes), IDR access unit (8,500 bytes), delta access unit (2,100 bytes), and authenticated disconnect callback. This is a host-JVM/loopback test, not an Android runtime, Wi-Fi, or MediaCodec test. Android SDK/NDK/Gradle and a physical Android receiver remain unavailable in this environment.

## Real Annex-B H.264 transport test (added after initial milestone)

Added `tools/h264_annexb.hpp` and the CLI command:

```sh
./build/blink video-send <receiver-ip> <port> <20-hex-code> <input.h264> <width> <height> <fps> [bind-ip]
```

The parser separates the leading Annex-B codec configuration (including SPS/PPS)
from coded access units. The sender transmits the configuration first, then each
access unit in authenticated BLP fragments, paced using the supplied frame rate.
The per-session BLP packet `seq` is now unique and monotonically increasing for
every transmitted fragment; `frame` remains the access-unit identity.

Verified on Linux with FFmpeg/libx264 and FFprobe:

- Generated and transferred three valid FFmpeg/libx264 H.264 test-pattern
  streams over three independent authenticated sessions:

  | Resolution / rate | Frames | Bytes | SHA-256 |
  |---|---:|---:|---|
  | 320x180 @ 10 fps | 10 | 40,792 | `7dbc5da00d06caac4133b85aa8ee83bd1457712735902e42a533e4629ea1b380` |
  | 640x360 @ 15 fps | 12 | 119,308 | `608a0b3dc07a3ac6bea66d780a5cde3ef9fee7bc70e4bd564d7da0dcbcc38ed4` |
  | 1280x720 @ 10 fps | 8 | 315,661 | `c86e864494dcf36f98f268f14ef670bd7e3b6c2cbbc18b481916e0a18b130e7e` |

- Total transferred: 475,761 bytes. Every received file was byte-identical
  to its source, and the SHA-256 digests matched. FFprobe confirmed each
  resolution and frame count; FFmpeg decoded all three received streams.

This is a real encoded H.264 elementary stream, not synthetic H.264-shaped
bytes. It still uses a generated test pattern and loopback network: it does not
verify Android MediaCodec output, Android JNI loading, actual screen capture,
wireless hardware, Wi-Fi Direct, or physical devices.

## Bidirectional host-JVM JNI check (latest)

`tests/jni/jni_bidirectional_receiver.py` builds both JNI translation units as a
host shared library, starts the native BLP responder and sender in one JVM, and
checks Java callback delivery. It passed with codec config 52 bytes, IDR access
unit 8,500 bytes and delta access unit 2,100 bytes, with two frames delivered
and an authenticated disconnect callback. This is Linux/JVM/loopback validation,
not an Android runtime test.


## Android dependency packaging update

The Android app now uses the official libsodium shared-library AAR through
Android Prefab (`buildFeatures.prefab true`, `find_package(sodium REQUIRED
CONFIG)`, target `sodium::sodium`). `android/scripts/build-libsodium-aar.sh` downloads
the official stable source archive, verifies its Minisign signature, invokes
`dist-build/android-aar.sh`, and copies the generated AAR into `android/app/libs/`.
A manually triggered GitHub Actions workflow is included to build a debug APK
in a cloud runner. Neither the helper nor workflow has been run in this
sandbox because Android SDK/NDK and cloud-runner access are unavailable.
