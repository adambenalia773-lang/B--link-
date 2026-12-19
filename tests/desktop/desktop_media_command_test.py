#!/usr/bin/env python3
"""Command-level checks for bounded/low-latency desktop H.264 output."""
import importlib.util
import sys
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "desktop"))
SPEC = importlib.util.spec_from_file_location("blink_desktop_app", ROOT / "desktop/app.py")
assert SPEC and SPEC.loader
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)

class FakeVar:
    def get(self):
        return ""

app = MODULE.BLinkDesktop.__new__(MODULE.BLinkDesktop)
app.capture_source_var = FakeVar()

for os_name, expected_input in (("Windows", "gdigrab"), ("Darwin", "avfoundation"), ("Linux", "x11grab")):
    with patch.object(MODULE.platform, "system", return_value=os_name):
        command = app._capture_command(1920, 1080, 60)
    assert expected_input in command, f"missing capture backend for {os_name}"
    assert "-b:v" in command and "-maxrate" in command and "-bufsize" in command
    assert "-bf" in command and command[command.index("-bf") + 1] == "0"
    x264 = command[command.index("-x264-params") + 1]
    for option in ("aud=1", "repeat-headers=1", "bframes=0", "rc-lookahead=0", "sync-lookahead=0"):
        assert option in x264, f"missing {option} for {os_name}"
    assert "-flush_packets" in command and "-avioflags" in command

with patch.object(MODULE.platform, "system", return_value="Linux"):
    low = app._capture_command(854, 480, 15)
    high = app._capture_command(3840, 2160, 60)
low_rate = int(low[low.index("-b:v") + 1])
high_rate = int(high[high.index("-b:v") + 1])
assert 700_000 <= low_rate < high_rate <= 24_000_000
print("DESKTOP_MEDIA_COMMANDS: PASS (Windows/macOS/Linux capture, VBV bitrate bounds, no B-frames/lookahead, low-delay packet flushing)")
