---
name: credit-issue-reporters
description: Credit the GitHub users who opened the issues a change fixes, as Co-authored-by trailers on its commits and PR description. Use when committing work that refs or closes an issue, or when opening or updating a PR linked to one.
---

# Credit issue reporters

Whoever opened an issue co-authors the change that fixes it. GitHub credits a
co-author only from a trailer in a commit message: the commit page lists them as
an author and the commit counts on their profile. A trailer in the PR
description alone credits no one, so the commits carry the credit and the PR
description repeats it for readers.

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
Write one trailer per person, however many of their issues the change touches.

## 3. Add the trailers

- **Commits**: a commit that references an issue ends with its reporter's
  trailer, in its own paragraph after the reference:

  ```text
  refs #893

  Co-authored-by: Phillipe Lopes <5330156+paflopes@users.noreply.github.com>
  ```

  Add it while writing the commit with
  `git commit --trailer "Co-authored-by: …"`, or to an unpushed commit with
  `git commit --amend --no-edit --trailer "Co-authored-by: …"`. A pushed
  commit needs a force push: ask the maintainer first.
- **PR description**: put every trailer just above the final `Closes #n` or
  `refs #n` line, one paragraph each, so that line stays last.
- **Merge**: a merge commit keeps every commit and its trailer. A squash keeps
  the credit only while its message still carries the trailers, so check that
  message before confirming it.

Done when each reporter's trailer is in every commit that references their
issue and in the PR description. In the handoff, name who was credited and who
was left out, with the reason.
