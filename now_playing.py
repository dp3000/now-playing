#!/usr/bin/python3
"""Sync the track currently playing in Apple Music (or Spotify) to your Slack and/or GitHub status.

Usage:
    now_playing.py                 Sync once (launchd runs this every 20s, and the menu bar app on track change)
    now_playing.py sync [NAME]     Sync all enabled outputs or just the named enabled output
    now_playing.py slack-app CLIENT_ID [TEAM_ID]   Use your Slack app (TEAM_ID picks the workspace)
    now_playing.py slack-app --team TEAM_ID        Just pick the workspace (e.g. for slack-tab)
    now_playing.py login           Sign in with Slack (opens browser) and store your token in Keychain
    now_playing.py logout          Clear your Slack status and remove your token from Keychain
    now_playing.py outputs         Show which outputs are enabled
    now_playing.py enable NAME [--sync]   Enable an output and optionally sync just that output now
    now_playing.py disable NAME    Disable an output (clears the status/photo it set)
    now_playing.py overwrite on|off   Replace a status you set while music plays, restoring it after
    now_playing.py photo [IMAGE|reset]
                                   Set a custom fallback photo for slack-photo, or reset to your Slack photo

Stdlib only, Python 3.9+ (the system /usr/bin/python3 is fine).
"""
import base64
import datetime
import fcntl
import hashlib
import html
import http.server
import json
import os
import secrets
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser

from x_profile import XProfile

# --- Slack app: create your own from slack-app-manifest.json (see the README), then run
#   now_playing.py slack-app CLIENT_ID [TEAM_ID]
# The client ID is public, and PKCE means there's no secret. Both live in config.json under "slack".
REDIRECT_PORT = 8977
REDIRECT_URI = f"http://localhost:{REDIRECT_PORT}/callback"
USER_SCOPES = "users.profile:read,users.profile:write"

EMOJI = ":notes:"  # 🎶
EXPIRE_SECONDS = 10 * 60  # statuses self-clear if this Mac sleeps / script stops
PHOTO_IDLE_GRACE = 18     # wait briefly on pause before restoring your original Slack photo
SUPPORT_DIR = os.path.expanduser("~/Library/Application Support/now-playing")
CACHE_DIR = os.path.expanduser("~/Library/Caches/now-playing")
ARTWORK_CACHE_DIR = os.path.join(CACHE_DIR, "artwork")
STATE_FILE = os.path.join(SUPPORT_DIR, "state.json")    # also read by the menu bar app
CONFIG_FILE = os.path.join(SUPPORT_DIR, "config.json")
AVATAR_ORIG = os.path.join(SUPPORT_DIR, "avatar-original.jpg")
KEYCHAIN_SERVICE = "now-playing-slack"
PLAYERS = ["Music", "Spotify"]
GH_PATHS = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
DEFAULT_OUTPUTS = []


def log(msg):
    print(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg}", flush=True)


def osascript(script):
    r = subprocess.run(["osascript", "-e", script], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip())
    return r.stdout.strip()


def notify(msg):
    try:
        osascript(f'display notification {json.dumps(msg)} with title "Now Playing"')
    except RuntimeError:
        pass


def read_json(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=1)
    os.replace(tmp, path)  # atomic, so the menu bar app never reads a half-written file


def slack_config():
    return read_json(CONFIG_FILE, {}).get("slack", {})


def slack_client_id():
    cid = slack_config().get("client_id")
    if not cid:
        raise AuthError("no Slack app set up — run now_playing.py slack-app CLIENT_ID (see the README)")
    return cid


def enabled_outputs():
    return read_json(CONFIG_FILE, {}).get("outputs", DEFAULT_OUTPUTS)


# --- Now playing & artwork -----------------------------------------------------------------

MUSIC_ART_SCRIPT = '''
on run argv
    tell application "Music"
        try
            set t to current track
            if class of t is URL track then return "NONE"
            try
                get current playlist
            on error
                return "NONE"
            end try
            set d to raw data of artwork 1 of t
        on error
            return "NONE"
        end try
    end tell
    set f to open for access POSIX file (item 1 of argv) with write permission
    try
        set eof f to 0
        write d to f
        close access f
    on error err
        try
            close access f
        end try
        error err
    end try
    return "OK"
end run
'''


def current_track():
    """Return {'player', 'title', 'artist', 'album', 'label', 'is_stream'} for the active player, else None."""
    for app in PLAYERS:
        # Skip players that aren't running: we never launch them, and AppleScript can't even
        # compile `tell application "Spotify"` on a Mac without Spotify installed.
        if subprocess.run(["pgrep", "-xq", app]).returncode != 0:
            continue
        if app == "Music":
            script = '''
            if application "Music" is running then
                tell application "Music"
                    if player state is playing then
                        set t to current track
                        set isStream to (class of t is URL track)
                        if not isStream then
                            try
                                get current playlist
                            on error
                                set isStream to true
                            end try
                        end if
                        return (isStream as text) & "\\n" & (name of t) & "\\n" & (artist of t) & "\\n" & (album of t)
                    end if
                end tell
            end if
            return ""
            '''
        else:
            script = f'''
            if application "{app}" is running then
                tell application "{app}"
                    if player state is playing then
                        return (name of current track) & "\\n" & (artist of current track) & "\\n" & (album of current track)
                    end if
                end tell
            end if
            return ""
            '''
        try:
            out = osascript(script)
        except RuntimeError as e:
            log(f"{app}: {e}")
            continue
        if out:
            if app == "Music":
                parts = (out.split("\n", 3) + ["", "", ""])[:4]
                is_stream = parts[0].strip().lower() == "true"
                title, artist, album = parts[1], parts[2], parts[3]
            else:
                parts = (out.split("\n", 2) + ["", ""])[:3]
                is_stream = False
                title, artist, album = parts[0], parts[1], parts[2]
            return {
                "player": app,
                "title": title,
                "artist": artist,
                "album": album,
                "label": f"{title} — {artist}" if artist else title,
                "is_stream": is_stream,
            }
    return None


