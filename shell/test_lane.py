"""shell/lane in a temporary repository."""

import subprocess
import tempfile
import unittest
from pathlib import Path

LANE = Path(__file__).resolve().parent / "lane"


class LaneTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.repo = Path(folder.name).resolve() / "repo"
        subprocess.run(["git", "init", "-q", "-b", "main", self.repo], check=True)
        self.git("config", "user.name", "t")
        self.git("config", "user.email", "t@example.invalid")
        (self.repo / ".git/info/exclude").write_text(".claude/\n")
        self.commit(self.repo, "one")

    def git(self, *args, root=None):
        return subprocess.run(
            ["git", "-C", root or self.repo, *args],
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()

    def commit(self, root, name):
        (root / name).write_text(name)
        self.git("add", name, root=root)
        self.git("commit", "-q", "-m", name, root=root)

    def lane(self, *args, cwd=None):
        run = subprocess.run(
            [LANE, *args], cwd=cwd or self.repo, capture_output=True, text=True
        )
        return run.returncode, run.stdout.strip(), run.stderr

    def test_a_finished_lane_is_used_again_from_the_new_main(self):
        path = Path(self.lane("start", "first")[1])
        self.assertEqual(self.git("branch", "--show-current", root=path), "agent/first")
        self.commit(path, "two")
        self.git("merge", "-q", "--ff-only", "agent/first")
        self.assertEqual(self.lane("done", cwd=path)[0], 0)
        self.assertNotIn("agent/first", self.git("branch"))
        self.commit(self.repo, "three")
        self.assertEqual(self.lane("start", "second")[1], str(path))
        self.assertTrue((path / "three").exists())

    def test_work_that_is_not_merged_or_not_committed_stays(self):
        path = Path(self.lane("start", "first")[1])
        (path / "draft").write_text("x")
        self.assertIn("not committed", self.lane("done", str(path))[2])
        self.commit(path, "draft")
        self.assertIn("not merged", self.lane("done", str(path))[2])
        self.assertTrue((path / "draft").exists())

    def test_the_number_of_lanes_is_limited(self):
        paths = {self.lane("start", f"task-{n}")[1] for n in range(3)}
        self.assertEqual(len(paths), 3)
        status, _, error = self.lane("start", "more")
        self.assertEqual(status, 1)
        self.assertIn("agent/task-1", error)

    def test_a_free_lane_with_changes_is_not_handed_out(self):
        path = Path(self.lane("start", "first")[1])
        self.lane("done", str(path))
        (path / "draft").write_text("x")
        self.assertNotEqual(self.lane("start", "second")[1], str(path))

    def test_a_worktree_of_another_session_is_not_a_lane(self):
        other = self.repo / ".claude/worktrees/quiet-harbour"
        self.git("worktree", "add", "-q", "--detach", str(other))
        before = self.git("rev-parse", "HEAD", root=other)
        self.assertEqual(Path(self.lane("start", "first")[1]).name, "lane-1")
        self.assertEqual(self.git("branch", "--show-current", root=other), "")
        self.assertEqual(self.git("rev-parse", "HEAD", root=other), before)
        self.assertNotIn("quiet-harbour", self.lane()[1])


if __name__ == "__main__":
    unittest.main()
