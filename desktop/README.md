# Now Playing for Windows and Linux

Version 2.5 tracks listening and creates editable posts. Keep its window open or minimized to track. Closing the window or pressing Ctrl+Q ends tracking. The Windows and Linux apps have no Slack connection, background agent, auto-update, scheduled recaps, or local language model.

## Install

Use a build for your platform from the [desktop build workflow](../.github/workflows/desktop.yml) or build it below. The workflow produces test artifacts and leaves publication to the maintainer.

| System | Package and setup |
| --- | --- |
| Windows 10 version 1809 or newer, x64 | Open `Now-Playing-Windows-x64.exe`, choose a folder and use **Install**. The per-user installer creates a Start menu shortcut. |
| Ubuntu 22.04+, Debian 12+ or compatible amd64 | Open `Now-Playing-Linux-amd64.deb` with Software Install, or run `sudo apt install ./Now-Playing-Linux-amd64.deb` in the download directory. Start **Now Playing** from the applications menu. |

The GUI needs a working OpenGL driver. The Linux build uses a graphical session with a session D-Bus and X11 or Wayland. Windows test builds are unsigned. Verify provenance before running any installer.

## Make a recap

1. Select **Spotify**, **Apple Music** (Windows), or **All players**. Enable **Track listens**. Changing the source switches tracking off until you confirm again. **All players** includes browsers and videos that expose media sessions.
2. Play media locally. The app polls the selected player's [Windows media session](https://microsoft.github.io/windows-docs-rs/doc/windows/Media/Control/struct.GlobalSystemMediaTransportControlsSessionManager.html) or [Linux MPRIS interface](https://specifications.freedesktop.org/mpris/latest/Player_Interface.html) about every five seconds. A player must publish title and playback state. If a dedicated filter misses your player's ID, try **All players**. It picks one active session at a time. It never captures audio, controls playback or imports cloud history.
3. Choose **Since last share**, **24 hours**, **7 days** or set **Custom** to 1–168 hours. **Generate recap** takes a snapshot of the plays that qualified in the period, across previously selected sources. A play qualifies after 30 seconds or half the reported track length, whichever comes first. Pauses and gaps over 15 seconds earn no time. A transition can split an observed interval between plays when the same player reports both the prior end and the new position. Short songs, repeated tracks and missing timelines can affect estimates.
4. Edit the caption, save the square 1080 px PNG to Downloads, or copy the text. **Copy text & open** puts the text on the clipboard and opens X, Facebook, Instagram or TikTok without sending the caption in the URL. Paste and attach your own image, check your audience and post there. For TikTok photo posts, transfer the card to your phone. Keep the app open until you paste on Linux.
5. Click **Mark as shared** after posting. Only that action advances the shared boundary for all destinations, through the snapshot time. A play that qualified while you were editing stays in the next recap. The first recap includes all retained plays. A continuing play is counted once and later seconds on that same play stay with it.

## Local data

Tracking starts off on every launch. Qualified plays store the player, title, artist, qualification time and observed seconds in plaintext JSON in your local user profile. The app prunes plays older than seven rolling days on launch and while running. It keeps the last confirmed share time until cleared. Drafts stay in memory. There is no remote analytics or social account login in this app.

- Windows uses `%LOCALAPPDATA%\io.github.dp3000.nowplaying\history.json`.
- Linux uses `$XDG_DATA_HOME/io.github.dp3000.nowplaying/history.json`, normally `~/.local/share/io.github.dp3000.nowplaying/history.json`.

Use **Clear local history** before uninstalling to delete saved listening and reset the boundary. Exports, system clipboard history and published posts remain separate. Use Windows installed apps settings or `sudo apt remove now-playing` to remove the program.

## Contribute

Use current stable Rust and run these commands from `desktop/`. Use the MSVC toolchain and Visual Studio C++ build tools on Windows. On Linux install a C linker, e.g. `build-essential` on Ubuntu.

```sh
cargo fmt --check
cargo test --locked
cargo build --release --locked
```

