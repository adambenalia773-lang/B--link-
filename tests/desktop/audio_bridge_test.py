#!/usr/bin/env python3
"""Pure tests for the native-to-local AAC playback bridge."""
from pathlib import Path
import struct
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "desktop"))
from audio_bridge import MAGIC, _HEADER, make_adts_frame, parse_audio_datagram, validate_audio_specific_config

rate, channels, frame_id, pts = 48000, 2, 2, 21333
payload = b"\x21\x10\x56\xe5\x00"
wire = _HEADER.pack(MAGIC, 1, rate, channels, frame_id, pts, len(payload)) + payload
packet = parse_audio_datagram(wire)
assert (packet.kind, packet.sample_rate, packet.channels, packet.frame, packet.pts_us) == (1, rate, channels, frame_id, pts)
assert packet.payload == payload

# AAC-LC 48 kHz stereo AudioSpecificConfig: object type 2, frequency index 3, 2 channels.
config = bytes((0x11, 0x90))
assert validate_audio_specific_config(config, rate, channels)
assert not validate_audio_specific_config(config, 44100, channels)

adts = make_adts_frame(payload, rate, channels)
assert len(adts) == len(payload) + 7
assert adts[:2] == b"\xff\xf1"
frame_length = ((adts[3] & 3) << 11) | (adts[4] << 3) | (adts[5] >> 5)
assert frame_length == len(adts)

for bad in (wire[:-1], wire + b"x", b"NOPE" + wire[4:]):
    try:
        parse_audio_datagram(bad)
    except ValueError:
        pass
    else:
        raise AssertionError("invalid audio datagram was accepted")

print("DESKTOP_AAC_BRIDGE: PASS (BLA1 framing, AAC-LC config, ADTS header, malformed packet rejection)")
