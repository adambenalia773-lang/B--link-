# B-Link 0.7.0-dev — Cross-platform implementation and verification report

**Scope:** Desktop companion application plus Android source interoperability.
**Baseline:** B-Link 0.6.1 source tree in the active workspace.
**Status:** Development preview; Linux host tests passed for the paths listed below. This is not a production release or an independent security audit.

## 1. What changed

### Desktop application

- Added `desktop/app.py`, a guided Arabic Tkinter interface with tabs for screen sharing, files, devices, and help/settings.
- Added a desktop C++ executable target (`desktop/CMakeLists.txt`) that reuses the same Noise/BLP/UDP transport rather than creating a second plaintext protocol.
- Added `desktop/run.sh`, `desktop/run.command`, and `desktop/run.bat` launchers. Linux/macOS use an isolated `desktop/venv` for Python packages.
- Added FFmpeg screen capture paths: Windows `gdigrab`, macOS `avfoundation`, and Linux X11 `x11grab`. Linux native Wayland capture is not implemented.
- Added FFplay live H.264 display for streams received by the desktop application.
- Added PC-to-PC encrypted file transfer UI using the existing CLI transfer protocol.
- Added Python dependencies for QR rendering, Pillow and DNS-SD/mDNS discovery.

### Android ↔ Desktop paths

- **Android → Desktop:** the desktop receiver exposes a `blink://pair` QR payload. Android scans it, obtains the endpoint and temporary secret, and sends its existing encrypted H.264 stream. The desktop receiver pipes authenticated H.264 to FFplay and answers authenticated Ping packets with Pong.
- **Desktop → Android:** the desktop captures its screen with FFmpeg, encodes Annex-B H.264 with AUD markers, and feeds it to `video-live-send`. Android's receiver service is advertised via NSD and is selectable by the existing Android discovery UI.
- Android discovery identifies `B-Link-PC-...` services as `COMPUTER`; Android receiver service names are now explicitly prefixed `B-Link-Android-...`.
- The desktop receiver rotates its short-lived pairing secret every ten minutes. The GUI consumes the new secret and refreshes QR while an already authenticated stream remains active.
- Desktop mDNS metadata contains endpoint/platform information only, never the pairing secret. Discovery is not authentication.

### Native portability and parser hardening

- `core/net/udp.hpp` now selects Winsock on Windows and POSIX sockets on Linux/macOS/Android.
- Added a CMake desktop target with `Threads::Threads` and libsodium linkage; Windows also links `ws2_32`.
- Added incremental Annex-B H.264 parsing for live stdin. It does not buffer a complete video recording, skips empty NALs iteratively instead of recursing, and rejects NAL units above 4 MiB.
- Added mDNS generation fencing so callbacks from an older search cannot repopulate stale devices after refresh/stop.
- Added a visible QR expiry countdown and cleanup of FFmpeg if sender startup fails.

## 2. Verification performed in this workspace

| Area | Result | Notes |
|---|---|---|
| Linux desktop CMake build | PASS | GNU C++17, libsodium and Threads found; executable linked. |
| Annex-B stream reader | PASS | Valid SPS/PPS/AUD/IDR, consecutive empty NALs and over-size rejection. |
| Encrypted live H.264 pipe | PASS | FFmpeg → `video-live-send` → encrypted UDP → `video-receive`; ffprobe found 45 frames, H.264, 320×180. |
| Real H.264 UDP loopback | PASS | Three streams tested: 320×180, 640×360 and 1280×720; malformed input rejected. |
| Encrypted CLI file transfer | PASS | 2,000,000-byte loopback transfer compared byte-identically; wrong pairing code refused. |
| Two virtual network endpoints | PASS | Wrong secret, replay/tamper/plaintext probes rejected; two independent encrypted sessions verified. This is loopback simulation, not physical Wi-Fi. |
| PCAP audit | 12/12 PASS | Ethernet and Linux cooked capture formats, malformed/truncated and plaintext cases. |
| Host JNI suite | PASS | Bidirectional video/audio/control harness; 48 genuine FFmpeg AAC-LC access units passed over loopback. Not Android runtime. |
| AAC quality loopback | PASS | AAC-LC 48 kHz stereo at 64/128/192 kbps decoded successfully. |
| QR codec stub | PASS | Version, expiry, RFC1918 endpoint, uniqueness and format checks. |
| Android build-config/source audit | 89/89 PASS | Includes Android source contracts, service discovery, recorder lifecycle, and version 0.7.0/versionCode 15. Not a Gradle APK build. |
| Noise differential check | PASS | Host-side cross-check command exited successfully. |
| Desktop Python UI | PASS | `py_compile` and import smoke test passed; private IPv4 discovery returned an address. No graphical desktop session was available for visual testing. |

The full `./build.sh` command did **not** finish within the 180-second execution limit, so no all-in-one green result is claimed. The major native, protocol, H.264, file-transfer, JNI, PCAP, simulation, AAC and Android-config suites listed above were run independently. The Kotlin adaptive-bitrate test script exceeded the available execution window during compiler startup; accessibility/recording Kotlin stub scripts were not independently completed in this run.

## 3. Not yet verified

- Windows and macOS compilation and runtime: portability code and CI jobs are present, but neither platform was built locally in this session. The new GitHub Actions workflow has not run yet.
- Physical Android ↔ PC Wi-Fi pairing, camera QR scanning, router mDNS interoperability and continuous screen capture.
- Actual screen capture from a Windows/macOS/Linux desktop session; the live media test used a generated H.264 stream.
- Desktop GUI visual usability on a real display; only Python import/syntax checks were performed.
- Android Gradle/NDK APK build in this environment; Android SDK/NDK was unavailable.

## 4. Explicit feature boundaries

| Feature | 0.7.0-dev state |
|---|---|
| Android sends screen to PC | Source path implemented; Linux protocol/stream path tested; physical Android pairing pending. |
| PC sends screen to Android | FFmpeg capture and H.264 sender path implemented; physical device test pending. |
| Android/PC device discovery | Shared `_blink._udp.local.` service type; physical router interoperability pending. |
| QR pairing for desktop receiver | Implemented with ten-minute rotation and GUI refresh; physical scanner test pending. |
| Smart reconnect on PC | Not implemented as full path migration/reconnect orchestration. Android reconnect remains in its own source path. |
| Desktop ↔ Desktop file transfer | Existing encrypted CLI protocol exposed in GUI; CLI loopback verified. |
| Android ↔ PC file transfer | Not implemented. |
| Desktop AAC playback/capture | Not implemented. Desktop stream is video-only. |
| Remote mouse/keyboard control from PC | Not implemented. |
| Desktop MP4 recording | Not implemented. Android's separate recording path remains video-only. |
| Linux Wayland capture | Not implemented; use X11/XWayland with `DISPLAY`. |

## 5. Operating notes

- The desktop receiver and desktop file receiver share UDP port 47000; do not start both listening services simultaneously.
- Allow UDP 47000 only on trusted/private LAN profiles. Do not expose it to the public Internet.
- FFmpeg sending expects Annex-B H.264 with AUD markers; the bundled FFmpeg command explicitly enables `aud=1`.
- FFplay, FFmpeg with `libx264`, CMake, C++17, libsodium, Python 3.10+, Tkinter and the listed Python packages are required for the desktop experience.
- No independent cryptographic/security audit has been performed. Treat this release as a development preview.
