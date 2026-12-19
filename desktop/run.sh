#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PYTHON="${PYTHON:-python3}"
VENV="$ROOT/desktop/venv"

if [[ ! -x "$VENV/bin/python" ]]; then
  "$PYTHON" -m venv "$VENV"
fi
"$VENV/bin/python" -m pip install --upgrade pip
"$VENV/bin/python" -m pip install -r "$ROOT/desktop/requirements.txt"
cmake -S "$ROOT/desktop" -B "$ROOT/desktop/build" -DCMAKE_BUILD_TYPE=Release
cmake --build "$ROOT/desktop/build" --parallel 2
BLINK_BIN="$ROOT/desktop/build/blink" exec "$VENV/bin/python" "$ROOT/desktop/app.py"
