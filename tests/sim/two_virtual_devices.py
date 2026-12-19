#!/usr/bin/env python3
"""Run two independent B-Link processes with distinct loopback IP identities.

This is a two-endpoint OS UDP simulation, NOT two physical devices or a radio test.
Receiver: 127.0.0.3; sender: 127.0.0.2. The Linux kernel routes real UDP datagrams
between separate processes. It exercises source-address pinning and reconnect.
"""
from __future__ import annotations
import hashlib
import os
import pathlib
import random
import re
import socket
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
BLINK = pathlib.Path(os.environ.get("BLINK_BIN", str(ROOT / "build" / "blink")))
RX_IP = "127.0.0.3"
TX_IP = "127.0.0.2"


def check(ok: bool, label: str) -> None:
    print(("PASS " if ok else "FAIL ") + label, flush=True)
    if not ok:
        raise SystemExit(1)


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind((RX_IP, 0))
        return int(s.getsockname()[1])


def sha256(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def make_data(path: pathlib.Path, size: int, seed: int) -> None:
    rng = random.Random(seed)
    with path.open("wb") as f:
        left = size
        while left:
            n = min(left, 65536)
            f.write(rng.randbytes(n))
            left -= n


def main() -> int:
    if not BLINK.exists():
        print("build/blink missing; run ./build.sh first", file=sys.stderr)
        return 2
    with tempfile.TemporaryDirectory(prefix="blink_two_virtual_devices_") as td:
        wd = pathlib.Path(td)
        port = free_port()
        out = wd / "received.bin"
        in1, in2 = wd / "sender1.bin", wd / "sender2.bin"
        make_data(in1, 700_123, 108)
        make_data(in2, 262_177, 209)
        rx_log = (wd / "receiver.log").open("w+")
        env = os.environ.copy()
        env["BLINK_IDLE_SECONDS"] = "15"
        rx = subprocess.Popen(
            [str(BLINK), "receive", str(port), str(out), "2", RX_IP],
            stdout=rx_log, stderr=subprocess.STDOUT, env=env,
        )
        try:
            code = None
            for _ in range(100):
                rx_log.flush()
                txt = (wd / "receiver.log").read_text(errors="replace")
                m = re.search(r"pairing code: ([0-9a-f]{20})", txt)
                if m:
                    code = m.group(1)
                    break
                if rx.poll() is not None:
                    raise RuntimeError("receiver exited before publishing a pairing code")
                time.sleep(0.05)
            if not code:
                raise RuntimeError("receiver did not publish a pairing code")
            print(f"Virtual Device A (receiver): {RX_IP}:{port}")
            print(f"Virtual Device B (sender):   {TX_IP} (ephemeral UDP ports)")

            wrong = subprocess.run(
                [str(BLINK), "send", RX_IP, str(port), "00000000000000000000", str(in1), "--bind-ip", TX_IP],
                capture_output=True, text=True, timeout=15,
            )
            check(wrong.returncode == 1 and "pairing failed" in wrong.stderr,
                  "wrong pairing code rejected between distinct virtual endpoints")
            check(not out.exists(), "receiver did not create an output file for wrong-code attempt")

            s1 = subprocess.run(
                [str(BLINK), "send", RX_IP, str(port), code, str(in1), "--replay-test", "--bind-ip", TX_IP],
                capture_output=True, text=True, timeout=45,
            )
            check(s1.returncode == 0, "virtual device B transferred encrypted data to virtual device A")
            check(out.exists() and out.read_bytes() == in1.read_bytes(),
                  f"first transfer byte-identical ({in1.stat().st_size} bytes)")
            check("127.0.0.2:" in (wd / "receiver.log").read_text(errors="replace"),
                  "receiver authenticated and pinned sender endpoint 127.0.0.2")

            s2 = subprocess.run(
                [str(BLINK), "send", RX_IP, str(port), code, str(in2), "--bind-ip", TX_IP],
                capture_output=True, text=True, timeout=45,
            )
            check(s2.returncode == 0, "second independent sender process reconnected with a fresh handshake")
            out2 = pathlib.Path(str(out) + ".2")
            check(out2.exists() and out2.read_bytes() == in2.read_bytes(),
                  f"reconnected transfer byte-identical ({in2.stat().st_size} bytes)")

            try:
                rc = rx.wait(timeout=10)
            except subprocess.TimeoutExpired:
                rx.terminate()
                rc = rx.wait(timeout=5)
            rx_log.flush()
            log = (wd / "receiver.log").read_text(errors="replace")
            check("handshakes=2 sessions=2" in log,
                  "receiver reports exactly two successful handshakes and two sessions")
            check("rejected=" in log and re.search(r"rejected=(?:[4-9]\d|\d{3,})", log) is not None,
                  "replay/tamper/plaintext probes were rejected by the receiver")
            check("session 2 established" in log and rc == 0,
                  "receiver completed both sessions and exited successfully")
            print("SHA256 sender-1:", sha256(in1))
            print("SHA256 receiver-1:", sha256(out))
            print("SHA256 sender-2:", sha256(in2))
            print("SHA256 receiver-2:", sha256(out2))
            print("RESULT: TWO VIRTUAL ENDPOINTS PASS (loopback simulation; not physical wireless)")
            return 0
        finally:
            if rx.poll() is None:
                rx.terminate()
                try:
                    rx.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    rx.kill()
                    rx.wait()
            rx_log.close()


if __name__ == "__main__":
    raise SystemExit(main())
