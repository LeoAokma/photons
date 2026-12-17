#!/usr/bin/env python3
"""661 — derive a minimal `swift test --filter` scope from changed files.

Read-only: never writes to the repository.

Usage:
    python3 scripts/test_scope.py [--root DIR] [--diff BASE] [--json] [FILE ...]

Inputs:
    FILE ...    paths relative to the repository root (or absolute)
    --diff BASE use `git -C root diff --name-only BASE..HEAD`
    neither     read one path per line from stdin

Algorithm (deterministic):
    1. Ignore non-`.swift` files, `docs/`, and `scripts/`. A changed test file
       (under `Tests/` and containing `XCTestCase`) contributes its test class
       names directly.
    2. For each changed `Sources/**/*.swift`, collect its top-level declared
       type names (struct/class/enum/protocol/actor, with modifiers) and its
       filename stem (minus a `Tests`/`Test` suffix). Only symbols of length
       >= 4 participate.
    3. Scan `Tests/**/*.swift`. Every `class <Suite>: XCTestCase` is a suite
       (file may hold several). A suite is selected when its file text
       contains any candidate symbol (word-boundary match) or when that file
       itself was changed in step 1.
    4. Output targets (test target directories) and suites sorted by target
       name, then suite name, plus a `Suite1|Suite2|...` filter regex.

Python 3.9, stdlib only.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Iterable, List, Optional, Set, Tuple

# Top-level type declarations with optional modifiers/attributes. Anchored at
# column 0 so nested types are not treated as top-level declarations.
TYPE_DECL_RE = re.compile(
    r"^(?:(?:@\w+(?:\([^)]*\))?|public|internal|private|fileprivate|open|"
    r"final|indirect|nonisolated)\s+)*"
    r"(?:struct|class|enum|protocol|actor)\s+([A-Za-z_]\w*)"
)
# `class func` / `class var` etc. are members, not type declarations.
NON_TYPE_NAMES = {"func", "var", "let", "subscript", "init", "deinit", "typealias"}

# Test suite declaration (final/public/etc. modifiers allowed).
SUITE_RE = re.compile(
    r"^[ \t]*(?:(?:public|internal|private|fileprivate|open|final)\s+)*"
    r"class\s+([A-Za-z_]\w*)\s*:\s*XCTestCase\b",
    re.MULTILINE,
)

MIN_SYMBOL_LEN = 4


def _rel_posix(path: Path, root: Path) -> Optional[str]:
    """Return a POSIX path relative to root, or None if outside root."""
    try:
        rel = path.resolve().relative_to(root.resolve())
    except ValueError:
        return None
    return rel.as_posix()


def _normalize_input_path(raw: str, root: Path) -> Optional[str]:
    """Normalize a CLI/stdin/git path to a POSIX path relative to root."""
    raw = raw.strip()
    if not raw:
        return None
    p = Path(raw)
    if p.is_absolute():
        return _rel_posix(p, root)
    # Strip leading "./"; keep the path relative to root.
    while raw.startswith("./"):
        raw = raw[2:]
    return Path(raw).as_posix()


def _is_ignored(path: str) -> bool:
    """Non-Swift files, docs/, and scripts/ are ignored entirely."""
    if not path.endswith(".swift"):
        return True
    parts = path.split("/")
    if parts[0] in ("docs", "scripts"):
        return True
    return False


def _top_level_types(text: str) -> Set[str]:
    """Collect top-level type declaration names, skipping comment lines."""
    names: Set[str] = set()
    for line in text.splitlines():
        stripped = line.lstrip()
        if stripped.startswith("//") or stripped.startswith("/*") or stripped.startswith("*"):
            continue
        m = TYPE_DECL_RE.match(line)
        if not m:
            continue
        name = m.group(1)
        if name in NON_TYPE_NAMES:
            continue
        names.add(name)
    return names


def _candidate_symbols(path: str, root: Path) -> Set[str]:
    """Candidate symbols for a changed Sources file: declared types + stem."""
    symbols: Set[str] = set()
    src = root / path
    try:
        text = src.read_text(encoding="utf-8", errors="replace")
    except OSError:
        text = ""
    symbols.update(_top_level_types(text))

    stem = Path(path).stem
    symbols.add(stem)
    for suffix in ("Tests", "Test"):
        if stem.endswith(suffix) and len(stem) > len(suffix):
            symbols.add(stem[: -len(suffix)])
            break
    return {s for s in symbols if len(s) >= MIN_SYMBOL_LEN}


def _test_suites(text: str) -> List[str]:
    """All `class <Suite>: XCTestCase` names in a test file, in source order."""
    return [m.group(1) for m in SUITE_RE.finditer(text)]


def _read_stdin_paths() -> List[str]:
    if sys.stdin.isatty():
        return []
    return [line.strip() for line in sys.stdin if line.strip()]


def _diff_paths(root: Path, base: str) -> List[str]:
    """`git -C root diff --name-only BASE..HEAD`."""
    proc = subprocess.run(
        ["git", "-C", str(root), "diff", "--name-only", f"{base}..HEAD"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr)
        raise SystemExit(proc.returncode)
    return [line.strip() for line in proc.stdout.splitlines() if line.strip()]


def _iter_test_files(root: Path) -> Iterable[Tuple[str, Path]]:
    """Yield (relative POSIX path, absolute path) for Tests/**/*.swift."""
    tests_dir = root / "Tests"
    if not tests_dir.is_dir():
        return
    for dirpath, dirnames, filenames in os.walk(tests_dir):
        dirnames.sort()
        for name in sorted(filenames):
            if not name.endswith(".swift"):
                continue
            abs_path = Path(dirpath) / name
            rel = abs_path.relative_to(root).as_posix()
            yield rel, abs_path


def compute_scope(root: Path, changed_raw: List[str]) -> Tuple[List[str], List[str], str]:
    """Return (targets, suites, filter_regex), all stable-sorted."""
    changed: Set[str] = set()
    for raw in changed_raw:
        rel = _normalize_input_path(raw, root)
        if rel is None or _is_ignored(rel):
            continue
        changed.add(rel)

    direct_suites: Set[Tuple[str, str]] = set()  # (target, suite)
    candidate_symbols: Set[str] = set()

    # Step 1 + 2 over changed files.
    for rel in sorted(changed):
        abs_path = root / rel
        if rel.startswith("Tests/"):
            try:
                text = abs_path.read_text(encoding="utf-8", errors="replace")
            except OSError:
                continue
            if "XCTestCase" not in text:
                continue
            parts = rel.split("/")
            target = parts[1] if len(parts) >= 3 else "Tests"
            for suite in _test_suites(text):
                direct_suites.add((target, suite))
        elif rel.startswith("Sources/"):
            candidate_symbols.update(_candidate_symbols(rel, root))

    symbol_patterns = [re.compile(r"\b" + re.escape(s) + r"\b") for s in sorted(candidate_symbols)]
    changed_test_files = {rel for rel in changed if rel.startswith("Tests/")}

    # Step 3: scan all test files; every class <Suite>: XCTestCase is a suite.
    hits: Set[Tuple[str, str]] = set(direct_suites)
    for rel, abs_path in _iter_test_files(root):
        try:
            text = abs_path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        suites = _test_suites(text)
        if not suites:
            continue
        parts = rel.split("/")
        target = parts[1] if len(parts) >= 3 else "Tests"
        matched = rel in changed_test_files or any(p.search(text) for p in symbol_patterns)
        if not matched:
            continue
        for suite in suites:
            hits.add((target, suite))

    ordered = sorted(hits, key=lambda pair: (pair[0], pair[1]))
    targets = sorted({target for target, _ in ordered})
    suites = [suite for _, suite in ordered]
    # De-duplicate suites while preserving stable order (a suite name can live
    # in only one target normally, but keep output well-defined regardless).
    seen: Set[str] = set()
    unique_suites: List[str] = []
    for suite in suites:
        if suite not in seen:
            seen.add(suite)
            unique_suites.append(suite)
    filter_regex = "|".join(unique_suites)
    return targets, unique_suites, filter_regex


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Derive a minimal swift test --filter scope from changed files."
    )
    parser.add_argument("--root", default=".", help="repository root (default: cwd)")
    parser.add_argument("--diff", metavar="BASE", help="use git diff BASE..HEAD paths")
    parser.add_argument("--json", action="store_true", help="emit JSON output")
    parser.add_argument("files", nargs="*", metavar="FILE", help="changed files")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    if args.diff:
        raw_paths = _diff_paths(root, args.diff)
    elif args.files:
        raw_paths = list(args.files)
    else:
        raw_paths = _read_stdin_paths()

    targets, suites, filter_regex = compute_scope(root, raw_paths)

    if args.json:
        print(
            json.dumps(
                {"targets": targets, "suites": suites, "filter": filter_regex},
                ensure_ascii=False,
            )
        )
    else:
        print("targets: " + ", ".join(targets))
        print("filter: " + filter_regex)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
