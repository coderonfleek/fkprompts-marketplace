#!/usr/bin/env bash
# Install or update capscreen from this plugin.
#
# The plugin folder is replaced on every plugin update, so capscreen is copied to a stable place and built
# there. macOS ties Screen Recording / Mic / Camera permissions to the app's location and signature, so a
# stable home keeps them across updates.
#   app:        ~/Library/Application Support/capscreen/app      (override: CAPSCREEN_HOME)
#   recordings: ~/Movies/capscreen                               (override: CAPSCREEN_RECORDINGS_DIR)
#   command:    ~/.local/bin/capscreen
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$(cd "$HERE/../../../source" && pwd)"
DEST="${CAPSCREEN_HOME:-$HOME/Library/Application Support/capscreen/app}"
REC="${CAPSCREEN_RECORDINGS_DIR:-$HOME/Movies/capscreen}"

# 1. Requirements
missing=()
major="$(sw_vers -productVersion | cut -d. -f1)"
(( major >= 15 )) || missing+=("macOS 15 or newer (this Mac has $(sw_vers -productVersion))")
command -v swiftc  >/dev/null || missing+=("Xcode Command Line Tools — run: xcode-select --install")
for t in ffmpeg ffprobe jq; do command -v "$t" >/dev/null || missing+=("$t — run: brew install ${t/ffprobe/ffmpeg}"); done
command -v python3 >/dev/null || missing+=("Python 3 — run: brew install python")
if (( ${#missing[@]} )); then
  echo "capscreen: missing requirements:" >&2; printf '  - %s\n' "${missing[@]}" >&2; exit 2
fi

# 2. Copy the source (keeps the built app, recordings link and state)
mkdir -p "$DEST" "$REC"
rsync -a --delete --exclude '/bin/Capscreen.app/' --exclude '/bin/capscreen-recorder' \
  --exclude '/recordings' --exclude '/.capscreen/' "$SRC/" "$DEST/"
[[ -e "$DEST/recordings" ]] || ln -s "$REC" "$DEST/recordings"
chmod +x "$DEST/bin/capscreen" "$DEST/build.sh"

# 3. Build and sign the recorder app
"$DEST/build.sh"

# 4. Put `capscreen` on PATH
mkdir -p "$HOME/.local/bin"
ln -sf "$DEST/bin/capscreen" "$HOME/.local/bin/capscreen"

echo
echo "capscreen installed"
echo "  app:        $DEST/bin/Capscreen.app"
echo "  recordings: $REC"
echo "  command:    ~/.local/bin/capscreen"
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo "  note: add ~/.local/bin to your PATH (e.g. in ~/.zshrc) to type capscreen in a terminal";; esac
if security find-identity -p codesigning 2>/dev/null | grep -q '"capscreen-dev"'; then
  echo "  signing:    capscreen-dev certificate (permissions survive updates)"
else
  echo "  signing:    ad-hoc. Run create-signing-cert.sh so macOS keeps permissions across updates."
fi
