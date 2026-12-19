#!/usr/bin/env python3
"""Google Drive for capscreen: connect an account, upload recordings, make share links. Standard library only.

Auth: OAuth 2.0 for desktop apps (authorization code + PKCE, loopback redirect to the library server at
http://127.0.0.1:<port>/drive/callback). Scope `drive.file`: capscreen can only see and change files it created
itself, nothing else in the Drive.

Where things live (never in the project folder):
  ~/Library/Application Support/capscreen/drive.json   OAuth client id/secret (desktop client), connected account,
                                                       Drive folder id. Mode 600.
  Keychain, service "local.capscreen.drive"            the refresh token.

Uploads go to a "capscreen" folder in My Drive, resumable in 8 MiB chunks. Sharing = "anyone with the link can
view". The result is written to the recording's library JSON as
  drive: {file_id, web_view_link, share_link, shared, uploaded_at, account, folder_id}

CLI (used by `capscreen drive …` / `capscreen upload …`):
  drive.py client <client_secret.json>   save the OAuth client
  drive.py status                         connection state as JSON
  drive.py upload <recording id>          upload + share, printing progress
  drive.py logout                         forget the account (revokes the token)
"""

import base64
import hashlib
import json
import os
import secrets
import ssl
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

SCOPE = "https://www.googleapis.com/auth/drive.file"
AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_URL = "https://oauth2.googleapis.com/token"
REVOKE_URL = "https://oauth2.googleapis.com/revoke"
API = "https://www.googleapis.com/drive/v3"
UPLOAD_API = "https://www.googleapis.com/upload/drive/v3"
FOLDER_NAME = "capscreen"
CHUNK = 8 * 1024 * 1024  # must be a multiple of 256 KiB

CONFIG_DIR = Path.home() / "Library" / "Application Support" / "capscreen"
CONFIG = CONFIG_DIR / "drive.json"
KEYCHAIN_SERVICE = "local.capscreen.drive"
KEYCHAIN_ACCOUNT = "refresh_token"

# python.org builds ship without a CA bundle; macOS always has /etc/ssl/cert.pem.
_ctx = ssl.create_default_context()
if not ssl.get_default_verify_paths().cafile and Path("/etc/ssl/cert.pem").exists():
    _ctx = ssl.create_default_context(cafile="/etc/ssl/cert.pem")


class DriveError(Exception):
    pass


# ---------------------------------------------------------------------------------------------- config + secrets
def load_config():
    try:
        return json.loads(CONFIG.read_text())
    except (OSError, ValueError):
        return {}


