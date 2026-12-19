# B-Link Nova Android 0.9.2-phone-ui-dev — receiver pairing UI correction

- Receiver pairing now owns the full phone display until the first video configuration arrives; the empty black preview is hidden instead of consuming most of the screen while the user is trying to pair.
- Moved the pairing QR/code card above network details so the primary task appears first. Advanced controls remain scrollable below it.
- QR image size adapts to portrait and compact landscape. Rotation recalculates the QR dimensions and receiver layout without tearing down the native receiver session.
- QR generation failures now remove any stale image and show an actionable Arabic explanation. Missing local Wi-Fi IPv4, invalid pairing data, bitmap-generation errors and receiver-port startup failures are no longer represented by an unexplained blank white square.
- On the first incoming video configuration, the activity switches to the immersive viewer; if the viewer is exited during a live stream, the settings/preview split is restored. When the stream disconnects, the pairing page expands again.
- Increased the full-screen viewer menu touch target to 48dp.
- Expanded Android UI static contracts from 38 to 46 checks, including QR visibility, fallback/error states, pairing priority, orientation adaptation and viewer-mode transitions.

### Validation in this workspace
- Android UI quality static checks: 46/46.
- Android build-configuration static checks: 112/112.
- QR codec stub round-trip and rejection checks: passed.
- `pytest -q`: 2 passed.
- Kotlin parser emitted no syntax diagnostics for `ReceiverActivity.kt`; a full compile was not possible because Android SDK/`android.jar`, Gradle and ADB are not installed in this environment.
- No APK was built or installed, and no physical Android screenshot/device interaction was performed. This source change still needs the Android CI build and a real-phone visual check.

# B-Link Nova 0.9.1-dev — Interactive, organised UI and audit fixes

- Android sender: new status card with colour-coded states (ready / connecting / live / warning), pulsing live indicator and progress bar while connecting; encoder statistics moved to a small secondary line.
- Home screen: two gradient task cards with icons, summary chips for current video/audio/control settings (tap to edit), numbered quick-start steps, staggered entrance animation, press feedback and haptic tick.
- Settings are split into four tabs (video, audio, control, connection). Remote-control tab shows live status of the accessibility service and the optional keyboard.
- Video and audio quality choices are now saved immediately instead of only when a session starts.
- Fix: `android:supportsRtl="true"` was missing, so the layout was forced left-to-right. Added.
- Fix: edge-to-edge system-bar insets (Android 15 / targetSdk 35) handled on sender and receiver screens.
- Fix: added `POST_NOTIFICATIONS` and a one-time request so the "stop sharing" notification is visible on Android 13+.
- Fix: capture notification is Arabic, opens the app when tapped and uses a sharing-style status icon.
- Fix: re-opening or rotating the app during a session now shows the running state and the stop button (service exposes `isActive` / `lastStatus`).
- Receiver screen: RTL header, system-bar insets and larger secondary text.
- Plain-language names for video/audio quality presets.
- Capture service holds a bounded partial wake lock during a session (released on teardown) and reports "previous session is still closing" instead of silently ignoring a quick restart.
- Receiver: when a sender connects, the phone screen now opens in a full-screen immersive viewer (system bars hidden, whole picture fitted without cropping or stretching, orientation follows the video, survives rotation). A ☰ button or Back opens a menu (leave full screen, toggle touch control, mute, disconnect).
- Receiver decoder: bounded waits for input/output buffers so a frame is shown immediately (and a static screen is not left stuck inside the codec), three-frame queue, high operating-rate hint, format-change handling.
- Sender encoder: real-time priority, operating rate, no B-frames (API 29+) and repeat-previous-frame so static screens stay fresh.
- Desktop: optional validated hardware H.264 encoder for PC-to-phone sending (`BLINK_ENCODER=auto`), always falling back to libx264.
- Receiver: if UDP port 47000 is busy it binds the next free port (up to 47009); the QR code and discovery advertise the port actually bound. New colour-coded live state card (waiting / connected / reconnecting / disconnected).
- Sender: rotating the phone during a session rebuilds the encoder at the new aspect ratio and re-points the existing virtual display (not applied while recording MP4, which cannot change size). Stale callbacks from a replaced encoder are ignored.
- UI quality: new `tests/android/ui_quality_test.py` checks WCAG contrast, minimum text size, 48 dp touch targets, image descriptions and Arabic-only status messages. It found and fixed low-contrast gradient/accent buttons, 11 sp text, 44 dp buttons and English status/error messages shown in the Arabic UI.
- Cards use a subtle outline and larger radius on both screens.
- Viewer: optional statistics overlay (resolution, FPS, Mbps, on-device decode time, dropped frames) and a screenshot action (PixelCopy; saved to Pictures/B-Link, no storage permission needed).
- Quick Settings tile "إرسال شاشة B-Link" opens the QR scanner in one tap (MainActivity is now singleTop).
- Icons: emoji replaced by vector drawables (send, receive, sliders, back, chevron, help, video, audio, control, QR, menu), tinted in code and mirrored automatically in RTL; tabs and summary chips show icons.
- CI: `static-checks` job runs both Android test suites before the build; build errors are summarised in the run summary; lint report uploaded; PR template with a UI checklist; `docs/UI_DESIGN_SYSTEM.md`.
- Bumped Android versionCode to 19 and versionName to 0.9.1-ui-dev.

# B-Link Nova 0.9.0-dev — Product identity and UX refresh

