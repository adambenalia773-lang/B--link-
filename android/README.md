# B-Link Nova Android — 0.9.2-phone-ui-dev

The product-facing Android name and launcher artwork are now B-Link Nova. The package namespace and on-LAN protocol identifiers remain `org.blink.app`, `blink://pair`, and `_blink._udp.` for compatibility. This is a UI/branding refresh, not a claim of complete two-device validation.

## 0.9.2 receiver pairing screen correction

Before the first video configuration arrives, the receiver now gives the pairing panel the full phone display and hides the empty preview surface. The QR/code card is placed before network details; advanced controls remain in the same scrollable panel. On the first incoming video configuration, the app switches to the immersive viewer. Exiting full screen during an active stream restores a compact settings/preview split, while a disconnect returns the pairing page to the full display.

The QR image size adapts to portrait and compact landscape, and the layout is recalculated when the activity receives an orientation change. A missing private LAN IPv4 address, invalid QR payload, bitmap-generation failure or receiver startup failure now clears any stale QR image and displays an Arabic explanation rather than leaving an unexplained white square.

Static UI checks now include pairing-card order, full-screen pairing before video, rotation handling, QR fallback states and the full-screen menu touch target. These checks do not render Android Views. A fresh Gradle APK build, Android lint, installation and physical-phone screenshot review are still required to confirm the appearance on real devices.

## Android sender and receiver architecture

## 0.8.0 remote mouse and keyboard control

The Android sender can now accept authenticated reverse-direction input while a phone-to-desktop stream is active. The desktop receiver embeds the H.264 picture in a Tk canvas and sends normalized mouse gestures, scroll swipes, keyboard/text messages and system-navigation actions through the already paired encrypted BLP session. The current Android source version is `0.9.2-phone-ui-dev` (versionCode 20).

Remote control is opt-in and disabled by default. The owner must accept the in-app consent and enable `RemoteControlAccessibilityService` in Android Accessibility settings. That service performs bounded touch gestures and supported global navigation actions; it does not inspect visible screen text or application content.

Text and standard editor key events use the optional `RemoteKeyboardInputMethodService`. The owner must enable and select **B-Link Nova Keyboard** in Android's input-method settings. Text is delivered only to the current focused editor connection. The app intentionally does not replace the phone clipboard as a fallback. Android does not allow an ordinary app to inject arbitrary hardware keys into every application/game, so this is not universal game keyboard control and not an Android emulator.

Desktop mouse input maps to the image rectangle (not the black letterbox bars), sends move updates at about 65 Hz, and automatically cancels gestures held longer than 4.8 seconds. Android receives a small bounded control batch per polling tick. Keyboard/system commands are separately sequenced and are accepted only after the encrypted session starts.

The desktop viewer offers immersive full screen: F11 toggles the toolbar/window mode, Escape sends Android Back, and Shift+Escape exits full screen. The embedded viewer uses an FFmpeg H.264-to-MJPEG pipe and a one-frame latest-frame queue; this avoids a stale preview queue but uses extra CPU/copies compared with native SDL/Qt rendering.

Validation in the development environment includes Python mouse mapping/cancel tests, keyboard framing tests, a Kotlin protocol test, a host Android Accessibility/IME stub test, Linux CMake compilation, and encrypted H.264 loopback. A real Android APK build, a physical phone-to-PC Wi-Fi control test, and Windows/macOS device testing remain outstanding.

## 0.6.x QR pairing, LAN discovery and smart reconnect

The receiver now displays a short-lived versioned QR code containing its local
RFC1918 IPv4 endpoint, UDP port and ten-minute pairing code. On the sender,
choose **Scan QR and pair** to validate the payload and fill the endpoint before
Android asks for screen-capture consent. The code is not saved in preferences.
The manual IP/port/code fields remain available as a fallback.

