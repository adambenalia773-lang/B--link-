# B-Link 0.5.3-dev — latency and reassembly bounds

Date: 2026-12-17

## Sender backlog and recovery

The Android sender previously allowed twelve queued tasks behind its one native
worker. A slow network or expensive fragmented IDR could leave old pictures
waiting in the queue, making the remote display increasingly stale even though
transport was still submitting data. The queue now holds at most four tasks.
When it fills, queued tasks are cleared and sensitive buffers are wiped; the
sender enters its existing keyframe recovery path. This favors a current picture
over replaying a backlog.

A transition into recovery now requests a hardware sync frame immediately via
`MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME`, posted to the encoder's own
callback HandlerThread. The recovery gate reports the state transition only
once, so repeated queue events while already waiting do not flood the codec
with duplicate requests. If a keyframe submission fails while recovery is
already active, the periodic encoder I-frame interval remains the fallback.

## Receiver reassembly bounds

The native `VideoReassembler` now tracks the bytes retained by incomplete access
units. It keeps no more than four partial frames and no more than 8 MiB of
aggregate fragment payload. The least recently progressed partial frame is
evicted when a bound is reached. A partial frame with no new fragments for
1,200 ms expires and its fragment buffers are wiped. Each accepted fragment is
limited to the 1,100-byte video payload size.

The default idle expiry is configurable in native tests so the timeout behaviour
can be checked without waiting 1.2 seconds. Tests cover partial byte accounting,
duplicates, frame-count eviction, aggregate byte pressure, timeout cleanup,
oversized fragments and normal keyframe recovery after a missing picture.

## Verification run in this workspace

- `tests/integration/video_stream_test.cpp`: PASS, including the new partial
  reassembly bounds and idle-expiry cases.
- `tests/android/run_adaptive_bitrate_test.sh`: PASS. The recovery-gate test now
  verifies that a new recovery transition is signalled once and repeated entry
  does not create duplicate requests.
- `tests/android/android_build_config_test.py`: 29/29 passed.
- Kotlin sender source compile with minimal Android API boundary stubs: PASS.
  This checks source syntax/type references used by the sender, not all Android
  application classes.

## Not validated yet

This workspace does not have the Android SDK/NDK/Gradle toolchain, so no 0.5.3
APK was assembled here. No new physical-device or real Wi-Fi test has been run.
The earlier successful two-phone session was on the 0.4.2 baseline APK and does
not validate these changes. GitHub `main` was still at
`7f95e03d6b0fa4a1833b72a54b4c258e9c5ad648` when this development package was
prepared; this 0.5.3 snapshot has not been pushed.
