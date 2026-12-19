#!/usr/bin/env python3
"""Two-endpoint B-Link lab: virtual Android H.264/AAC sender <-> desktop receiver.

This is a host-side OS UDP/Noise/BLP simulation using separate processes and
loopback addresses 127.0.0.1/127.0.0.2. It is not an Android emulator or Wi-Fi test.
"""
from __future__ import annotations

import argparse
import array
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
def find_blink() -> Path:
    explicit = os.environ.get("BLINK_BIN")
    if explicit:
        return Path(explicit).resolve()
    candidates = (
        ROOT / "build" / "blink",
        ROOT / "build" / "blink.exe",
        ROOT / "desktop" / "build" / "blink",
        ROOT / "desktop" / "build" / "blink.exe",
        ROOT / "desktop" / "build" / "Release" / "blink.exe",
    )
    return next((candidate.resolve() for candidate in candidates if candidate.is_file()), candidates[0].resolve())


BLINK = find_blink()
sys.path.insert(0, str(ROOT / "desktop"))
from audio_bridge import AacPlaybackReceiver, make_adts_frame, parse_audio_datagram, validate_audio_specific_config
from remote_input import ACTION_DOWN, ACTION_MOVE, ACTION_UP, ControlPipeWriter, encode_touch


def free_port(ip="127.0.0.1"):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((ip, 0))
        return sock.getsockname()[1]


