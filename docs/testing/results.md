> Historical snapshot: this report records the state before the later 0.4.2
> APK build and first successful two-phone stream test on 2026-12-17. For current
> status, see `ADAPTIVE_BITRATE_0.5.1.md` and the top-level `README.md`.

# Test status (2026-12-16)

## Milestone "Real Two-Device Secure Connection": NOT COMPLETE
The items that need physical devices have **not been run**. This session had one sandboxed Linux VM: no second device,
no wireless hardware, no network interface beyond loopback, no internet. Nothing below is a wireless result.
Android MediaProjection/MediaCodec sender source has since been added, but it has not been built or run on a phone. The real-device secure-connection milestone remains NOT COMPLETE.

| # | Milestone item | Status |
|---|---|---|
| 1 | Reliable test on two physically separate devices, direct wireless link | **NOT DONE.** Procedure + tooling ready: docs/testing/two_device_test.md |
| 2 | Pairing with the 20-character code | Loopback + proxy: PASS. Real devices: NOT RUN |
| 3 | Wrong code rejected | Loopback + proxy: PASS (all-zero, last-digit-off, wrong length). Real devices: NOT RUN |
| 4 | Encrypted data transfers between both devices | Loopback + proxy: PASS (1 MB / 2 MB / 600 KB, byte-identical). Real devices: NOT RUN |
| 5 | Interruption, reconnect, replay, key replacement | Loopback + proxy: PASS (details below). Real devices: NOT RUN |
| 6 | No unencrypted fallback in production mode | Compile-time guard + runtime/wire tests PASS (loopback). Real link capture: NOT RUN |
| 7 | Monocypher backend | **NOT COMPILED, NOT TESTED**: source not available offline. Compatibility is not claimed |
| 8 | Noise vs official test vectors | **NOT RUN**: official vectors not available offline. Substitute: differential test vs an independent implementation (below) |
| 9 | Documentation | this file + two_device_test.md + two_device_results_TEMPLATE.md |
| 10 | Android H.264 sender source | Implemented in source; host-JVM/JNI sender path tested; Android build/device execution NOT RUN |
| 11 | Android H.264 receiver source | Implemented in source; receiver JNI callback path tested on host JVM; Android MediaCodec/display execution NOT RUN |

## Environment actually used
x86_64 Linux VM (Ubuntu 24.04.5, kernel 6.18.44), g++ 13.3.0, libsodium.so.23.3.0, Python 3 + `cryptography` 50.0.2,
ASan + UBSan on all test binaries. Everything on ONE machine over 127.0.0.1.