- Introduced the B-Link Nova product name and shared app mark across Android and desktop.
- Reworked Android branding, launcher icon, sender/receiver headers and quick-start guide.
- Added scrollable desktop tabs, a clearer header/status area, quick actions and collapsible diagnostics.
- Added Arabic glyph shaping and RTL ordering for desktop labels, dialogs, logs and device names; platform run scripts install the required shaping packages.
- Added regression checks for the RTL adapter and preserved mDNS desktop-name prefix used by older Android discovery code.
- Retained protocol/package identity (`org.blink.app`, `blink://pair`, `_blink._udp.`) to avoid breaking existing pairing and discovery.
- Bumped Android versionCode to 18 and versionName to 0.9.0-brand-refresh-dev.

## 0.8.0-dev — embedded phone viewer and remote input

- Replaced the detached FFplay receive window with an embedded Tk phone viewer so the desktop app owns the video surface and can map pointer coordinates to the actual displayed phone image. Letterbox bars are excluded from pointer mapping.
- Full-screen mode hides the toolbar and expands the video canvas to the whole display. F11 toggles, Escape sends Android Back, and Shift+Escape exits full-screen.
- Mouse click/drag sends normalized Android touch actions; the wheel sends swipe gestures and right-click sends Back. Mouse moves are rate-limited to about 65 Hz. A held pointer is cancelled after 4.8 seconds using a single bounded CANCEL packet (no recursive cancellation).
- Added keyboard protocol v3 for bounded key/text/system-navigation messages inside the authenticated encrypted BLP session. Reverse control packet size is capped at 320 bytes and native Android sends are rate-limited to 120 packets/second.
- Added an optional Android IME for text and standard key input in a focused editor. System navigation actions use the explicitly enabled Accessibility service. No clipboard fallback is used. Android ordinary-app restrictions mean arbitrary raw key injection into every app/game is not supported.
- Improved desktop viewer pipeline: one-frame latest-image queue, 1920-pixel decode ceiling, higher MJPEG quality, 16 ms UI refresh interval, and aspect-preserving scaling. Frames carry a receiver-session generation so late decoder output from a previous connection is discarded.
- Moved desktop-to-phone input writes off the Tk UI thread into a bounded 64-message worker queue. At pressure, old pointer MOVE samples are replaced before release/system/key packets; the UI callback never blocks on the subprocess stdin pipe.
- Consolidated F11/Escape handling into one key dispatcher to prevent duplicate toggles/navigation from overlapping Tk bindings.
- Fixed a mismatched Android IME class reference and removed a duplicated desktop pairing-code rotation call.
- Added regression tests for pointer mapping, ordered touch, stale move rate limiting, long-gesture cancellation, keyboard framing, IME dispatch and system navigation.

### Validation boundary

Linux CMake build and encrypted H.264 loopback passed. Python remote-input protocol/controller tests passed. Kotlin protocol and Android Accessibility/IME host-stub tests passed. Android SDK/Gradle were unavailable locally, so no new APK was built and no physical phone-to-PC test was performed. The Tk/FFmpeg preview has extra CPU and image-copy overhead compared with native rendering; Windows/macOS require CI and device validation.

## 0.7.1-dev — media pipeline optimization

- Added 4K/30 as an optional Android capture target, with standardized portrait/landscape fallback tiers and codec-specific dimension alignment checks.
- Reduced Android sender/decoder video queues to two frames to constrain stale-frame latency under load.
- Reduced AAC backlog/age limits and audio buffer targets; added 48–256 kbps AAC-LC choices.
- Interleaved video access-unit fragments with audio/control datagrams under per-datagram session locking; aborted in-flight frames on secure-session generation changes.
- Tuned desktop FFmpeg for bounded bitrate bursts and low-delay H.264 output; tightened FFplay probing and delay settings.
- Added transport interleaving test coverage and updated Android static-build checks.

# Changelog

## 0.6.1-dev — connection UX, NSD lifecycle and recording ownership

- Reorganized the Arabic home screen around the two primary actions (send/receive), moved the stop action above advanced settings, and collapsed the manual IP/port/code panel by default so QR pairing remains the default path.
- Hardened LAN discovery: NSD resolves are queued one at a time, endpoints must be private IPv4 addresses with valid ports, callbacks are fenced by a discovery generation, service names are sanitized, duplicate rows are collapsed, and service-loss/terminal-stop events clear unavailable devices. Reappearance during an in-flight resolve is queued for a fresh attempt. Selection still requires scanning the receiver's short-lived QR; discovery is never treated as authentication.
- The receiver now prefers the active Wi-Fi/Ethernet IPv4 route for QR generation and refreshes the endpoint after default-network changes. The QR expiry is kept as a fixed wall-clock deadline for the lifetime of a code, so network refreshes do not silently extend the pairing window.
- Reworked MP4 recording so MediaMuxer is created, configured, written, stopped and released on one dedicated owner thread. The recorder waits for an initial IDR/keyframe, keeps a bounded queue, drains queued samples on close, and never interrupts a muxer write just to force shutdown.
- Closed a shutdown race between encoder callbacks and the MP4 writer: `close()` is serialized with format/frame callbacks, so no frame can be queued after the writer observes an empty queue and exits. Output filenames also include a monotonic suffix to avoid rapid-start collisions.
- Capture completion now reports an MP4 as saved only when the writer has stopped and released MediaMuxer successfully and the output file is non-empty. Failed/incomplete recordings are removed or reported as unconfirmed instead of being advertised merely because the file was created.
- Exposed successful encrypted reconnect counts in the sender's streaming diagnostics. JNI handle inspection is serialized on the same sender worker as connect/send/close to avoid a use-after-free race.
- Added a recording thread-ownership/failure-cleanup harness, expanded Android static guardrails, and updated Termux publication metadata for version 0.6.1. The publication script now replaces the cloned working tree with the archive contents while preserving `.git`, so removed source files do not linger as stale files on GitHub.

