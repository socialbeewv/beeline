#!/bin/bash
# Builds Beeline and installs it to ~/Applications. Safe to run again after changes.
set -euo pipefail
cd "$(dirname "$0")"

echo "Building Beeline..."
if ! xcrun --find swift >/dev/null 2>&1; then
  if [ "${BEELINE_UPDATE:-}" = "1" ]; then echo "Command Line Tools missing"; exit 1; fi
  echo ""
  echo "Apple's free Command Line Tools are needed. An install window is opening."
  echo "Click Install, wait for it to finish, then run this again."
  xcode-select --install || true
  exit 1
fi

swift build -c release

APP="$HOME/Applications/Beeline.app"
# Put the new app together in a staging folder first. The installed app is only replaced once the
# new one is completely built and signed, so a failed or interrupted update never leaves you without Beeline.
STAGE="$(mktemp -d)/Beeline.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp .build/release/Beeline "$STAGE/Contents/MacOS/Beeline"
cp Info.plist "$STAGE/Contents/Info.plist"
cp Resources/* "$STAGE/Contents/Resources/"
# Sign with the same identity every time so macOS remembers Beeline's permissions (Accessibility,
# browser access) across updates. A private signing certificate is made once on this Mac and kept
# in the login keychain. If anything goes wrong, fall back to the old one-off signature.
IDENTITY="Beeline Local Signing"
if ! security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
  echo "Setting up Beeline's signing certificate (one time)..."
  TMP="$(mktemp -d)"
  cat > "$TMP/cert.cnf" <<'CNF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Beeline Local Signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  if /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
        -keyout "$TMP/key.pem" -out "$TMP/cert.pem" >/dev/null 2>&1 \
     && /usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
        -out "$TMP/id.p12" -passout pass:beeline >/dev/null 2>&1 \
     && security import "$TMP/id.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
        -P beeline -T /usr/bin/codesign >/dev/null 2>&1; then
    echo "Signing certificate ready."
  else
    echo "Couldn't set up the signing certificate; using a one-off signature instead."
  fi
  rm -rf "$TMP"
fi
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1 \
   && perl -e 'alarm 90; exec @ARGV' codesign --force --sign "$IDENTITY" --identifier com.socialbeewv.beeline "$STAGE" 2>/dev/null; then
  echo "Signed with $IDENTITY."
else
  codesign --force --sign - "$STAGE"
fi

# Swap the new app in: quit the old one, keep it as a backup until the new one is in place.
pkill -x Beeline 2>/dev/null || true
for i in 1 2 3 4 5; do pgrep -x Beeline >/dev/null || break; sleep 1; done
pkill -9 -x Beeline 2>/dev/null || true
mkdir -p "$HOME/Applications"
BACKUP="$HOME/Applications/.Beeline-previous.app"
rm -rf "$BACKUP"
[ -d "$APP" ] && mv "$APP" "$BACKUP"
if mv "$STAGE" "$APP"; then
  rm -rf "$BACKUP"
else
  echo "Couldn't install the new version; putting the previous one back."
  [ -d "$BACKUP" ] && mv "$BACKUP" "$APP"
fi

open "$APP"
echo ""
echo "Done. Look for the gold B in your menu bar."
echo "If macOS asks for Accessibility, turn Beeline on in System Settings. You'll only need to do this once."
