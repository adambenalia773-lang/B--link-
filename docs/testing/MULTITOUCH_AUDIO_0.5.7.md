# B-Link 0.5.7 — multi-touch and playback-audio audit

## Scope

This source update has three primary changes: optional PCM loudness processing
before AAC-LC encoding, a version-2 remote-touch protocol carrying up to five
simultaneous pointers, and a more compact receiver control panel that preserves
space for the video preview.

## Audio processing

`PcmAudioEnhancer` processes interleaved signed 16-bit little-endian PCM at the
capture sample rate. Its stereo-linked signal chain is:

1. A gentle 42 Hz DC/rumble high-pass filter with state maintained between reads.
2. A smoothed RMS controller that raises quieter material by at most about 8.9 dB
   and can attenuate loud material. Gain movement uses different attack/release
   constants to reduce pumping.
3. Moderate compression above the working threshold, followed by a soft limiter
   whose output peak is capped at 0.978 full scale (approximately -0.19 dBFS).

The feature is optional and enabled by default. It does not perform spectral noise
removal, echo cancellation or de-reverberation. It cannot make an app's protected
or non-capturable playback available. The Android receiver remains subject to the
phone's media-volume setting.

## Multi-touch protocol V2

The frame header is 12 bytes: version, action, changed pointer ID, pointer count,
32-bit sequence and elapsed gesture milliseconds. Each pointer adds 9 bytes:
8-bit pointer ID plus normalized X/Y float32 values. Maximum count is five, so the
largest payload is 57 bytes. Invalid IDs, duplicate pointer IDs, malformed lengths,
non-finite coordinates, invalid action/count combinations, zero sequence values
and gesture durations above five seconds are rejected.

The sequence gate uses signed-difference wrap-safe ordering to discard duplicates
and reordered frames. The receiver sends full pointer snapshots for MOVE and
pointer transitions. On the source, each update becomes a short 20 ms Android
Accessibility stroke segment. Active fingers continue across segment boundaries
with `StrokeDescription.continueStroke()`, allowing the source screen to respond
while the viewer is still moving rather than waiting for the entire gesture to end.
The service keeps at most 24 pending events and removes stale MOVE snapshots first;
DOWN/UP/CANCEL transitions are preserved when possible. Lost pointer-up updates,
consent revocation and the 1.8-second idle timeout close held strokes. This source
path is syntax-checked with Android API stubs and covered by protocol/JNI tests,
but still needs real-device Accessibility gesture validation.

## Validation executed

- `sh tests/android/run_adaptive_bitrate_test.sh`: PASS, including the new
  five-pointer V2 framing/sequence tests and PCM enhancement tests.
- `python3 tests/android/android_build_config_test.py`: **62/62 PASS**.
- `bash tests/android/run_accessibility_service_stub_test.sh`: PASS; this compiles
  the real service source against Android API-shaped stubs and exercises two-finger
  continued strokes, pointer-up, cancellation, gesture-clock reset and consent
  revocation. It is not a substitute for the actual Android framework.
- `./build.sh`: timed out in the workspace after native units/integrations,
  Noise differential and PCAP audit had passed. Therefore its overall exit code
  is not a full-suite pass.
- `python3 tests/jni/jni_suite.py`: PASS; JNI bidirectional control carried the
  full 57-byte five-pointer payload through the authenticated session. Real AAC
  access units also remained byte-identical in the host loopback harness.
- `python3 tests/sim/two_virtual_devices.py`: PASS; two virtual endpoints
  rejected wrong-code/replay/tamper/plaintext probes and transferred test files
  byte-identically. This is not physical Wi-Fi.
- `bash tests/audio/aac_quality_loopback.sh`: PASS for AAC-LC 48 kHz stereo at
  64/128/192 kbps.
- `python3 tests/e2e/real_h264_loopback.py`: PASS for 320x180, 640x360 and
  1280x720 FFmpeg/libx264 streams over loopback.
- The Accessibility service Kotlin source also compiled against minimal Android
  API stubs after the continued-stroke streaming change. This validates syntax and
  API shape only; it is not a real Android framework/runtime test.
- No Android SDK/NDK/Gradle toolchain was available here to produce an APK or run
  the Android runtime.

## Required device validation

Before treating this as a release, build with GitHub Actions and test on two real
Android phones. Check five-finger pinch/zoom in apps that support it, pointer-up
and cancellation under weak Wi-Fi, long-gesture timeouts, orientation changes,
AAC output loudness at all three bitrates, audio distortion at high system volume,
latency, thermal load and lip-sync. Android Accessibility gesture injection and
playback-capture support vary by device, OS version and target app.
