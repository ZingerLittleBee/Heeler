#!/usr/bin/env python3
from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass
import json
from pathlib import Path
import re
import subprocess
import sys
from collections.abc import Callable, Iterable, Sequence

ROOT = Path(__file__).resolve().parent.parent
ATTRIBUTION_LIB = ROOT / ".github" / "scripts" / "attribution-lib.sh"
DEFAULT_AGENT_RE = (
    "Claude|Copilot|Cursor|Codex|OpenAI|Devin|Gemini|Jules|"
    "Windsurf|Cline|Aider|OpenCode|Codeium|Anthropic"
)

KEYWORD_CHAIN_RE = re.compile(
    r"(?i)\b(?:refs?|close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s*:?\s*"
    r"((?:(?:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#[1-9]\d*"
    r"(?:\s*(?:,|and)\s*(?:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#[1-9]\d*)*))"
)
REF_TOKEN_RE = re.compile(r"(?:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+))?#([1-9]\d*)")
ISSUE_URL_RE = re.compile(
    r"^https?://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/issues/([1-9]\d*)(?:[/?#].*)?$"
)
BARE_REF_RE = re.compile(r"^(?:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+))?#?([1-9]\d*)$")
VALID_LOGIN_RE = re.compile(r"^[A-Za-z0-9-]+$")
TRAILER_LINE_RE = re.compile(
    r"^Co-authored-by: ([^<>@\s](?:[^<>@\x00-\x1f\x7f]*[^<>@\s])?) "
    r"<([1-9][0-9]*)\+([A-Za-z0-9-]+)@users\.noreply\.github\.com>$"
)

Runner = Callable[..., subprocess.CompletedProcess[str]]


@dataclass(frozen=True)
class IssueRef:
    repo: str | None
    number: int

    def label(self) -> str:
        return f"{self.repo}#{self.number}" if self.repo else f"#{self.number}"


@dataclass(frozen=True)
class CreditedReporter:
    user_id: int
    login: str
    name: str
    trailer: str
    issues: tuple[str, ...]


@dataclass(frozen=True)
class SkippedReference:
    ref: str
    reason: str
    login: str | None = None


@dataclass(frozen=True)
class ResolutionResult:
    credited: tuple[CreditedReporter, ...]
    skipped: tuple[SkippedReference, ...]

    def trailers(self) -> list[str]:
        return [entry.trailer for entry in self.credited]


def load_agent_pattern(lib_path: Path = ATTRIBUTION_LIB) -> str:
    if lib_path.exists():
        text = lib_path.read_text(encoding="utf-8")
        match = re.search(r"^ATTRIBUTION_AGENT_RE='([^']+)'", text, re.MULTILINE)
        if match:
            return match.group(1)
    return DEFAULT_AGENT_RE


def build_banned_name_re(agent_pattern: str) -> re.Pattern[str]:
    return re.compile(
        rf"(?i)(?:^|[^A-Za-z0-9])(?:{agent_pattern}|bot)(?:[^A-Za-z0-9]|$)"
    )


def build_generated_patterns(agent_pattern: str) -> tuple[re.Pattern[str], ...]:
    return (
        re.compile(r"(?i)^\s*Amp-Thread-ID\s*:"),
        re.compile(r"(?i)https?://ampcode\.com/threads/T-[A-Za-z0-9-]+"),
        re.compile(r"(?i)🤖\s*Generated"),
        re.compile(r"(?i)Assisted-by:"),
        re.compile(rf"(?i)Generated\s+(?:with|by)[:\s].*(?:{agent_pattern})"),
        re.compile(rf"(?i)Generated-(?:with|by)[:\s]*(?:{agent_pattern})"),
        re.compile(rf"(?i)Made\s+with[:\s].*(?:{agent_pattern})"),
        re.compile(rf"(?i)Made-with[:\s]*(?:{agent_pattern})"),
    )


