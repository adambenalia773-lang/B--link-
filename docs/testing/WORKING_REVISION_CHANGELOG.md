# B-Link working revision changelog

This changelog describes changes made after reviewing the uploaded `B-Link.zip` archive.

## Security and session handling

- Centralized and made libsodium initialization thread-safe. Crypto wrappers initialize before use and check API return values.
- Wiped temporary Noise/HKDF/HMAC/DH/PSK material where handled by the implementation.
- Made `Session` move-only, securely close keys on destruction/close, wipe serialized plaintext buffers, and reject send-counter exhaustion before nonce reuse.
- Added a default 10-minute pairing-code lifetime, bounded per-source and global Hello rate limits, cooldown, and explicit `Responder::rotateCode()`.
- Bound pending and active sessions to their observed source IP/UDP endpoint. A peer changing endpoint must perform a fresh authenticated handshake; seamless endpoint migration is not implemented.
- Ignore sender-side `Accept` datagrams from endpoints other than the configured target.

## Reliability and tests

- Improved file-tool ACK recovery: duplicate fragments belonging to the most recently completed frame trigger another ACK, not only a duplicate of its final fragment.
- Added regression tests for first-operation crypto initialization, move-only sessions, pairing-code validation/expiry/rotation, rate limiting, endpoint pinning, forged Accept source filtering, replay and reconnect.
- Optimized the 300-case Noise differential harness by importing its Python reference once.
- Updated protocol and test-status documentation.

## Verification boundary

The current revision completed `./build.sh` in an x86_64 Linux VM using libsodium, ASan and UBSan. It passed the unit/integration tests, loopback file-transfer test, 300-case differential Noise test, lossy-proxy E2E S1-S5 and S7, and all 10 synthetic pcap-auditor tests. The old-build interoperability check was skipped because `build/blink_orig` was not supplied.

These results do **not** establish operation over a real wireless link or physical devices. Monocypher has not been compiled; official Noise vectors have not been run; Android/Termux, MediaProjection, H.264, audio, Wi-Fi Direct and real packet captures remain untested or unimplemented as recorded in `results.md`.

## Virtual endpoint and Android capture preview update

- Added optional explicit IPv4 bind addresses to the UDP wrapper and `blink` CLI. Existing
  command forms retain their previous wildcard-bind behaviour.
- Added `tests/sim/two_virtual_devices.py`: two separate sender/receiver processes bind to
  `127.0.0.2` and `127.0.0.3`, exchange real UDP datagrams through the host kernel, reject
  a wrong code, transfer two files across two fresh sessions, and test replay/tamper/plaintext
  rejection. This remains a same-host loopback simulation, not a real wireless test.
- Added an Android Gradle project with MediaProjection consent flow, foreground capture
  service, MediaCodec H.264 surface encoder, and a private-file EncodedFrameSink.
- Android code is source-only in this environment: no Android SDK, Gradle, emulator, or
  physical Android device is installed/attached. No APK or device execution is claimed.
- Android H.264 output is captured locally only. The encrypted BLP/Noise transport and
  remote H.264 decoder are not yet wired into the app.


## H.264 secure sender and JNI bridge

- Added `core/transport/video_stream.hpp`: H.264 access-unit fragmentation with an 1100-byte plaintext payload budget, metadata-consistent bounded reassembly, and dependent-frame discard until a keyframe after a frame-ID gap.
- Added `blink video-receive`, which uses the authenticated `Responder` session and writes complete access units to an H.264 elementary stream.
- Added Android sender source: receiver IP/port/code entry, MediaProjection consent, MediaCodec output, bounded single-worker UDP queue, CSD/SPS/PPS transmission and keyframe-based recovery after queue overflow.
- Added JNI methods to connect using the existing Noise handshake, send encrypted codec configuration/frames, and send authenticated Bye on close. No plaintext UDP path was added.
- The initial Android CMake/Gradle wiring expected hand-copied ABI-specific `libsodium.so` files. This has since been replaced by the official libsodium AAR + Prefab flow described in the latest Android build section below.
- Added `tests/integration/video_stream_test.cpp` and an optional host-JVM/JNI roundtrip. On Linux, the JNI bridge connected to `video-receive` and transferred 10,652 synthetic H.264-shaped bytes byte-identically. This is not an Android runtime test or real video decode.
- Verification boundary: no APK build, Android JNI loading, MediaProjection/MediaCodec run, physical device, Wi-Fi link, receiver rendering, audio or adaptive streaming is claimed.

### Receiver-side video path

- Added native JNI receiver backed by `Responder` and `VideoReassembler`.
- Added Java/Kotlin callbacks for receiver state, H.264 codec configuration and access units.
- Added Android `ReceiverActivity` with local IPv4 display and a generated ten-minute pairing code.
- Added `H264SurfaceDecoder` to decode H.264 onto a `SurfaceView`, dropping dependent frames when decoder input is unavailable until a subsequent keyframe.
- Added a bidirectional host-JVM test covering sender JNI -> Noise/BLP/UDP -> receiver JNI -> Java callbacks and authenticated close.
- Android APK build and physical-device rendering remain unverified.


## Real H.264, Android receiver, and reproducible Android dependency build (latest)

- Added `tools/h264_annexb.hpp` and `blink video-send` for parsing and sending an existing Annex-B H.264 elementary stream over a fresh Noise/BLP session.
- Made BLP video packet `seq` values monotonic and unique per sending session, across every fragment. Added a regression assertion for the sequence range and uniqueness.
- Added a three-session real H.264 loopback test. FFmpeg/libx264 generated 320x180/10 fps/10 frames, 640x360/15 fps/12 frames, and 1280x720/10 fps/8 frames. All 475,761 bytes total arrived byte-identically, SHA-256 matched in each case, FFprobe verified the stream metadata, and FFmpeg decoded each received stream.
- Expanded `build.sh` to invoke the real H.264 test when FFmpeg and FFprobe are installed.
- Hardened native Android receiver construction so JNI global references are released if callback lookup or responder construction fails.
- Replaced manual per-ABI `libsodium.so` copying with the official libsodium Android AAR/Prefab flow: `android/scripts/build-libsodium-aar.sh` verifies the downloaded source archive using the upstream Minisign public key, runs `android-aar.sh`, and places the AAR in `android/app/libs/`. CMake now links `sodium::sodium` via Prefab.
- Added `.github/workflows/android-apk.yml` as an optional manually triggered cloud build path. The workflow is authored but has not been executed on GitHub Actions.

### Current verification note

The relevant C++ unit/integration tests, host-JVM JNI tests, 300-case Noise differential test, synthetic PCAP audit, virtual-endpoint simulation, and three-resolution real H.264 loopback test were executed separately and passed. A single invocation of `./build.sh` was attempted but hit the 240-second command time limit during the PCAP-audit portion; the PCAP suite then passed when run independently. This revision therefore does not claim a completed one-shot `./build.sh` run. No Android APK or physical-device wireless test was run.
- Added a 256 MiB upper limit to the desktop H.264 file sender and an early malformed-Annex-B rejection test; invalid input is rejected before creating a network connection.
