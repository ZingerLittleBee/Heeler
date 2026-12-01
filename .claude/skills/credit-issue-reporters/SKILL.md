---
name: credit-issue-reporters
description: Credit the GitHub users who opened the issues a PR fixes, as Co-authored-by trailers in its description. Use when opening or updating a PR linked to an issue.
---

# Credit issue reporters

Whoever opened an issue co-authors the PR that fixes it. Only the PR
description carries their trailers. The trailer rules, and the CI check that
enforces them, are in
[CONTRIBUTING.md](../../../CONTRIBUTING.md#commit-attribution).

## 1. Find the issues

Collect every `#n` or `owner/repo#n` that the task names, that a commit on the
branch references with `refs`, `Closes`, `Fixes` or `Resolves`
(`git log origin/main..HEAD --format=%B`), or that the PR body references. For
an open PR, also read `gh pr view <n> --json body,closingIssuesReferences`.
Done when every reference is listed.

## 2. Build each reporter's trailer

For each reference, run
`gh api repos/{owner}/{repo}/issues/<n> --jq '[has("pull_request"), .user.login, .user.type] | @tsv'`
(`repos/<owner>/<repo>/…` for a cross-repo reference). Skip it when it is a
pull request (`true`), or its author is not type `User`, is `ghost` (a deleted
account), or is you (`gh api user --jq .login`).

Then run `gh api users/<login> --jq '[.id, .login, .name // ""] | @tsv'` and
write:

```text
Co-authored-by: <name> <<id>+<login>@users.noreply.github.com>
```

Copy the id and login exactly as returned. Use the login as the name when the
profile name is empty, contains `<`, `>` or `@`, or matches `bot` or an agent
name from `ATTRIBUTION_AGENT_RE` in `.github/scripts/attribution-lib.sh`. If
the login matches too, CI rejects every trailer for that person: leave them out.
Write one trailer per person, however many of their issues the PR touches.

## 3. Add the trailers to the PR description

Put every trailer just above the final `Closes #n` or `refs #n` line, one
paragraph each, so that line stays last and the `<br>` check in
[issue-tracker.md](../../../docs/agents/issue-tracker.md) still prints 0:

```text
Co-authored-by: Phillipe Lopes <5330156+paflopes@users.noreply.github.com>

Closes #893
```

Done when the PR description carries each reporter's trailer. In the handoff,
name who was credited and who was left out, with the reason.
