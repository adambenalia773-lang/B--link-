#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
command -v kotlinc >/dev/null 2>&1 || { echo "SKIP adaptive bitrate Kotlin test: kotlinc not installed"; exit 0; }
WORK=$(mktemp -d "blink-adaptive-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT HUP INT TERM
kotlinc \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/AdaptiveBitrateController.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/VideoRecoveryGate.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/VideoQualityProfile.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/RemoteTouchProtocol.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/RemoteTouchCoordinates.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/AudioStreamProfile.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/AudioFrameFreshnessGate.kt" \
  "$ROOT/android/app/src/main/java/org/blink/app/capture/PcmAudioEnhancer.kt" \
  "$ROOT/tests/android/AdaptiveBitrateControllerTest.kt" \
  "$ROOT/tests/android/VideoAndRemoteTouchTest.kt" \
  "$ROOT/tests/android/AudioStreamProfileTest.kt" \
  "$ROOT/tests/android/AudioFrameFreshnessGateTest.kt" \
  "$ROOT/tests/android/PcmAudioEnhancerTest.kt" \
  -include-runtime -d "$WORK/android-core-test.jar"
java -cp "$WORK/android-core-test.jar" org.blink.app.capture.AdaptiveBitrateControllerTestKt
java -cp "$WORK/android-core-test.jar" org.blink.app.capture.VideoAndRemoteTouchTestKt
java -cp "$WORK/android-core-test.jar" org.blink.app.capture.AudioStreamProfileTestKt
java -cp "$WORK/android-core-test.jar" org.blink.app.capture.AudioFrameFreshnessGateTestKt
java -cp "$WORK/android-core-test.jar" org.blink.app.capture.PcmAudioEnhancerTestKt
