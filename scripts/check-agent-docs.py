#!/usr/bin/env python3

from __future__ import annotations

import argparse
from dataclasses import dataclass
import html
from pathlib import Path
import re
import sys
import unicodedata
from urllib.parse import unquote, urlsplit


ROOT = Path(__file__).resolve().parent.parent
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})")
INLINE_LINK = re.compile(r"!?\[(?:\\.|[^\]\\])*\]\(")
REFERENCE = re.compile(r"^ {0,3}\[[^\]]+\]:[ \t]*", re.MULTILINE)
INLINE_CODE = re.compile(r"(`+)(?!`)([\s\S]*?)(?<!`)\1(?!`)")
CODE_LINES = re.compile(r"L\d+(?:-L?\d+)?")
EXTERNAL = re.compile(r"^[a-z][a-z0-9+.-]*:", re.IGNORECASE)
MAKE_COMMAND = re.compile(r"(?:^|(?:&&|\|\||[;&|])\s*)make\s+([^\n;&|]+)")
SCRIPTS_REF = re.compile(r"(?<![A-Za-z0-9_./~$-])(scripts/[A-Za-z0-9_./-]+)")

KNOWN_REPO_ROOT_DIRS = frozenset({
    ".agents",
    ".github",
    "Packages",
    "Sources",
    "Tests",
    "adhoc-host",
    "ci_scripts",
    "docs",
    "docs-site",
    "integrations",
    "landing",
    "output",
    "plugin",
    "relay",
    "scripts",
    "site-redirects",
})

IGNORED_ROOT_DIRS = frozenset({
    ".build",
    ".ci",
    ".claude",
    ".git",
    ".local",
    ".testloop",
    "DerivedData",
    "build",
    "node_modules",
})

REPO_ROOT_FILES = frozenset({
    "AGENTS.md",
    "CHANGELOG.md",
    "CONTRIBUTING.md",
    "Heeler.xcodeproj",
    "LICENSE",
    "Makefile",
    "PRIVACY.md",
    "README.md",
    "lefthook.yml",
    "project.yml",
})

PLACEHOLDER_CHARS = frozenset("<>{}*…$")


@dataclass(frozen=True)
class Pointer:
    line: int
    target: str


@dataclass(frozen=True)
class Diagnostic:
    source: Path
    line: int
    message: str

    def render(self, root: Path) -> str:
        resolved_root = root.resolve()
        source = self.source.resolve() if self.source.exists() else self.source
        if source.is_relative_to(resolved_root):
            rel = source.relative_to(resolved_root)
        elif self.source.is_relative_to(root):
            rel = self.source.relative_to(root)
        else:
            rel = self.source
        return f"{rel.as_posix()}:{self.line}: {self.message}"


def mask_code(text: str, *, inline: bool = True) -> str:
    lines = []
    fence_character = ""
    fence_length = 0
    for line in text.splitlines(keepends=True):
        marker = FENCE.match(line)
        if fence_character:
            if marker and marker[1][0] == fence_character and len(marker[1]) >= fence_length:
                if not line[marker.end():].strip():
                    fence_character = ""
            lines.append(re.sub(r"[^\n]", " ", line))
        elif marker:
            fence_character = marker[1][0]
            fence_length = len(marker[1])
            lines.append(re.sub(r"[^\n]", " ", line))
        else:
            lines.append(line)
    masked = "".join(lines)
    masked = re.sub(r"<!--[\s\S]*?-->", lambda match: re.sub(r"[^\n]", " ", match[0]), masked)
    if inline:
        masked = INLINE_CODE.sub(
            lambda match: re.sub(r"[^\n]", " ", match[0]), masked,
        )
    return masked


def destination(text: str, start: int) -> str | None:
    cursor = start
    while cursor < len(text) and text[cursor].isspace():
        cursor += 1
    if cursor == len(text):
        return None
    if text[cursor] == "<":
        end = text.find(">", cursor + 1)
        return text[cursor + 1:end] if end != -1 else None
    depth = 0
    characters = []
    while cursor < len(text):
        character = text[cursor]
        if character == "\\" and cursor + 1 < len(text):
            cursor += 1
            characters.append(text[cursor])
        elif character == "(":
            depth += 1
            characters.append(character)
        elif character == ")":
            if depth == 0:
                break
            depth -= 1
            characters.append(character)
        elif character.isspace() and depth == 0:
            break
        else:
            characters.append(character)
        cursor += 1
    return "".join(characters)