### Validation boundaries
- Host Kotlin stub tests verify single-thread MediaMuxer ownership, keyframe-first recording, queue drain, idempotent close, and cleanup after a simulated write failure. This is not a substitute for Android MediaMuxer runtime validation.
- NSD queueing and network-change paths receive static source checks; real router/hotspot discovery and network roaming still require two physical Android devices.
- No Android APK is produced by the source-only test suite.

## 0.6.0-dev — QR pairing, LAN discovery and smart reconnect

- Added versioned, expiring B-Link pairing QR codes containing only the local IPv4 endpoint and the receiver's short-lived pairing code. QR scanning fills the sender endpoint and continues through Android's explicit screen-capture consent prompt.
- Added Android NSD/mDNS advertisement and discovery for `_blink._udp.` receivers. Discovery reveals endpoint metadata only; it never broadcasts pairing secrets or grants trust.
- Added authenticated encrypted Ping/Pong liveness probes. A sender that has negotiated heartbeat support retries a secure Noise handshake with exponential backoff after loss, and the receiver securely delivers rotated short-lived pairing credentials over the existing authenticated session with retries and an encrypted acknowledgement. The previous code is accepted only during a bounded ten-minute reconnect grace and is wiped after acknowledgement.
- Cached AVC/AAC codec configuration is wiped on shutdown and resent after a successful reconnect so the resumed stream can recover without a second video encode.
- Initial secure pairing now retries for a bounded window with exponential backoff instead of stopping on the first handshake timeout. The receiver UI shows `RECONNECTING` after eight seconds without authenticated traffic and returns to `CONNECTED` when authenticated traffic resumes.
- Added protocol and secure-link tests for Ping/Pong, encrypted pairing-code rotation, lost-update reconnect using the previous credential, and retiring that credential after acknowledgement.

## 0.5.8 — 2026-12-17 (low-latency and resource-lifecycle hardening)

### Fixed
- MediaCodec ownership is now recorded immediately after allocation in the screen encoder, AAC encoder, H.264 decoder and AAC decoder. If `configure()` or `start()` throws, the allocated codec remains reachable by the normal finalizer and is released instead of leaking a native codec instance.
- AudioTrack is assigned to its owner before volume/play operations can fail, so partial track setup is also cleaned up.
- AAC receiver pending work is capped at 12 frames (roughly 256 ms at 48 kHz AAC-LC frame cadence). A timestamp freshness gate drops queued access units more than 120 ms behind the newest observed packet once the playback worker catches up; this prevents prolonged stale playback after a blocking AudioTrack write.
- AudioTrack buffer target is 80 ms, bounded below by the minimum required by the Android audio subsystem, while retaining low-latency performance mode on supported API levels.
- A stream-generation token resets the audio PTS freshness window when a genuinely new AAC configuration arrives. Delayed callbacks from the previous stream are rejected, so a reconnect whose timestamps restart near zero cannot remain silent behind the old stream's timestamp high-water mark.
- Receiver teardown for `DISCONNECTED`/`STOPPED` now happens synchronously on the native callback thread before UI dispatch. This closes a reconnect race in which the next session's AAC configuration could reuse the old decoder and then be closed by a delayed main-thread state callback.
- Sender video access-unit queue is reduced from four to three entries (about 100 ms at 30 FPS). Overload continues to discard stale dependent pictures and request a keyframe rather than replaying old frames.
- Sender's audio and remote-control settings panels are collapsed on first load to reduce visual density. The last receiver IP and port are remembered locally for easier repeat use; pairing codes are never persisted.

### Validation and limits
- Android static configuration audit: **70/70 passed**.
- Kotlin tests passed for adaptive bitrate, video recovery, multi-touch protocol, audio profiles, PCM enhancement and the new 120 ms audio freshness gate (including reordered timestamps, invalid PTS, reset and reconnect-generation rejection).
- Accessibility continuation stub test passed.
- Host JNI suite passed, including genuine AAC-LC access units. Two-virtual-device encrypted transfer passed with wrong-code, replay/tamper/plaintext rejection.
- Lossy-proxy E2E passed with 1.5% loss, duplication and reordering in both directions, plus interruption/reconnect and replay probes.
- AAC-LC loopback passed at 64/128/192 kbps; H.264 UDP loopback passed at 320x180, 640x360 and 1280x720.
- Full aggregate `build.sh` exceeded the workspace execution window. Major native/JNI/simulation/audio/video tests were run separately; the Android Gradle build and physical-device latency tests were not run.

## 0.5.7 — 2026-12-17 (multi-touch control and enhanced playback audio)

### Added
- Optional pre-encoder PCM enhancement for eligible captured app playback:
  stereo-linked smoothed automatic gain, gentle 42 Hz DC/rumble filtering,
  2.8:1 compression above the working threshold and a soft peak limiter capped
  at 0.978 full scale. The sender exposes a switch to disable processing.
- Version-2 authenticated touch frames support up to five pointers in one
  bounded 57-byte message, with pointer IDs, elapsed gesture time and a
  wrap-safe sequence number.