The receiver advertises `_blink._udp.` through Android NSD/mDNS. On the sender,
choose **Find B-Link devices on the network** and select the receiver. Discovery
shows only its name and network endpoint; it never contains the pairing secret
and selecting a discovered device is not authentication. Scan that device's QR
(or manually enter its current one-time code) to finish pairing. Both phones
must be on the same reachable local Wi-Fi/hotspot network. Some routers isolate
wireless clients or filter multicast; use QR/manual pairing if discovery is not
available.

After an authenticated heartbeat is negotiated, the sender probes every two
seconds. Eight seconds without a valid Pong starts a fresh encrypted handshake
with exponential backoff capped at twelve seconds. Successful recovery re-sends
the cached AVC/AAC codec configurations. During code renewal, the receiver
retries the new code over the encrypted session until the sender acknowledges
it; the previous code is accepted for at most ten minutes to recover a lost
update and is wiped immediately after acknowledgement. Restarting the receiver
process ends that session and requires a new QR scan. The receiver UI indicates
`RECONNECTING` after eight seconds without authenticated packets and returns to
`CONNECTED` after recovery. These features have passed host protocol/native source
checks but still require an actual Android APK build, router discovery tests and
a two-phone Wi-Fi interruption trial.


### 0.6.1 hardening

- Sender and receiver actions are the first controls on the home screen; manual endpoint entry is collapsed by default.
- NSD service resolutions are serialized and cancelled logically with discovery generations. Lost services are removed, old device rows are cleared after discovery stops, service names are sanitized/deduplicated, and a device that reappears during an in-flight resolve is queued for a fresh lookup. Only private IPv4 endpoints with valid UDP ports are eligible.
- Receiver QR generation follows the active Wi-Fi/Ethernet link and refreshes after default-network changes without extending the code's fixed ten-minute expiry.
- MP4 MediaMuxer lifecycle is owned by a single writer thread. Initial delta frames are discarded until an IDR arrives; the queue is bounded, close is synchronized against codec callbacks, and a file is reported as saved only after successful stop/release and a non-empty output check.
- The sender surfaces reconnect count in local diagnostics; the JNI counter is queried on the serial native worker to avoid racing native handle destruction.
- The recorder's close path is serialized against encoder callbacks; CaptureService only reports a saved MP4 once the muxer thread has finalized it and the file is non-empty. The current MP4 track is video-only; app-to-app file transfer is not implemented.

See [`docs/testing/B-LINK-0.6.1-IMPLEMENTATION-AUDIT.md`](../docs/testing/B-LINK-0.6.1-IMPLEMENTATION-AUDIT.md) for the exact test results and physical-device validation limits.

## 0.5.8 low-latency and lifecycle hardening

The sender video queue is capped at three access units to reduce stale-frame waiting under load. The receiver AAC worker has a twelve-frame pending limit plus a 120 ms timestamp freshness gate; when Android audio output blocks, old frames are discarded rather than replayed well behind live. Each codec stream has a generation token, so delayed access units from a prior PTS domain are rejected after reconfiguration. Disconnect teardown is synchronous on the native callback thread before UI work is posted, avoiding an old disconnect runnable closing the next session's decoder. AudioTrack targets an 80 ms buffer subject to the platform minimum.

All four MediaCodec creation paths now publish ownership before `configure()`/`start()`, so partial initialization failures can release native resources. AudioTrack is also owned before `play()` is attempted. The sender hides optional audio and remote-control settings until expanded and remembers the last receiver IPv4/port locally, never its pairing secret.

Static configuration audit: 69/69. Kotlin freshness, JNI, virtual endpoint, AAC and H.264 loopback tests passed. The full aggregate test script exceeded the execution window; this revision has no Android APK or physical-device latency measurement yet.

## 0.5.7 multi-touch and playback-audio enhancement

