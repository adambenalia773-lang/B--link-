# B-Link 0.8.0-dev — Desktop phone viewer and remote input

## Architecture

The desktop receiver starts `blink video-receive <port> -` with stdin/stdout pipes. Its stdout is the authenticated/reassembled H.264 elementary stream. FFmpeg decodes that stream to MJPEG frames, and the Tk viewer displays the newest frame on a Canvas. The display queue is capacity one; each queued image is tagged with the receive-session generation. The GUI rejects a frame when its generation no longer matches the active connection, preventing a decoder callback from an old session from repainting a new session.

The viewer preserves the phone image's aspect ratio. Input mapping uses the exact displayed image rectangle rather than the Canvas rectangle, so letterbox bars do not generate phone touches. It does not stretch the phone image to the monitor aspect ratio. Full-screen hides the toolbar; F11 toggles full-screen, Shift+Escape exits, and Escape sends Android Back.

Mouse press/move/release maps to the authenticated remote-touch protocol. The desktop limits MOVE updates to approximately 65/s. Mouse wheel generates a short vertical swipe; right mouse button sends Android Back. A long-held pointer is cancelled once after the protocol's bounded gesture interval.

## Non-blocking control path

Control messages are length-prefixed and sent to the `blink` receiver process stdin. The Tk event handler does not write to that pipe directly. `ControlPipeWriter` uses one worker thread and a maximum of 64 pending frames. Eight queue slots are reserved from pointer MOVE traffic for releases, keyboard and system actions. When pointer MOVE pressure reaches its threshold, the oldest pending MOVE is replaced by the latest one. The worker owns pipe writes and is stopped before the receiver process stdin is closed.

The Android reverse-control packet limit remains 320 bytes, with the native sender limiting message frequency. All control commands are carried inside the authenticated encrypted BLP session; mDNS discovery itself grants no trust.

## Keyboard and Android constraints

Protocol v3 contains bounded key, text and system-navigation messages. The optional B-Link IME delivers text and standard key events only through the currently focused editor's `InputConnection`, and only when the user selects the B-Link IME. Back/Home/Recents/Notifications/Quick Settings use the user-enabled Accessibility service. This is not a virtual Android machine and does not inject arbitrary hardware keys into every Android app or game. In particular, universal game keyboard control is not supported by this ordinary Android application.

Control is disabled unless the phone owner explicitly enables the remote-control preference and the Accessibility service is active. The optional IME is a separate Android setting. The service does not read screen text or use the clipboard as a fallback.

## Local validation in this workspace

- `python3 -m py_compile desktop/app.py desktop/remote_input.py tests/desktop/*.py`: pass.
- `tests/desktop/remote_input_protocol_test.py`: 6 tests pass.
- `tests/desktop/remote_input_controller_test.py`: pointer mapping, ordering, gesture timeout and 65 Hz limit pass.
- `tests/desktop/remote_input_pipe_test.py`: 3 tests pass for asynchronous writes, bounded queue/MOVE replacement and closed-process rejection.
- `tests/desktop/viewer_session_test.py`: 3 tests pass for single key dispatch and generation fencing.
- `tests/desktop/desktop_media_command_test.py`: Windows/macOS/Linux FFmpeg command configuration checks pass.
- `tests/android/android_build_config_test.py`: 96/96 checks pass.
- `tests/android/run_accessibility_service_stub_test.sh`: accessibility touch, revocation, IME key/text and system navigation host-stub test passes.
- Kotlin `RemoteKeyboardProtocolTest`: pass.
- Linux CMake desktop target: build pass.
- `tests/e2e/live_video_pipe_test.py`: encrypted H.264 loopback pass; 45 frames at 320x180 were read from the received stream.

The aggregate `build.sh` run exceeded the 180-second execution cap. It must not be treated as a complete aggregate pass; the relevant tests above were run independently. The Linux desktop executable build and H.264 loopback are verified in this environment.

## Not verified / remaining limits

- No Android SDK/Gradle installation was available locally, so this work did not produce an APK.
- No physical Android phone + PC control session or Wi-Fi latency measurement was performed.
- The Tk viewer decodes H.264 through FFmpeg to MJPEG and then copies/scales frames into Tk/Pillow. The one-frame queue prevents stale-frame buildup, but this pipeline uses more CPU and image copies than a native SDL/Qt/OpenGL video surface. No FPS or end-to-end latency gain is claimed without a physical-device measurement.
- Windows and macOS were not built locally; CI jobs are configured but require their own runner results.
- Multi-touch gestures from a computer mouse are not provided; the normal mouse maps to one pointer.
- Text and standard keys require a focused editor and selected B-Link IME. Raw keyboard control for games/all apps is unsupported.
- Audio playback in the desktop preview, desktop system-audio capture, desktop recording, Android<->desktop file transfer, and a native low-overhead renderer remain separate work.