- Source-side Accessibility control now streams 20 ms multi-stroke segments and
  uses `StrokeDescription.continueStroke()` to keep up to five pointer IDs down
  across updates. This avoids waiting for the complete drag/pinch path to finish
  before replaying it. A bounded 24-event queue drops stale MOVE updates first and
  retains transition/cancel events where possible.
- Viewer settings are grouped in a bounded scroll panel; the video preview
  keeps the remaining vertical area on smaller screens. A battery-aware option
  keeps the receiver display awake only while a sender is connected.

### Fixed and hardened
- Native JNI and C++ reverse-control paths now accept only 12–57-byte V2 frames;
  old 10-byte touch frames are rejected rather than misread.
- Stale/reordered touch frames are ignored. Missing pointer-up samples are
  closed when a later full pointer snapshot omits the pointer, and incomplete
  gestures expire after a short idle timeout.
- Five-pointer event snapshots are limited in Kotlin, JNI and C++ queues. The
  source serializes Android gesture segments, closes missing pointer-up states,
  and releases active pointers on cancellation, revocation and timeout.
- Quiet PCM is raised gradually; high peaks are compressed and soft-limited to
  reduce hard digital clipping. Silence remains silent and the DC blocker state
  is preserved across audio read chunks.

### Validation and limits
- Android static build/configuration audit: **62/62 passed**.
- Continued multi-touch Accessibility service stub test passed for two-finger
  stroke continuity, independent pointer-up, cancellation, gesture restart and
  immediate consent revocation.
- Kotlin adaptive/recovery, video/coordinate/multi-touch, AAC profile and PCM
  enhancement tests passed, including five-pointer framing, sequence wrap,
  quiet-signal gain, peak limiting, silence preservation and DC rejection.
- C++ secure-link tests passed with V2 control payload boundaries; host-JVM/JNI
  roundtrip passed with a maximum-length five-pointer control frame.
- Virtual endpoint encryption, AAC-LC 48 kHz stereo encode/decode at 64/128/192
  kbps, and three real H.264 UDP loopback profiles passed.
- The aggregate `build.sh` exceeded this workspace's execution window; the
  major native/JNI/simulation/audio/video suites were run separately and passed.
- No Android Gradle APK build or physical Android/Wi-Fi test was performed.
  Accessibility multi-stroke support and actual speaker loudness/clarity must be
  checked on devices. Audio capture still depends on Android playback-capture
  policy; enhancement cannot recover content an app refuses to expose.

## 0.5.6 — 2026-12-17 (encrypted AAC playback audio)

### Added
- Optional capture of eligible app playback audio on Android 10+ with
  `AudioPlaybackCaptureConfiguration`, explicit `RECORD_AUDIO` permission and
  the existing user-approved `MediaProjection`. Capture targets media/game/
  unknown usages only; apps that disallow capture and protected/call audio may
  remain unavailable.
- AAC-LC stereo encoding at 48 kHz with 64/128/192 kbps quality presets.
- AAC config/access-unit packet type 9 inside the existing authenticated Noise/
  BLP session, bounded to 1150-byte payloads and a 1216-byte maximum record.
- Receiver AAC decoding on a bounded worker and streaming `AudioTrack` output,
  with independent mute and volume controls.
- Periodic codec-configuration refresh every three seconds, so losing the first
  UDP config packet does not permanently silence the receiver. Identical refreshes
  do not restart an already configured decoder.
- Audio send/receive diagnostics and an FFmpeg AAC-LC profile/bitrate
  encode-decode compatibility test for all three presets.

### Fixed and hardened
- JNI audio callbacks no longer read Android `Switch`/`SeekBar` views from the
  native worker thread; the UI values are mirrored into volatile state.
- Temporary/empty `AudioRecord.read` results are handled separately from negative
  read errors, which now stop the capture path with a diagnostic.
- Receiver now loops on partial `AudioTrack.write` results and treats a negative
  or zero write as a playback error instead of silently truncating PCM output.
- Decoder queue is bounded to 24 AAC access units, AudioTrack buffer target is
  reduced to about 100 ms subject to device minimums, and decode/drop rate metrics
  are reported periodically.

### Validation and limits
- Android static build/configuration audit: **58/58 passed**.
- Kotlin adaptive/recovery, quality/touch and audio profile tests passed.
- Audio production Kotlin sources compiled against a minimal Android API stub
  boundary; this is not a full Android SDK/Gradle build.
- C++ encrypted audio packet tests passed with ASan/UBSan; host-JVM/JNI loopback
  verified audio config/frame callbacks on the authenticated session.
- FFmpeg encoded and decoded AAC-LC 48 kHz stereo fixtures at all three target
  bitrates. This does not validate Android vendor MediaCodec hardware.
- No 0.5.6 APK or physical two-phone audio test has been produced. Audio/video
  lip-sync, long Wi-Fi jitter, app-specific capture policy and device output
  latency still require actual Android testing. See
  `docs/testing/AUDIO_STREAM_0.5.6.md` for scope and limitations.

## 0.5.5 — 2026-12-17 (remote-touch reliability and detailed audit)

### Fixed
- Added a distinct `ACTION_CANCEL` touch message. Android cancellation events
  and viewer-toggle revocation now discard partial gestures instead of being
  misinterpreted as a completed finger lift.
- Sender-side revocation of remote-control consent cancels any gesture that was
  being accumulated and continues draining (but not dispatching) queued commands.
- Touch mapping now uses physical display metrics on the source phone, rather
  than app resource metrics that can differ around system bars and display modes.
- Viewer touch mapping is independently testable: letterbox bars are excluded,
  invalid/non-finite geometry is rejected, and terminal UP events clamp to the
  nearest video edge so a swipe can always be closed when the finger leaves the
  displayed video area.