def run_checked(command, timeout=25):
    result = subprocess.run(command, capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise RuntimeError(f"command failed ({result.returncode}): {' '.join(map(str, command))}\n{result.stderr}")
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description="B-Link virtual-phone integration lab")
    parser.add_argument("--listen", action="store_true", help="play the captured synthetic tone after the test (requires an audio output device)")
    args = parser.parse_args()
    ffmpeg, ffprobe, ffplay = shutil.which("ffmpeg"), shutil.which("ffprobe"), shutil.which("ffplay")
    if not BLINK.is_file() or not ffmpeg or not ffprobe:
        print("SKIP: build/blink, ffmpeg and ffprobe are required", file=sys.stderr)
        return 2

    with tempfile.TemporaryDirectory(prefix="blink_virtual_phone_lab_") as temp:
        work = Path(temp)
        video_in = work / "phone_screen.h264"
        audio_in = work / "phone_tone.aac"
        video_out = work / "pc_received.h264"
        audio_out = work / "pc_received.aac"
        pcm_out = work / "pc_received.pcm"

        # Draw a moving test target plus a pure tone so visual and audio paths can be verified.
        run_checked([
            ffmpeg, "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
            "testsrc2=size=360x640:rate=20:duration=5", "-an", "-c:v", "libx264",
            "-preset", "ultrafast", "-tune", "zerolatency", "-pix_fmt", "yuv420p",
            "-x264-params", "aud=1:keyint=20:min-keyint=20:scenecut=0", "-f", "h264", str(video_in)
        ])
        run_checked([
            ffmpeg, "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i",
            "sine=frequency=660:sample_rate=48000:duration=5", "-ac", "2", "-c:a", "aac",
            "-profile:a", "aac_low", "-b:a", "96k", "-f", "adts", str(audio_in)
        ])

        rx_port = free_port()
        audio_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        audio_sock.bind(("127.0.0.1", 0))
        audio_sock.settimeout(0.2)
        audio_port = audio_sock.getsockname()[1]

        receiver = subprocess.Popen(
            [str(BLINK), "video-receive", str(rx_port), "-", "1", "127.0.0.1", "--audio-port", str(audio_port)],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0,
        )
        logs: list[str] = []
        code_ready = threading.Event()
        session_ready = threading.Event()
        receiver_done = threading.Event()
        audio_done = threading.Event()
        audio_stats = {"config": False, "frames": 0, "rate": 0, "channels": 0, "bad": 0}
        playback_status: list[str] = []
        playback = None
        if ffplay:
            # Headless playback is still decoded by FFplay; SDL's dummy output prevents
            # the lab from depending on a physical sound card.
            os.environ.setdefault("SDL_AUDIODRIVER", "dummy")
            playback = AacPlaybackReceiver(ffplay, on_status=playback_status.append)

        def read_receiver_log():
            assert receiver.stderr is not None
            for raw in iter(receiver.stderr.readline, b""):
                line = raw.decode("utf-8", "replace").strip()
                logs.append(line)
                match = re.search(r"pairing code:\s*([0-9a-f]{20})", line)
                if match:
                    code_box[0] = match.group(1)
                    code_ready.set()
                if "encrypted video session established" in line:
                    session_ready.set()
            receiver_done.set()

        def read_video_pipe():
            assert receiver.stdout is not None
            with video_out.open("wb") as dest:
                shutil.copyfileobj(receiver.stdout, dest, length=64 * 1024)

        def read_audio_bridge():
            with audio_out.open("wb") as dest:
                while not audio_done.is_set():
                    try:
                        raw, source = audio_sock.recvfrom(1400)
                    except socket.timeout:
                        continue
                    except OSError:
                        break
                    if source[0] != "127.0.0.1":
                        audio_stats["bad"] += 1
                        continue
                    try:
                        packet = parse_audio_datagram(raw)
                        if playback:
                            playback.socket.sendto(raw, ("127.0.0.1", playback.port))
                        audio_stats["rate"] = packet.sample_rate
                        audio_stats["channels"] = packet.channels
                        if packet.kind == 0:
                            if not validate_audio_specific_config(packet.payload, packet.sample_rate, packet.channels):
                                raise ValueError("invalid AAC config")
                            audio_stats["config"] = True
                        elif audio_stats["config"]:
                            dest.write(make_adts_frame(packet.payload, packet.sample_rate, packet.channels))
                            audio_stats["frames"] += 1
                        else:
                            raise ValueError("audio frame preceded config")
                    except ValueError:
                        audio_stats["bad"] += 1

        code_box = [None]
        log_thread = threading.Thread(target=read_receiver_log, daemon=True)
        video_thread = threading.Thread(target=read_video_pipe, daemon=True)
        audio_thread = threading.Thread(target=read_audio_bridge, daemon=True)
        log_thread.start(); video_thread.start(); audio_thread.start()
        try:
            if not code_ready.wait(8):
                raise RuntimeError("PC receiver did not publish a QR pairing code: " + " | ".join(logs[-8:]))
            print(f"[PC] receiver listening on 127.0.0.1:{rx_port}; audio loopback port {audio_port}")

            phone = subprocess.Popen([
                str(BLINK), "virtual-phone", "127.0.0.1", str(rx_port), code_box[0], str(video_in),
                "360", "640", "20", str(audio_in)
            ], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
            if not session_ready.wait(8):
                phone.terminate()
                raise RuntimeError("virtual Android could not establish a secure session: " + " | ".join(logs[-8:]))
            print("[PHONE] virtual Android paired with the PC using Noise/BLP")

            assert receiver.stdin is not None
            input_writer = ControlPipeWriter(receiver)
            events = [
                (ACTION_DOWN, 0.22, 0.28, 0),
                (ACTION_MOVE, 0.42, 0.44, 35),
                (ACTION_MOVE, 0.67, 0.62, 70),
                (ACTION_UP, 0.78, 0.74, 105),
            ]
            for seq, (action, x, y, elapsed) in enumerate(events, start=1):
                payload = encode_touch(action, seq, elapsed, x, y)
                if not input_writer.send(payload):
                    raise RuntimeError(f"PC input pipe rejected touch event {seq}")
                time.sleep(0.035)
            # Give the native control writer time to flush; close stdin to release its worker.
            deadline = time.monotonic() + 2
            while input_writer.pending_count and time.monotonic() < deadline:
                time.sleep(0.01)
            input_writer.stop()
            receiver.stdin.close()

            phone_out, phone_err = phone.communicate(timeout=15)
            if phone.returncode != 0:
                raise RuntimeError(f"virtual phone failed: {phone_out}\n{phone_err}")
            print(phone_out.strip())

            try:
                receiver.wait(timeout=8)
            except subprocess.TimeoutExpired:
                receiver.terminate()
                receiver.wait(timeout=3)
            video_thread.join(timeout=3)
            audio_done.set()
            audio_sock.close()
            audio_thread.join(timeout=2)
            log_thread.join(timeout=2)

            video_probe = run_checked([
                ffprobe, "-v", "error", "-f", "h264", "-count_frames", "-select_streams", "v:0",
                "-show_entries", "stream=codec_name,width,height,nb_read_frames", "-of", "default=nw=1", str(video_out)
            ]).stdout
            audio_probe = run_checked([
                ffprobe, "-v", "error", "-f", "aac", "-show_entries", "stream=codec_name,sample_rate,channels",
                "-of", "default=nw=1", str(audio_out)
            ]).stdout
            run_checked([ffmpeg, "-hide_banner", "-loglevel", "error", "-y", "-f", "aac", "-i", str(audio_out),
                         "-acodec", "pcm_s16le", "-f", "s16le", str(pcm_out)])
            pcm = array.array("h")
            with pcm_out.open("rb") as source:
                pcm.frombytes(source.read())
            rms = (sum(sample * sample for sample in pcm) / max(1, len(pcm))) ** 0.5
            touch_lines = [line for line in phone_out.splitlines() if "CONTROL TOUCH" in line]
            required_actions = all(any(f"CONTROL TOUCH {name} " in line for line in touch_lines)
                                   for name in ("DOWN", "MOVE", "UP"))
            assert "codec_name=h264" in video_probe and "width=360" in video_probe and "height=640" in video_probe
            frame_match = re.search(r"nb_read_frames=(\d+)", video_probe)
            assert frame_match and int(frame_match.group(1)) >= 70, video_probe
            assert audio_stats["config"] and audio_stats["frames"] >= 150 and audio_stats["bad"] == 0, audio_stats
            if playback:
                deadline = time.monotonic() + 2
                while playback._received < 100 and time.monotonic() < deadline:
                    time.sleep(0.02)
                assert playback._received >= 100 and playback.process.poll() is None, playback_status
            assert "codec_name=aac" in audio_probe and "sample_rate=48000" in audio_probe and "channels=2" in audio_probe
            assert len(pcm) > 100_000 and rms > 100, (len(pcm), rms)
            assert required_actions, "virtual Android did not receive a complete press/drag/release sequence: " + repr(touch_lines)

            print("[PASS] H.264 video: 360x640, " + frame_match.group(1) + " decoded frames")
            print(f"[PASS] AAC sound: {audio_stats['frames']} frames, 48 kHz stereo, PCM RMS={rms:.1f}")
            if playback:
                print(f"[PASS] FFplay decode path: {playback._received} AAC frames reached the local playback process")
                playback.close()
                playback = None
            print("[PASS] remote touch: DOWN -> MOVE -> MOVE -> UP reached the virtual phone over authenticated BLP")
            print("RESULT: VIRTUAL PHONE ↔ PC LAB PASS (real loopback UDP processes; not physical Android/Wi-Fi)")
            if args.listen:
                if not ffplay:
                    print("ffplay not installed; cannot play captured audio", file=sys.stderr)
                else:
                    subprocess.run([ffplay, "-hide_banner", "-loglevel", "error", "-autoexit", str(audio_out)], check=False)
            else:
                print("The lab used a generated 660 Hz test tone. Run with --listen to hear the recorded test audio.")
            return 0
        finally:
            audio_done.set()
            if playback:
                playback.close()
                playback = None
            try:
                audio_sock.close()
            except OSError:
                pass
            if receiver.poll() is None:
                receiver.terminate()
                try:
                    receiver.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    receiver.kill(); receiver.wait()


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"LAB FAIL: {type(exc).__name__}: {exc}", file=sys.stderr)
        raise SystemExit(1)
