# Two virtual endpoint run — 2026-12-16

**Result: PASS for the loopback simulation only.** This is not a physical two-device or Wi-Fi test.

Endpoints:
- Receiver process: `127.0.0.3` (bound UDP socket)
- Sender process: `127.0.0.2` (bound UDP socket; fresh ephemeral source port per sender process)

Checks observed:
- Wrong 20-hex pairing code rejected; receiver did not create an output file.
- First encrypted transfer: 700,123 bytes; sender and receiver SHA-256 matched.
- Sender endpoint address `127.0.0.2` appeared as the receiver's authenticated peer.
- A replay/tamper/plaintext injection pass was included in the first transfer; receiver's rejection counter met the test threshold.
- A second independent sender process completed a fresh handshake and transferred 262,177 bytes; sender and receiver SHA-256 matched.
- Receiver exited successfully after exactly two successful handshakes and two sessions.

SHA-256 values:

| File | SHA-256 |
|---|---|
| First sender file | `d6baef100eda5b16645b1f0fca7342e975a59689148cf34c6c55c21e8a45b3aa` |
| First received file | `d6baef100eda5b16645b1f0fca7342e975a59689148cf34c6c55c21e8a45b3aa` |
| Second sender file | `815b0c42d356281887a43b598e937d3a5d92b081ca693a69c7ef59b97ebc2bdf` |
| Second received file | `815b0c42d356281887a43b598e937d3a5d92b081ca693a69c7ef59b97ebc2bdf` |

Reproduce with:

```sh
python3 tests/sim/two_virtual_devices.py
```

Limitations: both processes ran on one Linux host and used 127/8 loopback addresses. No separate kernel, Wi-Fi driver, radio, hotspot, Wi-Fi Direct, Android device, or independent hardware was involved.