- Accessibility service unbind clears its static live-service reference and
  discards unfinished gesture points.
- Remote-control consent is no longer persisted when the owner chooses “Later”
  or dismisses the consent dialog; the preference is saved only after the
  affirmative action.
- Reset the viewer's move-throttle clock at gesture boundaries to avoid delaying
  the first move of a new swipe.

### Added
- `RemoteTouchCoordinates` pure-Kotlin geometry helper and boundary tests for
  fit scaling, letterbox rejection, finite values, invalid dimensions and
  edge-clamped UP events.
- Explicit tests for DOWN/MOVE/UP/CANCEL protocol actions, malformed actions,
  invalid lengths, NaN, infinity and out-of-range coordinates.

### Validation in this workspace
- Android static build/configuration audit: **41/41 passed**.
- Kotlin adaptive-bitrate, recovery, quality, touch-protocol and coordinate
  geometry tests passed.
- Accessibility bridge Kotlin source compiled against minimal Android API
  boundary stubs; this is syntax/type checking, not an Android SDK build.
- C++ protocol/security/link, secure-link and H.264 reassembler test binaries
  passed when run independently (including 18,044 video-reassembly assertions).
- Noise differential check: 300/300 identical; PCAP audit: 12/12.
- Host-JVM JNI suite passed, including encrypted reverse-direction touch,
  pairing-code rotation and native receiver shutdown.
- Two virtual UDP endpoints completed two encrypted byte-identical transfers;
  replay, tamper and plaintext probes were rejected.
- Three FFmpeg/libx264 H.264 loopback sessions passed byte-equality checks.
- The aggregate `./build.sh` exceeded the workspace execution limit. Its
  constituent tests listed above were rerun independently; this is not claimed
  as a full aggregate-suite pass.

### Not validated
- No Android SDK/NDK/Gradle toolchain is available in this workspace, so no
  0.5.5 APK was built.
- No physical Android test was run for MediaProjection, MediaCodec hardware,
  Accessibility gesture dispatch, real screen-coordinate alignment, Wi-Fi
  latency, thermal behaviour, or battery usage.
- Reverse-control packet delivery was validated through host-JVM JNI and
  loopback, not on two physical phones.
- Eligible app playback-audio streaming is implemented in 0.5.6 but still needs hardware testing; microphone/call audio, Wi-Fi Direct negotiation, device discovery,
  receiver-driven adaptive resolution and independent security review remain
  outstanding.

## 0.5.4 — 2026-12-17 (development milestone)

### Improved
- Reworked the Android sender and receiver screens into a dark, right-to-left
  Arabic layout with guided sections, clearer status, pairing actions, and
  remembered quality/control/sound preferences.
- Added four capture presets: economy up to 720p/30, balanced up to 1080p/30,
  smooth up to 720p/60, and high up to the source's native resolution (capped
  at a 2560-pixel long edge)/60. Device startup negotiation now probes AVC
  encoder support and steps down through even, aspect-preserving resolutions
  and common frame rates instead of failing immediately on an unsupported mode.
- Reduced the receiver decoder queue to three frames and enabled Android
  low-latency/priority hints on supported API levels.
- Added optional locally generated connect/disconnect alert tones. These are
  UI feedback only and do not capture or stream Android system/media audio.

### Added
- Added opt-in remote tap/swipe input over authenticated reverse-direction
  packets on the already paired Noise/BLP session. The viewer's touch switch is
  off by default; the source phone additionally requires an explicit app toggle
  and manual B-Link Accessibility-service enablement in Android settings.
- Accessibility dispatch is bounded to 64 gesture samples and native control
  receive is rate-limited to 60 commands/second. The service does not inspect
  accessibility nodes or read screen text.
- Added quality-profile, resolution-fallback and remote-touch payload tests.
- Advanced Android package version to code 7 / `0.5.4-android-dev`.

### Verification
- Android static build-configuration audit: 39/39 passed after the resolution
  negotiation guard was updated.
- Pure Kotlin adaptive/recovery and video-quality/remote-touch tests: PASS.
- Host JNI suite: PASS, including encrypted reverse-direction touch-command
  delivery, sender/receiver callbacks, and CLI video transport.
- These are host/loopback tests. The complete `./build.sh` exceeded the current
  workspace execution budget during its second JNI-suite invocation; the
  constituent JNI suite passed independently. No Android SDK/NDK APK build or
  physical-device remote-control test has been performed for 0.5.4.

### Limits
- Audio capture/playback from the source phone is not implemented. Only local
  connection/disconnection alert tones are included.
- Remote touch depends on Android Accessibility gesture support, display
  coordinate behaviour and vendor restrictions. It must be tested on the
  actual source device; it is intentionally opt-in on both phones.
- Quality negotiation happens at stream startup. It is not continuous
  receiver-feedback-driven resolution switching; adaptive bitrate remains
  sender-side and does not guarantee smooth playback on congested Wi-Fi.

## 0.5.3 — 2026-12-17 (development milestone)

### Improved
- Reduced the Android sender's bounded video task queue from 12 to 4 access
  units to limit stale-frame backlog instead of allowing several hundred
  milliseconds of queued video to accumulate under pressure.
- Added immediate, transition-based MediaCodec IDR requests when the native
  sender enters keyframe recovery after queue overflow, codec-configuration
  failure or an unsuccessful encrypted frame submission. The encoder reference
  is explicitly visible across the service and callback-handler threads.