The sender can optionally process captured 16-bit PCM before AAC encoding.
Processing uses a stereo-linked smoothed gain controller, a gentle low-frequency
DC/rumble filter, moderate compression and a soft peak limiter. This makes quiet
captured playback more audible without simply raising every sample into clipping;
it is not noise cancellation or studio mastering. A sender-side switch disables
the processing. The receiver still controls output mute and volume separately.

Remote touch protocol V2 supports at most five pointer IDs per event. The viewer
sends sequenced pointer snapshots over the authenticated reverse channel. The
source Accessibility service injects short 20 ms multi-stroke segments and chains
active pointer IDs with `StrokeDescription.continueStroke()`, so a drag or pinch
can remain in progress across updates. Its event queue is bounded and prefers
dropping stale MOVE snapshots over DOWN/UP/CANCEL transitions. Apps can choose to
ignore Accessibility-generated gestures, and Android/device behavior must be
validated on real phones. The source owner must explicitly enable consent and the
Accessibility service; the viewer's own control switch is also off by default.

The receiver screen now uses a scrollable settings panel with a separate live
preview area and an optional keep-awake switch that applies only during a stream.
Validation covers five-pointer payloads, sequence wrap/reordering, the continued
multi-touch service state machine against Android API-shaped stubs, PCM
gain/limiting/DC behavior, JNI transmission and loopback AAC/H.264. The static
Android configuration audit is 62/62. No 0.5.7 APK
or physical-device test has yet been produced in this workspace.

This revision connects both Android `MediaProjection` + `MediaCodec` AVC/H.264
capture and Android receiver decoding to the existing C++ BLP/Noise encrypted UDP
transport through JNI. The 0.4.2 baseline was built by GitHub Actions and passed
an initial two-physical-phone Wi-Fi stream test. The 0.5.0–0.5.8 source updates
still require a new APK build and repeat device validation; broad device-matrix
and long-duration soak testing are also outstanding.

## 0.5.6 encrypted playback audio

The sender can optionally capture eligible media/game playback using Android
10+ `AudioPlaybackCaptureConfiguration` and encode AAC-LC at 48 kHz stereo
with 64/128/192 kbps presets. It requires `RECORD_AUDIO` runtime permission and
the active user-approved screen-capture `MediaProjection`. Some apps opt out of
playback capture or use protected audio; calls, microphone audio and every
system sound are not guaranteed to be captured.

AAC configuration and access units are carried in BLP packet type 9 over the
existing authenticated Noise session. The receiver has separate mute/volume
controls, a bounded decode queue and an `AudioTrack` streaming output. Sender
and receiver diagnostics expose local AAC send/decode/drop rates. UDP remains
best-effort: there is no audio retransmission/FEC, and end-to-end lip-sync and
physical device audio latency have not yet been measured. Periodic AAC codec
configuration refresh helps recover when a configuration datagram is lost.

See `../docs/testing/AUDIO_STREAM_0.5.6.md` for the exact tests, transport
limits and known restrictions. No 0.5.6 APK or two-physical-phone audio trial
has yet been completed.

## 0.5.0 responsiveness and lifecycle changes

- Sender pairing waits on a dedicated setup `HandlerThread`, not the Android service/main thread. The wait has a bounded 12-second timeout and is cancelled during service teardown.
- The foreground service publishes package-scoped connection/capture status messages; the sender screen registers an unexported receiver only while visible.
- Native sender shutdown no longer waits synchronously for its worker to terminate. Native connect/send/close remain serialized, and the executor drains its queued close operation.
- The Android configuration audit checks the worker/cancellation path, non-blocking close and UI status subscription.

## 0.5.1 adaptive bitrate development

