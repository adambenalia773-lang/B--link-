#!/bin/sh
# Build the official libsodium Android AAR with the installed Android NDK.
set -eu

: "${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME to the Android NDK directory}"
[ -x "$ANDROID_NDK_HOME/ndk-build" ] || [ -f "$ANDROID_NDK_HOME/ndk-build" ] || {
  echo "ANDROID_NDK_HOME does not point to a valid Android NDK" >&2
  exit 1
}
command -v curl >/dev/null 2>&1 || { echo "curl is required" >&2; exit 1; }
command -v tar >/dev/null 2>&1 || { echo "tar is required" >&2; exit 1; }
command -v minisign >/dev/null 2>&1 || { echo "minisign is required to verify the official source archive" >&2; exit 1; }

ANDROID_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
WORK=$(mktemp -d "blink-libsodium-android.XXXXXX")
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT HUP INT TERM

LIBSODIUM_VERSION=1.0.22
ARCHIVE_NAME="libsodium-$LIBSODIUM_VERSION-stable.tar.gz"
BASE_URL="https://download.libsodium.org/libsodium/releases"
ARCHIVE="$WORK/$ARCHIVE_NAME"
SIGNATURE="$ARCHIVE.minisig"
MINISIGN_PUBLIC_KEY='RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3'
echo "Downloading libsodium $LIBSODIUM_VERSION source distribution and signature..."
curl -fL --retry 3 --retry-delay 2 "$BASE_URL/$ARCHIVE_NAME" -o "$ARCHIVE"
curl -fL --retry 3 --retry-delay 2 "$BASE_URL/$ARCHIVE_NAME.minisig" -o "$SIGNATURE"
minisign -Vm "$ARCHIVE" -x "$SIGNATURE" -P "$MINISIGN_PUBLIC_KEY"

tar -xzf "$ARCHIVE" -C "$WORK"
SOURCE=$(find "$WORK" -mindepth 1 -maxdepth 1 -type d -name 'libsodium-*' | head -n 1)
[ -n "$SOURCE" ] || { echo "Could not find unpacked libsodium source" >&2; exit 1; }
[ -x "$SOURCE/dist-build/android-aar.sh" ] || {
  echo "The source archive does not contain dist-build/android-aar.sh" >&2
  exit 1
}

(
  cd "$SOURCE"
  ANDROID_NDK_HOME="$ANDROID_NDK_HOME" ./dist-build/android-aar.sh
)

AAR=$(find "$SOURCE" -maxdepth 2 -type f -name 'libsodium-[0-9]*.aar' \
  ! -name '*-static-*' ! -name '*-minimal*' | sort | head -n 1)
[ -n "$AAR" ] || {
  echo "Could not locate the full shared libsodium AAR produced by android-aar.sh" >&2
  exit 1
}
mkdir -p "$ANDROID_DIR/app/libs"
cp "$AAR" "$ANDROID_DIR/app/libs/"
echo "Installed $(basename "$AAR") into android/app/libs/"
echo "Next: gradle -p android :app:assembleDebug"
