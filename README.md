# 🎶 Now Playing

Shows the track playing in Apple Music or Spotify on your Mac in:

- **Slack status**: `:notes: Song — Artist` (🎶)
- **Slack profile photo**: sets your profile pic to the current song's album artwork, reverting to your original photo when the music stops
- **X profile** (optional, [read the risks first](#x-profile-via-chrome)): album artwork as your photo and a title-and-artist header
- **GitHub status**: the same, on your profile, PRs and hovercards
- **Your menu bar**: instant. Click it for a **mini player** with artwork, play/pause/skip and optional **synced lyrics**
- **Your terminal**: `./lyrics.py`, big, high-contrast lyrics that fill gold as they're sung

Turn on whichever outputs you like. Each one:
- Leaves your own statuses alone by default. If you've set "In a meeting" or "OOO", it pauses until you clear it. Turn on [overwrite](#overwrite-your-own-statuses) to show the song anyway and get your status back when the music stops.
- Never launches Music or Spotify by itself.
- Slack and GitHub text statuses expire after 10 minutes. Profile photos and headers have no automatic server expiry.
- Runs locally. Slack OAuth tokens stay in Keychain. The optional browser outputs use your signed-in tabs. Artwork and lyrics lookups are described below.

## Install

Requires macOS. Uses the built-in `/usr/bin/python3`. The menu bar app needs Xcode command line tools (`xcode-select --install`).

```bash
git clone https://github.com/dp3000/now-playing.git ~/now-playing
cd ~/now-playing
./install.sh
```

No outputs are on until you [choose some](#choose-outputs).
The first time a song plays, macOS asks to let the script control **Music** (or Spotify). Click **OK**.
If you miss it: System Settings → Privacy & Security → Automation.

The background jobs run copies installed in `~/Library/Application Support/now-playing` (macOS blocks them from reading `~/Documents`), so rerun `./install.sh` after you `git pull`.

### Choose outputs

Right-click 🎶 or open **⋯** in the mini player. Under **Sync Targets**, check each destination you want to update automatically. Turning one on also runs a sync for that target. Turning it off asks Now Playing to clear or restore what it changed there. Slack status and album art are independent. Choose one Slack status connection, either the app or Chrome.

Under **Sync Status Now**, choose one enabled target or **All Enabled Targets**. This leaves your automatic sync choices unchanged. The usual protections for manual statuses, short pauses and X update limits still apply.

For first-time setup, use the commands below to grant access where needed. [Pair X](#x-profile-via-chrome) before enabling it.

```bash
./install.sh enable github       # uses the GitHub CLI; grants it the `user` scope once
./install.sh enable slack        # needs your own Slack app (see below); signs you in
./install.sh disable slack       # e.g. while the Slack app is waiting for approval
./install.sh enable slack-tab    # Slack via a Chrome tab, no app approval needed (see below)
./install.sh enable slack-photo  # show the current album cover as your Slack profile pic
```

### Set up the Slack app

The `slack` output signs in through a Slack app you create once for your workspace:

1. Go to <https://api.slack.com/apps> → **Create New App** → **From a manifest**, pick your workspace, and paste `slack-app-manifest.json`.
2. Install it to your workspace. If your workspace requires admin approval, request it; use `slack-tab` meanwhile.
3. Copy the **Client ID** from *Basic Information*, and your workspace's team ID (the `T…` in `app.slack.com/client/T…/`), then run:

```bash
/usr/bin/python3 now_playing.py slack-app CLIENT_ID TEAM_ID   # TEAM_ID is optional
./install.sh enable slack
```

Everyone in the workspace can share one app. Each person signs in separately, so their token only works on their own profile.

### Slack without the app (`slack-tab`)

If you can't use a Slack app (or it's waiting for approval), `slack-tab` sets your status through your own signed-in Slack tab in Google Chrome instead. It runs a little JavaScript inside that tab that calls the same API Slack's web client uses, so your Slack session token never leaves the page. Use `slack` or `slack-tab`, not both.

It needs:
1. **Slack open in Chrome.** Sign in at <https://app.slack.com> and pin the tab. If Memory Saver is on, add `app.slack.com` to *Settings → Performance → Always keep these sites active*. The Slack desktop app doesn't count.
2. **Chrome → View → Developer → Allow JavaScript from Apple Events.** This is Chrome-wide: any app you've allowed to control Chrome (System Settings → Privacy & Security → Automation) can then run JavaScript in any of your tabs.
3. **The Automation prompt.** The first time it runs in the background, macOS asks to let it control **Google Chrome**. Click **OK**.

It never launches Chrome. If Chrome is closed or the tab is missing, it skips Slack and notifies you once. If Chrome is signed in to more than one Slack workspace, pick one with `now_playing.py slack-app --team TEAM_ID`.

Check that your workspace's policies allow this before you turn it on.

### Album artwork as your Slack profile photo (`slack-photo`)

```bash
./install.sh enable slack-photo
```

Backs up your current Slack profile photo, replaces it with the playing song's album artwork, and restores your original photo shortly after the music stops. Works with either `slack` or `slack-tab` (no extra Slack app scopes needed), and only uploads when the album cover actually changes.

By default it restores whatever profile photo you already had in Slack (and notices if you change it while idle). You can also pin a specific fallback photo from disk or reset:

```bash
./install.sh photo ~/Pictures/me.jpg      # pin a specific fallback photo to restore when idle
./install.sh photo reset                  # go back to backing up your current Slack profile photo
```

You can also toggle **Sync Targets → Album Art as Slack Photo** from the 🎶 menu.

### X profile via Chrome

**Account risk.** [X’s automation rules](https://help.x.com/en/rules-and-policies/x-automation) prohibit scripting its website and warn of permanent suspension. Leave `x-tab` off to avoid that risk. [Changing your photo can also affect verification](https://help.x.com/en/managing-your-account/about-x-bluecheck).

For a local preview, run `./install.sh x-preview` while a song is playing. The app writes a 400×400 Avatar.jpg and a 1500×500 Header.jpg under `~/Library/Application Support/now-playing/X Profile/Preview`. Previews leave the images in `Current` intact so you can verify an unconfirmed save. The title and artist appear in the header because X has no separate status field. The local preview requires no X account.

For the opt-in live mode, sign in to X in a regular Google Chrome window with X in English. This mode uses **View → Developer → Allow JavaScript from Apple Events**. That Chrome-wide setting lets other apps with Chrome Automation permission script any tab. macOS may ask separately for Automation access to Chrome. Save both original profile images as JPEGs first. Pairing records the visible IDs and saves local copies. It requires both a photo and a banner.

When Now Playing needs the profile, it reuses an open `https://x.com/YOUR_HANDLE` tab across regular Chrome windows. If the tab is missing, it creates a blank tab in the frontmost regular window, switches back to the previous tab, then loads your profile in the background. Chrome may briefly show the blank tab. You can close the profile between updates. Now Playing skips Incognito windows and waits if Chrome is closed or has no regular window. If you use multiple Chrome profiles, open X in the correct window first. The signed-in handle and both image IDs must match before an edit.

```bash
./install.sh
./install.sh x-pair YOUR_HANDLE /path/to/original-avatar.jpg /path/to/original-header.jpg
./install.sh enable x-tab     # automatic public changes to both images
./install.sh disable x-tab    # restore before disabling
```

The app checks playback again before an edit, skips brief pauses, and limits playing-track changes to one per minute. It reuses the avatar on consecutive tracks with the same cover. It uses the visible photo pickers and Save button. It never posts, edits your bio, or reads X session tokens. It sends track metadata to Apple for streamed artwork when necessary. Only share covers you have rights to use.

Right-click the music notes for sync status and **Show X Profile Images**. After a pause of about 20–40 seconds the app tries to restore both originals. **There is no server expiry.** A sleeping Mac or closed browser delays restoration. Keep a regular Chrome window open until restoration completes. Quitting the menu bar does not stop the sync job. If disabling fails, further song uploads stop and the job retries restoration only. Check your X sign-in and any unfinished edit, then repeat `./install.sh disable x-tab` to finish removing the output.

A changed image ID or an uncertain save stops further writes. Check the actual profile and the log. With an uncertain save, visually compare both images on the profile with the two in Current or Originals. After confirming a timed-out edit on a freshly loaded profile, use `./install.sh x-resolve applied` if the full change appeared or `./install.sh x-resolve unchanged` if nothing changed. These commands verify the IDs before recording your decision. They do not upload images. If needed, manually restore from `~/Library/Application Support/now-playing/X Profile/Originals` in Chrome. Backups are retained on uninstall.

### Overwrite your own statuses

```bash
/usr/bin/python3 now_playing.py overwrite on    # or off (the default)
```

With overwrite on, a status you set by hand (or one an integration like Google Calendar set) is saved and replaced by the song while music plays. When the music stops, it's put back with its original expiry, unless it would have expired by then. If you change your status mid-song, the next track saves that one instead. This applies to every enabled output.

GitHub uses your existing `gh` login (`brew install gh && gh auth login`). Setting a status needs the `user` scope, which `enable github` adds with `gh auth refresh -s user`.

## Use

| | |
|---|---|
| Mini player | **Click** 🎶 for artwork, progress, previous / play-pause / next and lyrics (click a line to jump there). The first time, macOS asks to let **Now Playing** control Music. Click OK. |
| Lyrics window | Click the pop-out button in the mini player's footer, or choose **Pop Out Lyrics**, for a resizable window of large, high-contrast lyrics. The text resizes with the window and the sung part fills gold. A footer shows the album artwork, song info, playback controls and a **keep on top** pin. Full screen works too. |
| Menu | **Right-click** 🎶 (or use ⋯ in the mini player) for [**Sync Targets** and **Sync Status Now**](#choose-outputs), **Show Lyrics**, **Pop Out Lyrics**, **Open Log** and **Quit**. Quit stays quit until next login or `./install.sh`. |
| Logs | `tail -f ~/Library/Logs/now-playing.log` |
| Sign in to Slack again | `./install.sh login` (you'll get a notification if needed) |
| Update | `git pull && ./install.sh` (rebuilds the menu bar app) |
| Uninstall | `./install.sh uninstall` (clears statuses, removes the Slack token and both background jobs) |

To change the emoji, expiry or which players are checked, edit the constants at the top of `now_playing.py`.

## Lyrics

Off by default. Turn them on with **Show Lyrics** in the mini player.

- Source: [LRCLIB](https://lrclib.net), a free community lyrics database (no account or API key). Each lookup sends the song's title, artist, album and length to lrclib.net. Results are cached in `~/Library/Caches/now-playing/lyrics`.
- Time-synced lyrics highlight and scroll with the song. Otherwise you get plain text, then any lyrics saved in your Music library.
- Lyrics are copyrighted and LRCLIB is user-contributed, so they're only shown on your own screen. They never go into your Slack or GitHub status.

## Lyrics in the terminal

```bash
./lyrics.py              # or: --size 2 (fixed size; 0 = normal text), --offset -0.5 (shift timing)
```

A full-window lyrics reader built for readability. The current lyric is in big, solid, bold letters: white, filling **gold** as it's sung. Upcoming lines are below in light grey and recent ones above in darker grey, all on solid black.

- **Size:** it uses the biggest size where every line fits the width, the tallest line fits the height, and a typical line leaves room for context. **+ / -** change it and **0** returns to automatic.
- **Lettering:** letters come from a built-in pixel font (`bigfont.py`). Solid cells are painted with the background colour, so there are no seams between rows or columns.
- **Fallback:** lyrics the font can't draw (e.g. Japanese) use normal text.
- **Keys:** **space** play/pause · **n/p** next/previous · **+/-** size (**0** auto) · **←/→** nudge the lyric timing by 0.2s · **q** quit.

Running it is your opt-in to lyrics lookups (same LRCLIB source and cache as the mini player). The first run asks to let your terminal control Music. Add `alias lyrics=~/path/to/now-playing/lyrics.py` to your `~/.zshrc` to run it from anywhere.

## What it can access

**Album artwork:** Music only provides artwork for songs in your library that include it. For streamed songs, the app looks up the album cover with Apple's public iTunes Search API, which sends the artist and album name.

**Slack:** the **Now Playing** app asks for `users.profile:read`, to avoid overwriting a status you set (and to back up your profile photo when `slack-photo` is on), and `users.profile:write`, to set and clear your status and profile photo. It has no bot user and can't read messages, channels or files. Each person signs in separately, so their token only works on their own profile.

**Slack via Chrome tab:** it reads and sets only your own status (`users.profile.get` / `users.profile.set`) from inside your Slack tab. Only the status fields come back to the script.

**GitHub:** it uses your `gh` token. Of that token's access, it only uses the GraphQL `viewer.status` query and the `changeUserStatus` mutation.

## How it works

- **`now_playing.py`** runs every 20 seconds as a launchd agent (`com.$USER.now-playing`). It asks Music and Spotify, via AppleScript, what's playing, and updates each enabled output only when the track changes or a status needs renewing. It writes `~/Library/Application Support/now-playing/state.json`.
- **`menubar/`** is a small AppKit + SwiftUI menu bar app. `install.sh` compiles it into `NowPlaying.app` (ad-hoc signed, in the Application Support folder) and runs it as `com.$USER.now-playing-bar`. The menu bar title updates from Music's and Spotify's track-change notifications, and every change nudges the sync agent. The mini player uses AppleScript (`Players.swift`) for position, artwork and controls, but only while it's open and only for players that are already running. Lyrics come from `Lyrics.swift`. Rebuilding changes the app's signature, so macOS may ask for the Music permission again after an update.
- **Slack sign-in** uses OAuth v2 with PKCE and a loopback redirect (`http://localhost:8977/callback`). The repo holds no client secret, and the script refreshes rotating tokens automatically.
- **Settings** live in `~/Library/Application Support/now-playing/config.json` (`{"outputs": ["slack", "github"], "overwrite": false, "slack": {"client_id": "…", "team_id": "T…"}}`).

## Adding an output

To add an output, write a class in `now_playing.py` with `name`, `max_len`, `snapshot()` (returns `{"emoji", "text", "expires"}`) and `put(emoji, text, expires_at)` (empty emoji and text clear the status), then add it to `OUTPUTS`. Add its name to `SyncTarget.names` in `menubar/Model.swift` so it appears in the menu before it’s enabled.

## License

[MIT](LICENSE)
