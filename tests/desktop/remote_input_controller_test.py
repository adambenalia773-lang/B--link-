#!/usr/bin/env python3
"""Regression tests for desktop mouse mapping and bounded gesture cancellation."""
import importlib.util
import sys
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "desktop"))
SPEC = importlib.util.spec_from_file_location("blink_desktop_app", ROOT / "desktop/app.py")
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def make_controller():
    app = MODULE.BLinkDesktop.__new__(MODULE.BLinkDesktop)
    app.touch_sequence = 0
    app.mouse_gesture_started = 0.0
    app.last_mouse_move = 0.0
    app.mouse_down = False
    app.viewer_image_box = (100.0, 50.0, 800.0, 600.0)
    app.sent_payloads = []
    app._send_control_payload = lambda payload: app.sent_payloads.append(payload) or True
    return app


# The letterboxed image must map mouse coordinates to the actual phone surface.
app = make_controller()
assert app._viewer_point(SimpleNamespace(x=500, y=350)) == (0.5, 0.5)
assert app._viewer_point(SimpleNamespace(x=50, y=350)) is None
assert app._viewer_point(SimpleNamespace(x=50, y=350), clamp=True) == (0.0, 0.5)

# A normal press/move/release is ordered and maps to v2 touch records.
app = make_controller()
with patch.object(MODULE.time, "monotonic", side_effect=(10.0, 10.03, 10.05)):
    assert app._send_touch(MODULE.ACTION_DOWN, .2, .3)
    assert app._send_touch(MODULE.ACTION_MOVE, .4, .5)
    assert app._send_touch(MODULE.ACTION_UP, .4, .5)
assert [item[1] for item in app.sent_payloads] == [MODULE.ACTION_DOWN, MODULE.ACTION_MOVE, MODULE.ACTION_UP]
assert app.mouse_gesture_started == 0.0

# Holding a mouse button for too long emits exactly one CANCEL; no recursive loop.
app = make_controller()
app.mouse_gesture_started = 20.0
app.last_mouse_move = 20.0
app.mouse_down = True
with patch.object(MODULE.time, "monotonic", return_value=25.1):
    assert app._send_touch(MODULE.ACTION_MOVE, .6, .6) is True
assert len(app.sent_payloads) == 1
assert app.sent_payloads[0][1] == MODULE.ACTION_CANCEL
assert app.mouse_gesture_started == 0.0 and app.mouse_down is False

# Stale move events are rate-limited to protect the control queue.
app = make_controller()
app.mouse_gesture_started = 30.0
app.last_mouse_move = 30.0
with patch.object(MODULE.time, "monotonic", return_value=30.005):
    assert app._send_touch(MODULE.ACTION_MOVE, .1, .1) is False
assert app.sent_payloads == []

print("DESKTOP_REMOTE_INPUT_CONTROLLER: PASS (letterbox mapping, ordered touch, long-gesture cancel, 65 Hz move limit)")
