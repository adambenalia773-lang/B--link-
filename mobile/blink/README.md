# B-Link (milestone 9: Windows hardware encoder + optional UDP video)

## Milestone 9 (not compiled or run)
- Windows encoder tries the GPU first (NVENC / Quick Sync / AMF via async Media Foundation transforms)
  and falls back to the software encoder if it fails to start or stops producing output. Diagnostics
  shows which one is in use. Some GPUs require a D3D device manager for system-memory input and will
  simply fall back.
- UDP video (Settings on the VIEWING device, off by default): control stays on TCP; video datagrams are
  ChaCha20-Poly1305 encrypted with their own key, replay-protected, paced, with one XOR parity packet per
  8 (repairs one loss per group). Lost frames trigger a key-frame request and lower quality. If UDP never
  arrives, or goes silent for 3 s, video returns to TCP. Pure-Dart crypto per 1.1 KB packet costs CPU:
  compare both transports in the Test center before making it the default.
- Loopback tests cover FEC, replay rejection and the switch to UDP. Loopback has no packet loss, so only
  the real-network test says whether UDP is better for you.

## Earlier: milestone 8: two-sided verification, trusted devices, settings, battery, Windows audio)

## Milestone 8 (not compiled or run)
- Both users must press "The numbers match" before screen, audio or control can flow
  (enforced in the protocol on both ends, not only in the UI).
- "Remember this device" (only if BOTH tick it): a random 32-byte token is exchanged over the verified
  channel. Later each side proves it with an HMAC bound to that session, so a man in the middle cannot
  relay it. Without remembering, the token lives in memory 10 minutes so reconnects stay automatic.
  Tokens sit in app-private preferences, not hardware-backed storage.
- Settings screen: language (remembered), device name (shown to peers), trusted devices (forget).
- Android: warns if battery optimisation may stop sharing and opens the system list.
- Windows audio: system sound captured (WASAPI loopback) and encoded AAC-LC when the sender approves;
  AAC decoding + playback when the PC is the viewer (queue capped at about 100 ms).
- New dependency: shared_preferences.

NOTHING HERE WAS COMPILED OR RUN by the author (no Flutter, Dart, Kotlin or Android SDK
was available). Dart tests exist but have never been executed. Expect compile errors and
bugs on first build: send them verbatim. Treat every claim below as "designed to", not
"verified".

## Milestone 7: Windows (phone <-> PC both ways) and discovery
Setup on a Windows machine (Visual Studio 2022 "Desktop development with C++" + Flutter):

    flutter create . --platforms=android,windows --project-name blink --org com.blink
    python apply_windows.py       # copies windows_overlay/ into windows/runner and patches the runner
    flutter pub get
    flutter run -d windows        # allow the firewall prompt (private networks)

`apply_windows.py` was dry-run against a copy of the stock Flutter runner files and is idempotent;
if an anchor is not found it stops and tells you what to patch by hand. The C++ itself
(windows_overlay/runner/blink_native.cpp) has never been compiled: expect build errors, send them verbatim.

What the PC can do (same channel API as Android, so all Dart code is shared):
- PC shares its screen: DXGI Desktop Duplication -> BGRA to NV12 (scaled to the quality profile, BT.601)
  -> Media Foundation H.264 software encoder (CBR, low latency, GOP = 2 s, Annex-B with SPS/PPS on key
  frames) -> same drop/resync policy as Android. A small arrow is drawn on the picture because the API omits
  the pointer. A static screen is re-sent every 500 ms so a new viewer never waits.
- PC views a phone: Media Foundation H.264 decoder on a worker thread -> RGBA -> Flutter pixel-buffer texture.
- PC is controlled by a phone: touch/taps become mouse move/click/wheel with SendInput (normalized
  0..65535 maps 1:1 to the primary monitor); Back/Home/Recents buttons map to Browser-Back / Win / Win+Tab.
- PC controls a phone: mouse move/click/wheel/drag. Right click on the PC = Back on the phone.
- NOT on Windows yet: audio (both directions), multi-monitor choice, hardware encoder, typing, elevated windows.

Discovery and connection help (all platforms):
- A receiver broadcasts a small UDP beacon (name + port) once per second while waiting; "Send screen" shows
  "Nearby devices"; tap one and type the 6-digit code. The beacon is unauthenticated, so the code and the
  verification number still protect the pairing.
- A device with several networks lets you choose the address that goes into the QR code.
- A "?" button explains how to connect two devices with no router.

