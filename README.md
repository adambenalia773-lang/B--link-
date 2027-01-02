# B-Link Nova (0.9.2 phone UI development source)

B-Link Nova is the refreshed product identity for the B-Link offline-first, encrypted local-network screen-streaming project. The current core is C++17 over IPv4 UDP, with Noise-based code pairing and authenticated encrypted records. The Android capture path performs pairing on a dedicated setup worker and reports connection/capture state back to the UI. The Android source now contains MediaProjection + MediaCodec H.264 sender and receiver paths that share the same C++ Noise/BLP transport through JNI. The project remains an engineering prototype. The 0.4.2 baseline was previously built as a debug APK and exercised between two Android phones; the current Android 0.9.2-phone-ui-dev source still requires a fresh Android build and repeat device testing. Broad device-matrix, wireless and long-duration validation remain outstanding.

## Android APK

- Download the latest tagged build: https://github.com/adambenalia773-lang/B--link-/releases/latest
- The APK is built by GitHub Actions from the `android/` project.
- Publishing a new release requires creating a tag named `vX.Y.Z` on the `main` branch.
- The APK is a development/debug build, not a Play Store or production-signed release.

## Blink M26 Android app

The newer Flutter package is available as a separate Android app in [`mobile/blink/`](mobile/blink/); it does not replace the existing native app in `android/`. It requires Android 10 (API 29) or later.

To create and build its debug APK with Flutter installed:

```sh
cd mobile/blink
flutter create . --platforms=android --project-name blink --org com.blink
bash ./apply_android.sh
flutter pub get
flutter test
flutter build apk --debug
```

The APK is written to `mobile/blink/build/app/outputs/flutter-apk/app-debug.apk`. The `Blink M26 Android APK` GitHub Actions workflow runs the same build and uploads a 14-day artifact. This debug APK is for testing, not a Play Store release.

## Current source metadata and review pass

- Desktop source: `0.9.1-dev`; Android package: `0.9.2-phone-ui-dev` (`versionCode 20`).
- This archive is a source release. It does not contain a newly built APK, Windows installer, or signed executable.
- The review pass fixes Android encoder setup/teardown threading, duplicate permission prompts and foreground-service launch reporting, desktop H.264 pipe short writes, premature connected UI state, and QR quiet-zone sizing.
- The matching `0.9.1-Source-Hotfix` archive is a patch-only package for an earlier source layout; it does not apply to this tree and must not be run against it.
- See `AUDIT-B-LINK-0.9.1.md` for the earlier transport/source audit and `PHONE-UI-REVIEW-0.9.2.md` for the current Android receiver UI findings, fixes and validation limits.
- Desktop now renders the pairing QR with a visible dependency/error path and can play authenticated Android AAC-LC through local FFplay. It does not open a LAN audio port.
- Android receiver pairing now uses the full phone screen before video arrives, prioritises QR, adapts after rotation, and shows explicit errors instead of a blank or stale code. The app version is `0.9.2-phone-ui-dev` (`versionCode 20`).
- A real-protocol virtual-phone lab is available after building `build/blink` and installing FFmpeg: `python3 tests/sim/virtual_phone_lab.py`. It exercises Noise/BLP pairing, H.264, AAC playback input and remote DOWN/MOVE/UP control between separate loopback processes. It is not a full Android emulator or a physical Wi-Fi test. Use `--listen` to hear the generated test tone on a machine with audio output.

## Build and test the C++ core (Linux)

```sh
./build.sh
```

Requirements: g++ (C++17), Python 3, libsodium and Python `cryptography`. If `javac` and `java` are installed, the script builds the host JNI library once and runs sender and receiver JVM harnesses; these are host tests and are skipped without a JDK. Set `RUN_EXTENDED_E2E=1` for the longer stochastic lossy-proxy/reconnect soak test.

For the two Android source-level contract suites, run `pytest -q`. The remaining native, desktop, JNI and multi-process integration checks are command-line harnesses and are run by `./build.sh` or their individual documented scripts; they are deliberately not imported by pytest.

