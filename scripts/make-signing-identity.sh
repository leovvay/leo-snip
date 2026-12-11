#!/bin/bash
# Creates a self-signed code-signing identity for local builds, once. scripts/build.sh signs with it when it exists.
#
#   scripts/make-signing-identity.sh
#
# Why: an ad-hoc signature identifies a build by its code hash, so macOS treats every rebuild as a new app and asks
# for Screen Recording again. A build signed with this identity is identified by the bundle id and this certificate,
# which stay the same from build to build, so the grant is given once.
#
# What it creates:
#   - a keychain of its own, ~/Library/Keychains/leo-snip-signing.keychain-db, holding one self-signed certificate
#     ("Leo Snip Local Signing", valid 10 years) and its private key. It is not added to the keychain search list;
#   - that keychain's random password, as the generic password "leo-snip-signing" in your login keychain, so that
#     scripts/build.sh can unlock it without asking.
#
# The certificate is trusted by nothing: it does not get the app past Gatekeeper on another Mac. On this Mac,
# anything that runs as you can sign with it, and a program signed with it under Leo Snip's bundle id gets Leo Snip's
# Screen Recording grant. Delete both items (see the end of this file) to go back to ad-hoc builds.
set -euo pipefail

NAME="Leo Snip Local Signing"
KEYCHAIN="$HOME/Library/Keychains/leo-snip-signing.keychain-db"
SERVICE="leo-snip-signing"

if [ -f "$KEYCHAIN" ]; then
    echo "already there: $KEYCHAIN" >&2
    exit 0
fi

TMP="$(/usr/bin/mktemp -d)"
trap '/bin/rm -rf "$TMP"' EXIT
PW="$(/usr/bin/openssl rand -hex 24)"

cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

# /usr/bin/openssl on purpose: a .p12 written by a newer OpenSSL is refused by `security import`.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
    -passout "pass:$PW" -out "$TMP/identity.p12"

/usr/bin/security create-keychain -p "$PW" "$KEYCHAIN"
/usr/bin/security set-keychain-settings "$KEYCHAIN"   # no auto-lock
/usr/bin/security unlock-keychain -p "$PW" "$KEYCHAIN"
/usr/bin/security import "$TMP/identity.p12" -k "$KEYCHAIN" -P "$PW" -T /usr/bin/codesign >/dev/null
# Without this, codesign's first use of the key raises a keychain dialog.
/usr/bin/security set-key-partition-list -S apple-tool:,apple: -s -k "$PW" "$KEYCHAIN" >/dev/null
/usr/bin/security add-generic-password -U -s "$SERVICE" -a "$USER" -w "$PW" -T /usr/bin/security \
    -j "Password of $KEYCHAIN (scripts/make-signing-identity.sh)"

echo "created: \"$NAME\" in $KEYCHAIN"
echo "scripts/build.sh now signs with it. Grant Screen Recording once more to the next build; later builds keep it."

# To remove:
#   security delete-keychain ~/Library/Keychains/leo-snip-signing.keychain-db
#   security delete-generic-password -s leo-snip-signing
