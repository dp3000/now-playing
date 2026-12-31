#![cfg_attr(windows, windows_subsystem = "windows")]

mod card;
#[cfg(test)]
mod conformance;
mod history;
mod source;
mod store;

use eframe::egui::{self, Color32, RichText};
use history::{History, Monitor, Recap, Sample};
use source::Source;
use std::{
    io,
    sync::mpsc,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use store::Store;

const PLUM: Color32 = Color32::from_rgb(69, 28, 65);
const DESTINATIONS: &[(&str, &str)] = &[
    ("X", "https://x.com/compose/post"),
    ("Facebook", "https://www.facebook.com/"),
    ("Instagram", "https://www.instagram.com/"),
    ("TikTok", "https://www.tiktok.com/"),
];

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

struct Draft {
    recap: Recap,
    card: image::RgbImage,
    texture: egui::TextureHandle,
}

impl Draft {
    fn copy_caption(&self, ctx: &egui::Context) {
        ctx.copy_text(self.recap.caption.clone());
    }

    fn new(ctx: &egui::Context, recap: Recap) -> Self {
        let card = card::render(&recap);
        let preview = image::imageops::thumbnail(&card, 420, 420);
        let image = egui::ColorImage::from_rgb([420, 420], &preview);
        let texture = ctx.load_texture("Recap", image, egui::TextureOptions::LINEAR);
        Self {
            recap,
            card,
            texture,
        }
    }

    fn export(&self) -> io::Result<String> {
        let dir = dirs::download_dir()
            .or_else(dirs::picture_dir)
            .ok_or_else(|| io::Error::other("No Downloads folder"))?;
        let mut file = tempfile::Builder::new()
            .prefix("Now-Playing-")
            .suffix(".png")
            .tempfile_in(dir)?;
        self.card
            .write_to(&mut file, image::ImageFormat::Png)
            .map_err(io::Error::other)?;
        let (_, path) = file.keep()?;
        Ok(format!("Saved {}", path.display()))
    }
}

#[derive(Clone, Copy)]
enum StorageError {
    Startup(&'static str),
    Save,
}

struct App {
    store: io::Result<Store>,
    history: History,
    monitor: Monitor,
    source: Source,
    tracking: bool,
    pending: Option<mpsc::Receiver<Result<Option<Sample>, ()>>>,
    next_poll: Instant,
    next_prune: Instant,
    hours: u64,
    draft: Option<Draft>,
    destination: usize,
    notice: String,
    storage_error: Option<StorageError>,
    player_error: bool,
    confirm_clear: bool,
}

impl App {
    fn new(store: io::Result<Store>) -> Self {
        let loaded = store.as_ref().ok().map(Store::load);
        let storage_error = match &loaded {
            None => Some(StorageError::Startup(
                "Can't access local history. Close any other Now Playing window and reopen.",
            )),
            Some(Err(_)) => Some(StorageError::Startup(
                "Can't read local history. Clear it to start again.",
            )),
            _ => None,
        };
        Self {
            store,
            history: loaded.and_then(Result::ok).unwrap_or_default(),
            monitor: Monitor::default(),
            source: Source::default(),
            tracking: false,
            pending: None,
            next_poll: Instant::now(),
            next_prune: Instant::now(),
            hours: 0,
            draft: None,
            destination: 0,
            notice: String::new(),
            storage_error,
            player_error: false,
            confirm_clear: false,
        }
    }

    fn reset_monitor(&mut self) {
        // Invalidate in-flight responses on source change, clear and opt-out.
        self.pending = None;
        self.monitor = Monitor::default();
        self.player_error = false;
        self.next_poll = Instant::now();
    }

    fn persist(&mut self) {
        if let Ok(store) = &self.store {
            if store.save(&self.history).is_err() {
                self.storage_error = Some(StorageError::Save);
                self.tracking = false;
                self.reset_monitor();
            } else {
                self.storage_error = None;
            }
        }
    }

    fn tick(&mut self, ctx: &egui::Context) {
        if Instant::now() >= self.next_prune {
            if self.history.prune(now()) {
                // The editable draft is a snapshot independent of retained plays.
                self.persist();
            }
            self.next_prune = Instant::now() + Duration::from_secs(60);
        }
        if !self.tracking {
            ctx.request_repaint_after(self.next_prune.saturating_duration_since(Instant::now()));
            return;
        }
        if let Some(rx) = &self.pending {
            let received = match rx.try_recv() {
                Err(mpsc::TryRecvError::Empty) => return,
                Err(mpsc::TryRecvError::Disconnected) => Err(()),
                Ok(value) => value,
            };
            self.pending = None;
            self.player_error = received.is_err();
            match received {
                Err(()) => self.monitor.interrupted(),
                Ok(sample) => {
                    if self.monitor.observe(now(), sample, &mut self.history) {
                        self.persist();
                    }
                }
            }
            self.next_poll = Instant::now() + Duration::from_secs(5);
        }
        if self.tracking && Instant::now() >= self.next_poll {
            let (tx, rx) = mpsc::channel();
            self.pending = Some(rx);
            let source = self.source;
            let ctx = ctx.clone();
            std::thread::spawn(move || {
                let result = source::poll(source).map_err(|_| ());
                if tx.send(result).is_ok() {
                    ctx.request_repaint();
                }
            });
        } else {
            ctx.request_repaint_after(self.next_poll.saturating_duration_since(Instant::now()));
        }
    }

    fn players(&mut self, ui: &mut egui::Ui) {
        ui.heading("Listen");
        let old = self.source;
        ui.horizontal_wrapped(|ui| {
            for &s in Source::ALL {
                ui.selectable_value(&mut self.source, s, s.label());
            }
        });
        if self.source != old {
            self.tracking = false;
            self.reset_monitor();
        }
        if self.source == Source::Any {
            ui.label("Includes browser and video titles. One active session counts at a time.");
        }
        ui.add_enabled_ui(self.storage_error.is_none(), |ui| {
            if ui
                .checkbox(&mut self.tracking, "Track listens while this app is open")
                .changed()
            {
                self.reset_monitor();
                ui.ctx().request_repaint();
            }
        });
        if let Some(error) = self.storage_error {
            match error {
                StorageError::Startup(message) => {
                    ui.colored_label(Color32::DARK_RED, message);
                }
                StorageError::Save => {
                    ui.colored_label(
                        Color32::DARK_RED,
                        "Couldn't save local history. Tracking stopped. Check disk access.",
                    );
                    if ui.button("Retry save").clicked() {
                        self.persist();
                    }
                }
            }
        } else if self.player_error {
            ui.label("Can't read the player. Check media permissions. Retrying…");
        } else if let Some(s) = self.monitor.current() {
            ui.strong(format!("{}  ·  {}", s.track.title, s.track.artist));
            ui.weak(format!(
                "{}  /  {}",
                if s.playing { "Playing" } else { "Paused" },
                s.track.player
            ));
        } else if self.tracking {
            ui.label("Waiting for playback…");
        }
        ui.weak(
            "Stored on this device for 7 days. A play counts after 30 seconds or half the track.",
        );
    }

    fn recap(&mut self, ui: &mut egui::Ui) {
        ui.heading("Create a recap");
        let old = self.hours;
        ui.horizontal_wrapped(|ui| {
            for (h, label) in [(0, "Since last share"), (24, "24 hours"), (168, "7 days")] {
                ui.selectable_value(&mut self.hours, h, label);
            }
            if ui
                .selectable_label(![0, 24, 168].contains(&self.hours), "Custom")
                .clicked()
            {
                self.hours = 6;
            }
        });
        if self.hours != 0 {
            ui.add(egui::Slider::new(&mut self.hours, 1..=168).suffix(" hours"));
        }
        if old != self.hours {
            self.draft = None;
            self.notice.clear();
        }
        let label = if self.draft.is_some() {
            "Regenerate recap"
        } else {
            "Generate recap"
        };
        if ui
            .add(egui::Button::new(RichText::new(label).color(Color32::WHITE)).fill(PLUM))
            .clicked()
        {
            if self.history.prune(now()) {
                self.persist();
            }
            self.draft = self
                .history
                .recap(now(), self.hours)
                .map(|r| Draft::new(ui.ctx(), r));
            self.notice = if self.draft.is_some() {
                String::new()
            } else {
                "No qualifying listens in this period yet.".into()
            };
        }
        if let Some(draft) = &mut self.draft {
            ui.horizontal_wrapped(|ui| {
                ui.image((draft.texture.id(), egui::vec2(180., 180.)));
                ui.vertical(|ui| {
                    ui.strong("Caption");
                    ui.add(
                        egui::TextEdit::multiline(&mut draft.recap.caption)
                            .desired_width((ui.available_width() - 5.).max(175.))
                            .desired_rows(5),
                    );
                    ui.horizontal_wrapped(|ui| {
                        if ui.button("Copy text").clicked() {
                            draft.copy_caption(ui.ctx());
                        }
                        if ui.button("Save PNG").clicked() {
                            self.notice = draft
                                .export()
                                .unwrap_or_else(|_| "Can't write to Downloads.".into());
                        }
                    });
                });
            });
            ui.horizontal_wrapped(|ui| {
                for (i, (name, _)) in DESTINATIONS.iter().enumerate() {
                    ui.selectable_value(&mut self.destination, i, *name);
                }
            });
            let (name, url) = DESTINATIONS[self.destination];
            let hint = if name == "TikTok" {
                "Use Photo mode on your phone for the PNG. Paste your caption and review before posting."
            } else {
                "Paste your caption, attach the saved PNG and review before posting."
            };
            ui.weak(hint);
            let mut marked = false;
            ui.horizontal_wrapped(|ui| {
                if ui.button(format!("Copy text & open {name}")).clicked() {
                    draft.copy_caption(ui.ctx());
                    self.notice = if webbrowser::open(url).is_err() {
                        "Can't open the browser. Paste your caption manually.".into()
                    } else {
                        "Mark as shared only after publishing.".into()
                    };
                }
                marked = ui.button("Mark as shared").clicked();
            });
            if marked {
                self.history.mark_shared(&draft.recap);
                self.persist();
                self.draft = None;
                self.notice = if self.storage_error.is_none() {
                    "Share recorded through this snapshot.".into()
                } else {
                    String::new()
                };
            }
        }
        if !self.notice.is_empty() {
            ui.label(&self.notice);
        }
    }

    fn clear_history(&mut self) {
        self.tracking = false;
        self.reset_monitor();
        self.history = History::default();
        self.draft = None;
        self.notice.clear();
        self.confirm_clear = false;
        self.persist();
    }

    fn privacy(&mut self, ui: &mut egui::Ui) {
        if self.confirm_clear {
            ui.label(
                "Stop tracking and delete all saved listens and drafts? Exports stay in Downloads.",
            );
            ui.horizontal(|ui| {
                if ui.button("Cancel").clicked() {
                    self.confirm_clear = false;
                }
                if ui.button("Delete history").clicked() {
                    self.clear_history();
                }
            });
        } else if ui
            .add_enabled(
                self.store.is_ok(),
                egui::Button::new("Clear local history…"),
            )
            .clicked()
        {
            self.confirm_clear = true;
        }
    }

    fn controls(&mut self, ui: &mut egui::Ui) {
        if ui.input(|input| input.modifiers.ctrl && input.key_pressed(egui::Key::Q)) {
            ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
            return;
        }
        let background = egui::Frame::new()
            .fill(Color32::from_rgb(253, 245, 243))
            .inner_margin(24);
        let section = egui::Frame::new()
            .fill(Color32::WHITE)
            .corner_radius(14)
            .inner_margin(18);
        egui::CentralPanel::default()
            .frame(background)
            .show(ui, |ui| {
                egui::ScrollArea::vertical().show(ui, |ui| {
                    ui.spacing_mut().item_spacing = egui::vec2(9., 10.);
                    ui.label(RichText::new("Now Playing").size(32.).strong().color(PLUM));
                    section.show(ui, |ui| {
                        ui.set_width(ui.available_width());
                        self.players(ui);
                    });
                    section.show(ui, |ui| {
                        ui.set_width(ui.available_width());
                        self.recap(ui);
                    });
                    self.privacy(ui);
                });
            });
    }
}

impl eframe::App for App {
    fn logic(&mut self, ctx: &egui::Context, _: &mut eframe::Frame) {
        self.tick(ctx)
    }
    fn ui(&mut self, ui: &mut egui::Ui, _: &mut eframe::Frame) {
        self.controls(ui)
    }
}

fn main() -> eframe::Result {
    let icon = image::load_from_memory(include_bytes!("../../assets/Sorbet.png"))
        .unwrap()
        .thumbnail(128, 128)
        .to_rgba8();
    let viewport = egui::ViewportBuilder::default()
        .with_inner_size([600., 830.])
        .with_min_inner_size([500., 420.])
        .with_icon(egui::IconData {
            width: icon.width(),
            height: icon.height(),
            rgba: icon.into_raw(),
        });
    eframe::run_native(
        "Now Playing",
        eframe::NativeOptions {
            viewport,
            ..Default::default()
        },
        Box::new(|cc| {
            cc.egui_ctx.set_theme(egui::Theme::Light);
            cc.egui_ctx.global_style_mut(|s| {
                s.spacing.button_padding = egui::vec2(12., 7.);
                s.visuals.selection.bg_fill = Color32::from_rgb(255, 196, 187);
            });
            let store = dirs::data_local_dir()
                .ok_or_else(|| io::Error::other("No local data folder"))
                .and_then(|root| Store::open(root.join("io.github.dp3000.nowplaying")));
            Ok(Box::new(App::new(store)))
        }),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture(ctx: &egui::Context) -> (tempfile::TempDir, App) {
        let dir = tempfile::tempdir().unwrap();
        let mut app = App::new(Store::open(dir.path().to_owned()));
        let mut history = Monitor::default();
        for t in [1, 11, 21, 31] {
            history.observe(
                t,
                Some(Sample {
                    track: history::Track {
                        title: "Song".into(),
                        artist: "Artist".into(),
                        player: "Spotify".into(),
                    },
                    duration: None,
                    position: None,
                    playing: true,
                }),
                &mut app.history,
            );
        }
        app.draft = Some(Draft::new(ctx, app.history.recap(31, 0).unwrap()));
        (dir, app)
    }

    #[test]
    fn retry_saves_in_memory_history_and_pruning_keeps_draft_edits() {
        let ctx = egui::Context::default();
        let (dir, mut app) = fixture(&ctx);
        let path = dir.path().join("history.json");
        std::fs::create_dir(&path).unwrap();
        app.tracking = true;
        app.persist();
        assert!(matches!(app.storage_error, Some(StorageError::Save)));
        assert!(!app.tracking);
        std::fs::remove_dir(&path).unwrap();
        app.persist();
        assert!(app.storage_error.is_none());
        let saved = app.store.as_ref().unwrap().load().unwrap();
        assert_eq!(saved.recap(31, 0).unwrap().plays, 1);

        app.draft.as_mut().unwrap().recap.caption = "Edited".into();
        app.tick(&ctx);
        assert!(app.history.recap(31, 0).is_none());
        assert_eq!(app.draft.unwrap().recap.caption, "Edited");
    }

    #[test]
    fn preview_renders_across_display_scales_without_monitoring() {
        let ctx = egui::Context::default();
        let (_dir, mut app) = fixture(&ctx);
        for (width, height, scale) in [(600., 830., 1.), (500., 420., 1.25), (600., 830., 2.)] {
            let mut input = egui::RawInput {
                screen_rect: Some(egui::Rect::from_min_size(
                    egui::Pos2::ZERO,
                    egui::vec2(width, height),
                )),
                ..Default::default()
            };
            let viewport = input.viewports.get_mut(&egui::ViewportId::ROOT).unwrap();
            viewport.native_pixels_per_point = Some(scale);
            let mut output = ctx.run_ui(input, |ui| app.controls(ui));
            output.textures_delta.clear();
            assert_eq!(output.pixels_per_point, scale);
            let primitives = ctx.tessellate(output.shapes, output.pixels_per_point);
            assert!(!primitives.is_empty());
            if height >= 830. {
                let texture = app.draft.as_ref().unwrap().texture.id();
                assert!(primitives.iter().any(|p| {
                    matches!(&p.primitive, egui::epaint::Primitive::Mesh(m) if m.texture_id == texture)
                }));
            }
        }
        assert_eq!(app.draft.as_ref().unwrap().card.dimensions(), (1080, 1080));
        assert!(!app.tracking && app.pending.is_none());

        app.tracking = true;
        let (tx, rx) = mpsc::channel();
        app.pending = Some(rx);
        app.clear_history();
        assert!(tx.send(Ok(None)).is_err());
        assert!(app.draft.is_none() && !app.tracking);
        let reloaded = app.store.unwrap().load().unwrap();
        assert!(reloaded.recap(31, 0).is_none());
    }

    #[test]
    #[ignore = "Touches the OS clipboard on a disposable hosted runner only"]
    fn clipboard_fixture() {
        assert_hosted_runner();
        let mut clipboard = arboard::Clipboard::new().unwrap();
        const EXPECTED: &str = "NOW_PLAYING_TEST_CAPTION";
        if let Ok(expected) = std::env::var(EXPECTED) {
            let received = clipboard.get_text().unwrap().replace("\r\n", "\n");
            assert_eq!(received, expected);
            return;
        }

        let ctx = egui::Context::default();
        let (_dir, mut app) = fixture(&ctx);
        let draft = app.draft.as_mut().unwrap();
        draft.recap.caption.push_str("\nEdited — café");
        let mut output = ctx.run_ui(Default::default(), |ui| draft.copy_caption(ui.ctx()));
        output.textures_delta.clear();
        let caption = output
            .platform_output
            .commands
            .into_iter()
            .find_map(|command| match command {
                egui::OutputCommand::CopyText(caption) => Some(caption),
                _ => None,
            })
            .unwrap();
        assert_eq!(
            caption,
            "Listening recap · 30s\n1 play by 1 artist\nTop artist — Artist\nEdited — café"
        );
        // Keep the X11 owner alive and read in a separate process on both OSes.
        clipboard.set_text(caption.clone()).unwrap();
        #[cfg(windows)]
        drop(clipboard);
        let result = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--ignored", "--exact", "tests::clipboard_fixture"])
            .env(EXPECTED, caption)
            .status()
            .unwrap();
        assert!(result.success());
    }
}

#[cfg(test)]
fn assert_hosted_runner() {
    assert_eq!(std::env::var("GITHUB_ACTIONS").as_deref(), Ok("true"));
    assert_eq!(
        std::env::var("RUNNER_ENVIRONMENT").as_deref(),
        Ok("github-hosted")
    );
}
