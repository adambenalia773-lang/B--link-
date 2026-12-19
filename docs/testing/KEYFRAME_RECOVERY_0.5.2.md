# B-Link 0.5.2-dev — sender keyframe recovery ordering

Date: 2026-12-17

## Change

The 0.5.1 sender cleared its keyframe-recovery flag when a keyframe task was
accepted into the bounded queue. If an earlier task failed while sending and a
P-frame had already been queued behind the keyframe, the queued P-frame could
still be submitted after the reference frame was lost.

The 0.5.2 source introduces `VideoRecoveryGate`, shared safely between the
MediaCodec callback thread and the single serialized native-send worker. The
sender now re-checks the gate when each frame task actually runs. A successful
keyframe submission is the only event that reopens dependent-frame submission.
Failed keyframes and failed delta frames keep the gate closed. The latest cached
SPS/PPS is retried before a keyframe when its previous configuration send failed.

## Local verification

- Pure Kotlin controller + recovery gate tests: PASS. Covers queue pressure,
  drops, clean-window ramp-up, rollback, bounds, queued-frame-after-failure,
  failed IDR and successful IDR recovery.
- Android static build-configuration audit: 26/26 passed.
- Sender Kotlin source compilation with minimal Android API boundary stubs:
  PASS. This checks Kotlin syntax/type use in the sender source, but is not an
  Android SDK/Gradle build or Android runtime test.
- C++ protocol, security, link and secure-link tests: PASS when run individually.
- H.264 packetization/reassembly test: PASS.
- Noise differential: 300/300 identical.
- PCAP audit: 12/12 passed.
- Host-JVM/JNI suite: PASS (Linux loopback only).
- Two virtual UDP endpoints: PASS (loopback simulation only).
- Three FFmpeg-generated H.264 UDP loopback streams: PASS.

The full `./build.sh` exceeded the command execution budget in this workspace;
it is not recorded as a full-suite pass, although the relevant groups were rerun
individually. Android SDK, NDK and Gradle are not installed here. The 0.5.2
source has not yet been built into an APK, installed, or repeated on two physical
phones. The user's earlier successful 0.4.2 two-phone test does not validate this
new source revision.

## Remaining limits

The gate improves sender-side reference-frame ordering. It does not add
receiver-to-sender feedback, acknowledgements, retransmission, packet-loss
measurement at the receiver, or proof that a remote display rendered a frame.
The adaptive bitrate controller continues to use local queue/drop/failure
telemetry only. Resolution/FPS adaptation, Wi-Fi Direct, discovery and audio
remain outside this patch.

## Reproduce the pure Kotlin test

```sh
sh tests/android/run_adaptive_bitrate_test.sh
```

Requires `kotlinc` and `java`. A fresh GitHub Actions Android build and a repeat
physical two-phone trial are required before using the 0.5.2 APK in the field.
