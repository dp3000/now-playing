// Exercise the same timed samples as tests/PortableChecks.swift.
use crate::history::{History, Monitor, Sample, Track};
use serde::Deserialize;

#[derive(Deserialize)]
struct Observation {
    at: u64,
    source: String,
    title: String,
    artist: String,
    duration: u64,
    position: u64,
    playing: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Expected {
    plays: usize,
    artists: usize,
    remaining: usize,
    top: String,
    duration: String,
    shared_through: u64,
}

#[derive(Deserialize)]
struct Fixture {
    samples: Vec<Observation>,
    expected: Expected,
}

#[test]
fn portable_listening_fixture() {
    let fixture: Fixture = serde_json::from_str(include_str!("../../tests/listens.json")).unwrap();
    let expected = fixture.expected;
    let mut history = History::default();
    let mut monitor = Monitor::default();
    let end = fixture.samples.last().unwrap().at;
    for sample in fixture.samples {
        let value = Sample {
            track: Track {
                player: sample.source,
                title: sample.title,
                artist: sample.artist,
            },
            duration: Some(sample.duration),
            position: Some(sample.position),
            playing: sample.playing,
        };
        monitor.observe(sample.at, Some(value), &mut history);
    }
    let recap = history.recap(end, 0).unwrap();
    assert_eq!(recap.plays, expected.plays);
    assert_eq!(recap.artists, expected.artists);
    assert_eq!(recap.duration, expected.duration);
    assert_eq!(recap.top, expected.top);
    assert!(recap.caption.starts_with(&recap.period));
    history.mark_shared(&history.recap(expected.shared_through, 0).unwrap());
    assert_eq!(history.recap(end, 0).unwrap().plays, expected.remaining);
}
