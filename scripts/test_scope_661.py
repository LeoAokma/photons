"""Tests for scripts/test_scope.py (661). Run with:
    python3 -m unittest scripts/test_scope_661.py
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT = REPO_ROOT / "scripts" / "test_scope.py"


def _write(root: Path, rel: str, text: str) -> None:
    p = root / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(text, encoding="utf-8")


def _run_scope(root: Path, *args: str, stdin: str = None):
    proc = subprocess.run(
        [sys.executable, str(SCRIPT), "--root", str(root), *args],
        input=stdin,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    return proc


class TestScope661(unittest.TestCase):
    def _make_tree(self, tmp: str) -> Path:
        root = Path(tmp)
        _write(
            root,
            "Sources/A/FooBar.swift",
            "import Foundation\n\n/// A doc line mentioning Widgetizer only in a comment.\n"
            "public struct FooBar: Sendable {\n    public var x: Int = 0\n}\n",
        )
        _write(
            root,
            "Tests/ATests/FooBarTests.swift",
            "import XCTest\n@testable import A\n\n"
            "final class FooBarTests: XCTestCase {\n"
            "    func testFoo() { _ = FooBar(x: 1) }\n"
            "}\n",
        )
        _write(
            root,
            "Tests/ATests/OtherTests.swift",
            "import XCTest\nimport B\n\n"
            "final class OtherTests: XCTestCase {\n"
            "    func testOther() { _ = 42 }\n"
            "}\n",
        )
        _write(
            root,
            "Tests/BTests/SecondTests.swift",
            "import XCTest\n\n"
            "final class SecondTests: XCTestCase {\n"
            "    func testSecond() {}\n"
            "}\n",
        )
        return root

    def test_source_file_hits_only_matching_suite(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = self._make_tree(tmp)
            proc = _run_scope(root, "Sources/A/FooBar.swift")
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(
                proc.stdout.splitlines(),
                ["targets: ATests", "filter: FooBarTests"],
            )

    def test_json_output(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = self._make_tree(tmp)
            proc = _run_scope(root, "--json", "Sources/A/FooBar.swift")
            self.assertEqual(proc.returncode, 0, proc.stderr)
            data = json.loads(proc.stdout)
            self.assertEqual(data["targets"], ["ATests"])
            self.assertEqual(data["suites"], ["FooBarTests"])
            self.assertEqual(data["filter"], "FooBarTests")

    def test_changed_test_file_hits_its_class(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = self._make_tree(tmp)
            proc = _run_scope(root, "Tests/ATests/OtherTests.swift")
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(
                proc.stdout.splitlines(),
                ["targets: ATests", "filter: OtherTests"],
            )

    def test_unrelated_file_gives_empty_filter(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = self._make_tree(tmp)
            _write(root, "Sources/A/ZzzUnrelated.swift", "struct ZzzUnrelated {}\n")
            proc = _run_scope(root, "--json", "Sources/A/ZzzUnrelated.swift")
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(
                json.loads(proc.stdout),
                {"targets": [], "suites": [], "filter": ""},
            )
            text = _run_scope(root, "Sources/A/ZzzUnrelated.swift")
            self.assertEqual(text.returncode, 0)
            self.assertEqual(text.stdout.splitlines(), ["targets: ", "filter: "])

    def test_stdin_and_ignored_prefixes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = self._make_tree(tmp)
            proc = _run_scope(
                root,
                "--json",
                stdin="docs/readme.swift\nscripts/tool.swift\nSources/A/FooBar.swift\n",
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            data = json.loads(proc.stdout)
            self.assertEqual(data["suites"], ["FooBarTests"])

    def test_diff_mode_in_temp_git_repo(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = self._make_tree(tmp)
            env = dict(os.environ)
            env.update(
                {
                    "GIT_AUTHOR_NAME": "test",
                    "GIT_AUTHOR_EMAIL": "test@example.com",
                    "GIT_COMMITTER_NAME": "test",
                    "GIT_COMMITTER_EMAIL": "test@example.com",
                }
            )

            def git(*args: str) -> None:
                subprocess.run(
                    ["git", "-C", str(root), *args],
                    check=True,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    env=env,
                )

            git("init")
            git("add", "-A")
            git("commit", "-m", "base")
            # Change Sources/A/FooBar.swift in a second commit.
            foo = root / "Sources" / "A" / "FooBar.swift"
            foo.write_text(
                foo.read_text(encoding="utf-8") + "\n// touched\n", encoding="utf-8"
            )
            git("add", "-A")
            git("commit", "-m", "touch FooBar")

            proc = _run_scope(root, "--diff", "HEAD~1", "--json")
            self.assertEqual(proc.returncode, 0, proc.stderr)
            data = json.loads(proc.stdout)
            self.assertEqual(data["targets"], ["ATests"])
            self.assertEqual(data["suites"], ["FooBarTests"])
            self.assertEqual(data["filter"], "FooBarTests")


if __name__ == "__main__":
    unittest.main()
