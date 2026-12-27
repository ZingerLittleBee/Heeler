<div align="center">

<img src="docs/images/logo.png" width="96" alt="Heeler logo" />

# Heeler

<a href="https://apps.apple.com/us/app/id6797263135"><img src="https://toolbox.marketingtools.apple.com/api/badges/download-on-the-app-store/black/en-us?size=250x83" alt="Download on the App Store" height="40" /></a>
<a href="https://testflight.apple.com/join/aXSxRn4r"><img src="docs/images/testflight-badge.svg" alt="Available on TestFlight" height="40" /></a>

**The iPhone and iPad console for the coding agents running on your own machines.**

Works with [Herdr TUI](https://herdr.dev/tui/), the [Herdr desktop app](https://herdr.dev/download/) ([Herdr Core](https://herdr.dev/core/)), Tmux, and [Rex](https://www.superlogical.com/rex/docs/linux/installation).

[![GitHub stars](https://img.shields.io/github/stars/ZingerLittleBee/Heeler?style=flat-square&color=E8B923&logo=github&logoColor=white)](https://github.com/ZingerLittleBee/Heeler/stargazers)
[![CI](https://img.shields.io/github/actions/workflow/status/ZingerLittleBee/Heeler/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/ZingerLittleBee/Heeler/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-6F42C1?style=flat-square)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white&style=flat-square)](https://www.swift.org)
[![iOS](https://img.shields.io/badge/iOS-18%2B-000000?logo=apple&logoColor=white&style=flat-square)](https://developer.apple.com/ios/)

<a href="https://trendshift.io/repositories/151670?utm_source=repository-badge&amp;utm_medium=badge&amp;utm_campaign=badge-repository-151670" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/repositories/151670" alt="ZingerLittleBee%2FHeeler | Trendshift" width="250" height="55"/></a>

English | [简体中文](./README-zh.md) | [繁體中文](./README-zh-TW.md) | [日本語](./README-ja.md)

</div>

---

Heeler is a free, independent, open-source iPhone and iPad console for Claude Code, Codex, and other coding Agents running in **Herdr TUI, Herdr Core (Herdr desktop), Tmux, or Rex** over SSH. Agents keep running on your own machines, so your code never passes through our servers. See which Agent needs you, answer in native Chat or the real terminal, and get an encrypted notification the moment one goes Blocked or Done.

**[Website](https://heelerapp.com)** · **[Quick Start](#adding-a-machine)** · **[Documentation](https://docs.heelerapp.com)** ([Pairing](https://docs.heelerapp.com/pairing) · [Herdr TUI](https://docs.heelerapp.com/herdr-tui) · [Herdr Core](https://docs.heelerapp.com/herdr-core) · [Tmux](https://docs.heelerapp.com/tmux) · [Rex](https://docs.heelerapp.com/rex) · [Windows](https://docs.heelerapp.com/windows-setup)) · [Privacy](PRIVACY.md) · [Changelog](CHANGELOG.md)

## Screenshots

| Agent Console | Chat | Live terminal |
| --- | --- | --- |
| <img src="docs/images/console-iphone.png" width="240" alt="Agent Console listing Agents across Hosts with their status on iPhone" /> | <img src="docs/images/chat-iphone.png" width="240" alt="Chat showing an Agent's conversation as native messages on iPhone" /> | <img src="docs/images/live-terminal-iphone.png" width="240" alt="Agent's live terminal with Direct Input on iPhone" /> |

| Live Activity | Usage | Widgets |
| --- | --- | --- |
| <img src="docs/images/live-activity-iphone.png" width="240" alt="Lock-screen Live Activity tracking Agents on iPhone" /> | <img src="docs/images/usage-iphone.png" width="240" alt="Usage tab with 30 days of estimated API cost, Usage Limits, and a daily chart on iPhone" /> | <img src="docs/images/widgets-iphone.png" width="240" alt="Home Screen with Usage and Usage Limits widgets in small and medium sizes on iPhone" /> |

<details>
<summary>More screenshots</summary>

| Keyboard | Changes | Terminals |
| --- | --- | --- |
| <img src="docs/images/agent-iphone.png" width="240" alt="Agent Direct Input with shortcuts and a full Terminal Keyboard on iPhone" /> | <img src="docs/images/changes-iphone.png" width="240" alt="Changes listing a Checkout's staged and unstaged files on iPhone" /> | <img src="docs/images/terminal-iphone.png" width="240" alt="Terminals tab listing shell panes by Host and Workspace on iPhone" /> |

| Skills | Hosts | Lock Screen widgets |
| --- | --- | --- |
| <img src="docs/images/skills-iphone.png" width="240" alt="Composer Skills suggestions on iPhone" /> | <img src="docs/images/hosts-iphone.png" width="240" alt="Hosts tab listing each machine with its Servers and latency on iPhone" /> | <img src="docs/images/widgets-lock-iphone.png" width="240" alt="Lock Screen with Usage and Usage Limits accessory widgets on iPhone" /> |

</details>

<a href="docs/ipad-screenshots.md"><img src="docs/images/windowed-ipad.png" width="760" alt="Heeler in a floating iPad window" /></a>

[View iPad screenshots](https://heelerapp.com/ipad)

## Features

- **Console**: every Agent on every machine in one live list, sorted with Blocked first and filterable by Host. [Agents and Terminals guide](https://docs.heelerapp.com/agents-and-terminals)
- **Chat**: an Agent's conversation as native messages, with buttons to answer a Blocked Agent, across 10 coding Agents. [Chat guide](https://docs.heelerapp.com/chat) · [Agent support](https://docs.heelerapp.com/chat-agents)
- **Live terminal**: the Agent's real terminal, rendered by libghostty with native scrollback and selection, and a plain shell in the Agent's directory.
- **Notifications and Live Activities**: an end-to-end encrypted push when an Agent goes Blocked or Done, and your Agents on the Lock Screen and Dynamic Island. The relay cannot read the content. [Notifications guide](https://docs.heelerapp.com/notifications) · [Privacy](PRIVACY.md)
- **Usage**: Claude Code, Codex, and Antigravity CLI Usage Limits with their reset times, up to 30 days of Token Usage with its estimated API cost, and Home Screen and Lock Screen widgets. [Usage guide](https://docs.heelerapp.com/usage)
- **Composer**: draft with the full iOS keyboard or by voice (on-device dictation on iOS 26+ with no API key, or your own speech API key), then Send once. The tools keyboard adds Agent control keys, Skills, Snippets, and image or file attachments over SFTP. [Voice Input guide](https://docs.heelerapp.com/voice-input)
- **Reach from anywhere**: Tailscale, ZeroTier, EasyTier, and tailcat are built into the app, so the phone needs no VPN app. A Jump Host covers machines you cannot route to, and a Host can have several routes. [Overlay networks](https://docs.heelerapp.com/overlay-networks) · [Jump Host](https://docs.heelerapp.com/vps-jump-host-setup) · [Routes](https://docs.heelerapp.com/host-routes)
- **Also**: Try Demo mode before setting up SSH, QR pairing, SSH Certificates (**Settings > SSH Identity**), an optional **GitHub** tab for `gh` pull requests and issues, Worktrees, a Changes view of staged and unstaged files, a read-only Files browser and localhost Port Preview (macOS/Linux), Hand Off between Agents, 30 themes, and iPad with Magic Keyboard shortcuts, multiwindow, and drag and drop.

## Installation

Install Heeler from the [App Store](https://apps.apple.com/us/app/id6797263135) or [TestFlight](https://testflight.apple.com/join/aXSxRn4r). Tap **Try Demo** on first launch to explore Agents, Chat, Terminals, and Changes with no machine required.

To connect your own machine, turn on SSH and pick one of these backends:

| Backend | Pick it if you… | Runs on |
| --- | --- | --- |
| **[Herdr TUI](https://docs.heelerapp.com/herdr-tui)** | Want an Agent-first terminal workspace with Detailed Alerts and the Heeler plugin | macOS, Linux, Windows |
| **[Herdr Core](https://docs.heelerapp.com/herdr-core)** | Use the Herdr desktop app or want a standalone headless server | macOS, Linux, Windows |
| **[Tmux 3.3+](https://docs.heelerapp.com/tmux)** | Already live in `tmux` and want to keep your setup | macOS, Linux |
| **[Rex](https://docs.heelerapp.com/rex)** | Run a personal Rex server | macOS, Linux, Windows |

Notifications, Live Activities, and Usage come from the [Heeler plugin](plugin/README.md) on Herdr TUI or the shared [Host Helper](https://docs.heelerapp.com/host-helper) on Herdr Core, Tmux, and Rex. On Windows, see [Windows setup](https://docs.heelerapp.com/windows-setup).

## Adding a machine

Turn on the machine's OpenSSH server first (macOS: **System Settings > General > Sharing > Remote Login**; Linux: `sudo apt install openssh-server && sudo systemctl enable --now ssh`; Windows: [Windows setup](https://docs.heelerapp.com/windows-setup#1-enable-ssh)).

**Pair by QR code.** On a Mac or Linux machine running Herdr TUI, Herdr Core, Tmux, or Rex, run:

```bash
npx -y heeler-pair@latest
```

Scan the QR code in Heeler to add the Host with its addresses, host key fingerprint, and SSH key. [Pairing guide](https://docs.heelerapp.com/pairing)

**Or add manually.** Works for every backend, including Windows: [Add a Host manually](https://docs.heelerapp.com/add-a-host-manually) · [Herdr TUI](https://docs.heelerapp.com/herdr-tui) · [Herdr Core](https://docs.heelerapp.com/herdr-core) · [Tmux](https://docs.heelerapp.com/tmux) · [Rex](https://docs.heelerapp.com/rex) · [Windows setup](https://docs.heelerapp.com/windows-setup)

**Same Wi-Fi or away from home?** Connect directly on the same LAN. Away from home, use the built-in [overlay networks](https://docs.heelerapp.com/overlay-networks) (Tailscale, ZeroTier, EasyTier, tailcat, with no phone VPN app), [Cloudflare Tunnel](https://docs.heelerapp.com/cloudflare-tunnel), or a self-hosted [VPS Jump Host](https://docs.heelerapp.com/vps-jump-host-setup), and combine addresses with [multiple routes](https://docs.heelerapp.com/host-routes).

## How it connects

Heeler connects directly over SSH to a running backend, with no server changes and no extra packages required to connect. Private keys are generated on your device and stay in the iOS Keychain, and each Host's key is pinned by its Pairing Code or confirmed by fingerprint on first connect.

## Contributing

Heeler is SwiftUI on iOS 18+, with SSH from the repository-local `Packages/HeelerSSH` (libssh2 and OpenSSL) and terminal rendering from [libghostty-spm](https://github.com/lakr233/libghostty-spm). Issues and PRs are welcome: [CONTRIBUTING.md](CONTRIBUTING.md) covers layout, build, test, transport architecture, and conventions.

## Status

Released on the [App Store](https://apps.apple.com/us/app/id6797263135).
It is not yet available in every country or region; where it is missing, the
[TestFlight](https://testflight.apple.com/join/aXSxRn4r) build stays available.
Built for personal use first and shaped by daily driving, so expect rough edges and
fast iteration. Not affiliated with the Herdr or Rex projects.
