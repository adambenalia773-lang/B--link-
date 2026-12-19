#!/usr/bin/env python3
"""Regression checks for B-Link Nova branding and the desktop UI shell."""
from pathlib import Path
import ast

ROOT = Path(__file__).resolve().parents[2]
APP = (ROOT / "desktop/app.py").read_text(encoding="utf-8")
TREE = ast.parse(APP)

assert 'APP_VERSION = "0.9.1-dev"' in APP
assert 'B-Link Nova · Desktop' in APP and 'B-LINK NOVA' in APP
assert 'def _make_scrollable_page' in APP
assert 'self.screen_tab_shell, self.screen_tab' in APP
assert 'self.files_tab_shell, self.files_tab' in APP
assert 'self.devices_tab_shell, self.devices_tab' in APP
assert 'def _quick_start_receive' in APP
assert 'def _quick_open_devices' in APP
assert 'def _quick_open_files' in APP
assert 'self.log_expanded = False' in APP
assert 'عرض السجل  +' in APP and 'إخفاء السجل  −' in APP
assert 'name = f"B-Link-PC-{hostname}.{SERVICE_TYPE}"' in APP, "Keep discovery prefix compatible with Android's computer classifier"
android_main = (ROOT / "android/app/src/main/java/org/blink/app/MainActivity.kt").read_text(encoding="utf-8")
assert 'device.name.startsWith("B-Link-PC-", true)' in android_main, "Android must continue recognizing desktop peers"
assert 'SERVICE_TYPE = "_blink._udp.local."' in APP

logo = ROOT / "desktop/assets/b-link-nova-mark.png"
assert logo.is_file() and logo.stat().st_size > 10_000
assert logo.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n"
android_logo = ROOT / "android/app/src/main/res/drawable-nodpi/b_link_nova_logo.png"
assert android_logo.is_file() and android_logo.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n"
strings = (ROOT / "android/app/src/main/res/values/strings.xml").read_text(encoding="utf-8")
manifest = (ROOT / "android/app/src/main/AndroidManifest.xml").read_text(encoding="utf-8")
assert '<string name="app_name">B-Link Nova</string>' in strings
assert 'android:icon="@mipmap/ic_launcher"' in manifest
assert (ROOT / "android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png").is_file()
assert (ROOT / "desktop/assets/b-link-nova.ico").is_file()

# Guard the Tk main class from accidental duplicate UI method definitions.
main_classes = [node for node in TREE.body if isinstance(node, ast.ClassDef) and node.name == "BLinkDesktop"]
assert len(main_classes) == 1
method_names = [node.name for node in main_classes[0].body if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))]
assert len(method_names) == len(set(method_names)), "Duplicate desktop class method detected"
assert 'arabic_reshaper.ArabicReshaper' in APP and 'get_display' in APP
assert 'def ui_text(value: str)' in APP and 'base_dir="R"' in APP
requirements = (ROOT / "desktop/requirements.txt").read_text(encoding="utf-8")
assert "arabic-reshaper" in requirements and "python-bidi" in requirements
print("B-LINK NOVA BRAND/UI REGRESSION: PASS")