- Sender-side adaptation reduces target bitrate after measured queue pressure, new frame drops or native send failures, requests an IDR after observed loss, and ramps up slowly after three clean windows.
- The bitrate floor is 400 kbps; the ceiling is the initial display-derived encoder target. This is not receiver feedback and does not guarantee end-to-end congestion detection. Android's `MediaCodec.setParameters()` may silently ignore unsupported or unavailable runtime changes, so the displayed value is a requested target, not a hardware-confirmed encoder rate.
- Sender diagnostics show FPS, encoded bitrate, queue depth, sent/dropped frames and native send errors.
- A pure Kotlin controller test covers pressure response, IDR requests, clean-window recovery, rollback and bitrate bounds.

## 0.5.2 sender recovery-ordering fix

- The sender's keyframe recovery state is now shared safely between the MediaCodec
  callback thread and the serialized native-send worker.
- A dependent picture is checked again immediately before native submission. If an
  earlier queued picture failed, stale dependent pictures are discarded instead of
  being sent after a lost reference frame.
- Recovery is cleared only after a keyframe's authenticated UDP submission returns
  success; a queued-but-not-yet-sent keyframe no longer clears the gate.
- Failed SPS/PPS codec-configuration submission is retried from the latest cached
  configuration before the next keyframe.
- Pure Kotlin regression tests cover send failure, keyframe failure/success and
  dependent-frame ordering. Android runtime and Wi-Fi behaviour still need testing.

## 0.5.3 latency and receiver-memory hardening

- The native sender queue is reduced from 12 to 3 access units. At 30 fps, three queued pictures represent about 100 ms of video backlog, excluding the frame currently being sent and network/codec time. When the queue fills, stale dependent pictures are discarded and the sender enters keyframe recovery instead of building a long delay.
- A new transition into transport recovery immediately posts `MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME` to the encoder callback thread. The request is made once per recovery transition; it does not wait for the next two-second bitrate telemetry window. Hardware encoders may still reject or ignore the request.
- The native receiver now accounts for the aggregate bytes held by incomplete access units, limits that storage to 8 MiB, retains at most four partial frames, and expires a partial frame after 1.2 seconds without a new fragment. These are bounded-loss controls, not packet retransmission.
- Native tests cover duplicate-fragment accounting, partial-frame expiry, frame-count eviction, aggregate memory pressure, oversized fragment rejection, and recovery after a missing frame.

## 0.5.5 remote-touch cancellation and consent audit

- `ACTION_CANCEL` is distinct from `ACTION_UP`, so Android pointer cancellation
  and explicit opt-out clear incomplete gestures without dispatching them.
- The source accessibility bridge uses real display metrics, clamps tap path
  endpoints to valid display pixels and clears gesture state/service references
  when interrupted or unbound.
- Viewer geometry excludes letterbox areas and clamps terminal UP events to the
  image edge. Pure Kotlin tests cover the mapping independently of Android UI.
- Sender remote-control preference is committed only after explicit affirmative
  consent; choosing Later leaves the feature disabled.
- When consent is revoked during a live session, pending gesture points are
  discarded and queued control messages are drained without execution.
- Static Android checks: 41/41; Kotlin protocol/quality/coordinate tests passed.
  See `../docs/testing/DETAILED_AUDIT_0.5.5.md` for the exact validation scope.

## 0.5.4 UI, quality negotiation and remote touch

- Reorganized the sender and receiver screens into guided Arabic sections, with visible connection state, pairing actions, quality presets and explicit opt-in switches. The app uses a dark RTL layout and remembers user preferences.
- Added economy (up to 720p/30), balanced (up to 1080p/30), smooth (up to 720p/60) and high (native source resolution up to a 2560-pixel long edge/60) capture presets. The sender probes the device's AVC encoder and falls back through lower even-sized resolutions and common frame rates while preserving aspect ratio. Selected output is capped by both the preset and the actual device encoder.
- Reduced the receiver decode queue to three frames and enabled Android low-latency/priority hints where supported. MediaCodec vendors can ignore these hints; actual smoothness depends on device, thermal state and Wi-Fi conditions.
- Added optional local connect/disconnect alert tones. These tones play on the phone running B-Link; they are not captured or streamed system/media audio.
- Added opt-in reverse-direction touch commands inside the already authenticated encrypted session. The viewer's control switch is off by default. The source phone owner must separately enable the sender option and manually enable B-Link in Android Accessibility settings. The service dispatches bounded tap/swipe gestures and does not read screen text or accessibility-node content. The native receiver limits commands to 60 per second.
- Host JNI tests cover encrypted reverse-direction command delivery and the source-side command queue. Physical Android Accessibility behaviour still requires testing on actual supported phones.

