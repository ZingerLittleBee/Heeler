#!/usr/bin/env python3
"""Fail when a branch adds comments or edits CHANGELOG.md, judged from its diff against a base."""

from __future__ import annotations

import argparse
import io
from pathlib import Path
import re
import subprocess
import sys
import tokenize


ROOT = Path(__file__).resolve().parent.parent

C_LIKE = {".swift", ".js", ".mjs", ".cjs", ".ts", ".tsx"}
PYTHON = {".py"}
SHELL = {".sh"}
SKIPPED_PARTS = ("/node_modules/", "/fixtures/", "/.build/", "/Heeler.xcodeproj/")
HUNK_RE = re.compile(r"^@@ -\S+ \+(\d+)(?:,(\d+))? @@")
SWIFT_TOOLS_VERSION_RE = re.compile(r"^\s*//\s*swift-tools-version:")


def git(root: Path, *args: str) -> str:
    return subprocess.run(
        ["git", *args], cwd=root, check=True, capture_output=True, text=True
    ).stdout


def added_lines(root: Path, base: str) -> dict[str, set[int]]:
    diff = git(root, "diff", "-U0", "--no-color", "--diff-filter=AMR", "-M", f"{base}...HEAD")
    added: dict[str, set[int]] = {}
    current: set[int] | None = None
    for line in diff.splitlines():
        if line.startswith("+++ "):
            path = line[4:]
            current = added.setdefault(path[2:], set()) if path.startswith("b/") else None
        elif current is not None:
            match = HUNK_RE.match(line)
            if match:
                start = int(match.group(1))
                count = int(match.group(2)) if match.group(2) is not None else 1
                current.update(range(start, start + count))
    return added


def c_like_comment_lines(text: str) -> set[int]:
    lines: set[int] = set()
    i, n, line = 0, len(text), 1
    block_depth = 0
    quote = ""
    while i < n:
        ch = text[i]
        two = text[i : i + 2]
        if block_depth:
            lines.add(line)
            if two == "/*":
                block_depth += 1
                i += 2
            elif two == "*/":
                block_depth -= 1
                i += 2
            else:
                line += ch == "\n"
                i += 1
        elif quote:
            if quote == '"""' and text.startswith('"""', i):
                quote = ""
                i += 3
            elif ch == "\\":
                line += text[i + 1 : i + 2] == "\n"
                i += 2
            elif ch == "\n":
                line += 1
                i += 1
                if quote in ('"', "'"):
                    quote = ""
            elif ch == quote:
                quote = ""
                i += 1
            else:
                i += 1
        elif two == "//":
            lines.add(line)
            end = text.find("\n", i)
            i = n if end == -1 else end
        elif two == "/*":
            lines.add(line)
            block_depth = 1
            i += 2
        elif text.startswith('"""', i):
            quote = '"""'
            i += 3
        elif ch in "\"'`":
            quote = ch
            i += 1
        else:
            line += ch == "\n"
            i += 1
    return lines


def python_comment_lines(text: str) -> set[int]:
    lines: set[int] = set()
    try:
        for token in tokenize.generate_tokens(io.StringIO(text).readline):
            if token.type == tokenize.COMMENT:
                lines.add(token.start[0])
    except (tokenize.TokenError, IndentationError, SyntaxError):
        return lines
    return lines


def shell_comment_lines(text: str) -> set[int]:
    lines: set[int] = set()
    for number, raw in enumerate(text.splitlines(), start=1):
        quote = ""
        previous = " "
        for ch in raw:
            if quote:
                if ch == quote:
                    quote = ""
            elif ch in "\"'":
                quote = ch
            elif ch == "#" and previous in " \t;|&(":
                lines.add(number)
                break
            previous = ch
    return lines


def comment_lines(path: str, text: str) -> set[int]:
    suffix = Path(path).suffix
    if suffix in C_LIKE:
        found = c_like_comment_lines(text)
    elif suffix in PYTHON:
        found = python_comment_lines(text)
    elif suffix in SHELL:
        found = shell_comment_lines(text)
    else:
        return set()
    first = text.split("\n", 1)[0]
    if 1 in found and (first.startswith("#!") or SWIFT_TOOLS_VERSION_RE.match(first)):
        found.discard(1)
    return found


def check_diff(root: Path, base: str) -> list[str]:
    violations: list[str] = []
    added = added_lines(root, base)
    for path in sorted(added):
        if path == "CHANGELOG.md":
            violations.append("CHANGELOG.md: leave it to the maintainer, who writes it at release time")
            continue
        if any(part in f"/{path}" for part in SKIPPED_PARTS):
            continue
        file = root / path
        if file.suffix not in C_LIKE | PYTHON | SHELL or not file.is_file():
            continue
        text = file.read_text(encoding="utf-8", errors="replace")
        for number in sorted(comment_lines(path, text) & added[path]):
            violations.append(f"{path}:{number}: added comment")
    return violations


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", required=True)
    parser.add_argument("--root", type=Path, default=ROOT)
    args = parser.parse_args()
    violations = check_diff(args.root.resolve(), args.base)
    for violation in violations:
        print(violation, file=sys.stderr)
    if violations:
        print(f"PR diff check failed with {len(violations)} violation(s).", file=sys.stderr)
        return 1
    print("PR diff check passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
