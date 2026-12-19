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
SWIFT_REGEX_KEYWORDS = {
    "return",
    "case",
    "throw",
    "in",
    "where",
    "if",
    "else",
    "while",
    "guard",
    "switch",
    "try",
    "await",
    "as",
    "is",
    "do",
    "repeat",
    "yield",
}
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
SHELL_DELIM_STOP = frozenset(" \t;&|<>()#")


def git(root: Path, *args: str) -> str:
    return subprocess.run(
        ["git", *args], cwd=root, check=True, capture_output=True, text=True
    ).stdout


def _should_check_path(path: str) -> bool:
    if path == "CHANGELOG.md":
        return False
    if any(part in f"/{path}" for part in SKIPPED_PARTS):
        return False
    return Path(path).suffix in C_LIKE | PYTHON | SHELL


def _parse_hunk_added_lines(diff: str) -> set[int]:
    lines: set[int] = set()
    for line in diff.splitlines():
        match = HUNK_RE.match(line)
        if match:
            start = int(match.group(1))
            count = int(match.group(2)) if match.group(2) is not None else 1
            lines.update(range(start, start + count))
    return lines


def added_lines(root: Path, base: str) -> dict[str, set[int]]:
    merge_base = git(root, "merge-base", base, "HEAD").strip()
    raw = git(
        root,
        "diff",
        "-z",
        "--name-status",
        "--diff-filter=AMR",
        "-M",
        merge_base,
        "HEAD",
    )
    tokens = raw.split("\0")
    added: dict[str, set[int]] = {}
    idx = 0
    while idx < len(tokens) and tokens[idx]:
        status = tokens[idx]
        idx += 1
        if status.startswith("R"):
            old_path = tokens[idx]
            new_path = tokens[idx + 1]
            idx += 2
            if not _should_check_path(new_path):
                continue
            diff = git(
                root,
                "diff",
                "-U0",
                "--no-color",
                f"{merge_base}:{old_path}",
                f"HEAD:{new_path}",
            )
            added[new_path] = _parse_hunk_added_lines(diff)
        else:
            path = tokens[idx]
            idx += 1
            if not _should_check_path(path):
                continue
            diff = git(
                root,
                "diff",
                "-U0",
                "--no-color",
                merge_base,
                "HEAD",
                "--",
                path,
            )
            added[path] = _parse_hunk_added_lines(diff)
    return added


def changelog_changed(root: Path, base: str) -> bool:
    output = git(root, "diff", "--name-only", f"{base}...HEAD", "--", "CHANGELOG.md")
    return bool(output.strip())


def _is_swift_multiline_open(text: str, pos: int) -> bool:
    n = len(text)
    while pos < n and text[pos] in " \t":
        pos += 1
    return pos < n and text[pos] in "\r\n"


def _scan_regex_literal(text: str, pos: int, *, is_swift: bool) -> int | None:
    n = len(text)
    if pos + 1 >= n:
        return None
    if is_swift and text[pos + 1] in " \t\r\n":
        return None
    j = pos + 1
    in_class = False
    last_escaped = False
    while j < n and text[j] not in "\r\n":
        if text[j] == "\\" and j + 1 < n and text[j + 1] not in "\r\n":
            j += 2
            last_escaped = True
        elif text[j] == "[":
            in_class = True
            j += 1
            last_escaped = False
        elif text[j] == "]":
            in_class = False
            j += 1
            last_escaped = False
        elif text[j] == "/" and not in_class:
            if is_swift and not last_escaped and text[j - 1] in " \t":
                return None
            return j + 1
        else:
            j += 1
            last_escaped = False
    return None


def _match_jsx_open(text: str, pos: int) -> tuple[bool, int] | None:
    n = len(text)
    if pos + 1 >= n or text[pos] != "<":
        return None
    if text[pos + 1] == ">":
        return (True, pos + 2)
    ch = text[pos + 1]
    if not (ch.isalpha() or ch in "_$"):
        return None
    j = pos + 2
    while j < n and (text[j].isalnum() or text[j] in "_$.-"):
        j += 1
    if j >= n:
        return None
    nxt = text[j]
    if nxt == "<":
        depth = 1
        k = j + 1
        while k < n and depth > 0:
            if text[k] == "<":
                depth += 1
            elif text[k] == ">":
                depth -= 1
            elif text[k] == "\n":
                return None
            k += 1
        if depth != 0 or k >= n:
            return None
        j = k
        nxt = text[j]
    if nxt == ">" or (nxt == "/" and j + 1 < n and text[j + 1] == ">"):
        return (False, j)
    if nxt in " \t\r\n":
        k = j
        while k < n and text[k] in " \t\r\n":
            k += 1
        if k < n and text.startswith("extends", k) and (
            k + 7 >= n or not (text[k + 7].isalnum() or text[k + 7] in "_$")
        ):
            return None
        return (False, j)
    return None


