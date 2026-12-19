# Real two-device test procedure

**The milestone "Real Two-Device Secure Connection" is DONE only when every row of the results file is PASS with evidence
from two physically separate devices on a router-less, internet-less wireless link.** Loopback and proxy results
(docs/testing/results.md) do not count toward that.

## 0. Requirements
- Two physically separate devices that can run POSIX C++ (Linux laptop/PC, or Android with Termux). Windows is not supported yet.
- One Wi-Fi link that does not use a router or the internet (section 2).
- This source tree on both devices (the tree hash printed by `scripts/device_report.sh` must be identical on both).

## 1. Build on each device (release build, no sanitizers)
Linux (libsodium runtime; add the -dev package or use the full .so path):
`g++ -std=c++17 -O2 -DBLP_PRODUCTION tools/blink.cpp -lsodium -o blink`
Android/Termux (untried): `pkg install clang libsodium` then
`clang++ -std=c++17 -O2 -DBLP_PRODUCTION tools/blink.cpp -lsodium -o blink`
Then on each device: `sh scripts/device_report.sh > report_<devicename>.txt`

## 2. Make the link (no router, no internet)
- **A. Phone hotspot:** on the Android phone turn OFF mobile data and Wi-Fi client, turn ON the hotspot. Join the other device.
- **B. Laptop hotspot:** `nmcli device wifi hotspot ifname <wlan> ssid blink-test password <8+ chars>` (needs AP-capable adapter). Join the phone; turn OFF the phone's mobile data (otherwise traffic may silently leave over mobile).
- **C. Wi-Fi Direct:** NOT implemented, not tested.
Prove isolation and record it: no Ethernet, no VPN, no other Wi-Fi; `ping -c1 8.8.8.8` must FAIL on both devices;
`ping -c3 <peer ip>` must work. Peer IPs are in the device report. Use port 47000 (allow UDP 47000 in any firewall).

## 3. Tests. Record the exact output of every command in the results file.
Make test data on the sender: `head -c 10000000 /dev/urandom > in.bin; sha256sum in.bin`

| # | Do | Expected |
|---|---|---|
| T1 pairing + encrypted transfer | R: `./blink receive 47000 out.bin` (prints the 20-hex code). S: `./blink send <R-ip> 47000 <code> in.bin`. Then `sha256sum out.bin` on R. | hashes equal; R log: `session 1 established ... closed by sender` |
| T2 wrong code | R: `./blink receive 47000 out.bin`. S: send with `00000000000000000000`, then with the real code but last digit changed, then the real code. | first two: `pairing failed`, R log shows no `established`; third succeeds, hashes equal |
| T3 wire is encrypted | During T1, on R (or a third machine on the same link) as root: `tcpdump -i <wifi-if> -n -w t3.pcap udp port 47000`. Then `python3 scripts/pcap_audit.py t3.pcap 47000 in.bin` | `RESULT: CLEAN`. If you cannot capture, mark NOT VERIFIED, not PASS |
| T4 replay / tamper / plaintext | R: `./blink receive 47000 out.bin`. S: `./blink send ... in.bin --replay-test` | hashes equal; R final line `rejected` >= 46 |
| T5 short outage | R: `receive 47000 out.bin`. S: `send ... in.bin --rate-kbps 2000` (about 40 s). Mid-transfer switch the sender's Wi-Fi off for 3 s, then on. Repeat with 8 s. | 3 s: completes, hashes equal, retries > 0. 8 s: expected (a hypothesis from the 5 x 1 s retry budget, NOT a measured result) `transfer failed`. Record what actually happens |
| T6 long outage + reconnect + key replacement | R: `BLINK_IDLE_SECONDS=10 ./blink receive 47000 out.bin`. S: `send ... in.bin --rate-kbps 2000`, kill it (Ctrl-C) mid-transfer. S: run `send` again, same code. | R log: `session 1 INTERRUPTED` or `REPLACED`, then `session 2 established`; final `handshakes=2 sessions=2`. `cmp -n $(wc -c < out.bin) in.bin out.bin` is silent (prefix); `out.bin.2` hash equals in.bin |
| T7 no unencrypted fallback | `echo '#include "core/transport/link.hpp"' \| g++ -std=c++17 -DBLP_PRODUCTION -I. -fsyntax-only -x c++ -` must ERROR. Plus T3 `OTHER 0` and T4 plaintext rejected. | all three hold |

Not coverable by this kit on real devices (loopback-only evidence exists): replay of session-1 traffic during session 2,
proof that session keys differ between sessions, Monocypher, official Noise vectors.

## 4. What a pass does NOT show
Nothing here tests video, Android capture, Wi-Fi Direct, many-minute stability, range, interference, or resistance
to an attacker who can jam/inject on the radio. Throughput numbers are for this stop-and-wait file tool, not for video.