def parse_issue_arg(raw: str, default_repo: str | None = None) -> IssueRef:
    token = raw.strip()
    url_match = ISSUE_URL_RE.match(token)
    if url_match:
        return IssueRef(repo=url_match.group(1), number=int(url_match.group(2)))
    bare_match = BARE_REF_RE.match(token)
    if bare_match:
        return IssueRef(repo=bare_match.group(1) or default_repo, number=int(bare_match.group(2)))
    raise ValueError(f"invalid issue reference: {raw!r}")


def extract_issue_refs(text: str, default_repo: str | None = None) -> list[IssueRef]:
    found: list[IssueRef] = []
    seen: set[IssueRef] = set()
    for chain_match in KEYWORD_CHAIN_RE.finditer(text):
        for token_match in REF_TOKEN_RE.finditer(chain_match.group(1)):
            ref = IssueRef(
                repo=token_match.group(1) or default_repo,
                number=int(token_match.group(2)),
            )
            if ref not in seen:
                seen.add(ref)
                found.append(ref)
    return found


def dedupe_refs(refs: Iterable[IssueRef]) -> list[IssueRef]:
    ordered: list[IssueRef] = []
    seen: set[IssueRef] = set()
    for ref in refs:
        if ref not in seen:
            seen.add(ref)
            ordered.append(ref)
    return ordered


def run_command(argv: Sequence[str], runner: Runner = subprocess.run) -> str:
    completed = runner(list(argv), capture_output=True, text=True, check=False)
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip()
        raise RuntimeError(f"command failed ({' '.join(argv)}): {detail}")
    return completed.stdout


def refs_from_commits(
    commit_range: str,
    default_repo: str | None = None,
    runner: Runner = subprocess.run,
) -> list[IssueRef]:
    log_text = run_command(["git", "log", commit_range, "--format=%B"], runner=runner)
    return extract_issue_refs(log_text, default_repo=default_repo)


def refs_from_pr(
    pr_number: str,
    default_repo: str | None = None,
    runner: Runner = subprocess.run,
) -> list[IssueRef]:
    command = ["gh", "pr", "view", str(pr_number), "--json", "body,closingIssuesReferences"]
    if default_repo:
        command += ["--repo", default_repo]
    payload = json.loads(run_command(command, runner=runner))
    refs = extract_issue_refs(payload.get("body") or "", default_repo=default_repo)
    for item in payload.get("closingIssuesReferences") or []:
        number = item.get("number")
        if not isinstance(number, int) or number <= 0:
            continue
        repo = default_repo
        repository = item.get("repository") or {}
        owner = (repository.get("owner") or {}).get("login")
        name = repository.get("name")
        if owner and name:
            repo = f"{owner}/{name}"
        elif item.get("url"):
            url_match = ISSUE_URL_RE.match(item["url"])
            if url_match:
                repo = url_match.group(1)
        refs.append(IssueRef(repo=repo, number=number))
    return dedupe_refs(refs)


def fetch_self_login(runner: Runner = subprocess.run) -> str:
    return run_command(["gh", "api", "user", "--jq", ".login"], runner=runner).strip()


def fetch_issue(ref: IssueRef, runner: Runner = subprocess.run) -> dict:
    repo_path = ref.repo if ref.repo else "{owner}/{repo}"
    output = run_command(["gh", "api", f"repos/{repo_path}/issues/{ref.number}"], runner=runner)
    return json.loads(output)


def fetch_user(login: str, runner: Runner = subprocess.run) -> dict:
    output = run_command(["gh", "api", f"users/{login}"], runner=runner)
    return json.loads(output)


def is_valid_display_name(
    name: str,
    banned_re: re.Pattern[str],
    generated_res: tuple[re.Pattern[str], ...],
) -> bool:
    if not name or name != name.strip():
        return False
    if any(ch in name for ch in "<>@") or any(ord(ch) < 32 or ord(ch) == 127 for ch in name):
        return False
    if banned_re.search(name):
        return False
    if any(pattern.search(name) for pattern in generated_res):
        return False
    return True