Build the secure CLI with `-DBLP_PRODUCTION` (required):

```sh
g++ -std=c++17 -O2 -DBLP_PRODUCTION tools/blink.cpp -lsodium -pthread -o build/blink
```

Encrypted file transfer commands:

```sh
./build/blink receive 47000 received.bin
./build/blink send <receiver-ip> 47000 <20-hex-pairing-code> input.bin
```

Encrypted H.264 receiver:

```sh
./build/blink video-receive 47000 received.h264
```

The video receiver prints a one-time pairing code and writes authenticated H.264 codec configuration and access units to an elementary-stream file. It does not render a live picture. To send an existing Annex-B H.264 stream through the same encrypted channel:

```sh
./build/blink video-send <receiver-ip> 47000 <20-hex-pairing-code> input.h264 1280 720 30
```

The sender validates SPS/PPS and access-unit structure, sends codec configuration first, and paces pictures using the supplied frame rate. It is a test/desktop sender; Android live capture uses MediaProjection + MediaCodec in the app source.

## Android sender and receiver source

Open `android/` in Android Studio. The native build uses the NDK, CMake and the official libsodium Android AAR through Prefab. Run `android/scripts/build-libsodium-aar.sh` with `ANDROID_NDK_HOME` set, or use the manual GitHub Actions workflow in `.github/workflows/android-apk.yml` to build a debug APK in the cloud. Follow `android/README.md` for details and receiver setup. The receiver displays a ten-minute QR pairing code and advertises its endpoint over Android NSD/mDNS (`_blink._udp.`); discovery contains no pairing secret, and the sender still needs a valid QR or manual one-time code. The sender can scan QR, discover devices and tap a result, or use the manual IP/port/code fields as a fallback. QR scanning continues through Android's explicit screen-capture consent prompt. Pairing secrets are not stored in preferences. If the sender receiver fields are left blank, the private-file H.264 capture mode is used.

The 0.4.2 Android sender and receiver sources were built into a debug APK by GitHub Actions, and that baseline APK was manually exercised on two physical Android phones. The 0.5.0–0.5.8 responsiveness, adaptive-bitrate, low-latency, quality negotiation, multi-touch remote control and enhanced AAC playback-audio and 0.5.8 low-latency lifecycle/UI changes are source updates; they require a fresh Android Gradle build and repeat two-phone tests before they are considered verified. Host-JVM/JNI and Linux loopback tests remain distinct from Android MediaCodec runtime tests.


## 0.8.0 remote desktop control and immersive viewer

- Added an embedded Tk phone viewer instead of launching a detached FFplay window for incoming Android video. The canvas preserves phone aspect ratio and maps mouse positions through the actual letterboxed image rectangle.
- Full-screen mode hides the toolbar so the phone image fills the display; F11 toggles the toolbar/window mode, Escape sends Android Back, and Shift+Escape exits full-screen.
- Mouse press/move/release is translated into normalized Android touch gestures; movement is rate-limited to about 65 updates/s, wheel input becomes a swipe, and right-click sends Back. The display queue holds only the newest decoded frame to avoid presenting stale pictures.
- Added bounded keyboard/text/system-navigation control messages (protocol v3) inside the authenticated BLP session. Desktop-to-Android reverse-control packets now allow up to 320 bytes and have a native rate limit.
- Moved control-pipe writes off the Tk event loop into a dedicated bounded 64-message worker. Under pressure, the queue replaces old mouse MOVE samples before sacrificing release or system/key messages. A session-generation tag prevents late decoded frames from a previous phone connection appearing after reconnect.
- Consolidated F11/Escape key dispatch to avoid duplicate fullscreen toggles or duplicate Android Back actions.
- Added an optional user-selected Android input method for text and standard key events in focused editors. Back/Home/Recents/Notifications/Quick Settings are dispatched by the explicit accessibility service. No clipboard fallback is used.
- Fixed the Android IME class reference, long-held mouse gesture cancellation (non-recursive single CANCEL), duplicate desktop pairing-code rotation, and control-poll draining after queue exhaustion.
- Desktop viewer decodes up to 1920 pixels on its longest side, uses a better MJPEG quality setting, and refreshes the display at a 16 ms cadence while keeping the latest-frame queue bounded.

