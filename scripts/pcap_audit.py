#!/usr/bin/env python3
"""Audit a classic tcpdump pcap capture for plaintext B-Link UDP traffic.

Every UDP payload on the selected port must be a BLP Noise handshake datagram
or an encrypted ``BS`` record. The optional sent files are sampled for plaintext
windows. pcapng is intentionally rejected; convert it first with
``editcap -F pcap in.pcapng out.pcap``.

Usage: pcap_audit.py run.pcap <udp-port> [file-that-was-sent ...]
"""
from __future__ import annotations

import random
import struct
import sys
from pathlib import Path

MAX_CAPTURE_PACKET = 16 * 1024 * 1024
PLAINTEXT_SAMPLE_COUNT = 500
PLAINTEXT_WINDOW_SIZE = 32


def datagrams(path: str | Path, port: int) -> list[bytes]:
    """Extract UDP payloads touching *port* from a classic pcap capture."""
    data = Path(path).read_bytes()
    if data[:4] == b"\x0a\x0d\x0d\x0a":
        raise ValueError("pcapng file: convert first (editcap -F pcap in.pcapng out.pcap) or capture with tcpdump -w")

    magic = data[:4]
    if magic in (b"\xd4\xc3\xb2\xa1", b"\x4d\x3c\xb2\xa1"):
        endian = "<"
    elif magic in (b"\xa1\xb2\xc3\xd4", b"\xa1\xb2\x3c\x4d"):
        endian = ">"
    else:
        raise ValueError("not a pcap file")
    if len(data) < 24:
        raise ValueError("truncated pcap global header")

    link_type = struct.unpack(endian + "I", data[20:24])[0] & 0x0FFFFFFF
    if link_type not in (1, 101, 113):
        raise ValueError(
            "unsupported link type %d (need Ethernet, raw IP or Linux cooked; "
            "802.11 monitor-mode captures are not supported)" % link_type
        )

    offset = 24
    output: list[bytes] = []
    while offset < len(data):
        if len(data) - offset < 16:
            raise ValueError("truncated pcap packet record header")
        caplen = struct.unpack(endian + "I", data[offset + 8:offset + 12])[0]
        offset += 16
        if caplen > MAX_CAPTURE_PACKET:
            raise ValueError("pcap packet exceeds the %d-byte safety limit" % MAX_CAPTURE_PACKET)
        if caplen > len(data) - offset:
            raise ValueError("truncated pcap packet data")
        packet = data[offset:offset + caplen]
        offset += caplen

        if link_type == 1:  # Ethernet, including 802.1Q VLAN tags.
            if len(packet) < 14:
                continue
            ethertype, ip_offset = struct.unpack(">H", packet[12:14])[0], 14
            while ethertype == 0x8100 and len(packet) >= ip_offset + 4:
                ethertype, ip_offset = struct.unpack(">H", packet[ip_offset + 2:ip_offset + 4])[0], ip_offset + 4
            if ethertype != 0x0800:
                continue
        elif link_type == 113:  # Linux cooked capture v1.
            if len(packet) < 16 or struct.unpack(">H", packet[14:16])[0] != 0x0800:
                continue
            ip_offset = 16
        else:  # Raw IPv4.
            ip_offset = 0

        if len(packet) < ip_offset + 20 or packet[ip_offset] >> 4 != 4 or packet[ip_offset + 9] != 17:
            continue
        ip_header_len = (packet[ip_offset] & 0x0F) * 4
        fragment_offset = struct.unpack(">H", packet[ip_offset + 6:ip_offset + 8])[0] & 0x1FFF
        if fragment_offset or ip_header_len < 20 or len(packet) < ip_offset + ip_header_len + 8:
            continue
        source_port, destination_port, udp_length = struct.unpack(
            ">HHH", packet[ip_offset + ip_header_len:ip_offset + ip_header_len + 6]
        )
        if udp_length < 8:
            continue
        if port in (source_port, destination_port):
            udp_start = ip_offset + ip_header_len
            udp_end = min(len(packet), udp_start + udp_length)
            output.append(packet[udp_start + 8:udp_end])
    return output


def audit_capture(
    capture_path: str | Path,
    port: int,
    sent_files: list[str | Path] | tuple[str | Path, ...] = (),
) -> dict[str, object]:
    """Return structured audit results; shared by CLI and deterministic tests."""
    packets = datagrams(capture_path, port)
    kinds = {"encrypted records (BS)": 0, "handshake (Hello/Accept)": 0, "OTHER": 0}
    for payload in packets:
        if payload[:2] == b"BS":
            kinds["encrypted records (BS)"] += 1
        elif len(payload) > 3 and payload[:2] == b"BL" and payload[3] in (3, 4):
            kinds["handshake (Hello/Accept)"] += 1
        else:
            kinds["OTHER"] += 1

    leaks = 0
    rng = random.Random(1)
    for sent_file in sent_files:
        sent_data = Path(sent_file).read_bytes()
        if len(sent_data) < 64:
            continue
        samples = (
            sent_data[offset:offset + PLAINTEXT_WINDOW_SIZE]
            for offset in (rng.randrange(0, len(sent_data) - PLAINTEXT_WINDOW_SIZE)
                           for _ in range(PLAINTEXT_SAMPLE_COUNT))
        )
        leaks += sum(1 for sample in samples if any(sample in payload for payload in packets))

    clean = len(packets) > 0 and kinds["OTHER"] == 0 and leaks == 0
    return {"datagrams": len(packets), "kinds": kinds, "leaks": leaks, "clean": clean}


def main() -> int:
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    try:
        result = audit_capture(sys.argv[1], int(sys.argv[2]), sys.argv[3:])
    except (OSError, ValueError) as error:
        print(str(error), file=sys.stderr)
        return 2
    print("datagrams on UDP port %s: %d" % (sys.argv[2], result["datagrams"]))
    for kind, count in result["kinds"].items():
        print("  %-26s %d" % (kind, count))
    print("  plaintext windows of the sent file(s) found on the wire: %d" % result["leaks"])
    print("RESULT:", "CLEAN" if result["clean"] else "NOT CLEAN (or empty capture)")
    return 0 if result["clean"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