## What is implemented in source

- Android system consent via `MediaProjection` and a foreground media-projection service.
- Hardware/platform AVC encoder via `MediaCodec` surface input.
- JNI calls into the same C++ `connectSecure()` / `Session` / BLP implementation
  used by the Linux tools; no plaintext UDP fallback is present.
- H.264 codec-specific data (SPS/PPS) is sent as an authenticated configuration
  access unit, followed by fragmented authenticated video access units.
- UDP payload sizing uses 1100-byte plaintext fragments. With the 40-byte BLP
  header, 10-byte secure-record prefix and 16-byte AEAD tag, each datagram is
  1166 bytes, below the 1232-byte IPv6 UDP payload budget.
- A bounded 4-task sender queue keeps network I/O off the MediaCodec callback
  thread. On overflow, dependent pictures are dropped until the next keyframe,
  and cached codec configuration is sent again first. Queued frame/configuration
  buffers are wiped when sent or discarded.
- A conservative adaptive bitrate controller samples the sender queue, dropped
  frames and failed native submissions every two seconds. It requests a lower
  encoder bitrate under local pressure, requests an IDR after observed loss, and
  raises the target slowly after three clean windows. The ceiling is the initial
  display-derived target; the floor is 400 kbps. This is sender-side adaptation,
  not receiver feedback. Android documents `setParameters()` as best-effort;
  some codec parameter updates may be silently ignored.
- Decoder configuration and frame bytes are copied before crossing to its
  HandlerThread, then temporary copies are wiped after MediaCodec consumes them.
- The sender reports windowed encoder FPS and encoded-output bitrate; the receiver
  reports windowed decoded FPS and cumulative decoder/backpressure drops. These
  are local pipeline metrics, not one-way network latency or guaranteed delivery.
- `blink video-receive <port> <output.h264>` remains the desktop/Linux file receiver.
- The Android `ReceiverActivity` runs the native `Responder`, reassembles authenticated
  H.264 access units, and decodes them to a `SurfaceView` using Android `MediaCodec`.

## Build prerequisites

1. Android Studio with JDK 17, Android SDK Platform 35, Android NDK `27.2.12479018`, and CMake 3.22.1.
2. Build the official libsodium Android AAR using the helper script. From the repository root:

   ```sh
   export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/27.2.12479018"
   # Install curl, tar, zip, and minisign first.
   ./android/scripts/build-libsodium-aar.sh
   ```

   The script downloads the official libsodium 1.0.22 stable source distribution,
   verifies the source archive with the upstream Minisign public key, invokes
   its `dist-build/android-aar.sh` workflow, and copies the full shared
   `libsodium-*.aar` package into `android/app/libs/`. Gradle consumes that AAR
   through Android Prefab, and CMake links the `sodium::sodium` target. No manual
   per-ABI `.so` copying is required. The upstream documentation describes the
   Android cross-compilation workflow and AAR/Prefab integration:
   https://doc.libsodium.org/installation
3. Build from Android Studio, or run:

   ```sh
   gradle -p android :app:assembleDebug
   ```

   The resulting debug APK is under `android/app/build/outputs/apk/debug/`.

### Cloud build (no local Android SDK required)

The repository includes `.github/workflows/android-apk.yml`. Push the project to
GitHub, open **Actions → Build B-Link Android APK → Run workflow**, then download
the `B-Link-debug-apk` artifact from the completed workflow. This workflow has been run successfully on GitHub Actions for the tested revision.