def format_trailer(
    user_id: int,
    login: str,
    profile_name: str | None,
    agent_pattern: str,
) -> tuple[str, str] | None:
    if not isinstance(user_id, int) or user_id <= 0 or not VALID_LOGIN_RE.match(login):
        return None
    banned_re = build_banned_name_re(agent_pattern)
    generated_res = build_generated_patterns(agent_pattern)
    if banned_re.search(login):
        return None
    candidate = (profile_name or "").strip()
    display = candidate if is_valid_display_name(candidate, banned_re, generated_res) else login
    trailer = f"Co-authored-by: {display} <{user_id}+{login}@users.noreply.github.com>"
    if not TRAILER_LINE_RE.match(trailer):
        if display != login:
            display = login
            trailer = f"Co-authored-by: {display} <{user_id}+{login}@users.noreply.github.com>"
        if not TRAILER_LINE_RE.match(trailer):
            return None
    if any(pattern.search(trailer) for pattern in generated_res):
        return None
    return display, trailer


def resolve_reporters(
    refs: Sequence[IssueRef],
    *,
    runner: Runner = subprocess.run,
    self_login: str | None = None,
    excluded_logins: Iterable[str] = (),
    agent_pattern: str | None = None,
) -> ResolutionResult:
    unique_refs = dedupe_refs(refs)
    if not unique_refs:
        return ResolutionResult(credited=(), skipped=())
    active_self = self_login if self_login is not None else fetch_self_login(runner=runner)
    excluded = {login.lower() for login in excluded_logins if login}
    if active_self:
        excluded.add(active_self.lower())
    pattern = agent_pattern if agent_pattern is not None else load_agent_pattern()

    skipped: list[SkippedReference] = []
    user_issues: dict[str, list[str]] = {}
    user_cache: dict[str, dict] = {}
    login_order: list[str] = []

    for ref in unique_refs:
        label = ref.label()
        issue = fetch_issue(ref, runner=runner)
        if "pull_request" in issue and issue["pull_request"] is not None:
            skipped.append(SkippedReference(ref=label, reason="pull request"))
            continue
        user = issue.get("user")
        if not isinstance(user, dict) or not user.get("login"):
            skipped.append(SkippedReference(ref=label, reason="missing author"))
            continue
        login = str(user["login"])
        user_type = str(user.get("type") or "")
        if user_type != "User":
            skipped.append(SkippedReference(ref=label, login=login, reason=f"author type is {user_type or 'unknown'}"))
            continue
        if login.lower() == "ghost":
            skipped.append(SkippedReference(ref=label, login=login, reason="deleted account (ghost)"))
            continue
        if active_self and login.lower() == active_self.lower():
            skipped.append(SkippedReference(ref=label, login=login, reason="self"))
            continue
        if login.lower() in excluded:
            skipped.append(SkippedReference(ref=label, login=login, reason="excluded"))
            continue

        key = login.lower()
        if key not in user_cache:
            user_cache[key] = fetch_user(login, runner=runner)
            user_issues[key] = []
            login_order.append(key)
        user_issues[key].append(label)

    credited: list[CreditedReporter] = []
    for key in login_order:
        account = user_cache[key]
        login = str(account.get("login") or "")
        user_id = account.get("id")
        account_type = str(account.get("type") or "User")
        if account_type != "User":
            for issue_label in user_issues[key]:
                skipped.append(
                    SkippedReference(ref=issue_label, login=login or None, reason=f"account type is {account_type}")
                )
            continue
        formatted = format_trailer(
            user_id=user_id,
            login=login,
            profile_name=account.get("name"),
            agent_pattern=pattern,
        )
        if formatted is None:
            for issue_label in user_issues[key]:
                skipped.append(
                    SkippedReference(ref=issue_label, login=login or None, reason="rejected by attribution filter")
                )
            continue
        display, trailer = formatted
        credited.append(
            CreditedReporter(
                user_id=user_id,
                login=login,
                name=display,
                trailer=trailer,
                issues=tuple(user_issues[key]),
            )
        )

    return ResolutionResult(credited=tuple(credited), skipped=tuple(skipped))


