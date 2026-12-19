# B-Link 0.5.8 — latency, lifecycle and UX audit

## Changes

### Video queue
- Sender queue capacity reduced from 4 to 3 `Runnable` access-unit tasks. At 30 FPS this bounds queued work to roughly 100 ms, not including codec, scheduling, network or display latency.
- Queue overflow retains the previous recovery policy: wipe stale dependent frames, restore codec config and wait for a successful keyframe submission.

### Audio live-edge policy
- `AacAudioDecoder` pending-message limit reduced from 24 to 12.
- Added `AudioFrameFreshnessGate`: track newest observed presentation timestamp and reject queued access units more than 120,000 µs behind it when the playback worker reaches them. It accepts non-negative PTS only, does not move the live edge backwards on reordered timestamps, and can reset for a new stream.
- AudioTrack target buffer is 80 ms, with `getMinBufferSize()` remaining the lower bound. Low-latency mode remains enabled where API support exists.
- The audio freshness gate now has a stream generation. A changed AAC configuration resets the PTS domain and invalidates callbacks queued under the previous configuration; a new stream that restarts timestamps near zero can therefore resume instead of being compared to the previous stream's old timestamp high-water mark.
- Receiver state callbacks now stop and detach the old AAC decoder synchronously on the native callback thread before posting UI updates. This prevents a delayed `DISCONNECTED` UI runnable from closing a decoder that was already created for the next connection.
- This is a latency preference, not a lossless guarantee: dropping stale AAC frames can create a short audible discontinuity when the decoder has fallen far behind.

### Native media resource lifecycle
- Sender H.264 encoder and AAC encoder references are assigned before `configure()` and `start()`.
- Receiver H.264 decoder and AAC decoder references are assigned before `configure()` and `start()`.
- AudioTrack reference is assigned before `setVolume()` and `play()`.
- Therefore the normal finalization path still owns partially initialized native media resources when setup throws. These are source-level ownership fixes; no Android fault-injection runtime test was available.

### UI ease of use
- Optional streamed-audio and remote-control cards collapse on first launch, leaving basic connection and video settings visible.
- Last receiver IPv4 address and port are stored locally for repeat use. Pairing code is intentionally not stored.

## Verification performed

- `python3 tests/android/android_build_config_test.py`: **70/70 passed**.
- `sh tests/android/run_adaptive_bitrate_test.sh`: PASS; includes `AudioFrameFreshnessGateTest` at 120 ms, boundary, stale/reordered PTS, invalid PTS, reset and old-generation rejection after reconnect.
- `bash tests/android/run_accessibility_service_stub_test.sh`: PASS.
- `python3 tests/jni/jni_suite.py`: PASS, including bidirectional audio/control and 48 real AAC-LC access units over encrypted host loopback.
- `python3 tests/sim/two_virtual_devices.py`: PASS; independent virtual endpoints, wrong code rejected, two byte-identical file transfers, replay/tamper/plaintext rejected.
- `python3 tests/e2e/blink_e2e.py`: PASS; 1.5% packet loss, duplication and reordering in both directions; reconnect and replay tests passed.
- `bash tests/audio/aac_quality_loopback.sh`: PASS at 64/128/192 kbps, AAC-LC, 48 kHz stereo.
- `python3 tests/e2e/real_h264_loopback.py`: PASS at 320x180, 640x360 and 1280x720.
- Initial aggregate `build.sh` run produced passing C++ unit/integration, Noise differential and PCAP checks but exceeded the workspace execution window at later stages. The remaining key suites were run independently.

## Not verified

- No Gradle/Android SDK/NDK build was available in this environment; no 0.5.8 APK was generated.
- No physical Android phone test, Wi-Fi latency measurement, audio speaker measurement, or MediaCodec failure injection was performed.
- The 100 ms video queue, 120 ms AAC freshness window and 80 ms AudioTrack target are queue/buffer design bounds, not a measured end-to-end latency claim. Actual device latency depends on MediaCodec, Android scheduling, Wi-Fi and audio hardware.
