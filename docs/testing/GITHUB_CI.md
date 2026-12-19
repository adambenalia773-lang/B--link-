# GitHub CI

B-Link ships two GitHub Actions workflows:

- `Native security and transport tests` runs on pushes, pull requests, and
  manual dispatch. It installs libsodium, FFmpeg, Python cryptography, and a
  host JDK, then runs `./build.sh`. Host-JVM JNI checks are not Android runtime
  checks; the test output states that distinction.
- `Build B-Link Android APK` runs for changes under `android/` or `core/`, and
  can also be started manually from the Actions tab. It verifies and builds the
  official libsodium Android source AAR, assembles a debug APK, and uploads the
  APK as a short-lived workflow artifact.

## First push

1. Create an empty GitHub repository named `B-Link` (do not initialize it with
   a README, license, or gitignore because this source tree already contains
   those project files).
2. To preserve the prepared local commit and `v0.4.2-dev` tag, clone the Git
   bundle delivered with this development snapshot:

   ```sh
   git clone --branch main /path/to/B-Link-v0.4.2-dev.bundle B-Link
   cd B-Link
   gh auth login
   gh auth setup-git
   git remote set-url origin https://github.com/OWNER/B-Link.git
   git push -u origin main --tags
   ```

   Alternatively, extract `B-Link-v0.4.2-github-ready.zip`, initialize Git,
   commit the files, and push the `main` branch.
3. Open the repository's **Actions** tab. Confirm that native CI completes.
   The Android workflow also runs for commits touching Android or core files. The workflow uses AGP 8.6.1, Kotlin Gradle Plugin 2.1.20 and Gradle 8.7; the selected Kotlin plugin supports this AGP/Gradle combination.
4. Download `B-Link-debug-apk` from a successful Android workflow run. The APK
   is a debug build, not a Play Store release and not yet device-certified.

Never add a GitHub token to source files, chat messages, workflow YAML, or the
repository. Use GitHub's own login / credential flow.


For a phone-only workflow, see [`PUBLISH_FROM_ANDROID_TERMUX.md`](PUBLISH_FROM_ANDROID_TERMUX.md). It imports the supplied Git bundle with Termux and pushes the complete branch and development tag without requiring a desktop computer.


## v0.4.1 pairing-rotation regression

The native CI suite now exercises pairing-code rotation at both the C++ state
machine and host-JVM JNI boundary. It verifies that rotating the one-time code
does not interrupt the current authenticated stream, that the old code cannot
open a fresh session, and that the new code can. The Kotlin wrapper uses an
atomic native handle and serializes close against rotation. The Android receiver
UI exposes Copy code and Generate new code actions and automatically renews
the code at its ten-minute lifetime. These tests still run on Linux/JVM loopback,
not on an Android device or a real wireless link.


### v0.4.1 decoder buffer-ownership regression

The Android receiver now copies codec configuration before posting to its
decoder HandlerThread, avoiding clearing SPS/PPS before the decoder consumes
them. The sender queue uses wipeable tasks and erases queued frame/configuration
buffers on send or discard. Host Kotlin type-checking was performed with minimal
Android API stubs; this is not the Android SDK/Gradle build and does not replace
device validation.


## v0.4.2 Android shutdown and build configuration checks

The capture service now signals MediaCodec EOS on the codec callback looper. The
encrypted sender serializes connect, send, and native close on a single worker;
a late connection result is closed rather than published after shutdown. The
static check `tests/android/android_build_config_test.py` runs from `build.sh`
and validates build pins, required MediaProjection manifest declarations, the
libsodium Prefab link, signed-source verification, and APK artifact workflow.
This is a configuration audit only; it does not compile Kotlin/C++ for Android
or produce an APK.


## فحوص الواجهة في Android CI (0.9.1)

- مهمة `static-checks` تعمل قبل البناء: `android_build_config_test.py` و`ui_quality_test.py`.
- عند فشل Gradle يُكتب ملخص الأخطاء في Summary للتشغيل.
- `lintDebug` يعمل بشكل استعلامي ويُرفع تقريره كـ artifact باسم `B-Link-lint-report`.
