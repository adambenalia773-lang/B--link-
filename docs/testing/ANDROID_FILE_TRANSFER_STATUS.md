# Android file transfer status

The native desktop/Linux CLI already supports encrypted file transfer (`blink receive PORT OUTPUT` and `blink send IP PORT CODE INPUT`). The Android application does not yet expose that workflow. Reusing the CLI's packet behavior inside Android requires a dedicated packet type and JNI sender/receiver APIs; it must not overload video access-unit or audio packet types. The planned Android implementation must include:

- SAF `ACTION_OPEN_DOCUMENT` sender selection and `ACTION_CREATE_DOCUMENT` receiver destination.
- Explicit user-visible consent on both devices.
- Bounded chunks (well below UDP payload limits after encryption), transfer IDs, file size/name validation, SHA-256 verification, per-chunk ACK/retry and resume checkpoints.
- Strict session/peer binding, sequence/replay protection, cancellation and cleanup of partial files.
- No automatic execution or opening of received files.

Until these items are implemented and tested on two Android devices, Android-to-Android file transfer must be described as unavailable in the app.
