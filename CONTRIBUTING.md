# Contributing to B-Link

B-Link is an experimental project. Contributions should favor correctness,
small changes, reproducible tests, and accurate reporting over feature count.

## Before opening a pull request

1. Build and run the native suite with `./build.sh` on Linux.
2. For Android changes, run `gradle -p android :app:assembleDebug` with the
   documented JDK, SDK, NDK, CMake, and libsodium AAR prerequisites.
3. Add a focused regression test for each bug fix.
4. Do not describe host-JVM, loopback, emulated UDP, or synthetic data tests as
   physical-device or wireless validation.
5. Do not add fallback plaintext transport or bypass pairing/authentication.

## Pull request checklist

- [ ] The change is scoped and documented.
- [ ] Tests cover success and failure paths.
- [ ] Build/test results are reproducible.
- [ ] No secrets, screen captures, local build products, or generated AAR files
      are included.
- [ ] Remaining limitations are stated explicitly.