### Control limitations and validation

This is remote display plus input injection, not an Android virtual machine. Accessibility gestures are suitable for normal pointer interactions but do not provide a multi-finger desktop mouse. Android does not allow an ordinary third-party app to inject arbitrary hardware key events into every app/game. Text and standard editor keys require the user to select the B-Link IME and have a focused input field; system navigation actions use the user-enabled Accessibility service.

Local tests cover mouse coordinate mapping/letterbox exclusion, ordered press-move-release, long-gesture cancellation, the 65 Hz move limit, the keyboard wire format and bounds, the Android accessibility gesture/IME stub path, Linux CMake compilation, and encrypted H.264 loopback. They do not replace a real Android APK build or a physical phone-to-PC trial.

## 0.7.1 media pipeline optimization

- Added a negotiated 4K/30 video preset and standardized portrait/landscape resolution fallback tiers; encoder selection respects each AVC codec's width/height alignment and advertised size/rate support.
- Reduced Android sender and decoder frame queues to two access units to limit stale-frame latency; overload still uses explicit keyframe recovery rather than unbounded buffering.
- AAC output now has 48/64/128/192/256 kbps profiles, an 80 ms freshness window, an eight-frame pending bound, a 50 ms AudioTrack target and a 40 ms capture buffer target (platform minimums still take precedence).
- Large H.264 access units can interleave encrypted AAC/control datagrams between fragments. A session-generation fence aborts a partially sent frame if a reconnect replaces the secure session.
- Desktop FFmpeg uses bounded VBV rate control, no B-frames/lookahead, repeated SPS/PPS/AUD headers and packet flushing for low-delay output.

These are source-level optimizations. Actual end-to-end glass-to-glass latency and device/driver behaviour must still be measured on physical devices; presets are negotiated against the encoder capability query and may fall back.

## 0.7.0 desktop + Android interoperability

A first desktop GUI is now included in `desktop/`. It is a Python/Tkinter front end over the same C++ Noise/BLP transport, not a separate or plaintext protocol:

- Windows, macOS and Linux build targets are defined through `desktop/CMakeLists.txt`; the socket abstraction now uses Winsock on Windows and POSIX UDP sockets on Linux/macOS/Android.
- `desktop/app.py` provides a guided screen-sharing UI, QR display with the same `blink://pair` v1 payload as Android, mDNS/DNS-SD discovery, file transfer between desktop peers, and process management for FFmpeg. The desktop video receiver rotates its short-lived pairing code every ten minutes and refreshes the visible QR without closing an existing authenticated media session. The receiver can also accept authenticated mouse, touch, keyboard and system-navigation control frames over the same established encrypted session.
- `video-live-send` reads H.264 Annex-B from stdin incrementally and transmits completed access units over encrypted UDP without buffering a full recording first.
- `video-receive <port> -` streams authenticated, reassembled H.264 bytes to stdout for a player pipeline. Logs and pairing details are sent to stderr in this mode. The desktop receiver responds to authenticated Ping with Pong so Android sender heartbeat checks remain active.
- Android receiver now advertises `B-Link-Android-<model>`; Android discovery can select desktop DNS-SD endpoints as well as Android receivers. The current Android app version is `0.9.2-phone-ui-dev` (versionCode 20).

Build/run the desktop front end with `desktop/run.sh` (Linux/macOS) or `desktop/run.bat` (Windows); detailed OS requirements and Android pairing steps are in `desktop/README.md`. Desktop discovery/QR require Python packages in `desktop/requirements.txt`.

### Desktop validation boundary

