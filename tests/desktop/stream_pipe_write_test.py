#!/usr/bin/env python3
"""Regression tests for complete writes to unbuffered H.264 subprocess pipes."""
from pathlib import Path
import ast

ROOT = Path(__file__).resolve().parents[2]
source = (ROOT / "desktop/app.py").read_text(encoding="utf-8")
tree = ast.parse(source)
module = ast.Module(body=[node for node in tree.body if isinstance(node, (ast.FunctionDef, ast.Assign, ast.AnnAssign))], type_ignores=[])
namespace = {}
exec(compile(module, str(ROOT / "desktop/app.py"), "exec"), namespace)
write_all = namespace["write_all"]

class ShortWriter:
    def __init__(self, limit=7):
        self.limit = limit
        self.data = bytearray()
        self.calls = 0

    def write(self, payload):
        self.calls += 1
        part = bytes(payload[:self.limit])
        self.data.extend(part)
        return len(part)

class ZeroWriter:
    def write(self, payload):
        return 0

payload = bytes(range(256)) * 257
writer = ShortWriter(7)
assert write_all(writer, payload) == len(payload)
assert bytes(writer.data) == payload
assert writer.calls > 1

try:
    write_all(ZeroWriter(), b"non-empty")
except BrokenPipeError:
    pass
else:
    raise AssertionError("a zero-length write must fail instead of silently truncating H.264")

assert write_all(ShortWriter(), b"") == 0
print("DESKTOP SHORT-PIPE-WRITE REGRESSION: PASS")
