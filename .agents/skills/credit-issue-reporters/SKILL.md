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

## 1. Resolve the trailers

Run `scripts/credit-reporters.py` with every issue source that applies:

```sh
python3 scripts/credit-reporters.py --commits origin/main..HEAD --pr <n> <extra #refs>
```

It collects `#n` and `owner/repo#n` references from CLI args, commit messages
(`--commits`), open PR metadata (`--pr`), or a file (`--text-file`), looks up
each author through `gh api`, excludes pull requests, non-`User` accounts,
`ghost`, yourself, and logins rejected by `.github/scripts/attribution-lib.sh`,
falls back to the login when a profile name is unusable, deduplicates per
person, prints the exact `Co-authored-by:` lines to stdout, and prints skipped
references with reasons to stderr. Pass `--json` for structured output.

Done when every issue reference has been resolved into trailers or a skip reason.

## 2. Add and verify the trailers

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
- **Verify**: check a commit message or PR body against the resolved trailers
  with `python3 scripts/credit-reporters.py --check-message <file>` (or `-` on
  stdin, with `--commits`/`--pr`/refs as needed).
- **Merge**: a merge commit keeps every commit and its trailer. A squash keeps
  the credit only while its message still carries the trailers, so check that
  message before confirming it.

Done when each reporter's trailer is in every commit that references their
issue and in the PR description. In the handoff, name who was credited and who
was left out, with the reason.