Linux CMake compilation and an encrypted live H.264 loopback were tested in this workspace: a generated 320x180 stream was sent through `video-live-send`, received through `video-receive -`, and ffprobe found 45 H.264 frames. The incremental Annex-B reader unit test also passed. The Windows Winsock branch and macOS build were not run locally; a CI workflow has been added for Linux, macOS and Windows. A real camera/screen-sharing session between the desktop GUI and a physical Android phone remains unverified.

The desktop preview includes an embedded full-screen phone viewer with mouse-to-touch mapping, scroll gestures, authenticated keyboard/system-navigation messages, and a latest-frame display queue. Keyboard text/key injection is limited by Android's IME model: the user must select the optional B-Link IME, and a focused text editor is required; arbitrary raw keyboard control in games/all apps is not available to an ordinary Android app. The desktop preview remains video-only (no Android AAC playback, desktop microphone/system-audio capture or desktop MP4 recording). File transfer is still desktop-to-desktop only, not to/from Android. Native Wayland capture is not implemented (Linux X11 is supported).

## 0.6.x QR pairing, LAN discovery and smart reconnect

- Receiver QR payloads are versioned and expire after ten minutes. They contain a private IPv4 endpoint, UDP port and temporary pairing code; malformed, duplicate, expired or non-private endpoints are rejected. The code is not persisted in preferences.
- Android NSD/mDNS advertises the B-Link receiver service on the LAN. The advertisement exposes only service name and endpoint metadata. Discovery is not authentication: selecting a device still requires its QR code or a manually entered pairing code.
- The sender sends authenticated Ping probes every two seconds. After eight seconds without Pong, a negotiated peer attempts a fresh encrypted Noise handshake with exponential backoff capped at 12 seconds. It restores cached AVC and AAC codec configuration after success. The receiver shows a `RECONNECTING` state after eight seconds without authenticated traffic and returns to `CONNECTED` after a new handshake or authenticated packet.
- When the receiver rotates its code, it retries the new code over the established encrypted session until acknowledged. The previous code is accepted only for a bounded ten-minute recovery window, then is wiped; a successful acknowledgement retires it immediately. Restarting the receiver invalidates the prior session and requires a fresh QR scan.
- Initial pairing retries are bounded and do not block the Android UI thread.

## 0.5.9 MP4 recording and streaming

- Optional local MP4 recording uses Android MediaMuxer to store the already-encoded AVC stream without a second encode pass. It can run at the same time as encrypted live streaming.
- Recording is opt-in and stored in the app-specific Movies directory. The app keeps live streaming alive if the recorder encounters a muxer/storage error. Current MP4 recording is video-only; audio-track muxing is a separate follow-up, even though eligible AAC audio can still be streamed live.
- Android-to-Android encrypted file transfer is not yet available in the app UI. The existing encrypted desktop CLI transfer remains available. Do not treat that CLI capability as Android app support.

## 0.5.8 latency, resource lifecycle and usability hardening

- Video sender queue is now capped at three access units (about 100 ms at 30 FPS); overload continues to prefer keyframe recovery over replaying stale pictures.
- AAC receiver queue is capped at twelve packets and uses a 120 ms presentation-timestamp freshness window. A stream-generation token resets the timestamp domain and invalidates old callbacks on reconfiguration; disconnect teardown is synchronous before a reconnect can create its decoder. Packets that became stale while AudioTrack was blocked are dropped rather than played late. AudioTrack targets an 80 ms buffer while respecting the platform minimum and low-latency mode.
- MediaCodec sender/decoder instances are stored immediately after allocation, before configure/start. Partial initialization failures therefore reach the normal cleanup path. AudioTrack ownership is likewise stored before play can fail.
- Sender's optional audio and remote-control settings are collapsed by default; last receiver IPv4 address and port are remembered locally, while the pairing secret is never saved.
- These changes passed source/config tests, Kotlin freshness/reconnect-generation tests, host JNI and lossy-loopback tests. They are not a physical Android latency measurement and require a fresh APK plus two-device validation.

## Current limitations

