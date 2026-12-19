#!/usr/bin/env python3
"""capscreen library server: the local web UI for browsing, playing, sharing and managing recordings.

Standard library only. Started by `capscreen library` (which also opens the browser) and bound to 127.0.0.1.
Reads the same files the CLI and menu-bar app use:
  recordings/YYYY-MM-DD/*.mp4                the videos
  recordings/.library/YYYY-MM-DD/<id>.json   metadata (schema v1; `title` is user-editable, `drive` reserved)
  recordings/.library/YYYY-MM-DD/<id>.jpg    poster frame
  .capscreen/current                         the recording in progress, if any

API (JSON; every POST needs the header `X-Capscreen: 1`, which a cross-site page cannot send without a preflight
this server never approves):
  GET  /api/library                      all recordings, newest first, plus the recording in progress
  POST /api/recordings/<id>/title        {"title": "..."}  rename (title only; the file keeps its name)
  POST /api/recordings/<id>/trash        move video + metadata + poster to the Trash
  POST /api/recordings/<id>/reveal       show the file in Finder
  POST /api/recordings/<id>/open         open in the default video app
  POST /api/reindex                      create entries for videos that lack one (capscreen reindex)
  GET  /media/<id>.mp4   /download/<id>   video with HTTP range support (download = attachment)
  GET  /poster/<id>.jpg
Google Drive (see drive.py):
  GET  /api/drive                        connection state
  POST /api/drive/client                 {"json": "<client_secret file text>"}  save the OAuth desktop client
  GET  /drive/connect                    → Google sign-in; Google sends the browser back to /?code=…&state=…
  POST /api/drive/logout
  POST /api/recordings/<id>/upload       start an upload (+ share link) in the background; progress in /api/library
  POST /api/recordings/<id>/cancel       cancel that upload
  POST /api/recordings/<id>/share        {"shared": true|false}  turn the anyone-with-link view link on/off
Trim:
  POST /api/recordings/<id>/trim         {"start": s, "end": s, "mode": "replace"|"copy"}  re-encodes [start, end)
                                         in the background; progress in /api/library (`trim` field)
"""

import json
import mimetypes
import shutil
import os
import re
import signal
import subprocess
import sys
import threading
import time
from datetime import datetime
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, quote, unquote, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent))
import drive  # noqa: E402

WEB = Path(__file__).resolve().parent
ROOT = Path(os.environ.get("CAPSCREEN_ROOT", WEB.parent)).resolve()
REC = Path(os.environ.get("CAPSCREEN_RECORDINGS_DIR", ROOT / "recordings")).resolve()
LIB = REC / ".library"
STATE = ROOT / ".capscreen" / "current"
CLI = ROOT / "bin" / "capscreen"
RECORDER = ROOT / "bin" / "Capscreen.app" / "Contents" / "MacOS" / "capscreen-recorder"
FONTS = ROOT / "app" / "fonts"
PORT = int(os.environ.get("CAPSCREEN_LIBRARY_PORT", "4747"))

ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,200}$")
STAMP_RE = re.compile(r"^(\d{4}-\d{2}-\d{2})_(\d{2})-(\d{2})-(\d{2})")
ALLOWED_HOSTS = {f"127.0.0.1:{PORT}", f"localhost:{PORT}"}

REDIRECT_URI = f"http://127.0.0.1:{PORT}/"
_uploads = {}            # id → {"state": "uploading"|"error", "sent", "total", "error", "cancel": bool}
_uploads_lock = threading.Lock()
_trims = {}              # id → {"state": "trimming"|"error", "progress": 0..1, "error", "mode"}
_trims_lock = threading.Lock()


def tool(name):
    return shutil.which(name) or next((p for p in (f"/opt/homebrew/bin/{name}", f"/usr/local/bin/{name}")
                                       if os.path.exists(p)), name)
_reindex_lock = threading.Lock()
_reindex_running = False


def log(msg):
    print(f"[{datetime.now():%H:%M:%S}] {msg}", flush=True)


def inside(path, base):
    try:
        Path(path).resolve().relative_to(base)
        return True
    except ValueError:
        return False


def created_from_id(rid):
    m = STAMP_RE.match(rid)
    if not m:
        return None
    return datetime.fromisoformat(f"{m[1]}T{m[2]}:{m[3]}:{m[4]}").astimezone().isoformat(timespec="seconds")


