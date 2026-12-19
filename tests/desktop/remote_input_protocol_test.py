from __future__ import annotations

import struct
import unittest
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "desktop"))

from remote_input import (
    ACTION_CANCEL, ACTION_DOWN, ACTION_MOVE, ACTION_UP, KEY_DOWN, KEY_UP,
    SYSTEM_BACK, encode_key, encode_system, encode_text, encode_touch,
    frame_for_stdin,
)


class RemoteInputProtocolTest(unittest.TestCase):
    def test_touch_wire_matches_android_v2_layout(self):
        payload = encode_touch(ACTION_DOWN, 7, 12, 0.25, 0.75)
        self.assertEqual(payload[:4], bytes((2, ACTION_DOWN, 0, 1)))
        self.assertEqual(struct.unpack("!II", payload[4:12]), (7, 12))
        pointer, x, y = struct.unpack("!Bff", payload[12:])
        self.assertEqual(pointer, 0)
        self.assertAlmostEqual(x, .25)
        self.assertAlmostEqual(y, .75)

    def test_touch_cancel_is_bounded_and_empty(self):
        payload = encode_touch(ACTION_CANCEL, 9, 0)
        self.assertEqual(len(payload), 12)
        self.assertEqual(payload[:4], bytes((2, 5, 255, 0)))

    def test_keyboard_keydown_up_and_modifiers(self):
        down = encode_key(1, KEY_DOWN, 29, 0x1000)
        up = encode_key(2, KEY_UP, 29, 0x1000)
        self.assertEqual(down[:2], bytes((3, 1)))
        self.assertEqual(struct.unpack("!I", down[2:6])[0], 1)
        self.assertEqual(struct.unpack("!BHI", down[8:]), (KEY_DOWN, 29, 0x1000))
        self.assertEqual(up[8], KEY_UP)

    def test_utf8_text_and_limit(self):
        payload = encode_text(3, "مرحبا B-Link")
        self.assertEqual(payload[:2], bytes((3, 2)))
        self.assertEqual(payload[8:].decode("utf-8"), "مرحبا B-Link")
        with self.assertRaises(ValueError):
            encode_text(4, "x" * 257)

    def test_system_navigation_and_stdin_framing(self):
        payload = encode_system(11, SYSTEM_BACK)
        self.assertEqual(payload, struct.pack("!BBIHB", 3, 3, 11, 1, SYSTEM_BACK))
        framed = frame_for_stdin(payload)
        self.assertEqual(struct.unpack("!H", framed[:2])[0], len(payload))
        self.assertEqual(framed[2:], payload)

    def test_invalid_coordinates_and_sequence_rejected(self):
        with self.assertRaises(ValueError):
            encode_touch(ACTION_MOVE, 0, 0, .5, .5)
        with self.assertRaises(ValueError):
            encode_touch(ACTION_UP, 1, 0, 1.1, .5)


if __name__ == "__main__":
    unittest.main(verbosity=2)