- The first manual two-phone Wi-Fi stream succeeded; broader soak, weak-signal, roaming and device-matrix tests are still required.
- Video uses best-effort UDP. The sender adapts H.264 bitrate from local queue/drop/failure telemetry, caps queued access units at three, requests an IDR immediately on a new recovery transition, and gates dependent pictures until a keyframe has actually been submitted successfully. The receiver limits partial H.264 reassembly to 8 MiB and expires fragments idle for 1.2 seconds. The receiver still discards dependent pictures after a gap until the next keyframe; receiver-to-sender feedback and retransmission are not implemented.
- The Linux CLI receiver writes an H.264 stream instead of displaying it; live display is provided by the Android receiver.
- The Android sender now offers economy/balanced/smooth/high presets and tries lower supported AVC sizes/rates if the selected mode is unavailable. This is startup capability negotiation, not continuous receiver-driven resolution switching. Optional eligible app playback audio is streamed as encrypted AAC-LC and now has optional loudness enhancement/peak limiting in 0.5.7 and stale-frame latency control in 0.5.8, subject to Android capture policy; microphone/call audio and universal system-audio capture are not promised; optional local connection/disconnection tones are also available. Wi-Fi Direct negotiation, trusted device identities, iOS applications and smart-TV integration remain incomplete. Desktop Windows/macOS support is added as a build target in 0.7.0 but is still awaiting CI/device validation. QR pairing, local NSD discovery and smart reconnect are implemented in 0.6.0-dev and hardened in 0.6.1-dev; physical-device validation is still required.
- Optional remote touch input uses authenticated reverse-direction session packets. Version 0.5.7 supports up to five simultaneous pointers, including pinch/zoom, with sequence validation and short continued Accessibility gesture segments. The source phone owner must enable the app toggle and manually enable the B-Link Accessibility service in Android settings; the viewer also has a separate off-by-default control switch. This path has passed native/JNI loopback tests but still needs physical-device usability and Android Accessibility validation.
- MP4 recording is opt-in and currently stores video only; live AAC audio is not muxed into the recording. Android-to-Android file transfer is not implemented yet (the encrypted transfer in the CLI is a separate desktop/Linux feature).
- Monocypher and official Noise test vectors remain untested. There is no independent security audit.

See `docs/testing/B-LINK-0.6.1-IMPLEMENTATION-AUDIT.md`, `docs/testing/AUDIO_STREAM_0.5.6.md`, `docs/testing/DETAILED_AUDIT_0.5.5.md`, `docs/testing/UX_QUALITY_REMOTE_CONTROL_0.5.4.md`, `docs/testing/LATENCY_RECOVERY_0.5.3.md`, `docs/testing/KEYFRAME_RECOVERY_0.5.2.md`, `docs/testing/ADAPTIVE_BITRATE_0.5.1.md`, `docs/testing/results.md` and `docs/testing/VIDEO_STREAM_MILESTONE_2026-12-16.md` for exact verification boundaries. The real-H.264 loopback test is invoked by `build.sh` when both FFmpeg and FFprobe are installed; it checks 320x180, 640x360 and 1280x720 sample streams over separate secure sessions.

### Android receiver

The Android receiver activity starts the native Noise/BLP responder, displays a local IP/port and temporary pairing code, supports copying and renewal, and decodes authenticated H.264 access units with Android `MediaCodec` on a `SurfaceView`. In 0.5.7 its pairing and audio/control settings are grouped in a bounded scroll panel so the preview retains the remaining screen area; an optional keep-awake setting holds the display on only while connected. The first two-phone stream worked on the 0.4.2 APK; the 0.5.0–0.5.8 changes need a fresh device run.

## GitHub automation and current validation boundary

The repository includes GitHub Actions for native tests and Android debug APK
assembly. See [`docs/testing/GITHUB_CI.md`](docs/testing/GITHUB_CI.md) for the
first-push procedure and artifact download steps. A static Android build-config
audit is included in `./build.sh`; it does not replace an actual SDK/NDK build.
Workflows have completed on GitHub-hosted runners for the tested revision. The complete `build.sh` did not return a reliable exit code
in this workspace; the JNI, PCAP, virtual-endpoint, H.264 and Android config
suites were therefore verified independently.

