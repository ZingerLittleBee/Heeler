#!/usr/bin/env python3

from __future__ import annotations

import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("check-pr-diff.py")
SPEC = importlib.util.spec_from_file_location("check_pr_diff", SCRIPT)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("Cannot load check-pr-diff.py")
CHECKER = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = CHECKER
SPEC.loader.exec_module(CHECKER)


class CommentLinesTests(unittest.TestCase):
    def test_swift_line_block_and_doc_comments(self) -> None:
        text = "let a = 1\n// note\n/// doc\n/* one\n two */\nlet b = 2\n"
        self.assertEqual(CHECKER.comment_lines("A.swift", text), {2, 3, 4, 5})

    def test_swift_nested_block_comment(self) -> None:
        text = "/* a /* b */ still */\nlet x = 1\n"
        self.assertEqual(CHECKER.comment_lines("A.swift", text), {1})

    def test_slashes_inside_strings_are_not_comments(self) -> None:
        text = 'let url = "https://example.com"\nlet s = """\n// not a comment\n"""\nlet t = "a\\"//b"\n'
        self.assertEqual(CHECKER.comment_lines("A.swift", text), set())

    def test_swift_extended_strings_and_interpolations_are_not_comments(self) -> None:
        text = (
            'let json = #"{"url":"https://example.com","path":"**/*.txt"}"#\n'
            'let nextLine = 1\n'
            'let raw = ##"inner "# // still string"##\n'
            'let multi = #"""\n// inside raw multiline\n"""#\n'
            'let interp = "prefix \\(dict["k"] ?? "https://example.com") suffix"\n'
            'let rawInterp = #"{"cwd":\\#(encode("file://" + dir))}"#\n'
            'let regex = #/^https:\\/\\/example\\.com/#\n'
        )
        self.assertEqual(CHECKER.comment_lines("A.swift", text), set())

    def test_trailing_comment_counts(self) -> None:
        self.assertEqual(CHECKER.comment_lines("a.js", "run(); // why\n"), {1})

    def test_js_template_literal_is_not_a_comment(self) -> None:
        self.assertEqual(CHECKER.comment_lines("a.ts", "const u = `http://x/${a}`;\n"), set())

    def test_js_template_interpolation_comment_is_flagged(self) -> None:
        self.assertEqual(CHECKER.comment_lines("a.ts", "const u = `a ${/* note */ x}`;\n"), {1})

    def test_js_regex_literal_and_non_nested_block_comment(self) -> None:
        text = (
            "const en = route === '/zh' ? '/' : route.replace(/^\\/zh\\//, '/');\n"
            "const ratio = a / b; // comment\n"
            "/* outer /* not nested */\n"
            "const after = 1;\n"
        )
        self.assertEqual(CHECKER.comment_lines("a.mjs", text), {2, 3})

    def test_shebang_and_swift_tools_version_pass(self) -> None:
        self.assertEqual(CHECKER.comment_lines("a.py", "#!/usr/bin/env python3\nx = 1\n"), set())
        self.assertEqual(CHECKER.comment_lines("a.sh", "#!/bin/sh\necho hi\n"), set())
        self.assertEqual(CHECKER.comment_lines("Package.swift", "// swift-tools-version: 6.0\n"), set())

    def test_python_comments_not_hashes_in_strings(self) -> None:
        text = 'x = "a # b"\ny = 2  # why\n'
        self.assertEqual(CHECKER.comment_lines("a.py", text), {2})

    def test_shell_comments_not_hashes_in_expansions(self) -> None:
        text = 'echo "${#arr[@]}" "$#"\nls # list\necho \'# quoted\'\necho "a \\" # still quoted"\n'
        self.assertEqual(CHECKER.comment_lines("a.sh", text), {2})

    def test_other_file_types_are_ignored(self) -> None:
        self.assertEqual(CHECKER.comment_lines("README.md", "# Title\n// text\n"), set())


class DiffTests(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="heeler-pr-diff-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "test@example.com")
        self.git("config", "user.name", "test")
        self.write("Sources/A.swift", "// existing\nlet a = 1\n")
        self.write("CHANGELOG.md", "# Changelog\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "base")
        self.git("checkout", "-q", "-b", "topic")

    def git(self, *args: str) -> None:
        subprocess.run(["git", *args], cwd=self.root, check=True, capture_output=True)

    def write(self, rel: str, content: str) -> None:
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")

    def commit(self) -> list[str]:
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "change")
        return CHECKER.check_diff(self.root, "main")

    def test_existing_comment_is_not_flagged(self) -> None:
        self.write("Sources/A.swift", "// existing\nlet a = 1\nlet b = 2\n")
        self.assertEqual(self.commit(), [])

    def test_added_comment_is_flagged_with_its_line(self) -> None:
        self.write("Sources/A.swift", "// existing\nlet a = 1\n// new\nlet b = 2\n")
        self.assertEqual(self.commit(), ["Sources/A.swift:3: added comment"])

    def test_edited_existing_comment_is_flagged(self) -> None:
        self.write("Sources/A.swift", "// changed\nlet a = 1\n")
        self.assertEqual(self.commit(), ["Sources/A.swift:1: added comment"])

    def test_new_file_comments_are_flagged(self) -> None:
        self.write("scripts/new.py", "x = 1  # why\n")
        self.assertEqual(self.commit(), ["scripts/new.py:1: added comment"])

    def test_fixtures_and_markdown_are_skipped(self) -> None:
        self.write("scripts/fixtures/a.sh", "# fixture\n")
        self.write("docs/a.md", "# Heading\n")
        self.assertEqual(self.commit(), [])

    def test_changelog_edit_is_flagged(self) -> None:
        self.write("CHANGELOG.md", "# Changelog\n- entry\n")
        self.assertEqual(
            self.commit(),
            ["CHANGELOG.md: leave it to the maintainer, who writes it at release time"],
        )

    def test_changelog_deletion_is_flagged(self) -> None:
        (self.root / "CHANGELOG.md").unlink()
        self.assertEqual(
            self.commit(),
            ["CHANGELOG.md: leave it to the maintainer, who writes it at release time"],
        )

    def test_clean_change_passes(self) -> None:
        self.write("Sources/B.swift", "let b = 2\n")
        self.assertEqual(self.commit(), [])


if __name__ == "__main__":
    unittest.main()
