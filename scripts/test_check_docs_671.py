#!/usr/bin/env python3
"""Self-tests for scripts/check_docs.py using temporary fixture repositories."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "check_docs.py"


def run_check(root, *extra):
    return subprocess.run(
        [sys.executable, str(SCRIPT), "--root", str(root), *extra],
        capture_output=True,
        text=True,
    )


def init_git_repo(root: Path) -> str:
    subprocess.run(["git", "init", "-q", str(root)], check=True)
    subprocess.run(["git", "-C", str(root), "config", "user.email", "test@example.com"], check=True)
    subprocess.run(["git", "-C", str(root), "config", "user.name", "Test"], check=True)
    subprocess.run(["git", "-C", str(root), "add", "-A"], check=True)
    subprocess.run(["git", "-C", str(root), "commit", "-q", "-m", "fixture"], check=True)
    return subprocess.run(
        ["git", "-C", str(root), "rev-parse", "--short", "HEAD"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()


def write_status(root: Path, snapshot_body: str, history_body: str = "") -> None:
    docs = root / "docs"
    (docs / "tasks").mkdir(parents=True, exist_ok=True)
    (docs / "STATUS.md").write_text(
        "# Status\n\n> Updated: fixture\n\n"
        "## 2026-12-17/18 snapshot\n\n" + snapshot_body + "\n\n"
        "## Milestones\n\n" + history_body + "\n",
        encoding="utf-8",
    )


class CheckDocsTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        write_status(self.root, "")
        (self.root / "docs" / "tasks" / "671-test.md").write_text("fixture\n", encoding="utf-8")
        self.hash = init_git_repo(self.root)

    def tearDown(self):
        self._tmp.cleanup()

    def unused_hash(self) -> str:
        for candidate in ("deadbeef", "badc0de", "f00dbab"):
            r = subprocess.run(
                ["git", "-C", str(self.root), "cat-file", "-e", f"{candidate}^{{commit}}"],
                capture_output=True,
            )
            if r.returncode != 0:
                return candidate
        self.fail("could not find an unused hash candidate")

    def test_positive_paths_and_commit(self):
        write_status(
            self.root,
            f"see `docs/tasks/671-test.md` and `{self.hash}`",
            "history mentions `deadbeef`",
        )
        r = run_check(self.root)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("docs OK", r.stdout)

    def test_missing_task_path_fails(self):
        write_status(self.root, "see `docs/tasks/999-missing.md`")
        r = run_check(self.root)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("MISSING PATH", r.stdout)
        self.assertIn("999-missing.md", r.stdout)

    def test_bad_commit_fails(self):
        bad = self.unused_hash()
        write_status(self.root, f"commit `{bad}`")
        r = run_check(self.root)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("BAD COMMIT", r.stdout)
        self.assertIn(bad, r.stdout)

    def test_no_git_flag_warns_but_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_status(root, "commit `deadbeef`")
            r = run_check(root, "--no-git")
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn("warning", r.stdout)

    def test_non_git_directory_auto_skips_commit_check(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            write_status(root, "commit `deadbeef`")
            r = run_check(root)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn("warning", r.stdout)


if __name__ == "__main__":
    unittest.main()
