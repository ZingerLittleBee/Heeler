# Contributing to Heeler

Issues and PRs are welcome. Bug reports from real setups are especially
valuable — much of this app is shaped by what breaks in daily use, and a
report that names the herdr version, the SSH topology, and what the screen
showed is already half the fix.

## Orientation

Read these before changing anything non-trivial:

- [`CONTEXT.md`](CONTEXT.md) — the domain vocabulary. PRs and issues read
  better when they use these terms the way the codebase does.
- [`docs/adr/`](docs/adr/) — the decisions that look strange from the
  outside (the transport design especially) and the dead ends that led to
  them. Challenge them with evidence, not re-litigation.
- [`CLAUDE.md`](CLAUDE.md) — the working guide for humans and coding agents
  alike. Use [the source map](docs/agents/navigation.md) to find feature owners,
  transport seams, focused tests, and current ADRs. Dated compatibility evidence
  is in [herdr-compatibility.md](docs/agents/herdr-compatibility.md).

The repo carries four deliverables: the iOS app (`Sources/`,
`Packages/HeelerSSH`, `Packages/HeelerOverlay`), the herdr plugin that renders
Pairing Codes and posts notifications (`plugin/`, Node >= 20), the stateless
Push Relay (`relay/`, dependency-free Node), and the web sites (`landing/` and
`docs-site/`, Astro).

## Building and testing

Everything goes through `make` — run `make help` for the list. The Xcode
project is generated from `project.yml` (XcodeGen; `brew install xcodegen`),
and every `make` build target regenerates it. CI builds the *committed*
`Heeler.xcodeproj`, so commit the regenerated project alongside any
`project.yml` change.

- `make test` — the full app suite plus the `Packages/HeelerSSH` and
  `Packages/HeelerOverlay` package suites (run through their package test
  scripts, not `-only-testing`).
- One suite:
  `make test-app TEST_SELECTOR='HeelerTests/<SuiteTypeName>'`.
  This and the CI app lane enable simulator accessibility before launching
  the test host, then restore the original preferences. Direct `xcodebuild`
  skips that preparation and can miss SwiftUI accessibility labels on a clean
  simulator. Pin a device with
  `SIM_DESTINATION='platform=iOS Simulator,id=<UDID>'` when needed.
- `make test-ci-app` and `make test-ci-package` run the respective committed-project
  CI lanes; `make test-tools` runs local runner, plugin, relay, and navigation checks.
- `npm test` inside `plugin/`, `relay/`, or `docs-site/` (Node >= 20).

A few suites exercise a real SSH server; they skip cleanly on machines
without a local sshd and seeded key, and CI provisions disposable sshd
instances to run them for you.

[The testing guide](docs/agents/testing.md) routes app, package, fixture, and
platform checks and explains selectors, executed-count evidence, and isolated
build outputs. For native Simulator work, use
[the UI runbook](docs/agents/simulator-ui.md). Before review or regrade, capture
the effective acceptance and candidate in
[the handoff template](docs/agents/review-handoff.md).

CI reads Changes only from macOS git under POSIX sh. With Docker running,
`SIMULATOR_UDID=<UDID> scripts/verify-changes-linux-host.sh` builds a local
Linux Host from `scripts/fixtures/linux-host/` and runs the Changes field
suite against it twice, once as an account whose login shell is fish and once
as one whose login shell is POSIX sh. It removes its container, image and
throwaway key when it exits.

Two artifact families are generated or shared — never hand-edit them:

- `Sources/Heeler/Transport/Generated/` comes from
  `scripts/generate-wire-types.py --schema scripts/herdr-schema.json`; CI
  fails on drift.
- `plugin/test-vectors/` is consumed by both the Swift and Node suites, and
  changes in lockstep with `docs/agents/live-activity-contract.md`.

## Conventions

- Swift 6 strict concurrency; no force unwraps or `try!` outside tests.
- Conventional Commits (`feat:`, `fix:`, `docs:`, …) with an imperative,
  lowercase subject.
- User-visible changes get a `CHANGELOG.md` entry under `[Unreleased]`,
  referencing the PR. Internal refactors and test work stay out of it.
- The maintainer chooses the marketing version with `make testflight VERSION=X.Y.Z`;
  subsequent `make testflight` cuts advance only the build number. Each cut
  tags a `main` commit and the tag names the version and build, so no commit
  edits them; `CHANGELOG.md` owns the notes.
  Follow [the release contract](docs/guides/releasing.md) for migration and recovery.
- Private SSH keys stay in the Keychain and secrets stay out of code, logs,
  and fixtures. Per-Host Notification Keys are copied over SSH so the Host
  plugin can encrypt notifications.

## Commit attribution

To credit a human contributor, put this trailer on its own line in the commit
message or PR description (never the PR title). Credit an issue reporter in the
description of the PR that fixes their issue, not in its commits:

```text
Co-authored-by: Name <id+login@users.noreply.github.com>
```

Use the numeric GitHub account ID and current login with its original casing.
The hook and CI use `gh api` to check that both identify the same `User`, not
a bot or organization. Only messages with a candidate trailer need an online,
authenticated GitHub CLI. If the lookup fails, the trailer is not accepted.
Credit people only: agent names and bot signatures are not allowed. All other
email addresses, including standalone noreply addresses, remain prohibited.

- A Lefthook `commit-msg` hook checks co-author trailers and blocks agent
  signatures such as `Generated with`, `🤖 Generated`, `Assisted-by`, and
  `Amp-Thread-ID`. Amp thread links are also blocked without the trailer;
  links to documentation and screenshot artifacts are allowed. Set
  `AMP_DISABLE_AMP_THREAD_TRAILER=1` when committing from Amp.
  Install the hook once with `brew install lefthook && lefthook
  install` (the repo root has no `package.json` on purpose).
- CI (`.github/workflows/ci.yml`) scans every commit
  on the PR and the PR title/description with the same matchers.
- `git commit --no-verify` or `LEFTHOOK=0` skips only the local hook; CI
  still fails.
- To fix a flagged commit: `git rebase -i <base-sha>`, drop the matching
  lines, then force-push.

Maintainers: mark the GitHub check **Check commit attribution** as required
in branch protection; the workflow cannot enable that itself.

## Reporting security issues

The privacy model (what the relay can and cannot see) is documented in
[PRIVACY.md](PRIVACY.md). For anything that looks like a vulnerability,
prefer a private report over a public issue.

## License

Heeler is licensed under the Apache License 2.0 ([LICENSE](LICENSE));
contributions land under the same license.