For a Linux end-to-end adapter test, run the fixture in a new private session bus.

```sh
dbus-run-session -- env NOW_PLAYING_PRIVATE_BUS=1 cargo test --locked mpris_fixture -- --ignored
```

On macOS, `cargo test --locked` exercises the portable logic and headless UI. Use the [Swift app](../README.md) for actual Mac playback.

- [source.rs](src/source.rs) maps OS media metadata to a `Sample`. A player already exposing a session can be selected via **All players**. To add a dedicated filter, extend `Source` and its label, match the stable application or bus name before fetching metadata, register the selector in `Source::ALL`, and add sample IDs to the filter tests. A new OS supplies a platform-specific `poll` with the same output.
- [history.rs](src/history.rs) consumes timestamped samples. This layer owns qualification, retention, ranking and share boundaries and has no UI or operating-system dependencies. Test behavioral changes with synthetic sequences here and in the Mac tests before changing either implementation.
- [store.rs](src/store.rs) uses a single writer lock and atomic replacement. [card.rs](src/card.rs) renders the PNG independently of the display. The bundled typeface has limited script coverage. A name it cannot display is replaced with a fallback on the card. Review the text before publishing.
- [main.rs](src/main.rs) provides the egui interface and clipboard handoff. To add another manual destination, extend `DESTINATIONS` with a fixed trusted HTTPS URL and adapt the guidance. Opening a site never marks a draft as shared.

### Package

Bump the version in [Cargo.toml](Cargo.toml) and refresh the lockfile before producing a new release. Packaging uses Python 3 to gather third-party notices. On Linux, run `./packaging/linux.sh` with dpkg installed after the release build. On Windows with NSIS 3.13, use PowerShell.

```powershell
New-Item -ItemType Directory -Force dist | Out-Null
$version = (cargo metadata --locked --no-deps --format-version 1 | ConvertFrom-Json).packages[0].version
python packaging/notices.py x86_64-pc-windows-msvc target/third-party.txt
& "${env:ProgramFiles(x86)}\NSIS\makensis.exe" "/DAppVersion=$version" packaging/windows.nsi
```

Both output to `desktop/dist/`. Before distribution, validate fresh install, upgrade, player discovery, minimize/wake, image export, clipboard, clearing and uninstall on each target. Review dependency notices, sign the Windows application and installer, and verify release checksums. Keep the filenames above when attaching a tested build to a GitHub release.

### Native smoke checks

Both smoke scripts require a clean GitHub-hosted runner. They install and remove the package, launch its actual UI twice, check pruning of synthetic listening history, verify the app responds to a close request and confirm uninstall preserves history. The upgrade fixture uses the current binary with earlier package metadata because this is the first release on these platforms. The scripts generate and edit a synthetic caption, write the result of the copy action to the OS clipboard, then verify it in another process. No sign-in or social sites are involved.

- Ubuntu needs `xvfb`, `xauth`, `xdotool`, `dbus-x11`, `libgl1-mesa-dri` and `libglx-mesa0`. Run `dbus-run-session -- xvfb-run -a ./packaging/smoke-linux.sh` after packaging.
- Windows uses NSIS to build the earlier-version fixture. Run `pwsh -NoProfile -File ./packaging/smoke-windows.ps1` after packaging. On a hosted runner without a modern OpenGL driver, provide `-MesaDir` with a directory of trusted x64 Mesa software-rendering DLLs. These temporary DLLs stay outside the release installer.
- On an idle Windows hosted runner, run `cargo test --locked smtc_fixture -- --ignored --nocapture` to publish synthetic play and pause states to Windows media controls. The fixture sets no audio source and acts only on its own player. It needs Media Foundation and a working Windows media session broker. A missing broker leaves this integration unverified.

The regular test suite renders a recap at 100%, 125% and 200% display scaling, including the minimum window size. This checks the UI drawing commands and image dimensions. It does not test hardware monitors or vendor graphics drivers.