def now_playing():
    """Return 'Title — Artist' for the first player that is actively playing, else None."""
    t = current_track()
    return t["label"] if t else None


def artwork_cache_dir():
    for d in (ARTWORK_CACHE_DIR, "/tmp/now-playing-artwork"):
        try:
            os.makedirs(d, exist_ok=True)
            return d
        except OSError:
            continue
    return None


def http_get_bytes(url, headers=None):
    req = urllib.request.Request(url, headers={"User-Agent": "now-playing/1.0", **(headers or {})})
    with urllib.request.urlopen(req, timeout=15) as resp:
        return resp.read()


def _itunes_search(term, entity, album, title):
    """Query the iTunes Search API and return the best artworkUrl100 match (or None).

    Raises on network/parse failures so callers know not to cache a miss.
    """
    q = urllib.parse.urlencode({
        "term": term,
        "entity": entity,
        "limit": "5",
    })
    raw = http_get_bytes(f"https://itunes.apple.com/search?{q}")
    results = json.loads(raw).get("results") or []
    lower_album = (album or "").lower()
    lower_title = (title or "").lower()

    match = None
    if lower_album:
        match = next(
            (r for r in results if (r.get("collectionName") or "").lower() == lower_album),
            None,
        )
    if not match and entity == "album" and lower_album:
        match = next(
            (
                r for r in results
                if (col := (r.get("collectionName") or "").lower())
                and (lower_album in col or col in lower_album)
            ),
            None,
        )
    if not match and entity == "song" and lower_title:
        match = next(
            (r for r in results if (r.get("trackName") or "").lower() == lower_title),
            None,
        )
    match = match or (results[0] if results else None)
    return (match or {}).get("artworkUrl100")


def itunes_artwork(artist, album, title):
    """Public iTunes Search API fallback for streamed Apple Music tracks (matches Players.swift)."""
    cdir = artwork_cache_dir()
    key = hashlib.sha256(f"itunes\n{artist}\n{album}\n{title}".lower().encode()).hexdigest()
    hit_path = os.path.join(cdir, f"{key}.img") if cdir else None
    miss_path = os.path.join(cdir, f"{key}.miss") if cdir else None
    if hit_path and os.path.exists(hit_path):
        with open(hit_path, "rb") as f:
            return f.read()
    if miss_path and os.path.exists(miss_path) and time.time() - os.path.getmtime(miss_path) < 86400:
        return None

    small = None
    had_error = False
    album_term = f"{artist} {album}".strip()
    song_term = f"{artist} {title}".strip()

    searches = []
    if album and album_term:
        searches.append((album_term, "album"))
    if title and song_term:
        searches.append((song_term, "song"))

    for term, entity in searches:
        try:
            small = _itunes_search(term, entity, album, title)
        except Exception as e:
            had_error = True
            log(f"iTunes artwork lookup failed: {e}")
            continue
        if small:
            break

    if not small:
        if miss_path and not had_error:
            try:
                open(miss_path, "wb").close()
            except OSError:
                pass
        return None

    for size in ("1000x1000bb", "600x600bb"):
        try:
            data = http_get_bytes(small.replace("100x100bb", size))
            if data:
                if hit_path:
                    try:
                        with open(hit_path, "wb") as f:
                            f.write(data)
                    except OSError:
                        pass
                return data
        except Exception:
            continue
    return None


def track_artwork(track):
    """Return raw image bytes for `track`'s album cover, or None if unavailable."""
    player = track["player"]
    if subprocess.run(["pgrep", "-xq", player]).returncode != 0:
        return None
    if player == "Spotify":
        try:
            url = osascript('if application "Spotify" is running then tell application "Spotify" to return artwork url of current track')
        except RuntimeError:
            url = ""
        if not url:
            return None
        cdir = artwork_cache_dir()
        key = hashlib.sha256(url.encode()).hexdigest()
        cached = os.path.join(cdir, f"{key}.img") if cdir else None
        if cached and os.path.exists(cached):
            with open(cached, "rb") as f:
                return f.read()
        data = http_get_bytes(url)
        if cached and data:
            try:
                with open(cached, "wb") as f:
                    f.write(data)
            except OSError:
                pass
        return data

    if player == "Music":
        if not track.get("is_stream"):
            fd, tmp = tempfile.mkstemp(prefix="np-art-", suffix=".img")
            os.close(fd)
            try:
                r = subprocess.run(["osascript", "-e", MUSIC_ART_SCRIPT, tmp], capture_output=True, text=True)
                if r.returncode == 0 and r.stdout.strip() == "OK" and os.path.getsize(tmp) > 0:
                    with open(tmp, "rb") as f:
                        return f.read()
            finally:
                try:
                    os.remove(tmp)
                except OSError:
                    pass
        return itunes_artwork(track["artist"], track["album"], track["title"])
    return None