def save_config(cfg):
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    tmp = CONFIG.with_suffix(".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(cfg, f, indent=2)
    tmp.replace(CONFIG)


def set_client(client_json_text):
    """Accepts the JSON Google Cloud Console downloads for an OAuth client of type "Desktop app"."""
    try:
        data = json.loads(client_json_text)
    except ValueError:
        raise DriveError("That file isn't JSON. Download the client from Google Cloud Console → Credentials.")
    c = data.get("installed")
    if not c:
        if data.get("web"):
            raise DriveError('This is a "Web application" client. Create one of type "Desktop app" instead.')
        raise DriveError("That doesn't look like an OAuth client file (no \"installed\" section).")
    if not c.get("client_id") or not c.get("client_secret"):
        raise DriveError("The client file has no client_id/client_secret.")
    cfg = load_config()
    if cfg.get("client_id") != c["client_id"]:
        keychain_delete()  # a token from another client won't work with this one
        cfg.pop("account", None)
        cfg.pop("folder_id", None)
    cfg.update(client_id=c["client_id"], client_secret=c["client_secret"], project_id=c.get("project_id"))
    save_config(cfg)
    return cfg


def keychain_get():
    r = subprocess.run(["/usr/bin/security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-a", KEYCHAIN_ACCOUNT,
                        "-w"], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None


def keychain_set(value):
    r = subprocess.run(["/usr/bin/security", "add-generic-password", "-U", "-s", KEYCHAIN_SERVICE, "-a",
                        KEYCHAIN_ACCOUNT, "-l", "capscreen Google Drive", "-w", value], capture_output=True, text=True)
    if r.returncode != 0:
        raise DriveError(f"Couldn't save the sign-in to the Keychain: {r.stderr.strip()}")


def keychain_delete():
    subprocess.run(["/usr/bin/security", "delete-generic-password", "-s", KEYCHAIN_SERVICE, "-a", KEYCHAIN_ACCOUNT],
                   capture_output=True)


def status():
    cfg = load_config()
    has_client = bool(cfg.get("client_id"))
    connected = has_client and keychain_get() is not None
    return {"client": has_client, "connected": connected, "account": cfg.get("account") if connected else None,
            "folder_id": cfg.get("folder_id") if connected else None}


# ---------------------------------------------------------------------------------------------- http
def http(method, url, body=None, headers=None, token=None, raw=False, timeout=60):
    h = dict(headers or {})
    if token:
        h["Authorization"] = f"Bearer {token}"
    data = body
    if isinstance(body, (dict, list)):
        data = json.dumps(body).encode()
        h.setdefault("Content-Type", "application/json; charset=utf-8")
    req = urllib.request.Request(url, data=data, method=method, headers=h)
    try:
        resp = urllib.request.urlopen(req, context=_ctx, timeout=timeout)
    except urllib.error.HTTPError as e:
        if raw and e.code == 308:
            return e
        detail = e.read().decode(errors="replace")
        try:
            j = json.loads(detail)
            detail = j.get("error_description") or (j.get("error") or {}).get("message") or detail
            if isinstance(detail, dict):
                detail = json.dumps(detail)
        except ValueError:
            pass
        raise DriveError(f"Google answered {e.code}: {detail[:300]}") from None
    except urllib.error.URLError as e:
        raise DriveError(f"Can't reach Google ({e.reason}). Check the internet connection.") from None
    if raw:
        return resp
    text = resp.read().decode()
    return json.loads(text) if text else {}


# ---------------------------------------------------------------------------------------------- oauth
_pending = {}  # state → {verifier, redirect_uri, created}
_token_cache = {"value": None, "expires": 0}
_token_lock = threading.Lock()


def auth_url(redirect_uri):
    cfg = load_config()
    if not cfg.get("client_id"):
        raise DriveError("Add the Google OAuth client first.")
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    state = secrets.token_urlsafe(24)
    now = time.time()
    for k in [k for k, v in _pending.items() if now - v["created"] > 900]:
        _pending.pop(k, None)
    _pending[state] = {"verifier": verifier, "redirect_uri": redirect_uri, "created": now}
    q = {"client_id": cfg["client_id"], "redirect_uri": redirect_uri, "response_type": "code", "scope": SCOPE,
         "access_type": "offline", "prompt": "consent", "code_challenge": challenge,
         "code_challenge_method": "S256", "state": state}
    return f"{AUTH_URL}?{urllib.parse.urlencode(q)}"


def finish_auth(state, code):
    p = _pending.pop(state, None)
    if not p:
        raise DriveError("This sign-in link expired or was already used. Start again from the library.")
    cfg = load_config()
    tok = http("POST", TOKEN_URL, urllib.parse.urlencode({
        "code": code, "client_id": cfg["client_id"], "client_secret": cfg["client_secret"],
        "redirect_uri": p["redirect_uri"], "grant_type": "authorization_code", "code_verifier": p["verifier"],
    }).encode(), {"Content-Type": "application/x-www-form-urlencoded"})
    if not tok.get("refresh_token"):
        raise DriveError("Google didn't return a long-lived sign-in. Remove capscreen's access at "
                         "myaccount.google.com/permissions and connect again.")
    keychain_set(tok["refresh_token"])
    with _token_lock:
        _token_cache.update(value=tok["access_token"], expires=time.time() + int(tok.get("expires_in", 3600)) - 60)
    about = http("GET", f"{API}/about?fields=user(emailAddress,displayName)", token=tok["access_token"])
    cfg = load_config()
    cfg["account"] = about.get("user", {}).get("emailAddress")
    save_config(cfg)
    return cfg["account"]


def access_token():
    with _token_lock:
        if _token_cache["value"] and time.time() < _token_cache["expires"]:
            return _token_cache["value"]
        cfg = load_config()
        rt = keychain_get()
        if not cfg.get("client_id") or not rt:
            raise DriveError("Google Drive isn't connected.")
        try:
            tok = http("POST", TOKEN_URL, urllib.parse.urlencode({
                "client_id": cfg["client_id"], "client_secret": cfg["client_secret"], "refresh_token": rt,
                "grant_type": "refresh_token"}).encode(), {"Content-Type": "application/x-www-form-urlencoded"})
        except DriveError as e:
            if "invalid_grant" in str(e) or "expired or revoked" in str(e):
                keychain_delete()
                raise DriveError("The Google sign-in expired or was revoked. Connect Google Drive again.") from None
            raise
        _token_cache.update(value=tok["access_token"], expires=time.time() + int(tok.get("expires_in", 3600)) - 60)
        return _token_cache["value"]


def logout():
    rt = keychain_get()
    if rt:
        try:
            http("POST", REVOKE_URL, urllib.parse.urlencode({"token": rt}).encode(),
                 {"Content-Type": "application/x-www-form-urlencoded"})
        except DriveError:
            pass  # already revoked / offline: forgetting it locally is what matters
    keychain_delete()
    with _token_lock:
        _token_cache.update(value=None, expires=0)
    cfg = load_config()
    cfg.pop("account", None)
    cfg.pop("folder_id", None)
    save_config(cfg)


# ---------------------------------------------------------------------------------------------- drive ops
def ensure_folder(token):
    cfg = load_config()
    fid = cfg.get("folder_id")
    if fid:
        try:
            f = http("GET", f"{API}/files/{fid}?fields=id,trashed", token=token)
            if not f.get("trashed"):
                return fid
        except DriveError:
            pass
    f = http("POST", f"{API}/files?fields=id", {"name": FOLDER_NAME, "mimeType": "application/vnd.google-apps.folder"},
             token=token)
    cfg = load_config()
    cfg["folder_id"] = f["id"]
    save_config(cfg)
    return f["id"]


def share_link(file_id):
    return f"https://drive.google.com/file/d/{file_id}/view?usp=sharing"


def set_shared(file_id, shared):
    token = access_token()
    if shared:
        http("POST", f"{API}/files/{file_id}/permissions?fields=id", {"type": "anyone", "role": "reader",
                                                                      "allowFileDiscovery": False}, token=token)
    else:
        try:
            http("DELETE", f"{API}/files/{file_id}/permissions/anyoneWithLink", token=token)
        except DriveError as e:
            if "404" not in str(e):
                raise


def file_exists(file_id):
    try:
        f = http("GET", f"{API}/files/{file_id}?fields=id,trashed", token=access_token())
        return not f.get("trashed")
    except DriveError as e:
        if "404" in str(e):
            return False
        raise


def upload(path, name, description="", progress=None, cancel=None):
    """Resumable upload into the capscreen folder; returns {file_id, web_view_link, folder_id}."""
    path = Path(path)
    total = path.stat().st_size
    token = access_token()
    folder = ensure_folder(token)
    meta = {"name": name, "parents": [folder], "mimeType": "video/mp4"}
    if description:
        meta["description"] = description
    r = http("POST", f"{UPLOAD_API}/files?uploadType=resumable&fields=id,webViewLink", meta, token=token,
             headers={"X-Upload-Content-Type": "video/mp4", "X-Upload-Content-Length": str(total)}, raw=True)
    session = r.headers.get("Location")
    if not session:
        raise DriveError("Google didn't start the upload (no session URL).")
    sent = 0
    retries = 0
    with path.open("rb") as f:
        while True:
            if cancel and cancel():
                http_quiet_delete(session)
                raise DriveError("Upload cancelled.")
            f.seek(sent)
            chunk = f.read(CHUNK)
            end = sent + len(chunk) - 1
            headers = {"Content-Length": str(len(chunk)),
                       "Content-Range": f"bytes {sent}-{end}/{total}" if chunk else f"bytes */{total}"}
            try:
                resp = http("PUT", session, chunk, headers=headers, token=access_token(), raw=True, timeout=300)
            except DriveError as e:
                retries += 1
                if retries > 5 or not any(c in str(e) for c in ("500", "502", "503", "504", "Can't reach")):
                    raise
                time.sleep(2 ** retries)
                sent = resumable_offset(session, total)
                continue
            retries = 0
            if resp.status == 308:  # chunk stored, keep going
                rng = resp.headers.get("Range")
                sent = int(rng.rsplit("-", 1)[1]) + 1 if rng else 0
                if progress:
                    progress(sent, total)
                continue
            out = json.loads(resp.read().decode() or "{}")
            if progress:
                progress(total, total)
            return {"file_id": out["id"], "web_view_link": out.get("webViewLink"), "folder_id": folder}


def resumable_offset(session, total):
    r = http("PUT", session, b"", headers={"Content-Length": "0", "Content-Range": f"bytes */{total}"},
             token=access_token(), raw=True)
    rng = r.headers.get("Range")
    return int(rng.rsplit("-", 1)[1]) + 1 if rng else 0


def http_quiet_delete(url):
    try:
        http("DELETE", url, token=access_token())
    except DriveError:
        pass


def upload_entry(entry, video, json_path, progress=None, cancel=None, share=True):
    """Upload one library entry, share it, and write `drive` into its JSON. Returns the drive dict."""
    ext = Path(video).suffix
    title = entry.get("title") or entry["id"]
    stamp = entry["id"][:19]
    name = f"{title} ({stamp}){ext}" if stamp not in title else f"{title}{ext}"
    desc = f"Recorded with capscreen · {entry.get('app', '')} · {entry.get('created_at', '')}"
    res = upload(video, name, desc, progress, cancel)
    if share:
        set_shared(res["file_id"], True)
    drive = {"file_id": res["file_id"], "web_view_link": res["web_view_link"] or share_link(res["file_id"]),
             "share_link": share_link(res["file_id"]), "shared": share, "folder_id": res["folder_id"],
             "account": load_config().get("account"),
             "uploaded_at": datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")}
    write_drive(json_path, drive)
    return drive


def write_drive(json_path, drive):
    p = Path(json_path)
    e = json.loads(p.read_text())
    e["drive"] = drive
    tmp = p.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(e, indent=2, ensure_ascii=False) + "\n")
    tmp.replace(p)


# ---------------------------------------------------------------------------------------------- CLI
def _cli():
    a = sys.argv[1:]
    try:
        if not a or a[0] == "status":
            print(json.dumps(status()))
        elif a[0] == "client" and len(a) == 2:
            cfg = set_client(Path(a[1]).expanduser().read_text())
            print(f"Saved OAuth client for project {cfg.get('project_id') or '?'}.")
        elif a[0] == "logout":
            logout()
            print("Google Drive disconnected.")
        elif a[0] == "upload" and len(a) == 2:
            sys.path.insert(0, str(Path(__file__).parent))
            import server  # noqa: E402 — reuse its index of recordings
            e = server.load_entries().get(a[1])
            if not e:
                raise DriveError(f"No recording with id {a[1]}")
            jp, entry, video = e
            if not jp:
                raise DriveError("That recording has no library entry yet; run capscreen reindex first.")
            last = [0.0]

            def prog(sent, total):
                if time.time() - last[0] > 0.5 or sent == total:
                    last[0] = time.time()
                    print(f"\r  uploading… {sent * 100 // max(total, 1):3d}%  ({sent / 1e6:.0f}/{total / 1e6:.0f} MB)",
                          end="", flush=True)
            d = upload_entry(entry, video, jp, prog)
            print(f"\n☁ Uploaded to Google Drive ({d['account']})\n  Share link: {d['share_link']}")
        else:
            print(__doc__)
            return 2
    except DriveError as e:
        print(f"capscreen drive: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(_cli())
