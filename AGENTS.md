# Heeler

Native iOS (SwiftUI, iOS 18+) companion app for herdr, herdr-core, tmux, and Rex over SSH.

- Build/test/check targets: `make help`, `make generate`, `make check-invariants`, `make check-test-membership`, `make test-tools`, `python3 scripts/check-localizations.py`, `python3 scripts/generate-wire-types.py --check --schema scripts/herdr-schema.json`, `npm --prefix plugin test`, `npm --prefix relay test`.
- Look for files with `git ls-files`, or with `find` in one named directory. `find /` and `find ~` walk every worktree, Simulator and cache, and run for minutes.
- Regenerate and commit `Heeler.xcodeproj` (`make generate`) when source files or `project.yml` change.
- User-visible text uses SwiftUI literals or `String(localized:)` where created; protocol/matched identifiers stay plain literals.
- PRs and feature/fix commits leave `CHANGELOG.md` alone; the maintainer writes it at release time from the merged PRs. State the user-visible effect in the PR title and description.
- Releases, publishing, and external/destructive actions require explicit maintainer approval.