## Milestone 6: "Test center" (measures the real two-device setup)
Open it from the sender session or the viewer lobby/top bar (checklist icon). It measures,
on YOUR devices, three things. Every threshold below is a starting guess, not a standard.

1. Link. 100 encrypted pings (20 ms apart, 500 ms timeout) then a 4 MB transfer measured
   by the receiver. Shows RTT min/avg/p95/max, jitter, lost pings, delivered Mbps (sender to
   viewer = the video direction), and whether Low/Mid/High streams fit
   (OK >= 2x the bitrate, marginal >= 1.25x, otherwise not enough).
   Good: p95 < 30 ms, jitter < 8 ms, 0 lost.
2. Picture. Live numbers while streaming. Sender: frames/s sent, kbps, dropped, frame send
   time, real screen size vs streamed size, aspect error (good < 0.5 %). Viewer: frames/s
   received, kbps, key frames, frames rejected by the decoder, frames discarded waiting for a
   key, decoder feed time, and an estimate of delay (half RTT + feed time). That estimate
   leaves out capture, encode, decode and display. For the TRUE delay: on the shared phone
   open the test pattern (millisecond timer, colour bars, grid, true circle, fine lines,
   constant-speed bar), then photograph both devices in one shot. The difference between the
   two timers is the screen-to-screen delay. Judge colours, sharpness, roundness and smoothness by eye.
3. Control. Sender opens "Start control accuracy test" (calibration screen, immersive);
   viewer must have control granted and presses Start in the prompt. The viewer sends 9 taps
   and 1 drag through the normal control path (permission check, accessibility gestures).
   The shared phone records where every touch landed and reports: taps received, mean/max
   error in px and % of width, systematic offset (x,y), drag end error, drag deviation, and
   number of move events. Good: mean <= 0.8 % of width and max <= 2 %.

Also changed: remote touches now map 0..65535 onto pixels 0..(size-1). The old formula could
produce pixel = size (one pixel outside the screen) on the right/bottom edge. An arithmetic
check of the viewer -> normalized -> pixel chain (formulas copied from the code, run in
Python, not in the app) gave a worst-case error of 0.03 px across 6 screen sizes, 3 stream
sizes and 4 viewer window sizes; stream aspect rounding error is at most 0.24 % and only
changes the picture's shape, not tap positions.

What is NOT verified: all of the above runs only on real devices; none of it has executed yet.

## Milestone 5: UI redesign and error pass
- New design system (lib/theme.dart, lib/screens/widgets.dart): dark gradient, glass cards,
  animated press/hover cards, staggered entrances, haptics, fade+slide page transitions,
  signal-strength bars, grouped verification number, tap-to-copy address/code.
- Same code serves phone and PC: content is centered and width-capped; cards react to mouse hover.
- Screens: welcome (animated hero), language, connection type, send/receive menu, QR scan
  (animated frame, torch), manual entry (per-field errors, paste from clipboard, digits-only),
  sender session (connect steps, live link, share button with LIVE pill, permissions list with
  revoke), receiver lobby (QR card, copyable chips, permission switches, quality sheet),
  full-screen viewer (collapsible control bar that auto-hides after 5 s).
- Diagnostics: the bug icon on every page opens an in-app log (errors, connection states,
  native events, reconnects). Copy it and send it with any bug report.
- Error pass: fixed 3 definite compile errors found by review (VideoReceiver clock field type,
  two num/int `clamp` types, SecureBadge `clamp` -> double). Static checks run: all tr() keys
  exist, brackets balanced in every Dart/Kotlin file, all imports resolve, XML well-formed.
  These are NOT a substitute for compiling.
- Written for a recent Flutter stable (3.27 to 3.32 era). If theme.dart reports a theme type
  mismatch on your version (e.g. InputDecorationTheme vs InputDecorationThemeData), send me the
  `flutter --version` and the message.

## Setup (Android phone as sender and/or viewer)
    cd mobile/blink           # from the repository root
    flutter create . --platforms=android --project-name blink --org com.blink
    bash ./apply_android.sh   # copies android_overlay/ into android/, sets minSdk 29
    flutter pub get
    flutter test              # logic tests (loopback; not wireless evidence)
    flutter build apk --debug
    adb install -r build/app/outputs/flutter-apk/app-debug.apk

Needs Android 10+ (API 29): audio capture and the low-latency Wi-Fi lock need it. Connect two phones to the same reachable local network to use the sender/viewer features. Screen sharing and remote input require explicit on-device approval.

## Windows desktop build

On Windows, install Visual Studio 2022 with **Desktop development with C++**, then run from the project directory:

