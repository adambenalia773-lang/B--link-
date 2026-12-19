# B-Link 0.6.1-dev — implementation and verification audit

Date: 2026-12-17
Scope: uploaded `B-Link-v0.6.0-dev.zip`, revised into a source-only 0.6.1 development snapshot.

## Summary of source changes

### Home screen and connection flow

- The main screen now places Send / Receive first, followed by QR pairing and nearby-device discovery. Manual IP/port/code entry is collapsed by default; optional audio and remote-control tuning remain grouped in expandable cards.
- The discovered-device list now shows one row per advertised NSD service, validates private IPv4 endpoints and port bounds, sanitizes untrusted service names, removes devices on service loss, and clears cached rows when discovery stops or the Activity leaves the foreground.
- NSD `resolveService()` calls are serialized. A discovery-generation token rejects callbacks from previous scans. If a service disappears and is advertised again while its earlier resolution is still pending, a new resolve request is queued rather than silently lost.
- Discovery reveals only a name and endpoint. It does not contain a pairing secret and does not authenticate a peer; the user still scans the receiver's short-lived QR before a secure session starts.
- Receiver QR generation prefers the active Wi-Fi/Ethernet network's private IPv4 address, refreshes when default-network link properties change, and retains the same absolute expiry deadline for the current pairing code.

### MP4 recorder lifecycle and error handling

The uploaded recorder created, configured, wrote, stopped and released `MediaMuxer` from different calling threads. This revision moves all muxer operations onto one dedicated writer thread.

Additional fixes:

- The writer starts the MP4 track only after an initial H.264 keyframe/IDR; dependent delta frames before the first keyframe are discarded.
- The frame queue is bounded to eight encoded access units plus one format command. Overload drops recording frames and waits for a later keyframe rather than growing memory without bound.
- `close()` is synchronized with `onFormat()` and `onFrame()`. This closes a shutdown race where the writer could observe an empty queue and exit just before an encoder callback enqueued another frame.
- Closing drains queued frames without interrupting a `MediaMuxer` write, then calls `stop()` and `release()` on the owner thread.
- Output filenames include both wall-clock and monotonic time to reduce collision risk when capture is stopped and restarted rapidly.
- The CaptureService now reports an MP4 as saved only after the writer has completed, `stop()` and `release()` have succeeded, and the output file is non-empty. Incomplete/failed files are removed where possible and are not advertised as successfully saved.
- Recording remains opt-in and does not re-encode the existing H.264 stream. **Current MP4 recording is video-only; live AAC audio is not muxed into the MP4 yet.**

### Reconnect diagnostics

- The sender samples the native successful-reconnect counter on the same single-thread executor that serializes JNI connect/send/close calls. This avoids querying a native handle concurrently with its destruction.
- The count is displayed in the sender's existing stream diagnostics. It is observational; it does not change the reconnect protocol itself.

### Termux publication

- Updated the Termux script and instructions to 0.6.1-dev.
- The script clones the current `main` branch, preserves `.git`, then replaces the working-tree contents with the complete source archive. This avoids leaving removed/renamed source files behind from an earlier commit.
- It runs `git diff --cached --check`, prints the staged summary, and asks for explicit approval before commit/push. It does not force-push, contain a token, or build an APK.

## Tests run in this workspace

| Test | Result | What it establishes |
|---|---:|---|
| `tests/android/android_build_config_test.py` | **89/89 passed** | Static Android build/configuration and source guardrails; not a Gradle/Android compile. |
| `tests/android/pairing_qr_codec_stub_test.sh` | **PASS** | QR version, expiry, RFC1918 address, duplicate fields, scheme and bitmap-code path using Kotlin/Android-shaped stubs. |
| `tests/android/run_adaptive_bitrate_test.sh` | **5 suites PASS** | Adaptive bitrate/recovery, video quality/multitouch, audio profiles, audio freshness, PCM enhancement. |
| `tests/android/recording_muxer_stub_compile.sh` | **PASS** | Kotlin compilation against Android-shaped stubs; single-thread muxer ownership, keyframe-first start, ordered drain, idempotent close, and simulated write-failure cleanup. |
| `tests/android/run_accessibility_service_stub_test.sh` | **PASS** | Continued multitouch pointer lifecycle, pointer-up/cancel and consent revocation. |
| `tests/e2e/pcap_audit_test.py` | **12/12 passed** | PCAP parser accepts clean encrypted traffic and rejects malformed/plaintext test cases. |
| `tests/sim/two_virtual_devices.py` | **PASS** | Two distinct loopback endpoints, wrong-code rejection, encrypted CLI file transfer, fresh handshake, replay/tamper/plaintext rejection. Not Android-to-Android file transfer. |
| `tests/jni/jni_suite.py` | **PASS** | Host Linux/JVM JNI paths, bidirectional video/audio/control and 48 real FFmpeg AAC-LC access units. Not Android runtime or Wi-Fi. |

The recorder test uses Android-shaped Kotlin stubs because the workspace does not contain an Android SDK/NDK installation. It does not prove that a particular OEM's `MediaMuxer` implementation behaves identically at runtime.

## Verification not performed / remaining limits

- No Android Gradle build or APK was produced: this workspace has no `gradle` executable, no Gradle wrapper in the uploaded tree, and no `ANDROID_HOME` / `ANDROID_SDK_ROOT` SDK installation.
- No camera QR scan, Android NSD discovery, MediaProjection, hardware MediaCodec, speaker playback, battery/thermal behavior, or MediaMuxer playback test was performed on a physical phone in this run.
- No two-physical-phone Wi-Fi/hotspot test was performed. Router multicast filtering, client isolation and network roaming remain device/network-dependent.
- Android-to-Android file transfer is not implemented in this milestone. The existing encrypted file-transfer test is for the desktop/Linux CLI.
- MP4 recording remains video-only; sound is transmitted live as AAC but is not added to the recorded MP4.
- Smart reconnect is intended for a temporary path interruption while the receiver process/listener, endpoint address and short-lived rotated credential remain valid. Restarting the receiver or changing its LAN IP may require a fresh QR scan.
- The complete aggregate `./build.sh` suite was not certified as passing in this session; prior execution exceeded the available run window during the video-stream stage. The selected suites listed above were run individually and passed.
- No GitHub commit or push was performed. The included Termux script requires the user's explicit approval before pushing.

## Release assessment

This is a **0.6.1 development source snapshot**, not a production-verified Android release. The key source-level lifecycle and discovery races identified in this pass have been addressed and covered by host/static regression checks. Build the APK through GitHub Actions or an Android SDK environment, then test QR scanning, discovery, MP4 recording, audio/video synchronization and Wi-Fi interruption between two physical Android devices before relying on the new behavior.