def pointers(text: str) -> list[Pointer]:
    masked = mask_code(text)
    result = []
    for match in [*INLINE_LINK.finditer(masked), *REFERENCE.finditer(masked)]:
        target = destination(masked, match.end())
        if target is not None:
            result.append(Pointer(masked.count("\n", 0, match.start()) + 1, html.unescape(target)))
    return sorted(result, key=lambda pointer: pointer.line)


def heading_slug(text: str) -> str:
    text = re.sub(r"!?\[([^\]]+)\]\([^)]*\)", r"\1", text)
    text = re.sub(r"\[([^\]]+)\]\[[^\]]*\]", r"\1", text)
    text = re.sub(r"<[^>]*>", "", text)
    text = html.unescape(text).replace("`", "").lower()
    text = "".join(
        character for character in text
        if character in "_- " or unicodedata.category(character)[0] in "LNM"
    )
    return text.replace(" ", "-")


def anchors(text: str) -> set[str]:
    masked = mask_code(text, inline=False)
    result = set(re.findall(r"<a\b[^>]*\b(?:id|name)=[\"']([^\"']+)[\"']", masked, re.IGNORECASE))
    heading_ids = set()
    lines = masked.splitlines()
    for index, line in enumerate(lines):
        heading = re.match(r"^ {0,3}#{1,6}[ \t]+(.+?)\s*#*\s*$", line)
        value = heading[1] if heading else None
        if value is None and index + 1 < len(lines) and line.strip():
            if re.fullmatch(r" {0,3}(?:=+|-+)[ \t]*", lines[index + 1]):
                value = line.strip()
        if value is None:
            continue
        slug = heading_slug(value)
        candidate = slug
        suffix = 0
        while candidate in heading_ids:
            suffix += 1
            candidate = f"{slug}-{suffix}"
        heading_ids.add(candidate)
        result.add(candidate)
    return result


def navigation_sources(root: Path) -> list[Path]:
    roots = [path for path in (root / "AGENTS.md", root / "CONTRIBUTING.md") if path.exists()]
    return [*roots, *sorted(root.glob(".agents/skills/**/*.md"))]


def parse_makefile_targets(root: Path) -> set[str] | None:
    makefile = root / "Makefile"
    if not makefile.is_file():
        return None
    targets: set[str] = set()
    for line in makefile.read_text(encoding="utf-8", errors="replace").splitlines():
        if not line or line[0].isspace() or line.startswith("#"):
            continue
        phony = re.match(r"^\.PHONY\s*:\s*(.+)$", line)
        if phony:
            for item in phony.group(1).split():
                if not item.startswith("$"):
                    targets.add(item)
            continue
        rule = re.match(r"^([A-Za-z0-9_./ -]+?)\s*:(?![=:])(.*)$", line)
        if not rule:
            continue
        if re.match(r"^\s*[A-Za-z0-9_]+\s*[:+?]?=", rule.group(2)):
            continue
        for name in rule.group(1).split():
            if not name.startswith(".") and not name.startswith("$"):
                targets.add(name)
    return targets


def repo_root_dir_pattern(root: Path) -> re.Pattern[str]:
    dirs = set(KNOWN_REPO_ROOT_DIRS)
    if root.is_dir():
        for entry in root.iterdir():
            if entry.is_dir() and entry.name not in IGNORED_ROOT_DIRS:
                dirs.add(entry.name)
    alternatives = "|".join(re.escape(name) for name in sorted(dirs, key=len, reverse=True))
    return re.compile(rf"(?<![A-Za-z0-9_./~$-])((?:{alternatives})/[A-Za-z0-9_./-]*)")


def has_placeholder(value: str) -> bool:
    return any(ch in PLACEHOLDER_CHARS for ch in value) or "..." in value


def validate_repo_path(root: Path, source: Path, lineno: int, ref: str) -> Diagnostic | None:
    cleaned = ref.rstrip(".")
    if not cleaned or has_placeholder(cleaned):
        return None
    target = (root / cleaned).resolve()
    if not target.is_relative_to(root):
        return Diagnostic(source, lineno, f"repo path escapes repository: {cleaned}")
    if not target.exists():
        return Diagnostic(source, lineno, f"missing repo path: {cleaned}")
    return None


