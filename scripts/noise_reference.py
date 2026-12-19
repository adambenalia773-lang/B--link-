#!/usr/bin/env python3
"""Independent Noise_NNpsk0_25519_ChaChaPoly_BLAKE2b, written from noiseprotocol.org rev 34, section 5 and 7.5.
Shares NO code with core/security/noise.hpp. Same stdin/stdout format as tests/vectors/noise_kat.cpp."""
import hashlib, hmac, sys
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives import serialization as ser

NAME = b"Noise_NNpsk0_25519_ChaChaPoly_BLAKE2b"
def H(d): return hashlib.blake2b(d, digest_size=64).digest()
def HMAC(k, d): return hmac.new(k, d, hashlib.blake2b).digest()      # block size 128, as the spec requires
def HKDF(ck, ikm, n):
    t = HMAC(ck, ikm); o1 = HMAC(t, b"\x01"); o2 = HMAC(t, o1 + b"\x02"); o3 = HMAC(t, o2 + b"\x03")
    return (o1, o2, o3)[:n]
def nonce(n): return b"\x00" * 4 + n.to_bytes(8, "little")
def pub(priv): return X25519PrivateKey.from_private_bytes(priv).public_key().public_bytes(ser.Encoding.Raw, ser.PublicFormat.Raw)
def dh(priv, p): return X25519PrivateKey.from_private_bytes(priv).exchange(X25519PublicKey.from_public_bytes(p))

class Sym:
    def __init__(self, prologue):
        assert len(NAME) <= 64
        self.h = NAME.ljust(64, b"\x00"); self.ck = self.h; self.k = None; self.n = 0
        self.mix_hash(prologue)
    def mix_hash(self, d): self.h = H(self.h + d)
    def mix_key(self, ikm): self.ck, tk = HKDF(self.ck, ikm, 2); self.k, self.n = tk[:32], 0
    def mix_key_and_hash(self, ikm):
        self.ck, th, tk = HKDF(self.ck, ikm, 3); self.mix_hash(th); self.k, self.n = tk[:32], 0
    def enc(self, pt):
        if self.k is None: ct = pt
        else: ct = ChaCha20Poly1305(self.k).encrypt(nonce(self.n), pt, self.h); self.n += 1
        self.mix_hash(ct); return ct
    def dec(self, ct):
        if self.k is None: pt = ct
        else: pt = ChaCha20Poly1305(self.k).decrypt(nonce(self.n), ct, self.h); self.n += 1
        self.mix_hash(ct); return pt

def run(psk, prologue, ie, re, msgs):
    ini, rsp = Sym(prologue), Sym(prologue); out = []
    # -> psk, e
    ini.mix_key_and_hash(psk); ie_pub = pub(ie); ini.mix_hash(ie_pub); ini.mix_key(ie_pub)
    m1 = ie_pub + ini.enc(msgs[0]); out.append(m1)
    rsp.mix_key_and_hash(psk); rsp.mix_hash(m1[:32]); rsp.mix_key(m1[:32])
    assert rsp.dec(m1[32:]) == msgs[0]
    # <- e, ee
    re_pub = pub(re); rsp.mix_hash(re_pub); rsp.mix_key(re_pub); rsp.mix_key(dh(re, m1[:32]))
    m2 = re_pub + rsp.enc(msgs[1]); out.append(m2)
    ini.mix_hash(m2[:32]); ini.mix_key(m2[:32]); ini.mix_key(dh(ie, m2[:32]))
    assert ini.dec(m2[32:]) == msgs[1]
    assert ini.h == rsp.h
    k1, k2 = HKDF(ini.ck, b"", 2); keys = (k1[:32], k2[:32]); cnt = [0, 0]
    for i in range(2, len(msgs)):
        d = i % 2; out.append(ChaCha20Poly1305(keys[d]).encrypt(nonce(cnt[d]), msgs[i], b"")); cnt[d] += 1
    return out, ini.h

def unhex(s): return b"" if s == "-" else bytes.fromhex(s)
def hx(b): return b.hex() if b else "-"
def main():
    f = {"msg": []}
    for line in sys.stdin:
        p = line.split()
        if len(p) == 2:
            if p[0] == "msg": f["msg"].append(unhex(p[1]))
            else: f[p[0]] = unhex(p[1])
    out, h = run(f["psk"], f.get("prologue", b""), f["ie"], f["re"], f["msg"])
    for c in out: print("ct", hx(c))
    print("hash", hx(h))
if __name__ == "__main__": main()
