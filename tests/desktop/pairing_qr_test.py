#!/usr/bin/env python3
"""Regression tests for B-Link desktop QR payload and raster generation."""
from pathlib import Path
import sys
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "desktop"))
from pairing_qr import create_qr_image, pairing_uri

uri = pairing_uri("192.168.1.20", 47000, "a1b2c3d4e5f60718293a", 1_900_000_000_000)
parsed = urlsplit(uri)
params = parse_qs(parsed.query)
assert parsed.scheme == "blink" and parsed.netloc == "pair"
assert params["v"] == ["1"] and params["host"] == ["192.168.1.20"]
assert params["port"] == ["47000"] and params["code"] == ["a1b2c3d4e5f60718293a"]
assert params["exp"] == ["1900000000000"]

image = create_qr_image(uri)
try:
    assert image.mode == "RGB" and image.width == image.height and image.width >= 180
    colors = image.getcolors(maxcolors=image.width * image.height)
    assert colors and len(colors) == 2, "QR should be crisp black and white, without interpolation"
finally:
    image.close()

for args in (
    ("", 47000, "a1b2c3d4e5f60718293a", 1),
    ("8.8.8.8", 47000, "a1b2c3d4e5f60718293a", 1),
    ("169.254.10.20", 47000, "a1b2c3d4e5f60718293a", 1),
    ("100.64.0.1", 47000, "a1b2c3d4e5f60718293a", 1),
    ("192.168.1.20", 0, "a1b2c3d4e5f60718293a", 1),
    ("192.168.1.20", 47000, "bad", 1),
):
    try:
        pairing_uri(*args)
    except ValueError:
        pass
    else:
        raise AssertionError(f"invalid pairing QR inputs were accepted: {args!r}")

print("DESKTOP_PAIRING_QR: PASS (payload, LAN validation, expiry, crisp QR raster)")
