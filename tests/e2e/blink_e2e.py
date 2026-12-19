#!/usr/bin/env python3
"""End-to-end test of the real `blink` binaries over LOOPBACK through a fault-injecting UDP proxy.
EMULATED NETWORK: this is not wireless and not two devices. It checks behaviour under loss/duplication/reordering,
captures every datagram for an encryption audit, and exercises interruption, reconnection and replay."""
import os, random, re, select, signal, socket, struct, subprocess, sys, tempfile, threading, time, zlib

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
BLINK = os.environ.get("BLINK_BIN", os.path.join(ROOT, "build", "blink"))
BLINK_ORIG = os.environ.get("BLINK_ORIG_BIN", os.path.join(ROOT, "build", "blink_orig"))  # optional untouched build for interop
MARKER = b"SECRET-SCREEN-MARKER-0123456789"
fails = 0
def check(cond, text):
    global fails
    print(("ok   " if cond else "FAIL ") + text, flush=True)
    if not cond: fails += 1

def free_port():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close(); return p

class Proxy:
    """client <-> proxy <-> server with loss / duplication / reordering; keeps a copy of every datagram."""
    def __init__(self, server_port, loss=0.0, dup=0.0, reorder=0.0, seed=1):
        self.front = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); self.front.bind(("127.0.0.1", 0))
        self.back = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); self.back.bind(("127.0.0.1", 0))
        self.server = ("127.0.0.1", server_port); self.client = None; self.log = []
        self.loss, self.dup, self.reorder, self.rng = loss, dup, reorder, random.Random(seed)
        self.held = {"c2s": None, "s2c": None}; self.stop = False
        self.t = threading.Thread(target=self.run, daemon=True); self.t.start()
    @property
    def port(self): return self.front.getsockname()[1]
    def _send(self, d, b):
        if d == "c2s": self.back.sendto(b, self.server)
        elif self.client: self.front.sendto(b, self.client)
    def _deliver(self, d, b):
        self.log.append((d, b))
        if self.rng.random() < self.loss: return
        for p in [b] + ([b] if self.rng.random() < self.dup else []):
            if self.rng.random() < self.reorder and self.held[d] is None: self.held[d] = p; continue
            self._send(d, p)
            if self.held[d] is not None: self._send(d, self.held[d]); self.held[d] = None
    def inject(self, datagrams):  # replay captured client->server datagrams, bypassing fault injection
        for b in datagrams: self.back.sendto(b, self.server); time.sleep(0.0005)
    def run(self):
        while not self.stop:
            r, _, _ = select.select([self.front, self.back], [], [], 0.05)
            if not r:
                for d in self.held:
                    if self.held[d] is not None: self._send(d, self.held[d]); self.held[d] = None
            for s in r:
                b, a = s.recvfrom(4096)
                if s is self.front: self.client = a; self._deliver("c2s", b)
                else: self._deliver("s2c", b)
    def close(self): self.stop = True; self.t.join(); self.front.close(); self.back.close()

def start_receiver(binary, workdir, name, port, sessions, idle=None):
    out = os.path.join(workdir, name); env = dict(os.environ)
    if idle: env["BLINK_IDLE_SECONDS"] = str(idle)
    lf = open(out + ".log", "w")
    args = [binary, "receive", str(port), out] + ([str(sessions)] if binary != BLINK_ORIG else [])  # original takes no 'sessions'
    p = subprocess.Popen(args, stdout=lf, stderr=subprocess.STDOUT, env=env)
    for _ in range(100):
        m = re.search(r"pairing code: (\w+)", open(out + ".log").read())
        if m: return p, out, m.group(1)
        time.sleep(0.05)
    p.kill(); raise RuntimeError("receiver did not print a code")
def log_of(out): return open(out + ".log").read()
def stats_of(out):
    m = re.search(r"records accepted=(\d+) rejected=(\d+) handshakes=(\d+) sessions=(\d+)", log_of(out))
    return tuple(map(int, m.groups())) if m else None
def send(binary, port, code, path, *extra, timeout=180):
    return subprocess.run([binary, "send", "127.0.0.1", str(port), code, path, *extra], capture_output=True, text=True, timeout=timeout)
def wait_exit(p, secs=40):
    try: return p.wait(secs)
    except subprocess.TimeoutExpired: p.kill(); p.wait(); return None
def make_file(path, n, seed=5):
    rng = random.Random(seed); b = bytearray(rng.getrandbits(8) for _ in range(n))
    for off in range(1000, n - 100, 200000): b[off:off + len(MARKER)] = MARKER
    open(path, "wb").write(bytes(b)); return bytes(b)
