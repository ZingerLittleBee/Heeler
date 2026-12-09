#!/usr/bin/env python3

from __future__ import annotations

import argparse
from dataclasses import dataclass
import os
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parent.parent

FORCE_UNWRAP_RE = re.compile(
    r"(?P<try_as>\b(?:try|as)!)|"
    r"(?P<bang>[A-Za-z0-9_\)\]\>])!(?!=)"
)

SWIFT_TOOLS_VERSION_RE = re.compile(
    r"^\s*//\s*swift-tools-version:\s*(\d+)(?:\.(\d+))?(?:\.(\d+))?\s*$"
)
SWIFT_V5_LANGUAGE_MODE_RE = re.compile(
    r"\.swiftLanguageMode\s*\(\s*\.v5\s*\)|\bswiftLanguageModes\s*:\s*\[[^\]]*\.v5\b"
)

HEELER_SSH_IMPORT_RE = re.compile(r"^\s*(?:@\w+\s+)*import\s+HeelerSSH\b", re.MULTILINE)
ALLOWED_HEELER_SSH_PREFIXES = (
    "Sources/Heeler/Transport/",
    "Packages/HeelerKit/Sources/HeelerTransport/",
)
ALLOWED_HEELER_SSH_FILES = frozenset({
    "Sources/Heeler/Pairing/SSHPairingConnector.swift",
})

PEM_PRIVATE_KEY_RE = re.compile(r"BEGIN\s+[A-Z0-9 ]*PRIVATE\s+KEY")
USER_DEFAULTS_SECRET_RE = re.compile(
    r"UserDefaults(?:\.\w+)?\.set\([^)]*(?:privateKey|sshPrivateKey|passphrase)",
    re.IGNORECASE,
)

UI_HOSTING_RE = re.compile(
    r"\b(?:UIWindow\s*\(|UIHostingController\s*\(|makeConfiguredTerminal\b)"
)
ALLOWED_UI_HOSTING_TEST_FILES = frozenset({
    "Tests/HeelerTests/BlockedCardStoreTests.swift",
})

SUITE_USERDEFAULTS_RE = re.compile(
    r"\b(?:UserDefaults(?:\s*\.\s*init)?|super\s*\.\s*init)\s*\(\s*suiteName\s*:"
    # Only an explicit nil token is allowed; a masked string does not qualify.
    r"(?!\s*nil\s*,?\s*\))"
)

TARGET_SOURCE_DIRS: dict[str, tuple[str, ...]] = {
    "Heeler": (
        "Sources/Heeler",
        "Sources/HeelerUsageCore",
    ),
    "HeelerNotificationService": (
        "Sources/HeelerNotificationService",
    ),
    "HeelerWidgets": (
        "Sources/HeelerWidgets",
        "Sources/HeelerUsageCore",
    ),
}

FLOATING_SPM_PIN_RE = re.compile(
    r"\.package\s*\([^)]*\b(?:from|branch|upToNextMajor|upToNextMinor)\s*:"
)

TYPE_IUO_PARAM_RE = re.compile(r":\s*(?:@\w+(?:\([^)]*\))?\s*)*[A-Z][A-Za-z0-9_.]*!\s*(?:[,)\n]|$)")


@dataclass(frozen=True)
class Violation:
    rule: str
    path: Path
    line: int
    message: str

    def render(self, root: Path) -> str:
        rel = self.path.relative_to(root) if self.path.is_relative_to(root) else self.path
        return f"{rel}:{self.line}: [{self.rule}] {self.message}"


CODE_TOKEN_RE = re.compile(r'[/#"]')
INTERP_CODE_TOKEN_RE = re.compile(r'[/#"\(\)]')
BLOCK_COMMENT_TOKEN_RE = re.compile(r"/\*|\*/")
SINGLE_STRING_TOKEN_RE = re.compile(r'[\\"\n]')
MULTI_STRING_TOKEN_RE = re.compile(r'\\|"""')
NON_NEWLINE_RE = re.compile(r"[^\n]")


def _mask_preserving_newlines(chunk: str) -> str:
    if "\n" not in chunk:
        return " " * len(chunk)
    return NON_NEWLINE_RE.sub(" ", chunk)


