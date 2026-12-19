#!/usr/bin/env python3
"""Test the pcap parser/auditor directly on synthetic captures, never real traffic."""
import random
import struct
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from pcap_audit import MAX_CAPTURE_PACKET, audit_capture, datagrams  # noqa: E402

rng = random.Random(4)
fails = 0


def check(condition, label):
    global fails
    print(("ok   " if condition else "FAIL ") + label, flush=True)
    if not condition:
        fails += 1


def frame(payload, link, sport=40000, dport=47000, ip_proto=17):
    udp = struct.pack(">HHHH", sport, dport, 8 + len(payload), 0) + payload
    ip = struct.pack(
        ">BBHHHBBH4s4s", 0x45, 0, 20 + len(udp), 1, 0, 64, ip_proto, 0,
        bytes([192, 168, 43, 2]), bytes([192, 168, 43, 1])
    ) + udp
    return (b"\x00" * 12 + b"\x08\x00" + ip) if link == 1 else (b"\x00" * 14 + b"\x08\x00" + ip)


def write_pcap(path, packets, link, big=False):
    endian = ">" if big else "<"
    with path.open("wb") as stream:
        stream.write(struct.pack(endian + "IHHiIII", 0xA1B2C3D4, 2, 4, 0, 0, 65535, link))
        for index, packet in enumerate(packets):
            stream.write(struct.pack(endian + "IIII", index, 0, len(packet), len(packet)) + packet)


def main():
    global fails
    with tempfile.TemporaryDirectory(prefix="blink-pcap-tests-") as temp_dir:
        temp = Path(temp_dir)
        sent_file = temp / "sent.bin"
        secret = bytes(rng.getrandbits(8) for _ in range(50_000))
        sent_file.write_bytes(secret)
        hello = struct.pack(">HBB", 0x424C, 1, 3) + b"\0" * 80
        encrypted = [b"BS" + bytes(rng.getrandbits(8) for _ in range(1100)) for _ in range(20)]
        capture = temp / "capture.pcap"

        for link, name in ((1, "Ethernet"), (113, "Linux cooked")):
            for big_endian in (False, True):
                write_pcap(capture, [frame(payload, link) for payload in [hello] + encrypted], link, big_endian)
                result = audit_capture(capture, 47000, [sent_file])
                label = name + (" (big-endian pcap)" if big_endian else "")
                check(result["clean"] and result["kinds"]["OTHER"] == 0, label + ": clean capture accepted")

            write_pcap(capture, [frame(payload, link) for payload in [hello] + encrypted + [secret[1000:2200]]], link)
            result = audit_capture(capture, 47000, [sent_file])
            check(not result["clean"] and result["leaks"] > 0, name + ": plaintext slice is flagged")

            write_pcap(capture, [frame(payload, link) for payload in [hello] + encrypted + [b"hello world"]], link)
            result = audit_capture(capture, 47000, [sent_file])
            check(not result["clean"] and result["kinds"]["OTHER"] == 1,
                  name + ": a non-BLP datagram is flagged")

        write_pcap(capture, [frame(b"BS" + b"x" * 40, 1, dport=9999, sport=9998)], 1)
        result = audit_capture(capture, 47000)
        check(not result["clean"] and result["datagrams"] == 0,
              "capture with no traffic on the port is NOT reported clean")

        capture.write_bytes(b"\x0a\x0d\x0d\x0a" + b"\0" * 40)
        try:
            datagrams(capture, 47000)
            pcapng_refused = False
        except ValueError as error:
            pcapng_refused = "pcapng" in str(error)
        check(pcapng_refused, "pcapng input refused with an explanation")

        # Truncated packet headers and oversized packet lengths fail closed.
        write_pcap(capture, [], 1)
        with capture.open("ab") as stream:
            stream.write(b"\x00")
        try:
            datagrams(capture, 47000)
            truncated_refused = False
        except ValueError as error:
            truncated_refused = "truncated" in str(error)
        check(truncated_refused, "truncated pcap input refused without hanging")

        write_pcap(capture, [], 1)
        with capture.open("ab") as stream:
            stream.write(struct.pack("<IIII", 0, 0, MAX_CAPTURE_PACKET + 1, MAX_CAPTURE_PACKET + 1))
        try:
            datagrams(capture, 47000)
            oversized_refused = False
        except ValueError as error:
            oversized_refused = "safety limit" in str(error)
        check(oversized_refused, "oversized pcap packet refused before allocation")

    print(f"PCAP_AUDIT_TESTS: {12 - fails}/12 passed")
    return 1 if fails else 0


if __name__ == "__main__":
    raise SystemExit(main())