def prepare_slack_photo(image_bytes):
    """Normalize an image to a square 512–1024px JPEG (<350 KB) for Slack's users.setPhoto."""
    with tempfile.TemporaryDirectory(prefix="np-img-") as td:
        src = os.path.join(td, "src")
        with open(src, "wb") as f:
            f.write(image_bytes)
        r = subprocess.run(["/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight", src], capture_output=True, text=True)
        w = h = 0
        for line in r.stdout.splitlines():
            if "pixelWidth:" in line:
                w = int(line.split(":")[1].strip())
            elif "pixelHeight:" in line:
                h = int(line.split(":")[1].strip())
        if w <= 0 or h <= 0:
            raise RuntimeError("couldn't read image dimensions")
        side = min(w, h)
        work = src
        if w != h:
            sq = os.path.join(td, "sq.png")
            r = subprocess.run(["/usr/bin/sips", "-s", "format", "png", "-c", str(side), str(side), src, "--out", sq],
                               capture_output=True, text=True)
            if r.returncode != 0:
                raise RuntimeError(f"sips crop failed: {r.stderr.strip()}")
            work = sq
        target = min(max(side, 512), 1024)
        out = os.path.join(td, "out.jpg")
        for quality in ("90", "78", "65"):
            cmd = ["/usr/bin/sips", "-s", "format", "jpeg", "-s", "formatOptions", quality]
            if target != side:
                cmd += ["-z", str(target), str(target)]
            cmd += [work, "--out", out]
            r = subprocess.run(cmd, capture_output=True, text=True)
            if r.returncode != 0:
                raise RuntimeError(f"sips convert failed: {r.stderr.strip()}")
            if os.path.getsize(out) <= 350_000 or quality == "65":
                with open(out, "rb") as f:
                    return f.read()
        raise RuntimeError("failed to prepare JPEG")


def truncate(text, limit):
    return text if len(text) <= limit else text[: limit - 1] + "…"


# --- Keychain ------------------------------------------------------------------------------

class AuthError(Exception):
    pass


def keychain_read():
    r = subprocess.run(
        ["security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"],
        capture_output=True, text=True,
    )
    if r.returncode != 0:
        return None
    raw = r.stdout.strip()
    if not raw.startswith("{"):  # a plain pasted xoxp- token
        return {"access_token": raw}
    return json.loads(raw)


def keychain_write(creds):
    # Feed the command via `security -i` on stdin (hex-encoded) so the token never appears in argv / ps.
    hexpw = json.dumps(creds).encode().hex()
    cmd = f"add-generic-password -U -a {os.environ.get('USER', 'me')} -s {KEYCHAIN_SERVICE} -X {hexpw}\n"
    r = subprocess.run(["security", "-i"], input=cmd, capture_output=True, text=True)
    if r.returncode != 0 or "error" in r.stderr.lower():
        raise RuntimeError(f"Keychain write failed: {r.stderr.strip()}")


def keychain_delete():
    subprocess.run(["security", "delete-generic-password", "-s", KEYCHAIN_SERVICE], capture_output=True)


# --- Outputs -------------------------------------------------------------------------------
# Each output exposes: name, max_len, get() -> (emoji, text), set(text, expires_at), clear().

class Slack:
    name = "slack"
    max_len = 100

    def token(self):
        creds = keychain_read()
        if not creds:
            raise AuthError("not signed in — run ./install.sh login")
        # Rotating tokens: refresh a few minutes before expiry.
        if creds.get("expires_at") and time.time() > creds["expires_at"] - 300:
            if not creds.get("refresh_token"):
                raise AuthError("token expired — run ./install.sh login")
            try:
                body = oauth_access({"grant_type": "refresh_token", "refresh_token": creds["refresh_token"]})
            except RuntimeError as e:
                raise AuthError(f"token refresh failed ({e}) — run ./install.sh login")
            new = creds_from_oauth(body)
            new["user_id"] = new.get("user_id") or creds.get("user_id")
            new.setdefault("refresh_token", creds["refresh_token"])
            keychain_write(new)
            creds = new
        return creds["access_token"]

    def call(self, method, payload=None):
        req = urllib.request.Request(
            f"https://slack.com/api/{method}",
            data=json.dumps(payload).encode() if payload is not None else None,
            headers={"Authorization": f"Bearer {self.token()}", "Content-Type": "application/json; charset=utf-8"},
            method="POST" if payload is not None else "GET",
        )
        with urllib.request.urlopen(req, timeout=15) as resp:
            body = json.load(resp)
        if not body.get("ok"):
            err = body.get("error")
            if err in ("invalid_auth", "token_expired", "token_revoked", "account_inactive", "not_authed"):
                raise AuthError(f"Slack rejected the token ({err}) — run ./install.sh login")
            raise RuntimeError(f"{method}: {err}")
        return body

    def snapshot(self):
        p = self.call("users.profile.get")["profile"]
        return {"emoji": p.get("status_emoji") or "", "text": p.get("status_text") or "",
                "expires": int(p.get("status_expiration") or 0)}

    def put(self, emoji, text, expires_at):
        self.call("users.profile.set", {"profile": {
            "status_text": text, "status_emoji": emoji, "status_expiration": expires_at}})

    def profile_photo_info(self):
        p = self.call("users.profile.get")["profile"]
        return {
            "avatar_hash": p.get("avatar_hash") or "",
            "image_url": p.get("image_original") or p.get("image_1024") or p.get("image_512") or "",
        }

    def set_photo(self, image_bytes, content_type="image/jpeg", filename="avatar.jpg"):
        boundary = f"----NowPlaying{secrets.token_hex(16)}"
        head = (
            f"--{boundary}\r\n"
            f'Content-Disposition: form-data; name="image"; filename="{filename}"\r\n'
            f"Content-Type: {content_type}\r\n\r\n"
        ).encode()
        tail = f"\r\n--{boundary}--\r\n".encode()
        req = urllib.request.Request(
            "https://slack.com/api/users.setPhoto",
            data=head + image_bytes + tail,
            headers={
                "Authorization": f"Bearer {self.token()}",
                "Content-Type": f"multipart/form-data; boundary={boundary}",
            },
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=25) as resp:
                body = json.load(resp)
        except urllib.error.HTTPError as e:
            if e.code == 429:
                wait = e.headers.get("Retry-After", "a moment")
                raise RuntimeError(f"users.setPhoto rate-limited (retry after {wait}s)")
            raise
        if not body.get("ok"):
            err = body.get("error")
            if err in ("invalid_auth", "token_expired", "token_revoked", "account_inactive", "not_authed"):
                raise AuthError(f"Slack rejected the token ({err}) — run ./install.sh login")
            if err == "missing_scope":
                raise AuthError("Slack token lacks users.profile:write — run ./install.sh login")
            raise RuntimeError(f"users.setPhoto: {err}")
        return body

    def delete_photo(self):
        return self.call("users.deletePhoto", {})