def check_inline_code_references(
    root: Path,
    source: Path,
    text: str,
    make_targets: set[str] | None,
    repo_dir_re: re.Pattern[str],
) -> list[Diagnostic]:
    problems: list[Diagnostic] = []
    masked = mask_code(text, inline=False)
    for span_match in INLINE_CODE.finditer(masked):
        raw_span = span_match.group(2)
        span_start = span_match.start(2)
        for cmd_match in MAKE_COMMAND.finditer(raw_span):
            lineno = masked.count("\n", 0, span_start + cmd_match.start()) + 1
            tokens = cmd_match.group(1).split()
            idx = 0
            while idx < len(tokens):
                tok = tokens[idx]
                if tok in ("-C", "-f", "-j", "-l", "-I", "-o", "-W"):
                    idx += 2
                    continue
                if tok.startswith("-") or "=" in tok:
                    idx += 1
                    continue
                target = tok.rstrip(".,;:)")
                if target and not has_placeholder(target):
                    if make_targets is None:
                        problems.append(Diagnostic(source, lineno, f"missing Makefile for target: make {target}"))
                    elif target not in make_targets:
                        problems.append(Diagnostic(source, lineno, f"unknown Makefile target: make {target}"))
                break

        seen_offsets: set[int] = set()
        for ref_match in SCRIPTS_REF.finditer(raw_span):
            offset = span_start + ref_match.start(1)
            seen_offsets.add(offset)
            lineno = masked.count("\n", 0, offset) + 1
            diag = validate_repo_path(root, source, lineno, ref_match.group(1))
            if diag is not None:
                problems.append(diag)

        stripped = raw_span.strip()
        if stripped in REPO_ROOT_FILES:
            lineno = masked.count("\n", 0, span_start) + 1
            diag = validate_repo_path(root, source, lineno, stripped)
            if diag is not None:
                problems.append(diag)
            continue

        for path_match in repo_dir_re.finditer(raw_span):
            offset = span_start + path_match.start(1)
            if offset in seen_offsets:
                continue
            lineno = masked.count("\n", 0, offset) + 1
            diag = validate_repo_path(root, source, lineno, path_match.group(1))
            if diag is not None:
                problems.append(diag)
    return problems


def parse_frontmatter(text: str) -> tuple[dict[str, tuple[str, int]] | None, str | None]:
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return None, "SKILL.md must start with YAML frontmatter (`---`)"
    end_index = None
    for idx in range(1, len(lines)):
        if lines[idx].strip() == "---":
            end_index = idx
            break
    if end_index is None:
        return None, "SKILL.md YAML frontmatter is missing closing `---`"
    fields: dict[str, tuple[str, int]] = {}
    idx = 1
    while idx < end_index:
        line = lines[idx]
        if not line.strip() or line.lstrip().startswith("#"):
            idx += 1
            continue
        match = re.match(r"^([A-Za-z0-9_-]+)\s*:\s*(.*)$", line)
        if not match:
            idx += 1
            continue
        key = match.group(1)
        raw_value = match.group(2).strip()
        lineno = idx + 1
        idx += 1
        if raw_value in ("|", ">", "|-", ">-", "|+", ">+"):
            block_lines: list[str] = []
            while idx < end_index and (lines[idx].startswith((" ", "\t")) or not lines[idx].strip()):
                block_lines.append(lines[idx].strip())
                idx += 1
            value = " ".join(part for part in block_lines if part).strip()
        else:
            if len(raw_value) >= 2 and raw_value[0] == raw_value[-1] and raw_value[0] in ("'", '"'):
                raw_value = raw_value[1:-1]
            cont_lines = [raw_value] if raw_value else []
            while idx < end_index and lines[idx].startswith((" ", "\t")):
                cont_lines.append(lines[idx].strip())
                idx += 1
            value = " ".join(part for part in cont_lines if part).strip()
        fields[key] = (value, lineno)
    return fields, None