def c_like_comment_lines(
    text: str, *, is_swift: bool = False, is_tsx: bool = False
) -> set[int]:
    lines: set[int] = set()
    i, n, line = 0, len(text), 1
    block_depth = 0
    quote: tuple[str, str, bool] | None = None
    interp_stack: list[tuple[str, object, int, str, str]] = []
    jsx_mode = ""
    jsx_stack: list[str] = []
    regex_ok = True
    keywords = SWIFT_REGEX_KEYWORDS if is_swift else JS_REGEX_KEYWORDS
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
                interp_stack.append(("quote", quote, 1, "(", ")"))
                quote = None
                i += len(escape_prefix) + 1
                regex_ok = True
            elif not is_swift and close_delim == "`" and two == "${":
                interp_stack.append(("quote", quote, 1, "{", "}"))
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
        elif jsx_mode == "text":
            if ch == "\n":
                line += 1
                i += 1
            elif ch == "{":
                interp_stack.append(("jsx", "text", 1, "{", "}"))
                jsx_mode = ""
                regex_ok = True
                i += 1
            elif two == "</":
                j = i + 2
                while j < n and text[j] != ">":
                    line += text[j] == "\n"
                    j += 1
                i = j + 1 if j < n else n
                jsx_mode = jsx_stack.pop() if jsx_stack else ""
                if jsx_mode == "":
                    regex_ok = False
            elif ch == "<":
                matched = _match_jsx_open(text, i)
                if matched is not None:
                    is_fragment, next_i = matched
                    jsx_stack.append("text")
                    jsx_mode = "text" if is_fragment else "tag"
                    i = next_i
                else:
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
        elif jsx_mode == "tag" and two == "/>":
            i += 2
            jsx_mode = jsx_stack.pop() if jsx_stack else ""
            if jsx_mode == "":
                regex_ok = False
        elif jsx_mode == "tag" and ch == ">":
            jsx_mode = "text"
            i += 1
        elif jsx_mode == "tag" and ch == "{":
            interp_stack.append(("jsx", "tag", 1, "{", "}"))
            jsx_mode = ""
            regex_ok = True
            i += 1
        elif interp_stack and ch == interp_stack[-1][3]:
            kind, saved, depth, open_ch, close_ch = interp_stack[-1]
            interp_stack[-1] = (kind, saved, depth + 1, open_ch, close_ch)
            regex_ok = True
            i += 1
        elif interp_stack and ch == interp_stack[-1][4]:
            kind, saved, depth, open_ch, close_ch = interp_stack[-1]
            if depth == 1:
                interp_stack.pop()
                if kind == "quote":
                    quote = saved
                else:
                    jsx_mode = str(saved)
            else:
                interp_stack[-1] = (kind, saved, depth - 1, open_ch, close_ch)
                regex_ok = close_ch == "}"
            i += 1
        elif is_tsx and jsx_mode == "" and ch == "<" and regex_ok:
            matched = _match_jsx_open(text, i)
            if matched is not None:
                is_fragment, next_i = matched
                jsx_stack.append("")
                jsx_mode = "text" if is_fragment else "tag"
                i = next_i
            else:
                regex_ok = True
                i += 1
        elif is_swift and ch == "#":
            j = i
            while j < n and text[j] == "#":
                j += 1
            hashes = "#" * (j - i)
            if text.startswith('"""', j) and _is_swift_multiline_open(text, j + 3):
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
        elif is_swift and text.startswith('"""', i) and _is_swift_multiline_open(text, i + 3):
            quote = ('"""', "\\", True)
            i += 3
        elif (is_swift and ch == '"') or (not is_swift and ch in "\"'`"):
            quote = (ch, "\\", ch == "`")
            i += 1
        elif ch == "/" and regex_ok:
            end_i = _scan_regex_literal(text, i, is_swift=is_swift)
            if end_i is not None:
                i = end_i
                regex_ok = False
            else:
                i += 1
                regex_ok = True
        elif ch in " \t\r\n":
            line += ch == "\n"
            i += 1
        elif ch.isalpha() or ch in "_$":
            j = i + 1
            while j < n and (text[j].isalnum() or text[j] in "_$"):
                j += 1
            regex_ok = text[i:j] in keywords
            i = j
        elif ch.isdigit():
            j = i + 1
            while j < n and (text[j].isalnum() or text[j] in "._"):
                j += 1
            regex_ok = False
            i = j
        else:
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


