# B-Link 0.7.1-dev — Media optimization and verification report

## Scope

This development update focuses on reducing stale-frame delay, preventing large video access units from blocking audio/control traffic, adding resolution/FPS negotiation, and expanding AAC quality choices. It does not claim a measured glass-to-glass latency improvement on physical Android devices.

## Source changes

### Video transport and queues

- Android sender and receiver H.264 queues are limited to two access units. At 30 FPS, two frames represent roughly 67 ms of queued frame time; this is only a queue budget, not the full capture/network/decode/display latency.
- JNI video sending now packetizes one access unit into individual BLP fragments and locks the shared Noise session only for each UDP datagram. AAC and control packets can be sent between fragments of a large frame.
- Each access unit snapshots the active secure-session generation. If a reconnect replaces the session during transmission, remaining fragments are aborted rather than being sealed with a different session. Existing keyframe/codec-config recovery is responsible for resynchronization.
- The packetizer still enforces the existing datagram budget and bounded H.264 access-unit size.

### Resolution and frame-rate negotiation

- Android adds an optional 4K/30 target profile and common landscape/portrait fallback tiers.
- AVC encoder selection checks `areSizeAndRateSupported`, and rounds dimensions down to the selected codec's width/height alignment. Hardware encoders are preferred where the Android API exposes that property; compatible software encoders remain a fallback.
- FPS is tried in preference order (requested, 30, 24, 15), and the chosen size/FPS are reported in capture status.
- Desktop UI offers 854x480, 1280x720, 1600x900, 1920x1080, 2560x1440 and 3840x2160, plus 15/24/30/48/60 FPS choices. FFmpeg command generation has bounded bitrate/VBV, zero-latency x264 settings, no B-frames/lookahead and packet flushing.

### Audio

- AAC-LC stereo at 48 kHz now offers 48/64/128/192/256 kbps profiles.
- Receiver AAC pending queue is bounded to eight access units; packets more than 80 ms behind the newest observed timestamp are discarded rather than played stale.
- AudioTrack target buffer is 50 ms and AudioRecord capture buffer target is 40 ms; Android device minimum buffer sizes can override these targets.
- The AAC sender remains subject to Android AudioPlaybackCapture eligibility/consent. It does not promise capture of calls, protected playback, or every app's audio.
- Desktop audio remains unimplemented in this snapshot. Desktop GUI currently streams video only; AAC is an Android media path, not yet a cross-platform audio session.

## Tests executed in this workspace

| Test | Result | Boundary |
|---|---:|---|
| Android build configuration/static checks | 93/93 pass | Source assertions; not a Gradle build |
| Adaptive bitrate / keyframe recovery Kotlin tests | Pass | Host Kotlin test harness |
| Video quality / orientation / 4K fallback tests | Pass | Pure Kotlin tests, not MediaCodec hardware |
| AAC stream profile and freshness tests | Pass | Host Kotlin test harness |
| PCM audio enhancement tests | Pass | Host Kotlin test harness |
| AAC-LC encode/decode loopback at 48/64/128/192/256 kbps | 5/5 pass | FFmpeg on Linux; not Android AudioTrack output |
| Linux desktop CMake build | Pass | Linux host build |
| Desktop FFmpeg command-contract tests | Pass | Validates Windows/macOS/Linux command generation; does not run those OS capture devices |
| H.264 encrypted UDP loopback: 320x180, 640x360, 1280x720, 1920x1080, 3840x2160 | 5/5 pass | Linux FFmpeg encode, B-Link send/receive, ffprobe and decode; no Android MediaCodec or Wi-Fi |
| C++ video reassembly/interleaving integration tests | Pass | Linux host test |
| JNI native stream suite, including 48 real AAC access units | Pass | Linux/JVM host loopback, not Android runtime |
| PCAP security audit | 12/12 pass | Captured-file inspection tests |
| Noise differential cross-check | 300/300 pass | Host cross-check against reference implementation |
| Desktop CI media-command test steps | Present once for Linux/macOS/Windows | CI workflow not yet executed from this workspace |

## Not verified

- No Android Gradle/SDK/NDK build was run here; `gradle`, Android SDK environment variables and an Android Gradle wrapper are not available in this environment. No new APK is included.
- No physical Android device or real Wi-Fi/hotspot path was used in these tests. In particular, Redmi Note 8 Pro MediaCodec 4K/60 capability is not guaranteed; the app will negotiate down to a supported mode.
- No end-to-end glass-to-glass latency, audio/video lip-sync, jitter or dropped-frame measurement was made on real devices. The 80 ms freshness threshold is a stale-packet policy only.
- Windows and macOS builds and native screen capture were not executed locally. Their CI jobs and FFmpeg command generation are present, but the CI results still need to be observed after publishing.
- Desktop audio capture/playback, Android↔desktop audio, remote mouse/keyboard control from desktop, Android↔desktop file transfer, and desktop MP4 recording remain incomplete.

## Recommended physical test procedure

1. Build/install the 0.7.1 debug APK after Android CI succeeds; use two devices on the same Wi-Fi or phone hotspot.
2. Start at 720p/30 Balanced, then 1080p/30, then Smooth 720p/60. Only try 1440p/60 or 4K/30 if the reported selected encoder mode confirms it.
3. Test motion-heavy content and normal app UI for at least five minutes per mode. Record sender/receiver FPS, encoder bitrate, decoder drops, reconnect count and device temperature.
4. Compare AAC profiles using speech/music playback that is eligible for AudioPlaybackCapture. Check for dropouts and lip-sync; never treat a selected bitrate as evidence that the endpoint rendered it correctly.
5. Repeat on Wi-Fi and hotspot; test congestion and brief disconnect/reconnect.
6. For a real latency number, record the source and receiver displays together with a high-frame-rate external camera or use a synchronized visual/audio test signal. Do not infer glass-to-glass latency from queue sizes.