class GitHub:
    """Uses the gh CLI's token, which needs the `user` scope: gh auth refresh -h github.com -s user"""
    name = "github"
    max_len = 80

    def token(self):
        gh = next((p for p in GH_PATHS if os.path.exists(p)), None)
        if not gh:
            raise AuthError("gh CLI not found — brew install gh")
        r = subprocess.run([gh, "auth", "token", "-h", "github.com"], capture_output=True, text=True)
        if r.returncode != 0 or not r.stdout.strip():
            raise AuthError("gh not signed in — run ./install.sh enable github")
        return r.stdout.strip()

    def graphql(self, query, variables=None):
        req = urllib.request.Request(
            "https://api.github.com/graphql",
            data=json.dumps({"query": query, "variables": variables or {}}).encode(),
            headers={"Authorization": f"Bearer {self.token()}", "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(req, timeout=15) as resp:
                body = json.load(resp)
        except urllib.error.HTTPError as e:
            if e.code == 401:
                raise AuthError("GitHub rejected the token — run ./install.sh enable github")
            raise
        if body.get("errors"):
            msg = body["errors"][0].get("message", "")
            if "scope" in msg.lower():
                raise AuthError("gh token lacks the `user` scope — run ./install.sh enable github")
            raise RuntimeError(f"GitHub: {msg}")
        return body["data"]

    def snapshot(self):
        s = self.graphql("query { viewer { status { emoji message expiresAt } } }")["viewer"]["status"] or {}
        exp = s.get("expiresAt")
        exp = int(datetime.datetime.fromisoformat(exp.replace("Z", "+00:00")).timestamp()) if exp else 0
        return {"emoji": s.get("emoji") or "", "text": s.get("message") or "", "expires": exp}

    def put(self, emoji, text, expires_at):
        status = {}  # an empty status clears it
        if emoji or text:
            status = {"emoji": emoji, "message": text}
            if expires_at:
                status["expiresAt"] = datetime.datetime.fromtimestamp(expires_at, datetime.timezone.utc).isoformat()
        self.graphql(
            "mutation($s: ChangeUserStatusInput!) { changeUserStatus(input: $s) { clientMutationId } }",
            {"s": status},
        )


class SlackTab:
    """Sets your Slack status through your own signed-in Slack tab in Google Chrome, for when the
    Now Playing Slack app isn't approved. The JavaScript runs inside that tab and calls the same API
    the Slack web client uses, so your session token never leaves the page.

    Needs: a Slack tab open in Chrome (app.slack.com/client/...), and Chrome's
    View → Developer → Allow JavaScript from Apple Events turned on.
    """
    name = "slack-tab"
    max_len = 100
    TAB_PREFIX = "https://app.slack.com/client/"

    # Runs in the Slack tab. Starts the API call and parks the (trimmed) response on window.__np
    # for poll() to collect; execute javascript can't wait for a promise itself.
    START_JS = """(function(){
      var id = %(id)s, method = %(method)s, params = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(%(params)s), function(c){ return c.charCodeAt(0); })));
      window.__np = window.__np || {};
      var done = function(o){ window.__np[id] = JSON.stringify(o); };
      try {
        var teams = JSON.parse(localStorage.getItem('localConfig_v2') || '{}').teams || {};
        var ids = Object.keys(teams);
        var team = %(team)s ? teams[%(team)s] : (ids.length === 1 ? teams[ids[0]] : null);
        if (!team && !%(team)s && ids.length > 1) { done({ok: false, error: 'multiple_workspaces'}); return 'started'; }
        if (!team || !team.token) { done({ok: false, error: 'not_signed_in_in_tab'}); return 'started'; }
        var body = new FormData();
        body.append('token', team.token);
        Object.keys(params).forEach(function(k){
          if (k === '__image_b64' || k === '__image_type' || k === '__image_name') return;
          body.append(k, params[k]);
        });
        if (params.__image_b64) {
          var bin = atob(params.__image_b64), arr = new Uint8Array(bin.length);
          for (var i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
          body.append('image', new Blob([arr], {type: params.__image_type || 'image/jpeg'}), params.__image_name || 'avatar.jpg');
        }
        // Same-origin /api/ (a call to the workspace domain is blocked by CORS).
        fetch('/api/' + method, {method: 'POST', body: body, credentials: 'include'})
          .then(function(r){ return r.json(); })
          .then(function(j){
            var p = j.profile || {};
            done({ok: !!j.ok, error: j.error, status_emoji: p.status_emoji, status_text: p.status_text,
                  status_expiration: p.status_expiration, avatar_hash: p.avatar_hash || '',
                  image_url: p.image_original || p.image_1024 || p.image_512 || ''});
          })
          .catch(function(e){ done({ok: false, error: 'fetch: ' + e}); });
      } catch (e) { done({ok: false, error: 'js: ' + e.message}); }
      return 'started';
    })()"""
    POLL_JS = "(function(){var v=(window.__np||{})[%(id)s]; if(v){delete window.__np[%(id)s];} return v||'';})()"

    # Runs the JavaScript in the first Slack tab. argv avoids any AppleScript string escaping.
    APPLESCRIPT = f'''
    on run argv
        tell application "Google Chrome"
            repeat with w in windows
                repeat with t in tabs of w
                    if URL of t starts with "{TAB_PREFIX}" then return execute t javascript (item 1 of argv)
                end repeat
            end repeat
        end tell
        return "NO_TAB"
    end run
    '''

    def run_js(self, js):
        # Never launch Chrome: `tell application` would open it.
        if subprocess.run(["pgrep", "-xq", "Google Chrome"]).returncode != 0:
            raise AuthError("Chrome isn't running — open Slack in a Chrome tab")
        r = subprocess.run(["osascript", "-e", self.APPLESCRIPT, js], capture_output=True, text=True)
        if r.returncode != 0:
            err = r.stderr.strip()
            if "Apple Events" in err or "AppleScript is turned off" in err:
                raise AuthError("turn on Chrome → View → Developer → Allow JavaScript from Apple Events")
            if "-1743" in err or "Not authorized" in err:
                raise AuthError("allow Now Playing to control Chrome: System Settings → Privacy & Security → Automation")
            raise RuntimeError(f"Chrome: {err}")
        out = r.stdout.strip()
        if out == "NO_TAB":
            raise AuthError("no Slack tab open in Chrome — open app.slack.com and keep the tab")
        return out

    def call(self, method, params=None):
        call_id = secrets.token_hex(8)
        encoded = base64.b64encode(json.dumps(params or {}).encode()).decode()  # ASCII-only in the JS
        self.run_js(self.START_JS % {
            "id": json.dumps(call_id), "method": json.dumps(method),
            "params": json.dumps(encoded), "team": json.dumps(slack_config().get("team_id"))})
        timeout = 25 if params and "__image_b64" in params else 10
        deadline = time.time() + timeout
        while time.time() < deadline:
            time.sleep(0.25)
            out = self.run_js(self.POLL_JS % {"id": json.dumps(call_id)})
            if out and out != "missing value":
                body = json.loads(out)
                if not body.get("ok"):
                    err = body.get("error")
                    if err == "multiple_workspaces":
                        raise AuthError("Chrome is signed in to several Slack workspaces — run now_playing.py slack-app --team TEAM_ID")
                    if err in ("not_signed_in_in_tab", "invalid_auth", "not_authed", "account_inactive"):
                        raise AuthError(f"Slack tab isn't signed in ({err}) — sign in at app.slack.com in Chrome")
                    raise RuntimeError(f"{method}: {err}")
                return body
        raise RuntimeError(f"{method}: no response from the Slack tab within {timeout}s")

    def snapshot(self):
        b = self.call("users.profile.get")
        return {"emoji": b.get("status_emoji") or "", "text": b.get("status_text") or "",
                "expires": int(b.get("status_expiration") or 0)}

    def put(self, emoji, text, expires_at):
        self.call("users.profile.set", {"profile": json.dumps({
            "status_text": text, "status_emoji": emoji, "status_expiration": expires_at})})

    def profile_photo_info(self):
        b = self.call("users.profile.get")
        return {"avatar_hash": b.get("avatar_hash") or "", "image_url": b.get("image_url") or ""}

    def set_photo(self, image_bytes, content_type="image/jpeg", filename="avatar.jpg"):
        b = self.call("users.setPhoto", {
            "__image_b64": base64.b64encode(image_bytes).decode(),
            "__image_type": content_type,
            "__image_name": filename,
        })
        return {"ok": True, "profile": {"avatar_hash": b.get("avatar_hash") or ""}}

    def delete_photo(self):
        return self.call("users.deletePhoto")


def custom_photo_pinned():
    return bool(read_json(CONFIG_FILE, {}).get("custom_photo", False))


class SlackPhoto:
    """Sets your Slack profile photo to the current song's album artwork, and restores your
    original profile photo when the music stops. Works with either `slack` or `slack-tab`.
    """
    name = "slack-photo"

    def client(self):
        outs = enabled_outputs()
        if "slack-tab" in outs and "slack" not in outs:
            return OUTPUTS["slack-tab"]
        if "slack" in outs or keychain_read() is not None or slack_config().get("client_id"):
            return OUTPUTS["slack"]
        if subprocess.run(["pgrep", "-xq", "Google Chrome"]).returncode == 0:
            try:
                OUTPUTS["slack-tab"].snapshot()
                return OUTPUTS["slack-tab"]
            except Exception:
                pass
        return OUTPUTS["slack"]

    def download_slack_image(self, url, client):
        host = (urllib.parse.urlparse(url).hostname or "").lower()
        headers = {}
        if host.endswith(".slack.com") and hasattr(client, "token"):
            headers["Authorization"] = f"Bearer {client.token()}"
        return http_get_bytes(url, headers)

    def capture_from_slack(self, client):
        info = client.profile_photo_info()
        if not info["image_url"]:
            try:
                os.remove(AVATAR_ORIG)
            except OSError:
                pass
            log("slack-photo: noted default Slack avatar (will clear album cover when music stops)")
            return info["avatar_hash"], True
        img = self.download_slack_image(info["image_url"], client)
        jpeg = prepare_slack_photo(img)
        os.makedirs(SUPPORT_DIR, exist_ok=True)
        tmp = AVATAR_ORIG + ".tmp"
        with open(tmp, "wb") as f:
            f.write(jpeg)
        os.replace(tmp, AVATAR_ORIG)
        log("slack-photo: backed up your Slack profile photo")
        return info["avatar_hash"], False

    def ensure_backup(self, client, st):
        idle_hash = st.get("idle_hash") or ""
        had_no_photo = bool(st.get("had_no_photo", False))
        if not os.path.exists(AVATAR_ORIG) and not had_no_photo:
            return self.capture_from_slack(client)
        # If idle and not pinned to a custom local file, pick up any manual profile pic change in Slack.
        if not custom_photo_pinned() and not st.get("showing") and idle_hash:
            info = client.profile_photo_info()
            if info["avatar_hash"] and info["avatar_hash"] != idle_hash:
                log("slack-photo: Slack profile photo changed by hand; updating backup")
                return self.capture_from_slack(client)
        return idle_hash, had_no_photo

    def restore_original(self, client, st):
        if os.path.exists(AVATAR_ORIG):
            with open(AVATAR_ORIG, "rb") as f:
                orig_bytes = f.read()
            resp = client.set_photo(orig_bytes, "image/jpeg", "avatar.jpg")
            new_hash = (resp.get("profile") or {}).get("avatar_hash") or ""
            if not new_hash:
                try:
                    new_hash = client.profile_photo_info().get("avatar_hash") or ""
                except Exception:
                    new_hash = ""
            log("slack-photo: restored your profile photo")
            return new_hash
        if st.get("had_no_photo"):
            client.delete_photo()
            log("slack-photo: cleared album cover (restored default avatar)")
        return ""

    def sync_track(self, track, st, now, overwrite=False, immediate=False):
        if track:
            tkey = f"{track['player']}|{track['title']}|{track['artist']}|{track['album']}"
            if st.get("showing") and st.get("track_key") == tkey:
                return {k: v for k, v in st.items() if k != "paused_since" and k != "auth_notified"} | {"note": "showing"}
            if not st.get("showing") and st.get("no_art_track") == tkey:
                return st

            art = track_artwork(track)
            if not art:
                idle_hash = st.get("idle_hash") or ""
                if st.get("showing"):
                    idle_hash = self.restore_original(self.client(), st)
                return {
                    "note": "no artwork for track",
                    "showing": False,
                    "no_art_track": tkey,
                    "idle_hash": idle_hash,
                    "had_no_photo": bool(st.get("had_no_photo", False)),
                }

            art_hash = hashlib.sha256(art).hexdigest()
            if st.get("showing") and st.get("art_hash") == art_hash:
                return {
                    "note": "showing",
                    "showing": True,
                    "track_key": tkey,
                    "art_hash": art_hash,
                    "idle_hash": st.get("idle_hash") or "",
                    "had_no_photo": bool(st.get("had_no_photo", False)),
                }

            client = self.client()
            idle_hash, had_no_photo = self.ensure_backup(client, st)
            cover_jpeg = prepare_slack_photo(art)
            client.set_photo(cover_jpeg, "image/jpeg", "cover.jpg")
            log(f"slack-photo: set album artwork for {track['label']}")
            return {
                "note": "showing",
                "showing": True,
                "track_key": tkey,
                "art_hash": art_hash,
                "idle_hash": idle_hash,
                "had_no_photo": had_no_photo,
            }

        if not st.get("showing"):
            return {
                "note": "idle",
                "showing": False,
                "idle_hash": st.get("idle_hash") or "",
                "had_no_photo": bool(st.get("had_no_photo", False)),
            }
        if not immediate:
            paused_since = st.get("paused_since") or now
            if now - paused_since < PHOTO_IDLE_GRACE:
                return {**st, "paused_since": paused_since, "note": "paused — restoring soon"}
        idle_hash = self.restore_original(self.client(), st)
        return {
            "note": "idle",
            "showing": False,
            "idle_hash": idle_hash,
            "had_no_photo": bool(st.get("had_no_photo", False)),
        }


X_PROFILE = XProfile(SUPPORT_DIR, track_artwork, current_track)
OUTPUTS = {o.name: o for o in (Slack(), SlackTab(), SlackPhoto(), GitHub(), X_PROFILE)}


def overwrite_enabled():
    return bool(read_json(CONFIG_FILE, {}).get("overwrite", False))


def still_valid(status, now):
    return bool(status) and (status["emoji"] or status["text"]) and (not status["expires"] or status["expires"] > now)


def update_output(out, text, st, now, overwrite=False):
    """Bring one output in line with `text` (None = nothing playing). Returns the output's new state.

    By default, never overwrites or clears a status the user set by hand: we only touch the status
    if it's empty, or it's still exactly the one we last set.

    With overwrite on, a status you set by hand is saved ("prev") and replaced while music plays,
    then put back when the music stops, unless it would have expired by then.
    """
    prev = st.get("prev")
    if text:
        text = truncate(text, out.max_len)
        # Skip the API when nothing changed, but renew halfway to expiry so it doesn't lapse mid-song.
        if text == st.get("text") and now < st.get("expires", 0) - EXPIRE_SECONDS // 2:
            return st
        cur = out.snapshot()
        if st.get("text"):
            ours = (cur["emoji"], cur["text"]) == (EMOJI, st["text"])
        else:
            ours = cur["emoji"] == EMOJI  # left over from an earlier run
        if (cur["emoji"] or cur["text"]) and not ours:
            if not overwrite:
                if st.get("text"):
                    log(f"{out.name}: status changed by hand; pausing until it's cleared.")
                return {"note": "paused — you set a status"}
            prev = cur
            log(f"{out.name}: saving your status ({cur['emoji']} {cur['text']}) to restore when the music stops")
        out.put(EMOJI, text, now + EXPIRE_SECONDS)
        log(f"{out.name}: set {text}")
        new = {"text": text, "expires": now + EXPIRE_SECONDS, "note": "showing"}
        if prev:
            new["prev"] = prev
        return new
    if st.get("text"):
        cur = out.snapshot()
        ours = (cur["emoji"], cur["text"]) == (EMOJI, st["text"])
        lapsed = not (cur["emoji"] or cur["text"])  # ours expired, e.g. while the Mac slept
        if ours or lapsed:
            if still_valid(prev, now):
                out.put(prev["emoji"], prev["text"], prev["expires"])
                log(f"{out.name}: restored your status ({prev['emoji']} {prev['text']})")
            elif ours:
                out.put("", "", 0)
                log(f"{out.name}: cleared (nothing playing)")
    return {"note": "idle"}


def sync(target=None):
    names = enabled_outputs()
    if target is not None:
        if target not in OUTPUTS:
            sys.exit(f"Unknown output '{target}'. Choose from: {', '.join(OUTPUTS)}")
        if target not in names:
            sys.exit(f"{target} is disabled. Enable it in Sync Targets first.")
        names = [target]
    state = read_json(STATE_FILE, {})
    track_info = current_track()
    track = track_info["label"] if track_info else None
    now = int(time.time())
    outs = state.get("outputs", {})
    overwrite = overwrite_enabled()
    # A single-target sync must keep other outputs' saved statuses and restore timers.
    new_outs = outs.copy() if target is not None else {}
    failure = None
    for name in names:
        out, st = OUTPUTS.get(name), outs.get(name, {})
        if not out:
            continue
        try:
            if hasattr(out, "sync_track"):
                new_outs[name] = out.sync_track(track_info, st, now, overwrite)
                # A blocked attempt is a menu error, but the agent only needs the note.
                if new_outs[name].pop("blocked", False) and target is not None:
                    failure = new_outs[name]["note"]
            else:
                new_outs[name] = update_output(out, track, st, now, overwrite)
        except AuthError as e:
            log(f"{name}: {e}")
            failure = str(e)
            if target is None and not st.get("auth_notified"):  # notify once, not every 20s
                notify(f"{name.capitalize()}: {e}")
            new_outs[name] = {**st, "note": f"error — {e}", "auth_notified": True}
        except Exception as e:
            log(f"{name}: error: {e}")
            failure = str(e)
            new_outs[name] = {**st, "note": f"error — {e}"}
    write_json(STATE_FILE, {"track": track, "updated": now, "outputs": new_outs})
    if target is not None and failure is not None:
        # Report the error to the menu as well as recording it for the next tick.
        sys.exit(failure)


# --- Slack sign-in (OAuth v2 + PKCE, loopback redirect) ------------------------------------

def creds_from_oauth(body):
    """Normalize an oauth.v2.access response (initial exchange or refresh) to our stored shape."""
    data = body.get("authed_user") if body.get("authed_user", {}).get("access_token") else body
    creds = {"access_token": data["access_token"], "user_id": data.get("id") or body.get("user_id")}
    if data.get("refresh_token"):
        creds["refresh_token"] = data["refresh_token"]
    if data.get("expires_in"):
        creds["expires_at"] = int(time.time()) + int(data["expires_in"])
    return creds


def oauth_access(params):
    data = urllib.parse.urlencode({"client_id": slack_client_id(), **params}).encode()
    with urllib.request.urlopen("https://slack.com/api/oauth.v2.access", data=data, timeout=15) as resp:
        body = json.load(resp)
    if not body.get("ok"):
        raise RuntimeError(body.get("error"))
    return body


def login():
    try:
        client_id = slack_client_id()
    except AuthError as e:
        sys.exit(str(e))
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    state = secrets.token_urlsafe(24)
    result = {}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            url = urllib.parse.urlparse(self.path)
            if url.path != "/callback":
                self.send_error(404)
                return
            q = dict(urllib.parse.parse_qsl(url.query))
            if q.get("state") != state:
                result["error"] = "state mismatch"
            elif "error" in q:
                result["error"] = q["error"]
            else:
                result["code"] = q.get("code")
            msg = "Signed in. You can close this tab." if "code" in result else f"Sign-in failed: {html.escape(result['error'])}"
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(f"<html><body style='font:16px -apple-system;padding:3em'>{msg}</body></html>".encode())

        def log_message(self, *args):
            pass

    try:
        server = http.server.HTTPServer(("127.0.0.1", REDIRECT_PORT), Handler)
    except OSError:
        sys.exit(f"Port {REDIRECT_PORT} is in use; close whatever is using it and retry.")
    server.timeout = 5

    params = {
        "client_id": client_id,
        "user_scope": USER_SCOPES,
        "redirect_uri": REDIRECT_URI,
        "state": state,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
    }
    if slack_config().get("team_id"):
        params["team"] = slack_config()["team_id"]  # skip Slack's workspace picker
    authorize_url = "https://slack.com/oauth/v2/authorize?" + urllib.parse.urlencode(params)
    print("Opening Slack in your browser to sign in…")
    print(f"If it doesn't open, visit:\n  {authorize_url}\n")
    webbrowser.open(authorize_url)

    deadline = time.time() + 300
    while not result and time.time() < deadline:
        server.handle_request()
    server.server_close()

    if "code" not in result:
        sys.exit(f"Sign-in failed: {result.get('error', 'timed out')}")
    body = oauth_access({
        "grant_type": "authorization_code",
        "code": result["code"],
        "code_verifier": verifier,
        "redirect_uri": REDIRECT_URI,
    })
    keychain_write(creds_from_oauth(body))
    reset_output_state("slack")
    st = read_json(STATE_FILE, {})
    if "slack-photo" in st.get("outputs", {}):
        st["outputs"]["slack-photo"].pop("auth_notified", None)
        write_json(STATE_FILE, st)
    print("Signed in to Slack. Token saved to Keychain.")


# --- Output management ---------------------------------------------------------------------

def reset_output_state(name):
    state = read_json(STATE_FILE, {})
    state.setdefault("outputs", {}).pop(name, None)
    write_json(STATE_FILE, state)


def clear_output(name):
    """Clear the status/photo we set on `name`, if it's still ours."""
    out = OUTPUTS[name]
    st = read_json(STATE_FILE, {}).get("outputs", {}).get(name, {})
    if name == "x-tab":
        # On failure keep the recovery journal and allow only restoration attempts.
        X_PROFILE.restore()
    elif hasattr(out, "sync_track"):
        if st.get("showing"):
            try:
                out.sync_track(None, st, int(time.time()), overwrite_enabled(), immediate=True)
            except Exception as e:
                log(f"Couldn't restore {name}: {e}")
    elif st.get("text"):
        try:
            update_output(out, None, st, int(time.time()), overwrite_enabled())
        except Exception as e:
            log(f"Couldn't clear {name} status: {e}")
    reset_output_state(name)


def photo_cmd(rest):
    """Manage the fallback photo restored when `slack-photo` is idle."""
    sp = OUTPUTS["slack-photo"]
    if not rest:
        src = "custom file" if custom_photo_pinned() else "your Slack profile photo (auto)"
        print(f"Fallback photo source: {src}")
        print(f"  Saved backup: {AVATAR_ORIG} ({'ready' if os.path.exists(AVATAR_ORIG) else 'backed up on first play'})")
        return
    if rest[0] == "reset" and len(rest) == 1:
        st = read_json(STATE_FILE, {}).get("outputs", {}).get("slack-photo", {})
        if st.get("showing"):
            try:
                sp.sync_track(None, st, int(time.time()), immediate=True)
            except Exception as e:
                log(f"Couldn't restore Slack photo before reset: {e}")
        reset_output_state("slack-photo")
        try:
            os.remove(AVATAR_ORIG)
        except OSError:
            pass
        cfg = read_json(CONFIG_FILE, {})
        cfg.pop("custom_photo", None)
        write_json(CONFIG_FILE, cfg)
        print("Reset fallback photo (will back up your current Slack profile photo on next song).")
        return
    if len(rest) == 1:
        img_path = os.path.expanduser(rest[0])
        if not os.path.isfile(img_path):
            sys.exit(f"File not found: {img_path}")
        with open(img_path, "rb") as f:
            jpeg = prepare_slack_photo(f.read())
        os.makedirs(SUPPORT_DIR, exist_ok=True)
        tmp = AVATAR_ORIG + ".tmp"
        with open(tmp, "wb") as f:
            f.write(jpeg)
        os.replace(tmp, AVATAR_ORIG)
        write_json(CONFIG_FILE, {**read_json(CONFIG_FILE, {}), "custom_photo": True})
        print(f"Saved {img_path} as the profile photo to restore when music stops.")
        return
    sys.exit(__doc__)


def set_enabled(name, on):
    if name not in OUTPUTS:
        sys.exit(f"Unknown output '{name}'. Choose from: {', '.join(OUTPUTS)}")
    if on and name in ("slack", "slack-tab"):
        other = "slack-tab" if name == "slack" else "slack"
        if other in enabled_outputs():
            sys.exit("Turn off the other Slack status target first. Both write to the same status.")
    if on and name == "x-tab":
        cfg = X_PROFILE.settings()
        X_PROFILE.originals(cfg)
        if not X_PROFILE.binary.exists():
            sys.exit("Run ./install.sh to build XArtwork first")
        X_PROFILE.set_restore_only(False)
    outs = [o for o in enabled_outputs() if o != name] + ([name] if on else [])
    if not on:
        clear_output(name)
    write_json(CONFIG_FILE, {**read_json(CONFIG_FILE, {}), "outputs": outs})
    print(f"{name}: {'enabled' if on else 'disabled'}. Enabled outputs: {', '.join(outs) or 'none'}")


def run_command(args):
    cmd = args[0]
    if cmd == "sync" and len(args) <= 2:
        sync(args[1] if len(args) == 2 else None)
    elif cmd == "x-pair" and len(args) == 4:
        X_PROFILE.pair(*args[1:])
        print("Originals saved. Use ./install.sh enable x-tab to start automatic public updates.")
    elif cmd == "x-resolve" and len(args) == 2 and args[1] in ("unchanged", "applied"):
        X_PROFILE.resolve(args[1])
        print("Recorded the verified X profile state.")
    elif cmd == "x-preview":
        track = current_track()
        if not track or not X_PROFILE.render(track, preview=True):
            sys.exit("No track or no artwork available")
        print(X_PROFILE.home / "Preview")
    elif cmd == "login":
        login()
    elif cmd == "logout":
        clear_output("slack")
        clear_output("slack-photo")
        keychain_delete()
        print("Signed out of Slack.")
    elif cmd == "outputs":
        print("Enabled outputs:", ", ".join(enabled_outputs()) or "none")
    elif cmd == "slack-app" and len(args) >= 2:
        cfg = read_json(CONFIG_FILE, {})
        slack = dict(cfg.get("slack", {}))
        rest = args[1:]
        if rest[0] == "--team" and len(rest) == 2:
            slack["team_id"] = rest[1]
        elif len(rest) in (1, 2):
            slack["client_id"] = rest[0]
            if len(rest) == 2:
                slack["team_id"] = rest[1]
        else:
            sys.exit(__doc__)
        write_json(CONFIG_FILE, {**cfg, "slack": slack})
        print(f"Slack app: client ID {slack.get('client_id') or '(not set)'}, workspace {slack.get('team_id') or '(any)'}")
    elif cmd == "overwrite" and len(args) == 2 and args[1] in ("on", "off"):
        write_json(CONFIG_FILE, {**read_json(CONFIG_FILE, {}), "overwrite": args[1] == "on"})
        print(f"Overwrite your own statuses: {args[1]}")
    elif cmd in ("photo", "avatar"):
        photo_cmd(args[1:])
    elif cmd == "enable" and len(args) == 3 and args[2] == "--sync":
        set_enabled(args[1], True)
        sync(args[1])
    elif cmd in ("enable", "disable") and len(args) == 2:
        set_enabled(args[1], cmd == "enable")
    else:
        sys.exit(__doc__)


def main():
    args = sys.argv[1:] or ["sync"]
    if args[0] in ("sync", "enable", "disable", "photo", "avatar", "logout"):
        # The menu and launchd run in separate processes. Serialize the whole read,
        # remote update and state write so an older tick can't undo a menu action.
        os.makedirs(SUPPORT_DIR, exist_ok=True)
        with open(os.path.join(SUPPORT_DIR, ".sync.lock"), "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            run_command(args)
    else:
        run_command(args)


if __name__ == "__main__":
    main()
