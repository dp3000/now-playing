"""Optional X profile output. Only interact with the visible editor in a signed-in Chrome tab."""
import base64
import fcntl
import hashlib
import json
import os
import re
import subprocess
import tempfile
import time
from pathlib import Path

# The JPEGs can exceed macOS's argv limit. Pass the script over stdin, never in the process list.
BRIDGE = """
on run argv
    set targetURL to item 1 of argv
    set wanted to item 2 of argv
    set checkingProfile to (item 3 of argv is "snapshot")
    set interruptedTab to item 4 of argv
    set js to __SCRIPT__
    set hostWindow to missing value
    set blocked to false
    tell application "Google Chrome"
        repeat with w in windows
            if mode of w is "normal" then
                if hostWindow is missing value then set hostWindow to contents of w
                repeat with t in tabs of w
                    set tabID to (id of t) as text
                    if wanted is "" or wanted is tabID then
                        set addr to URL of t
                        set atProfile to addr is targetURL or addr is (targetURL & "/") ¬
                            or addr starts with (targetURL & "?") or addr starts with (targetURL & "#") ¬
                            or addr starts with (targetURL & "/?") or addr starts with (targetURL & "/#")
                        set inEditor to addr is "https://x.com/settings/profile"
                        if atProfile or (not checkingProfile and wanted is tabID and inEditor) then
                            if checkingProfile and (loading of t) then return tabID & linefeed & "LOADING"
                            return tabID & linefeed & (execute t javascript js)
                        end if
                        if checkingProfile and wanted is tabID and addr is "about:blank" then return tabID & linefeed & "LOADING"
                        if (inEditor and interruptedTab is tabID) or addr starts with "https://x.com/i/flow/" ¬
                            or addr starts with "https://x.com/login" or addr starts with "https://x.com/account/access" then set blocked to true
                    end if
                end repeat
            end if
        end repeat
        -- Only an initial snapshot may create a tab. Never move an edit to another tab.
        if wanted is not "" or not checkingProfile then return "NO_TAB"
        if hostWindow is missing value then return "NO_WINDOW"
        if blocked then return "BLOCKED"
        -- Chrome selects newly created tabs. Restore the selection before loading X.
        set previousTab to active tab of hostWindow
        set newTab to make new tab at end of tabs of hostWindow with properties {URL:"about:blank"}
        if id of active tab of hostWindow is id of newTab then set active tab of hostWindow to previousTab
        set URL of newTab to targetURL
        return ((id of newTab) as text) & linefeed & "LOADING"
    end tell
end run
"""


class ChromeEditor:
    def __init__(self, handle):
        if not re.fullmatch(r"[A-Za-z0-9_]{1,15}", handle):
            raise ValueError("Invalid X handle")
        self.handle = handle
        self.tab = ""
        self.interrupted_tab = ""
        self.program = Path(__file__).with_name("x_editor.js").read_text()
        self.session = os.urandom(16).hex()

    def call(self, action, **params):
        if subprocess.run(["pgrep", "-xq", "Google Chrome"]).returncode:
            raise RuntimeError("Chrome is closed")
        data = dict(handle=self.handle, session=self.session, action=action, **params)
        js = f"({self.program})({json.dumps(data)})"
        result = subprocess.run(
            ["/usr/bin/osascript", "-", f"https://x.com/{self.handle}", self.tab, action, self.interrupted_tab],
            input=BRIDGE.replace("__SCRIPT__", json.dumps(js, ensure_ascii=False)), capture_output=True, text=True, timeout=20)
        if result.returncode:
            err = result.stderr
            if "JavaScript through AppleScript is turned off" in err or "(12)" in err:
                raise RuntimeError("Chrome has disabled JavaScript from Apple Events")
            if "-1743" in err or "Not authorized" in err:
                raise RuntimeError("macOS has not allowed automation of Google Chrome")
            raise RuntimeError("Chrome command failed: " + err[:180])
        status = result.stdout.strip()
        if status == "NO_WINDOW":
            raise RuntimeError("Open a regular Chrome window to sync X")
        if status == "BLOCKED":
            raise RuntimeError("Finish signing in or editing your X profile in Chrome")
        if status == "NO_TAB":
            raise RuntimeError("The X profile tab was closed or redirected. Check X in Chrome")
        tab, _, raw = result.stdout.partition("\n")
        if not tab.isdecimal() or (self.tab and tab != self.tab):
            raise RuntimeError("Unexpected Chrome tab")
        self.tab = tab
        if raw.strip() == "LOADING" and action == "snapshot":
            return {"waiting": True}
        if not raw.strip().startswith("{"):
            raise RuntimeError("No response from Chrome")
        reply = json.loads(raw)
        if "error" in reply:
            raise RuntimeError(reply["error"])
        return reply

    def poll(self, action, **params):
        deadline = time.monotonic() + 18
        while True:
            reply = self.call(action, **params)
            if reply.get("ok"):
                return reply
            if not reply.get("waiting") or time.monotonic() >= deadline:
                if action == "snapshot":
                    raise RuntimeError(f"Check that @{self.handle} is signed in and both X images loaded")
                if action == "confirmed":
                    raise RuntimeError("X did not confirm the save. Check both images on your profile")
                raise RuntimeError(f"X did not confirm {action}. Inspect your profile tab")
            time.sleep(0.35)

    def snapshot(self):
        return self.poll("snapshot")["images"]

    def stage(self, before, files):
        self.call("open", before=before)
        self.poll("ready")
        for field, data in files.items():
            self.poll("upload", field=field, image=base64.b64encode(data).decode("ascii"))
            self.poll("apply")
        self.poll("staged", fields=list(files))

    def save(self, fields):
        self.poll("save", fields=fields)
        return self.poll("confirmed")["images"]