- Bounded native receiver reassembly to four partial access units and 8 MiB
  aggregate payload storage. Partial access units expire after 1.2 seconds
  without fragment progress, and removed buffers continue to be wiped.
- Added native regression cases for duplicate accounting, count/byte bounds,
  fragment expiry, oversize fragment rejection and dependent-frame recovery.
- Advanced Android package version to code 6 / `0.5.3-android-dev`.

### Verification
- H.264 native packetization/reassembly test: PASS, including new expiry and
  memory-bound cases.
- Pure Kotlin adaptive-bitrate/recovery-gate tests: PASS.
- Android static build-configuration audit: 29/29 passed.
- Native sender Kotlin source compilation with minimal Android API boundary
  stubs: PASS; this is not a full Android SDK/Gradle build.
- A fresh Android APK build and two-phone physical test are still required.

### Limits
- The immediate IDR request is best-effort; some hardware encoders can reject
  or ignore runtime parameters. Queue reduction may increase frame drops on a
  slow device/network, deliberately preferring freshness over delayed playback.
- UDP still has no receiver acknowledgements or retransmission. The new
  reassembly limits protect memory and discard stale fragments but do not prove
  end-to-end delivery or measure remote display latency.

## 0.5.2 — 2026-12-17 (development milestone)

### Fixed
- Fixed a sender-side recovery race: dependent H.264 pictures already queued
  behind an earlier frame are checked again on the serialized native-send worker
  and discarded if that earlier frame failed and the stream entered recovery.
- Recovery now clears only after a keyframe's encrypted UDP submission succeeds;
  enqueueing a keyframe alone no longer reopens dependent-frame submission.
- A failed SPS/PPS codec-configuration send is retried from the latest cached
  configuration before the next keyframe.

### Added
- Added a thread-safe pure Kotlin `VideoRecoveryGate` shared by the MediaCodec
  callback thread and the single native-send worker.
- Added regression tests for queued-frame-after-failure, failed IDR submission,
  successful IDR recovery and explicit queue-overflow recovery.
- Advanced Android package version to code 5 / `0.5.2-android-dev`.

### Verification
- Pure Kotlin adaptive-bitrate + recovery-gate tests: PASS.
- Android static build-configuration audit: 26/26 passed.
- Sender Kotlin source compilation with minimal Android API boundary stubs: PASS;
  this is not an Android SDK/Gradle build.
- C++ protocol/security/link/secure-link and H.264 packetization tests: PASS when
  run individually.
- Noise differential: 300/300 identical; PCAP audit: 12/12; JNI suite: PASS;
  two-virtual-endpoint simulation: PASS; three FFmpeg H.264 UDP loopback
  sessions: PASS.
- The complete `./build.sh` exceeded this workspace's execution budget and is
  not recorded as a full-suite pass. Android 0.5.2 has not yet been built into an
  APK or repeated on two physical phones. The earlier 0.4.2 phone test does not
  validate this new source revision.

### Limits
- This remains sender-side recovery over best-effort UDP. It adds no receiver
  acknowledgement, receiver-originated keyframe request, retransmission, or
  remote-render telemetry.
- Resolution/FPS adaptation, Wi-Fi Direct, discovery and audio remain outside
  this patch. Runtime MediaCodec bitrate changes can be ignored by some codecs.

## 0.5.1 — 2026-12-17 (development milestone)

### Added
- Added a conservative adaptive bitrate controller for Android screen streaming.
  It lowers the encoder target when the sender queue builds, video frames are
  dropped, or native submissions fail; it requests a new IDR after observed loss.
- Added a cautious 5% bitrate ramp after three clean two-second windows, with a
  400 kbps floor and the selected display-derived bitrate as the ceiling.
- Added atomic sender telemetry for queue depth, sent frames, dropped frames,
  send failures and last successful local UDP submission.
- Exposed a pure Kotlin controller test harness covering congestion response,
  loss recovery, ramp-up hysteresis, MediaCodec rollback and bitrate bounds.
- Sender status now includes the current bitrate, queue depth, submitted frame
  count, dropped-frame count and transport errors during a stream.
- Advanced Android package version to code 4 / `0.5.1-dev`.

### Verification
- Kotlin adaptive controller test: run with `tests/android/run_adaptive_bitrate_test.sh`.
- Android static build-configuration guardrails: 23/23 passed.
- Pure Kotlin adaptive bitrate test: PASS.
- C++ protocol, security, link and secure-link tests: PASS when invoked individually.
- H.264 packetization/reassembly: PASS; Noise differential: 300/300 identical;
  PCAP audit: 12/12; host-JVM JNI suite: PASS; two virtual endpoints: PASS;
  three FFmpeg H.264 UDP loopback sessions: PASS.
- The complete `./build.sh` did not finish within this workspace's command
  execution budget, so it is not recorded as a full-suite pass. A fresh Android
  APK build and repeat two-phone physical test are still required before field use.

### Limits
- Adaptation currently reacts to sender-side queue/drop/failure telemetry. UDP has
  no receiver acknowledgement, so it cannot directly measure remote render delay
  or prove end-to-end packet delivery.
- Resolution and frame-rate adaptation, remote keyframe feedback, Wi-Fi Direct,
  peer discovery and audio are not included in this patch.

## 0.5.0 — 2026-12-17 (development milestone)

### Fixed and improved
- Moved the sender's secure-pairing wait to a dedicated `HandlerThread` with a
  bounded 12-second timeout, keeping the Android service/main thread responsive.
