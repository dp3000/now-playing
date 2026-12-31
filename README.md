# Now Playing

<img align="right" src="assets/Sorbet.png" width="96" alt="Five colorful audio bars">

Share what’s playing in Apple Music from the Mac menu bar. Make a daily listening recap for X, sync your song title or album cover to Slack, or use both features independently.

[![Sponsor Now Playing on GitHub](assets/sponsor.svg)](https://github.com/sponsors/dp3000)

## Download and install

**[Download Now Playing for Mac (.zip)](https://github.com/dp3000/now-playing/releases/latest/download/Now-Playing.zip)** · [Release notes](https://github.com/dp3000/now-playing/releases/latest)

Requires macOS 13 or later. The same signed and notarized app runs on Apple silicon and Intel Macs.

Upgrading from the Python version? [Remove the old background jobs](#upgrading-from-the-python-version) first.

1. Open **Now-Playing.zip** in Downloads. If your browser already unpacked it, look for **Now Playing.app**.
2. Drag **Now Playing.app** to **Applications** and open it.
3. Look for the five colorful bars in the menu bar at the top of your screen.

### Updates

**Upgrading from 2.0 or 2.1?** Right-click the menu bar icon, choose **Quit Now Playing**, and let the app restore your Slack profile. Download the latest ZIP, replace your existing app, and reopen it. If your saved connection has expired, sign in again and check your Slack photo.

Starting with 2.2, Now Playing checks for updates daily while running. It downloads updates in the background and normally installs them when you quit. If an update needs your attention, Sparkle may ask you to approve it or restart the app.

Right-click the menu bar icon and choose **Check for Updates…** to check now. Turn off **Automatically Check for Updates** in the same menu to switch to manual checks.

## Daily Recap

Click the five bars in the menu bar, choose **Daily Recap**, then turn on **Track listens**. Allow Now Playing to read Music if macOS asks. You can also right-click the bars to open Daily Recap directly. No Slack connection or X developer account is needed.

Now Playing counts music it observes in the Music app on this Mac while Now Playing is running. It starts when you opt in, without importing prior history or listening on other devices. A play qualifies after 30 seconds or half the track, whichever comes first. Paused time and long gaps between observations don’t count. Times are estimates, especially for streams, quick skips and seeks. Plays belong to the local date they started.

**Preview Today** creates a snapshot after the first qualifying play. Click it again to update the snapshot. At 8 AM local time the app prepares the previous day’s recap. If your Mac was asleep or Now Playing was closed, it catches up on wake or launch from the recorded plays it still has. Days with no qualifying plays are skipped. Use the **…** menu in Daily Recap to enable **Notify when ready**.

### Share one post on X

Choose a date or click **Preview Today** to see one Sorbet card and its caption. **Open in X** fills the composer with the date, listening time, plays, artist count, top artists that fit, and a link to the [Now Playing website](https://now-playing-mac.vercel.app/). You can edit the text in X. The link is included even if you skip the graphic.

- For text only, leave **Copy graphic when opening X** off. The clipboard stays untouched.
- For an image, enable that option and press **⌘V** in the composer. You can also click **Copy graphic** independently or drag the card into X. Right-click the graphic to copy its description.
- **Export…** saves the PNG, the caption in `Post.txt` and the full song list in `Tracks.txt`.

Opening the composer sends the caption and website link to X in a browser URL, which can appear in browser history. The graphic stays local until you attach or share it. Check the account and the post in X before you publish.

## Connect to Slack

1. Click **Connect to Slack**, select your workspace in the browser, and review the two profile permissions. If Slack requires an admin to approve the app, request approval and connect again after approval.
2. Click **Allow** and let the browser reopen Now Playing. Check the workspace name. You can disconnect here without sharing a song.
3. Choose **Song title**, **Album artwork**, or both. Click **Start Syncing**. When macOS asks for access to Music, allow it so Now Playing can read the current track. If needed, review **System Settings → Privacy & Security → Automation**.
4. Play a song in the Music app on this Mac. Click the five colorful bars in the menu bar to see the current state and change your choices. Closing the window keeps sync running.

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

Daily Recap is off by default. When enabled it stores playback metadata and generates graphics locally in `~/Library/Application Support/io.github.dp3000.nowplaying/Recaps/`. The app keeps today and the previous seven local days, pruning older data while running or when reopened. Turning off **Track listens** stops recording. Choose **… → Clear Recap History** to remove recorded listens and drafts. This leaves your separate exports, clipboard contents, and anything you’ve already shared alone. Disconnecting Slack does not affect recaps.

When Slack sync or Daily Recap is enabled, Now Playing uses macOS Automation to read the current track from Music on this Mac. It doesn’t capture audio or request recording permission.

[Sparkle](https://sparkle-project.org/) contacts GitHub for the signed update feed and downloads, independently of Slack sync. Update checks don’t include your song, artwork or Slack credentials.

For artwork missing from Music or potentially stale on streams, the app searches Apple’s iTunes catalog using the artist and album or song title. Matching images come from Apple’s image CDN. The app skips these lookups when artwork sync is off. Recaps use bundled Sorbet artwork.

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

See the [privacy policy](https://now-playing-mac.vercel.app/privacy/) and [support and removal instructions](https://now-playing-mac.vercel.app/support/#remove).

## Build and test

With Xcode command line tools on a Mac, run the following from the project root.

```sh
./test.sh
./build.sh
```

The first run downloads a pinned Sparkle release from GitHub. [The setup script](build-tools/sparkle.sh) verifies its SHA-256 checksum before extraction. The checks simulate playback, generate and export a recap, verify X composer links, build the update menu without starting the scheduler and simulate Slack responses. They never authorize an account or write to Slack.

The build creates a universal Intel and Apple silicon bundle at `dist/Now Playing.app` and a ZIP at `dist/Now-Playing.zip`. The default build is ad hoc signed for local testing.

### Publish an update

Increment the integer `CFBundleVersion` for every release and set `CFBundleShortVersionString` to the visible version in [Info.plist](build-tools/Info.plist). Sparkle compares the build numbers.

Release builds need a Developer ID Application identity, a configured notarytool profile and the matching [Sparkle signing key](https://sparkle-project.org/documentation/#eddsa-ed25519-signatures) in Keychain under the account `io.github.dp3000.nowplaying`. Keep a secure backup of this key. Generating a different key on another Mac will break updates for existing installations.

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="your-notary-profile" ./build.sh
```

The release build signs the app and its helpers, notarizes the app and staples the ticket before creating the ZIP. It then signs the final ZIP and the update feed. Push the tag `v<version>` for the exact source you built. Attach **both** `dist/Now-Playing.zip` and `dist/appcast.xml` to the same GitHub release before marking it latest. Keep their filenames and contents unchanged.

The [stable feed](https://github.com/dp3000/now-playing/releases/latest/download/appcast.xml) points to the ZIP under its versioned tag. Verify both public downloads against the local files and check the downloaded app on a clean Mac.

## Experimental bundled local AI (Apple silicon only)

The normal build is unchanged. To try the opt-in prototype on an Apple silicon Mac
with Xcode Command Line Tools and CMake:

```sh
brew install cmake  # if not already installed
LOCAL_AI=1 ./build.sh
./test.sh
open "dist/Now Playing.app"
```

This builds a CPU-only llama.cpp helper from the pinned revision and downloads
SmolLM2-135M-Instruct Q4_0 (about 92 MB of weights), verifies the published
SHA-256, and copies both into the signed local app bundle. The cached weights
and runtime source stay in the gitignored `.build/local-ai/` folder. No Ollama,
server, account, or runtime download is needed. Normal builds and Intel Macs
retain the original recap; the prototype build is blocked from notarized releases.

In Daily Recap, select a preview or archived recap and use **Summarize tracks**
or **Draft tweet**. Both operate on the most-played track titles and artists
(up to four) and the observed play counts and listening time. They don't analyze
audio, lyrics, or look up music trivia. Review the result, then **Copy draft**.
Nothing is posted automatically; the existing deterministic caption, X composer,
export, archive, and Slack sync are unchanged. Generated suggestions are not saved
to history. Closing the view or clicking Cancel cancels generation; a request
times out after 30 seconds. The small model may hallucinate or fail to follow
instructions. Treat generated text as an experimental suggestion.

### Prototype validation

1. Run `./test.sh` (the subprocess tests use a fake helper, not a model).
   Then run `bash build-tools/local-ai/smoke.sh` to generate two real drafts
   from synthetic metadata and print elapsed time and peak memory.
2. With the experimental bundle, disconnect networking, preview a recap, and
   generate both suggestions. Check latency, accuracy, and variety; copy a
   tweet and inspect it before sharing.
3. Try single-track, repeated-track, mixed-artist, Unicode, long or unusual
   titles, and multiple-day recaps. Try Cancel and switching drafts while
   generating. Check the original X composer and export still work.
4. Record bundle size, peak helper memory and elapsed generation on an M1:
   use Activity Monitor or `/usr/bin/time -l` with the bundled helper and a
   ChatML prompt on stdin. Compare against the existing non-AI caption.
   Adopt a larger model only if the 135M model fails the quality threshold.
   A suggested threshold: 16 of 20 posts are worth editing/sharing, all facts
   are supported by the metadata and none contain unexpected links or mentions.

This is a local build spike, not a production feature or a measured quality claim.

## Slack configuration for maintainers

The Mac app starts sign-in when someone clicks **Connect to Slack**. No developer account or manual token setup is needed. [Now Playing in the Slack developer dashboard](https://api.slack.com/apps/A0D0T7M057T) uses [unlisted distribution](https://docs.slack.dev/app-management/distribution/). Some workspaces require admin approval or a Marketplace listing.

Slack’s [desktop OAuth flow with PKCE](https://docs.slack.dev/authentication/using-pkce/) uses a public client ID. The app generates a fresh verifier and state for each sign-in and expires the attempt after five minutes. A generic Slack install link skips that step. Never embed a client secret or workspace token in the app.

The [Slack manifest](slack-app-manifest.json) and [OAuth code](menubar/Slack.swift) use the exact callback `io.github.dp3000.nowplaying://slack/callback`. [Info.plist](build-tools/Info.plist) registers the `io.github.dp3000.nowplaying` scheme with macOS. Slack issues rotating user tokens for this custom scheme even when the general token rotation setting is off. The app stores them in Keychain and refreshes them as needed.

The [Sorbet app icon](assets/slack-icons/glass-wave-sorbet.png) and [transparent workspace emoji](assets/slack-emoji/now-playing.png) can be uploaded separately. The song status uses Slack’s built-in music notes emoji.

## Support the project

If Now Playing has helped you share a favorite song with a teammate, consider [sponsoring me on GitHub](https://github.com/sponsors/dp3000). One-time and monthly contributions help me test new macOS releases and keep Slack sync working smoothly.

---

[MIT license](LICENSE)
