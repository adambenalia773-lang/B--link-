# B-Link v0.4.2 development verification report

Date: 2026-12-17
Scope: source changes, host Linux/JVM tests, static Android configuration audit.

## Implemented

- Kotlin Gradle Plugin pinned to 2.1.20 with AGP 8.6.1 and Gradle 8.7.
- Android screen-capture EOS signaling serialized on the MediaCodec callback looper.
- Native sender connect/send/close serialized on one executor; late native handles
  are closed instead of being published after shutdown.
- Cleartext network traffic opt-in disabled in the Android manifest.
- One host JNI shared library compilation reused by both sender and receiver JVM
  harnesses.
- PCAP auditing refactored into an importable function for deterministic testing.
  The parser rejects pcapng, truncated records and packet records over 16 MiB.
- Static Android configuration audit is included in `build.sh`.

## Individual test results

| Test | Result |
|---|---:|
| C++ protocol, security, link, secure-link and video-stream binaries | passed |
| Noise differential cross-check | 300/300 |
| Synthetic PCAP audit | 12/12 |
| Host JNI sender + receiver suite | passed |
| Two virtual UDP endpoints | passed; 700,123 and 262,177-byte transfers matched SHA-256 |
| FFmpeg H.264 encrypted UDP loopback | 3/3 streams; 475,761 bytes total; all streams decoded |
| Android static build configuration | 13/13 |
| Git YAML parse and `git diff --check` | passed |

All networking tests in this report ran on local Linux loopback or virtual loopback
addresses. They are not real Wi-Fi tests and do not prove Android runtime behavior.

## Build boundary

A full `./build.sh` invocation did not return a reliable exit code before the
workspace command deadline. The major suites listed above were run independently
and passed. Do not describe the full one-shot script as verified in this snapshot.

No Android APK was built. Android SDK, NDK and Gradle are unavailable in this
workspace, and the Android GitHub Actions workflow has not yet run. The Kotlin
source, JNI ABI loading on Android, MediaProjection flow, and hardware MediaCodec
encode/decode still require a GitHub-hosted Android build and physical-device test.

## Explicitly not validated

- Real wireless tests between two physical devices.
- Wi-Fi Direct, roaming or real-world packet-loss behavior.
- Android APK installation, screen capture, encoder and decoder.
- Official Noise test vectors, Monocypher backend, independent cryptographic audit.