- Added cancellation of the connection-setup worker during service teardown and
  a duplicate-start guard while a connection is still being established.
- Made the native sender's `close()` return promptly instead of waiting up to
  eight seconds for its serial worker. The executor still drains the queued
  native-close task after in-flight connect/send work.
- Added package-scoped, non-exported status delivery from the foreground service
  to the visible sender Activity, so pairing and capture progress can be shown
  without polling.
- Updated the Android app version to code 3 / `0.5.0-dev`.
- Updated Android static guardrails from 13 to 16 checks.

### Verification in this workspace
- Android build-configuration audit: 16/16 passed.
- C++ secure-link integration test passed.
- C++ H.264 packetization/reassembly test passed.
- Noise cross-check: 300/300 identical.
- PCAP audit: 12/12 passed.
- Host-JVM JNI sender/receiver suite passed.
- Two virtual UDP endpoint simulation passed (loopback only).
- Three FFmpeg H.264 UDP loopback sessions passed.
- `git diff --check` passed.
- A full `./build.sh` run exceeded this workspace's command deadline; it is
  not recorded as a full-suite pass. The Android 0.5.0 source has not yet been
  rebuilt by GitHub Actions or re-tested on physical phones.

### Not yet implemented or validated
- Adaptive bitrate/resolution and selectable frame-rate/quality presets.
- Runtime FPS, latency, queue-drop and decoder-pressure telemetry.
- Wi-Fi Direct negotiation, peer discovery and QR-based pairing.
- Audio, long-duration soak tests, weak-signal recovery and device/vendor matrix.
- Android runtime validation of this 0.5.0 patch and independent security review.

## 0.4.2 — 2026-12-17 (development snapshot)

### Fixed
- Aligned the Kotlin Gradle Plugin to 2.1.20. This release supports the
  selected AGP 8.6.1 / Gradle 8.7 build line; Kotlin 2.0.21's documented AGP
  support range ended below AGP 8.6.
- Serialized Android `MediaCodec.signalEndOfInputStream()` with the codec
  callback HandlerThread so stopping capture cannot race an active codec
  callback or release operation.
- Made encrypted sender shutdown orderly. The JNI connect/send/close operations
  remain on one worker, a connection that completes after a close request
  immediately closes its newly created native handle, and executor shutdown no
  longer removes a queued native-close task.
- Explicitly disabled cleartext network traffic in the Android application
  manifest.

### Added
- Consolidated sender and receiver JNI checks into `tests/jni/jni_suite.py`;
  the shared JNI library is compiled once and reused by both JVM harnesses.
- Reworked the PCAP tests to call the audit module directly rather than spawning
  ten Python subprocesses; malformed/truncated/oversized pcap inputs now fail
  closed with explicit errors and without unbounded packet allocation.
- Added a static Android build-configuration audit to the native test suite.
  It checks AGP/Kotlin/Gradle/NDK pins, ABI and API levels, MediaProjection
  permission/type declarations, the libsodium Prefab link, signature checking
  of the official libsodium source archive, and the APK upload workflow.
- Advanced the Android preview package to version code 2 and version name
  `0.4.2-android-dev`.

### Validation in this workspace
- Independently executed C++ protocol/security/integration tests, 300/300 Noise
  differential cases, 12/12 synthetic PCAP tests (including truncated/oversized
  capture rejection), the combined host-JVM JNI suite, a two-virtual-endpoint UDP
  simulation, three FFmpeg H.264 loopback transfers, and 12/12 Android build-
  configuration checks. All of those individual commands passed.
- The complete `./build.sh` did not return a reliable exit code within this
  workspace's command deadline, so it is not recorded as a passing full-suite run.
- JNI and virtual-endpoint tests ran over local loopback. They are not physical
  wireless tests and do not validate Android MediaCodec or MediaProjection.
- Android Gradle/NDK build was not run in this environment because Android SDK,
  NDK and Gradle are unavailable. The APK workflow has not run on GitHub Actions.

### Not validated
- Android APK assembly, installation, screen capture and hardware H.264 encode/decode.
- Physical two-device wireless, Wi-Fi Direct, network roaming and real-world
  packet-loss behaviour.
- Official Noise test vectors, Monocypher backend compilation and independent
  security review.

## 0.4.1 — 2026-12-17 (development snapshot)

### Added
- Receiver pairing-code renewal from the Android UI, including automatic renewal
  at the ten-minute expiry and a one-tap copy action.
- JNI pairing-code rotation that retains an already authenticated video session
  while invalidating old pairing attempts and pending handshakes.
- Atomic native receiver-handle ownership in Kotlin to make repeated close calls
  idempotent and serialize close against code rotation.
- Sender-side IPv4 and hexadecimal pairing-code validation before starting capture.
- JNI regression coverage for active-session continuity, rejection of the old
  pairing code, and acceptance of the newly rotated code.

### Fixed
- Prevented the receiver UI from continuing to display a pairing code that its
  native responder no longer accepts after expiry.
- Revalidated sender settings after returning from Android's screen-capture
  permission prompt; IPv4 parsing now accepts ASCII decimal digits only.
- Wiped the temporary normalized pairing-code string after JNI rotation.
- Fixed an asynchronous ownership bug where the receiver cleared SPS/PPS bytes
  before the decoder HandlerThread had consumed them. The decoder now takes its
  own configuration and frame copies and wipes them after MediaCodec submission.
- Added wipeable bounded sender tasks so queued H.264 buffers are erased both
  after transmission and when backpressure or shutdown discards them.
