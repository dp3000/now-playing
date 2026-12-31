# Now Playing

<img align="right" src="assets/Sorbet.png" width="96" alt="Five colorful audio bars">

Turn your listening history into an editable post and a graphic. On Mac you can also sync the current title or cover to Slack. Each feature works independently.

Now Playing 2.5 is stable on Mac. Windows and Linux are previews. [Read the release notes](docs/release-notes-2.5.md).

| Platform | Playback sources | Features |
| --- | --- | --- |
| macOS 13+, Apple silicon and Intel | Apple Music, Spotify desktop, Apple Podcasts | Flexible and scheduled recaps, Slack profile sync, Sparkle updates. Experimental local writing on Apple silicon. |
| Windows 10 1809+ and 11, x64 | Spotify, Apple Music, other media sessions | Local recap preview, editable caption, PNG and browser handoff |
| Ubuntu 22.04+ or Debian 12+, amd64 | Spotify and other MPRIS players | Same preview features as Windows |

[![Sponsor Now Playing on GitHub](assets/sponsor.svg)](https://github.com/sponsors/dp3000)

## Download and install

[Find a released installer](https://getnowplaying.vercel.app/install/#downloads) · [All GitHub releases](https://github.com/dp3000/now-playing/releases)

The website uses platform hints in the browser and checks for actual release assets. Choose another platform manually on the install page. A preview built from this source may not be listed yet.

- **Mac.** Open `Now-Playing.dmg` and drag **Now Playing.app** to the **Applications** shortcut. Eject the image and launch the copy in Applications. If you downloaded the earlier ZIP, expand it in Downloads first, then drag the app to Applications. Look for the five colorful bars in the menu bar.
- **Windows.** Run `Now-Playing-Windows-x64.exe` and use the setup wizard. Launch from Start.
- **Linux.** Open `Now-Playing-Linux-amd64.deb` in Software Install, or run `sudo apt install ./Now-Playing-Linux-amd64.deb` from the download folder.

See [Windows and Linux setup, privacy and build instructions](desktop/README.md). The steps below describe the Mac app. Upgrading from Python? [Remove the old background jobs](#upgrading-from-the-python-version) first.

### Updates

**Upgrading from 2.0 or 2.1?** Right-click the menu bar icon, choose **Quit Now Playing**, and let the app restore your Slack profile. Download the latest Mac installer, replace your existing app, and reopen it. If your saved connection has expired, sign in again and check your Slack photo.

Starting with 2.2, Now Playing checks for updates daily while running. It downloads updates in the background and normally installs them when you quit. If an update needs your attention, Sparkle may ask you to approve it or restart the app.

Right-click the menu bar icon and choose **Check for Updates…** to check now. Turn off **Automatically Check for Updates** in the same menu to switch to manual checks.

## Choose players on Mac

Click the five bars and choose **Sources**. Selection applies to both Slack and recaps. Apple Music starts selected. New players are off until you turn them on. If multiple players are playing, the first active source in the list wins. Turn them all off to stop checking playback.

- Apple Music and Spotify read the local desktop apps through **System Settings → Privacy & Security → Automation**. The app does not launch either player.
- Apple Podcasts needs **Accessibility** permission and an open Podcasts player window. It reads the visible mini player’s episode title and play state. Show name, duration and position are unreliable here, so episodes are grouped under Apple Podcasts. Layout changes may interrupt detection.

## Listening Recap

Click **Listening Recap** or right-click the bars to open it directly. Turn on **Track listens** when you want local history. No social or Slack account is needed. Now Playing observes playback while it is running, with no prior history import. A play qualifies after 30 seconds or half its length, whichever comes first. Pauses and long gaps are excluded. Times are estimates. A play belongs to the local date it started.

1. Choose **Since last share**, **Today**, **Last 7 days** or inclusive **Custom dates**. Click **Generate** for a snapshot. Generating again replaces the previous manual snapshot and its unsaved edits. Recaps can include today and the previous seven local days.
2. Select a snapshot or a daily draft under **Review**. At 8 AM local time, the app prepares the previous day’s draft if there were qualifying plays. It catches up on wake or launch. Use **… → Notify when ready** for reminders.
3. Choose a destination and edit the text. **Reset** restores the original summary. [Draft locally](inference/README.md) tries an optional, offline conversation starter on Apple silicon. The standard caption needs no model.
4. Finish posting in the destination. **Mark as shared** records the last qualifying play on this card across all destinations. Opening, copying and exporting leave that boundary alone. Plays that qualified while you edited are included next time. Your first recap since sharing includes all retained history.

### Sharing options

- **X.** Open a prefilled draft. This sends the caption to X in a browser URL, which can appear in browser history. To include the card, enable **Copy graphic when opening X** and press **⌘V** in the composer. With that option off the clipboard stays untouched.
- **Facebook, Instagram and TikTok.** **Copy text & open** copies your caption and opens the chosen site. Save the PNG and attach it manually. Transfer it to your phone for photo posts if needed. No access tokens or automatic publishing.
- **More…** opens the system share sheet. The selected service determines what it can accept.
- **Save PNG…** saves only the card. You can also drag it, copy it or copy the image description. **Export…** saves the graphic, edited caption in `Post.txt` and the complete list in `Tracks.txt`. Keep that list private unless you intend to publish it.

## Connect to Slack

1. In **Slack**, click **Connect to Slack**, select your workspace in the browser, and review the two profile permissions. If Slack requires an admin to approve the app, request approval and connect again after approval.
2. Click **Allow** and let the browser reopen Now Playing. Check the workspace name. You can disconnect here without sharing a song.
3. Choose **Track title**, **Cover artwork**, or both. Click **Start Syncing**. Allow access to the selected player when prompted. If needed, review **System Settings → Privacy & Security → Automation**.
4. Play something in a selected app on this Mac. Click the five colorful bars in the menu bar to see the current state and change your choices. Closing the window keeps sync running.

The app connects to one Slack account at a time. Each person signs in on their own Mac. Your workspace may restrict profile edits or require Marketplace review.

### What changes

- **Track title** shares a music or microphone emoji and the title, shortened to fit Slack. Existing nonempty statuses take priority. The app clears its own status after playback stops, and sets a ten-minute expiry in case the Mac goes offline.
- **Cover artwork** is off by default. Now Playing saves your previous Slack photo locally before replacing it. If a cover is unavailable, it tries to restore your photo. Changing your photo directly in Slack while artwork is showing turns off artwork sync when the app detects the change. Share only artwork you have permission to use.
- If Slack leaves a photo upload unconfirmed, Now Playing pauses sync and keeps the backup. Check your photo in Slack, then choose **Keep Current Photo** to leave it as it is or **Restore Saved Photo** to replace it with the backup. Either choice turns off artwork sync.
- A short pause gives you time to skip tracks. Normal restoration takes about 12–35 seconds after playback stops. **Photos have no automatic expiry.** Sleep, network errors or a forced quit can leave a cover visible until the app can restore it. Leave Now Playing open and connected until restoration finishes. The saved image is a square JPEG, so restoration may change its resolution or compression.
- Turn both switches off to stay connected without syncing. Right-click the menu bar icon and choose **Quit Now Playing** to restore the profile and stop the app. Reopening it resumes your saved choices.
- **Disconnect** attempts restoration, revokes the current access token and clears the local connection and sync state. Resolve any pending photo recovery before disconnecting. Disconnect and quit before moving the app to the Trash. Removing the installation for a whole workspace is a separate Slack admin action.

## Upgrading from the Python version

Version 2 replaces the Python scripts and background jobs with a standalone Mac app. GitHub, X profile sync and lyrics remain available in the [previous version](https://github.com/dp3000/now-playing/tree/b91fedb).

Before upgrading, check that any profile photos and banners have been restored. Run `./install.sh uninstall` from your previous checkout to remove both launch agents, disable the old sync targets and sign out of the old Slack integration. Then connect in the new app. It keeps separate settings.

## Privacy

Listening history is off by default. When enabled it stores playback metadata and generates graphics locally in `~/Library/Application Support/io.github.dp3000.nowplaying/Recaps/`. The app keeps today and the previous seven local days, pruning older data while running or when reopened. Turning off **Track listens** stops recording. Choose **… → Clear Recap History** to remove recorded listens, drafts and the local share marker. Recap files are unencrypted and include titles, artists, source IDs and timestamps. The marker survives normal history pruning until cleared. This leaves your separate exports, clipboard contents, and anything you’ve already shared alone. Disconnecting Slack does not affect recaps.

With Slack sync or listening history enabled, the app reads selected players’ playback metadata using the permissions above. It never captures audio. Clipboard and export copies are outside the app’s control. The optional local caption helper receives a generic listening pattern without names, titles or raw history.

[Sparkle](https://sparkle-project.org/) contacts GitHub for the signed update feed and downloads, independently of Slack sync. Update checks don’t include your song, artwork or Slack credentials.

For artwork missing from Music or potentially stale on streams, the app searches Apple’s iTunes catalog using the artist and album or song title. Matching images come from Apple’s image CDN. For Spotify, the app fetches the current cover from Spotify’s image CDN. For Podcasts, it can send the episode title to Apple’s catalog to find a matching cover. The app skips these lookups when artwork sync is off. Recaps use bundled Sorbet artwork.

Slack receives the selected profile updates. People who can see your Slack profile may see your music. The app requests two user permissions, which Slack grants at the profile level.

| Permission | How Now Playing uses it |
| --- | --- |
| `users.profile:read` | Read the connected member’s status and current photo to protect manual edits and back up the photo. |
| `users.profile:write` | Set and clear the song status, upload a cover and restore the previous photo or default avatar. |

The Mac app talks directly to Slack and has no bot, analytics service or message, file or channel access. Slack and Apple apply their own retention policies to requests they receive.

### Local Slack data since version 2.3

The app encrypts the entire contents of `~/Library/Application Support/io.github.dp3000.nowplaying/sync.json` with AES-256-GCM. This includes the account identifier, preferences, last synced status and any photo backup. The random key, Slack credentials and last verification time stay in macOS Keychain. Earlier versions used plaintext JSON. The first successful upgrade encrypts the file in place. Older versions cannot open the new format.

Now Playing checks access on launch and about every six hours while connected, including when sharing is off. Confirmed revocation or account deactivation clears the local connection and backup. After 14 calendar days without verified Slack access, the app deletes that data the next time it can run, even if a photo still needs restoring. You may need to sign in again and set your photo manually.

**Before uninstalling**, pause Music, let the app restore your profile and use **Disconnect**. To erase this Mac's data without contacting Slack, right-click the menu bar icon and choose **Delete Local Slack Data…**. This permanently discards the backup. Check your profile and revoke access in Slack separately. Repeat on each Mac.

Trashing the app does not erase its data. A powered-off Mac or a locked Keychain can delay cleanup. If necessary, reinstall and open the app on the same Mac. If macOS prevents removal of a Keychain entry but allows updates, Now Playing clears the saved credentials and encryption key and verifies that only a placeholder remains.

See the [privacy policy](https://getnowplaying.vercel.app/privacy/) and [support and removal instructions](https://getnowplaying.vercel.app/support/#remove).

## Build and test

With Xcode command line tools on a Mac, run the following from the project root.

```sh
./test.sh
./build.sh
```

The first run downloads a pinned Sparkle release from GitHub. [The setup script](build-tools/sparkle.sh) verifies its SHA-256 checksum before extraction. The checks simulate playback, generate and export a recap, verify X composer links, build the update menu without starting the scheduler and simulate Slack responses. They never authorize an account or write to Slack.

Packaging uses Python 3.9+ and installs pinned Finder layout tools in a disposable virtual environment. They are absent from the shipped app. The build creates a universal Intel and Apple silicon bundle at `dist/Now Playing.app`, a first-install image at `dist/Now-Playing.dmg` and a Sparkle ZIP at `dist/Now-Playing.zip`. The default build is ad hoc signed for local testing.

### Contributing

- [Add a Mac playback source](docs/sources.md) or [extend the Windows and Linux adapters](desktop/README.md#contribute).
- [Review the Swift and Rust architecture](docs/architecture.md) and [local caption test results](inference/README.md).
- [Verify a published Sparkle update](.github/workflows/verify-published.yml) on a disposable Mac.

### Publish an update

Increment the integer `CFBundleVersion` for every release and set `CFBundleShortVersionString` to the visible version in [Info.plist](build-tools/Info.plist). Sparkle compares the build numbers.

Release builds need a Developer ID Application identity, a configured notarytool profile and the matching [Sparkle signing key](https://sparkle-project.org/documentation/#eddsa-ed25519-signatures) in Keychain under the account `io.github.dp3000.nowplaying`. Keep a secure backup of this key. Generating a different key on another Mac will break updates for existing installations.

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="your-notary-profile" ./build.sh
```

The release build signs the app and its helpers, notarizes the app and staples the ticket before creating the ZIP. It then signs the final ZIP and the update feed. Push the tag `v<version>` for the exact source you built. Attach the signed and notarized `dist/Now-Playing.dmg`, `dist/Now-Playing.zip` and `dist/appcast.xml` to the same GitHub release before marking it latest. Keep their filenames and contents unchanged.

Before publishing, run `./build-tools/verify-release.sh "/path/to/previous/Now Playing.app"` with a trusted previous release. This validates the tickets and signatures, makes a fresh copy from the disk image and verifies the update feed and ZIP with the previous public key. The [Mac](.github/workflows/macos.yml) and [Windows and Linux](.github/workflows/desktop.yml) workflows test packaging and launches on clean runners. Include the reviewed `Now-Playing-Windows-x64.exe` and `Now-Playing-Linux-amd64.deb` for releases that offer previews. Keep the optional model separate from all installers.

The [stable feed](https://github.com/dp3000/now-playing/releases/latest/download/appcast.xml) points to the ZIP under its versioned tag. Verify all public downloads against the local files and check the downloaded app on a clean Mac.

## Slack configuration for maintainers

The Mac app starts sign-in when someone clicks **Connect to Slack**. No developer account or manual token setup is needed. [Now Playing in the Slack developer dashboard](https://api.slack.com/apps/A0D0T7M057T) uses [unlisted distribution](https://docs.slack.dev/app-management/distribution/). Some workspaces require admin approval or a Marketplace listing.

Slack’s [desktop OAuth flow with PKCE](https://docs.slack.dev/authentication/using-pkce/) uses a public client ID. The app generates a fresh verifier and state for each sign-in and expires the attempt after five minutes. A generic Slack install link skips that step. Never embed a client secret or workspace token in the app.

The [Slack manifest](slack-app-manifest.json) and [OAuth code](menubar/Slack.swift) use the exact callback `io.github.dp3000.nowplaying://slack/callback`. [Info.plist](build-tools/Info.plist) registers the `io.github.dp3000.nowplaying` scheme with macOS. Slack issues rotating user tokens for this custom scheme even when the general token rotation setting is off. The app stores them in Keychain and refreshes them as needed.

The [Sorbet app icon](assets/slack-icons/glass-wave-sorbet.png) and [transparent workspace emoji](assets/slack-emoji/now-playing.png) can be uploaded separately. The song status uses Slack’s built-in music notes emoji.

## Support the project

If Now Playing has helped you share a favorite song with a teammate, consider [sponsoring me on GitHub](https://github.com/sponsors/dp3000). One-time and monthly contributions help me test new macOS releases and keep Slack sync working smoothly.

---

[MIT license](LICENSE)