def load_entries():
    """id → (json_path or None, entry dict, video path). Videos without an entry get a minimal one."""
    out = {}
    if LIB.is_dir():
        for jp in sorted(LIB.glob("*/*.json")):
            try:
                e = json.loads(jp.read_text())
            except (OSError, ValueError):
                continue
            rid = e.get("id") or jp.stem
            video = (REC / e.get("file", "")).resolve()
            if not ID_RE.match(rid) or not inside(video, REC):
                continue
            out[rid] = (jp, e, video)
    if REC.is_dir():
        for day in sorted(REC.iterdir()):
            if not day.is_dir() or day.name.startswith("."):
                continue
            for v in day.glob("*.mp4"):
                rid = v.stem
                if rid in out or v.name.endswith(".part.mp4") or not ID_RE.match(rid):
                    continue
                st = v.stat()
                app = re.sub(r"^[0-9_-]{19}_", "", rid).replace("-", " ")
                out[rid] = (None, {
                    "version": 1, "id": rid, "file": f"{day.name}/{v.name}", "title": app, "app": app,
                    "window_title": "", "created_at": created_from_id(rid), "duration_s": None,
                    "width": None, "height": None, "size_bytes": st.st_size, "audio": {"mic": None,
                    "system_audio": False}, "camera": None, "poster": None, "drive": None,
                }, v.resolve())
    return out


def public(rid, jp, e, video):
    d = dict(e)
    d["id"] = rid
    d["indexed"] = jp is not None
    d["missing"] = not video.is_file()
    d["path"] = str(video)
    d["video_url"] = f"/media/{rid}.mp4?v={int(video.stat().st_mtime)}" if video.is_file() else f"/media/{rid}.mp4"
    d["download_url"] = f"/download/{rid}"
    poster = jp.with_suffix(".jpg") if jp else None
    d["poster_url"] = f"/poster/{rid}.jpg?v={int(poster.stat().st_mtime)}" if poster and poster.is_file() else None
    with _uploads_lock:
        job = _uploads.get(rid)
        d["upload"] = {k: v for k, v in job.items() if k != "cancel"} if job else None
    with _trims_lock:
        t = _trims.get(rid)
        d["trim"] = dict(t) if t else None
    return d


def probe(video):
    r = subprocess.run([tool("ffprobe"), "-v", "error", "-show_entries", "format=duration,bit_rate:stream=codec_type,width,height",
                        "-of", "json", str(video)], capture_output=True, text=True, timeout=30)
    j = json.loads(r.stdout or "{}")
    fmt = j.get("format", {})
    v = next((st for st in j.get("streams", []) if st.get("codec_type") == "video"), {})
    return {"duration": float(fmt.get("duration") or 0), "bit_rate": int(fmt.get("bit_rate") or 0),
            "width": v.get("width"), "height": v.get("height"),
            "audio": any(st.get("codec_type") == "audio" for st in j.get("streams", []))}


def make_poster(video, poster, duration):
    t = min(2.0, duration / 3)
    subprocess.run([tool("ffmpeg"), "-v", "error", "-y", "-ss", f"{t:.2f}", "-i", str(video), "-frames:v", "1",
                    "-vf", "scale=640:-2", "-q:v", "4", str(poster)], capture_output=True, timeout=60)