def strip_swift_comments_and_strings(text: str) -> str:
    out: list[str] = []
    i = 0
    n = len(text)
    mode = "code"
    block_depth = 0
    str_hashes = 0
    str_multiline = False
    regex_hashes = 0
    interp_stack: list[list[int | bool]] = []

    while i < n:
        if mode == "code":
            token_re = INTERP_CODE_TOKEN_RE if interp_stack else CODE_TOKEN_RE
            match = token_re.search(text, i)
            if match is None:
                out.append(text[i:])
                break
            pos = match.start()
            if pos > i:
                out.append(text[i:pos])
                i = pos
            ch = text[i]
            if ch == "/":
                nxt = text[i + 1 : i + 2]
                if nxt == "/":
                    nl = text.find("\n", i + 2)
                    if nl == -1:
                        out.append(" " * (n - i))
                        i = n
                    else:
                        out.append(" " * (nl - i))
                        out.append("\n")
                        i = nl + 1
                elif nxt == "*":
                    out.append("  ")
                    i += 2
                    block_depth = 1
                    mode = "block_comment"
                else:
                    out.append("/")
                    i += 1
            elif ch == "#" or ch == '"':
                j = i
                while j < n and text[j] == "#":
                    j += 1
                hashes = j - i
                if j < n and text[j] == '"':
                    is_triple = text[j : j + 3] == '"""'
                    if is_triple and (hashes == 0 or text[j + 3 : j + 4] in ("\n", "\r")):
                        str_multiline = True
                        open_len = hashes + 3
                    else:
                        str_multiline = False
                        open_len = hashes + 1
                    str_hashes = hashes
                    out.append(" " * open_len)
                    i += open_len
                    mode = "string"
                elif hashes > 0 and j < n and text[j] == "/":
                    regex_hashes = hashes
                    out.append(" " * (hashes + 1))
                    i += hashes + 1
                    mode = "regex"
                else:
                    out.append(text[i:j])
                    i = j
            elif ch == "(":
                interp_stack[-1][2] += 1
                out.append("(")
                i += 1
            elif ch == ")":
                if interp_stack[-1][2] == 0:
                    frame = interp_stack.pop()
                    str_hashes = int(frame[0])
                    str_multiline = bool(frame[1])
                    out.append(" ")
                    i += 1
                    mode = "string"
                else:
                    interp_stack[-1][2] -= 1
                    out.append(")")
                    i += 1
        elif mode == "block_comment":
            match = BLOCK_COMMENT_TOKEN_RE.search(text, i)
            if match is None:
                out.append(_mask_preserving_newlines(text[i:]))
                break
            pos = match.start()
            if pos > i:
                out.append(_mask_preserving_newlines(text[i:pos]))
            out.append("  ")
            i = match.end()
            if match.group(0) == "/*":
                block_depth += 1
            else:
                block_depth -= 1
                if block_depth == 0:
                    mode = "code"
        elif mode == "regex":
            closing = "/" + ("#" * regex_hashes)
            end = text.find(closing, i)
            if end == -1:
                out.append(_mask_preserving_newlines(text[i:]))
                break
            out.append(_mask_preserving_newlines(text[i:end]))
            out.append(" " * len(closing))
            i = end + len(closing)
            mode = "code"
        elif mode == "string":
            token_re = MULTI_STRING_TOKEN_RE if str_multiline else SINGLE_STRING_TOKEN_RE
            match = token_re.search(text, i)
            if match is None:
                out.append(_mask_preserving_newlines(text[i:]))
                break
            pos = match.start()
            if pos > i:
                out.append(_mask_preserving_newlines(text[i:pos]))
                i = pos
            tok = match.group(0)
            if tok == "\\":
                if text[i + 1 : i + 1 + str_hashes] == "#" * str_hashes:
                    after = i + 1 + str_hashes
                    if after < n and text[after] == "(":
                        out.append(" " * (str_hashes + 2))
                        i = after + 1
                        interp_stack.append([str_hashes, str_multiline, 0])
                        mode = "code"
                    elif after < n:
                        out.append(" " * (str_hashes + 1))
                        out.append("\n" if text[after] == "\n" else " ")
                        i = after + 1
                    else:
                        out.append(" " * (n - i))
                        i = n
                else:
                    out.append(" ")
                    i += 1
            elif str_multiline:
                if text[i + 3 : i + 3 + str_hashes] == "#" * str_hashes:
                    out.append(" " * (3 + str_hashes))
                    i += 3 + str_hashes
                    mode = "code"
                else:
                    out.append(" ")
                    i += 1
            elif tok == '"':
                if text[i + 1 : i + 1 + str_hashes] == "#" * str_hashes:
                    out.append(" " * (1 + str_hashes))
                    i += 1 + str_hashes
                    mode = "code"
                else:
                    out.append(" ")
                    i += 1
            else:
                out.append("\n")
                i += 1
                mode = "code"

    return "".join(out)


