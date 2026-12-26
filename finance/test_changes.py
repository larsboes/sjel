import tempfile
import unittest
from pathlib import Path

import changes


class ChangesTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.root = self.dir / "backups"
        self.old = self.dir / "2026.csv"
        self.old.write_text("one")
        self.new = self.dir / "filed.pdf"

    def change(self, text="two", new=True):
        with changes.recorded(
            "edit", "Test", [self.old, self.new], root=self.root
        ) as c:
            self.old.write_text(text)
            if new:
                self.new.write_text("pdf")
        return c["id"]

    def test_undo_restores_and_removes_new_files(self):
        change_id = self.change()
        self.assertTrue(changes.history(root=self.root)[0]["can_undo"])
        changes.undo(change_id, root=self.root)
        self.assertEqual(self.old.read_text(), "one")
        self.assertFalse(self.new.exists())
        self.assertTrue(changes.history(root=self.root)[0]["undone"])

    def test_undo_goes_back_one_change_at_a_time(self):
        first, second = self.change(), self.change("three")
        with self.assertRaisesRegex(ValueError, "newest"):
            changes.undo(first, root=self.root)
        changes.undo(second, root=self.root)
        self.assertEqual(self.old.read_text(), "two")
        changes.undo(first, root=self.root)
        self.assertEqual(self.old.read_text(), "one")

    def test_undo_refuses_a_later_edit(self):
        change_id = self.change()
        self.old.write_text("by hand")
        with self.assertRaisesRegex(ValueError, "changed since"):
            changes.undo(change_id, root=self.root)
        self.assertEqual(self.old.read_text(), "by hand")
        self.assertTrue(self.new.exists())

    def test_failure_puts_everything_back(self):
        with self.assertRaisesRegex(RuntimeError, "stop"):
            with changes.recorded("edit", "Test", [self.old, self.new], root=self.root):
                self.old.write_text("half")
                self.new.write_text("half")
                raise RuntimeError("stop")
        self.assertEqual(self.old.read_text(), "one")
        self.assertFalse(self.new.exists())
        self.assertEqual(changes.history(root=self.root), [])

    def test_no_change_leaves_no_copy(self):
        self.assertIsNone(self.change("one", new=False))
        self.assertEqual(changes.history(root=self.root), [])


if __name__ == "__main__":
    unittest.main()
