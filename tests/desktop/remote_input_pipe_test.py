#!/usr/bin/env python3
"""Regression tests for the asynchronous, bounded desktop control writer."""
from __future__ import annotations

import threading
import time
import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "desktop"))
from remote_input import (  # noqa: E402
    ACTION_DOWN, ACTION_MOVE, ACTION_UP, SYSTEM_BACK,
    ControlPipeWriter, encode_system, encode_touch,
)


class BlockingPipe:
    def __init__(self):
        self.entered = threading.Event()
        self.release = threading.Event()
        self.writes = []

    def write(self, value):
        self.entered.set()
        self.release.wait(timeout=2.0)
        self.writes.append(bytes(value))
        return len(value)

    def flush(self):
        return None


class FakeProcess:
    def __init__(self, pipe):
        self.stdin = pipe
        self.return_code = None

    def poll(self):
        return self.return_code


class AsyncControlPipeTest(unittest.TestCase):
    def test_send_returns_without_waiting_for_slow_pipe(self):
        pipe = BlockingPipe()
        process = FakeProcess(pipe)
        writer = ControlPipeWriter(process)
        try:
            self.assertTrue(writer.send(encode_system(1, SYSTEM_BACK)))
            self.assertTrue(pipe.entered.wait(0.5))
            started = time.monotonic()
            self.assertTrue(writer.send(encode_system(2, SYSTEM_BACK)))
            self.assertLess(time.monotonic() - started, 0.05)
        finally:
            pipe.release.set()
            writer.stop()

    def test_queue_is_bounded_and_old_moves_are_replaced(self):
        pipe = BlockingPipe()
        process = FakeProcess(pipe)
        writer = ControlPipeWriter(process)
        try:
            self.assertTrue(writer.send(encode_system(1, SYSTEM_BACK)))
            self.assertTrue(pipe.entered.wait(0.5))
            for seq in range(1, 100):
                payload = encode_touch(ACTION_MOVE, seq, 100, 0.5, 0.5)
                self.assertTrue(writer.send(payload))
            self.assertLessEqual(writer.pending_count, ControlPipeWriter.MAX_PENDING)
            # Eight queue slots are deliberately reserved for non-move input.
            self.assertLessEqual(writer.pending_count, ControlPipeWriter.MAX_PENDING - ControlPipeWriter.MOVE_RESERVE)
            self.assertTrue(writer.send(encode_touch(ACTION_UP, 101, 120, 0.5, 0.5)))
            self.assertLessEqual(writer.pending_count, ControlPipeWriter.MAX_PENDING)
        finally:
            pipe.release.set()
            writer.stop()

    def test_closed_process_rejects_new_control(self):
        pipe = BlockingPipe()
        process = FakeProcess(pipe)
        writer = ControlPipeWriter(process)
        process.return_code = 0
        try:
            self.assertFalse(writer.send(encode_system(1, SYSTEM_BACK)))
        finally:
            pipe.release.set()
            writer.stop()


if __name__ == "__main__":
    unittest.main(verbosity=2)
