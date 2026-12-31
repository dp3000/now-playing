//! Portable listening policy. No OS, UI, clock or social API dependencies.
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

pub const DAY: u64 = 86_400;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Track {
    pub player: String,
    pub title: String,
    pub artist: String,
}

#[derive(Debug, Clone)]
pub struct Sample {
    pub track: Track,
    pub playing: bool,
    pub duration: Option<u64>,
    pub position: Option<u64>,
}

#[derive(Default)]
pub struct Monitor {
    last: Option<(u64, Sample)>,
    seconds: u64,
    qualified: bool,
    interrupted: bool,
}

#[derive(Serialize, Deserialize, Debug)]
struct Play {
    track: Track,
    qualified_at: u64,
    seconds: u64,
}

#[derive(Default, Serialize, Deserialize, Debug)]
pub struct History {
    plays: Vec<Play>,
    shared_through: u64,
    // Earlier files treated the entire snapshot second as shared.
    #[serde(default)]
    shared_in_second: Option<usize>,
}

#[derive(Debug)]
pub struct Recap {
    pub period: String,
    pub caption: String,
    pub plays: usize,
    pub artists: usize,
    pub duration: String,
    pub top: String,
    through: u64,
    in_second: usize,
}

impl Monitor {
    pub fn current(&self) -> Option<&Sample> {
        self.last.as_ref().map(|(_, sample)| sample)
    }

    // A failed read is not evidence of a stop. Retain the play, but do not
    // count time across an interval where playback could not be observed.
    pub fn interrupted(&mut self) {
        self.interrupted = true;
    }

    // Credit observed wall time only. At a same-player transition, a timeline near
    // the end and the new position can account for the last few seconds of a play.
    pub fn observe(&mut self, now: u64, sample: Option<Sample>, history: &mut History) -> bool {
        let interrupted = std::mem::take(&mut self.interrupted);
        let prior = self.last.take();
        self.last = sample.map(|value| (now, value));
        let Some((at, old)) = prior else { return false };
        let Some((_, next)) = &self.last else {
            self.seconds = 0;
            self.qualified = false;
            return false;
        };
        let elapsed = now.saturating_sub(at);
        if elapsed > 15 || now < at || old.track.player != next.track.player {
            // A delayed poll earns no time. Keep an already counted play unless
            // the identity changed or the player visibly restarted near zero.
            let restarted = matches!((old.position, next.position),
                (Some(a), Some(b)) if a > b.saturating_add(1) && b <= 2);
            if !self.qualified || old.track != next.track || restarted {
                self.seconds = 0;
                self.qualified = false;
            }
            return false;
        }
        let remaining = old
            .duration
            .zip(old.position)
            .map(|(d, p)| d.saturating_sub(p));
        let replay = matches!((old.position, next.position, remaining),
            (Some(a), Some(b), Some(left)) if b < a && b <= elapsed + 1 && left <= elapsed + 1);
        let changed = old.track != next.track || replay;
        let mut credit = 0;
        let mut carry = 0;
        if !interrupted && old.playing && next.playing {
            if !changed {
                credit = elapsed;
            } else if let (Some(left), Some(position)) = (remaining, next.position)
                && left.max(position) <= elapsed
            {
                credit = left.min(elapsed - position);
                carry = position;
            }
        }
        let mut dirty = history.credit(&old, now, self, credit);
        if changed {
            self.seconds = 0;
            self.qualified = false;
            if carry > 0 {
                let current = self.current().unwrap().clone();
                dirty |= history.credit(&current, now, self, carry);
            }
        }
        dirty
    }
}

impl History {
    fn credit(&mut self, sample: &Sample, now: u64, session: &mut Monitor, seconds: u64) -> bool {
        if seconds == 0 {
            return false;
        }
        let threshold = sample
            .duration
            .filter(|d| *d > 0)
            .unwrap_or(60)
            .div_ceil(2)
            .min(30);
        session.seconds += seconds;
        if session.qualified {
            if let Some(last) = self.plays.last_mut()
                && last.track == sample.track
            {
                last.seconds = session.seconds;
                return true;
            }
            // The active play aged out of retention.
            session.seconds = seconds;
            session.qualified = false;
        }
        if session.seconds < threshold {
            return false;
        }
        self.plays.push(Play {
            track: sample.track.clone(),
            qualified_at: now,
            seconds: session.seconds,
        });
        session.qualified = true;
        true
    }

    pub fn prune(&mut self, now: u64) -> bool {
        let count = self.plays.len();
        self.plays
            .retain(|p| p.qualified_at > now.saturating_sub(7 * DAY));
        self.plays.len() != count
    }

