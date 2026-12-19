# B-Link 0.5.1-dev — adaptive sender bitrate

Date: 2026-12-17

## Implemented

- Android sender samples its bounded video worker queue, dropped-frame counter,
  and failed native submissions every two seconds while frames are being encoded.
- A conservative AIMD-like controller reduces the target bitrate when the sender
  queue reaches at least 60% capacity, or when new sender drops / native send
  failures are observed.
- Observed sender drops or native send failures trigger a MediaCodec sync-frame
  request as well as a bitrate reduction.
- The target is bounded by a 400 kbps floor and the selected display-derived
  initial bitrate ceiling (between 1 and 8 Mbps).
- After three clean windows with a queue at or below 15% and no new drops/errors,
  the target may rise by 5%, up to the initial ceiling.
- If MediaCodec rejects an update, controller state is rolled back to the previous
  bitrate. Frame tasks rejected by a full executor queue remain owned until the
  queue-overflow recovery either retries them or explicitly wipes them.
- Sender status reports measured encoder FPS/encoded Mbps plus queue depth,
  submitted frames, dropped frames, native errors and the requested bitrate target.
  Android notes that runtime `MediaCodec.setParameters()` changes may be silently
  ignored by a codec; the displayed target is not proof of the hardware-applied rate.

## Local validation completed

- `tests/android/run_adaptive_bitrate_test.sh`: PASS. The pure Kotlin controller
  was compiled with kotlinc and exercised for queue-pressure reduction, keyframe
  request on drops, gradual clean-window increase, rollback after a rejected
  MediaCodec update, and floor/ceiling bounds.
- `tests/android/android_build_config_test.py`: 23/23 PASS.
- C++ protocol, security and link unit/integration tests: PASS when invoked
  individually.
- Secure-link integration test: PASS.
- H.264 packetization/reassembly integration test: PASS.
- Noise differential check: 300/300 identical.
- PCAP audit: 12/12 PASS.
- Host-JVM/JNI sender/receiver suite: PASS (Linux loopback only).
- Two virtual UDP endpoints: PASS (loopback simulation only).
- Three FFmpeg H.264 UDP loopback sessions: PASS.

The complete `./build.sh` did not finish within the command execution budget in
this workspace, so it is not recorded as a complete-suite pass. Android SDK,
NDK and Gradle are unavailable here; the full Android APK build has not been run
for 0.5.1-dev. The previous 0.4.2 APK passed the user's first two-phone test;
that does not validate this source update.

## Important limits

This is sender-side adaptation. B-Link currently uses best-effort UDP and has no
receiver acknowledgement or congestion-feedback channel. The controller cannot
measure remote decode latency, network RTT, packet loss at the receiver, or
render delay. It therefore reacts only to local queue pressure, local frame drops
and native send failures. Resolution and frame-rate adaptation, receiver-originated
IDR requests, retransmission, Wi-Fi Direct, discovery and audio remain future work.

## Reproduce controller test

```sh
sh tests/android/run_adaptive_bitrate_test.sh
```

This requires `kotlinc` and `java`. Android CI must still compile the full app and
publish a fresh APK before the new version is installed on two phones.
