# B-Link Nova 0.9.0-dev — UI, branding and deep regression audit

## Delivered changes

- New product-facing name: **B-Link Nova**.
- One shared app mark is installed as Android launcher icons, Android in-app logo, desktop header/icon and a multi-size Windows `.ico` resource.
- Android package `applicationId` remains `org.blink.app`; `versionCode` is 18 and `versionName` is `0.9.0-brand-refresh-dev`.
- Android home screen highlights the send/receive actions, adds an in-app quick-start guide, uses the new brand mark, and clarifies status/advanced settings. The receiver screen uses the same identity.
- Desktop window has a clearer status/header, quick actions, scrollable pages for smaller windows, and a collapsed diagnostics panel.
- Desktop Arabic UI text now passes through `arabic-reshaper` and `python-bidi` for contextual glyph shaping and RTL ordering. These dependencies are installed by the provided Linux/macOS/Windows run scripts through `desktop/requirements.txt`.
- Preserved compatibility identifiers: `org.blink.app`, `blink://pair`, `_blink._udp.`, desktop service instance prefix `B-Link-PC-`, Noise pairing and BLP protocol message IDs. This avoids breaking the Android desktop-peer classifier and older discovery clients.

## Test results run in this workspace

| Test | Result | Scope |
|---|---:|---|
| Android static source/build-config checks | 98/98 PASS | Source contracts; not a Gradle APK build |
| Python syntax compilation | PASS | Desktop app and Python test files |
| Desktop brand/UI regression | PASS | Branding assets, tabs, quick actions, diagnostics state and discovery compatibility |
| Arabic RTL adapter test | PASS | Adapter call path with stubbed reshaper/bidi modules; real wheels unavailable offline |
| Tk desktop UI smoke under Xvfb | PASS | Window starts; 4 tabs present; quick navigation works; diagnostics opens/closes |
| Linux CMake desktop executable | PASS | C++17 desktop CLI compiled successfully |
| Encrypted live H.264 loopback | PASS | 45 frames at 320x180 received and verified with ffprobe |
| H.264 Annex-B stream reader | PASS | Native unit test |
| Encrypted file transfer loopback | PASS | 524,325 bytes identical; wrong pairing code rejected |
| Two virtual-device simulation | PASS | Two independent sessions, exact bytes, wrong-code/replay/tamper/plaintext rejection |
| PCAP audit | 12/12 PASS | Ethernet and Linux cooked captures, malformed/truncated/oversized packet handling |
| Desktop media command contract | PASS | Windows/macOS/Linux FFmpeg command generation |
| Remote input protocol | 6/6 PASS | Mouse/key/system message framing and validation |
| Async control pipe | 3/3 PASS | Bounded queue, coalescing, non-blocking UI writer |
| Remote input controller | PASS | Letterbox mapping, ordered gestures and 65 Hz move cap |
| Viewer session regression | 3/3 PASS | Late-frame fencing and key dispatch |
| Pairing QR codec stub | PASS | QR validation/expiry and rendering path |
| Adaptive bitrate/quality/multitouch/audio tests | PASS | Kotlin/JVM stubs and host tests |
| Accessibility and IME stub path | PASS | Remote input gating and editor dispatch |
| Recording muxer lifecycle stub | PASS | Single writer thread, keyframe-first, orderly close and failure cleanup |
| Termux publication script syntax | PASS | `bash -n` |

## Known verification boundaries

- Android Gradle/APK build was not run because this workspace has no Android SDK/Gradle installation. Run the Android GitHub Actions workflow after publishing the source.
- Windows and macOS desktop builds were not run locally; their CI jobs remain the platform validation path.
- No physical Android phone or real Wi-Fi router/hotspot was used for this UX release.
- The Tk UI smoke test ran, but the workspace could not download `arabic-reshaper` and `python-bidi` because outbound package access was unavailable. The adapter was tested with stub modules. The normal platform run scripts install the actual packages; visually re-check Arabic text after installation on Windows, macOS and Linux.
- No signed release APK, Windows installer, macOS app bundle, or GitHub push was created.
- The full aggregate `build.sh` was not run as a single suite in this pass. High-value build, media, transport, simulation and platform-stub tests were run separately as listed above.

## Release guidance

This is a source-only development snapshot. Publish with the included Termux script only after reviewing the staged diff and approving the push. Then inspect GitHub Actions, download the generated debug APK if successful, and perform a visual two-device usability review before calling this production-ready.
