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

## Connection and transport architecture

Heeler connects to every backend over SSH (`Packages/HeelerSSH`, built on libssh2 and OpenSSL), requiring no server modifications or extra packages just to connect:

- **Herdr TUI**: Herdr's JSON API over SSH `direct-streamlocal` forwarding to `herdr.sock` with terminals on an SSH PTY on macOS and Linux, or SSH `exec` (`herdr remote-api-bridge`) on native Windows.
- **Herdr Core**: one framed link to the core socket over SSH `direct-streamlocal` forwarding on macOS and Linux, or `herdr-core connect` to its named pipe on native Windows.
- **Tmux**: control mode over SSH `exec` (no Unix socket forwarding), attached per Pane alongside desktop clients, with Agent status reported by Claude Code hooks, Pi/Oh My Pi extensions, and the optional Host Helper.
- **Rex**: one WebSocket link to a running Rex server over SSH `direct-streamlocal` to its Unix socket on macOS and Linux, or Rex's stdio bridge to its named pipe on native Windows, plus one channel per open terminal. Heeler never starts a Rex server.

OpenSSH enables `direct-streamlocal` Unix socket forwarding by default, though SELinux on Fedora, RHEL, and derivatives can deny it for socket-based backends (Herdr TUI, Herdr Core, and Rex; Tmux is unaffected); see [docs/guides/selinux.md](docs/guides/selinux.md).

On macOS and Linux Hosts, notifications, Live Activities, and Usage are provided by the [Heeler plugin](plugin/README.md) on Herdr TUI and by the shared [Host Helper](docs/guides/host-helper.md) on Herdr Core, Tmux, and Rex.
