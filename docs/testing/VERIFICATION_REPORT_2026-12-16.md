# B-Link verification report — 2026-12-16

## Verified in this environment

The following test programs/commands completed successfully when run individually:

- `build/protocol_test`
- `build/security_test`
- `build/link_test`
- `build/secure_link_test`
- `python3 scripts/noise_crosscheck.py` — 300/300 generated cases matched the independent Python reference implementation.
- `python3 tests/e2e/pcap_audit_test.py` — clean Ethernet/Linux-cooked captures accepted; plaintext, non-BLP traffic and empty captures rejected.
- `python3 tests/sim/two_virtual_devices.py` — two independent CLI processes used distinct loopback addresses and completed two authenticated file-transfer sessions; see `TWO_VIRTUAL_ENDPOINT_RESULTS_2026-12-16.md`.
- `python3 tests/e2e/blink_e2e.py` — lossy UDP proxy test completed; wrong-code, 1 MB transfer, wire audit, replay/tamper/plaintext injection, interrupted session/reconnect and cross-session replay checks passed.

The build script also compiles `build/noise_kat`, a stdin-driven harness intended for official Noise test-vector input. It was not run with official vectors because those vectors are not present in this offline environment. The 300-case differential check is not a substitute for official vectors or independent security review.

## Not verified

- Physical wireless transfer between two separate devices.
- Android Gradle build, APK installation, MediaProjection execution or H.264 hardware encoding on a phone. No Android SDK, Gradle installation, emulator or attached Android device was available here.
- Sending Android-captured H.264 over the BLP encrypted channel. The Android preview currently writes H.264 locally only.
- Monocypher backend compilation; its source is not present locally.
- Official Noise vectors and independent cryptographic audit.
- Wi-Fi Direct, audio, receiver-side H.264 decoding or long-duration video streaming.

## Aggregate-run note

The complete `build.sh` command did not finish within the execution limit of this environment in a bundled run. Its relevant component tests and both end-to-end programs listed above were run separately and completed successfully. Do not treat this report as a claim that an Android APK or physical wireless test passed.