def check_skills(root: Path) -> list[Diagnostic]:
    problems: list[Diagnostic] = []
    agents_skills = root / ".agents" / "skills"
    claude_skills = root / ".claude" / "skills"
    if agents_skills.is_dir():
        for skill_dir in sorted(agents_skills.iterdir()):
            if skill_dir.name.startswith(".") or not skill_dir.is_dir():
                continue
            skill_md = skill_dir / "SKILL.md"
            if not skill_md.is_file():
                problems.append(Diagnostic(skill_md, 1, f"missing SKILL.md in `.agents/skills/{skill_dir.name}`"))
                continue
            try:
                text = skill_md.read_text(encoding="utf-8")
            except (OSError, UnicodeError) as error:
                problems.append(Diagnostic(skill_md, 1, f"cannot read SKILL.md: {error}"))
                continue
            fields, error = parse_frontmatter(text)
            if error is not None or fields is None:
                problems.append(Diagnostic(skill_md, 1, error or "invalid SKILL.md frontmatter"))
                continue
            name_entry = fields.get("name")
            if name_entry is None or not name_entry[0]:
                problems.append(Diagnostic(skill_md, 1, "SKILL.md frontmatter must declare a non-empty `name`"))
            elif name_entry[0] != skill_dir.name:
                problems.append(
                    Diagnostic(
                        skill_md,
                        name_entry[1],
                        f"SKILL.md frontmatter `name` (`{name_entry[0]}`) must match directory name (`{skill_dir.name}`)",
                    )
                )
            desc_entry = fields.get("description")
            if desc_entry is None or not desc_entry[0]:
                line = desc_entry[1] if desc_entry is not None else 1
                problems.append(Diagnostic(skill_md, line, "SKILL.md frontmatter must declare a non-empty `description`"))

        if not claude_skills.is_symlink():
            problems.append(Diagnostic(claude_skills, 1, "`.claude/skills` must be a symlink to `../.agents/skills`"))
        else:
            link_target = claude_skills.readlink()
            if link_target.as_posix() != "../.agents/skills" or claude_skills.resolve() != agents_skills.resolve():
                problems.append(
                    Diagnostic(
                        claude_skills,
                        1,
                        f"`.claude/skills` must point to `../.agents/skills` (got `{link_target.as_posix()}`)",
                    )
                )
    elif claude_skills.is_symlink() or claude_skills.exists():
        problems.append(Diagnostic(claude_skills, 1, "`.claude/skills` exists without `.agents/skills`"))
    return problems


def check_repository(root: Path) -> list[Diagnostic]:
    root = root.resolve()
    sources = navigation_sources(root)
    selected = {source.resolve() for source in sources}
    make_targets = parse_makefile_targets(root)
    repo_dir_re = repo_root_dir_pattern(root)
    problems = check_skills(root)

    anchor_cache: dict[Path, set[str]] = {}
    for source in sources:
        if not source.resolve().is_relative_to(root):
            problems.append(Diagnostic(source, 1, "navigation document resolves outside the repository"))
            continue
        try:
            text = source.read_text(encoding="utf-8")
        except (OSError, UnicodeError) as error:
            problems.append(Diagnostic(source, 1, f"cannot read navigation document: {error}"))
            continue
        for pointer in pointers(text):
            if EXTERNAL.match(pointer.target) or pointer.target.startswith("//"):
                continue
            try:
                parts = urlsplit(pointer.target)
            except ValueError:
                problems.append(Diagnostic(source, pointer.line, f"invalid local link: {pointer.target}"))
                continue
            path = unquote(parts.path)
            if path.startswith("/"):
                target = (root / path.lstrip("/")).resolve()
            else:
                target = (source.parent / path).resolve() if path else source.resolve()
            if not target.is_relative_to(root):
                problems.append(Diagnostic(source, pointer.line, f"local link escapes repository: {pointer.target}"))
            elif not target.exists():
                problems.append(Diagnostic(source, pointer.line, f"missing local link target: {pointer.target}"))
            elif parts.fragment and target in selected and target.suffix.lower() == ".md":
                fragment = unquote(parts.fragment)
                if CODE_LINES.fullmatch(fragment):
                    continue
                if target not in anchor_cache:
                    try:
                        anchor_cache[target] = anchors(target.read_text(encoding="utf-8"))
                    except (OSError, UnicodeError) as error:
                        problems.append(Diagnostic(source, pointer.line, f"cannot read link target {pointer.target}: {error}"))
                        continue
                if fragment not in anchor_cache[target]:
                    problems.append(Diagnostic(source, pointer.line, f"missing Markdown anchor: {pointer.target}"))
        problems.extend(check_inline_code_references(root, source, text, make_targets, repo_dir_re))
    return problems


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Check agent navigation links, doc references, and skill definitions."
    )
    parser.add_argument("--root", type=Path, default=ROOT, help="repository root (defaults to this script's repository)")
    root = parser.parse_args().root.resolve()
    problems = check_repository(root)
    for problem in problems:
        print(problem.render(root), file=sys.stderr)
    if problems:
        print(f"Agent documentation check failed with {len(problems)} problem(s).", file=sys.stderr)
        return 1
    print(f"Agent documentation check passed ({len(navigation_sources(root))} navigation documents).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
