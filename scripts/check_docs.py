#!/usr/bin/env python3
"""Read-only checker for task paths and commit hashes in recent docs.

Checks the top snapshot of `docs/STATUS.md` and the leading sections of
`docs/tasks/QUEUE-DISPATCH.md`:

* every `docs/tasks/<name>.md` path must exist under --root;
* every lowercase hex string of length 7-40 inside backticks must resolve as a
  commit via `git -C <root> cat-file -e <sha>^{commit}`.

Python 3.9 standard library only.  The script never writes files.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

# Only the leading, consecutive `## ` sections of QUEUE-DISPATCH.md are live.
# Stop at the first dated heading older than this cutoff, or after this many
# sections (whichever comes first), so the archival tail is not re-checked.
QUEUE_MAX_SECTIONS = 12
QUEUE_OLD_DATE_CUTOFF = (2026, 12, 1)

# STATUS.md only checks the file header plus sections whose heading mentions
# this snapshot date; everything below `## Milestones` is historical.
STATUS_HEADING_DATE = "2026-12-17"

PATH_RE = re.compile(r"docs/tasks/[A-Za-z0-9._-]+\.md")
CODE_SPAN_RE = re.compile(r"`([^`\n]+)`")
COMMIT_RE = re.compile(r"[0-9a-f]{7,40}")
DATE_RE = re.compile(r"(\d{4})-(\d{2})-(\d{2})")


def _split_sections(text: str):
    """Return (preamble, [(heading_line, body_with_heading), ...])."""
    preamble_lines = []
    sections = []
    heading = None
    body = []
    for line in text.splitlines(keepends=True):
        if line.startswith("## "):
            if heading is not None:
                sections.append((heading, "".join(body)))
            elif body:
                preamble_lines.extend(body)
            heading = line
            body = [line]
        else:
            body.append(line)
    if heading is not None:
        sections.append((heading, "".join(body)))
    else:
        preamble_lines.extend(body)
    return "".join(preamble_lines), sections


def status_text(text: str) -> str:
    preamble, sections = _split_sections(text)
    kept = [preamble]
    for heading, body in sections:
        if STATUS_HEADING_DATE in heading:
            kept.append(body)
    return "".join(kept)


def queue_text(text: str) -> str:
    preamble, sections = _split_sections(text)
    kept = [preamble]
    taken = 0
    for heading, body in sections:
        if taken >= QUEUE_MAX_SECTIONS:
            break
        m = DATE_RE.search(heading)
        if m and (int(m.group(1)), int(m.group(2)), int(m.group(3))) < QUEUE_OLD_DATE_CUTOFF:
            break
        kept.append(body)
        taken += 1
    return "".join(kept)


def git_available(root: Path, no_git: bool):
    if no_git:
        return False, "--no-git requested"
    try:
        probe = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--is-inside-work-tree"],
            capture_output=True,
            text=True,
        )
    except FileNotFoundError:
        return False, "git executable not found"
    if probe.returncode != 0 or probe.stdout.strip() != "true":
        return False, "not a git repository"
    return True, ""


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--root",
        default=str(Path(__file__).resolve().parent.parent),
        help="repository root (default: parent of scripts/)",
    )
    parser.add_argument(
        "--no-git",
        action="store_true",
        help="skip commit-hash validation and only warn",
    )
    args = parser.parse_args(argv)
    root = Path(args.root)

    texts = []
    snapshots = [
        ("docs/STATUS.md", status_text),
        ("docs/tasks/QUEUE-DISPATCH.md", queue_text),
    ]
    for rel, extractor in snapshots:
        path = root / rel
        if not path.is_file():
            print(f"warning: {rel} not found; skipping")
            continue
        texts.append(extractor(path.read_text(encoding="utf-8")))

    paths = []
    seen_paths = set()
    commits = []
    seen_commits = set()
    for text in texts:
        for p in PATH_RE.findall(text):
            if p not in seen_paths:
                seen_paths.add(p)
                paths.append(p)
        for span in CODE_SPAN_RE.findall(text):
            if COMMIT_RE.fullmatch(span) and span not in seen_commits:
                seen_commits.add(span)
                commits.append(span)

    failed = False
    for p in paths:
        if not (root / p).exists():
            print(f"MISSING PATH {p}")
            failed = True

    checked_commits = 0
    git_ok, why = git_available(root, args.no_git)
    if commits and not git_ok:
        print(f"warning: git unavailable ({why}); skipping commit checks")
    elif commits:
        for sha in commits:
            checked_commits += 1
            try:
                r = subprocess.run(
                    ["git", "-C", str(root), "cat-file", "-e", f"{sha}^{{commit}}"],
                    capture_output=True,
                    text=True,
                )
            except FileNotFoundError:
                print("warning: git executable not found; skipping commit checks")
                checked_commits = 0
                break
            if r.returncode != 0:
                print(f"BAD COMMIT {sha}")
                failed = True

    if failed:
        return 1
    print(f"docs OK ({len(paths)} paths, {checked_commits} commits)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
