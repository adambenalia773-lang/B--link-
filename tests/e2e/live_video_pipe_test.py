#!/usr/bin/env python3
"""Loopback test for the real-time stdin->encrypted UDP->stdout H.264 path."""
import os
import re
import shutil
import socket
import subprocess
import tempfile
import time
from pathlib import Path

BIN = os.environ.get("BLINK_BIN") or str(Path(__file__).resolve().parents[2] / "desktop" / "build" / "blink")
FFMPEG = shutil.which("ffmpeg")
FFPROBE = shutil.which("ffprobe")
if not FFMPEG or not FFPROBE or not Path(BIN).is_file():
    raise SystemExit("SKIP live-video-pipe: blink, ffmpeg and ffprobe are required")

with tempfile.TemporaryDirectory(prefix="blink-live-e2e-") as tmp:
    tmp = Path(tmp)
    src = tmp / "source.h264"
    rx_out = tmp / "received.h264"
    port_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    port_sock.bind(("127.0.0.1", 0))
    port = port_sock.getsockname()[1]
    port_sock.close()

    subprocess.run([
        FFMPEG, "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
        "testsrc=size=320x180:rate=15:duration=3", "-an", "-c:v", "libx264",
        "-preset", "ultrafast", "-tune", "zerolatency", "-pix_fmt", "yuv420p",
        "-x264-params", "aud=1:keyint=15:min-keyint=15:scenecut=0", "-f", "h264", str(src)
    ], check=True)

    with rx_out.open("wb") as output:
        receiver = subprocess.Popen([BIN, "video-receive", str(port), "-", "1", "127.0.0.1"],
                                    stdout=output, stderr=subprocess.PIPE)
        code = None
        deadline = time.time() + 8
        while time.time() < deadline:
            line = receiver.stderr.readline()
            if not line:
                break
            match = re.search(rb"pairing code: ([0-9a-f]{20})", line)
            if match:
                code = match.group(1).decode("ascii")
                break
        if not code:
            receiver.terminate()
            raise RuntimeError("receiver did not publish a pairing code")

        # Replay the prepared H.264 source at its original frame rate so the
        # test exercises a stream over time, not only a completed input file.
        capture = subprocess.Popen([FFMPEG, "-hide_banner", "-loglevel", "error", "-re", "-i", str(src),
                                    "-an", "-c:v", "copy", "-f", "h264", "pipe:1"],
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        sender = subprocess.Popen([BIN, "video-live-send", "127.0.0.1", str(port), code,
                                   "320", "180", "15"], stdin=capture.stdout,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        capture.stdout.close()
        sender_err = sender.communicate(timeout=25)[1].decode("utf-8", "replace")
        try:
            capture.wait(timeout=5)
        except subprocess.TimeoutExpired:
            capture.kill()
            capture.wait()
        if sender.returncode != 0:
            receiver.terminate()
            raise RuntimeError(f"live sender failed: {sender_err}")
        try:
            receiver.wait(timeout=8)
        except subprocess.TimeoutExpired:
            receiver.terminate()
            receiver.wait(timeout=3)
        if receiver.returncode != 0:
            raise RuntimeError(f"receiver exited with {receiver.returncode}")

    probe = subprocess.run([FFPROBE, "-v", "error", "-f", "h264", "-count_frames",
                            "-select_streams", "v:0", "-show_entries", "stream=codec_name,width,height,nb_read_frames",
                            "-of", "default=nw=1", str(rx_out)], check=True, capture_output=True, text=True)
    result = probe.stdout
    assert "codec_name=h264" in result, result
    assert "width=320" in result and "height=180" in result, result
    frames = re.search(r"nb_read_frames=(\d+)", result)
    assert frames and int(frames.group(1)) >= 30, result
    print("LIVE_H264_PIPE_E2E_PASS")
    print(result.strip())