- Wipe reassembly fragments when partial video access units are destroyed, and
  erase packet payload copies after native JNI delivery.
- Clear the sender form's one-time code after handing it to the foreground
  service, remove the code extra from the service Intent after reading it, and
  wipe the temporary random bytes used to generate receiver pairing codes.
- Wipe the temporary codec-configuration stream buffer after its SPS/PPS copies
  have been made.

### Validation in this workspace
- Secure-link integration suite passed, including active-session-preserving
  pairing-code rotation.
- Host-JVM bidirectional JNI test passed: existing session survived rotation,
  old code was rejected, new code established a session, shutdown completed
  within the 500 ms assertion.
- Host-JVM JNI sender-to-desktop receiver round-trip passed (10,652 bytes).
- Two virtual Linux UDP endpoints passed both encrypted file transfers with
  matching SHA-256 digests; this remains a loopback simulation.
- Three FFmpeg/libx264 H.264 loopback sessions passed byte equality and decode.
- Noise differential cross-check remained 300/300; PCAP synthetic checks passed
  10/10 when run individually.
- Full `./build.sh` did not complete inside the 240-second workspace execution
  limit after the PCAP test had begun. Do not treat that run as a full-suite pass.

### Not validated
- GitHub-hosted CI and Android APK assembly have not run.
- No Android SDK/NDK build, APK installation, MediaProjection capture, or Android
  MediaCodec execution has been performed.
- No physical wireless or Wi-Fi Direct test has been performed.
- Official Noise vectors, Monocypher compilation, and independent security
  review remain outstanding.

## 0.4.0 — 2026-12-17 (development snapshot)

### Added
- GitHub Actions native CI for C++, host-JVM JNI, virtual-endpoint, and H.264 tests.
- GitHub Actions Android debug APK build and artifact upload workflow.
- Dependabot configuration for GitHub Actions and Gradle dependencies.
- Security and contribution policies plus first-push instructions.

### Fixed
- Android native receiver shutdown now wakes the blocked UDP read immediately.
- MediaCodec stop/release is serialized on its callback HandlerThread.
- Android receiver codec-configuration cache access is synchronized across
  native and Activity lifecycle threads.
- Queued H.264 sender operations capture immutable format/configuration values.

### Validation in this workspace
- C++ unit and integration tests passed when run individually.
- Noise differential cross-check matched 300/300 cases against the independent
  local Python reference (official Noise vectors are still pending).
- PCAP synthetic audit passed 10/10 checks.
- Host-JVM JNI sender/receiver tests passed; shutdown measured 0 ms in one run.
- Two virtual Linux UDP endpoints completed two encrypted transfers with
  matching SHA-256 digests.
- Three valid FFmpeg/libx264 H.264 streams passed encrypted loopback transfer,
  byte equality, SHA-256 equality, ffprobe inspection, and FFmpeg decode.

### Not validated
- GitHub-hosted CI has not yet run.
- Android APK has not yet been built or installed.
- Android MediaProjection/MediaCodec, physical-device wireless, and Wi-Fi Direct
  have not been tested.
- Official Noise vectors, Monocypher compilation, and independent security
  review remain outstanding.


## 0.5.9-dev — streaming and recording milestone

- Added optional MP4 screen recording with Android MediaMuxer. Encoded AVC frames are muxed directly; the app does not re-encode the video. Recording can run alongside an encrypted live stream or by itself.
- MP4 timestamps are forced strictly monotonic and in-band codec-configuration buffers are excluded from samples. Recording failures are isolated from the live transport so a storage/muxer error does not stop the stream.
- Added a sender-side recording toggle. Recording is off by default; local-only capture requires the user to enable it explicitly.
- Android in-app encrypted file transfer is not yet integrated. The existing encrypted desktop CLI transfer remains available; Android-to-Android file transfer needs a dedicated JNI transfer API and receiver UI before it can be advertised as complete.
- Requires a fresh Android Gradle/NDK build and device validation; host tests do not validate MediaMuxer on OEM devices.


## 0.7.0-dev — Desktop + Android interoperability

- Added a cross-platform desktop GUI scaffold using Python/Tkinter, FFmpeg/FFplay, mDNS discovery and QR pairing matching Android's `blink://pair` format.
- Added a Winsock/POSIX UDP socket abstraction and CMake desktop target; Windows uses `ws2_32` and vcpkg libsodium.
- Added incremental Annex-B H.264 stdin reader and `video-live-send` for real-time desktop screen capture pipelines.
- Added `video-receive -` raw H.264 stdout streaming, separate stderr diagnostics and authenticated Ping/Pong response for Android sender liveness.
- Added automatic ten-minute pairing-secret rotation in the desktop video receiver. A new QR is emitted through stderr for the GUI while existing authenticated media sessions remain active.
- Hardened the streaming Annex-B reader against consecutive empty NALs and over-sized units; made the parser iterative and bounded.
- Fenced stale desktop mDNS resolution callbacks after discovery refresh, added a live QR expiry countdown, and cleaned up FFmpeg if sender startup fails.
- Updated desktop Linux/macOS launchers to use an isolated Python virtual environment rather than `pip --user`.
- Updated Android receiver DNS-SD service naming and version metadata for desktop discovery.
- Verified Linux desktop CMake build, Annex-B reader unit test, and encrypted live H.264 UDP loopback (45 decoded frames at 320x180).
- Windows/macOS builds, physical Android↔PC, desktop AAC audio, remote input, Android file transfer and MP4 recording remain unverified or unimplemented as detailed in desktop/README.md.
