#!/bin/bash
# Builds build/Leo Snip.app (release, arm64).
#
#   scripts/build.sh
#
# Signing is ad hoc unless the local identity of scripts/make-signing-identity.sh exists. An ad-hoc build has a new
# code hash every time, so macOS asks for Screen Recording again after each rebuild (System Settings > Privacy &
# Security > Screen & System Audio Recording). A build signed with the local identity keeps the grant.
# LEO_SNIP_SIGN_IDENTITY=- forces an ad-hoc build.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BUNDLE_ID="local.leovvay.leosnip"
MERGE_SHA256="5738bef6ead5789983b42b24213e91866f92962e5568de526a023bd517ec3eb2"
APP="$ROOT/build/Leo Snip.app"

SIGN_IDENTITY="Leo Snip Local Signing"
SIGN_KEYCHAIN="$HOME/Library/Keychains/leo-snip-signing.keychain-db"
SIGN_KEYCHAIN_SERVICE="leo-snip-signing"
GOT="$(/usr/bin/shasum -a 256 Resources/helper/hybrid_B.py | /usr/bin/cut -d' ' -f1)"
if [ "$GOT" != "$MERGE_SHA256" ]; then
    echo "Resources/helper/hybrid_B.py is not the frozen merge (sha256 $GOT)" >&2
    exit 1
fi

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/LeoSnip"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/helper"
cp "$BIN" "$APP/Contents/MacOS/LeoSnip"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/helper/ocr_helper.py Resources/helper/hybrid_B.py Resources/helper/requirements.txt \
    "$APP/Contents/Resources/helper/"
cp Resources/warmup.png "$APP/Contents/Resources/warmup.png"
cp Resources/Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp scripts/setup-venv.sh "$APP/Contents/Resources/setup-venv.sh"
chmod 755 "$APP/Contents/MacOS/LeoSnip" "$APP/Contents/Resources/setup-venv.sh"

if [ "${LEO_SNIP_SIGN_IDENTITY:-}" != "-" ] && [ -f "$SIGN_KEYCHAIN" ]; then
    # The keychain locks at logout; its password is in the login keychain.
    /usr/bin/security unlock-keychain \
        -p "$(/usr/bin/security find-generic-password -s "$SIGN_KEYCHAIN_SERVICE" -w)" "$SIGN_KEYCHAIN"
    /usr/bin/codesign --force --sign "$SIGN_IDENTITY" --keychain "$SIGN_KEYCHAIN" --identifier "$BUNDLE_ID" "$APP"
    SIGNED="signed with \"$SIGN_IDENTITY\""
else
    /usr/bin/codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
    SIGNED="ad-hoc signed"
fi
/usr/bin/codesign --verify --strict "$APP"
echo "built: $APP ($SIGNED)"