## Uploaded-archive baseline report (historical; not a result for the modified working tree)
The supplied report recorded `./build.sh`: 101 `ok`, 0 FAIL, about 70 s; 103 `ok` when `build/blink_orig` was present. That is historical evidence for the uploaded archive, not for this modified working tree. The current working revision was subsequently run through the complete `./build.sh` script; its final output was `RESULT: ALL CHECKS PASSED`, followed by all 10 synthetic pcap-auditor checks passing. The original-build interoperability check was skipped because `build/blink_orig` was not present.
- **Original tests, unchanged and still passing:** protocol, security, unencrypted-link integration, 2 MB loopback transfer (80 Mbit/s, meaningless for wireless).
- **Receiver state-machine tests** (tests/integration/secure_link_test.cpp; loopback, hand-driven datagrams): right code pairs; wrong codes produce no Accept/session; lost confirmation datagram; lost Accept with Hello retry; replayed Hello and replayed confirmation (also against a restarted receiver with the same code); reconnect replaces keys (old session's fresh and replayed records rejected, keys differ in both directions); authenticated records from an unbound source address are rejected; plaintext rejected before and after pairing; 3000 random + every bit-flip + every truncation of a valid record produce zero events; Bye ends the session.
- **End-to-end with the real `blink` binaries through a fault-injecting UDP proxy** (tests/e2e/blink_e2e.py; EMULATED loss/duplication/reordering on loopback, not wireless):
  S1 wrong codes refused; S2 1 MB through 1.5% loss / 2% dup / 3% reorder identical, wire capture of 1087 datagrams = 1085 encrypted records + 2 handshake, 0 other, no plaintext windows; S3 sender-injected replays/tampering/plaintext: rejected=46 of 46; S4 sender killed mid-transfer, reconnect with the same code, session-1 file is a chunk-aligned prefix, session-2 file identical, replay of all 198 session-1 datagrams during session 2 rejected, exactly 2 handshakes; S5 valid plaintext BLP packets injected at the receiver before and during pairing never accepted; S6 old/new interoperability is skipped unless `build/blink_orig` is supplied. The wire audit has a negative control proving it can flag plaintext.
- **Noise differential test:** 300 random cases (random PSK, prologue, ephemerals, payloads 0 to 500 bytes, up to 5 transport messages after the 2 handshake messages): C++ ciphertexts and handshake hash identical to an independent Python implementation (stdlib HMAC/BLAKE2b + `cryptography`). The harness was mutation-checked: wrong nonce endianness, wrong HKDF output, skipped DH, ignored PSK and dropped prologue are all detected.
  **Caveat:** the Python implementation was written in this same session from the same reading of the Noise spec, so a shared misunderstanding would not be caught. This is NOT the official vector suite. `scripts/noise_official.py <vectors.json>` is ready for it but has only been plumbing-tested on a file I generated myself.
- **pcap auditor** (scripts/pcap_audit.py) tested on synthetic captures only (Ethernet and Linux-cooked, both byte orders). Never run on a real capture.
- Informational (S7): 128 KB at 5% loss each way finished with 4 retries at 0.26 Mbit/s. Only 8 chunks, so this says nothing about larger files. By code reading, `blink` is stop-and-wait per 16 KB chunk with whole-chunk retry (5 tries x 1 s), so it will degrade much faster than video would. Not measured beyond S7.

## Additional hardening in the current working revision
The following changes were made after reviewing the uploaded archive. They are code changes and loopback tests only; they do not complete the physical-device milestone.

1. libsodium initialization is centralized and thread-safe. `hash()` now initializes libsodium itself, and all libsodium operations check return values where the API provides them. A regression test deliberately makes hashing the first crypto operation.
2. Noise HKDF/HMAC intermediate buffers and temporary DH/PSK inputs are explicitly wiped after use; `Session` is move-only, wipes keys on close/destruction, wipes serialized plaintext after encryption/decryption, and refuses counter exhaustion instead of risking nonce wraparound.
3. Pairing codes expire after 10 minutes by default. Hello attempts are rate-limited to 8 per source IPv4 address per 60 seconds, with a 30-second cooldown after exceeding the limit, plus a global cap of 64 per 60 seconds. `Responder::rotateCode()` rotates the code and clears pending handshakes/rate-limit state.
4. A candidate session is bound to the endpoint that sent its Hello. An active session accepts records only from the bound IP/UDP port. A new endpoint can reconnect through a fresh handshake, which replaces the old session; unauthenticated address migration is no longer performed. Mutual path validation is still not implemented.
5. Sender-side Accept messages are now checked against the configured target endpoint before the Noise handshake is processed.
6. The Noise differential test was changed to import the independent Python reference once rather than starting a new Python interpreter for every case. The 300-case output remains the same and the test completes much faster.

New regression checks in `tests/integration/secure_link_test.cpp` cover move-only sessions, source-endpoint pinning, rate limiting, code expiration, explicit code rotation, and malformed pairing-code rejection.

## Defects found in the code you gave me, and fixed
1. **Lost confirmation datagram broke pairing** (reproduced on the original code): receiver kept no session while the sender believed it was paired and sent data. Now any authenticated record confirms the session.
2. A retried Hello was consumed as the "confirmation" and discarded (by code reading; costs an attempt of 3, was not a hard failure in my reproduction).
3. No reconnection: receiver served exactly one session. Added `Responder`; `blink receive` now handles reconnects, each with a fresh handshake; the previous session's keys are wiped.
4. Session keys were not wiped when a `Session` was destroyed. Fixed.
5. Pairing code was accepted in any form; a phone keyboard's capital letters or spaces would fail silently. Now case/space/dash tolerant, exactly 20 hex digits required.
6. The unencrypted `link.hpp` could be compiled into anything. `-DBLP_PRODUCTION` now makes that a compile error, and `blink` refuses to build without it. (No such "production mode" existed before; I defined it.)
7. Replayed Hellos are now dropped (bounded memory of 256 initiator ephemerals) and up to 4 unconfirmed handshakes are kept, so a replayed Hello cannot displace a real one (a forged Hello without the code is simply dropped; someone who holds the code can still displace candidates).
8. Stray non-Accept datagrams can no longer use up a sender's pairing attempt (`connectSecure` waits out the attempt's second). A forged Accept still can (see below).
Security protections removed: none. Noise `start/respond/finish` are behaviourally unchanged (verified by cross-build interop and the differential test); test hooks (fixed ephemeral keys, payloads) exist only under `BLP_TEST_HOOKS`, which `blink` refuses to compile with.

