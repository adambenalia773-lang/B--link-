"""Authenticated B-Link AAC-to-local-playback bridge.

The native receiver forwards already-authenticated AAC frames to this process
using a loopback-only UDP socket. No LAN listener is created for audio.
"""
from __future__ import annotations

from dataclasses import dataclass
import socket
import struct
import subprocess
import threading
from typing import Callable

MAGIC = b"BLA1"
_HEADER = struct.Struct("!4sBHBIQH")
# ADTS frequency index table from ISO/IEC 13818-7.
_SAMPLE_RATES = (96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050,
                 16000, 12000, 11025, 8000, 7350)
_RATE_TO_INDEX = {rate: index for index, rate in enumerate(_SAMPLE_RATES)}


@dataclass(frozen=True)
class AudioDatagram:
    kind: int
    sample_rate: int
    channels: int
    frame: int
    pts_us: int
    payload: bytes


def parse_audio_datagram(data: bytes) -> AudioDatagram:
    if len(data) < _HEADER.size:
        raise ValueError("audio bridge datagram is shorter than its header")
    magic, kind, rate, channels, frame, pts_us, size = _HEADER.unpack_from(data)
    if magic != MAGIC or kind not in (0, 1):
        raise ValueError("invalid audio bridge magic or packet kind")
    if not (8000 <= rate <= 65535) or channels not in (1, 2) or frame <= 0:
        raise ValueError("invalid AAC stream metadata")
    if size <= 0 or size > 1150 or len(data) != _HEADER.size + size:
        raise ValueError("invalid AAC payload length")
    return AudioDatagram(kind, rate, channels, frame, pts_us, data[_HEADER.size:])


def make_adts_frame(payload: bytes, sample_rate: int, channels: int) -> bytes:
    if not payload or len(payload) > 8184:
        raise ValueError("AAC payload must contain 1..8184 bytes")
    try:
        frequency_index = _RATE_TO_INDEX[sample_rate]
    except KeyError as exc:
        raise ValueError(f"unsupported ADTS sample rate: {sample_rate}") from exc
    if channels not in (1, 2):
        raise ValueError("ADTS output supports mono or stereo")
    frame_length = len(payload) + 7
    # AAC-LC: audio object type 2 -> ADTS profile field 1.
    header = bytes((
        0xFF,
        0xF1,
        (1 << 6) | (frequency_index << 2) | (channels >> 2),
        ((channels & 3) << 6) | (frame_length >> 11),
        (frame_length >> 3) & 0xFF,
        ((frame_length & 7) << 5) | 0x1F,
        0xFC,
    ))
    return header + payload


def validate_audio_specific_config(config: bytes, sample_rate: int, channels: int) -> bool:
    if len(config) < 2 or len(config) > 64:
        return False
    object_type = config[0] >> 3
    frequency_index = ((config[0] & 0x07) << 1) | (config[1] >> 7)
    channel_config = (config[1] >> 3) & 0x0F
    return (object_type == 2 and frequency_index < len(_SAMPLE_RATES)
            and _SAMPLE_RATES[frequency_index] == sample_rate
            and channel_config == channels)


class AacPlaybackReceiver:
    """Receive BLA1 audio on 127.0.0.1 and play AAC through FFplay."""

    def __init__(self, ffplay: str, on_status: Callable[[str], None] | None = None):
        self.ffplay = ffplay
        self.on_status = on_status or (lambda _message: None)
        self.socket = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 512 * 1024)
        self.socket.bind(("127.0.0.1", 0))
        self.port = int(self.socket.getsockname()[1])
        self.socket.settimeout(0.5)
        self.process = subprocess.Popen(
            [ffplay, "-hide_banner", "-loglevel", "error", "-nodisp", "-f", "aac", "-i", "pipe:0"],
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            bufsize=0,
        )
        self._running = True
        self._write_lock = threading.Lock()
        self._sample_rate = 0
        self._channels = 0
        self._last_frame = 0
        self._received = 0
        self._dropped = 0
        self._thread = threading.Thread(target=self._run, name="B-Link-AAC-Playback", daemon=True)
        self._thread.start()
        self.on_status("استقبال الصوت جاهز؛ ينتظر أول إطار AAC من الهاتف.")

    def _run(self) -> None:
        while self._running:
            try:
                data, source = self.socket.recvfrom(1400)
            except socket.timeout:
                if self.process.poll() is not None:
                    self.on_status("توقف مشغّل الصوت؛ تحقق من جهاز الإخراج الصوتي وFFplay.")
                    self._running = False
                continue
            except OSError:
                break
            if source[0] != "127.0.0.1":
                self._dropped += 1
                continue
            try:
                packet = parse_audio_datagram(data)
                if packet.kind == 0:
                    if not validate_audio_specific_config(packet.payload, packet.sample_rate, packet.channels):
                        raise ValueError("AAC codec configuration does not match its metadata")
                    self._sample_rate = packet.sample_rate
                    self._channels = packet.channels
                    self._last_frame = packet.frame
                    self.on_status(f"تم تهيئة الصوت: AAC-LC · {packet.sample_rate // 1000} kHz · {packet.channels} قناة.")
                    continue
                if not self._sample_rate or packet.sample_rate != self._sample_rate or packet.channels != self._channels:
                    raise ValueError("AAC frame arrived before matching codec configuration")
                if packet.frame <= self._last_frame:
                    self._dropped += 1
                    continue
                if self.process.poll() is not None or self.process.stdin is None:
                    raise BrokenPipeError("FFplay input is closed")
                adts = make_adts_frame(packet.payload, packet.sample_rate, packet.channels)
                with self._write_lock:
                    self.process.stdin.write(adts)
                self._last_frame = packet.frame
                self._received += 1
                if self._received == 1:
                    self.on_status("وصل أول إطار صوتي من الهاتف؛ تشغيل الصوت جارٍ.")
                elif self._received % 100 == 0:
                    self.on_status(f"الصوت مباشر · {self._received} إطاراً · {self._dropped} إطاراً مسقطاً.")
            except (ValueError, BrokenPipeError, OSError) as exc:
                self._dropped += 1
                self.on_status(f"تعذر تشغيل إطار صوتي: {exc}")

    def close(self) -> None:
        if not self._running and self.process.poll() is not None:
            return
        self._running = False
        try:
            self.socket.sendto(b"stop", ("127.0.0.1", self.port))
        except OSError:
            pass
        try:
            self.socket.close()
        except OSError:
            pass
        self._thread.join(timeout=1.0)
        try:
            if self.process.stdin:
                self.process.stdin.close()
        except (BrokenPipeError, OSError):
            pass
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=1.5)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait(timeout=1.0)
