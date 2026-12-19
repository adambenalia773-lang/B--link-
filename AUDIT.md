# B-Link 0.8.0-dev audit

## Scope

This version adds an embedded desktop phone viewer, fullscreen support, mouse-to-touch control, keyboard/text/system-navigation messages, and a non-blocking control-pipe writer. Android source enables the reverse-control service through explicit user opt-in and an optional user-selected IME.

## Main implementation changes

- Desktop receives the authenticated H.264 stream from `blink video-receive`, decodes it with FFmpeg to MJPEG and displays it in a Tk Canvas.
- A latest-frame queue is bounded to one image. Frames carry a video-session generation; old decoder frames are discarded after stop/reconnect.
- Pointer mapping follows the actual aspect-preserving phone-image rectangle, excluding letterbox space. Mouse moves are rate-limited to about 65/s.
- Control messages use a dedicated writer thread and a bounded 64-message queue. Eight slots are reserved from pointer MOVE traffic; old queued MOVE messages are replaced before critical control packets. Tk callbacks do not perform blocking writes to the subprocess stdin pipe.
- F11 and Escape are handled by one key dispatcher to avoid overlapping event bindings. F11 toggles fullscreen; Shift+Escape exits fullscreen; Escape sends Android Back.
- Android Accessibility service processes bounded touch and keyboard/system messages only after the explicit remote-control preference is enabled. Text and editor key events pass through the optional B-Link IME. There is no clipboard fallback.

## Test results

| Test | Result |
|---|---|
| Python syntax check for app, protocol and desktop tests | PASS |
| Desktop remote input protocol | 6/6 PASS |
| Desktop pointer controller | PASS |
| Async control-pipe writer | 3/3 PASS |
| Viewer session/fullscreen generation regression tests | 3/3 PASS |
| Desktop media command cross-platform checks | PASS |
| Android build configuration guardrails | 96/96 PASS |
| Accessibility + IME host stub test | PASS |
| Kotlin remote keyboard protocol | PASS |
| Linux CMake desktop build | PASS |
| Encrypted live H.264 pipe | PASS; 45 frames at 320x180 |

The full `build.sh` aggregate exceeded the 180-second tool execution cap. This was not reported as a full-suite pass; relevant test groups were run independently as shown above.

## Important limitations

- Android SDK/Gradle was unavailable; no new APK was produced.
- No physical phone-to-PC test, mouse latency measurement, or real Wi-Fi session was performed.
- Windows and macOS have CI jobs but were not built locally in this run.
- The Tk/Pillow/MJPEG preview is a compatibility-oriented renderer. It adds decode, image-copy and scaling work compared with a native SDL/Qt/OpenGL video widget. The latest-frame queue limits stale display latency, but real FPS/latency has not been measured on hardware.
- A standard Android app cannot inject raw keyboard events into every application or game. The selected B-Link IME supports focused text editors and standard editor keys; system-navigation functions are provided by Accessibility. Universal game keyboard control is not supported.
- Audio playback in the desktop viewer, desktop capture audio, desktop MP4 recording, Android-to-desktop file transfer, and multi-touch mouse emulation remain incomplete.

## Release status

Source-only development archive. No APK, Windows installer, macOS package, or GitHub push was produced in this workspace. Run GitHub Actions and test on physical devices before treating 0.8.0 as a field-verified release.
