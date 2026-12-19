# B-Link 0.5.6 — encrypted AAC playback-audio stream

## Scope

This source milestone adds optional capture of eligible app playback audio on
the Android sender and encrypted AAC-LC delivery to the paired Android receiver.
It is not microphone capture, call audio capture, or unrestricted system-audio
recording. Android Playback Capture can exclude apps that disallow capture, and
some protected media will be silent by design.

## Audio path

- Android 10+ `AudioPlaybackCaptureConfiguration` captures `USAGE_MEDIA`,
  `USAGE_GAME` and `USAGE_UNKNOWN` streams that the source application permits
  Android to capture. The sender requires `RECORD_AUDIO` runtime permission and
  the user's active `MediaProjection` consent.
- PCM is captured as 48 kHz, stereo, signed 16-bit samples and encoded with
  `MediaCodec` AAC-LC at 64, 128 or 192 kbps. These are target encoder bitrates;
  actual output depends on the device's AAC encoder.
- AAC codec configuration and access units use BLP packet type 9 within the
  already-established authenticated Noise session. There is no plaintext audio
  socket or separate pairing secret. Each access unit is capped at 1150 bytes;
  with the current 40-byte BLP header, 10-byte record prefix and 16-byte AEAD
  tag, the maximum encrypted datagram is 1216 bytes.
- The receiver authenticates packet records, requires codec configuration first,
  drops duplicate/late AAC frames and tolerates sequence gaps. The sender repeats
  codec configuration every three seconds so a lost configuration datagram can
  be recovered without restarting an identical decoder configuration.
- The receiver decodes on a bounded worker queue and plays PCM using a streaming
  `AudioTrack`; it exposes independent mute and output-volume controls.
- Sender/receiver status reports provide local bitrate/frame/drop observations.
  These do not measure one-way latency and do not prove lip-sync.

## Quality presets

| Preset | Target rate | Format |
|---|---:|---|
| Economy | 64 kbps | AAC-LC, 48 kHz stereo |
| Balanced | 128 kbps | AAC-LC, 48 kHz stereo |
| High | 192 kbps | AAC-LC, 48 kHz stereo |

At these settings, one AAC access unit is normally well below the transport's
1150-byte cap. The receiver uses a bounded queue of 24 access units and asks
`AudioTrack` for a roughly 100 ms minimum buffering target (subject to device
minimums and vendor behaviour). The low-latency AudioTrack performance hint is
best-effort and may be ignored by the device.

## Tests completed in this workspace

- Android static build/configuration audit: **58/58 passed** after source guards
  for callback threading, config refresh, AudioRecord read errors and partial
  AudioTrack writes.
- Kotlin pure tests: adaptive bitrate/recovery, video-quality/touch geometry and
  audio bitrate profile tests passed.
- Audio capture and decoder Kotlin sources compiled against a deliberately small
  Android API stub boundary with `kotlinc`. This catches Kotlin syntax/type use
  against the declared stub methods; it is not a full Android Gradle compile.
- C++ audio-packet unit test passed with address/undefined-behaviour sanitizers.
  It checks encrypted packet open, metadata, invalid/oversized frames, replay
  rejection, ordered access units, sequence gaps and periodic config refresh.
- Host-JVM/JNI loopback test passed, including audio config/frame callbacks inside
  the encrypted session alongside video and reverse-direction touch. A second JNI
  test generated actual AAC-LC ADTS from FFmpeg, extracted 48 raw access units,
  sent them inside the encrypted session and verified exact payload equality at
  the receiver. This validates packet transport of genuine AAC frames, not Android
  hardware decoding or physical playback.
- FFmpeg compatibility test encoded and decoded three seconds of 48 kHz stereo
  AAC-LC at 64/128/192 kbps and checked codec profile, rate, channels and decoded
  PCM size. This validates the standard AAC-LC profile and test bitrates, not the
  Android vendor MediaCodec implementation.
- Native build/secure-link/video/H.264/Noise/PCAP and virtual-device tests were
  run separately as listed in the release notes. The aggregate `build.sh` had
  earlier exceeded the execution window during the wider suite; no full aggregate
  pass is claimed unless its terminal result is recorded.

## Known limits and required device tests

- No Android SDK/NDK/Gradle APK build was available in the workspace.
- No physical Android audio capture or playback test was performed. The 0.4.2
  physical two-phone test predates the audio implementation.
- Some Android apps opt out of playback capture or enforce protected audio. Calls,
  microphone input and all system sounds are not promised to be captured.
- UDP audio is best-effort. Packet loss can create brief gaps; there is no audio
  retransmission or forward error correction. Periodic codec configuration repairs
  a lost setup packet but cannot reconstruct lost audio samples.
- Audio is timestamped and delivered on the same secure session as video, but a
  measured end-to-end audio/video sync and long-duration Wi-Fi jitter test remain
  outstanding.
- The AudioTrack low-latency hint and actual hardware AAC quality vary by Android
  device, firmware, thermal state, Wi-Fi congestion and output route.