def start_trim(rid, jp, entry, video, start, end, mode):
    """Re-encode [start, end) of the video (frame-accurate; hardware H.264 at the original bit rate).
    replace: the original goes to the Trash and the trimmed file takes its name and library entry.
    copy: a new recording "<id>-trimmed" is added next to the original."""
    with _trims_lock:
        if rid in _trims and _trims[rid]["state"] == "trimming":
            return False
        _trims[rid] = {"state": "trimming", "progress": 0.0, "error": None, "mode": mode}

    def run():
        tmp = video.with_name(video.stem + ".trimming.part.mp4")   # *.part.mp4 is never listed or indexed
        try:
            info = probe(video)
            length = end - start
            vbr = max(1_000_000, int(info["bit_rate"] * 0.95)) if info["bit_rate"] else 8_000_000
            cmd = [tool("ffmpeg"), "-v", "error", "-y", "-ss", f"{start:.3f}", "-i", str(video), "-t", f"{length:.3f}",
                   "-map", "0:v:0", "-c:v", "h264_videotoolbox", "-b:v", str(vbr), "-maxrate", str(int(vbr * 1.5)),
                   "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-progress", "pipe:1", "-nostats"]
            if info["audio"]:
                cmd += ["-map", "0:a:0", "-c:a", "aac", "-b:a", "160k"]
            cmd.append(str(tmp))
            log(f"trim {rid}: {start:.2f}–{end:.2f}s ({mode})")
            p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            for line in p.stdout:
                if line.startswith("out_time_us=") and line.strip() != "out_time_us=N/A":
                    done = int(line.split("=")[1]) / 1e6
                    with _trims_lock:
                        _trims[rid]["progress"] = max(0.0, min(0.99, done / max(length, 0.01)))
            err = p.stderr.read()
            if p.wait() != 0 or not tmp.is_file() or tmp.stat().st_size == 0:
                raise RuntimeError((err.strip().splitlines() or ["ffmpeg failed"])[-1])
            new = probe(tmp)

            new_entry = dict(entry)
            new_entry.update(duration_s=round(new["duration"], 3), size_bytes=tmp.stat().st_size,
                             width=new["width"], height=new["height"])
            new_entry["trimmed"] = {"from_s": round(start, 3), "to_s": round(end, 3),
                                    "source_duration_s": entry.get("duration_s"),
                                    "at": datetime.now().astimezone().isoformat(timespec="seconds"),
                                    "source": (entry.get("trimmed") or {}).get("source") or entry["id"]}
            if entry.get("drive"):
                new_entry["drive"] = dict(entry["drive"], outdated=True) if mode == "replace" else None

            if mode == "replace":
                r = subprocess.run([str(RECORDER), "trash", str(video)], capture_output=True, text=True, timeout=30)
                if r.returncode != 0:
                    raise RuntimeError(r.stderr.strip() or "couldn't move the original to the Trash")
                tmp.replace(video)
                out_video, out_json, out_id = video, jp, rid
            else:
                base, n = f"{video.stem}-trimmed", 1
                while (video.parent / f"{base}.mp4").exists():
                    n += 1
                    base = f"{video.stem}-trimmed-{n}"
                out_video = video.with_name(base + ".mp4")
                tmp.replace(out_video)
                out_id = base
                out_json = jp.with_name(base + ".json")
                new_entry.update(id=out_id, file=str(out_video.relative_to(REC)),
                                 title=f"{entry.get('title') or rid} (trimmed)")
            make_poster(out_video, out_json.with_suffix(".jpg"), new["duration"])
            new_entry["poster"] = out_json.with_suffix(".jpg").name if out_json.with_suffix(".jpg").is_file() else None
            tmpj = out_json.with_suffix(".json.tmp")
            tmpj.write_text(json.dumps(new_entry, indent=2, ensure_ascii=False) + "\n")
            tmpj.replace(out_json)
            log(f"trim {rid}: done → {out_id} ({new['duration']:.1f}s)")
            with _trims_lock:
                _trims.pop(rid, None)
                if mode == "copy":
                    _trims[out_id] = {"state": "done", "progress": 1.0, "error": None, "mode": "copy-result"}
        except Exception as ex:  # noqa: BLE001 — shown in the trim bar
            log(f"trim {rid}: failed: {ex}")
            tmp.unlink(missing_ok=True)
            with _trims_lock:
                _trims[rid] = {"state": "error", "progress": 0.0, "error": str(ex), "mode": mode}

    threading.Thread(target=run, daemon=True).start()
    return True


def start_upload(rid, jp, entry, video):
    with _uploads_lock:
        if rid in _uploads and _uploads[rid]["state"] == "uploading":
            return False
        _uploads[rid] = {"state": "uploading", "sent": 0, "total": video.stat().st_size, "error": None,
                         "cancel": False}

    def progress(sent, total):
        with _uploads_lock:
            _uploads[rid].update(sent=sent, total=total)

    def cancelled():
        with _uploads_lock:
            return _uploads[rid]["cancel"]

    def run():
        try:
            log(f"upload {rid}: started")
            d = drive.upload_entry(entry, video, jp, progress, cancelled)
            log(f"upload {rid}: done → {d['share_link']}")
            with _uploads_lock:
                _uploads.pop(rid, None)
        except Exception as ex:  # noqa: BLE001 — shown on the card; user can retry
            log(f"upload {rid}: failed: {ex}")
            with _uploads_lock:
                if _uploads.get(rid, {}).get("cancel"):
                    _uploads.pop(rid, None)
                else:
                    _uploads[rid].update(state="error", error=str(ex))

    threading.Thread(target=run, daemon=True).start()
    return True


