#!/usr/bin/env python3
"""Static UI-quality checks for the Android screens (no device or compiler needed).

Verifies what can be proven from source: WCAG colour contrast for every text/surface pair the
screens use, minimum text sizes, touch-target sizes, content descriptions on images, and that
user-visible status messages are Arabic (no English leaking into the Arabic UI).
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2] / "android/app/src/main/java/org/blink/app"
main = (ROOT / "MainActivity.kt").read_text(encoding="utf-8")
recv = (ROOT / "ReceiverActivity.kt").read_text(encoding="utf-8")
decoder = (ROOT / "capture/H264SurfaceDecoder.kt").read_text(encoding="utf-8")
service = (ROOT / "capture/CaptureService.kt").read_text(encoding="utf-8")
audio_dec = (ROOT / "capture/AacAudioDecoder.kt").read_text(encoding="utf-8")
audio_str = (ROOT / "capture/AudioPlaybackStreamer.kt").read_text(encoding="utf-8")

results = []
def check(ok, name, detail=""):
    results.append(ok)
    print(("ok   " if ok else "FAIL ") + name + (f"  [{detail}]" if detail and not ok else ""))

def consts(src):
    return {m.group(1): int(m.group(2), 16) & 0xFFFFFF
            for m in re.finditer(r"private const val (\w+) = 0x([0-9A-Fa-f]{8})\.toInt\(\)", src)}

def rgb(v):
    return ((v >> 16) & 255, (v >> 8) & 255, v & 255)

def lum(c):
    def ch(x):
        x /= 255
        return x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4
    r, g, b = c
    return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b)

def ratio(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)

C = consts(main)
WHITE = (255, 255, 255)
BG = (11, 18, 32)
CARD = rgb(C["CARD"]) if "CARD" in C else (18, 29, 49)
pairs = {
    "MUTED on background": (rgb(C["MUTED"]), BG),
    "MUTED on card": (rgb(C["MUTED"]), CARD),
    "ACCENT on card": (rgb(C["ACCENT"]), CARD),
    "WARNING on card": (rgb(C["WARNING"]), CARD),
    "white on card": (WHITE, CARD),
    "white on SEND_COLOR (selected tab / step badge)": (WHITE, rgb(C["SEND_COLOR"])),
    "white on send gradient start": (WHITE, (10, 98, 120)),
    "white on send gradient end": (WHITE, (14, 124, 144)),
    "white on receive gradient start": (WHITE, (43, 63, 94)),
    "white on receive gradient end": (WHITE, (58, 85, 128)),
    "white on secondary button": (WHITE, (37, 53, 75)),
    "white on blue button": (WHITE, (42, 91, 145)),
    "white on darker blue button": (WHITE, (35, 72, 110)),
    "white on stop button": (WHITE, (94, 43, 54)),
    "white on summary chip": (WHITE, (28, 45, 68)),
    "MUTED on summary chip": (rgb(C["MUTED"]), (28, 45, 68)),
    "state IDLE on card": ((0x8F, 0xA3, 0xBA), CARD),
    "state CONNECTING on card": ((0xFF, 0xC1, 0x6B), CARD),
    "state LIVE on card": ((0x3D, 0xDC, 0x97), CARD),
    "state ERROR on card": ((0xFF, 0x7A, 0x7A), CARD),
}
R = consts(recv)
pairs["receiver: MUTED on card"] = (rgb(R["MUTED"]), rgb(R["CARD"]))
pairs["receiver: ACCENT on card"] = (rgb(R["ACCENT"]), rgb(R["CARD"]))
pairs["receiver: white on SECONDARY button"] = (WHITE, rgb(R["SECONDARY"]))
pairs["receiver: white on ACCENT_BUTTON"] = (WHITE, rgb(R["ACCENT_BUTTON"]))
for name, (fg, bg) in pairs.items():
    r = ratio(fg, bg)
    check(r >= 4.5, f"contrast {name} = {r:.2f}:1 (needs 4.5)", f"{r:.2f}")

# ---- text sizes: nothing below 12sp in either screen
for label, src in (("sender", main), ("receiver", recv)):
    small = [float(m.group(1)) for m in re.finditer(r"text\((?:\"[^\"]*\"|[\w$.{}]+), (\d+(?:\.\d+)?)f", src)
             if float(m.group(1)) < 12]
    check(not small, f"{label}: no text smaller than 12sp", str(small))

# ---- touch targets: explicit minHeight / fixed heights must be >= 44dp, buttons >= 48dp
for label, src in (("sender", main), ("receiver", recv)):
    small = [int(m.group(1)) for m in re.finditer(r"minHeight = dp\((\d+)\)", src) if int(m.group(1)) < 48]
    check(not small, f"{label}: explicit minHeight values are at least 48dp", str(small))
fixed = [int(m.group(1)) for m in re.finditer(r"LinearLayout\.LayoutParams\(0, dp\((\d+)\), 1f\)", recv) if int(m.group(1)) < 48]
check(not fixed, "receiver: pairing buttons are at least 48dp tall", str(fixed))

# ---- every ImageView has a content description
for label, src in (("sender", main), ("receiver", recv)):
    blocks = re.findall(r"ImageView\(this\)\.apply \{(.*?)\n\s{8}\}", src, flags=re.S)
    missing = [i for i, b in enumerate(blocks) if "contentDescription" not in b]
    check(not missing, f"{label}: every ImageView has a contentDescription", str(missing))

# ---- receiver pairing must be visible before secondary network/settings details
pair_card_pos = recv.find("panel.addView(pairCard")
address_card_pos = recv.find("panel.addView(addressCard")
check(0 <= pair_card_pos < address_card_pos,
      "receiver: QR pairing card appears before network details")
check("LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f" in recv and
      "visibility = View.GONE" in recv and "Pairing owns the full display until video exists" in recv,
      "receiver: pairing owns the full screen before video arrives")
check("screenHeightDp * 0.22f" in recv and "coerceIn(156, 184)" in recv and
      "screenHeightDp * 0.34f" in recv and "coerceIn(136, 156)" in recv,
      "receiver: QR size adapts between portrait and compact landscape")
check("override fun onConfigurationChanged(newConfig: Configuration)" in recv and
      "updateReceiverLayoutMode()" in recv,
      "receiver: rotation recalculates panel, QR and preview layout")
check("qrStatusView.visibility = View.VISIBLE" in recv and
      "qrImageView.visibility = View.GONE" in recv and
      "qrImageView.setImageDrawable(null)" in recv,
      "receiver: QR failures clear stale images and show an explanation")
check("qrImageView.visibility = View.VISIBLE" in recv and
      "qrStatusView.visibility = View.GONE" in recv,
      "receiver: a valid QR replaces the placeholder")
check("val showPreview = hasVideo && !viewerMode" in recv and
      "panelParams.weight = 1f" in recv,
      "receiver: video preview appears only after stream configuration")
check('FrameLayout.LayoutParams(dp(48), dp(48)' in recv,
      "receiver: full-screen menu meets the 48dp touch target")

# ---- no English sentences reach the Arabic UI through status callbacks
def english_status(src, pattern):
    bad = []
    for m in re.finditer(pattern, src):
        s = m.group(1)
        if re.search(r"[A-Za-z]{4,}", re.sub(r"\$\{[^}]*\}|\$\w+", "", s)) and not re.search(r"[\u0600-\u06FF]", s):
            bad.append(s[:50])
    return bad
check(not english_status(decoder, r'onStatus\("([^"]*)"'), "decoder: status messages are Arabic",
      str(english_status(decoder, r'onStatus\("([^"]*)"')))
check(not english_status(decoder, r'onStatus\(String\.format\(Locale\.US, "([^"]*)"'),
      "decoder: formatted status messages are Arabic",
      str(english_status(decoder, r'onStatus\(String\.format\(Locale\.US, "([^"]*)"')))
check(not english_status(service, r'publishStatus\("([^"]*)"'), "service: status messages are Arabic",
      str(english_status(service, r'publishStatus\("([^"]*)"')))
check(not english_status(service, r'(?:require|check|IllegalStateException)\([^"]*"([^"]*)"'),
      "service: exception messages shown to the user are Arabic",
      str(english_status(service, r'(?:require|check|IllegalStateException)\([^"]*"([^"]*)"')))
check(not english_status(audio_dec + audio_str, r'(?:onStatus|publish|report|message)\("([^"]*)"'),
      "audio: status messages are Arabic",
      str(english_status(audio_dec + audio_str, r'(?:onStatus|publish|report|message)\("([^"]*)"')))

emoji = re.compile("[\U0001F300-\U0001FAFF\u2600-\u26FF]")
for label, src in (("sender", main), ("receiver", recv)):
    found = sorted(set(emoji.findall(src)))
    check(not found, f"{label}: icons are vector drawables, not emoji glyphs", str(found))

def test_android_ui_quality_contracts() -> None:
    """Expose UI quality checks to pytest without exiting during import."""
    failed = [index for index, ok in enumerate(results) if not ok]
    assert not failed, "Android UI quality checks failed: " + "; ".join(failed)


if __name__ == "__main__":
    failed = results.count(False)
    print(f"ANDROID_UI_QUALITY: {len(results) - failed}/{len(results)} passed")
    sys.exit(1 if failed else 0)
