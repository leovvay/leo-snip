#!/bin/bash
# Creates the RapidOCRLite environment the helper runs in. This is the only step that downloads anything.
#
#   scripts/setup-venv.sh [--venv DIR] [--requirements FILE] [--force]
#
# Defaults: venv at ~/Library/Application Support/ocr-hotkey/venv, the pinned (hashed) requirements shipped next to
# this script (app bundle) or in Resources/helper (repo). The app runs the same script on first launch and reads the
# "STEP <name>" lines for its menu status. Does nothing when the venv already matches the requirements.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
UV="${UV:-$HOME/.local/bin/uv}"
VENV="$HOME/Library/Application Support/ocr-hotkey/venv"
REQ=""
FORCE=0

while [ $# -gt 0 ]; do
    case "$1" in
        --venv) VENV="$2"; shift 2 ;;
        --requirements) REQ="$2"; shift 2 ;;
        --force) FORCE=1; shift ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

if [ -z "$REQ" ]; then
    for candidate in "$SCRIPT_DIR/helper/requirements.txt" "$SCRIPT_DIR/../Resources/helper/requirements.txt"; do
        if [ -f "$candidate" ]; then REQ="$candidate"; break; fi
    done
fi
[ -f "$REQ" ] || { echo "requirements file not found" >&2; exit 2; }
[ -x "$UV" ] || { echo "uv not found at $UV (install it: https://docs.astral.sh/uv/)" >&2; exit 3; }

STAMP="$VENV/.requirements.sha256"
WANT="$(/usr/bin/shasum -a 256 "$REQ" | /usr/bin/cut -d' ' -f1)"

if [ "$FORCE" = 0 ] && [ -x "$VENV/bin/python" ] && [ "$(cat "$STAMP" 2>/dev/null || true)" = "$WANT" ]; then
    echo "STEP done"
    exit 0
fi

echo "STEP venv"
mkdir -p "$(dirname "$VENV")"
rm -rf "$VENV"
"$UV" venv --no-project --no-config --python 3.12 "$VENV"

echo "STEP packages"
"$UV" pip install --no-config --python "$VENV/bin/python" --require-hashes --only-binary :all: -r "$REQ"

echo "STEP verify"
"$VENV/bin/python" -I -B -c "import numpy, PIL, rapidocr"

printf '%s' "$WANT" > "$STAMP"
echo "STEP done"