    pub fn mark_shared(&mut self, recap: &Recap) {
        if recap.through > self.shared_through {
            self.shared_through = recap.through;
            self.shared_in_second = Some(recap.in_second);
        } else if recap.through == self.shared_through
            && let Some(count) = &mut self.shared_in_second
        {
            *count = (*count).max(recap.in_second);
        }
    }

    /// Zero hours means since the last confirmed share, within retention.
    pub fn recap(&self, now: u64, hours: u64) -> Option<Recap> {
        let window = if hours == 0 { 168 } else { hours.min(168) };
        let cutoff = now.saturating_sub(window * 3600);
        let mut shared_left = self.shared_in_second.unwrap_or(usize::MAX);
        let mut in_second = 0;
        let mut plays = 0;
        let mut seconds = 0;
        let mut ranks = HashMap::new();
        for play in self
            .plays
            .iter()
            .filter(|p| p.qualified_at > cutoff && p.qualified_at <= now)
        {
            // Plays are appended in qualification order. A later poll may
            // append to the same second after the snapshot was generated.
            if play.qualified_at == now {
                in_second += 1;
            }
            if hours == 0 {
                if play.qualified_at < self.shared_through {
                    continue;
                }
                if play.qualified_at == self.shared_through && shared_left > 0 {
                    shared_left -= 1;
                    continue;
                }
            }
            let artist = &play.track.artist;
            let entry = ranks
                .entry(artist.to_lowercase())
                .or_insert((0usize, plays, artist));
            entry.0 += 1;
            plays += 1;
            seconds += play.seconds;
        }
        // Break ties by first listen. Keep the original spelling in the caption.
        let (_, _, top) = ranks
            .values()
            .min_by_key(|(count, first, _)| (usize::MAX - count, *first))?;
        let period = match hours {
            0 if self.shared_through == 0 => "Listening recap".to_owned(),
            0 if self.shared_through < cutoff => "Last 7 days".to_owned(),
            0 => "Since my last share".to_owned(),
            1 => "Last hour".to_owned(),
            h if h % 24 == 0 && h > 24 => format!("Last {} days", h / 24),
            h => format!("Last {h} hours"),
        };
        let duration = match seconds {
            s if s < 60 => format!("{s}s"),
            s if s < 3600 => format!("{}m", s / 60),
            s => format!("{}h {}m", s / 3600, s / 60 % 60),
        };
        let artists = ranks.len();
        let plural = |n| if n == 1 { "" } else { "s" };
        let mut caption = format!(
            "{period} · {duration}\n{plays} play{} by {artists} artist{}",
            plural(plays),
            plural(artists)
        );
        // Don't turn untrusted player metadata into clickable mentions or links.
        if top.chars().count() <= 70 && !top.contains(['@', '＠', '#', '＃', '$', '.', ':', '/'])
        {
            caption.push_str(&format!("\nTop artist — {top}"));
        }
        Some(Recap {
            period,
            plays,
            artists,
            duration,
            top: (*top).clone(),
            caption,
            through: now,
            in_second,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn track(name: &str) -> Sample {
        Sample {
            track: Track {
                player: "Spotify".into(),
                title: "Song".into(),
                artist: name.into(),
            },
            playing: true,
            duration: Some(60),
            position: None,
        }
    }

    #[test]
    fn no_credit_across_pauses_sleep_or_source_changes() {
        let (mut m, mut h) = (Monitor::default(), History::default());
        let mut song = track("First");
        for t in [1, 11, 21, 100, 110] {
            assert!(!m.observe(t, Some(song.clone()), &mut h));
        }
        song.playing = false;
        m.observe(120, Some(song.clone()), &mut h);
        song.playing = true;
        m.observe(130, Some(song.clone()), &mut h);
        song.track.player = "Other".into();
        for t in [140, 150, 160, 170, 180] {
            m.observe(t, Some(song.clone()), &mut h);
        }
        assert_eq!(h.plays.len(), 1);
        assert_eq!(h.plays[0].seconds, 40);
        assert_eq!(h.plays[0].track.player, "Other");
    }

    #[test]
    fn failed_poll_keeps_the_play_without_crediting_the_gap() {
        let (mut m, mut h) = (Monitor::default(), History::default());
        for t in [0, 10, 20, 30] {
            m.observe(t, Some(track("First")), &mut h);
        }
        m.interrupted();
        for t in [40, 50, 60, 70] {
            m.observe(t, Some(track("First")), &mut h);
        }
        assert_eq!(h.plays.len(), 1);
        assert_eq!(h.plays[0].seconds, 60);
        m.observe(75, None, &mut h);
        assert!(m.current().is_none());
    }

    #[test]
    fn same_second_qualifications_survive_share_and_reload() {
        let mut h = History::default();
        let add = |h: &mut History, name| {
            h.credit(&track(name), 30, &mut Monitor::default(), 30);
        };
        add(&mut h, "First");
        let draft = h.recap(30, 0).unwrap();
        add(&mut h, "Second");
        h.mark_shared(&draft);
        let mut h: History = serde_json::from_str(&serde_json::to_string(&h).unwrap()).unwrap();
        let next = h.recap(30, 0).unwrap();
        assert_eq!(next.plays, 1);
        assert_eq!(next.top, "Second");
        h.mark_shared(&next);
        h.mark_shared(&draft);
        assert!(h.recap(31, 0).is_none());
        assert_eq!(h.recap(31, 24).unwrap().plays, 2);
    }

    #[test]
    fn delayed_poll_keeps_a_qualified_play_without_recrediting_the_gap() {
        let (mut m, mut h) = (Monitor::default(), History::default());
        let mut song = track("First");
        song.duration = Some(3600);
        for t in [0, 10, 20, 30] {
            m.observe(t, Some(song.clone()), &mut h);
        }
        let recap = h.recap(30, 0).unwrap();
        h.mark_shared(&recap);
        for t in [300, 310, 320, 330] {
            song.position = Some(t);
            m.observe(t, Some(song.clone()), &mut h);
        }
        assert_eq!(h.plays.len(), 1);
        assert_eq!(h.plays[0].seconds, 60);
        assert!(h.recap(330, 0).is_none());
        for t in [600, 610, 620, 630] {
            song.position = Some(t - 600);
            m.observe(t, Some(song.clone()), &mut h);
        }
        assert_eq!(h.plays.len(), 2);
        assert_eq!(h.recap(630, 0).unwrap().plays, 1);
    }

    #[test]
    fn half_length_repeats_and_snapshot_boundary() {
        let (mut m, mut h) = (Monitor::default(), History::default());
        let mut song = track("Prince");
        song.duration = Some(20);
        for t in [1, 11, 16, 21, 31] {
            song.position = Some((t - 1) % 20);
            m.observe(t, Some(song.clone()), &mut h);
        }
        let draft = h.recap(16, 0).unwrap();
        assert_eq!(draft.plays, 1);
        assert_eq!(h.recap(31, 0).unwrap().plays, 2);
        h.mark_shared(&draft);
        assert_eq!(h.recap(31, 0).unwrap().plays, 1);
        assert_eq!(h.recap(31, 1).unwrap().plays, 2);
        h.mark_shared(&h.recap(31, 0).unwrap());
        h.mark_shared(&draft);
        assert!(h.recap(31, 0).is_none());
    }

    #[test]
    fn credits_a_verified_transition_once_and_retains_seven_days() {
        let (mut m, mut h) = (Monitor::default(), History::default());
        let mut previous = track("First");
        for t in [1, 11, 21, 29] {
            previous.position = Some(29 + t);
            m.observe(t, Some(previous.clone()), &mut h);
        }
        let mut next = track("Next");
        next.position = Some(3);
        next.duration = Some(10);
        m.observe(34, Some(next.clone()), &mut h);
        next.position = Some(5);
        m.observe(36, Some(next), &mut h);
        let r = h.recap(36, 0).unwrap();
        assert_eq!(r.plays, 2);
        assert_eq!(r.duration, "35s");
        assert_eq!(h.recap(7 * DAY + 34, 0).unwrap().plays, 1);
        assert!(h.recap(7 * DAY + 36, 0).is_none());
    }

    #[test]
    fn ranking_retention_and_untrusted_metadata() {
        let mut h = History::default();
        for (qualified_at, artist) in [(1, "A"), (2, "@example"), (3, "@Example"), (4000, "A")] {
            h.plays.push(Play {
                track: track(artist).track,
                qualified_at,
                seconds: 100,
            });
        }
        let r = h.recap(5, 1).unwrap();
        assert_eq!(r.top, "@example");
        assert_eq!(r.artists, 2);
        assert!(!r.caption.contains('@'));
        assert_eq!(h.recap(4000, 1).unwrap().plays, 1);
        assert_eq!(h.recap(4000, 2).unwrap().top, "A");
        assert!(h.prune(7 * DAY + 3));
        assert_eq!(h.plays.len(), 1);
    }
}