```powershell
flutter create . --platforms=windows --project-name blink --org com.blink
python apply_windows.py
flutter pub get
flutter test test/blp_test.dart test/file_test.dart test/keymap_test.dart test/stress_test.dart
flutter build windows --release
```

The app executable and its required runtime files are in `build/windows/x64/runner/Release/`. Keep these files together; the standalone `.exe` is not sufficient. The Windows GitHub Actions build provides the complete directory in a portable ZIP.

## Architecture
- Flutter/Dart: UI, BLP protocol (encrypted TCP), permissions, quality policy, drop/resync logic.
- Kotlin (android_overlay/kotlin):
  - CaptureService: foreground service (type mediaProjection) + partial wake lock +
    Wi-Fi low-latency lock. MediaProjection -> VirtualDisplay -> VideoEncoder.
  - VideoEncoder: H.264 hardware, Surface input, CBR, 2 s key-frame interval, SPS/PPS
    prepended to every key frame, repeat-previous-frame for static screens, key-frame
    request and live bitrate change. Size matches the phone screen (aspect kept).
  - AudioCapture: AudioPlaybackCapture -> AAC-LC 48 kHz stereo 128 kbps. (AAC instead of
    Opus: Opus encoding is not reliably available through MediaCodec; AAC is.)
    Only apps that allow audio capture are heard; DRM/streaming apps often block it.
  - VideoDecoder + AudioPlayer: viewer side. Video draws into a Flutter Texture.
  - InputAccessibilityService: injects touch with dispatchGesture. ONE finger only, no
    pinch. Drags are chains of short strokes. Keys: back/home/recents/notifications.
  - NativeBridge/MainActivity: channels blink/native (+ event streams).
- Rotation or a quality change rebuilds the encoder and resizes the virtual display; the
  sender then sends a new StreamInfo and the viewer rebuilds its decoder.

## Behaviour
- Sender: after pairing press "Start sharing screen". The accessibility service is
  MANDATORY: if it is off the app explains and opens Settings (Android 13+ may first need
  App info -> menu -> "Allow restricted settings" for sideloaded builds).
- Viewer: once the stream starts the screen fills the display; top bar: remote control,
  audio, quality, back/home/recents (when control is granted), live RTT.
- Remote control and audio need the sender's approval each time (restored for 60 s after
  a drop). Input is ignored by the sender unless control is currently approved.
- Never queue: native drops frames when Dart is behind, Dart drops when the link is behind;
  after any drop only a key frame resumes the stream and one is requested immediately.
- Disconnect resilience: heartbeat 1 s / dead after 5 s; sender auto-reconnects (~35 s);
  capture keeps running and resumes with a fresh key frame; foreground service + locks
  keep it alive with the screen off.
- Dart AudioJitterBuffer is the tested reference of the policy AudioPlayer.kt re-implements
  (prebuffer-free; drops oldest down to 2 packets above 5).

## Real two-device test plan (record the numbers)
Use a hotspot (no router). Phone A = sender, Phone B = viewer (Android).
1. Pair (QR). Check RTT ms and matching verification number.
2. A: Start sharing, accept the system dialog. B must show A's screen within ~2 s.
   Note: picture orientation/size correct? Rotate A: B must follow within ~2 s.
3. Scroll something on A: judge smoothness at each quality (low/mid/high). Note fps feel,
   artifacts, delay (film both screens with a stopwatch app on A for a rough latency).
4. B: Remote control -> A approves -> tap/drag/scroll on B's picture. Check accuracy at the
   picture's edges and in landscape. Back/Home/Recents buttons.
5. B: Audio -> A approves -> play a video/music on A (use an app that allows capture).
6. Turn A's screen off for 1 min with sharing on; turn on: stream continues?
7. Toggle A's Wi-Fi off 5 s: reconnect + permissions restored without a dialog?
8. Walk away until quality drops (auto mode): does it step down and recover?
Send: device models, Android versions, RTT, what failed, and logcat lines tagged Blink*.

## Known limits / not built
- Windows capture and Windows viewer (Desktop Duplication, Media Foundation): not built;
  the PC build can pair but cannot share or view yet.
- Multi-touch, pinch, text typing remotely.
- Wi-Fi Direct (hotspot used instead).
- Protected content (DRM) shows black. Some devices reject odd sizes/CBR: the encoder retries
  with plain settings but a device-specific failure is possible.
- Decoder starts from in-band SPS/PPS (no csd parsing): a device that insists on csd would
  fail to decode; that would show as black picture + repeated key-frame requests.
- The app must stay alive (foreground service keeps the process, but swiping it from recents
  ends the session).
