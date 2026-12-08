#!/usr/bin/env python3
from __future__ import annotations

import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("credit-reporters.py")
SPEC = importlib.util.spec_from_file_location("credit_reporters", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
credit_reporters = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = credit_reporters
SPEC.loader.exec_module(credit_reporters)


class FakeRunner:
    def __init__(self, responses: dict[tuple[str, ...], str | tuple[int, str, str]]) -> None:
        self.responses = responses
        self.calls: list[list[str]] = []

    def __call__(self, argv, capture_output=True, text=True, check=False):
        self.calls.append(list(argv))
        key = tuple(argv)
        if key not in self.responses:
            return subprocess.CompletedProcess(argv, 1, "", f"unexpected command: {argv}")
        response = self.responses[key]
        if isinstance(response, tuple):
            code, stdout, stderr = response
            return subprocess.CompletedProcess(argv, code, stdout, stderr)
        return subprocess.CompletedProcess(argv, 0, response, "")


class CreditReportersTests(unittest.TestCase):
    def test_parse_issue_args_supports_numbers_hashes_cross_repo_and_urls(self):
        self.assertEqual(
            credit_reporters.parse_issue_arg("893"),
            credit_reporters.IssueRef(repo=None, number=893),
        )
        self.assertEqual(
            credit_reporters.parse_issue_arg("#893", default_repo="org/app"),
            credit_reporters.IssueRef(repo="org/app", number=893),
        )
        self.assertEqual(
            credit_reporters.parse_issue_arg("other/repo#42", default_repo="org/app"),
            credit_reporters.IssueRef(repo="other/repo", number=42),
        )
        self.assertEqual(
            credit_reporters.parse_issue_arg("https://github.com/other/repo/issues/42#issuecomment-1"),
            credit_reporters.IssueRef(repo="other/repo", number=42),
        )
        with self.assertRaises(ValueError):
            credit_reporters.parse_issue_arg("not-an-issue")

    def test_extract_issue_refs_handles_keywords_and_chains(self):
        text = """
        fix(chat): handle survey

        Fixes #10, #11 and org/other#12.
        Also mentions #99 without a keyword.
        refs #10
        Resolves: #13
        """
        refs = credit_reporters.extract_issue_refs(text)
        self.assertEqual(
            refs,
            [
                credit_reporters.IssueRef(repo=None, number=10),
                credit_reporters.IssueRef(repo=None, number=11),
                credit_reporters.IssueRef(repo="org/other", number=12),
                credit_reporters.IssueRef(repo=None, number=13),
            ],
        )

    def test_resolve_reporters_credits_humans_dedupes_and_skips_ineligible(self):
        runner = FakeRunner(
            {
                ("gh", "api", "user", "--jq", ".login"): "maintainer\n",
                ("gh", "api", "repos/{owner}/{repo}/issues/101"): json.dumps(
                    {"user": {"login": "alice", "type": "User"}}
                ),
                ("gh", "api", "repos/{owner}/{repo}/issues/102"): json.dumps(
                    {"user": {"login": "alice", "type": "User"}}
                ),
                ("gh", "api", "repos/{owner}/{repo}/issues/103"): json.dumps(
                    {"pull_request": {"url": "..."}, "user": {"login": "bob", "type": "User"}}
                ),
                ("gh", "api", "repos/{owner}/{repo}/issues/104"): json.dumps(
                    {"user": {"login": "dependabot[bot]", "type": "Bot"}}
                ),
                ("gh", "api", "repos/{owner}/{repo}/issues/105"): json.dumps(
                    {"user": {"login": "ghost", "type": "User"}}
                ),
                ("gh", "api", "repos/{owner}/{repo}/issues/106"): json.dumps(
                    {"user": {"login": "maintainer", "type": "User"}}
                ),
                ("gh", "api", "repos/other/repo/issues/107"): json.dumps(
                    {"user": {"login": "carol", "type": "User"}}
                ),
                ("gh", "api", "users/alice"): json.dumps(
                    {"id": 12345, "login": "alice", "name": "Alice Example", "type": "User"}
                ),
                ("gh", "api", "users/carol"): json.dumps(
                    {"id": 67890, "login": "carol", "name": "", "type": "User"}
                ),
            }
        )
        refs = [
            credit_reporters.IssueRef(repo=None, number=101),
            credit_reporters.IssueRef(repo=None, number=102),
            credit_reporters.IssueRef(repo=None, number=103),
            credit_reporters.IssueRef(repo=None, number=104),
            credit_reporters.IssueRef(repo=None, number=105),
            credit_reporters.IssueRef(repo=None, number=106),
            credit_reporters.IssueRef(repo="other/repo", number=107),
        ]
        result = credit_reporters.resolve_reporters(refs, runner=runner)
        self.assertEqual(
            result.trailers(),
            [
                "Co-authored-by: Alice Example <12345+alice@users.noreply.github.com>",
                "Co-authored-by: carol <67890+carol@users.noreply.github.com>",
            ],
        )
        self.assertEqual(result.credited[0].issues, ("#101", "#102"))
        skipped_by_ref = {item.ref: item.reason for item in result.skipped}
        self.assertEqual(
            skipped_by_ref,
            {
                "#103": "pull request",
                "#104": "author type is Bot",
                "#105": "deleted account (ghost)",
                "#106": "self",
            },
        )

    def test_profile_name_sanitization_and_agent_filter(self):
        runner = FakeRunner(
            {
                ("gh", "api", "repos/{owner}/{repo}/issues/1"): json.dumps(
                    {"user": {"login": "dan", "type": "User"}}
                ),
                ("gh", "api", "repos/{owner}/{repo}/issues/2"): json.dumps(
                    {"user": {"login": "erin", "type": "User"}}
                ),
                ("gh", "api", "repos/{owner}/{repo}/issues/3"): json.dumps(
                    {"user": {"login": "claude-helper", "type": "User"}}
                ),
                ("gh", "api", "repos/{owner}/{repo}/issues/4"): json.dumps(
                    {"user": {"login": "my-bot", "type": "User"}}
                ),
                ("gh", "api", "users/dan"): json.dumps(
                    {"id": 11, "login": "dan", "name": "Dan <dan@example.com>", "type": "User"}
                ),
                ("gh", "api", "users/erin"): json.dumps(
                    {"id": 22, "login": "erin", "name": "Claude Fan", "type": "User"}
                ),
                ("gh", "api", "users/claude-helper"): json.dumps(
                    {"id": 33, "login": "claude-helper", "name": "Helper", "type": "User"}
                ),
                ("gh", "api", "users/my-bot"): json.dumps(
                    {"id": 44, "login": "my-bot", "name": "Friendly", "type": "User"}
                ),
            }
        )
        refs = [credit_reporters.IssueRef(repo=None, number=n) for n in (1, 2, 3, 4)]
        result = credit_reporters.resolve_reporters(refs, runner=runner, self_login="me")
        self.assertEqual(
            result.trailers(),
            [
                "Co-authored-by: dan <11+dan@users.noreply.github.com>",
                "Co-authored-by: erin <22+erin@users.noreply.github.com>",
            ],
        )
        skipped_by_ref = {item.ref: item.reason for item in result.skipped}
        self.assertEqual(
            skipped_by_ref,
            {
                "#3": "rejected by attribution filter",
                "#4": "rejected by attribution filter",
            },
        )

    def test_cli_reads_commits_and_pr_and_checks_message(self):
        runner = FakeRunner(
            {
                ("git", "log", "origin/main..HEAD", "--format=%B"): "fix: thing\n\nrefs #201\n",
                ("gh", "pr", "view", "55", "--json", "body,closingIssuesReferences"): json.dumps(
                    {
                        "body": "Closes #202",
                        "closingIssuesReferences": [
                            {
                                "number": 203,
                                "repository": {"owner": {"login": "ext"}, "name": "lib"},
                            }
                        ],
                    }
                ),
                ("gh", "api", "repos/{owner}/{repo}/issues/201"): json.dumps(
                    {"user": {"login": "alice", "type": "User"}}
                ),
                ("gh", "api", "repos/{owner}/{repo}/issues/202"): json.dumps(
                    {"user": {"login": "bob", "type": "User"}}
                ),
                ("gh", "api", "repos/ext/lib/issues/203"): json.dumps(
                    {"user": {"login": "bob", "type": "User"}}
                ),
                ("gh", "api", "users/alice"): json.dumps(
                    {"id": 1001, "login": "alice", "name": "Alice", "type": "User"}
                ),
                ("gh", "api", "users/bob"): json.dumps(
                    {"id": 1002, "login": "bob", "name": "Bob", "type": "User"}
                ),
            }
        )
        out = io.StringIO()
        err = io.StringIO()
        code = credit_reporters.main(
            ["--commits", "origin/main..HEAD", "--pr", "55", "--self-login", "me"],
            runner=runner,
            out=out,
            err=err,
        )
        self.assertEqual(code, 0, err.getvalue())
        self.assertEqual(
            out.getvalue().splitlines(),
            [
                "Co-authored-by: Alice <1001+alice@users.noreply.github.com>",
                "Co-authored-by: Bob <1002+bob@users.noreply.github.com>",
            ],
        )

        with tempfile.TemporaryDirectory() as tmp:
            msg_path = Path(tmp) / "commit.txt"
            msg_path.write_text(
                "fix: thing\n\nrefs #201\n\n"
                "Co-authored-by: Alice <1001+alice@users.noreply.github.com>\n",
                encoding="utf-8",
            )
            check_out = io.StringIO()
            check_err = io.StringIO()
            ok = credit_reporters.main(
                ["--self-login", "me", "--check-message", str(msg_path)],
                runner=runner,
                out=check_out,
                err=check_err,
            )
            self.assertEqual(ok, 0, check_err.getvalue())

            msg_path.write_text("fix: thing\n\nrefs #201\n", encoding="utf-8")
            fail_out = io.StringIO()
            fail_err = io.StringIO()
            bad = credit_reporters.main(
                ["--self-login", "me", "--check-message", str(msg_path)],
                runner=runner,
                out=fail_out,
                err=fail_err,
            )
            self.assertEqual(bad, 1)
            self.assertIn("Co-authored-by: Alice <1001+alice@users.noreply.github.com>", fail_err.getvalue())

    def test_load_agent_pattern_reads_attribution_lib(self):
        pattern = credit_reporters.load_agent_pattern()
        self.assertIn("Claude", pattern)
        self.assertIn("Codex", pattern)


if __name__ == "__main__":
    unittest.main()
