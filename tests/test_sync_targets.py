import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import now_playing as app


class TestSyncTargets(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        self.track = {"label": "Song — Artist"}
        self.current = Mock(return_value=self.track)
        self.github = Mock(spec=app.GitHub, name="github")
        self.github.name, self.github.max_len = "github", 80
        self.github.snapshot.return_value = {"text": "", "emoji": "", "expires": 0}
        self.photo = Mock(spec=app.SlackPhoto)
        self.photo.sync_track.return_value = {"note": "showing", "showing": True}
        self.x = Mock(spec=app.XProfile)
        self.x.sync_track.return_value = {"note": "waiting for playback"}
        outputs = {"github": self.github, "slack-photo": self.photo, "x-tab": self.x,
                   "slack": Mock(spec=app.Slack), "slack-tab": Mock(spec=app.SlackTab)}
        mock = patch.multiple(app, SUPPORT_DIR=folder.name, CONFIG_FILE=str(root / "config.json"),
                              STATE_FILE=str(root / "state.json"), OUTPUTS=outputs, X_PROFILE=self.x,
                              current_track=self.current, notify=Mock(), log=Mock())
        mock.start()
        self.addCleanup(mock.stop)
        self.config = {"outputs": ["github", "slack-photo", "x-tab"], "lyrics": True}
        self.states = {"github": {"note": "idle"},
                       "slack-photo": {"showing": True, "paused_since": 123, "idle_hash": "backup"},
                       "x-tab": {"candidate": "track", "since": 123}}
        app.write_json(app.CONFIG_FILE, self.config)
        app.write_json(app.STATE_FILE, {"outputs": self.states})

    def command(self, *args):
        with patch.object(sys, "argv", ["now_playing.py", *args]), patch("builtins.print"):
            app.main()

    def states_on_disk(self):
        return app.read_json(app.STATE_FILE, {})["outputs"]

    def test_sync_only_text_preserves_other_outputs(self):
        self.command("sync", "github")
        self.github.put.assert_called_once()
        self.photo.sync_track.assert_not_called()
        self.x.sync_track.assert_not_called()
        states = self.states_on_disk()
        self.assertEqual(states.pop("github")["text"], self.track["label"])
        self.assertEqual(states, {k: self.states[k] for k in ("x-tab", "slack-photo")})
        self.assertEqual(app.read_json(app.CONFIG_FILE, {}), self.config)

    def test_sync_only_profile_passes_prior_state_and_normal_timing(self):
        self.command("sync", "x-tab")
        self.x.sync_track.assert_called_once()
        self.assertEqual(self.x.sync_track.call_args.args[:2], (self.track, self.states["x-tab"]))
        self.assertNotIn("immediate", self.x.sync_track.call_args.kwargs)
        self.github.snapshot.assert_not_called()
        self.photo.sync_track.assert_not_called()

    def test_blocked_x_sync_fails_only_when_targeted(self):
        editor = Mock()
        profile = app.XProfile(app.SUPPORT_DIR, Mock(), self.current, editor)
        app.OUTPUTS["x-tab"] = profile
        app.write_json(app.CONFIG_FILE, {"outputs": ["x-tab"]})
        for gate, reason in [({"pending": {"track": "previous"}}, "last save"),
                             ({"retry": 9999999900, "note": "paused — offline"}, "offline")]:
            with self.subTest(gate=gate):
                app.write_json(app.STATE_FILE, {"outputs": self.states})
                cfg = {"active": True, **gate}
                profile.persist(cfg)
                with self.assertRaisesRegex(SystemExit, reason):
                    self.command("sync", "x-tab")
                states = self.states_on_disk()
                self.assertIn(reason, states["x-tab"]["note"])
                self.assertNotIn("blocked", states["x-tab"])
                self.assertEqual(states["slack-photo"], self.states["slack-photo"])
                self.command()  # The periodic job should only record the same note.
                self.assertEqual(self.states_on_disk()["x-tab"], states["x-tab"])
                self.assertEqual(profile.settings(), cfg)
                editor.assert_not_called()

    def test_preview_preserves_both_images_of_an_unconfirmed_save(self):
        profile = app.XProfile(app.SUPPORT_DIR, lambda track: b"cover", self.current)
        profile.persist({"pending": {"track": "unconfirmed"}})
        current = profile.home / "Current"
        current.mkdir()
        names = ("Avatar.jpg", "Header.jpg")
        for name in names:
            (current / name).write_bytes(b"pending")

        def render(argv, **kwargs):
            for name in names:
                (Path(argv[2]) / name).write_bytes(b"preview")

        self.track.update(title="Song", artist="Artist")
        with patch.object(app, "X_PROFILE", profile), patch("x_profile.subprocess.run", side_effect=render), \
                patch("builtins.print") as output:
            app.run_command(["x-preview"])
        output.assert_called_once_with(profile.home / "Preview")
        for name in names:
            self.assertEqual((current / name).read_bytes(), b"pending")
            self.assertEqual((profile.home / "Preview" / name).read_bytes(), b"preview")
        self.assertEqual(profile.settings()["pending"]["track"], "unconfirmed")

    def test_invalid_or_disabled_target_never_falls_back_to_sync_all(self):
        for args in [("sync", "slack"), ("sync", "unknown"), ("sync", "github", "x-tab")]:
            with self.subTest(args=args), self.assertRaises(SystemExit):
                self.command(*args)
        self.current.assert_not_called()
        self.assertEqual(self.states_on_disk(), self.states)

    def test_target_error_reaches_menu_and_preserves_recovery_data(self):
        self.photo.sync_track.side_effect = app.AuthError("sign in again")
        with self.assertRaisesRegex(SystemExit, "sign in again"):
            self.command("sync", "slack-photo")
        states = self.states_on_disk()
        self.assertIn("sign in again", states["slack-photo"]["note"])
        self.assertEqual(states["slack-photo"]["idle_hash"], "backup")
        self.assertEqual(states["x-tab"], self.states["x-tab"])
        app.notify.assert_not_called()

    def test_background_sync_still_updates_all_enabled_outputs(self):
        self.command()
        self.github.put.assert_called_once()
        self.photo.sync_track.assert_called_once()
        self.x.sync_track.assert_called_once()
        app.OUTPUTS["slack"].snapshot.assert_not_called()

    def test_enable_sync_and_disable_only_affect_selected_target(self):
        app.write_json(app.CONFIG_FILE, {"outputs": ["github", "x-tab"], "lyrics": True})
        self.command("enable", "slack-photo", "--sync")
        self.photo.sync_track.assert_called_once()
        self.assertIn("slack-photo", app.enabled_outputs())
        self.command("disable", "slack-photo")
        self.assertIsNone(self.photo.sync_track.call_args.args[0])
        self.assertTrue(self.photo.sync_track.call_args.kwargs["immediate"])
        self.assertNotIn("slack-photo", self.states_on_disk())
        self.assertEqual(app.read_json(app.CONFIG_FILE, {}), {"outputs": ["github", "x-tab"], "lyrics": True})
        self.github.snapshot.assert_not_called()
        self.x.sync_track.assert_not_called()

    def test_cannot_enable_two_slack_status_writers(self):
        self.command("enable", "slack-tab")
        with self.assertRaisesRegex(SystemExit, "other Slack status"):
            self.command("enable", "slack", "--sync")
        self.assertIn("slack-tab", app.enabled_outputs())
        self.assertNotIn("slack", app.enabled_outputs())
        self.current.assert_not_called()

    def test_failed_x_restore_keeps_target_and_state_for_retry(self):
        self.x.restore.side_effect = RuntimeError("offline")
        with self.assertRaisesRegex(RuntimeError, "offline"):
            self.command("disable", "x-tab")
        self.assertEqual(self.states_on_disk(), self.states)
        self.assertEqual(app.read_json(app.CONFIG_FILE, {}), self.config)
