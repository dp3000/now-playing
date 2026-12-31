# Adding a macOS playback source

The [source registry](../menubar/PlaybackSources.swift) supplies the rows in **Sources** and feeds both Slack and recap tracking. Each adapter is compiled into the app. There is no runtime plug-in loader. The registry stores the selected IDs in user defaults and begins with Apple Music only. Disabling every source is a saved choice.

The first enabled player that reports active playback wins. A paused or unreadable player yields to the next one. When nothing plays, a permission error is reported if any source failed. Otherwise a paused sample can preserve a session. Notifications trigger a fresh read, and the 20-second timer covers missed changes and players without notifications. Notification payloads never supply track metadata.

| Player | Read path | Artwork when Slack photo sync is enabled |
| --- | --- | --- |
| [Apple Music](../menubar/Music.swift) | Automation for the running Music app | Embedded image, with Apple catalog fallback for missing or stale stream artwork |
| [Spotify](../menubar/Spotify.swift) | Automation for the running desktop app | Spotify’s current cover URL on `i.scdn.co` |
| [Apple Podcasts](../menubar/Podcasts.swift) | Accessibility for the mini player in an open Podcasts window | Apple catalog lookup by episode title, only accepting a single exact match |

The Podcasts adapter uses [macOS Accessibility](https://developer.apple.com/documentation/applicationservices/axuielement_h) after the user opts in. It looks for the mini player’s active flag and a single episode title in its metadata region. It ignores the library and subtitle. A closed window or changed layout can prevent detection. Paused episodes with no active title appear idle. Podcasts does not reliably provide show name, duration or position here. The recap groups those listens under “Apple Podcasts” and estimates elapsed listening from observations. A pause can split an episode into separate listens if the player hides the title.

Spotify duration is normalized from [milliseconds](https://community.spotify.com/forum/en/discussion/4537211/issue-with-applescript) even though its scripting dictionary labels the value as seconds. Position is already seconds. Reading a local player reflects the state that app exposes, which may include remote playback. The app never requests a Spotify API token.

## Register an adapter

1. Add a file under `menubar/` with a `PlaybackSource` descriptor. Use a stable, unique identifier, preferably the player's bundle ID. Changing one loses the saved opt-in and splits new listens from old ones. Give it a label, SF Symbol and short permission hint. For example, the following descriptor can wrap an existing `ExamplePlayer` implementation.

   ```swift
   @MainActor
   enum ExampleSource {
       static let source = PlaybackSource(
           id: "org.example.player",
           name: "Example Player",
           symbol: "headphones",
           detail: "Desktop app",
           read: { try await ExamplePlayer.currentPlayback() }
       )
   }
   ```

2. Return a `Playback` with a title, artist, album, position and duration in seconds, and a playing flag. Use `nil` for unknown times. Return a paused sample when possible, `nil` if idle or closed, and throw a helpful `Problem` if access fails. The registry assigns the source ID. The history layer handles timing, skips and qualification.
3. Optional fields include `notification`, `settingsURL`, `requestAccess`, `statusEmoji` and `cover`. Keep polling read-only, check that the player is running first, and move blocking operations off the UI thread. Prompt only on an explicit user action. Load cover images only in `cover`, validate the provider and convert bytes through `Music.jpeg`. Return `nil` when the cover is missing or ambiguous so Slack can restore the saved photo.
4. Add the descriptor to `PlaybackSources.shared` in the desired priority order and add the filename to the test build in [test.sh](../test.sh) and [inference/test.sh](../inference/test.sh). The release build picks up Swift files automatically. Document any new permissions, data storage or network lookups in the app and privacy policy.
5. Extend [SourceChecks](../tests/SourceChecks.swift) with synthetic reads and run `./test.sh`. Include disabled and denied states, simultaneous players, missing metadata and source switches during artwork downloads. Test the installed app locally with the player paused, playing and closed before releasing. Check that playback tracking and Slack can each be disabled independently.

For background on Spotify’s change signal, see the [distributed notification example](https://gist.github.com/loretoparisi/6092634d34e97a062029b078215b6bdc). The timer remains important because a player update may change its notifications or mini-player layout.
