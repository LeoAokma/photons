#!/usr/bin/env python3
"""Check that Swift `XxxParams` mirrors match the layout of Metal uniform structs.

Run from the repository root:

    python3 scripts/check-metal-abi.py
    python3 scripts/check-metal-abi.py --root /path/to/repo

Only Python 3.9 standard library is used.  The parser deliberately covers the
small subset of Metal/Swift actually used by the kernels in this repository:
structs, scalar/vector/matrix fields, comments, and simple preprocessor lines.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

# Missing mirror behaviour: 1 = a missing mirror is a hard failure, 0 = warning only.
# The repository currently has no unignored missing mirrors, so keep this strict.
MISSING_MIRROR_IS_ERROR = 1

# Metal struct name -> Swift mirror struct name, for mirrors whose names differ.
# These Swift mirrors all carry a `U` suffix (uniform) while the kernel struct does not.
MIRROR_MAP = {
    "BWParams": "BWParamsU",
    "CalParams": "CalParamsU",
    "ContrastParams": "ContrastParamsU",
    "DehazeParams": "DehazeParamsU",
    "DenoiseParams": "DenoiseParamsU",
    "DetailFXParams": "DetailFXParamsU",
    "HSLParams": "HSLParamsU",
    "LocalParams": "LocalParamsU",
    "LocalColorParams": "LocalColorParamsU",
    "PointColorParams": "PointColorParamsU",
    "S1_65Params": "S1_65ParamsU",
    # Both sides keep the `U` suffix; listed explicitly so it is checked too.
    "HealParamsU": "HealParamsU",
}

# Structs intentionally not checked.  Every entry must say why.
IGNORE_SWIFT = {
    # PostDenoise.swift helper for its own inline Metal shader source; there is
    # no `struct Params` in Sources/**/*.metal (the inline shader is `GMWParams`).
    "Params": "PostDenoise private helper; its Metal struct lives in an inline shader string, not a .metal file",
}
IGNORE_METAL = {}


# ---------------------------------------------------------------------------
# Text cleanup / parsing helpers
# ---------------------------------------------------------------------------

def _blank_match(match: re.Match) -> str:
    """Preserve newlines so brace/line scanning stays readable."""
    return "\n" * match.group(0).count("\n")


def strip_swift_strings(text: str) -> str:
    """Remove Swift string literals so inline Metal shader strings are not parsed as Swift."""
    text = re.sub(r'"""[\s\S]*?"""', _blank_match, text)
    text = re.sub(r'"(?:\\.|[^"\\\n])*"', _blank_match, text)
    return text


def strip_comments_and_directives(text: str) -> str:
    text = re.sub(r"/\*[\s\S]*?\*/", _blank_match, text)
    text = re.sub(r"//[^\n]*", "", text)
    text = re.sub(r"(?m)^\s*#[^\n]*", "", text)
    return text


def clean_metal(text: str) -> str:
    return strip_comments_and_directives(text)


def clean_swift(text: str) -> str:
    text = strip_swift_strings(text)
    return strip_comments_and_directives(text)


def block_end(text: str, open_index: int) -> int:
    depth = 0
    for i in range(open_index, len(text)):
        ch = text[i]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
    return -1


def top_level_statements(body: str) -> list:
    """Split a C/Metal struct body into semicolon-terminated top-level statements."""
    out = []
    buf = []
    depth = 0
    for ch in body:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth = max(0, depth - 1)
        if ch == ";" and depth == 0:
            out.append("".join(buf))
            buf = []
        else:
            buf.append(ch)
    if "".join(buf).strip():
        out.append("".join(buf))
    return out


def parse_metal_fields(body: str) -> list:
    fields = []
    for stmt in top_level_statements(body):
        stmt = " ".join(stmt.split())
        if not stmt:
            continue
        # Fields are `type name;` (arrays are not used by any uniform in this repo).
        m = re.match(r"^([A-Za-z_]\w*)\s+([A-Za-z_]\w*)\s*(?:\[[^\]]*\])?$", stmt)
        if m:
            fields.append((m.group(2), m.group(1)))
    return fields


def parse_swift_fields(body: str) -> list:
    fields = []
    depth = 0
    for raw in body.splitlines():
        line = raw.strip()
        if not line:
            continue
        if depth == 0:
            for part in line.split(";"):
                part = part.strip()
                if not part:
                    continue
                # Ignore modifiers such as `private`, `public`, `static`, `lazy`, ...
                m = re.match(
                    r"^(?:(?:public|private|internal|fileprivate|package|open|"
                    r"static|class|final|nonisolated|mutating|lazy|weak|unowned)\s+)*"
                    r"(?:var|let)\s+([A-Za-z_]\w*)\s*:\s*(.+)$",
                    part,
                )
                if not m:
                    continue
                rest = m.group(2).strip()
                if "{" in rest:
                    # Computed property or closure initializer: not a stored field.
                    continue
                typ = rest.split("=", 1)[0].strip()
                if typ:
                    fields.append((m.group(1), typ))
        depth += line.count("{") - line.count("}")
        if depth < 0:
            depth = 0
    return fields


def parse_structs_in_text(text: str, language: str) -> list:
    """Return [(name, fields)] for all structs in already-cleaned source."""
    result = []
    for m in re.finditer(r"\bstruct\s+([A-Za-z_]\w*)\b[^{]*\{", text):
        name = m.group(1)
        open_index = m.end() - 1
        close_index = block_end(text, open_index)
        if close_index < 0:
            continue
        body = text[open_index + 1:close_index]
        if language == "metal":
            fields = parse_metal_fields(body)
        else:
            fields = parse_swift_fields(body)
        result.append((name, fields))
    return result


def discover(repo_root: Path, pattern: str, language: str) -> dict:
    structs = {}
    sources_dir = repo_root / "Sources"
    if not sources_dir.exists():
        return structs
    for path in sorted(sources_dir.rglob(pattern)):
        text = path.read_text(encoding="utf-8")
        if language == "metal":
            text = clean_metal(text)
        else:
            text = clean_swift(text)
        for name, fields in parse_structs_in_text(text, language):
            if name not in structs:
                structs[name] = fields
    return structs


# ---------------------------------------------------------------------------
# Type layouts
# ---------------------------------------------------------------------------

def metal_type_layout(metal_type: str):
    """Return (align, size) for a Metal type, or None if unsupported."""
    t = metal_type.strip()

    m = re.fullmatch(r"(float|int|uint|half)([234])", t)
    if m:
        base = m.group(1)
        n = int(m.group(2))
        base_size = 2 if base == "half" else 4
        # float3/int3/etc. are padded to a 4-component stride; float2 is half that.
        align = base_size * (2 if n == 2 else 4)
        return align, align

    m = re.fullmatch(r"(float|half)([234])x([234])", t)
    if m:
        base = m.group(1)
        columns = int(m.group(2))
        rows = int(m.group(3))
        base_size = 2 if base == "half" else 4
        # A matrix is `columns` column vectors of `rows` components.
        col_align = base_size * (2 if rows == 2 else 4)
        if rows == 1:
            col_align = base_size
        col_size = col_align
        return col_align, columns * col_size

    base = {"float": 4, "int": 4, "uint": 4, "half": 2}.get(t)
    if base is not None:
        return base, base
    return None


def swift_to_metal_type(swift_type: str):
    """Map a Swift mirror field type to the equivalent Metal field type name."""
    t = re.sub(r"\s+", "", swift_type)
    if t.startswith("Swift."):
        t = t[len("Swift."):]

    scalar = {
        "Float": "float",
        "UInt32": "uint",
        "Int32": "int",
        "UInt16": "half",
        "Float16": "half",
    }
    if t in scalar:
        return scalar[t]

    matrix = {
        "simd_float4x4": "float4x4",
        "simd_float3x3": "float3x3",
        "simd_float2x2": "float2x2",
        "float4x4": "float4x4",
        "float3x3": "float3x3",
        "float2x2": "float2x2",
    }
    if t in matrix:
        return matrix[t]

    m = re.fullmatch(r"SIMD([234])<(Float|Int32|UInt32|UInt16|Float16)>", t)
    if m:
        width = m.group(1)
        base = {
            "Float": "float",
            "Int32": "int",
            "UInt32": "uint",
            "UInt16": "half",
            "Float16": "half",
        }[m.group(2)]
        return base + width
    return None


def compute_layout(fields: list) -> tuple:
    """fields is [(name, metal_type)] -> (placements, total_size, struct_align)."""
    placements = []
    offset = 0
    max_align = 1
    for name, metal_type in fields:
        info = metal_type_layout(metal_type)
        if info is None:
            raise ValueError("unsupported Metal type %r for field %r" % (metal_type, name))
        align, size = info
        align = max(1, align)
        offset = ((offset + align - 1) // align) * align
        placements.append((name, offset, metal_type))
        offset += size
        max_align = max(max_align, align)
    total = ((offset + max_align - 1) // max_align) * max_align if offset else 0
    return placements, total, max_align


def swift_layout(fields: list) -> tuple:
    mapped = []
    for name, swift_type in fields:
        metal_type = swift_to_metal_type(swift_type)
        if metal_type is None:
            raise ValueError("unsupported Swift type %r for field %r" % (swift_type, name))
        mapped.append((name, metal_type))
    return compute_layout(mapped)


# ---------------------------------------------------------------------------
# Main check
# ---------------------------------------------------------------------------

def used_constant_param_types(repo_root: Path) -> set:
    used = set()
    sources_dir = repo_root / "Sources"
    if not sources_dir.exists():
        return used
    for path in sorted(sources_dir.rglob("*.metal")):
        text = clean_metal(path.read_text(encoding="utf-8"))
        for m in re.finditer(r"\bconstant\s+([A-Za-z_]\w*)\s*[&*]", text):
            if "Params" in m.group(1):
                used.add(m.group(1))
    return used


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Check Metal uniform ABI against Swift mirrors")
    default_root = Path(__file__).resolve().parent.parent
    parser.add_argument("--root", default=str(default_root), help="repository root (default: repo root)")
    args = parser.parse_args(argv)
    repo_root = Path(args.root)

    metal_structs = discover(repo_root, "*.metal", "metal")
    swift_structs = discover(repo_root, "*.swift", "swift")

    metal_used = used_constant_param_types(repo_root)

    metal_candidates = set()
    for name in metal_structs:
        if name.endswith("Params") or name in MIRROR_MAP:
            metal_candidates.add(name)
    metal_candidates.update(metal_used)

    swift_candidates = set()
    for name in swift_structs:
        if name.endswith("Params") or name.endswith("ParamsU") or name in MIRROR_MAP.values():
            swift_candidates.add(name)

    mismatches = []
    warnings = []
    checked = 0
    matched_swift = set()

    for metal_name in sorted(metal_candidates):
        if metal_name in IGNORE_METAL:
            continue
        swift_name = MIRROR_MAP.get(metal_name, metal_name)

        if metal_name not in metal_structs:
            warnings.append(
                "WARNING: Metal constant %s is used but no Metal struct definition was found" % metal_name
            )
            continue
        if swift_name not in swift_structs:
            warnings.append(
                "WARNING: Metal struct %s has no Swift mirror %s" % (metal_name, swift_name)
            )
            continue

        matched_swift.add(swift_name)
        try:
            m_fields = [(n, t) for n, t in metal_structs[metal_name]]
            m_placements, m_size, _ = compute_layout(m_fields)
            s_placements, s_size, _ = swift_layout(swift_structs[swift_name])
        except ValueError as exc:
            mismatches.append("MISMATCH %s: %s" % (metal_name, exc))
            continue

        checked += 1
        m_names = [p[0] for p in m_placements]
        s_names = [p[0] for p in s_placements]
        if m_names != s_names:
            mismatches.append(
                "MISMATCH %s: fields differ: metal=%s swift=%s (metal size=%d, swift size=%d)"
                % (metal_name, m_names, s_names, m_size, s_size)
            )
            continue

        details = []
        for m_place, s_place in zip(m_placements, s_placements):
            name, m_offset, m_type = m_place
            _, s_offset, s_type = s_place
            if m_offset != s_offset:
                details.append(
                    "field %s offset metal=%d swift=%d (metal=%s swift=%s)"
                    % (name, m_offset, s_offset, m_type, s_type)
                )
        if m_size != s_size:
            details.append("size metal=%d swift=%d" % (m_size, s_size))
        if details:
            mismatches.append("MISMATCH %s: %s" % (metal_name, "; ".join(details)))

    # Reverse direction: a Swift Params mirror with no Metal counterpart.
    for swift_name in sorted(swift_candidates):
        if swift_name in matched_swift or swift_name in IGNORE_SWIFT:
            continue
        # Explicitly mapped Swift mirrors were handled above.
        if swift_name in MIRROR_MAP.values():
            continue
        warnings.append(
            "WARNING: Swift struct %s has no Metal mirror struct" % swift_name
        )

    for line in mismatches:
        print(line)
    for line in warnings:
        print(line)

    if mismatches:
        return 1
    if warnings and MISSING_MIRROR_IS_ERROR:
        return 1
    print("metal ABI OK: %d structs" % checked)
    return 0


if __name__ == "__main__":
    sys.exit(main())
