# B-Link 0.5.4-dev — UI, quality negotiation and remote touch

## Scope

This development milestone makes the Android preview easier to operate and adds
an opt-in remote-touch path. It is still a development source snapshot, not a
validated Android release.

## Android UI and feedback

- Sender and receiver screens use dark right-to-left Arabic layouts.
- Sender setup is organized into connection fields, video quality, optional
  local sound alerts, and optional remote-touch permission.
- Receiver view exposes its local IP, pairing code, code expiry/renewal and
  copy actions, followed by the live video and a separate touch-control switch.
- Quality and sound preferences are persisted. Remote control remains off by
  default and requires explicit activation on both devices.
- Connect/disconnect tones are generated locally with Android ToneGenerator.
  They are not a microphone capture path and do not stream system/media audio.

## Video quality and latency

The sender presets are:

| Preset | Long-edge cap | Preferred frame rate | Bitrate ceiling |
|---|---:|---:|---:|
| Economy | 1280 px (720p class) | 30 FPS | 4 Mbps |
| Balanced | 1920 px (1080p class) | 30 FPS | 8 Mbps |
| Smooth | 1280 px (720p class) | 60 FPS | 6 Mbps |
| High | 2560 px or native source size | 60 FPS | 14 Mbps |

Dimensions preserve source aspect ratio, do not upscale, and remain even-sized
for AVC encoding. At stream startup, the sender probes MediaCodec AVC encoder
capabilities. It tries the selected FPS first, then common fallbacks (30, 24,
15 FPS), and steps down through progressively smaller resolutions if the
selected combination is unsupported. If no supported mode is found, capture
fails with a clear status rather than assuming unsupported hardware capability.

The receiver input queue is limited to three frames, and MediaCodec low-latency
and priority hints are used where Android exposes them. Codec implementations
may ignore these hints. Adaptive bitrate remains sender-side; this milestone
does not add receiver feedback or continuous resolution switching.

## Remote touch security and operation

- Control payloads are fixed-size 10-byte messages containing a protocol version,
  action and normalized coordinates. Invalid lengths, actions, NaN/infinite
  values and out-of-range coordinates are rejected.
- Commands use the reverse direction of the already authenticated encrypted
  Noise/BLP session; there is no plaintext control fallback.
- The receiver touch switch is off by default. The source phone additionally
  requires the sender app's own remote-control switch and manual enablement of
  the B-Link Accessibility service by the phone owner in Android Settings.
- The Accessibility service only dispatches bounded tap/swipe gestures. It does
  not inspect accessibility nodes or read screen text. Gesture collection is
  bounded to 64 points, and native receive is rate-limited to 60 commands/sec.
- The owner can disable the app option or Android Accessibility service to
  revoke control. Only pair with a device and person the phone owner trusts.

## Tests and evidence

- `tests/android/android_build_config_test.py`: 39/39 static checks passed.
- `tests/android/run_adaptive_bitrate_test.sh`: adaptive bitrate/recovery and
  video quality/remote-touch Kotlin tests passed.
- `tests/jni/jni_suite.py`: host Linux/JVM loopback suite passed, including
  encrypted reverse-direction control delivery and CLI/native stream tests.
- Protocol, secure-link and H.264 loopback tests were exercised independently
  during the broader build. The complete `./build.sh` exceeded the available
  workspace execution budget during its second JNI-suite invocation; it is not
  claimed as a full-suite pass.

## Explicitly unverified / not implemented

- No Android SDK/NDK/Gradle toolchain is installed in this workspace, so no
  0.5.4 APK was built here.
- No physical-device test has been run for this revision. In particular,
  Accessibility gesture dispatch, screen coordinate alignment, MediaCodec
  hardware encoder selection, high-resolution heat/battery behaviour, and
  actual Wi-Fi latency must be validated on the target phones.
- System/media audio capture and playback are not implemented. The only sound
  added is local connection/disconnection feedback.
- Quality fallback is startup negotiation, not continuous adaptive resolution.
  Adaptive bitrate does not guarantee end-to-end smooth playback over Wi-Fi.