def missing_trailers(message: str, expected_trailers: Sequence[str]) -> list[str]:
    present = {line.strip() for line in message.splitlines()}
    return [trailer for trailer in expected_trailers if trailer not in present]


def read_text_source(path_spec: str) -> str:
    if path_spec == "-":
        return sys.stdin.read()
    return Path(path_spec).read_text(encoding="utf-8")


def main(argv: Sequence[str] | None = None, runner: Runner = subprocess.run, out=None, err=None) -> int:
    stdout = out if out is not None else sys.stdout
    stderr = err if err is not None else sys.stderr
    parser = argparse.ArgumentParser(
        description="Resolve GitHub issue reporters into Co-authored-by trailers."
    )
    parser.add_argument(
        "refs",
        nargs="*",
        help="issue numbers or references (#123, 123, owner/repo#123, or issue URLs)",
    )
    parser.add_argument("--repo", help="default owner/repo for bare issue numbers")
    parser.add_argument("--commits", metavar="RANGE", help="extract issue refs from git log RANGE")
    parser.add_argument("--pr", metavar="NUMBER", help="extract issue refs from gh pr view NUMBER")
    parser.add_argument("--text-file", metavar="PATH", help="extract issue refs from PATH (or - for stdin)")
    parser.add_argument("--self-login", help="override current GitHub login instead of querying gh api user")
    parser.add_argument(
        "--exclude",
        action="append",
        default=[],
        metavar="LOGIN",
        help="additional GitHub login to exclude (repeatable)",
    )
    parser.add_argument(
        "--check-message",
        metavar="PATH",
        help="verify PATH (or - for stdin) contains every resolved trailer",
    )
    parser.add_argument("--json", action="store_true", help="emit structured JSON output")
    args = parser.parse_args(argv)

    try:
        collected: list[IssueRef] = [parse_issue_arg(raw, default_repo=args.repo) for raw in args.refs]
        if args.commits:
            collected.extend(refs_from_commits(args.commits, default_repo=args.repo, runner=runner))
        if args.pr:
            collected.extend(refs_from_pr(args.pr, default_repo=args.repo, runner=runner))
        if args.text_file:
            collected.extend(extract_issue_refs(read_text_source(args.text_file), default_repo=args.repo))

        message_text: str | None = None
        if args.check_message:
            message_text = read_text_source(args.check_message)
            if not collected:
                collected.extend(extract_issue_refs(message_text, default_repo=args.repo))

        result = resolve_reporters(
            collected,
            runner=runner,
            self_login=args.self_login,
            excluded_logins=args.exclude,
        )
    except (ValueError, RuntimeError, OSError, json.JSONDecodeError) as exc:
        print(f"error: {exc}", file=stderr)
        return 1

    if args.check_message and message_text is not None:
        missing = missing_trailers(message_text, result.trailers())
        if args.json:
            payload = {
                "credited": [asdict(item) for item in result.credited],
                "skipped": [asdict(item) for item in result.skipped],
                "trailers": result.trailers(),
                "missing": missing,
            }
            print(json.dumps(payload, indent=2), file=stdout)
        else:
            for item in result.skipped:
                who = f" ({item.login})" if item.login else ""
                print(f"skipped {item.ref}{who}: {item.reason}", file=stderr)
            for trailer in missing:
                print(f"missing trailer: {trailer}", file=stderr)
        return 1 if missing else 0

    if args.json:
        payload = {
            "credited": [asdict(item) for item in result.credited],
            "skipped": [asdict(item) for item in result.skipped],
            "trailers": result.trailers(),
        }
        print(json.dumps(payload, indent=2), file=stdout)
        return 0

    for trailer in result.trailers():
        print(trailer, file=stdout)
    for item in result.skipped:
        who = f" ({item.login})" if item.login else ""
        print(f"skipped {item.ref}{who}: {item.reason}", file=stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