## Known weaknesses NOT fixed (from review, not from tests)
- The displayed 80-bit code is the only shared secret. A passive eavesdropper who records one handshake can test guesses offline with a small number of hashes and an AEAD check per guess. The code is generated randomly and is not a human password; do not shorten it. The default lifetime and attempt limits reduce exposure and online abuse, but do not provide stored device identity.
- A valid Hello costs the receiver a DH and an Accept reply. Rate limits bound ordinary per-address and global attempts, but they are not a complete defense against distributed denial-of-service or IP spoofing.
- Address migration is not supported. A peer whose IP/UDP port changes must perform a fresh handshake with the current code. This avoids automatic reply redirection but does not provide seamless NAT rebinding.
- A forged Accept from the configured target endpoint can still corrupt one sender handshake attempt; the sender retries with a fresh handshake. Accepts from other source endpoints are ignored.
- Discovery is unauthenticated; packet sizes and timing are visible.
- No independent security review.

## Latest local verification for this revision
- Protocol tests: 8 checks passed; security tests: 10 checks passed; unencrypted-link regression tests: 3 checks passed.
- Secure receiver state-machine tests: **64 checks passed**, including pairing expiry/rate limiting, explicit rotation, session move-only behaviour, source-endpoint pinning, forged Accept handling and reconnect.
- Production binary built with `-DBLP_PRODUCTION`; 2 MB encrypted loopback transfer was byte-identical and the wrong pairing code was refused.
- Noise differential test: **300/300** cases identical against the independent Python reference. This is still not the official Noise vector suite.
- Lossy-proxy E2E inside the completed `./build.sh`: S1-S5 passed; S2 transferred 1,000,000 bytes byte-identically through 1.5% loss, 2% duplication and 3% reordering in both directions. Wire audit counted 1,139 datagrams (1,137 encrypted records + 2 handshake, 0 other) and found no plaintext marker/content. S3 rejected 46/46 injected replay/tamper/plaintext datagrams. S4 rejected 198/198 replayed prior-session datagrams after reconnect; exactly two sessions/two handshakes. S5 rejected injected plaintext before/during/after pairing. S6 original-build interoperability was skipped because `build/blink_orig` was not present. S7 was informational only: 128 KB at 5% loss each way, 0.342573 Mbit/s, 3 retries.
- Synthetic pcap-auditor tests: **10 checks passed**. No real wireless capture was made.
- **Combined `./build.sh`: COMPLETED.** The script reached `RESULT: ALL CHECKS PASSED`; all 10 pcap-auditor checks then passed as its final command. This validates only the tests in this Linux VM, using loopback and an emulated UDP fault proxy. It is not a physical-device or wireless milestone.