The Android sender/receiver source remains a development preview. The 0.6.1 development changes in this source snapshot still require a fresh GitHub APK build and a repeat two-phone test, including camera scan, NSD router compatibility and Wi-Fi interruption. To publish from Android Termux, use `TERMUX-UPLOAD.sh` after placing the ZIP in Downloads; it asks before pushing. Linux loopback and host-JVM tests do not certify Android
MediaCodec or wireless behaviour. See
[`android/README.md`](android/README.md) and
[`SECURITY.md`](SECURITY.md) before testing with sensitive screen content.


## 0.6.1-dev pairing, discovery, reconnect and recording hardening

- The home screen now foregrounds Send / Receive actions, QR pairing and device discovery, while hiding manual IP/port/code entry and optional audio/control tuning until needed.
- NSD resolution is serialized; stale callback generations are ignored, service names are sanitized, devices are deduplicated, lost/old devices are removed, and an advertisement that reappears during resolution is retried. Discovered endpoints are restricted to private IPv4 and discovery never authenticates a peer.
- The receiver QR follows the active local Wi-Fi/Ethernet route and refreshes after network changes while keeping a fixed expiry timestamp.
- MP4 recording uses one MediaMuxer owner thread, waits for a keyframe before writing, keeps a bounded queue and serializes close with encoder callbacks. A recording is reported as saved only after stop/release succeeds and the file is non-empty.
- Sender diagnostics include successful reconnect count. It is sampled on the serialized JNI worker to avoid racing native handle destruction.


- Sender QR flow uses a versioned `blink://pair` payload and checks the endpoint, 20-hex-character secret and ten-minute expiry before starting the Android screen-capture consent flow. The QR secret is not stored in preferences.
- Receiver advertises the UDP service name only through NSD/mDNS. The discovery browser resolves an IPv4 endpoint and still requires the pairing QR before secure pairing.
- Heartbeat messages are authenticated BLP records. The native sender starts reconnect attempts only after a peer has answered at least one heartbeat, preserving compatibility with pre-heartbeat peers. After reconnection, the sender re-sends cached AVC/AAC codec configuration; ordinary encoder keyframe cadence restores picture output.
- Reconnection is designed for Wi-Fi path interruption while the receiver app and its UDP listener remain running. A rotated previous credential is retained only for a ten-minute recovery grace and is wiped after the new credential is acknowledged. If the receiver is killed/restarted, the old session is lost and the sender must scan the newly displayed QR.
- Host protocol tests cover packet encoding/decoding, authenticated Ping/Pong, lost-update reconnect using the previous credential, and retiring that credential after acknowledgement. They do not replace Android APK build, NSD interoperability tests on real routers, camera QR scanning tests, or two-physical-phone Wi-Fi interruption tests. Those remain required before marking the feature production-verified.


## 0.9.0-dev product identity and UX refresh

- Product-facing name is **B-Link Nova**. The existing `B-Link` package namespace, protocol identifiers, QR URI (`blink://pair`) and mDNS service type (`_blink._udp.`) remain unchanged for backward compatibility.
- Added a shared high-resolution app mark used by Android launcher icons, sender/receiver headers and the desktop app window/header.
- Android home now shows two primary send/receive actions, a quick-start guide, clearer connection status and descriptive names for advanced settings.
- Desktop pages are scrollable on smaller displays; quick actions open receive mode, nearby devices and file transfer; diagnostics are collapsed by default and can be expanded when needed.
- At the 0.9.0 milestone, the Android package version was 0.9.0-brand-refresh-dev (versionCode 18). This historical milestone remains source-only until a fresh APK build and real-device usability validation.


Desktop UI note: `desktop/requirements.txt` includes `arabic-reshaper` and `python-bidi` so Tkinter labels, dialogs, discovery names and logs render Arabic with proper shaping and right-to-left ordering. Use the platform run script to install the full runtime requirements.
