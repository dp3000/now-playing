//! Match player IDs before asking for any track metadata.
use crate::history::{Sample, Track};

#[derive(Default, Clone, Copy, Debug, PartialEq, Eq)]
pub enum Source {
    #[default]
    Spotify,
    #[cfg(windows)]
    AppleMusic,
    Any,
}

impl Source {
    pub const ALL: &[Self] = &[
        Self::Spotify,
        #[cfg(windows)]
        Self::AppleMusic,
        Self::Any,
    ];

    pub fn label(self) -> &'static str {
        match self {
            Self::Spotify => "Spotify",
            #[cfg(windows)]
            Self::AppleMusic => "Apple Music",
            Self::Any => "All players",
        }
    }

    fn matches(self, id: &str) -> bool {
        let id = id.to_ascii_lowercase();
        match self {
            Self::Spotify => {
                id == "spotify"
                    || id.starts_with("spotify.")
                    || id.starts_with("spotifyab.spotifymusic_")
            }
            #[cfg(windows)]
            Self::AppleMusic => {
                id == "applemusic.exe"
                    || id == "applemusic"
                    || id.starts_with("appleinc.applemusic_")
            }
            Self::Any => true,
        }
    }
}

fn clean(text: &str) -> String {
    text.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .take(256)
        .collect()
}

fn sample(
    id: &str,
    title: &str,
    artist: &str,
    playing: bool,
    duration: Option<u64>,
    position: Option<u64>,
) -> Option<Sample> {
    let title = clean(title);
    if title.is_empty() {
        return None;
    }
    let artist = clean(artist);
    let artist = if artist.is_empty() {
        "Unknown artist".into()
    } else {
        artist
    };
    Some(Sample {
        track: Track {
            player: clean(id),
            title,
            artist,
        },
        playing,
        duration,
        position,
    })
}

#[cfg(target_os = "linux")]
pub fn poll(source: Source) -> Result<Option<Sample>, Box<dyn std::error::Error>> {
    use std::{collections::HashMap, time::Duration};
    use zbus::{
        blocking::{Proxy, connection::Builder, fdo::DBusProxy},
        zvariant::OwnedValue,
    };
    let conn = Builder::session()?
        .method_timeout(Duration::from_secs(2))
        .build()?;
    let mut names = DBusProxy::new(&conn)?.list_names()?;
    names.sort();
    let mut paused = None;
    let mut failed = false;
    for name in names {
        let Some(id) = name.as_str().strip_prefix("org.mpris.MediaPlayer2.") else {
            continue;
        };
        if !source.matches(id) {
            continue;
        }
        let read = || -> zbus::Result<Option<Sample>> {
            let player = Proxy::new(
                &conn,
                name.as_str(),
                "/org/mpris/MediaPlayer2",
                "org.mpris.MediaPlayer2.Player",
            )?;
            let status: String = player.get_property("PlaybackStatus")?;
            if status != "Playing" && status != "Paused" {
                return Ok(None);
            }
            let mut meta: HashMap<String, OwnedValue> = player.get_property("Metadata")?;
            let title = meta
                .remove("xesam:title")
                .and_then(|v| String::try_from(v).ok())
                .unwrap_or_default();
            let artist = meta
                .remove("xesam:artist")
                .and_then(|v| Vec::<String>::try_from(v).ok())
                .unwrap_or_default()
                .join(", ");
            let seconds = |us| u64::try_from(us).ok().map(|n| n / 1_000_000);
            let duration = meta
                .remove("mpris:length")
                .and_then(|v| i64::try_from(v).ok())
                .and_then(seconds);
            let position = player
                .get_property::<i64>("Position")
                .ok()
                .and_then(seconds);
            Ok(sample(
                id,
                &title,
                &artist,
                status == "Playing",
                duration,
                position,
            ))
        };
        match read() {
            Ok(Some(s)) if s.playing => return Ok(Some(s)),
            Ok(Some(s)) => paused = Some(s),
            Err(_) => failed = true,
            _ => {}
        }
    }
    if failed && paused.is_none() {
        return Err("Player unavailable".into());
    }
    Ok(paused)
}