def recording_now():
    try:
        lines = STATE.read_text().split("\n")
        pid = int(lines[0])
        os.kill(pid, 0)
    except (OSError, ValueError, IndexError):
        return None
    get = lambda i: lines[i] if len(lines) > i else ""
    try:
        started, total = int(get(4) or 0), int(get(9) or 0)
        paused_since = int(get(8)) if get(8) else None
    except ValueError:
        return None
    now = int(time.time())
    elapsed = now - started - total - ((now - paused_since) if paused_since else 0)
    return {"app": get(3), "window_title": get(10), "file": get(1), "paused": paused_since is not None,
            "elapsed_s": max(0, elapsed)}


def start_reindex():
    """Index videos that lack an entry, in the background (ffprobe + poster per file)."""
    global _reindex_running
    with _reindex_lock:
        if _reindex_running:
            return False
        _reindex_running = True

    def run():
        global _reindex_running
        try:
            r = subprocess.run(["/bin/bash", str(CLI), "reindex"], capture_output=True, text=True, timeout=600,
                               env=cli_env())
            log(f"reindex: {r.stdout.strip().splitlines()[-1] if r.stdout.strip() else r.stderr.strip()}")
        except Exception as ex:  # noqa: BLE001 — log and carry on; the UI just shows unindexed cards
            log(f"reindex failed: {ex}")
        finally:
            with _reindex_lock:
                _reindex_running = False

    threading.Thread(target=run, daemon=True).start()
    return True


def cli_env():
    env = dict(os.environ)
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + env.get("PATH", "/usr/bin:/bin")
    return env


