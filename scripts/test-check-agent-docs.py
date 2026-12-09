#!/usr/bin/env python3

from __future__ import annotations

import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("check-agent-docs.py")
SPEC = importlib.util.spec_from_file_location("check_agent_docs", SCRIPT)
if SPEC is None or SPEC.loader is None:
    raise RuntimeError("Cannot load the agent documentation checker")
CHECKER = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = CHECKER
SPEC.loader.exec_module(CHECKER)


class AgentDocumentationTests(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory(prefix="heeler-agent-docs-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.write("AGENTS.md", "# Agent guide\n")
        self.write("CONTRIBUTING.md", "# Contributing\n")

    def write(self, name: str, content: str) -> Path:
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        return path

    def write_skill(
        self,
        name: str,
        body: str = "# Demo\n",
        *,
        frontmatter: str | None = None,
        link_claude: bool = True,
    ) -> Path:
        if frontmatter is None:
            frontmatter = f"---\nname: {name}\ndescription: Run the {name} workflow.\n---\n\n"
        path = self.write(f".agents/skills/{name}/SKILL.md", frontmatter + body)
        if link_claude:
            claude_skills = self.root / ".claude" / "skills"
            if not claude_skills.exists() and not claude_skills.is_symlink():
                claude_skills.parent.mkdir(parents=True, exist_ok=True)
                claude_skills.symlink_to("../.agents/skills")
        return path

    def check(self) -> list:
        return CHECKER.check_repository(self.root)

    def test_vestigial_docs_agents_and_docs_adr_are_not_scanned(self) -> None:
        self.write("docs/adr/0017-one.md", "# One\n")
        self.write("docs/adr/17-two.md", "# Two\n")
        self.write("docs/agents/map.md", "# Map\n\n[Broken](missing.swift)\n")
        self.assertEqual(self.check(), [])

    def test_missing_file_reports_the_navigation_source_and_line(self) -> None:
        self.write_skill("demo", "# Demo\n\n[Transport](../../../Sources/Transport.swift)\n")
        problems = self.check()
        self.assertEqual(len(problems), 1)
        self.assertEqual(
            problems[0].render(self.root),
            ".agents/skills/demo/SKILL.md:8: missing local link target: ../../../Sources/Transport.swift",
        )

    def test_missing_heading_reports_the_pointer_line(self) -> None:
        self.write("AGENTS.md", "# Agent guide\n[Tests](CONTRIBUTING.md#testing)\n")
        problems = self.check()
        self.assertEqual(len(problems), 1)
        self.assertEqual(problems[0].line, 2)
        self.assertIn("missing Markdown anchor: CONTRIBUTING.md#testing", problems[0].message)

    def test_valid_headings_duplicate_slugs_and_explicit_anchors(self) -> None:
        self.write("Makefile", ".PHONY: test\ntest:\n\t@true\n")
        self.write_skill("demo")
        self.write(
            ".agents/skills/demo/references/testing.md",
            """# Testing
## Run `make test`!
## Run `make test`!
## 中文检查
Setext heading
--------------
<a id="native-checks"></a>
""",
        )
        self.write(
            "AGENTS.md",
            """# Agent guide
[Method](.agents/skills/demo/references/testing.md#run-make-test)
[Repeat](.agents/skills/demo/references/testing.md#run-make-test-1)
[Unicode](.agents/skills/demo/references/testing.md#%E4%B8%AD%E6%96%87%E6%A3%80%E6%9F%A5)
[Setext](.agents/skills/demo/references/testing.md#setext-heading)
[Explicit](.agents/skills/demo/references/testing.md#native-checks)
[Self](#agent-guide)
""",
        )
        self.assertEqual(self.check(), [])

    def test_local_reference_images_and_balanced_or_encoded_paths(self) -> None:
        self.write_skill("demo")
        self.write(".agents/skills/demo/references/file (old).md", "# Old\n")
        self.write(".agents/skills/demo/references/logo.png", "fixture image")
        self.write(
            "AGENTS.md",
            """# Agent guide
[Balanced](.agents/skills/demo/references/file%20(old).md#old)
[Angled](<.agents/skills/demo/references/file (old).md#old> "title")
[Reference][old]
[old]: .agents/skills/demo/references/file%20%28old%29.md#old "title"
![Image](.agents/skills/demo/references/logo.png)
[Directory](.agents/skills/demo/)
[Root](/CONTRIBUTING.md)
""",
        )
        self.assertEqual(self.check(), [])

    def test_heading_link_labels_and_slug_collisions_match_rendered_headings(self) -> None:
        self.write_skill("demo")
        self.write(
            ".agents/skills/demo/references/testing.md",
            """# Testing
<a id="run"></a>
## Run
## Run-1
## Run
## [Suite][suite]
[suite]: ../../../../CONTRIBUTING.md
""",
        )
        self.write(
            "AGENTS.md",
            """# Agent guide
[Run](.agents/skills/demo/references/testing.md#run)
[First suffix](.agents/skills/demo/references/testing.md#run-1)
[Collision](.agents/skills/demo/references/testing.md#run-2)
[Label](.agents/skills/demo/references/testing.md#suite)
""",
        )
        self.assertEqual(self.check(), [])

    def test_reference_definition_reports_a_missing_file(self) -> None:
        self.write("AGENTS.md", "# Agent guide\n[Tests][tests]\n\n[tests]: missing.md\n")
        problems = self.check()
        self.assertEqual(len(problems), 1)
        self.assertEqual(problems[0].line, 4)
        self.assertIn("missing local link target: missing.md", problems[0].message)

    def test_external_links_and_code_examples_do_not_become_pointers(self) -> None:
        self.write(
            "AGENTS.md",
            """# Agent guide
[Web](https://example.com/missing.md#absent)
[Mail](mailto:person@example.com)
[Relative web](//example.com/missing.md)
`[Inline](missing.md)`
``[Inline](also-missing.md)``
```md
[Fenced](missing.md)
`make does-not-exist`
`scripts/does-not-exist.py`
```
~~~md
[Tilde](missing.md)
~~~
<!-- [Comment](missing.md) `make nope` -->
""",
        )
        self.assertEqual(self.check(), [])

    def test_code_line_anchors_and_non_navigation_doc_anchors_are_excluded(self) -> None:
        self.write("docs/guides/history.md", "# Historical evidence\n[Old source](deleted.swift#L9)\n")
        self.write(
            "AGENTS.md",
            """# Agent guide
[Lines](CONTRIBUTING.md#L4-L8)
[History](docs/guides/history.md#older-heading)
""",
        )
        self.assertEqual(self.check(), [])

    def test_links_cannot_escape_the_repository_even_after_percent_decoding(self) -> None:
        self.write("AGENTS.md", "# Agent guide\n[Outside](%2e%2e/outside.md)\n")
        problems = self.check()
        self.assertEqual(len(problems), 1)
        self.assertIn("local link escapes repository", problems[0].message)

    def test_symlink_targets_cannot_escape_the_repository(self) -> None:
        self.root.joinpath("outside.md").symlink_to(self.root.parent / "outside.md")
        self.write("AGENTS.md", "# Agent guide\n[Outside](outside.md)\n")
        problems = self.check()
        self.assertEqual(len(problems), 1)
        self.assertIn("local link escapes repository", problems[0].message)

    def test_make_targets_and_scripts_and_backticked_repo_paths_validate(self) -> None:
        self.write(
            "Makefile",
            "VAR := value\n"
            ".PHONY: help generate\n"
            "help:\n\t@true\n"
            "generate check-invariants:\n\t@true\n"
            "test-app: DERIVED = build/sim\n"
            "test-app:\n\t@true\n",
        )
        self.write("scripts/check.py", "#!/usr/bin/env python3\n")
        self.write("scripts/schema.json", "{}\n")
        self.write("Sources/Heeler/App.swift", "struct App {}\n")
        self.write("CHANGELOG.md", "# Changelog\n")
        self.write(
            "AGENTS.md",
            "# Agent guide\n"
            "Run `make help`, `make check-invariants TAG=1`, `make DRY_RUN=1 test-app`, `make <placeholder>`.\n"
            "Run `python3 scripts/check.py --schema scripts/schema.json`.\n"
            "Edit `Sources/Heeler/App.swift` and `CHANGELOG.md`.\n"
            "Scratch `build/promo/<feature>/`, `source/raw.mov`, `.claude/settings.local.json`, `~/.claude`, `/tmp/foo`.\n",
        )
        self.assertEqual(self.check(), [])

        self.write(
            "AGENTS.md",
            "# Agent guide\n"
            "Bad target `make nonexistent`.\n"
            "Bad script `python3 scripts/missing.py --schema scripts/also-missing.json`.\n"
            "Bad doc `docs/agents/testing.md`.\n"
            "Bad source `Sources/Heeler/Missing.swift`.\n"
            "Bad root `project.yml`.\n"
            "Escaping `scripts/../../escape.py`.\n",
        )
        problems = self.check()
        rendered = [p.render(self.root) for p in problems]
        self.assertEqual(
            rendered,
            [
                "AGENTS.md:2: unknown Makefile target: make nonexistent",
                "AGENTS.md:3: missing repo path: scripts/missing.py",
                "AGENTS.md:3: missing repo path: scripts/also-missing.json",
                "AGENTS.md:4: missing repo path: docs/agents/testing.md",
                "AGENTS.md:5: missing repo path: Sources/Heeler/Missing.swift",
                "AGENTS.md:6: missing repo path: project.yml",
                "AGENTS.md:7: repo path escapes repository: scripts/../../escape.py",
            ],
        )

    def test_make_target_without_makefile_reports_missing_makefile(self) -> None:
        self.write("AGENTS.md", "# Agent guide\nRun `make help`.\n")
        problems = self.check()
        self.assertEqual(len(problems), 1)
        self.assertIn("missing Makefile for target: make help", problems[0].message)

    def test_skill_frontmatter_validation(self) -> None:
        self.write_skill(
            "good-block",
            frontmatter="---\nname: good-block\ndescription: >\n  Multi-line folded description.\n---\n\n",
        )
        self.assertEqual(self.check(), [])

        self.write_skill("no-frontmatter", frontmatter="# No frontmatter\n")
        self.write_skill("unclosed", frontmatter="---\nname: unclosed\ndescription: oops\n")
        self.write_skill("wrong-name", frontmatter="---\nname: other-name\ndescription: desc\n---\n\n")
        self.write_skill("empty-desc", frontmatter="---\nname: empty-desc\ndescription:\n---\n\n")
        (self.root / ".agents" / "skills" / "missing-file").mkdir(parents=True, exist_ok=True)

        problems = self.check()
        rendered = [p.render(self.root) for p in problems]
        self.assertEqual(
            rendered,
            [
                ".agents/skills/empty-desc/SKILL.md:3: SKILL.md frontmatter must declare a non-empty `description`",
                ".agents/skills/missing-file/SKILL.md:1: missing SKILL.md in `.agents/skills/missing-file`",
                ".agents/skills/no-frontmatter/SKILL.md:1: SKILL.md must start with YAML frontmatter (`---`)",
                ".agents/skills/unclosed/SKILL.md:1: SKILL.md YAML frontmatter is missing closing `---`",
                ".agents/skills/wrong-name/SKILL.md:2: SKILL.md frontmatter `name` (`other-name`) must match directory name (`wrong-name`)",
            ],
        )

    def test_claude_skills_symlink_parity(self) -> None:
        self.write_skill("demo", link_claude=False)
        problems = self.check()
        self.assertEqual(len(problems), 1)
        self.assertIn("`.claude/skills` must be a symlink to `../.agents/skills`", problems[0].message)

        claude_skills = self.root / ".claude" / "skills"
        claude_skills.mkdir(parents=True)
        problems = self.check()
        self.assertEqual(len(problems), 1)
        self.assertIn("`.claude/skills` must be a symlink to `../.agents/skills`", problems[0].message)

        claude_skills.rmdir()
        claude_skills.symlink_to("../other")
        problems = self.check()
        self.assertEqual(len(problems), 1)
        self.assertIn("`.claude/skills` must point to `../.agents/skills` (got `../other`)", problems[0].message)

        claude_skills.unlink()
        claude_skills.symlink_to("../.agents/skills")
        self.assertEqual(self.check(), [])

    def test_cli_exits_nonzero_with_actionable_diagnostics_and_passes_real_repo(self) -> None:
        self.write("AGENTS.md", "# Agent guide\n[Absent](missing.md)\n")
        result = subprocess.run(
            [sys.executable, str(SCRIPT), "--root", str(self.root)],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("AGENTS.md:2: missing local link target: missing.md", result.stderr)

        self.write("AGENTS.md", "# Agent guide\n")
        result = subprocess.run(
            [sys.executable, str(SCRIPT), "--root", str(self.root)],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Agent documentation check passed", result.stdout)

        real_result = subprocess.run(
            [sys.executable, str(SCRIPT)],
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(real_result.returncode, 0, real_result.stderr)
        self.assertIn("Agent documentation check passed", real_result.stdout)


if __name__ == "__main__":
    unittest.main()
