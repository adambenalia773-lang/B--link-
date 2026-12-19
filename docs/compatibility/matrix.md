# Compatibility status (0.7.1-dev)

| Path | Source support | Verification boundary |
|---|---|---|
| Android sender → Linux desktop receiver | H.264 live receive, shared Noise/BLP protocol, QR pairing | C++ encrypted loopback passed; physical Android-to-PC not tested in this workspace |
| Linux desktop sender → Android receiver | FFmpeg X11 capture → incremental H.264 pipe → encrypted UDP | Native stream sender loopback passed; physical Android receiver not tested |
| Android sender ↔ Android receiver | MediaProjection, MediaCodec, audio sender/receiver and remote touch source | Earlier baseline two-phone test was on 0.4.2; newer source requires fresh APK/device validation |
| Desktop ↔ desktop screen stream | H.264 live send/receive over Noise/BLP | Linux loopback encode/send/receive/ffprobe/decode passed at 320x180, 640x360, 1280x720, 1920x1080 and 3840x2160; real displays and GUI session not tested |
| Desktop ↔ desktop file transfer | Encrypted CLI/GUI file send and receive | Existing native loopback transfer tested; GUI workflow not run in a display session |
| Windows desktop | Winsock UDP adapter, CMake/vcpkg target, gdigrab capture command | Not locally built; Windows CI job added |
| macOS desktop | POSIX UDP adapter, CMake/Homebrew target, AVFoundation capture command | Not locally built; macOS CI job added |
| Linux X11 desktop | POSIX UDP, x11grab capture, FFplay render | CMake build and encrypted H.264 loopback passed |
| Linux Wayland | X11/XWayland only when `DISPLAY` permits | Native Wayland/portal capture not implemented |
| Desktop audio, remote mouse/keyboard, Android file transfer, desktop MP4 recording | Planned | Not implemented in 0.7.1-dev |
| iOS / smart TV | Not implemented | Not supported |

The 0.7.1 source adds optional 4K/30 Android target mode, codec-aligned resolution fallback, tighter frame/audio queue budgets and per-datagram interleaving to let AAC/control records run between large H.264 fragments. This does not mean every Android encoder supports 4K or 60 FPS. A source-level target is not the same as a tested platform binary. The Windows and macOS jobs must pass, and the actual desktop UI must be exercised on each OS, before their support can be described as verified.


Desktop capture command presets in 0.7.1 expose 854x480 through 3840x2160 and 15/24/30/48/60 FPS. Android adds a 4K/30 target and will negotiate lower codec-aligned sizes/rates when the selected encoder cannot supply the request. AAC profiles are Android-to-Android only at this point. The 80 ms audio freshness threshold and 40/50 ms capture/playback buffer targets are internal queue policies, not measured end-to-end audio/video latency.
