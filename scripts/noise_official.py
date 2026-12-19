#!/usr/bin/env python3
"""Run the OFFICIAL Noise test vectors (cacophony.txt / snow.txt from github.com/noiseprotocol/noise_wiki or
mcginty/snow, JSON) against core/security/noise.hpp. Needs the file; this repository was built offline, so it has
NOT been run on real official data. Only vectors named Noise_NNpsk0_25519_ChaChaPoly_BLAKE2b are used.
Usage: noise_official.py <vectors.txt> [build/noise_kat]. Exit 0 only if >=1 vector matched and none differed."""
import json, os, subprocess, sys
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
path = sys.argv[1]; kat = sys.argv[2] if len(sys.argv) > 2 else os.path.join(root, "build", "noise_kat")
NAME = "Noise_NNpsk0_25519_ChaChaPoly_BLAKE2b"
vecs = [v for v in json.load(open(path))["vectors"] if v.get("protocol_name") == NAME]
ok = bad = 0
for v in vecs:
    inp = "psk %s\nprologue %s\nie %s\nre %s\n" % (v["init_psks"][0], v["init_prologue"] or "-", v["init_ephemeral"], v["resp_ephemeral"])
    for m in v["messages"]: inp += "msg %s\n" % (m["payload"] or "-")
    r = subprocess.run([kat], input=inp, capture_output=True, text=True)
    got = [l.split()[1] for l in r.stdout.splitlines() if l.startswith("ct")]
    want = [m["ciphertext"] for m in v["messages"]]
    h = [l.split()[1] for l in r.stdout.splitlines() if l.startswith("hash")]
    if r.returncode == 0 and got == want and h == [v["handshake_hash"]]: ok += 1
    else: bad += 1; print("DIFFERENT:", r.stdout[:300], r.stderr[:300])
print("official vectors for %s: %d matched, %d different (of %d found)" % (NAME, ok, bad, len(vecs)))
sys.exit(0 if ok and not bad else 1)