## Receiver and pairing procedure

For Android-to-Android preview, open **Receive a screen on this phone** on the receiver phone. It displays the local IPv4 address, UDP port `47000`, and a random 20-hex-character pairing code with a ten-minute lifetime. Use **Copy code** or select the text, then enter those values in the sender phone. You can manually generate a new code; the app also renews it at expiry. Rotation invalidates the previous code but keeps an already authenticated video session running. Press **Start screen capture** and approve Android's screen-sharing permission. Both phones need a direct local IP path; internet access is not required.

For Android-to-desktop testing, on the receiver computer, build the project with `./build.sh`, then run:

```sh
./build/blink video-receive 47000 received.h264
```

The receiver prints a one-time 20-hex-character pairing code. On the Android
sender, use the computer's local-network IPv4 address, UDP port `47000`, and
that code. Keep both devices on the same local network. Internet access is not
required, but the devices must have an IP path to each other. Press **Start screen
capture**, approve Android's system prompt, and stop from the persistent
notification or the app.

For a desktop-to-desktop transport test using an already encoded Annex-B H.264
file, run this on the sending machine after starting the receiver:

```sh
./build/blink video-send <receiver-ip> 47000 <20-hex-pairing-code> input.h264 1280 720 30
```

This exercises H.264 parsing and encrypted transport without Android capture.

Leave all receiver fields empty to use the existing private-file capture preview.

## Video protocol behavior and limitations

- H.264 is transmitted over authenticated encrypted UDP records; the sender
  requires successful Noise pairing before MediaCodec capture starts.
- Video is best-effort: delayed/lost UDP video packets are not retransmitted.
  The receiver discards dependent frames after a gap until a keyframe arrives.
  The encoder requests an I-frame every two seconds and can request an additional
  sync frame when sender-side loss/queue pressure is observed.
- The receiver `SurfaceView` and Android `MediaCodec` decoder passed an initial two-phone trial in the 0.4.2 APK; the 0.5.0–0.6.0 source updates still need a fresh device test.
- Microphone and call-audio capture, universal system-audio capture, Wi-Fi Direct negotiation, continuous receiver-driven resolution/frame-rate switching and remote keyframe-request feedback are not implemented. Eligible app playback audio is available in 0.5.6 but still needs physical-device validation. The 0.5.4 quality presets perform startup encoder negotiation only; local connection alert tones remain separate from streamed audio.
- The command-line receiver writes the received H.264 elementary stream; it does not render a live window.
- QR pairing and local NSD discovery are present in 0.6.0-dev and hardened in 0.6.1-dev, but camera scanning and router/multicast interoperability still need tests on physical devices. Trusted device identities and persistent saved-device management are not implemented.

## Verification boundary

Linux tests exercise encrypted H.264 packetization, fragmentation/reassembly,
keyframe recovery after a missing frame, authenticated liveness, and the UDP
sender/receiver state machine using synthetic byte fixtures. The 0.4.2 baseline
APK was built and manually streamed between two physical phones. The 0.5.0–0.6.1
changes have not yet been built into a fresh APK or repeated on devices. Linux transport tests do
not validate Android MediaCodec behaviour or this revision's adaptive bitrate.

## Android receiver implementation status

The app source includes a receiver activity and a native JNI UDP responder. On the receiving phone, open **Receive a screen on this phone**. It displays a randomly generated 20-hex-character pairing code (valid for ten minutes), a QR code and the local UDP service. On the sending phone, scan the QR or use local discovery and scan the selected receiver's QR; grant Android's screen-capture permission when prompted. Manual IP/port/code entry remains a fallback. The receiver refreshes the code automatically; an active sender receives the rotated code through the encrypted session and acknowledges it so short Wi-Fi interruptions can recover without rescanning.

