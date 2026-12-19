---
name: setup
description: Install, update or repair capscreen (the plugin's screen recorder) on this Mac — build the app, put the command on PATH, create its signing certificate and walk through macOS permissions. Use when capscreen isn't installed yet, after the plugin is updated, when permissions keep resetting, or when the user runs /capscreen:setup.
---

# Set up capscreen

capscreen is a native macOS app built from source on this Mac. Do these steps in order and tell the user, in plain words, what each one is for. Never ask for their password: macOS asks them directly.

1. **Install or update.** Run:
   ```bash
   bash "${CLAUDE_SKILL_DIR}/scripts/install.sh"
   ```
   It copies the source to `~/Library/Application Support/capscreen/app`, builds and signs `Capscreen.app`, links `~/.local/bin/capscreen`, and sends recordings to `~/Movies/capscreen`.
   - Exit 2 lists missing requirements (macOS 15+, Xcode Command Line Tools, ffmpeg, jq, Python 3). Offer to install the Homebrew ones; `xcode-select --install` opens an installer the user clicks through. Then run it again.
2. **Signing certificate (once per Mac).** If the install output says "signing: ad-hoc", explain that without a certificate macOS forgets capscreen's permissions after every update, and ask before running:
   ```bash
   bash "${CLAUDE_SKILL_DIR}/scripts/create-signing-cert.sh"
   ```
   Then run step 1 again so the app is signed with it. The first signing shows "codesign wants to access key": the user types their Mac login password and clicks **Always Allow** (not Allow), or every update asks again.
3. **Permissions.** Run `capscreen setup` (use `~/.local/bin/capscreen` if it isn't on PATH). macOS asks to let **capscreen** record the screen, use the microphone and the camera. Screen Recording opens System Settings: the user switches capscreen on there. Run `capscreen setup` again until all three say granted.
   - Listed and switched on but still refused: the entry is stale. Remove capscreen with − and add `~/Library/Application Support/capscreen/app/bin/Capscreen.app` with +.
4. **Try it.** Run `capscreen ui` to open the menu-bar app (hotkeys ⌥⇧R record/stop, ⌥⇧P pause/resume), then suggest a first recording: "record my browser window". `capscreen library` opens the web library.
5. **Google Drive (optional).** Sharing links need the user's own Google Cloud OAuth client (type Desktop app, app published). In the library, open a recording and click **Upload to Drive**: the dialog walks through it. Never ask for the client secret in chat.

Updating the plugin: run step 1 again. Recordings, Drive sign-in and permissions are kept.
