# B-Link 0.5.5-dev — detailed bug audit

## Scope

This audit builds on the 0.5.4 source package. It focused on touch gesture
boundaries, consent revocation, display coordinate mapping, Kotlin protocol
validation, native transport regression and the existing video receive path.

## Confirmed issues found and fixed

1. **Cancellation was treated as a finger lift.** The viewer previously encoded
   Android `ACTION_CANCEL` as `ACTION_UP`, which could cause a partially started
   gesture to be dispatched when Android cancelled the pointer sequence. A
   fourth fixed-size action, `ACTION_CANCEL`, now explicitly clears the pending
   gesture without calling `dispatchGesture`.
2. **An unfinished gesture could outlive consent revocation.** The source service
   now cancels pending points when its owner disables the saved remote-control
   preference. The receiver also sends cancellation when its local control
   switch is turned off. Accessibility unbind/interrupt/destroy clears the
   collected points and the static service reference.
3. **Source touch coordinates used app resource dimensions.** Those dimensions
   are not a reliable substitute for the full display dimensions on all Android
   layouts. Gesture dispatch now uses `WindowManager.defaultDisplay.getRealMetrics`.
4. **A swipe leaving the visible image could omit its terminal UP.** Mapping for
   DOWN/MOVE rejects letterbox bars, while terminal UP clamps to the nearest
   image edge. The geometry is factored into `RemoteTouchCoordinates` and covered
   by pure-Kotlin tests.
5. **Consent could be persisted before acceptance.** The previous switch wrote
   the preference before opening the confirmation dialog, so choosing “Later”
   left the app permission enabled. The switch now reverts while the dialog is
   pending, and the preference is saved only in the affirmative callback.
6. **Move throttling state crossed gesture boundaries.** The sender now resets
   its move-send clock on DOWN and terminal UP/CANCEL.

## Tests run

- `python3 tests/android/android_build_config_test.py`: **41/41 passed**.
- `sh tests/android/run_adaptive_bitrate_test.sh`: both Kotlin test programs
  passed, including new cancellation and coordinate cases.
- `RemoteControlAccessibilityService.kt` compiled with `kotlinc` against
  lightweight Android API boundary stubs. This does not replace compilation
  against the real Android SDK.
- Individually passed native binaries: `protocol_test`, `security_test`,
  `link_test`, `secure_link_test` and `video_stream_test` (18,044 assertions).
- `scripts/noise_crosscheck.py`: **300/300** differential cases identical.
- `tests/e2e/pcap_audit_test.py`: **12/12** passed.
- `tests/jni/jni_suite.py`: passed sender and receiver JNI paths, authenticated
  reverse control delivery, rotation behaviour and quick native shutdown.
- `tests/sim/two_virtual_devices.py`: passed two distinct loopback endpoints,
  byte-identical transfers and rejection of wrong-code/replay/tamper/plaintext.
- `tests/e2e/real_h264_loopback.py`: passed three FFmpeg/libx264 sessions at
  320x180, 640x360 and 1280x720.

The full aggregate `./build.sh` exceeded the available execution budget. The
relevant constituent tests were run separately. `noise_kat` is a stdin-driven
known-answer test helper, not a standalone self-running test; the automated
Noise comparison used `noise_crosscheck.py` instead.

## Important limitations

- This is a source-development snapshot. No Android APK was built in this
  workspace because Android SDK/NDK and Gradle are unavailable.
- No new physical two-phone test was possible. Host JVM JNI, loopback UDP and
  virtual endpoints do not prove MediaProjection, Android MediaCodec, Android
  Accessibility, Wi-Fi or actual device touch behaviour.
- No changes were made to system/media audio capture. The existing sound feature
  is limited to local connection/disconnection alert tones.
- A review and test on the actual target phones remains required before release.
