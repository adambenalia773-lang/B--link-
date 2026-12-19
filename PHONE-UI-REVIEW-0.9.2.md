# B-Link Nova 0.9.2 — Android phone UI review

Date: 2026-12-20
Reviewed source: `B-Link-v0.9.1-PC-Lab-Enhanced.zip`
Updated Android package metadata: `0.9.2-phone-ui-dev`, versionCode `20`.

## Scope

Reviewed the Android sender home screen (`MainActivity.kt`), receiver screen (`ReceiverActivity.kt`), shared UI helpers (`UiKit.kt`), QR payload/bitmap implementation (`PairingQrCodec.kt`), manifest orientation/RTL declarations, Android build metadata and the existing static UI contracts.

## Confirmed UI findings

1. The receiver's scroll panel was restricted to 38% of the screen while the pairing QR card appeared after the local-network card. The QR image occupied 208dp. On common phone viewports, this put the QR below the initial visible part of the panel; the user needed to scroll the small panel to find it.
2. If no private LAN IPv4 address was available, the QR image was cleared but the image view retained a white background. The user could see a blank white square without an explanation.
3. If encoding the QR payload or bitmap failed after a previous QR had been shown, the old image was not consistently cleared. This could leave a stale QR visible after network or pairing changes.
4. The receiver reserved the remaining screen area for a black preview before any video existed. This wasted space on the screen whose main purpose at that stage is to show pairing information.

## Changes applied

- Moved the pairing card above network details.
- Made the pairing page occupy the available phone display until video configuration is received. The blank preview, preview label and footer are hidden before a stream exists.
- On the first incoming video configuration, the app switches to its immersive viewer. If the user exits full-screen during an active stream, it restores a compact settings/preview split. On disconnect, the pairing screen expands again.
- Made QR size responsive: 156–184dp for normal portrait-sized viewports and 136–156dp for compact/landscape viewports.
- Added an Arabic QR status placeholder. Missing LAN IPv4, invalid payload, QR bitmap failure and receiver startup failure now clear the QR image and explain the cause rather than showing an empty white square or an old code.
- Recalculate QR and receiver layout dimensions on orientation changes. The existing manifest already declares the relevant configuration changes.
- Increased the full-screen menu button to a 48dp touch target.
- Bumped Android `versionCode` from 19 to 20 and `versionName` from `0.9.1-ui-dev` to `0.9.2-phone-ui-dev`.
- Updated Android UI tests, project documentation and the Termux source-publishing script to match the new source archive layout/name.

## Validation performed

| Check | Result |
|---|---:|
| Android UI static contracts | 46/46 passed |
| Android build configuration static checks | 112/112 passed |
| QR codec stub round-trip and rejection test | PASS |
| `pytest -q` | 2 passed |
| Kotlin parser scan of `ReceiverActivity.kt` | No syntax diagnostics |

The QR codec test uses local Android/ZXing stubs; it checks URL parsing, field uniqueness, version, expiry, RFC1918 validation and the bitmap call path. It does **not** replace a camera scan of an actual Android-rendered QR image.

## Not validated in this environment

- Android SDK, `android.jar`, Gradle and ADB were not present. A full Android Kotlin/Gradle compile was not possible.
- No new APK was built, installed or launched on a physical phone or Android emulator.
- No real screenshot was captured from Android Views. The visual behaviour is reasoned from the source and guarded by static contracts; the final UI still needs a phone/emulator screenshot check.
- Network pairing, MediaProjection, MediaCodec and real Wi-Fi behaviour were not retested as part of this UI-only pass.

## Build on a machine with Android prerequisites

Open the `android/` project in Android Studio with JDK 17, Android SDK Platform 35, NDK `27.2.12479018` and CMake 3.22.1. Build the libsodium AAR using `android/scripts/build-libsodium-aar.sh` as documented in `android/README.md`, then build `:app:assembleDebug`. The expected package metadata is `0.9.2-phone-ui-dev` / versionCode `20`.
