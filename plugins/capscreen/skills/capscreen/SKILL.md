---
name: capscreen
description: Record a window on this Mac to a video file with capscreen, a lean Loom replacement. Use when the user asks to record, screen-record or capture a window, app or their screen, pause, resume or stop a recording, check if one is running, open their recordings library, or upload a recording to Google Drive for a share link.
---

# capscreen — window screen recording

The user has the `capscreen` recorder from the capscreen plugin: the command `capscreen` (`~/.local/bin/capscreen`, linked to `~/Library/Application Support/capscreen/app/bin/capscreen`). Always use it, never rebuild recording logic with prompts or other tools.

**Not installed?** If `command -v capscreen` and `~/.local/bin/capscreen` both fail, follow the `setup` skill of this plugin (`/capscreen:setup`) first, then continue.

```bash
capscreen windows            # numbered list: number, [window id], app, title, size
capscreen start <target> [--no-mic | --mic <name|id>] [--system-audio] [--cam | --cam=<name|id>] [--no-preview]
                             # target = window id (preferred), list number, or app/title text matching exactly one window
capscreen mics | cams        # list microphones / cameras (default marked)
capscreen setup              # ask macOS for Screen/Mic/Camera access for Capscreen.app
capscreen ui                 # open the menu-bar app / its popover (hotkeys ⌥⇧R record/stop, ⌥⇧P pause/resume)
capscreen pick               # open the visual window picker (user clicks a thumbnail to record)
capscreen pause | resume     # pause/resume; paused time is cut out of the video
capscreen status             # running or paused, seconds recorded, which file
capscreen stop               # stop + finalize; prints saved path, length, size
capscreen library            # open the web library (browse, play, rename, share, delete recordings)
capscreen upload [id|latest] # upload to the user's Google Drive, prints a share link (anyone with the link can view)
capscreen drive              # Drive connection status; `drive connect` signs in via the library
```

## Flow

1. **Start**: run `capscreen windows`. If the user named an app/window and exactly one row matches, start it with its **window id** (list numbers shift as windows open/close). If several match or it's unclear, show the matching rows briefly and ask which one. If the user gave no target, ask which window, showing the list.
2. `capscreen start <id>` returns at once; the recorder keeps running in the background across turns. Tell the user what is recording, which mic (or that audio is off), and that they can say "stop" when done.
   Defaults: mic ON, system audio OFF, camera OFF. "with computer sound"/"include the video's audio" → `--system-audio`; "with my camera"/"facecam"/"bubble" → `--cam` (a live bubble sits on the recorded window where it will appear in the video; the user can drag it to move it in the recording, and its pill has Pause/Resume and Stop buttons).
   Mic is ON by default (system default input). User says "no audio"/"silent" → `--no-mic`; names a mic ("use my AirPods") → `--mic <name>` (check `capscreen mics` if unsure).
3. **Pause/resume**: "pause"/"hold on"/"wait" → `capscreen pause`; "resume"/"continue"/"go again" → `capscreen resume`. Tell the user it's paused and how to resume or stop.
4. **Stop**: `capscreen stop` (also works while paused), then report the saved file path, length and size.

If the user wants to pick visually ("show me my windows", "let me choose"), run `capscreen pick`. The menu-bar app shows the same recordings, so starting here and stopping from the menu bar (or vice versa) is fine.

If `/capscreen` is run with args, map them directly: `/capscreen start chrome`, `/capscreen stop`, `/capscreen status`, `/capscreen windows`.

## Facts
- One recording at a time; `start` refuses while one runs (run `capscreen status` / `capscreen stop`).
- Each stop also writes a library entry (`recordings/.library/<day>/<id>.json` + poster) for the web library and Drive sharing.
- Files: one folder per day: `~/Movies/capscreen/YYYY-MM-DD/YYYY-MM-DD_HH-MM-SS_<app>.mp4` (H.264 ~30fps, cursor, one AAC track; mic + system audio are mixed on stop). `CAPSCREEN_RECORDINGS_DIR` overrides the folder; `CAPSCREEN_MIC` sets the default mic (name/id or `off`).
- Recording runs inside **Capscreen.app** (launched by `capscreen`), which owns the permissions. Exit 3 / "cannot read windows" / "declined TCCs" = Screen Recording not granted to capscreen (common right after a rebuild): System Settings > Privacy & Security > Screen & System Audio Recording → enable "capscreen" (or + → `~/Library/Application Support/capscreen/app/bin/Capscreen.app`), then run `capscreen setup` to confirm. If it's listed and enabled but still refused, the entry is stale: remove it with − and re-add `bin/Capscreen.app` with +.
- Exit 8 = camera access missing for capscreen (Privacy & Security > Camera).
- Exit code 6 / "microphone access denied" = same, under Privacy & Security > Microphone. Or record with `--no-mic`.
- The app lives in `~/Library/Application Support/capscreen/app` and is rebuilt from the plugin by `/capscreen:setup`. Don't edit it in place: changes are overwritten on the next update.
- Logs: `~/Library/Logs/capscreen/recorder.log`, `library.log`.
