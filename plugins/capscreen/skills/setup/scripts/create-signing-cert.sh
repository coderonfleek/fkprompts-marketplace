#!/usr/bin/env bash
# Create a self-signed code-signing certificate "capscreen-dev" in the login keychain.
# Without it the app is signed ad-hoc, and macOS drops its Screen Recording / Mic / Camera
# permissions every time it is rebuilt (on every plugin update).
# Uses macOS's own /usr/bin/openssl: Homebrew OpenSSL 3 writes .p12 files `security import` rejects.
set -euo pipefail
NAME="${CAPSCREEN_SIGN_IDENTITY:-capscreen-dev}"
if security find-identity -p codesigning 2>/dev/null | grep -q "\"$NAME\""; then
  echo "certificate \"$NAME\" already exists"; exit 0
fi
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
PASS="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl req -x509 -newkey rsa:2048 -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -days 3650 -nodes \
  -subj "/CN=$NAME" -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" -addext "basicConstraints=critical,CA:false" 2>/dev/null
/usr/bin/openssl pkcs12 -export -out "$TMP/c.p12" -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" -passout "pass:$PASS"
security import "$TMP/c.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -T /usr/bin/codesign
echo "created certificate \"$NAME\""
