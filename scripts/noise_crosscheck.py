#!/usr/bin/env python3
"""Differential test: C++ Noise core vs an independent Python reference.
This is NOT the official Noise vector suite. The Python implementation is imported
once so the 300-case check does not pay interpreter/cryptography startup per vector.
"""
import os, random, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.dirname(here)
sys.path.insert(0, here)
from noise_reference import run as reference_run

kat = sys.argv[1] if len(sys.argv) > 1 else os.path.join(root, "build", "noise_kat")

def case(rng):
    r = lambda n: bytes(rng.getrandbits(8) for _ in range(n))
    plen = lambda: rng.choice([0, 1, 15, 16, 17, 100, 500])
    fields = {
        "psk": r(32), "prologue": r(rng.choice([0, 4, 9])),
        "ie": r(32), "re": r(32),
        "msg": [r(plen()) for _ in range(2 + rng.randrange(0, 6))],
    }
    text = "psk %s\nprologue %s\nie %s\nre %s\n" % tuple(
        fields[k].hex() or "-" for k in ("psk", "prologue", "ie", "re"))
    text += "".join("msg %s\n" % (m.hex() or "-") for m in fields["msg"])
    return fields, text

def expected_output(fields):
    ciphertexts, handshake_hash = reference_run(
        fields["psk"], fields["prologue"], fields["ie"], fields["re"], fields["msg"])
    lines = ["ct " + (c.hex() or "-") for c in ciphertexts]
    lines.append("hash " + handshake_hash.hex())
    return "\n".join(lines) + "\n"

rng = random.Random(20261216)
bad = 0
n = int(os.environ.get("N", "300"))
for i in range(n):
    fields, transcript = case(rng)
    cpp = subprocess.run([kat], input=transcript, capture_output=True, text=True)
    expected = expected_output(fields)
    if cpp.returncode or cpp.stdout != expected:
        bad += 1
        print("MISMATCH case", i)
        print(transcript)
        print("C++:", cpp.stdout, cpp.stderr)
        print("PY :", expected)
        if bad > 3:
            break
print("noise differential test: %d/%d cases identical (ciphertexts + handshake hash)" % (n - bad, n))
sys.exit(1 if bad else 0)