class Handler(BaseHTTPRequestHandler):
    server_version = "capscreen-library"
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        if not self.path.startswith(("/media/", "/poster/", "/api/library")):
            log(f"{self.command} {self.path} → {args[1] if len(args) > 1 else ''}")

    # ---- helpers -------------------------------------------------------------------------------------------
    def host_ok(self):
        if self.headers.get("Host", "") in ALLOWED_HOSTS:
            return True
        self.send_error(HTTPStatus.FORBIDDEN, "Unknown host")
        return False

    def common_headers(self):
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy",
                         "default-src 'self'; img-src 'self' data:; media-src 'self'; style-src 'self'; "
                         "script-src 'self'; font-src 'self'; connect-src 'self'; frame-ancestors 'none'")

    def send_json(self, obj, status=200):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.common_headers()
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_file(self, path, ctype=None, attachment=None, cache="no-cache"):
        try:
            size = path.stat().st_size
            f = path.open("rb")
        except OSError:
            return self.send_error(HTTPStatus.NOT_FOUND)
        with f:
            start, end, status = 0, size - 1, 200
            rng = self.headers.get("Range")
            if rng:
                m = re.match(r"bytes=(\d*)-(\d*)$", rng.strip())
                if not m or (not m[1] and not m[2]):
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{size}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if m[1]:
                    start = int(m[1])
                    end = min(int(m[2]), size - 1) if m[2] else size - 1
                else:
                    start = max(0, size - int(m[2]))
                if start > end or start >= size:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{size}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                status = 206
            self.send_response(status)
            self.common_headers()
            self.send_header("Content-Type", ctype or mimetypes.guess_type(path.name)[0] or "application/octet-stream")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Cache-Control", cache)
            self.send_header("Content-Length", str(end - start + 1))
            if status == 206:
                self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            if attachment:
                self.send_header("Content-Disposition", f'attachment; filename="{attachment}"')
            self.end_headers()
            if self.command == "HEAD":
                return
            f.seek(start)
            left = end - start + 1
            try:
                while left > 0:
                    chunk = f.read(min(1 << 20, left))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    left -= len(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass  # the browser seeks by dropping connections; normal

    def redirect(self, url):
        self.send_response(302)
        self.common_headers()
        self.send_header("Location", url)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def oauth_return(self, q):
        if "error" in q:
            msg = "Google sign-in was cancelled." if q["error"][0] == "access_denied" else f"Google said: {q['error'][0]}"
            drive._pending.pop(q["state"][0], None)
            return self.redirect(f"/?drive_error={quote(msg)}")
        try:
            account = drive.finish_auth(q["state"][0], q["code"][0])
            log(f"drive: connected {account}")
            return self.redirect(f"/?drive_connected={quote(account or '')}")
        except drive.DriveError as ex:
            return self.redirect(f"/?drive_error={quote(str(ex))}")

    def entry(self, rid):
        if not ID_RE.match(rid):
            return None
        return load_entries().get(rid)

    # ---- GET -----------------------------------------------------------------------------------------------
    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        if not self.host_ok():
            return
        path = unquote(urlsplit(self.path).path)

        if path in ("/", "/index.html"):
            q = parse_qs(urlsplit(self.path).query)
            if "state" in q and ("code" in q or "error" in q):   # Google sign-in coming back
                return self.oauth_return(q)
            return self.send_file(WEB / "index.html", "text/html; charset=utf-8", cache="no-store")
        if path == "/drive/connect":
            try:
                url = drive.auth_url(REDIRECT_URI)
            except drive.DriveError as ex:
                return self.redirect(f"/?drive_error={quote(str(ex))}")
            return self.redirect(url)
        if path == "/api/drive":
            st = drive.status()
            st["redirect_uri"] = REDIRECT_URI
            return self.send_json(st)
        if path.startswith("/static/"):
            p = (WEB / "static" / path[len("/static/"):]).resolve()
            return self.send_file(p, cache="no-store") if inside(p, WEB / "static") and p.is_file() else self.send_error(404)
        if path.startswith("/fonts/"):
            p = (FONTS / path[len("/fonts/"):]).resolve()
            ok = inside(p, FONTS) and p.is_file()
            return self.send_file(p, "font/ttf", cache="max-age=86400") if ok else self.send_error(404)

        if path == "/api/ping":
            return self.send_json({"ok": True, "app": "capscreen-library"})
        if path == "/api/library":
            entries = load_entries()
            items = [public(rid, *v) for rid, v in entries.items()]
            items.sort(key=lambda d: d.get("created_at") or d["id"], reverse=True)
            if any(not d["indexed"] and not d["missing"] for d in items):
                start_reindex()
            st = drive.status()
            return self.send_json({"recordings": items, "recording_now": recording_now(),
                                   "indexing": _reindex_running, "folder": str(REC),
                                   "drive": {"connected": st["connected"], "client": st["client"],
                                             "account": st["account"]}})

        m = re.match(r"^/media/(.+)\.mp4$", path) or re.match(r"^/download/(.+)$", path)
        if m:
            e = self.entry(m[1])
            if not e or not e[2].is_file():
                return self.send_error(404)
            name = e[2].name if path.startswith("/download/") else None
            return self.send_file(e[2], "video/mp4", attachment=name)
        m = re.match(r"^/poster/(.+)\.jpg$", path)
        if m:
            e = self.entry(m[1])
            if not e or not e[0]:
                return self.send_error(404)
            return self.send_file(e[0].with_suffix(".jpg"), "image/jpeg", cache="max-age=3600")
        self.send_error(404)

    # ---- POST ----------------------------------------------------------------------------------------------
    def do_POST(self):
        if not self.host_ok():
            return
        if self.headers.get("X-Capscreen") != "1":
            return self.send_error(HTTPStatus.FORBIDDEN, "Missing X-Capscreen header")
        length = int(self.headers.get("Content-Length") or 0)
        if length > 64 * 1024:
            return self.send_error(HTTPStatus.REQUEST_ENTITY_TOO_LARGE)
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return self.send_json({"error": "Body must be JSON"}, 400)
        path = unquote(urlsplit(self.path).path)

        if path == "/api/reindex":
            return self.send_json({"started": start_reindex()})
        if path == "/api/drive/client":
            try:
                drive.set_client(str(body.get("json", "")))
            except drive.DriveError as ex:
                return self.send_json({"error": str(ex)}, 400)
            return self.send_json(drive.status())
        if path == "/api/drive/logout":
            drive.logout()
            return self.send_json(drive.status())

        m = re.match(r"^/api/recordings/([^/]+)/(title|trash|reveal|open|upload|cancel|share|trim|trim-dismiss)$", path)
        if not m:
            return self.send_error(404)
        rid, action = m[1], m[2]
        e = self.entry(rid)
        if not e:
            return self.send_json({"error": "No such recording"}, 404)
        jp, entry, video = e

        if action == "title":
            title = " ".join(str(body.get("title", "")).split())[:200]
            if not title:
                title = entry.get("app") or rid
                if entry.get("window_title"):
                    title += f" — {entry['window_title']}"
            if jp is None:
                return self.send_json({"error": "This recording is still being indexed. Try again in a moment."}, 409)
            entry["title"] = title
            tmp = jp.with_suffix(".json.tmp")
            tmp.write_text(json.dumps(entry, indent=2, ensure_ascii=False) + "\n")
            tmp.replace(jp)
            log(f"renamed {rid} → {title}")
            return self.send_json(public(rid, jp, entry, video))

        if action in ("trim", "trim-dismiss"):
            if action == "trim-dismiss":
                with _trims_lock:
                    if _trims.get(rid, {}).get("state") != "trimming":
                        _trims.pop(rid, None)
                return self.send_json({"ok": True})
            if jp is None or not video.is_file():
                return self.send_json({"error": "This recording can't be trimmed (still indexing, or the file is missing)."}, 409)
            now = recording_now()
            if now and Path(now["file"]).resolve() == video:
                return self.send_json({"error": "This recording is still in progress."}, 409)
            with _uploads_lock:
                if _uploads.get(rid, {}).get("state") == "uploading":
                    return self.send_json({"error": "Wait for the Drive upload to finish first."}, 409)
            try:
                start, end = float(body.get("start", 0)), float(body.get("end", 0))
            except (TypeError, ValueError):
                return self.send_json({"error": "start and end must be numbers"}, 400)
            mode = body.get("mode")
            dur = probe(video)["duration"]
            start, end = max(0.0, start), min(dur, end)
            if mode not in ("replace", "copy"):
                return self.send_json({"error": "mode must be replace or copy"}, 400)
            if end - start < 0.5:
                return self.send_json({"error": "Keep at least half a second."}, 400)
            if start < 0.05 and end > dur - 0.05:
                return self.send_json({"error": "Nothing to trim: move the start or end handle first."}, 400)
            start_trim(rid, jp, entry, video, start, end, mode)
            return self.send_json(public(rid, jp, entry, video))

        if action == "upload":
            if not drive.status()["connected"]:
                return self.send_json({"error": "Connect Google Drive first."}, 409)
            if jp is None:
                return self.send_json({"error": "This recording is still being indexed. Try again in a moment."}, 409)
            if not video.is_file():
                return self.send_json({"error": "The video file was moved or deleted."}, 404)
            now = recording_now()
            if now and Path(now["file"]).resolve() == video:
                return self.send_json({"error": "This recording is still in progress."}, 409)
            start_upload(rid, jp, entry, video)
            return self.send_json(public(rid, jp, entry, video))

        if action == "cancel":
            with _uploads_lock:
                job = _uploads.get(rid)
                if job and job["state"] == "uploading":
                    job["cancel"] = True
                else:
                    _uploads.pop(rid, None)   # dismiss a failed upload
            return self.send_json({"ok": True})

        if action == "share":
            d = entry.get("drive")
            if not d or not jp:
                return self.send_json({"error": "This recording isn't on Google Drive."}, 409)
            want = bool(body.get("shared"))
            try:
                if not drive.file_exists(d["file_id"]):
                    drive.write_drive(jp, None)
                    return self.send_json({"error": "The file is no longer in your Google Drive. Upload it again."}, 410)
                drive.set_shared(d["file_id"], want)
            except drive.DriveError as ex:
                return self.send_json({"error": str(ex)}, 502)
            d["shared"] = want
            drive.write_drive(jp, d)
            entry["drive"] = d
            return self.send_json(public(rid, jp, entry, video))

        if action == "trash":
            now = recording_now()
            if now and Path(now["file"]).resolve() == video:
                return self.send_json({"error": "This recording is still in progress."}, 409)
            paths = [p for p in (video, jp, jp.with_suffix(".jpg") if jp else None) if p and p.exists()]
            r = subprocess.run([str(RECORDER), "trash", *map(str, paths)], capture_output=True, text=True, timeout=30)
            if r.returncode != 0:
                return self.send_json({"error": (r.stderr or "Could not move to the Trash").strip()}, 500)
            log(f"trashed {rid}")
            return self.send_json({"trashed": rid})

        if not video.is_file():
            return self.send_json({"error": "The video file was moved or deleted."}, 404)
        if action == "reveal":
            subprocess.run(["/usr/bin/open", "-R", str(video)], timeout=10)
        else:
            subprocess.run(["/usr/bin/open", str(video)], timeout=10)
        return self.send_json({"ok": True})


def main():
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    server.daemon_threads = True
    signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=server.shutdown).start())
    log(f"capscreen library on http://127.0.0.1:{PORT}/  (recordings: {REC})")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    server.server_close()


if __name__ == "__main__":
    sys.exit(main())