#[cfg(windows)]
pub fn poll(source: Source) -> Result<Option<Sample>, Box<dyn std::error::Error>> {
    use std::{sync::mpsc, time::Duration};
    use windows::{
        Media::Control::{
            GlobalSystemMediaTransportControlsSessionManager as Manager,
            GlobalSystemMediaTransportControlsSessionPlaybackStatus as Status,
        },
        Win32::System::WinRT::{RO_INIT_MULTITHREADED, RoInitialize, RoUninitialize},
    };
    // Each poll runs on its own worker. Balance WinRT even if the session vanishes.
    struct Apartment;
    impl Drop for Apartment {
        fn drop(&mut self) {
            unsafe { RoUninitialize() }
        }
    }
    unsafe { RoInitialize(RO_INIT_MULTITHREADED)? };
    let _apartment = Apartment;
    // WinRT cancellation is best effort. A late completion only sees its own
    // dropped receiver, so a stalled player cannot block the next session.
    macro_rules! wait_for_media {
        ($request:expr) => {{
            let request = $request;
            let (tx, rx) = mpsc::channel();
            request.when(move |result| {
                let _ = tx.send(result);
            })?;
            rx.recv_timeout(Duration::from_secs(2)).inspect_err(|_| {
                let _ = request.Cancel();
            })??
        }};
    }
    let mut paused = None;
    let mut failed = false;
    let manager = wait_for_media!(Manager::RequestAsync()?);
    let sessions = manager.GetSessions()?;
    for i in 0..sessions.Size()? {
        // One disappearing or inaccessible session should not mask the next player.
        let read = || -> Result<Option<Sample>, Box<dyn std::error::Error>> {
            let session = sessions.GetAt(i)?;
            let id = session.SourceAppUserModelId()?.to_string_lossy();
            if !source.matches(&id) {
                return Ok(None);
            }
            let status = session.GetPlaybackInfo()?.PlaybackStatus()?;
            if status != Status::Playing && status != Status::Paused {
                return Ok(None);
            }
            let meta = wait_for_media!(session.TryGetMediaPropertiesAsync()?);
            let timeline = session.GetTimelineProperties().ok();
            let seconds = |ticks| u64::try_from(ticks).ok().map(|n| n / 10_000_000);
            let duration = timeline
                .as_ref()
                .and_then(|t| t.EndTime().ok())
                .and_then(|t| seconds(t.Duration));
            let position = timeline
                .and_then(|t| t.Position().ok())
                .and_then(|t| seconds(t.Duration));
            Ok(sample(
                &id,
                &meta.Title()?.to_string_lossy(),
                &meta.Artist()?.to_string_lossy(),
                status == Status::Playing,
                duration,
                position,
            ))
        };
        match read() {
            Ok(Some(s)) if s.playing => return Ok(Some(s)),
            Ok(Some(s)) => paused = Some(s),
            Err(_) => failed = true,
            _ => {}
        }
    }
    if failed && paused.is_none() {
        return Err("Player unavailable".into());
    }
    Ok(paused)
}

