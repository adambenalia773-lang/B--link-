#!/bin/sh
# Needs a JDK and kotlinc in PATH. Tests InputAccessibilityService without a phone.
set -e
cd "$(dirname "$0")"; out=$(mktemp -d)
javac -d "$out" $(find stubs -name '*.java')
kotlinc -cp "$out" ../../android_overlay/kotlin/InputAccessibilityService.kt TouchTest.kt -include-runtime -d "$out/t.jar"
java -cp "$out/t.jar:$out" TouchTestKt
