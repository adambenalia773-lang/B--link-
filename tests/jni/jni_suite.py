#!/usr/bin/env python3
"""Compile the host JNI library once, then exercise sender and receiver paths.

These are Linux/JVM and UDP-loopback tests; they do not validate Android ABI,
MediaProjection, MediaCodec hardware, Wi-Fi or physical two-device networking.
"""
from __future__ import annotations

import hashlib
import os
import pathlib
import re
import select
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
BUILD = ROOT / "build"
BLINK = pathlib.Path(os.environ.get("BLINK_BIN", str(BUILD / "blink")))


def require(command: str) -> None:
    if shutil.which(command) is None:
        raise SystemExit(f"SKIP JNI suite: {command} is not installed")


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def libsodium_shared_library() -> pathlib.Path:
    output = subprocess.run(["ldconfig", "-p"], check=True, capture_output=True, text=True).stdout
    for line in output.splitlines():
        if "libsodium.so" in line and "=>" in line:
            candidate = pathlib.Path(line.split("=>", 1)[1].strip())
            if candidate.exists():
                return candidate
    raise SystemExit("SKIP JNI suite: shared libsodium library not found")


def pairing_code(receiver: subprocess.Popen[str], timeout_seconds: float = 8.0) -> str:
    if receiver.stdout is None:
        raise RuntimeError("receiver stdout was not captured")
    deadline = time.monotonic() + timeout_seconds
    captured = ""
    while time.monotonic() < deadline:
        ready, _, _ = select.select([receiver.stdout], [], [], 0.1)
        if not ready:
            if receiver.poll() is not None:
                break
            continue
        line = receiver.stdout.readline()
        captured += line
        match = re.search(r"pairing code: ([0-9a-f]{20})", captured)
        if match:
            return match.group(1)
    raise RuntimeError(f"video receiver did not publish a pairing code; output={captured!r}")


def fixture(size: int, seed: int, nal: int) -> bytes:
    data = bytearray((index * 31 + seed) & 0xFF for index in range(size))
    data[:5] = bytes((0, 0, 0, 1, nal))
    return bytes(data)



def make_aac_fixture(temp: pathlib.Path) -> tuple[pathlib.Path, list[pathlib.Path]] | None:
    """Encode real AAC-LC ADTS and split it into raw AAC access units."""
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg is None:
        return None
    adts_path = temp / "jni-aac-fixture.aac"
    subprocess.run([
        ffmpeg, "-v", "error", "-f", "lavfi", "-i",
        "sine=frequency=997:sample_rate=48000:duration=1.0",
        "-ac", "2", "-ar", "48000", "-c:a", "aac", "-profile:a", "aac_low",
        "-b:a", "128k", "-f", "adts", "-y", str(adts_path),
    ], check=True)
    raw = adts_path.read_bytes()
    offset = 0
    frames: list[bytes] = []
    asc: bytes | None = None
    while offset + 7 <= len(raw):
        if raw[offset] != 0xFF or (raw[offset + 1] & 0xF6) != 0xF0:
            raise AssertionError(f"invalid ADTS sync/header at byte {offset}")
        profile = (raw[offset + 2] >> 6) & 0x03
        frequency_index = (raw[offset + 2] >> 2) & 0x0F
        channels = ((raw[offset + 2] & 0x01) << 2) | ((raw[offset + 3] >> 6) & 0x03)
        header_size = 7 if (raw[offset + 1] & 0x01) else 9
        frame_size = ((raw[offset + 3] & 0x03) << 11) | (raw[offset + 4] << 3) | (raw[offset + 5] >> 5)
        if frequency_index != 3 or channels != 2 or profile != 1:
            raise AssertionError("FFmpeg AAC fixture is not AAC-LC 48 kHz stereo")
        current_asc = bytes((((profile + 1) << 3) | (frequency_index >> 1),
                             ((frequency_index & 1) << 7) | (channels << 3)))
        if asc is None:
            asc = current_asc
        elif asc != current_asc:
            raise AssertionError("AAC AudioSpecificConfig changed inside one stream")
        if frame_size <= header_size or offset + frame_size > len(raw):
            raise AssertionError(f"invalid ADTS frame length at byte {offset}")
        frames.append(raw[offset + header_size:offset + frame_size])
        offset += frame_size
    if offset != len(raw) or asc is None or len(frames) < 8:
        raise AssertionError(f"AAC fixture parse incomplete: bytes={len(raw)} parsed={offset} frames={len(frames)}")
    config_path = temp / "aac-audio-specific-config.bin"
    config_path.write_bytes(asc)
    frame_paths: list[pathlib.Path] = []
    for index, frame in enumerate(frames):
        path = temp / f"aac-access-unit-{index:04d}.bin"
        path.write_bytes(frame)
        frame_paths.append(path)
    return config_path, frame_paths


