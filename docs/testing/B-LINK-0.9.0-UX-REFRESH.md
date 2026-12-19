# B-Link Nova 0.9.0-dev — UI, brand and interaction refresh

## Product identity and compatibility

The display name is **B-Link Nova**. `org.blink.app`, the `blink://pair` URI scheme, the `_blink._udp.` discovery type, native BLP packet IDs and the existing Noise pairing format remain unchanged. These stable identifiers are intentionally retained to avoid breaking existing peers.

## UX changes

- Android launcher icons and in-app sender/receiver headers use a shared generated mark.
- Android home gives the send/receive tasks priority, adds a quick-start guide and clarifies advanced controls.
- Desktop pages now use bounded scrollable content regions, quick actions for common tasks and collapsed diagnostics by default.
- Desktop app branding and viewer title use B-Link Nova.
- Added Arabic glyph shaping and bidi ordering for Tk labels, dialogs, device list rows and diagnostic logs; run scripts install `arabic-reshaper` and `python-bidi`.
- Preserved the legacy desktop mDNS instance-name prefix `B-Link-PC-` after the visual rename because the Android device classifier uses it.

## Validation performed

- Python syntax compilation of `desktop/app.py` and desktop test scripts.
- Android static configuration/source-contract checks.
- Desktop UI source regression checks for page wiring, product identity, logo resources, discovery compatibility and Arabic adapter behavior (stubbed module adapter test).
- Tk UI launch/layout smoke test under Xvfb; the local environment could not download the real Arabic shaping wheels, so final glyph rendering still needs a run with `desktop/requirements.txt` installed.
- Existing protocol, input, viewer-session and media-command tests are re-run separately as available.

## Validation boundaries

This change does not claim a full Android Gradle build, signed release APK, Windows/macOS packaging, physical Android testing, or a formal accessibility audit. Tkinter rendering depends on the target OS theme/font availability; screen sizes and RTL rendering still require manual visual review on actual desktop and phone devices.