FIELDS = {"avatar": "Avatar.jpg", "header": "Header.jpg"}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def write_private(path, data):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(data)
    os.replace(f.name, path)


class XProfile:
    name = "x-tab"

    def __init__(self, support, artwork, current, editor=ChromeEditor):
        self.home = Path(support) / "X Profile"
        self.file = self.home / "profile.json"
        self.artwork, self.current, self.editor = artwork, current, editor
        self.binary = Path(support) / "XArtwork"

    def persist(self, settings):
        write_private(self.file, json.dumps(settings, indent=2).encode())

    def settings(self):
        if not self.file.exists():
            raise RuntimeError("Run ./install.sh x-pair first")
        return json.loads(self.file.read_text())

    def pair(self, handle, avatar, header, *, verified_images=None):
        if self.file.exists():
            raise RuntimeError("X is already paired. Restore and archive the X Profile folder before changing accounts")
        handle = handle.lstrip("@")
        images = verified_images or self.editor(handle).snapshot()
        originals = {"avatar": Path(avatar).read_bytes(), "header": Path(header).read_bytes()}
        for field, data in originals.items():
            if not data.startswith(b"\xff\xd8\xff") or len(data) > 2_000_000:
                raise RuntimeError("Supply the original X photos as JPEGs up to 2 MB")
            dst = self.home / "Originals" / FIELDS[field]
            if dst.exists() and dst.read_bytes() != data:
                raise RuntimeError("An original already exists. Archive it before replacing")
            if not dst.exists():
                write_private(dst, data)
        self.persist(dict(handle=handle, images=images, active=False,
                          originals={k: digest(v) for k, v in originals.items()}))

    def originals(self, cfg):
        data = {k: (self.home / "Originals" / f).read_bytes() for k, f in FIELDS.items()}
        if {k: digest(v) for k, v in data.items()} != cfg["originals"]:
            raise RuntimeError("Original X files have changed. Restore the backup before syncing")
        return data

    def render(self, track, *, preview=False):
        cover = self.artwork(track)
        if not cover:
            return None
        self.home.mkdir(mode=0o700, parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=self.home) as folder:
            source = Path(folder) / "cover"
            source.write_bytes(cover)
            subprocess.run([str(self.binary), str(source), folder, track["title"], track["artist"]],
                           check=True, capture_output=True, timeout=15)
            files = {k: (Path(folder) / f).read_bytes() for k, f in FIELDS.items()}
        # Current may be the only copy of a pending save the user needs to verify.
        destination = self.home / ("Preview" if preview else "Current")
        for field, data in files.items():
            write_private(destination / FIELDS[field], data)
        return files

    @staticmethod
    def key(track):
        if not track:
            return ""
        # Bump when the layout changes so even a long-running track gets the new crop.
        version = "header-v2"
        metadata = [track[k] for k in ("player", "artist", "album", "title")]
        return digest(json.dumps([version, *metadata]).encode())

    def sync_track(self, track, st, now, overwrite=False, immediate=False):
        # The journal is separate from state.json, which other outputs and restarts can reset.
        self.home.mkdir(mode=0o700, parents=True, exist_ok=True)
        with (self.home / ".lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            cfg = self.settings()
            if cfg.get("pending"):
                if immediate:
                    raise RuntimeError("Unconfirmed X edit. Check your profile before resuming")
                return {"note": "paused — check X before resolving the last save",
                        "showing": cfg["active"], "blocked": True}
            if cfg.get("restore_only") and not immediate:
                if not cfg["active"]:
                    return {"note": "restored — sync stopped", "showing": False}
                track = None
            if not immediate and now < cfg.get("retry", 0):
                return {**st, "note": cfg.get("note", "paused — waiting to retry X sync"), "blocked": True}
            try:
                return self.sync_locked(track, st, now, immediate, cfg)
            except Exception as e:
                cfg.update(retry=now+120, note=f"paused — {str(e)[:140]}")
                self.persist(cfg)
                raise

    def sync_locked(self, track, st, now, immediate, cfg):
        key = candidate = self.key(track)
        if not immediate and key == cfg.get("missing") and now < cfg.get("missing_until", 0):
            return {"note": "no artwork", "showing": cfg["active"]}
        if key == cfg.get("track", "") and bool(track) == cfg["active"]:
            return {"note": "showing" if track else "idle", "showing": bool(track)}
        # Don't publish a skip or restore on a short pause. Use one save for both photos.
        since = st.get("since", now) if st.get("candidate") == key else now
        if not immediate and (now - since < (10 if track else 18) or
                              (track and now - cfg.get("saved", 0) < 60)):
            return {"candidate": key, "since": since, "showing": cfg["active"],
                    "note": "waiting for playback" if track else "restoring soon"}
        originals = self.originals(cfg)
        files = self.render(track) if track else None
        if track and not files:
            if not cfg["active"]:
                cfg.update(missing=key, missing_until=now+300)
                self.persist(cfg)
                return {"note": "no artwork", "showing": False}
            track, key = None, ""
        wanted = files or originals
        hashes = {k: digest(v) for k, v in wanted.items()}
        changes = {k: data for k, data in wanted.items() if hashes[k] != cfg.get("hashes", {}).get(k)}
        if changes:
            chrome = self.editor(cfg["handle"])
            chrome.interrupted_tab = cfg.get("interrupted_tab", "")
            before = chrome.snapshot()
            if before != cfg["images"]:
                raise RuntimeError("X profile changed outside Now Playing. Leaving it untouched")
            if not immediate and not cfg.get("restore_only") and self.key(self.current()) != candidate:
                return {"note": "track changed", "showing": cfg["active"]}
            # A failed upload can strand a tab at /settings/profile. Avoid creating
            # another editor every retry while leaving unrelated drafts alone.
            try:
                chrome.stage(before, changes)
            except Exception:
                cfg["interrupted_tab"] = chrome.tab
                raise
            cfg.pop("interrupted_tab", None)
            # A timeout after Save is ambiguous. Persist intent before the click and never blindly retry.
            cfg["pending"] = {"track": key, "hashes": hashes, "fields": list(changes)}
            self.persist(cfg)
            cfg["images"] = chrome.save(list(changes))
            cfg.pop("pending")
            cfg["saved"] = time.time()
        cfg.pop("missing", None)
        cfg.pop("missing_until", None)
        cfg.update(track=key, active=bool(track), hashes=hashes, retry=0)
        cfg.pop("note", None)
        self.persist(cfg)
        return {"note": "showing" if track else "restored", "showing": bool(track)}

    def resolve(self, outcome):
        """Recover a timed-out save only after the user has checked the profile visually."""
        with (self.home / ".lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            cfg = self.settings()
            pending = cfg.get("pending")
            if not pending:
                raise RuntimeError("No unconfirmed X edit")
            actual = self.editor(cfg["handle"]).snapshot()
            changed = {k for k in FIELDS if actual[k] != cfg["images"][k]}
            if outcome == "applied" and changed == set(pending["fields"]):
                cfg.update(images=actual, track=pending["track"], active=bool(pending["track"]),
                           hashes=pending["hashes"], saved=time.time())
            elif outcome != "unchanged" or changed:
                raise RuntimeError("Image IDs do not match that outcome. No changes made")
            del cfg["pending"]
            cfg.pop("note", None)
            cfg.pop("retry", None)
            self.persist(cfg)

    def set_restore_only(self, value):
        with (self.home / ".lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            cfg = self.settings()
            cfg["restore_only"] = value
            self.persist(cfg)

    def restore(self):
        if self.file.exists():
            # If Chrome is unavailable, never publish a new track after a disable request.
            self.set_restore_only(True)
            self.sync_track(None, {}, int(time.time()), immediate=True)
