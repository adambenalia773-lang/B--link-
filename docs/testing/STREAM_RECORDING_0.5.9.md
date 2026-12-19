# B-Link 0.5.9-dev — streaming and recording audit

## Implemented in this source snapshot

- Optional local MP4 recording through Android `MediaMuxer`.
- Uses the existing H.264 encoder output directly; no second video encode is introduced.
- Recording can run by itself or alongside the existing encrypted live stream.
- Recording is opt-in and disabled by default. Local-only capture is rejected unless the user explicitly enables recording.
- Codec-configuration buffers are not written as MP4 samples.
- Presentation timestamps are made strictly increasing before muxing, avoiding duplicate/non-monotonic PTS from a device encoder.
- Recorder writes run on a dedicated worker with an eight-sample bounded queue, keeping synchronous storage I/O off the MediaCodec callback thread. On queue overflow the recorder drops dependent frames until the next keyframe; it does not back-pressure the live network stream.
- Recorder errors are isolated from the primary network sink; a storage/muxer failure should not tear down an otherwise functioning live stream.
- The resulting MP4 is written to the app-specific Movies directory and its path is included in the final service status when the file exists.

## Explicit limitations

- This milestone records **video only**. Eligible app playback audio can still be streamed live as AAC, but AAC is not yet muxed into the local MP4. Audio-track muxing requires a shared recording timeline and a coordinated muxer-start policy when audio capture is unavailable or starts late.
- Android-to-Android file transfer is **not** implemented in the app UI or JNI in this milestone. The encrypted desktop/Linux CLI file transfer remains available via `blink receive` and `blink send`; that is not equivalent to Android app-to-app transfer. A dedicated bounded file-transfer message type, ACK/resume handling, SAF file picker, receiver storage consent, and JNI callbacks are still required.
- This environment has no Android SDK/NDK/Gradle installation. No APK was produced and Android `MediaMuxer` was not exercised on a physical device.

## Verification performed

- Android source/config static audit: 73/73.
- Kotlin compile boundary for the new recorder against minimal Android API stubs: PASS. This checks Kotlin syntax/type boundaries only; it is not Android framework runtime validation.
- Existing Kotlin suites: adaptive bitrate/recovery, five-pointer touch/coordinate mapping, AAC profiles, audio freshness/reconnect, PCM enhancer: PASS.
- Accessibility service stub test: PASS.
- AAC-LC loopback encode/decode at 48 kHz stereo and 64/128/192 kbps: PASS.
- Native secure-link, video-stream, and audio-stream integration executables: PASS.
- Full `build.sh` started and ran extensive protocol/security/file-transfer tests, but exceeded the 180-second workspace limit during the large video reassembly suite. It is not reported as a full-suite pass.
- No physical two-phone Wi-Fi, real-time latency, MP4 playback, or audio/video mux synchronization test was performed for this source snapshot.

## Next required work

1. Add AAC samples to the MP4 muxer with monotonic shared timestamps and a safe no-audio fallback.
2. Implement app-to-app encrypted file transfer over a dedicated authenticated packet type with bounded chunks, per-chunk acknowledgements, integrity verification, and resume.
3. Add Android Storage Access Framework picker/save flows and explicit receiver consent.
4. Build the APK in GitHub Actions and test MP4 playback, long recordings, low-storage handling, and two-phone Wi-Fi streaming.
