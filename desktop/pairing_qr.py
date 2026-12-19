"""Single-source B-Link desktop QR encoder with strict payload validation."""
from __future__ import annotations

import ipaddress
import re
from urllib.parse import urlencode


def pairing_uri(host: str, port: int, code: str, expires_at_ms: int) -> str:
    address = ipaddress.ip_address(host)
    rfc1918 = (
        ipaddress.ip_network("10.0.0.0/8"),
        ipaddress.ip_network("172.16.0.0/12"),
        ipaddress.ip_network("192.168.0.0/16"),
    )
    if not isinstance(address, ipaddress.IPv4Address) or not any(address in network for network in rfc1918):
        raise ValueError("QR host must be an RFC1918 IPv4 address on the local network")
    if not 1 <= int(port) <= 65535:
        raise ValueError("QR port must be between 1 and 65535")
    normalized_code = str(code).strip().lower()
    if not re.fullmatch(r"[0-9a-f]{20}", normalized_code):
        raise ValueError("pairing code must contain exactly 20 hexadecimal characters")
    if int(expires_at_ms) <= 0:
        raise ValueError("QR expiry timestamp must be positive")
    return "blink://pair?" + urlencode({
        "v": "1", "host": str(address), "port": str(int(port)),
        "code": normalized_code, "exp": str(int(expires_at_ms)),
    })


def create_qr_image(payload: str, box_size: int = 6):
    """Return a crisp RGB Pillow image; Pillow/qrcode errors intentionally propagate."""
    import qrcode
    from PIL import Image

    if not isinstance(payload, str) or not payload.startswith("blink://pair?"):
        raise ValueError("QR payload is not a B-Link pairing URI")
    if box_size < 2 or box_size > 12:
        raise ValueError("QR box size is outside the supported range")
    qr = qrcode.QRCode(
        version=None,
        error_correction=qrcode.constants.ERROR_CORRECT_M,
        box_size=box_size,
        border=4,
    )
    qr.add_data(payload)
    qr.make(fit=True)
    return qr.make_image(fill_color="black", back_color="white").convert("RGB")
