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
JS_REGEX_KEYWORDS = {
    "return",
    "case",
    "throw",
    "in",
    "of",
    "typeof",
    "void",
    "delete",
    "yield",
    "await",
    "else",
    "do",
    "new",
}


def git(root: Path, *args: str) -> str:
    return subprocess.run(
        ["git", *args], cwd=root, check=True, capture_output=True, text=True
    ).stdout


def added_lines(root: Path, base: str) -> dict[str, set[int]]:
    diff = git(
        root,
        "-c",
        "core.quotepath=false",
        "diff",
        "-U0",
        "--no-color",
        "--diff-filter=AMR",
        "-M",
        f"{base}...HEAD",
    )
    added: dict[str, set[int]] = {}
    current: set[int] | None = None
    in_hunk = False
    for line in diff.splitlines():
        if line.startswith("diff --git "):
            current = None
            in_hunk = False
        elif not in_hunk and line.startswith("+++ "):
            path = line[4:]
            current = added.setdefault(path[2:], set()) if path.startswith("b/") else None
        elif current is not None:
            match = HUNK_RE.match(line)
            if match:
                in_hunk = True
                start = int(match.group(1))
                count = int(match.group(2)) if match.group(2) is not None else 1
                current.update(range(start, start + count))
    return added


def changelog_changed(root: Path, base: str) -> bool:
    output = git(root, "diff", "--name-only", f"{base}...HEAD", "--", "CHANGELOG.md")
    return bool(output.strip())


def c_like_comment_lines(text: str, *, is_swift: bool = False) -> set[int]:
    lines: set[int] = set()
    i, n, line = 0, len(text), 1
    block_depth = 0
    quote: tuple[str, str, bool] | None = None
    interp_stack: list[tuple[tuple[str, str, bool], int, str, str]] = []
    regex_ok = True
    while i < n:
        ch = text[i]
        two = text[i : i + 2]
        if block_depth:
            lines.add(line)
            if is_swift and two == "/*":
                block_depth += 1
                i += 2
            elif two == "*/":
                block_depth -= 1
                i += 2
            else:
                line += ch == "\n"
                i += 1
        elif quote is not None:
            close_delim, escape_prefix, is_multiline = quote
            if text.startswith(close_delim, i):
                quote = None
                i += len(close_delim)
                regex_ok = False
            elif is_swift and escape_prefix and text.startswith(escape_prefix + "(", i):
                interp_stack.append((quote, 1, "(", ")"))
                quote = None
                i += len(escape_prefix) + 1
                regex_ok = True
            elif not is_swift and close_delim == "`" and two == "${":
                interp_stack.append((quote, 1, "{", "}"))
                quote = None
                i += 2
                regex_ok = True
            elif escape_prefix and text.startswith(escape_prefix, i):
                step = len(escape_prefix)
                if i + step < n:
                    line += text[i + step] == "\n"
                    i += step + 1
                else:
                    i = n
            elif ch == "\n":
                line += 1
                i += 1
                if not is_multiline:
                    quote = None
                    regex_ok = True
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
        elif interp_stack and ch == interp_stack[-1][2]:
            saved_quote, depth, open_ch, close_ch = interp_stack[-1]
            interp_stack[-1] = (saved_quote, depth + 1, open_ch, close_ch)
            regex_ok = True
            i += 1
        elif interp_stack and ch == interp_stack[-1][3]:
            saved_quote, depth, open_ch, close_ch = interp_stack[-1]
            if depth == 1:
                interp_stack.pop()
                quote = saved_quote
            else:
                interp_stack[-1] = (saved_quote, depth - 1, open_ch, close_ch)
                regex_ok = close_ch == "}"
            i += 1
        elif is_swift and ch == "#":
            j = i
            while j < n and text[j] == "#":
                j += 1
            hashes = "#" * (j - i)
            if text.startswith('"""', j):
                quote = ('"""' + hashes, "\\" + hashes, True)
                i = j + 3
            elif j < n and text[j] == '"':
                quote = ('"' + hashes, "\\" + hashes, False)
                i = j + 1
            elif j < n and text[j] == "/":
                quote = ("/" + hashes, "", True)
                i = j + 1
            else:
                i = j
        elif is_swift and text.startswith('"""', i):
            quote = ('"""', "\\", True)
            i += 3
        elif (is_swift and ch == '"') or (not is_swift and ch in "\"'`"):
            quote = (ch, "\\", ch == "`")
            i += 1
        elif not is_swift and ch == "/" and regex_ok:
            j = i + 1
            in_class = False
            closed = False
            while j < n and text[j] != "\n":
                if text[j] == "\\" and j + 1 < n and text[j + 1] != "\n":
                    j += 2
                elif text[j] == "[":
                    in_class = True
                    j += 1
                elif text[j] == "]":
                    in_class = False
                    j += 1
                elif text[j] == "/" and not in_class:
                    i = j + 1
                    regex_ok = False
                    closed = True
                    break
                else:
                    j += 1
            if not closed:
                i += 1
                regex_ok = True
        elif ch in " \t\r\n":
            line += ch == "\n"
            i += 1
        elif not is_swift and (ch.isalpha() or ch in "_$"):
            j = i + 1
            while j < n and (text[j].isalnum() or text[j] in "_$"):
                j += 1
            regex_ok = text[i:j] in JS_REGEX_KEYWORDS
            i = j
        elif not is_swift and ch.isdigit():
            j = i + 1
            while j < n and (text[j].isalnum() or text[j] in "._"):
                j += 1
            regex_ok = False
            i = j
        else:
            if not is_swift:
                regex_ok = ch in "([{},;:=!?&|^~+-%<>*/"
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
        i = 0
        n = len(raw)
        while i < n:
            ch = raw[i]
            if quote:
                if quote == '"' and ch == "\\":
                    i += 2
                    previous = ""
                    continue
                if ch == quote:
                    quote = ""
            elif ch == "\\":
                i += 2
                previous = "\\"
                continue
            elif ch in "\"'":
                quote = ch
            elif ch == "#" and previous in " \t;|&(":
                lines.add(number)
                break
            previous = ch
            i += 1
    return lines


def comment_lines(path: str, text: str) -> set[int]:
    suffix = Path(path).suffix
    if suffix in C_LIKE:
        found = c_like_comment_lines(text, is_swift=suffix == ".swift")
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
    if changelog_changed(root, base):
        violations.append("CHANGELOG.md: leave it to the maintainer, who writes it at release time")
    added = added_lines(root, base)
    for path in sorted(added):
        if path == "CHANGELOG.md":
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