The receiver decrypts/authenticates BLP records in native code, reassembles H.264 access units, and passes codec configuration and frames to a single-threaded Android `MediaCodec` decoder attached to a `SurfaceView`. If the decoder falls behind, dependent pictures are dropped until the next keyframe. The decoder now reports windowed decoded FPS and queue/backpressure drops. The first two-physical-phone stream test succeeded in the 0.4.2 APK. Extended tests across Android versions, device vendors, Wi-Fi conditions and long sessions are still required. The host-JVM JNI test only validates the C++/JNI callback path over loopback; it does not validate Android's MediaCodec implementation or device networking.

### Native dependency

The project uses the full shared libsodium AAR with Prefab; enabled ABIs are
`arm64-v8a`, `armeabi-v7a` and `x86_64`. The `.aar` is generated locally or in
the workflow and is not bundled in this source archive. The CMake build fails
with `find_package(sodium)` if the AAR is missing.

## Lifecycle and CI notes (v0.5.0 / v0.5.1 / v0.5.2 / v0.5.3 / v0.5.4 development)

The receiver wakes its UDP worker during shutdown instead of waiting for its
one-second receive timeout. `MediaCodec.signalEndOfInputStream()`, finalization
and release are serialized on its callback `HandlerThread`. The encrypted
sender keeps connect/send/native-close on one worker; if a close is requested
while pairing is still in progress, a late native handle is immediately closed
rather than being published after shutdown. The 0.5.0 sender waits for pairing on a cancellable setup worker, reports
connection state and encoder FPS/bitrate to the visible sender screen, and no
longer blocks lifecycle teardown while waiting for native-close completion. The
receiver reports decoded FPS and overload drops. The manifest disables cleartext
network traffic.

The build uses AGP 8.6.1, Kotlin Gradle Plugin 2.1.20 and Gradle 8.7. Kotlin
2.1.20's published compatibility range includes AGP 8.7.2 and Gradle 8.12.1,
while AGP 8.6 requires at least Gradle 8.7. The native test script includes a
29-check static Android build-configuration audit, but this is not a substitute
for an Android SDK/NDK APK build. The 0.5.0–0.5.6 Android source changes still need a fresh hosted APK build and instrumented-device test.

GitHub Actions are defined in `.github/workflows/`: the native CI workflow runs
on pushes and pull requests, while the Android workflow creates a debug APK
artifact when Android or core source changes. The workflows completed successfully for the prior 0.4.2 test revision; a new run is required to validate the 0.5.0–0.6.1 changes.

## 0.5.9-dev optional MP4 recording

The sender includes an opt-in MP4 recorder backed by Android `MediaMuxer`. It muxes the existing AVC encoder output without a second encode pass and can run alongside the encrypted stream. Files are stored in the app-specific Movies directory. This milestone records video only; live AAC playback-audio streaming is separate and is not yet muxed into the MP4. Android app-to-app file transfer is not yet implemented; the encrypted desktop CLI transfer must not be confused with Android app support. See `docs/testing/STREAM_RECORDING_0.5.9.md` for verification limits.


## Android ↔ B-Link Desktop (0.7.0-dev)

The Android sender and receiver use the same encrypted BLP/Noise transport as the new desktop application. The Android receiver now advertises a `B-Link-Android-<model>` DNS-SD service, and the Android sender's NSD browser can display desktop receivers advertising `_blink._udp.local.`.

- **Android → desktop:** start **Receive screen** in B-Link Desktop, scan its `blink://pair` QR from Android, then approve MediaProjection.
- **Desktop → Android:** open the Android receiver screen, discover/select the phone from the desktop **Devices** tab (or enter its LAN IPv4), copy the current pairing code from Android, and start desktop screen sending.

The desktop preview is currently H.264 video-only. Desktop AAC audio playback, remote mouse/keyboard control and Android file transfer are not implemented in this milestone. Both devices must be reachable over the local IP network; discovery is not authentication.