#[cfg(not(any(windows, target_os = "linux")))]
pub fn poll(_: Source) -> Result<Option<Sample>, Box<dyn std::error::Error>> {
    Err("Use the Swift app for macOS playback".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn filters_before_reading_and_cleans_titles() {
        assert!(Source::Spotify.matches("SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify"));
        assert!(Source::Spotify.matches("spotify.instance1234"));
        assert!(Source::Spotify.matches("Spotify.exe"));
        assert!(!Source::Spotify.matches("chrome.instance1234"));
        assert!(sample("x", "  ", "A", true, None, None).is_none());
        let s = sample("x", "Song\n    title", "", true, None, None).unwrap();
        assert_eq!(s.track.title, "Song title");
        assert_eq!(s.track.artist, "Unknown artist");
    }
}

#[cfg(all(test, target_os = "linux"))]
mod mpris_tests {
    use super::*;
    use std::collections::HashMap;
    use zbus::{blocking::connection::Builder, zvariant::Value};

    struct Fixture;

    #[zbus::interface(name = "org.mpris.MediaPlayer2.Player")]
    impl Fixture {
        #[zbus(property)]
        fn playback_status(&self) -> &str {
            "Playing"
        }
        #[zbus(property)]
        fn metadata(&self) -> HashMap<&str, Value<'_>> {
            HashMap::from([
                ("xesam:title", Value::from("Night Drive")),
                ("xesam:artist", Value::from(vec!["Test Artist"])),
                ("mpris:length", Value::from(190_000_000_i64)),
            ])
        }
        #[zbus(property)]
        fn position(&self) -> i64 {
            20_000_000
        }
    }

    #[test]
    #[ignore = "Run in a fresh dbus-run-session with NOW_PLAYING_PRIVATE_BUS=1"]
    fn mpris_fixture() {
        assert_eq!(std::env::var("NOW_PLAYING_PRIVATE_BUS").as_deref(), Ok("1"));
        let _browser = Builder::session()
            .unwrap()
            .serve_at("/org/mpris/MediaPlayer2", Fixture)
            .unwrap()
            .name("org.mpris.MediaPlayer2.browser.fixture")
            .unwrap()
            .build()
            .unwrap();
        assert!(poll(Source::Spotify).unwrap().is_none());
        let _service = Builder::session()
            .unwrap()
            .serve_at("/org/mpris/MediaPlayer2", Fixture)
            .unwrap()
            .name("org.mpris.MediaPlayer2.spotify.fixture")
            .unwrap()
            .build()
            .unwrap();
        let s = poll(Source::Spotify).unwrap().unwrap();
        assert!(s.playing);
        assert_eq!(s.track.player, "spotify.fixture");
        assert_eq!(s.track.title, "Night Drive");
        assert_eq!(s.track.artist, "Test Artist");
        assert_eq!(s.duration, Some(190));
        assert_eq!(s.position, Some(20));
    }
}

#[cfg(all(test, windows))]
#[test]
#[ignore = "Requires an idle, disposable Windows hosted runner with Media Foundation"]
fn smtc_fixture() -> Result<(), Box<dyn std::error::Error>> {
    use windows::{
        Media::{
            Control::GlobalSystemMediaTransportControlsSessionManager as Manager,
            MediaPlaybackStatus, MediaPlaybackType, Playback::MediaPlayer,
        },
        Win32::System::WinRT::{RO_INIT_MULTITHREADED, RoInitialize, RoUninitialize},
        core::HSTRING,
    };

    crate::assert_hosted_runner();
    struct Apartment;
    impl Drop for Apartment {
        fn drop(&mut self) {
            unsafe { RoUninitialize() }
        }
    }
    unsafe { RoInitialize(RO_INIT_MULTITHREADED)? };
    let _apartment = Apartment;
    let manager = Manager::RequestAsync()?.join()?;
    if manager.GetSessions()?.Size()? != 0 {
        return Err("Fixture requires an isolated Windows media broker.".into());
    }

    // Advertise synthetic playback through WinRT. No media source, sound or player commands.
    let player = MediaPlayer::new()?;
    player.SetIsMuted(true)?;
    player.CommandManager()?.SetIsEnabled(false)?;
    let controls = player.SystemMediaTransportControls()?;
    controls.SetIsEnabled(true)?;
    controls.SetIsPlayEnabled(true)?;
    controls.SetIsPauseEnabled(true)?;
    let display = controls.DisplayUpdater()?;
    display.SetType(MediaPlaybackType::Music)?;
    let music = display.MusicProperties()?;
    music.SetTitle(&HSTRING::from("Now Playing SMTC fixture"))?;
    music.SetArtist(&HSTRING::from("Test Artist"))?;
    display.Update()?;

    for (status, playing) in [
        (MediaPlaybackStatus::Playing, true),
        (MediaPlaybackStatus::Paused, false),
    ] {
        controls.SetPlaybackStatus(status)?;
        let mut found = false;
        for _ in 0..40 {
            std::thread::sleep(std::time::Duration::from_millis(250));
            if let Some(sample) = poll(Source::Any)?
                && sample.track.title == "Now Playing SMTC fixture"
                && sample.track.artist == "Test Artist"
                && sample.playing == playing
            {
                found = true;
                break;
            }
        }
        if !found {
            return Err("Windows did not expose the requested synthetic media state.".into());
        }
        assert!(poll(Source::Spotify)?.is_none());
    }
    controls.SetPlaybackStatus(MediaPlaybackStatus::Stopped)?;
    controls.SetIsEnabled(false)?;
    player.Close()?;
    Ok(())
}
