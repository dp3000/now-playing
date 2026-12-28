import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock

from x_profile import XProfile

SONG = dict(player="Music", title="One", artist="Artist", album="Record")
NEXT = dict(SONG, title="Two")
COVER = {"avatar": b"album", "header": b"one"}
ORIGINAL = {"avatar": b"\xff\xd8\xffportrait", "header": b"\xff\xd8\xffbanner"}


class TestProfile(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        self.original_ids = {"avatar": "11", "header": "22/33"}
        self.images = dict(self.original_ids)
        self.editor = Mock()
        self.editor.call.side_effect = lambda action: {"images": dict(self.images)}
        self.editor.save.side_effect = self.save
        self.current = Mock(return_value=SONG)
        self.x = XProfile(root, None, self.current, lambda handle: self.editor)
        for k, data in ORIGINAL.items():
            (root/k).write_bytes(data)
        self.x.pair("test_user", root/"avatar", root/"header")
        self.x.render = Mock(return_value=COVER)
        self.state = {}

    def save(self, fields):
        for field in fields:
            self.images[field] += "1"
        return dict(self.images)

    def sync(self, t, at):
        self.current.return_value = t
        self.state = self.x.sync_track(t, self.state, at)
        return self.state

    def play(self):
        self.sync(SONG, 100)
        self.editor.save.assert_not_called()
        self.assertTrue(self.sync(SONG, 120)["showing"])
        self.editor.stage.assert_called_once_with(self.original_ids, COVER)

    def test_debounce_and_same_album(self):
        self.play()
        self.sync(SONG, 145)
        self.sync(NEXT, 150)
        self.sync(NEXT, 170)
        self.editor.save.assert_called_once()
        self.x.render.return_value = dict(COVER, header=b"two")
        self.sync(NEXT, 195)
        self.assertEqual(self.editor.stage.call_args.args[1], {"header": b"two"})

    def test_short_pause_and_restore_after_restart(self):
        self.play()
        self.sync(None, 165)
        self.sync(SONG, 170)
        self.editor.save.assert_called_once()
        self.state = {}
        self.sync(None, 215)
        self.sync(None, 235)
        self.assertEqual(self.editor.stage.call_args.args[1], ORIGINAL)
        self.assertFalse(self.x.settings()["active"])
        self.sync(None, 300)
        self.assertEqual(self.editor.save.call_count, 2)

    def test_restore_on_disable(self):
        self.play()
        self.x.restore()
        self.assertEqual(self.editor.stage.call_args.args[1], ORIGINAL)

    def test_disable_while_offline_only_retries_restoration(self):
        self.play()
        self.editor.call.side_effect = RuntimeError("offline")
        with self.assertRaisesRegex(RuntimeError, "offline"):
            self.x.restore()
        self.editor.call.side_effect = lambda _: {"images": dict(self.images)}
        self.sync(NEXT, 9999999900)
        self.sync(NEXT, 9999999925)
        self.assertEqual(self.editor.stage.call_args.args[1], ORIGINAL)
        self.assertFalse(self.sync(NEXT, 9999999960)["showing"])
        self.editor.save.assert_called_with(["avatar", "header"])
        self.assertEqual(self.editor.save.call_count, 2)

    def test_manual_change_pauses_instead_of_restoring(self):
        self.play()
        self.images["avatar"] = "999"
        with self.assertRaisesRegex(RuntimeError, "outside"):
            self.x.restore()
        self.editor.save.assert_called_once()
        self.assertTrue(self.x.settings()["active"])

    def test_uncertain_result_never_retried(self):
        self.editor.save.side_effect = RuntimeError("timeout")
        self.sync(SONG, 100)
        with self.assertRaisesRegex(RuntimeError, "timeout"):
            self.sync(SONG, 130)
        self.assertIn("paused", self.sync(SONG, 300)["note"])
        self.editor.stage.assert_called_once()
        with self.assertRaisesRegex(RuntimeError, "Image IDs"):
            self.x.resolve("applied")
        self.x.resolve("unchanged")
        self.assertNotIn("pending", self.x.settings())

    def test_recover_after_page_reload_without_second_save(self):
        def lost_response(fields):
            self.save(fields)
            raise RuntimeError("reload")
        self.editor.save.side_effect = lost_response
        self.sync(SONG, 100)
        with self.assertRaisesRegex(RuntimeError, "reload"):
            self.sync(SONG, 120)
        self.x.resolve("applied")
        self.sync(SONG, 400)
        self.editor.save.assert_called_once()
        self.assertTrue(self.x.settings()["active"])

    def test_no_cover_restores_instead_of_showing_wrong_album(self):
        self.play()
        self.x.render.return_value = None
        self.sync(NEXT, 210)
        self.sync(NEXT, 230)
        self.assertEqual(self.editor.stage.call_args.args[1], ORIGINAL)

    def test_missing_backup_never_updates(self):
        (self.x.home / "Originals/Avatar.jpg").write_bytes(b"broken")
        self.sync(SONG, 100)
        with self.assertRaisesRegex(RuntimeError, "backup"):
            self.sync(SONG, 120)
        self.editor.stage.assert_not_called()

    def test_skip_during_render(self):
        self.sync(SONG, 100)
        self.current.return_value = NEXT
        self.x.sync_track(SONG, self.state, 120)
        self.editor.stage.assert_not_called()