def production_swift_files(root: Path) -> list[Path]:
    files: list[Path] = []
    sources_dir = root / "Sources"
    if sources_dir.is_dir():
        files.extend(sorted(sources_dir.rglob("*.swift")))
    packages_dir = root / "Packages"
    if packages_dir.is_dir():
        for pkg_sources in sorted(packages_dir.glob("*/Sources")):
            if pkg_sources.is_dir():
                files.extend(sorted(pkg_sources.rglob("*.swift")))
    return files


def test_swift_files(root: Path) -> list[Path]:
    test_dirs = [root / "Tests", *(root / "Packages").glob("*/Tests")]
    return sorted(path for directory in test_dirs for path in directory.rglob("*.swift"))


def check_force_unwraps(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    for path in production_swift_files(root):
        raw = path.read_text(encoding="utf-8", errors="replace")
        cleaned = strip_swift_comments_and_strings(raw)
        lines = raw.splitlines()
        for match in FORCE_UNWRAP_RE.finditer(cleaned):
            if match.group("try_as"):
                lineno = cleaned.count("\n", 0, match.start()) + 1
                violations.append(
                    Violation(
                        "no-force-unwrap",
                        path,
                        lineno,
                        f"forbidden `{match.group('try_as')}` outside tests",
                    )
                )
            elif match.group("bang"):
                lineno = cleaned.count("\n", 0, match.start()) + 1
                line_text = lines[lineno - 1]
                col = match.end() - (cleaned.rfind("\n", 0, match.start()) + 1)
                prefix = line_text[:col]
                suffix = line_text[col:]
                if TYPE_IUO_PARAM_RE.search(prefix + suffix) and re.search(
                    r":\s*(?:@\w+(?:\([^)]*\))?\s*)*[A-Z][A-Za-z0-9_.]*!$", prefix
                ):
                    continue
                violations.append(
                    Violation(
                        "no-force-unwrap",
                        path,
                        lineno,
                        f"forbidden force unwrap outside tests: `{line_text.strip()}`",
                    )
                )
    return violations


def check_ssh_layer_boundary(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    scan_roots = [root / "Sources", root / "Packages" / "HeelerKit" / "Sources"]
    for scan_root in scan_roots:
        if not scan_root.is_dir():
            continue
        for path in sorted(scan_root.rglob("*.swift")):
            rel = path.relative_to(root).as_posix()
            if rel in ALLOWED_HEELER_SSH_FILES or rel.startswith(ALLOWED_HEELER_SSH_PREFIXES):
                continue
            raw = path.read_text(encoding="utf-8", errors="replace")
            if "HeelerSSH" not in raw:
                continue
            cleaned = strip_swift_comments_and_strings(raw)
            for match in HEELER_SSH_IMPORT_RE.finditer(cleaned):
                lineno = cleaned.count("\n", 0, match.start()) + 1
                violations.append(
                    Violation(
                        "ui-transport-boundary",
                        path,
                        lineno,
                        "UI and domain layers must depend on Transport, not import HeelerSSH",
                    )
                )
    return violations


def check_secrets(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    for path in production_swift_files(root):
        raw = path.read_text(encoding="utf-8", errors="replace")
        for match in PEM_PRIVATE_KEY_RE.finditer(raw):
            lineno = raw.count("\n", 0, match.start()) + 1
            violations.append(
                Violation(
                    "no-hardcoded-secrets",
                    path,
                    lineno,
                    "PEM private key material is forbidden in production sources",
                )
            )
        for match in USER_DEFAULTS_SECRET_RE.finditer(raw):
            lineno = raw.count("\n", 0, match.start()) + 1
            violations.append(
                Violation(
                    "no-hardcoded-secrets",
                    path,
                    lineno,
                    "private keys must be stored in Keychain, not UserDefaults",
                )
            )
    return violations


def check_dependency_pins(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    project_yml = root / "project.yml"
    if project_yml.is_file():
        lines = project_yml.read_text(encoding="utf-8").splitlines()
        in_packages = False
        pkg_name = ""
        pkg_url_line = 0
        pkg_has_exact = False
        pkg_is_remote = False
        for idx, line in enumerate(lines, 1):
            if re.match(r"^packages:\s*$", line):
                in_packages = True
                continue
            if in_packages and re.match(r"^[A-Za-z0-9_-]+:", line):
                if pkg_is_remote and not pkg_has_exact:
                    violations.append(
                        Violation(
                            "exact-dependency-pins",
                            project_yml,
                            pkg_url_line,
                            f"package `{pkg_name}` must use exactVersion or revision pin",
                        )
                    )
                in_packages = False
                continue
            if not in_packages:
                continue
            m_pkg = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
            if m_pkg:
                if pkg_is_remote and not pkg_has_exact:
                    violations.append(
                        Violation(
                            "exact-dependency-pins",
                            project_yml,
                            pkg_url_line,
                            f"package `{pkg_name}` must use exactVersion or revision pin",
                        )
                    )
                pkg_name = m_pkg.group(1)
                pkg_url_line = idx
                pkg_has_exact = False
                pkg_is_remote = False
            elif re.match(r"^\s+url:\s*", line):
                pkg_is_remote = True
                pkg_url_line = idx
            elif re.match(r"^\s+(?:exactVersion|revision):\s*", line):
                pkg_has_exact = True
            elif re.match(r"^\s+(?:from|branch|minVersion|majorVersion|minorVersion):\s*", line):
                violations.append(
                    Violation(
                        "exact-dependency-pins",
                        project_yml,
                        idx,
                        f"floating dependency spec in package `{pkg_name}` is forbidden",
                    )
                )
        if in_packages and pkg_is_remote and not pkg_has_exact:
            violations.append(
                Violation(
                    "exact-dependency-pins",
                    project_yml,
                    pkg_url_line,
                    f"package `{pkg_name}` must use exactVersion or revision pin",
                )
            )

    packages_dir = root / "Packages"
    if packages_dir.is_dir():
        for manifest in sorted(packages_dir.glob("*/Package.swift")):
            raw = manifest.read_text(encoding="utf-8")
            cleaned = strip_swift_comments_and_strings(raw)
            for match in FLOATING_SPM_PIN_RE.finditer(cleaned):
                lineno = cleaned.count("\n", 0, match.start()) + 1
                violations.append(
                    Violation(
                        "exact-dependency-pins",
                        manifest,
                        lineno,
                        "SwiftPM package dependencies must use exact version or revision pins",
                    )
                )
    return violations


def check_swift6_strict_concurrency(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    project_yml = root / "project.yml"
    if project_yml.is_file():
        text = project_yml.read_text(encoding="utf-8")
        if not re.search(r'^\s*SWIFT_VERSION:\s*"?6(?:\.0)?"?\s*$', text, re.MULTILINE):
            violations.append(
                Violation(
                    "swift6-strict-concurrency",
                    project_yml,
                    1,
                    "project.yml must set SWIFT_VERSION to 6.0",
                )
            )
        if not re.search(r"^\s*SWIFT_STRICT_CONCURRENCY:\s*complete\s*$", text, re.MULTILINE):
            violations.append(
                Violation(
                    "swift6-strict-concurrency",
                    project_yml,
                    1,
                    "project.yml must set SWIFT_STRICT_CONCURRENCY to complete",
                )
            )

    packages_dir = root / "Packages"
    if packages_dir.is_dir():
        for manifest in sorted(packages_dir.glob("*/Package.swift")):
            raw = manifest.read_text(encoding="utf-8")
            first_line = raw.splitlines()[0] if raw else ""
            tools_match = SWIFT_TOOLS_VERSION_RE.match(first_line)
            if tools_match is None or int(tools_match.group(1)) < 6:
                violations.append(
                    Violation(
                        "swift6-strict-concurrency",
                        manifest,
                        1,
                        "Package.swift must declare swift-tools-version >= 6.0",
                    )
                )
            cleaned = strip_swift_comments_and_strings(raw)
            for match in SWIFT_V5_LANGUAGE_MODE_RE.finditer(cleaned):
                lineno = cleaned.count("\n", 0, match.start()) + 1
                violations.append(
                    Violation(
                        "swift6-strict-concurrency",
                        manifest,
                        lineno,
                        "Package.swift must not opt down to Swift 5 language mode",
                    )
                )
    return violations


def target_sources_in_pbxproj(pbxproj: str, target: str) -> set[str]:
    target_matches = re.findall(
        r"^\s*[0-9A-F]{24} /\* " + re.escape(target) + r" \*/ = \{\s*isa = PBXNativeTarget;(.*?)^\s*\};",
        pbxproj,
        re.M | re.S,
    )
    if len(target_matches) != 1:
        raise ValueError(f"expected one PBXNativeTarget named {target}, found {len(target_matches)}")
    phases = re.search(r"buildPhases = \((.*?)\);", target_matches[0], re.S)
    phase_ids = re.findall(
        r"([0-9A-F]{24}) /\* Sources \*/",
        phases.group(1) if phases else "",
    )
    if len(phase_ids) != 1:
        raise ValueError(f"{target} must have exactly one Sources build phase")
    phase = re.search(
        r"^\s*" + phase_ids[0] + r" /\* Sources \*/ = \{\s*isa = PBXSourcesBuildPhase;(.*?)^\s*\};",
        pbxproj,
        re.M | re.S,
    )
    if phase is None:
        raise ValueError(f"{target} Sources build phase missing")
    return set(re.findall(r"/\* (.+?) in Sources \*/", phase.group(1)))


def check_project_source_membership(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    pbx_path = root / "Heeler.xcodeproj" / "project.pbxproj"
    if not pbx_path.is_file():
        return violations
    pbxproj = pbx_path.read_text(encoding="utf-8")
    for target, dirs in TARGET_SOURCE_DIRS.items():
        present_dirs = [root / d for d in dirs if (root / d).is_dir()]
        if not present_dirs:
            continue
        try:
            compiled = target_sources_in_pbxproj(pbxproj, target)
        except ValueError as err:
            violations.append(Violation("project-source-membership", pbx_path, 1, str(err)))
            continue
        for directory in present_dirs:
            for swift_file in sorted(directory.rglob("*.swift")):
                if swift_file.name not in compiled:
                    violations.append(
                        Violation(
                            "project-source-membership",
                            swift_file,
                            1,
                            f"not compiled into `{target}` in Heeler.xcodeproj; run `make generate`",
                        )
                    )
    return violations


def check_no_ui_hosting_in_unit_tests(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    tests_dir = root / "Tests" / "HeelerTests"
    if not tests_dir.is_dir():
        return violations
    for path in sorted(tests_dir.rglob("*.swift")):
        rel = path.relative_to(root).as_posix()
        if rel in ALLOWED_UI_HOSTING_TEST_FILES:
            continue
        raw = path.read_text(encoding="utf-8", errors="replace")
        cleaned = strip_swift_comments_and_strings(raw)
        for match in UI_HOSTING_RE.finditer(cleaned):
            lineno = cleaned.count("\n", 0, match.start()) + 1
            violations.append(
                Violation(
                    "no-ui-hosting-in-unit-tests",
                    path,
                    lineno,
                    f"HeelerTests must not host real UI (`{match.group(0).strip()}`)",
                )
            )
    return violations


def check_no_suite_userdefaults_in_tests(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    for path in test_swift_files(root):
        raw = path.read_text(encoding="utf-8", errors="replace")
        cleaned = strip_swift_comments_and_strings(raw)
        for match in SUITE_USERDEFAULTS_RE.finditer(cleaned):
            lineno = cleaned.count("\n", 0, match.start()) + 1
            violations.append(
                Violation(
                    "no-suite-userdefaults-in-tests",
                    path,
                    lineno,
                    "use InMemoryUserDefaults() instead of suite-named UserDefaults in tests",
                )
            )
    return violations


def check_plugin_helper_shared_sync(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    shared_root = root / "plugin" / "helper" / "shared"
    src_root = root / "plugin" / "src"
    if not shared_root.is_dir() or not src_root.is_dir():
        return violations
    for shared_file in sorted(shared_root.rglob("*.js")):
        rel = shared_file.relative_to(shared_root)
        src_file = src_root / rel
        if not src_file.is_file():
            violations.append(
                Violation(
                    "plugin-helper-shared-sync",
                    shared_file,
                    1,
                    f"missing plugin/src mirror for plugin/helper/shared/{rel.as_posix()}",
                )
            )
        elif shared_file.read_bytes() != src_file.read_bytes():
            violations.append(
                Violation(
                    "plugin-helper-shared-sync",
                    shared_file,
                    1,
                    f"plugin/helper/shared/{rel.as_posix()} diverged from plugin/src/{rel.as_posix()}",
                )
            )
    return violations


def check_activity_state_layering(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    for rel in ("plugin/src/activity-state.js", "plugin/helper/shared/activity-state.js"):
        path = root / rel
        if not path.is_file():
            continue
        raw = path.read_text(encoding="utf-8", errors="replace")
        for match in re.finditer(r"^\s*import\b[^\n]*activity-envelope\.js", raw, re.MULTILINE):
            lineno = raw.count("\n", 0, match.start()) + 1
            violations.append(
                Violation(
                    "activity-state-layering",
                    path,
                    lineno,
                    "activity-state.js must not import activity-envelope.js; put shared text helpers in display-text.js",
                )
            )
    return violations


def check_no_external_symlinks(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    skip_dirs = {".git", "build", ".ci", ".build", "DerivedData"}
    for current, dirs, files in os.walk(root):
        current_path = Path(current)
        dirs[:] = [d for d in dirs if d not in skip_dirs]
        for name in [*dirs, *files]:
            candidate = current_path / name
            if not candidate.is_symlink():
                continue
            target = candidate.resolve()
            if not target.is_relative_to(root):
                violations.append(
                    Violation(
                        "no-external-symlinks",
                        candidate,
                        1,
                        f"symlink escapes repository root: {candidate.readlink()}",
                    )
                )
    return violations


def check_changelog_released_placeholders(root: Path) -> list[Violation]:
    violations: list[Violation] = []
    changelog = root / "CHANGELOG.md"
    if not changelog.is_file():
        return violations
    in_released = False
    for lineno, line in enumerate(changelog.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
        if re.match(r"^##\s+\[(?!Unreleased\])", line):
            in_released = True
        if in_released and re.search(r"\bPR\s*#TBD\b|#TBD\b", line):
            violations.append(
                Violation(
                    "changelog-released-placeholders",
                    changelog,
                    lineno,
                    "released CHANGELOG section must not contain unresolved #TBD placeholder",
                )
            )
    return violations


def check_repository(root: Path) -> list[Violation]:
    root = root.resolve()
    violations: list[Violation] = []
    violations.extend(check_force_unwraps(root))
    violations.extend(check_ssh_layer_boundary(root))
    violations.extend(check_secrets(root))
    violations.extend(check_dependency_pins(root))
    violations.extend(check_swift6_strict_concurrency(root))
    violations.extend(check_project_source_membership(root))
    violations.extend(check_no_ui_hosting_in_unit_tests(root))
    violations.extend(check_no_suite_userdefaults_in_tests(root))
    violations.extend(check_plugin_helper_shared_sync(root))
    violations.extend(check_activity_state_layering(root))
    violations.extend(check_no_external_symlinks(root))
    violations.extend(check_changelog_released_placeholders(root))
    return violations


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=ROOT)
    root = parser.parse_args().root.resolve()
    violations = check_repository(root)
    for violation in violations:
        print(violation.render(root), file=sys.stderr)
    if violations:
        print(f"Swift invariant check failed with {len(violations)} violation(s).", file=sys.stderr)
        return 1
    print("Swift invariant check passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