def _parse_heredoc_delim(raw: str, pos: int) -> tuple[str, bool, int] | None:
    n = len(raw)
    if pos < n and raw[pos] == "<":
        return None
    strip_tabs = False
    if pos < n and raw[pos] == "-":
        strip_tabs = True
        pos += 1
    while pos < n and raw[pos] in " \t":
        pos += 1
    if pos >= n or raw[pos] in SHELL_DELIM_STOP:
        return None
    parts: list[str] = []
    quoted = False
    while pos < n and raw[pos] not in SHELL_DELIM_STOP:
        ch = raw[pos]
        if ch == "'":
            quoted = True
            end = raw.find("'", pos + 1)
            if end == -1:
                return None
            parts.append(raw[pos + 1 : end])
            pos = end + 1
        elif ch == '"':
            quoted = True
            pos += 1
            while pos < n and raw[pos] != '"':
                if raw[pos] == "\\" and pos + 1 < n:
                    parts.append(raw[pos + 1])
                    pos += 2
                else:
                    parts.append(raw[pos])
                    pos += 1
            if pos >= n:
                return None
            pos += 1
        elif ch == "\\":
            quoted = True
            if pos + 1 < n:
                parts.append(raw[pos + 1])
                pos += 2
            else:
                pos += 1
        else:
            parts.append(ch)
            pos += 1
    delim = "".join(parts)
    if not delim or (not quoted and delim.isdigit()):
        return None
    return (delim, strip_tabs, pos)


def shell_comment_lines(text: str) -> set[int]:
    lines: set[int] = set()
    quote = ""
    cmd_sub_stack: list[tuple[str, int]] = []
    pending_heredocs: list[tuple[str, bool]] = []
    active_heredoc: tuple[str, bool] | None = None
    for number, raw in enumerate(text.splitlines(), start=1):
        if active_heredoc is not None:
            delim, strip_tabs = active_heredoc
            candidate = raw.lstrip("\t") if strip_tabs else raw
            if candidate == delim:
                active_heredoc = pending_heredocs.pop(0) if pending_heredocs else None
            continue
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
                if quote == '"' and ch == "$" and i + 1 < n and raw[i + 1] == "(":
                    cmd_sub_stack.append((quote, 1))
                    quote = ""
                    i += 2
                    previous = "("
                    continue
                if ch == quote:
                    quote = ""
            elif ch == "\\":
                i += 2
                previous = "\\"
                continue
            elif cmd_sub_stack and ch == "(":
                outer_quote, depth = cmd_sub_stack[-1]
                cmd_sub_stack[-1] = (outer_quote, depth + 1)
            elif cmd_sub_stack and ch == ")":
                outer_quote, depth = cmd_sub_stack[-1]
                if depth == 1:
                    cmd_sub_stack.pop()
                    quote = outer_quote
                else:
                    cmd_sub_stack[-1] = (outer_quote, depth - 1)
            elif ch in "\"'":
                quote = ch
            elif ch == "<" and i + 1 < n and raw[i + 1] == "<":
                parsed = _parse_heredoc_delim(raw, i + 2)
                if parsed is not None:
                    delim, strip_tabs, next_i = parsed
                    pending_heredocs.append((delim, strip_tabs))
                    i = next_i
                    previous = ""
                    continue
                if i + 2 < n and raw[i + 2] == "<":
                    i += 3
                    previous = "<"
                    continue
            elif ch == "#" and previous in " \t;|&(":
                lines.add(number)
                break
            previous = ch
            i += 1
        if not quote and pending_heredocs and active_heredoc is None:
            active_heredoc = pending_heredocs.pop(0)
    return lines


def comment_lines(path: str, text: str) -> set[int]:
    suffix = Path(path).suffix
    if suffix in C_LIKE:
        found = c_like_comment_lines(
            text, is_swift=suffix == ".swift", is_tsx=suffix == ".tsx"
        )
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
        if not _should_check_path(path):
            continue
        file = root / path
        if not file.is_file():
            violations.append(f"{path}: changed file missing from working tree")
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