def main() -> int:
    for command in ("g++", "javac", "java", "ldconfig"):
        require(command)
    if not BLINK.exists():
        raise SystemExit("build/blink is missing; run ./build.sh first")

    javac = pathlib.Path(shutil.which("javac")).resolve()
    jdk = javac.parents[1]
    jni_include = jdk / "include"
    platform = jni_include / ("win32" if os.name == "nt" else "darwin" if sys.platform == "darwin" else "linux")
    if not (jni_include / "jni.h").exists() or not platform.exists():
        raise SystemExit(f"SKIP JNI suite: JNI headers not found under {jdk}")
    sodium = libsodium_shared_library()

    with tempfile.TemporaryDirectory(prefix="blink-jni-suite-") as temp_dir:
        temp = pathlib.Path(temp_dir)
        lib_dir, classes = temp / "lib", temp / "classes"
        lib_dir.mkdir()
        classes.mkdir()
        native = lib_dir / "libblink_native.so"

        # Both JNI translation units are compiled into one shared object exactly once.
        subprocess.run([
            "g++", "-std=c++17", "-O0", "-Wall", "-Wextra", "-Werror=return-type",
            "-fPIC", "-shared", "-I", str(ROOT), "-I", str(jni_include), "-I", str(platform),
            str(ROOT / "android/app/src/main/cpp/blink_jni.cpp"),
            str(ROOT / "android/app/src/main/cpp/blink_receiver_jni.cpp"),
            str(sodium), "-pthread", "-o", str(native),
        ], check=True)

        java_sources = [
            ROOT / "tests/jni/org/blink/app/capture/NativeVideoTransport.java",
            ROOT / "tests/jni/org/blink/app/capture/NativeVideoReceiver.java",
            ROOT / "tests/jni/JniStreamHarness.java",
            ROOT / "tests/jni/JniReceiverHarness.java",
            ROOT / "tests/jni/JniAacHarness.java",
        ]
        subprocess.run(["javac", "-d", str(classes), *map(str, java_sources)], check=True)

        # Test 1: JNI sender -> real BLP receiver process -> exact H.264 bytes.
        port = free_port()
        received_path = temp / "received.h264"
        receiver = subprocess.Popen(
            [str(BLINK), "video-receive", str(port), str(received_path)],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1,
        )
        try:
            code = pairing_code(receiver)
            java_result = subprocess.run([
                "java", f"-Djava.library.path={lib_dir}", "-cp", str(classes),
                "JniStreamHarness", str(port), code,
            ], capture_output=True, text=True, timeout=15)
            if java_result.returncode != 0:
                raise RuntimeError(f"JNI sender harness failed:\n{java_result.stdout}\n{java_result.stderr}")
            receiver_output, _ = receiver.communicate(timeout=10)
            if receiver.returncode != 0:
                raise RuntimeError(f"CLI receiver failed:\n{receiver_output}")
            expected = fixture(52, 4, 0x67) + fixture(8500, 8, 0x65) + fixture(2100, 12, 0x41)
            actual = received_path.read_bytes()
            if actual != expected:
                raise AssertionError("JNI sender transfer differs byte-for-byte from expected H.264 data")
            print(java_result.stdout.strip())
            print("JNI sender -> Noise/BLP -> UDP -> CLI receiver: PASS")
            print(f"received bytes={len(actual)} sha256={hashlib.sha256(actual).hexdigest()}")
        finally:
            if receiver.poll() is None:
                receiver.kill()
                receiver.wait(timeout=3)

        # Test 2: native receiver callbacks -> Java and sender -> native receiver.
        receiver_result = subprocess.run([
            "java", f"-Djava.library.path={lib_dir}", "-cp", str(classes),
            "JniReceiverHarness", str(free_port()),
        ], capture_output=True, text=True, timeout=25)
        if receiver_result.returncode != 0:
            raise RuntimeError(
                f"bidirectional JNI harness failed:\n{receiver_result.stdout}\n{receiver_result.stderr}"
            )
        print(receiver_result.stdout.strip())
        print("Native responder -> JNI callbacks -> Java listener: PASS")
        print("Native sender -> Noise/BLP -> UDP -> native responder: PASS")

        # Test 3: use genuine FFmpeg AAC-LC access units, not synthetic byte fixtures.
        aac_fixture = make_aac_fixture(temp)
        if aac_fixture is None:
            print("SKIP real AAC/JNI transport fixture: ffmpeg not installed")
        else:
            config_path, frame_paths = aac_fixture
            aac_result = subprocess.run([
                "java", f"-Djava.library.path={lib_dir}", "-cp", str(classes),
                "JniAacHarness", str(free_port()), str(config_path),
                *map(str, frame_paths),
            ], capture_output=True, text=True, timeout=20)
            if aac_result.returncode != 0:
                raise RuntimeError(f"real AAC JNI harness failed:\n{aac_result.stdout}\n{aac_result.stderr}")
            print(aac_result.stdout.strip())

    print("JNI_SUITE_PASS (host Linux/JVM + loopback only; not Android runtime or Wi-Fi)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
