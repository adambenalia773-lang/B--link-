#!/usr/bin/env python3
"""Host-JVM JNI roundtrip. This is not an Android APK/device test."""
import hashlib
import os
import pathlib
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
BUILD = ROOT / "build"
BLINK = BUILD / "blink"


def need(command):
    if shutil.which(command) is None:
        raise SystemExit(f"SKIP JNI roundtrip: {command} is not installed")


def fixture(size, seed, nal):
    b = bytearray((i * 31 + seed) & 0xff for i in range(size))
    b[:5] = bytes((0, 0, 0, 1, nal))
    return bytes(b)


def main():
    for command in ("g++", "javac", "java", "ldconfig"):
        need(command)
    if not BLINK.exists():
        raise SystemExit("build/blink is missing; run ./build.sh first")

    java_bin = pathlib.Path(shutil.which("javac")).resolve()
    jdk = java_bin.parents[1]
    jni_include = jdk / "include"
    jni_platform = jni_include / ("win32" if os.name == "nt" else "darwin" if sys.platform == "darwin" else "linux")
    if not (jni_include / "jni.h").exists() or not jni_platform.exists():
        raise SystemExit(f"SKIP JNI roundtrip: JNI headers not found under {jdk}")

    ldconfig = subprocess.run(["ldconfig", "-p"], check=True, capture_output=True, text=True).stdout
    sodium_path = None
    for line in ldconfig.splitlines():
        if "libsodium.so" in line and "=>" in line:
            candidate = pathlib.Path(line.split("=>", 1)[1].strip())
            if candidate.exists():
                sodium_path = candidate
                break
    if sodium_path is None:
        raise SystemExit("SKIP JNI roundtrip: shared libsodium library not found")

    with tempfile.TemporaryDirectory(prefix="blink-jni-") as tmp:
        tmp = pathlib.Path(tmp)
        libdir, classes = tmp / "lib", tmp / "classes"
        libdir.mkdir(); classes.mkdir()
        native = libdir / "libblink_native.so"
        cmd = ["g++", "-std=c++17", "-O0", "-Wall", "-Wextra", "-fPIC", "-shared",
               "-I", str(ROOT), "-I", str(jni_include), "-I", str(jni_platform),
               str(ROOT / "android/app/src/main/cpp/blink_jni.cpp"), str(sodium_path),
               "-pthread", "-o", str(native)]
        subprocess.run(cmd, check=True)
        java_sources = [
            ROOT / "tests/jni/org/blink/app/capture/NativeVideoTransport.java",
            ROOT / "tests/jni/JniStreamHarness.java",
        ]
        subprocess.run(["javac", "-d", str(classes), *map(str, java_sources)], check=True)

        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
        sock.close()
        output = tmp / "received.h264"
        receiver = subprocess.Popen([str(BLINK), "video-receive", str(port), str(output)],
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, bufsize=1)
        try:
            code = None
            deadline = time.time() + 8
            while time.time() < deadline:
                line = receiver.stdout.readline()
                if line:
                    match = re.search(r"pairing code: ([0-9a-f]{20})", line)
                    if match:
                        code = match.group(1)
                        break
                elif receiver.poll() is not None:
                    break
            if code is None:
                raise RuntimeError("video receiver did not publish a pairing code")

            java = subprocess.run(["java", f"-Djava.library.path={libdir}", "-cp", str(classes),
                                   "JniStreamHarness", str(port), code],
                                  capture_output=True, text=True, timeout=12)
            if java.returncode != 0:
                raise RuntimeError(f"JNI harness failed: {java.stdout}\n{java.stderr}")
            tail, _ = receiver.communicate(timeout=8)
            received = output.read_bytes()
            expected = (fixture(52, 4, 0x67) + fixture(8500, 8, 0x65) + fixture(2100, 12, 0x41))
            if received != expected:
                raise AssertionError("receiver output differs from bytes sent through JNI")
            print(java.stdout.strip())
            print("JNI/C++ -> Noise/BLP -> UDP -> video-receive: PASS")
            print(f"received bytes: {len(received)}")
            print(f"SHA256: {hashlib.sha256(received).hexdigest()}")
            if tail:
                for item in tail.splitlines():
                    if item.strip(): print(item)
        finally:
            if receiver.poll() is None:
                receiver.kill()
                receiver.wait(timeout=3)


if __name__ == "__main__":
    main()
