# capscreen

Your own Loom on macOS. Record one window with your mic, the computer's sound and a round camera bubble, from the menu bar, a hotkey or by asking Claude. Then play, rename, trim and share Google Drive links from a private library on your Mac.

Part of the [FK Prompts marketplace](../../README.md).

![Claude runs /capscreen start chrome, then the camera bubble on the recorded window and the library](images/demo.gif)

## How it works

**1. Start from the menu bar, a hotkey or Claude.** Pick your mic, system audio and camera, then click New recording (⌥⇧R) and choose a window.

<p>
  <img src="images/menu-bar.png" alt="capscreen menu-bar popover with source switches" width="260">
  <img src="images/window-picker.png" alt="Window picker with live thumbnails" width="560">
</p>

**2. Record.** Your camera bubble sits on the window you're recording, exactly where it lands in the video, with a timer, Pause and Stop beside it. The controls aren't recorded. The menu bar shows the live timer too.

<p>
  <img src="images/camera-bubble.png" alt="Camera bubble with timer, Pause and Stop on a Calendar window" width="560">
  <img src="images/recording.png" alt="Menu-bar popover while recording" width="260">
</p>

**3. Stop, and find it in your library.** Click Stop and the video is saved a second or two later. The library on your Mac lists every recording by day, with search and sort.

![The capscreen library: recordings grouped by day](images/library.png)

**4. Play, rename and manage it.** Each recording has its own page: player, editable title, details, Copy file path, Download, Show in Finder, Open in QuickTime and Move to Trash.

![The video page: player on the left, details and actions on the right](images/video-page.png)

**5. Trim the start and end.** Drag the handles or press I / O at the playhead. Cuts are frame-accurate. Replace the file (the original goes to the Trash) or save a copy.

![The trim bar with start and end handles](images/trim.png)

**6. Share a link.** Upload to your own Google Drive and copy a view-only link. Turn link sharing off any time.

<img src="images/drive-share.png" alt="Drive panel with a share link, Copy link and the sharing switch" width="420">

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
