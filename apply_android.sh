#!/usr/bin/env bash
# Run from the project root, AFTER:
#   flutter create . --platforms=android,windows --project-name blink --org com.blink
set -euo pipefail
APP=android/app/src/main
[ -d "$APP" ] || { echo "Run flutter create first (see README)"; exit 1; }
KT="$APP/kotlin/com/blink/blink"
mkdir -p "$KT" "$APP/res/xml" "$APP/res/values"
rm -f "$KT/MainActivity.kt"
cp android_overlay/kotlin/*.kt "$KT/"
cp android_overlay/res/xml/*.xml "$APP/res/xml/"
cp android_overlay/res/values/*.xml "$APP/res/values/"
cp android_overlay/AndroidManifest.xml "$APP/AndroidManifest.xml"
# minSdk 29 (audio capture + Wi-Fi low-latency lock need Android 10)
for f in android/app/build.gradle android/app/build.gradle.kts; do
  [ -f "$f" ] && sed -i 's/flutter\.minSdkVersion/29/; s/minSdkVersion [0-9]*/minSdkVersion 29/; s/minSdk = [0-9]*/minSdk = 29/' "$f"
done
echo "Android overlay applied. Package expected: com.blink.blink"
grep -n "minSdk" android/app/build.gradle* || true
