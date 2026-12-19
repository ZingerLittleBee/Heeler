# Contributing to Heeler

Run `make help` for build, test, and invariant checks. Commit messages and PRs follow Conventional Commits and the attribution hook (`.github/scripts/check-commit-msg.sh`).

Licensed under Apache License 2.0 ([LICENSE](LICENSE)).

## Building with your own Apple team

The project signs with the maintainer's team and bundle IDs (`Configs/Signing.xcconfig`). To build for your own device or Mac, create a gitignored `Local.xcconfig` next to it:

```
DEVELOPMENT_TEAM = ABCDE12345
HEELER_BUNDLE_ID = com.example.heeler
// A free Personal Team has no Push Notifications or App Groups:
CODE_SIGN_ENTITLEMENTS =
```

Without those entitlements, push notifications, the Notification Service extension, and widget data sharing do not work. Release signing (`scripts/release-signing.py`) refuses to run while `Local.xcconfig` exists.
