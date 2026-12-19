"""Bounded B-Link remote-input wire encoders (payloads are Noise-authenticated by BLP)."""
from __future__ import annotations

from collections import deque
import struct
import threading
import time

TOUCH_VERSION = 2
KEYBOARD_VERSION = 3
MAX_CONTROL_PAYLOAD = 320
MAX_TEXT_BYTES = 256

ACTION_DOWN = 0
ACTION_POINTER_DOWN = 1
ACTION_MOVE = 2
ACTION_POINTER_UP = 3
ACTION_UP = 4
ACTION_CANCEL = 5
POINTER_NONE = 0xFF

KEY_DOWN = 0
KEY_UP = 1
SYSTEM_BACK = 1
SYSTEM_HOME = 2
SYSTEM_RECENTS = 3
SYSTEM_NOTIFICATIONS = 4
SYSTEM_QUICK_SETTINGS = 5


def _next_sequence(value: int) -> int:
    value = (value + 1) & 0xFFFFFFFF
    return value or 1


def encode_touch(action: int, sequence: int, elapsed_ms: int,
                 x: float | None = None, y: float | None = None) -> bytes:
    if action not in range(6) or sequence == 0 or not 0 <= elapsed_ms <= 5000:
        raise ValueError("invalid touch action, sequence, or elapsed time")
    if action == ACTION_CANCEL:
        if x is not None or y is not None:
            raise ValueError("cancel events cannot carry pointer coordinates")
        action_pointer, count, body = POINTER_NONE, 0, b""
    else:
        if x is None or y is None or not (0.0 <= x <= 1.0 and 0.0 <= y <= 1.0):
            raise ValueError("touch coordinates must be normalized to [0, 1]")
        action_pointer = 0 if action in (ACTION_DOWN, ACTION_UP) else POINTER_NONE
        count = 1
        body = struct.pack("!Bff", 0, float(x), float(y))
    header = struct.pack("!BBBBII", TOUCH_VERSION, action, action_pointer,
                         count, sequence, elapsed_ms)
    payload = header + body
    if len(payload) > 57:
        raise ValueError("touch message exceeds protocol limit")
    return payload


def encode_key(sequence: int, action: int, key_code: int, meta_state: int = 0) -> bytes:
    if sequence == 0 or action not in (KEY_DOWN, KEY_UP):
        raise ValueError("invalid keyboard action or sequence")
    if not 0 <= key_code <= 288 or meta_state & ~0x0007107F:
        raise ValueError("key code or modifier flags outside allowed range")
    body = struct.pack("!BHI", action, key_code, meta_state)
    return struct.pack("!BBIH", KEYBOARD_VERSION, 1, sequence, len(body)) + body


def encode_text(sequence: int, text: str) -> bytes:
    if sequence == 0 or not text or "\0" in text:
        raise ValueError("text must be non-empty and contain no NUL")
    body = text.encode("utf-8", "strict")
    if len(body) > MAX_TEXT_BYTES:
        raise ValueError("text chunk exceeds 256 UTF-8 bytes")
    return struct.pack("!BBIH", KEYBOARD_VERSION, 2, sequence, len(body)) + body


def encode_system(sequence: int, action: int) -> bytes:
    if sequence == 0 or action not in range(SYSTEM_BACK, SYSTEM_QUICK_SETTINGS + 1):
        raise ValueError("unknown system action")
    return struct.pack("!BBIH", KEYBOARD_VERSION, 3, sequence, 1) + bytes((action,))


def frame_for_stdin(payload: bytes) -> bytes:
    if not payload or len(payload) > MAX_CONTROL_PAYLOAD:
        raise ValueError("control payload outside the 1..320 byte pipe limit")
    return struct.pack("!H", len(payload)) + payload


class ControlPipeWriter:
    """Asynchronous bounded writer for the desktop -> blink control pipe.

    Tk callbacks only enqueue small authenticated packets; a dedicated worker
    performs blocking pipe writes. When congested, old pointer MOVE samples are
    discarded before press/release/system commands, keeping input near the live edge.
    """

    MAX_PENDING = 64
    MOVE_RESERVE = 8

    def __init__(self, process, on_error=None):
        self.process = process
        self.on_error = on_error
        self._queue = deque()
        self._condition = threading.Condition()
        self._running = True
        self._thread = threading.Thread(target=self._run, name="B-Link-Control-Pipe", daemon=True)
        self._thread.start()

    @property
    def pending_count(self) -> int:
        with self._condition:
            return len(self._queue)

    def send(self, payload: bytes) -> bool:
        framed = frame_for_stdin(payload)
        is_move = len(payload) >= 2 and payload[0] == TOUCH_VERSION and payload[1] == ACTION_MOVE
        with self._condition:
            if not self._running or self.process.poll() is not None:
                return False
            # Reserve a few slots for DOWN/UP/CANCEL, keyboard and system actions.
            if is_move and len(self._queue) >= self.MAX_PENDING - self.MOVE_RESERVE:
                for index, queued in enumerate(self._queue):
                    if queued[1]:
                        del self._queue[index]
                        break
                else:
                    return False
            elif len(self._queue) >= self.MAX_PENDING:
                for index, queued in enumerate(self._queue):
                    if queued[1]:
                        del self._queue[index]
                        break
                else:
                    return False
            self._queue.append((framed, is_move))
            self._condition.notify()
            return True

    def _run(self):
        while True:
            with self._condition:
                if not self._queue and self._running:
                    self._condition.wait(timeout=0.05)
                if not self._queue and (not self._running or self.process.poll() is not None):
                    self._running = False
                    return
                if not self._queue:
                    continue
                framed, _is_move = self._queue.popleft()
            try:
                pipe = getattr(self.process, "stdin", None)
                if pipe is None or self.process.poll() is not None:
                    raise BrokenPipeError("B-Link control pipe is closed")
                pipe.write(framed)
                pipe.flush()
            except Exception as exc:
                with self._condition:
                    self._running = False
                    self._queue.clear()
                    self._condition.notify_all()
                if self.on_error:
                    try:
                        self.on_error(exc)
                    except Exception:
                        pass
                return

    def stop(self, timeout: float = 0.5):
        with self._condition:
            self._running = False
            self._queue.clear()
            self._condition.notify_all()
        self._thread.join(timeout=max(0.0, timeout))
