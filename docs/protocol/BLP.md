# BLP v1 (draft)

One UDP datagram contains a 40-byte big-endian BLP header plus up to 1200 bytes
of plaintext payload. Production data packets are carried inside authenticated
Noise-session records; the header CRC is only an accidental-corruption check,
not a security mechanism.

| Offset | Size | Field |
|---|---:|---|
| 0 | 2 | magic `0x424C` |
| 2 | 1 | version = 1 |
| 3 | 1 | type: 1 Probe, 2 Announce, 3 Hello, 4 Accept, 5 Video, 6 Ack, 7 Bye, 8 Control, 9 Audio, 10 Ping, 11 Pong |
| 4 | 4 | session ID |
| 8 | 4 | sequence number |
| 12 | 4 | frame ID |
| 16 | 2 | fragment index |
| 18 | 2 | fragment count |
| 20 | 8 | presentation timestamp, microseconds |
| 28 | 1 | codec |
| 29 | 1 | flags |
| 30 | 2 | width |
| 32 | 2 | height |
| 34 | 2 | payload length |
| 36 | 4 | CRC-32 of packet with this field zeroed |

Announce payload: `id\nname\nos\ncodecs`.
Maximum encoded access unit: 4 MiB. Maximum incomplete access units retained:
four. Old or dependent pictures can be dropped. Video is not retransmitted.

## Security and pairing

- Pairing code: 80 random bits (20 hexadecimal digits) shown by the receiver;
  typed input tolerates case, spaces and dashes. PSK is the first 32 bytes of
  BLAKE2b over `blp-pair` + normalized code.
- Handshake: `Noise_NNpsk0_25519_ChaChaPoly_BLAKE2b`, prologue `BLP1`. Message 1
  is carried in Hello and message 2 in Accept. The initiator's first encrypted
  record confirms possession of the code; the receiver activates the candidate
  session only after it authenticates a record.
- Pairing code expires after 10 minutes by default. Hello attempts are limited
  to 8 per source IPv4 address per 60 seconds, with a 30-second cooldown after
  exceeding the limit, and 64 globally per 60 seconds. These values are
  configurable via `PairingPolicy`.
- `Responder::rotateCode()` replaces the current pairing PSK, clears pending
  handshakes and replayed-ephemeral history, and resets rate-limit state.
  Existing active sessions remain open. When rotating an active sender's code,
  the immediately previous PSK may be retained for a ten-minute reconnect grace
  window; it is wiped immediately after an authenticated update acknowledgement
  or when the grace expires. Rotations without an active peer do not retain the
  previous code.
- Reconnect requires a fresh handshake. Candidate and active sessions are bound
  to the source IPv4 address and UDP port that completed the handshake. A new
  endpoint must reconnect; seamless address migration/path validation is not
  implemented.
- Secure record: ASCII `BS`, 8-byte counter, then AEAD ciphertext. The header
  and counter prefix are authenticated. A 1024-record replay window rejects
  replays. Plaintext fallback is not available in production builds.
- Type 7 Bye is authenticated termination; session keys are wiped on close.
- Discovery Probe/Announce is still unauthenticated. The 80-bit pairing code is
  the only shared secret; there are no stored device identities/trusted-device
  keys and no independent security audit.

## H.264 access units

- Codec value `1` means H.264/AVC. Video flag bit 0 marks a keyframe; bit 1
  marks codec-specific data (normally SPS/PPS).
- Sender plaintext fragments are at most 1100 bytes. With the 40-byte BLP
  header, 10-byte secure-record prefix and 16-byte AEAD tag, each UDP payload
  is 1166 bytes, below the 1232-byte IPv6 UDP payload budget.
- All fragments of one access unit carry the same frame ID, codec, flags,
  dimensions and presentation timestamp. `frag` and `frags` identify pieces.
- Every fragment is a separate authenticated record. The 32-bit `seq` field
  is a monotonically increasing, per-session packet sequence number; it is
  unique for every fragment sent in that session, including file-transfer
  retries. The `frame` field identifies the H.264 access unit, while `frag` /
  `frags` identify each piece within that access unit. The AEAD record counter
  is a separate replay-protection value.
- Reassembly is bounded to four incomplete access units and 4 MiB per access unit.
- Video is best-effort UDP and is not retransmitted. If a frame-ID gap is
  detected, dependent delta pictures are discarded until a keyframe arrives.
  The Android sender configures a two-second I-frame interval; remote keyframe
  request feedback is not implemented.
- `blink video-receive` writes received codec configuration and pictures to an
  elementary H.264 file. It does not decode or display the stream. The companion
  `blink video-send` command accepts Annex-B H.264 containing SPS/PPS and access
  units, packetizes it, and sends it over a new authenticated Noise/BLP session.

## Remaining protocol work

Audio packets, congestion/bitrate adaptation, receiver feedback, authenticated
capability exchange, Wi-Fi Direct negotiation, discovery authentication,
official Noise test vectors and independent security review remain outstanding.


## QR pairing, LAN discovery and authenticated liveness (0.6.0)

Android QR payloads use `blink://pair` version 1 with exactly five query fields:
`v`, `host`, `port`, `code`, and `exp`. The endpoint must be RFC1918 IPv4, the port must be valid, the pairing code is 20 hexadecimal characters, and the expiry is limited to the short ten-minute pairing window (with a modest clock-skew tolerance). QR codes are scanned locally by the sender and are not persisted.

Android NSD/mDNS advertises `_blink._udp.` with a device/service name and UDP endpoint only. No pairing code, PSK, session key or other secret is included in service metadata. Discovery is informational; it does not authenticate a peer.

`Ping` (type 10) and `Pong` (type 11) are valid BLP packet types and are sent only as authenticated encrypted session records. The sender probes every two seconds; the receiver echoes the opaque probe payload. A reconnect-capable sender waits for a negotiated heartbeat before applying timeout recovery so older peers without heartbeat support are not repeatedly disconnected. After eight seconds without a Pong, a supported peer retries a fresh Noise handshake with exponential backoff capped at 12 seconds. After reconnect, cached AVC/AAC codec configuration is resent.

When rotating the pairing code, the receiver sends a `Control` payload with prefix `BLR1` followed by the new 20-character code over the existing authenticated session. The sender replaces its reconnect credential and replies with the four-byte `BLA1` acknowledgement, also inside the encrypted session. The receiver retries the update until acknowledged. During the bounded ten-minute recovery grace, the immediately previous PSK can establish a reconnect; once the new credential is acknowledged, the previous PSK is wiped. These codes must never be placed in NSD attributes, service names, logs, or plaintext network messages. Restarting the receiver loses the old active session; a fresh QR scan is required.
