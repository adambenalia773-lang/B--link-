#!/usr/bin/env python3
"""Exercise the Tk Arabic shaping adapter without network-installed packages."""
import importlib
import sys
import types
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "desktop"))

reshaper_module = types.ModuleType("arabic_reshaper")
class FakeArabicReshaper:
    def __init__(self, config):
        self.config = config
    def reshape(self, text):
        return "SHAPED:" + text
reshaper_module.ArabicReshaper = FakeArabicReshaper

bidi_module = types.ModuleType("bidi")
bidi_module.__path__ = []
algorithm_module = types.ModuleType("bidi.algorithm")
def fake_get_display(text, base_dir=None):
    assert base_dir == "R"
    return "RTL:" + text
algorithm_module.get_display = fake_get_display
sys.modules["arabic_reshaper"] = reshaper_module
sys.modules["bidi"] = bidi_module
sys.modules["bidi.algorithm"] = algorithm_module

app = importlib.import_module("app")
assert app.ARABIC_LAYOUT_AVAILABLE
assert app.ui_text("B-Link Nova") == "B-Link Nova"
assert app.ui_text("العربية") == "RTL:SHAPED:العربية"
assert app.ui_text("رمز QR: 1234") == "RTL:SHAPED:رمز QR: 1234"
print("DESKTOP ARABIC RTL ADAPTER: PASS")
