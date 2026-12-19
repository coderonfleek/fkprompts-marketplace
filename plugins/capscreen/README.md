# capscreen

Your own Loom on macOS. Record one window with your mic, the computer's sound and a round camera bubble, from the menu bar, a hotkey or by asking Claude. Then play, rename, trim and share Google Drive links from a private library on your Mac.

Part of the [FK Prompts marketplace](../../README.md).

## Install

In Claude Code:

```
/plugin marketplace add coderonfleek/fkprompts-marketplace
/plugin install capscreen@fkprompts
/capscreen:setup
```

Setup builds the app on your Mac (about a minute), creates a signing certificate so macOS remembers its permissions, and walks you through Screen Recording, Microphone and Camera access.

## Use

- Ask Claude: "record my Chrome window with my camera", "pause", "stop", "open my recordings library", "upload my latest recording to Drive".
- Or type `/capscreen:capscreen start chrome` and `/capscreen:capscreen stop`.
- Or use the menu bar: ⌥⇧R to record or stop, ⌥⇧P to pause or resume.

Recordings are saved to `~/Movies/capscreen/YYYY-MM-DD/`. The app lives in `~/Library/Application Support/capscreen/app`.

## Update

`/plugin marketplace update fkprompts`, then run `/capscreen:setup` again. Your recordings, Drive sign-in and permissions are kept.

## Requirements

macOS 15 or newer, Xcode Command Line Tools, ffmpeg, jq and Python 3. Setup lists anything missing. Google Drive sharing needs your own free Google Cloud OAuth client; the app can only see files it uploaded.

## Uninstall

Quit capscreen from the menu bar, run `/plugin uninstall capscreen@fkprompts`, then delete `~/Library/Application Support/capscreen` and `~/.local/bin/capscreen`. Optionally remove the `capscreen-dev` certificate in Keychain Access. Your recordings in `~/Movies/capscreen` are left alone.

## Credits

Fonts: Hanken Grotesk and JetBrains Mono, SIL Open Font License. Built with Claude Code. How it was built, step by step: https://fkprompts.gumroad.com/l/capscreen-build-guide
