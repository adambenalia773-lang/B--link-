#!/usr/bin/env python3
"""Generate valid H.264 at several resolutions, send through Noise/BLP UDP, and decode it."""
import hashlib
import pathlib
import re
import shutil
import socket
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
BLINK = ROOT / "build/blink"
CASES = ((320, 180, 10, 10), (640, 360, 15, 12), (1280, 720, 10, 8),
         (1920, 1080, 10, 5), (3840, 2160, 5, 3))


def need(name):
    if shutil.which(name) is None:
        raise SystemExit(f"SKIP real H.264 loopback: {name} is not installed")


def generate(source, width, height, fps, frames):
    result = subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        f"testsrc2=size={width}x{height}:rate={fps}", "-frames:v", str(frames), "-an",
        "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency",
        "-x264-params", f"aud=1:keyint={frames}:min-keyint={frames}:scenecut=0:repeat-headers=1",
        "-f", "h264", str(source)
    ], capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit("SKIP real H.264 loopback: FFmpeg libx264 encoder unavailable: " + result.stderr)


def verify(source, received, width, height, fps, frames):
    source_data = source.read_bytes()
    received_data = received.read_bytes()
    source_hash = hashlib.sha256(source_data).hexdigest()
    received_hash = hashlib.sha256(received_data).hexdigest()
    if not received_data or source_hash != received_hash or source_data != received_data:
        raise AssertionError(f"H.264 stream mismatch for {width}x{height}: {source_hash} != {received_hash}")
    probe = subprocess.run([
        "ffprobe", "-v", "error", "-f", "h264", "-count_frames", "-select_streams", "v:0",
        "-show_entries", "stream=codec_name,width,height,nb_read_frames", "-of", "csv=p=0", str(received)
    ], capture_output=True, text=True)
    if probe.returncode != 0:
        raise RuntimeError("ffprobe rejected received H.264: " + probe.stderr)
    values = probe.stdout.strip().split(",")
    expected = ["h264", str(width), str(height), str(frames)]
    if values[:4] != expected:
        raise AssertionError(f"unexpected ffprobe metadata: expected {expected}, got {values}")
    decoded = subprocess.run([
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-i", str(received), "-f", "null", "-"
    ], capture_output=True, text=True)
    if decoded.returncode != 0:
        raise RuntimeError("FFmpeg could not decode received stream: " + decoded.stderr)
    print(f"PASS {width}x{height}@{fps} frames={frames} bytes={len(source_data)} sha256={source_hash}")
    return len(source_data)


def main():
    for command in ("ffmpeg", "ffprobe"):
        need(command)
    if not BLINK.exists():
        raise SystemExit("build/blink is missing; run ./build.sh first")

    with tempfile.TemporaryDirectory(prefix="blink-real-h264-") as temp_dir:
        temp = pathlib.Path(temp_dir)
        files = []
        invalid = temp / "invalid.h264"
        invalid.write_bytes(b"this is not an Annex-B H.264 stream")
        rejected = subprocess.run([
            str(BLINK), "video-send", "127.0.0.1", "47000", "0123456789abcdef0123",
            str(invalid), "320", "180", "10"
        ], capture_output=True, text=True, timeout=5)
        if rejected.returncode != 1 or "not a supported Annex-B H.264 stream" not in rejected.stderr:
            raise AssertionError("malformed H.264 input was not rejected before connection")
        print("PASS malformed H.264 input rejected before network connection")

        for index, (width, height, fps, frames) in enumerate(CASES):
            source = temp / f"source-{index}.h264"
            received = temp / ("received.h264" if index == 0 else f"received.h264.{index + 1}")
            generate(source, width, height, fps, frames)
            files.append((source, received, width, height, fps, frames))

        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        receiver = subprocess.Popen([
            str(BLINK), "video-receive", str(port), str(temp / "received.h264"), str(len(files))
        ], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
        try:
            code = None
            for _ in range(100):
                line = receiver.stdout.readline()
                if not line:
                    if receiver.poll() is not None:
                        break
                    continue
                match = re.search(r"pairing code: ([0-9a-f]{20})", line)
                if match:
                    code = match.group(1)
                    break
            if code is None:
                raise RuntimeError("receiver did not publish its one-time pairing code")

            for source, received, width, height, fps, frames in files:
                sender = subprocess.run([
                    str(BLINK), "video-send", "127.0.0.1", str(port), code, str(source),
                    str(width), str(height), str(fps)
                ], capture_output=True, text=True, timeout=20)
                if sender.returncode != 0:
                    raise RuntimeError(f"video-send failed for {width}x{height}:\n{sender.stdout}\n{sender.stderr}")

            tail, _ = receiver.communicate(timeout=12)
            if receiver.returncode != 0:
                raise RuntimeError(f"video-receive failed:\n{tail}")
            total_bytes = sum(verify(*entry) for entry in files)
            print(f"REAL_H264_UDP_LOOPBACK_PASS sessions={len(files)} total_bytes={total_bytes}")
            print("NOTE: valid FFmpeg/libx264 streams + loopback; no Android MediaCodec or wireless device tested.")
        finally:
            if receiver.poll() is None:
                receiver.kill()
                receiver.wait(timeout=3)


if __name__ == "__main__":
    main()
