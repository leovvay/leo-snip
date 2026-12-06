#!/bin/bash
# Builds build/OCR Hotkey.app (release, arm64, ad-hoc signed).
#
#   scripts/build.sh
#
# Ad-hoc signing on purpose: no keychain identity is used. Each rebuild has a new code hash, so macOS may ask for
# Screen Recording again (System Settings > Privacy & Security > Screen & System Audio Recording).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUNDLE_ID="local.leovvay.ocrhotkey"
MERGE_SHA256="5738bef6ead5789983b42b24213e91866f92962e5568de526a023bd517ec3eb2"
APP="$ROOT/build/OCR Hotkey.app"

GOT="$(/usr/bin/shasum -a 256 Resources/helper/hybrid_B.py | /usr/bin/cut -d' ' -f1)"
if [ "$GOT" != "$MERGE_SHA256" ]; then
    echo "Resources/helper/hybrid_B.py is not the frozen merge (sha256 $GOT)" >&2
    exit 1
fi

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/OCRHotkey"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/helper"
cp "$BIN" "$APP/Contents/MacOS/OCRHotkey"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/helper/ocr_helper.py Resources/helper/hybrid_B.py Resources/helper/requirements.txt \
    "$APP/Contents/Resources/helper/"
cp Resources/warmup.png "$APP/Contents/Resources/warmup.png"
cp Resources/Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp scripts/setup-venv.sh "$APP/Contents/Resources/setup-venv.sh"
chmod 755 "$APP/Contents/MacOS/OCRHotkey" "$APP/Contents/Resources/setup-venv.sh"

/usr/bin/codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
/usr/bin/codesign --verify --strict "$APP"
echo "built: $APP"