## Unverified, explicitly
Anything on real hardware or a real wireless link; Android and Termux builds; Wi-Fi Direct (not implemented); throughput, loss, range and stability over Wi-Fi; Monocypher (and `getrandom` there: I believe Android's libc only provides it from API 28, which matters for an Android build of that backend); official Noise vectors; real pcap captures; cross-session replay and key-difference proof on devices (only automated on loopback).


## H.264/JNI sender work added after the secure-connection baseline

See `docs/testing/VIDEO_STREAM_MILESTONE_2026-12-16.md`. The current tree includes a bounded H.264 UDP packetizer/reassembler, a Linux `video-receive` CLI, Android MediaProjection/MediaCodec sender source, and a JNI bridge into the existing Noise/BLP session. A host-JVM JNI roundtrip was run against the C++ receiver on loopback: the codec-config and two synthetic access-unit fixtures arrived byte-identically (10,652 bytes; SHA-256 `659f60a5a3687ce23cc3511ebf64f48b3ff5df89013028e9c83ecf3114371b5b`). A separate C++ UDP integration test passed fragmentation, encrypted transfer and keyframe recovery after an intentionally missing frame. These fixtures are not decodable video and this did not test MediaCodec, Android JNI loading, Android ABI linking, Wi-Fi or physical devices.

The Android Gradle project requires an NDK/CMake build and the official libsodium Android AAR under `android/app/libs/`. The AAR is generated by `android/scripts/build-libsodium-aar.sh` and is not bundled. The Android APK has not been built.


## Android receiver source and bidirectional JNI verification (latest working tree)

- Added `blink_receiver_jni.cpp`: an Android native `Responder` listens on UDP, completes the same Noise pairing, decrypts BLP records, reassembles H.264 access units and calls Java/Kotlin listener methods.
- Added `NativeVideoReceiver.kt`, `ReceiverActivity.kt` and `H264SurfaceDecoder.kt`. The receiver activity generates a temporary 20-hex pairing code, displays local IPv4 address/port, and sends received H.264 data to an Android `MediaCodec` decoder attached to a `SurfaceView`. The decoder limits queued frames to six; on overload it waits for a new keyframe.
- Added `tests/jni/jni_bidirectional_receiver.py`. It compiled both JNI C++ translation units against the host JDK/libsodium and ran a Java harness. The harness verified 52-byte codec configuration, an 8,500-byte IDR fixture, a 2,100-byte delta fixture, correct dimensions/timestamps/keyframe metadata, byte-identical callbacks, and an authenticated disconnect. Result: `JNI_BIDIRECTIONAL_VIDEO_PASS`.
- The actual Kotlin receiver and activity sources were syntax/type-checked with lightweight Android API stubs. This is not equivalent to compiling with the Android SDK.
- Re-ran the C++ H.264 integration test under ASan/UBSan, 300-case Noise differential test, ten synthetic PCAP checks, virtual two-process endpoint simulation (two byte-identical file transfers, wrong-code rejection, replay/tamper/plaintext rejection), and both host-JVM JNI roundtrips successfully.
- No APK build, Android ABI link, phone decoder playback, physical Wi-Fi transfer, or Wi-Fi Direct test has been performed.

## Additional video validation (current source revision)

- `tests/jni/jni_bidirectional_receiver.py`: passed on the host JVM. Native
  responder callbacks delivered 52-byte codec configuration, an 8,500-byte IDR
  access unit and a 2,100-byte delta access unit; the native sender and responder
  completed Noise/BLP over UDP and delivered an authenticated disconnect event.
- `tests/e2e/real_h264_loopback.py`: passed with FFmpeg/libx264 and FFprobe.
  Three valid H.264 streams were transferred in three independent encrypted
  UDP loopback sessions: 320x180/10 fps/10 frames (40,792 bytes),
  640x360/15 fps/12 frames (119,308 bytes), and 1280x720/10 fps/8 frames
  (315,661 bytes). All three Annex-B files were byte-identical to their source,
  SHA-256 digests matched, FFprobe confirmed metadata and FFmpeg decoded them.
- `tests/integration/video_stream_test.cpp`: passed under AddressSanitizer and
  UndefinedBehaviorSanitizer. H.264 fragment packet sequence numbers were
  checked for strict uniqueness and monotonic order within a session.
- These results are not physical-device or wireless tests. Android SDK/NDK
  packaging, Android ABI libsodium binaries, actual MediaProjection capture,
  Android MediaCodec encode/decode and Wi-Fi/hotspot behavior remain unverified.


## Build orchestration note for this revision

An attempt to run the entire `./build.sh` in a single tool invocation exceeded
its 240-second execution limit during the PCAP-audit stage. The PCAP audit then
passed independently (10/10). The C++ video integration test, secure-link and
unit/integration tests reached their successful assertions earlier in the run;
the host-JVM JNI tests, 300-case Noise differential test, two-virtual-endpoint
simulation and three-resolution real-H.264 loopback were each executed
separately and passed. Do not interpret this as a completed one-shot build.

The Android Prefab/AAR dependency configuration and cloud workflow are source
changes only. The libsodium Android AAR helper was syntax-checked, but could not
be run because this environment has no Android NDK; the GitHub Actions workflow
has not been executed.
