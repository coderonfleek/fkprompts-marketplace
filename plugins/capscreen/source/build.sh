#!/usr/bin/env bash
# Builds the recorder as a tiny background app: bin/Capscreen.app
#
# Why an app and not a bare binary: macOS attributes camera/mic/screen access to the "responsible" app.
# Launched from Claude Code, that would be Claude Code's helper, which lacks the camera entitlement, so
# macOS refuses camera access without even asking. As its own app (launched via `open`), capscreen gets
# its own permissions that work no matter which terminal or Claude session starts it.
set -euo pipefail
cd "$(dirname "$0")"
APP=bin/Capscreen.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp app/Info.plist "$APP/Contents/Info.plist"
cp app/fonts/*.ttf "$APP/Contents/Resources/"          # FK Prompts brand fonts, registered per-process
swiftc -O -swift-version 5 \
  -framework ScreenCaptureKit -framework AVFoundation -framework AppKit -framework CoreImage \
  -framework SwiftUI -framework ServiceManagement -framework Carbon \
  src/*.swift -o "$APP/Contents/MacOS/capscreen-recorder"
# Sign with the stable self-signed "capscreen-dev" certificate (login keychain) so macOS keeps the app's
# Screen Recording / Mic / Camera permissions across rebuilds. Falls back to ad-hoc (permissions reset each build).
IDENTITY="${CAPSCREEN_SIGN_IDENTITY:-capscreen-dev}"
if security find-identity -p codesigning 2>/dev/null | grep -q "\"$IDENTITY\""; then
  codesign --force --sign "$IDENTITY" --identifier local.capscreen.recorder "$APP"
else
  echo "build: certificate \"$IDENTITY\" not found — signing ad-hoc (macOS will drop permissions after this rebuild)" >&2
  codesign --force --sign - --identifier local.capscreen.recorder "$APP"
fi
ln -sf Capscreen.app/Contents/MacOS/capscreen-recorder bin/capscreen-recorder
echo "Built $APP"
