#!/usr/bin/env bash
set -euo pipefail

# Creates a local code-signing certificate, "OpenOats Local Signing", in your login keychain (once).
# Builds signed with it keep the same identity, so macOS remembers the Microphone, System Audio Recording and
# Accessibility permissions across updates: you allow them once. Without it, every rebuild is a "new" app.
# The certificate is self-signed, valid 10 years, and only ever used on this Mac. Remove it in Keychain Access.

NAME="OpenOats Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "\"$NAME\" already exists."
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
OPENSSL=/usr/bin/openssl # LibreSSL writes a .p12 the keychain can read; OpenSSL 3+ needs -legacy
PASS="openoats-$RANDOM$RANDOM"

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$NAME" \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
  -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
  -addext "basicConstraints=critical,CA:false" 2>/dev/null
"$OPENSSL" pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" -out "$WORK/id.p12" -passout "pass:$PASS"

# -T lets codesign use the key without asking each time.
security import "$WORK/id.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Created \"$NAME\" in your login keychain."
