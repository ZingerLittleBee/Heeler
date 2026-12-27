---
name: testflight-changelog
description: Write the CHANGELOG entries a TestFlight build ships with, before the build is cut. Finds merged PRs without an entry, drafts entries for the maintainer to approve, and moves the last version's entries out of Unreleased when a new version starts. Use before `make testflight`, or when asked to write, fill in or check the changelog (写, 补 or 检查 changelog).
---

# Changelog before a TestFlight build

PRs leave `CHANGELOG.md` alone, so their entries are written here. A build's
notes are the changelog at its tagged commit: an entry added after the cut
misses that build. Once the build is on TestFlight,
[testflight-beta](../testflight-beta/SKILL.md) turns these entries into What to
Test.

## 1. List the gaps

On `main`, up to date with `origin/main`, run `make testflight-changelog`. Add
`VERSION=X.Y.Z` to every run when the maintainer names a new version; without it
the command checks another build of the current one. It prints:

- the merged changes whose number no entry cites, since the last build of an
  earlier version;
- the entries of the newest build that were removed or reworded since;
- whether `make testflight` would accept the notes. It exits with an error while
  step 2 is still to do.

## 2. Close the previous version

Only for a new version, when the command says `[Unreleased]` still has entries of
the newest build. Print the ones that build had:

```sh
git show '<tag>^{commit}:CHANGELOG.md' | awk '/^## \[/ { n++ } n == 1'
```

Move them, word for word, from `## [Unreleased]` to `## [<previous version>]`
right below it, under the same categories. Where an entry was reworded since the
build, the build's wording goes under the previous version and the part that is
new becomes its own `[Unreleased]` entry. Keep the `## [Unreleased]` heading,
even when nothing is left under it.

Done when the command reports 0 removed or reworded entries and no longer asks
for a move.

## 3. Settle every listed change

Read each PR with `gh pr view <n>`, and its diff when the description leaves the
effect unclear. Read a commit without a PR with `git show`. Give each one an
outcome and a reason:

- **Covered**: an entry already describes it but cites only its issue. Add
  `(PR #n)` to that entry, unless a build has shipped it: testers would get a
  changed entry as a new one.
- **Entry**: someone using the app sees or does something different, or has to do
  something on the Host, such as update the plugin.
- **Part of another entry**: it changes or repairs something no build has shipped
  yet. Update that entry and add this PR's number to it.
- **None**: the app behaves the same, as with CI, tests, docs, agent
  instructions, the website, the store listing or a refactor.

Done when no listed change is without an outcome.

## 4. Write the entries

Put each entry at the top of `### Added`, `### Changed` or `### Fixed` under
`## [Unreleased]`, with one heading per category, in that order.

- One bullet on one line, whatever its length.
- Lead with what the person can now do, or what no longer goes wrong. For a fix,
  say when it happened.
- Put control names in bold, exactly as the app shows them. Check each against
  the strings in `Sources/`.
- Name any plugin version the Host needs.
- Put anything that starts with `@` in backticks. GitHub reads a bare one in the
  release notes as a user and notifies them, so the command refuses it.
- End with `(PR #n)`. The command finds an entry by that number.

## 5. Get approval

Run the command again: it must say the changelog is ready, and list only changes
settled as Covered or None. Then show the maintainer each new or changed entry in
full, the moved ones by their opening words, and every listed change that gets no
entry with its reason. Apply their edits and wait for their approval.

Commit `CHANGELOG.md` alone, as `docs(changelog): <what it adds>`. Push it only
when the maintainer says so. `make testflight` needs a green `ci-full.yml` run on
that exact commit, so the push comes before the run, and cutting the build stays
with the maintainer.