def audit(log, data):
    """Every datagram on the wire must be a Noise handshake message (BLP Hello/Accept) or a 'BS' encrypted record."""
    kinds = {"BS": 0, "handshake": 0, "other": 0}
    for _, d in log:
        if d[:2] == b"BS": kinds["BS"] += 1
        elif len(d) > 3 and d[:2] == b"BL" and d[3] in (3, 4): kinds["handshake"] += 1
        else: kinds["other"] += 1
    rng = random.Random(3); leaks = sum(any(data[o:o + 32] in d for _, d in log) for o in (rng.randrange(0, len(data) - 32) for _ in range(300)))
    leaks += sum(MARKER in d for _, d in log)
    return kinds, leaks
def plain_packet(ptype, payload, frame=1):  # a perfectly valid, correctly checksummed BLP packet WITHOUT encryption
    h = struct.pack(">HBBIIIHHQBBHHHI", 0x424C, 1, ptype, 0, frame - 1, frame, 0, 1, 0, 0, 0, 0, 0, len(payload), 0) + payload
    return h[:36] + struct.pack(">I", zlib.crc32(h) & 0xFFFFFFFF) + h[40:]

def main():
    wd = tempfile.mkdtemp(prefix="blink_e2e_"); print("workdir", wd)
    if not os.path.exists(BLINK): sys.exit("build/blink missing: run ./build.sh first")
    src = os.path.join(wd, "in.bin"); data = make_file(src, 1_000_000)

    print("\n== S1 wrong / malformed codes (loopback, no faults)")
    port = free_port(); rp, out, code = start_receiver(BLINK, wd, "s1.out", port, 1)
    t0 = time.time(); r = send(BLINK, port, "0" * 20, src)
    check(r.returncode == 1 and "pairing failed" in r.stderr, "all-zero code: sender fails with 'pairing failed' (%.1fs)" % (time.time() - t0))
    near = code[:-1] + ("0" if code[-1] != "0" else "1"); r = send(BLINK, port, near, src)
    check(r.returncode == 1, "code differing in last character: refused")
    r = send(BLINK, port, code[:10], src); check(r.returncode == 2 and "20 hex" in r.stderr, "short code rejected before any packet is sent")
    check("established" not in log_of(out) and not os.path.exists(out), "receiver never opened a session or wrote any file")
    rp.send_signal(signal.SIGINT); wait_exit(rp, 5)

    print("\n== S2 transfer through lossy proxy (1.5% loss, 2% dup, 3% reorder, both directions); code typed UPPERCASE with dashes")
    port = free_port(); rp, out, code = start_receiver(BLINK, wd, "s2.out", port, 1)
    px = Proxy(port, loss=0.015, dup=0.02, reorder=0.03, seed=11)
    typed = "-".join(code.upper()[i:i + 4] for i in range(0, 20, 4))
    t0 = time.time(); r = send(BLINK, px.port, typed, src, timeout=300); dt = time.time() - t0
    rc = wait_exit(rp)
    check(r.returncode == 0 and rc == 0, "sender and receiver both exit 0 (%.1fs; sender: %s)" % (dt, r.stdout.strip().splitlines()[-1] if r.stdout.strip() else r.stderr.strip()))
    check(open(out, "rb").read() == data, "received file is byte-identical to the sent file (1,000,000 bytes)")
    kinds, leaks = audit(px.log, data)
    check(kinds["other"] == 0 and kinds["BS"] > 800, "wire audit: %d datagrams = %d encrypted records + %d handshake, %d other" % (len(px.log), kinds["BS"], kinds["handshake"], kinds["other"]))
    check(leaks == 0, "wire audit: no plaintext file content or marker in any captured datagram (300 random 32-byte windows + marker)")
    px.close()
    ck, cl = audit([("c2s", plain_packet(5, MARKER + data[:64]))], data)   # negative control: the audit must be able to FAIL
    check(ck["other"] == 1 and ck["BS"] == 0 and cl >= 1, "control: the audit flags an unencrypted datagram and a leaked marker")

    print("\n== S3 on-wire replay / tamper / plaintext injection by the sender (--replay-test)")
    port = free_port(); rp, out, code = start_receiver(BLINK, wd, "s3.out", port, 1)
    r = send(BLINK, port, code, src, "--replay-test"); rc = wait_exit(rp)
    a, rej, hs, ss = stats_of(out)
    check(r.returncode == 0 and rc == 0 and open(out, "rb").read() == data, "file identical despite injected garbage")
    check("replay-test injected" in r.stderr and rej >= 46, "receiver rejected >= 46 injected datagrams (20 replays, 20 tampered, 6 plaintext): rejected=%d" % rej)
    check(b"PLAINTEXT-MUST-NOT" not in open(out, "rb").read(), "plaintext marker absent from output")

    print("\n== S4 interruption, reconnection, session key replacement, cross-session replay")
    small = os.path.join(wd, "small.bin"); sdata = make_file(small, 600_000, seed=9)
    port = free_port(); rp, out, code = start_receiver(BLINK, wd, "s4.out", port, 1, idle=3)
    px = Proxy(port, seed=2)
    p1 = subprocess.Popen([BLINK, "send", "127.0.0.1", str(px.port), code, small, "--rate-kbps", "1000"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(2.0); p1.kill(); p1.wait(); mark = len(px.log)           # sender 1 dies mid-transfer ("link lost")
    session1 = [b for d, b in px.log[:mark] if d == "c2s"]
    print("debug S4: first sender stopped; captured %d client datagrams" % len(session1), flush=True)
    time.sleep(1.0)
    p2 = subprocess.Popen([BLINK, "send", "127.0.0.1", str(px.port), code, small, "--rate-kbps", "3000"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    time.sleep(0.8); px.inject(session1)                                 # attacker replays EVERYTHING from session 1 during session 2
    print("debug S4: replayed old datagrams; second sender poll=%s" % p2.poll(), flush=True)
    o, e = p2.communicate(timeout=60)
    print("debug S4: second sender exited rc=%s" % p2.returncode, flush=True)
    rc = wait_exit(rp)
    L = log_of(out); a, rej, hs, ss = stats_of(out)
    check(p2.returncode == 0 and rc == 0, "second connection (new handshake, same code) completes; receiver exits 0")
    check(re.search(r"session 1 (REPLACED|INTERRUPTED)", L) is not None, "receiver logged session 1 as incomplete: " + (re.search(r"session 1 (REPLACED|INTERRUPTED)[^\n]*", L).group(0) if re.search(r"session 1 (REPLACED|INTERRUPTED)", L) else "NOT LOGGED"))
    part = open(out, "rb").read()
    check(0 < len(part) < len(sdata) and len(part) % 16384 == 0 and sdata.startswith(part), "session-1 file is a strict, chunk-aligned prefix of the input (%d of %d bytes)" % (len(part), len(sdata)))
    check(open(out + ".2", "rb").read() == sdata, "session-2 file is byte-identical to the input")
    check(ss == 2 and hs == 2, "exactly 2 sessions / 2 handshakes: replayed session-1 Hello did not start a third (sessions=%d handshakes=%d)" % (ss, hs))
    check(rej >= len(session1) - 5, "replayed session-1 traffic rejected (%d replayed datagrams, rejected=%d)" % (len(session1), rej))
    px.close()

    print("\n== S5 plaintext (unencrypted) injection straight at the receiver, before / during / after pairing")
    port = free_port(); rp, out, code = start_receiver(BLINK, wd, "s5.out", port, 1)
    atk = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    for i in range(50): atk.sendto(plain_packet(5, MARKER * 20, frame=i + 1), ("127.0.0.1", port))   # Video
    atk.sendto(plain_packet(3, b""), ("127.0.0.1", port)); atk.sendto(plain_packet(3, os.urandom(48)), ("127.0.0.1", port))
    time.sleep(1.5)
    check("established" not in log_of(out) and not os.path.exists(out), "before pairing: 50 valid plaintext Video + 2 plaintext Hello datagrams created no session and no file")
    sender = subprocess.Popen([BLINK, "send", "127.0.0.1", str(port), code, small, "--rate-kbps", "4000"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    time.sleep(0.6)
    for i in range(50): atk.sendto(plain_packet(5, MARKER * 20, frame=1000 + i), ("127.0.0.1", port))
    sender.communicate(timeout=60); rc = wait_exit(rp)
    got = open(out, "rb").read()
    check(rc == 0 and got == sdata, "during pairing/transfer: output identical to input")
    check(MARKER * 2 not in got and stats_of(out)[1] >= 100, "plaintext injection never reached the output (receiver rejected=%d)" % stats_of(out)[1])

    print("\n== S6 interoperability with the ORIGINAL build (pre-refactor wire format)")
    if os.path.exists(BLINK_ORIG):
        for name, rb, sb in (("orig sender -> new receiver", BLINK, BLINK_ORIG), ("new sender -> orig receiver", BLINK_ORIG, BLINK)):
            port = free_port(); rp, out, code = start_receiver(rb, wd, "s6.out", port, 1)
            r = send(sb, port, code, small); rc = wait_exit(rp)
            check(r.returncode == 0 and rc == 0 and open(out, "rb").read() == sdata, name + ": transfer identical")
    else: print("skip  build/blink_orig not present")

    print("\n== S7 (informational, no pass/fail) 5% loss each way, 128 KB: how the stop-and-wait file tool copes")
    s7 = os.path.join(wd, "s7.bin"); d7 = make_file(s7, 131072, seed=4)
    port = free_port(); rp, out, code = start_receiver(BLINK, wd, "s7.out", port, 1, idle=5)
    px = Proxy(port, loss=0.05, seed=21); t0 = time.time(); r = send(BLINK, px.port, code, s7, timeout=300)
    print("info  exit=%d in %.1fs: %s" % (r.returncode, time.time() - t0, (r.stdout.strip().splitlines() or [r.stderr.strip()])[-1]))
    rp.kill(); rp.wait(); px.close()

    print("\nRESULT:", "ALL CHECKS PASSED" if not fails else "%d CHECK(S) FAILED" % fails)
    sys.exit(1 if fails else 0)
main()
