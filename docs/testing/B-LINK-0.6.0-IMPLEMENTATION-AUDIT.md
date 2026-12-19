# B-Link 0.6.0-dev implementation and verification audit

Date: 2026-12-17
Scope: short-lived QR pairing, local Android device discovery, and smart encrypted reconnect.

## Implemented

### 1. QR pairing

- Receiver generates a versioned `blink://pair` URI and renders it as a QR code.
- Payload fields are version, private IPv4 address, UDP port, temporary 20-hex-character pairing code and expiry timestamp.
- The decoder requires the exact supported scheme/authority and exact unique field set, validates the endpoint and port, checks the secret format, and rejects expired or implausibly long-lived payloads.
- QR lifetime is ten minutes. The code is not stored in Android preferences.
- Sender scans using the embedded ZXing activity, fills endpoint and pairing code, then continues through the standard Android MediaProjection consent step.
- Manual IP/port/code entry remains available as a fallback.

### 2. Automatic local discovery

- Receiver advertises `_blink._udp.` through Android Network Service Discovery (NSD/mDNS).
- Sender discovers and resolves IPv4 receiver endpoints on the local network, displays available B-Link devices, and lets the user select one.
- Advertisements contain service name and endpoint metadata only; they do not include pairing secrets.
- Discovery does not authenticate a peer. The user must scan the selected receiver's QR or enter its current one-time code before the encrypted Noise pairing can start.
- Router client isolation, multicast filtering, VPN routing and hotspot implementation differences may affect discovery. QR/manual pairing remains the fallback.

### 3. Smart reconnect

- Sender sends an authenticated encrypted Ping every two seconds and receives authenticated Pong responses.
- After heartbeat support has been negotiated, eight seconds without Pong triggers a new Noise handshake. Reconnect delay increases exponentially (1, 2, 4, 8, then 12 seconds maximum).
- After a successful handshake the sender resets media sequence counters and resends the cached AVC and AAC codec configuration.
- Receiver displays `RECONNECTING` after eight seconds without authenticated traffic and returns to `CONNECTED` after authenticated activity or a new successful handshake.
- Pairing-code renewal is delivered only inside the authenticated encrypted session and is acknowledged with an encrypted control record. If the update is lost, the previous code is temporarily accepted for at most ten minutes; successful acknowledgement wipes it immediately. Restarting the receiver ends the old session and requires a fresh QR scan.
- Peers predating the heartbeat extension are not forced into reconnect loops because reconnect logic activates only after receiving a valid Pong.

## Source areas changed

- `PairingQrCodec.kt`, `MainActivity.kt`, `ReceiverActivity.kt`
- `blink_jni.cpp`, `blink_receiver_jni.cpp`, `core/protocol/blp.hpp`, `core/transport/secure_link.hpp`
- Android manifest and Gradle dependency declarations
- pairing QR tests, Android static checks, protocol documentation, README and changelog
- `TERMUX-UPLOAD.sh`

## Tests run

All tests below were run in the provided Linux workspace on this source snapshot.

| Test | Result | Boundary |
|---|---:|---|
| `tests/android/android_build_config_test.py` | 80/80 passed | Static source/manifest/config checks, not Gradle build |
| `tests/android/pairing_qr_codec_stub_test.sh` | PASS | Kotlin decoder/QR path with Android/ZXing stubs |
| `tests/android/run_adaptive_bitrate_test.sh` | PASS | Kotlin logic tests for bitrate/recovery/video/multitouch/audio |
| `tests/android/recording_muxer_stub_compile.sh` | PASS | Compile/type-boundary only; not real Android MediaMuxer runtime |
| `tests/android/run_accessibility_service_stub_test.sh` | PASS | Accessibility continued multi-touch stub test |
| JNI C++ syntax check | PASS | Host compiler syntax/warnings check for both JNI source files |
| `tests/integration/secure_link_test.cpp` | PASS | Authenticated session, Ping/Pong, encrypted credential rotation/ack/grace tests |
| `tests/unit/protocol_test.cpp` | PASS | Protocol framing and validation tests |
| `tests/jni/jni_suite.py` | PASS | Host Linux/JVM + UDP loopback, including AAC fixtures and credential rotation |
| `tests/jni/jni_bidirectional_receiver.py` | PASS | Host JNI sender/responder round trip |
| `tests/e2e/pcap_audit_test.py` | 12/12 passed | PCAP validation/security parser tests |
| `tests/sim/two_virtual_devices.py` | PASS | Two virtual loopback endpoints, encrypted transfer, wrong-code/replay/tamper/plaintext rejection |
| `scripts/noise_crosscheck.py` | 300/300 identical | Independent Python reference comparison; not official Noise vectors |

Warnings from generated Android/ZXing stub source are unused-parameter compiler warnings; the associated tests completed successfully.

## Not verified in this workspace

- No Android SDK, Android NDK or Gradle executable was available, so a new APK was not built here.
- QR camera scanning was not exercised on a physical Android device.
- NSD discovery was not tested across real Wi-Fi routers, mesh networks, client isolation settings or Android hotspot combinations.
- Wi-Fi interruption/reconnection was tested at protocol/loopback level, not by disconnecting and reconnecting two physical phones.
- Android MediaProjection, MediaCodec, speaker output and the receiver's real-time UI were not runtime-tested in this workspace.
- No source push to GitHub was performed. The repository's `main` branch remained at the previously observed revision during this work; use the provided Termux script to review and explicitly approve a new commit/push.

## Existing scope limits carried forward

- Android app-to-app file transfer is not implemented by this milestone; the encrypted desktop CLI transfer is a separate feature.
- MP4 recording remains video-only; audio is streamed live but is not muxed into the MP4 track yet.
- No independent external security audit has been performed.

## Release assessment

This is a source-level development milestone (`0.6.0-dev`), with host protocol and Kotlin stub coverage. It is ready for a GitHub Actions build and controlled two-phone validation, but is not yet a physically validated Android release.
