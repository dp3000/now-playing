# Now Playing

<img align="right" src="assets/Sorbet.png" width="96" alt="Five colorful audio bars">

Share what’s playing in Apple Music on your Slack profile, right from the Mac menu bar. Set the song title as your status, use the album cover as your profile photo, or do both.

[![Sponsor Now Playing on GitHub](assets/sponsor.svg)](https://github.com/sponsors/dp3000)

## Download and install

**[Download Now Playing for Mac (.zip)](https://github.com/dp3000/now-playing/releases/latest/download/Now-Playing.zip)** · [Release notes](https://github.com/dp3000/now-playing/releases/latest)

Requires macOS 13 or later. The same signed and notarized app runs on Apple silicon and Intel Macs.

Upgrading from the Python version? [Remove the old background jobs](#upgrading-from-the-python-version) first.

1. Open **Now-Playing.zip** in Downloads. If your browser already unpacked it, look for **Now Playing.app**.
2. Drag **Now Playing.app** to **Applications** and open it.
3. Look for the five colorful bars in the menu bar at the top of your screen.

## Connect to Slack

1. Click **Connect to Slack**, select your workspace in the browser, and review the two profile permissions. If Slack requires an admin to approve the app, request approval and connect again after approval.
2. Click **Allow** and let the browser reopen Now Playing. Check the workspace name. You can disconnect here without sharing a song.
3. Choose **Song title**, **Album artwork**, or both. Click **Start Syncing**. When macOS asks for access to Music, allow it so Now Playing can read the current track. If needed, review **System Settings → Privacy & Security → Automation**.
4. Play a song in the Music app on this Mac. Click the five colorful bars in the menu bar to see the current state and change your choices. Closing the window keeps sync running.

On macOS 14.2 or later, **Follow the Beat** makes the bars respond to five frequency bands in Music, with an extra pulse on bass hits. Allow system audio recording when macOS asks. The panel says **Following the beat** when the app detects sound. Right-click the menu bar icon to turn **Follow the Beat** off or on without changing Slack sync.

The icon stays still during pauses, when the Music audio is unavailable, on older Macs running macOS 13 through 14.1, or when Reduce Motion is enabled. If the bars stay still while a song plays, check **System Settings → Privacy & Security → Screen & System Audio Recording** for Now Playing, then toggle **Follow the Beat** off and on.

The app connects to one Slack account at a time. Each person signs in on their own Mac. Your workspace may restrict profile edits or require Marketplace review.

### What changes

- **Song title** shares the music notes emoji and the title, shortened to fit Slack. Existing nonempty statuses take priority. The app clears its own status after playback stops, and sets a ten-minute expiry in case the Mac goes offline.
- **Album artwork** is off by default. Now Playing saves your previous Slack photo locally before replacing it. If a cover is unavailable, it tries to restore your photo. Changing your photo directly in Slack while artwork is showing turns off artwork sync when the app detects the change. Share only artwork you have permission to use.
- If Slack leaves a photo upload unconfirmed, Now Playing pauses sync and keeps the backup. Check your photo in Slack, then choose **Keep Current Photo** to leave it as it is or **Restore Saved Photo** to replace it with the backup. Either choice turns off artwork sync.
- A short pause gives you time to skip tracks. Normal restoration takes about 12–35 seconds after playback stops. **Photos have no automatic expiry.** Sleep, network errors or a forced quit can leave a cover visible until the app can restore it. Leave Now Playing open and connected until restoration finishes. The saved image is a square JPEG, so restoration may change its resolution or compression.
- Turn both switches off to stay connected without syncing. Right-click the menu bar icon and choose **Quit Now Playing** to restore the profile and stop the app. Reopening it resumes your saved choices.
- **Disconnect** attempts restoration, revokes the current access token and clears the local connection and sync state. Resolve any pending photo recovery before disconnecting. Disconnect and quit before moving the app to the Trash. Removing the installation for a whole workspace is a separate Slack admin action.

## Upgrading from the Python version

Version 2 replaces the Python scripts and background jobs with a standalone Mac app. It supports Apple Music and Slack. Spotify, GitHub, X profile sync and lyrics remain available in the [previous version](https://github.com/dp3000/now-playing/tree/b91fedb).

Before upgrading, check that any profile photos and banners have been restored. Run `./install.sh uninstall` from your previous checkout to remove both launch agents, disable the old sync targets and sign out of the old Slack integration. Then connect in the new app. It keeps separate settings.

## Privacy

The app reads Apple Music playback on this Mac only when syncing is enabled. For artwork missing from Music or potentially stale on streams, it searches Apple’s iTunes catalog using the artist and album or song title. Matching images come from Apple’s image CDN. The app skips these lookups when artwork is off.

**Follow the Beat** uses a private Core Audio tap limited to the Music app's output during playback. It analyzes the signal in memory on this Mac. It never uses the microphone, captures the screen, saves audio or sends audio to Slack. You can decline audio access and still sync your song title and artwork.

Slack receives the selected profile updates. People who can see your Slack profile may see your music. The app requests two user permissions, which Slack grants at the profile level.

| Permission | How Now Playing uses it |
| --- | --- |
| `users.profile:read` | Read the connected member’s status and current photo to protect manual edits and back up the photo. |
| `users.profile:write` | Set and clear the song status, upload a cover and restore the previous photo or default avatar. |

There is no bot, analytics service or Now Playing server. The app requests no message, file or channel access. Slack access and refresh tokens live in macOS Keychain. The app stores the account identifier, preferences, last status it set and any active photo backup in `~/Library/Application Support/io.github.dp3000.nowplaying/sync.json`. It clears the backup after successful restoration and removes the state file on disconnect. Slack and Apple apply their own retention policies to requests they receive.

## Build and test

With Xcode command line tools on a Mac, run the following from the project root.

```sh
./test.sh
./build.sh
```

The checks use simulated responses and never authorize an account or write to Slack. The build creates a universal Intel and Apple silicon bundle at `dist/Now Playing.app` and a ZIP at `dist/Now-Playing.zip`. The default build is ad hoc signed for local testing. To prepare a public download, use a Developer ID Application identity and a configured notarytool Keychain profile.

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="your-notary-profile" ./build.sh
```

The release build signs with the hardened runtime, submits for notarization and staples the ticket before packaging. Check the downloaded ZIP on a clean Mac before distributing it.

## Slack configuration for maintainers

The Mac app starts sign-in when someone clicks **Connect to Slack**. No developer account or manual token setup is needed. [Now Playing in the Slack developer dashboard](https://api.slack.com/apps/A0D0T7M057T) uses [unlisted distribution](https://docs.slack.dev/app-management/distribution/). Some workspaces require admin approval or a Marketplace listing.

Slack’s [desktop OAuth flow with PKCE](https://docs.slack.dev/authentication/using-pkce/) uses a public client ID. The app generates a fresh verifier and state for each sign-in and expires the attempt after five minutes. A generic Slack install link skips that step. Never embed a client secret or workspace token in the app.

The [Slack manifest](slack-app-manifest.json) and [OAuth code](menubar/Slack.swift) use the exact callback `io.github.dp3000.nowplaying://slack/callback`. [Info.plist](build-tools/Info.plist) registers the `io.github.dp3000.nowplaying` scheme with macOS. Slack issues rotating user tokens for this custom scheme even when the general token rotation setting is off. The app stores them in Keychain and refreshes them as needed.

The [Sorbet app icon](assets/slack-icons/glass-wave-sorbet.png) and [transparent workspace emoji](assets/slack-emoji/now-playing.png) can be uploaded separately. The song status uses Slack’s built-in music notes emoji.

## Support the project

If Now Playing has helped you share a favorite song with a teammate, consider [sponsoring me on GitHub](https://github.com/sponsors/dp3000). One-time and monthly contributions help me test new macOS releases and keep Slack sync working smoothly.

---

[MIT license](LICENSE)
