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

Heeler is a free, independent, open-source agent console and **Herdr mobile client** for Claude Code, Codex, and other coding Agents on iPhone and iPad. Agents keep running on your own machines in Herdr TUI, the Herdr desktop app (Herdr Core), Tmux, or Rex, and Heeler connects to them over SSH, so your code never passes through our servers. See which Agent needs you, answer in native Chat or the real terminal, and get an encrypted notification the moment one goes Blocked or Done.

**[Website](https://heelerapp.com)** · **[Quick Start](#adding-a-machine)** · **[Documentation](https://docs.heelerapp.com)** ([Pairing](https://docs.heelerapp.com/pairing) · [Tmux](https://docs.heelerapp.com/tmux) · [Windows](https://docs.heelerapp.com/windows-setup)) · [Privacy](PRIVACY.md) · [Changelog](CHANGELOG.md)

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

- **Console**: every Agent on every machine in one live list, sorted with Blocked first and filterable by Host.
- **Chat**: an Agent's conversation as native messages, with buttons to answer a Blocked Agent. For Claude Code, Codex, Pi, Oh My Pi, Grok Build, OpenCode, Antigravity CLI, Droid, Amp, and Devin CLI on macOS and Linux, and for fewer programs on native Windows. [Chat guide](https://docs.heelerapp.com/chat)
- **Live terminal**: the Agent's real terminal, rendered by libghostty with native scrollback and selection, and a plain shell in the Agent's directory.
- **Notifications and Live Activities**: an end-to-end encrypted push when an Agent goes Blocked or Done, and your Agents on the Lock Screen and Dynamic Island. The relay cannot read the content. [Privacy](PRIVACY.md)
- **Usage**: Claude Code, Codex, and Antigravity CLI Usage Limits with their reset times, up to 30 days of Token Usage with its estimated API cost, and Home Screen and Lock Screen widgets. [Usage guide](https://docs.heelerapp.com/usage)
- **Composer**: draft with the full iOS keyboard or by voice (on-device dictation on iOS 26+ with no API key, or your own speech API key), then Send once. The tools keyboard adds Agent control keys, Skills, and Snippets, and you can attach a photo or a file up to 64 MiB. [Voice Input guide](https://docs.heelerapp.com/voice-input)
- **Reach from anywhere**: Tailscale, ZeroTier, EasyTier, and tailcat are built into the app, so the phone needs no VPN app. A Jump Host covers machines you cannot route to, and a Host can have several routes. [Overlay networks](https://docs.heelerapp.com/overlay-networks) · [Jump Host](https://docs.heelerapp.com/vps-jump-host-setup) · [Routes](https://docs.heelerapp.com/host-routes)
- **Also**: Try Demo mode before setting up SSH, QR pairing, SSH Certificates (**Settings > SSH Identity**), an optional **GitHub** tab for `gh` pull requests and issues, Worktrees, a Changes view of staged and unstaged files, a read-only Files browser and localhost Port Preview (macOS/Linux), Hand Off between Agents, 30 themes, and iPad with Magic Keyboard shortcuts, multiwindow, and drag and drop.

## Installation

Install Heeler from the [App Store](https://apps.apple.com/us/app/id6797263135) or [TestFlight](https://testflight.apple.com/join/aXSxRn4r). Tap **Try Demo** on first launch to explore Agents, Chat, Terminals, and Changes with no machine required.

To connect your own machine, turn on SSH and pick one of these backends:

| Backend | Pick this if… | Runs on | Guide |
| --- | --- | --- | --- |
| **[Herdr TUI](https://herdr.dev/tui/)** | You want an Agent-first terminal workspace with built-in QR pairing, notifications, and Usage via the Heeler plugin. | macOS, Linux, Windows (0.9.3+) | [Herdr TUI](https://docs.heelerapp.com/herdr-tui) · [Pair by scanning](https://docs.heelerapp.com/pairing) · [Windows setup](https://docs.heelerapp.com/windows-setup) |
| **[Herdr desktop / Herdr Core](https://herdr.dev/download/)** | You use the Herdr desktop app or want a standalone static server binary on Linux ([herdr.dev/core](https://herdr.dev/core/)). | macOS, Linux, native Windows | [Connect Herdr Core](https://docs.heelerapp.com/herdr-core) |
| **Tmux 3.3+** | You already live in `tmux` on macOS or Linux and don't want to switch multiplexers. | macOS, Linux | [Connect Tmux](https://docs.heelerapp.com/tmux) |
| **[Rex](https://www.superlogical.com/rex/docs/linux/installation)** | You run a personal Rex server (`rex server install` / `rex server start`). | macOS, Linux, native Windows | [Connect Rex](https://docs.heelerapp.com/rex) |

## Adding a machine

Turn on the machine's OpenSSH server first (macOS: **System Settings > General > Sharing > Remote Login**; Linux: `sudo apt install openssh-server && sudo systemctl enable --now ssh`; Windows: [Windows setup](https://docs.heelerapp.com/windows-setup#1-enable-ssh)).

**Scan a Pairing Code.** On a macOS or Linux machine running Herdr TUI (Herdr 0.7.5+, Node 20+; open `herdr` first), run:

```bash
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
herdr plugin action invoke heeler.pair
```

Scan the code it shows and the machine is added as a Host, with its addresses, host key fingerprint, and SSH key in place. On a machine without Herdr TUI, such as one that runs Herdr Desktop / Herdr Core, Tmux, or Rex, `npx -y heeler-pair@latest` shows the same code (Node 20+, Heeler 0.1.21+; on Ubuntu 24.04 / Debian 12, `apt` ships Node 18 so install Node 20+ via NodeSource, `fnm`, or `nvm`). [Pairing guide](https://docs.heelerapp.com/pairing)

**Or enter the address.** This works for every backend, including Windows. In **Hosts**, tap **+** (or **Add Manually** when empty), enter the address and your SSH user, verify the fingerprint with **Trust and Continue**, and Heeler lists what the machine runs: Herdr TUI, Herdr Core, each Tmux server, and Rex. One Host can carry several of them. [Connect Herdr Core](https://docs.heelerapp.com/herdr-core) · [Connect Tmux](https://docs.heelerapp.com/tmux) · [Connect Rex](https://docs.heelerapp.com/rex) · [Windows setup](https://docs.heelerapp.com/windows-setup)

**Same Wi-Fi or away from home?**

| Network option | Phone VPN app? | Account / VPS? | Best for | Guide |
| --- | --- | --- | --- | --- |
| **Same LAN / Wi-Fi** | No | Neither | Fastest start at home or office | [Pairing](https://docs.heelerapp.com/pairing) |
| **Tailscale** | No (built in) | Free account | Most people away from home (recommended) | [Tailscale](https://docs.heelerapp.com/tailscale) |
| **ZeroTier** | No (built in) | Account | Existing ZeroTier networks | [ZeroTier](https://docs.heelerapp.com/zerotier) |
| **EasyTier** | No (built in) | No account (VPS relay away from LAN) | Account-free mesh | [EasyTier](https://docs.heelerapp.com/easytier) |
| **tailcat** | No (built in) | Neither | One-machine tunnel, no account | [tailcat](https://docs.heelerapp.com/tailcat) |
| **Cloudflare Tunnel** | Yes (or VPS) | Cloudflare account | Zero open ports via Cloudflare Zero Trust | [Cloudflare Tunnel](https://docs.heelerapp.com/cloudflare-tunnel) |
| **VPS Jump Host** | No | Debian/Ubuntu VPS | Self-hosted reverse SSH tunnel | [Jump Host](https://docs.heelerapp.com/vps-jump-host-setup) |

Give a Host [several routes](https://docs.heelerapp.com/host-routes) (for example LAN + Tailscale) so it works seamlessly at home and away.

## How it connects

Heeler needs only SSH access and a running backend: no server changes, and no extra packages to connect.

- **Herdr TUI**: Herdr's JSON API over stream-local forwarding to `herdr.sock`, with terminals on an SSH PTY. OpenSSH allows the forwarding by default, though [SELinux on Fedora or RHEL](https://docs.heelerapp.com/selinux) can deny it.
- **Herdr Core**: one framed link to the core's socket.
- **Tmux**: control mode, attached per Pane alongside your desktop clients, with Agent status reported by Claude Code hooks, Pi/Oh My Pi extensions, and the optional Host Helper.
- **Rex**: one WebSocket link to a running Rex server (over its Unix socket on macOS/Linux, or Rex's stdio bridge on native Windows), plus one channel per open terminal. Heeler never starts a Rex server. On native Windows, Rex Chat supports Claude Code, Grok Build, Pi, and Oh My Pi.

On macOS and Linux Hosts, notifications, Live Activities, and Usage come from the [Heeler plugin](plugin/README.md) on Herdr TUI and from the optional Host Helper on Herdr Core, Tmux, and Rex. [Update the plugin and Host Helper](https://docs.heelerapp.com/updates)

Private keys are generated on the device and stay in the Keychain. A Host's key is pinned by its Pairing Code or confirmed by fingerprint on first connect.

## Opening an Agent from another app

```text
heeler://agent?host=my-mac&session=work&pane=w1%3Ap1
```

`host` is a saved Host's address or name (case is ignored), `session` is the Herdr session (leave it out for the default), and `pane` is the pane id (leave it out to open the Console). Percent-encode each value, with `%20` for a space rather than `+`. A Tmux pane id (`%` and a number) is looked up among the Tmux Hosts, where `session` is the socket name. A Rex pane id, `<session id>/<block id>`, is looked up among the Rex Hosts, and its link leaves `session` out, since a Rex Host has none. Any other pane id is looked up among the Herdr TUI Hosts, and only when none matches, among the Herdr Core Hosts, where `session` is the Herdr Core session. A link that matches no saved Host, or more than one, opens the Console.

## Contributing

Heeler is SwiftUI on iOS 18+, with SSH from the repository-local `Packages/HeelerSSH` (libssh2 and OpenSSL) and terminal rendering from [libghostty-spm](https://github.com/lakr233/libghostty-spm). Issues and PRs are welcome: [CONTRIBUTING.md](CONTRIBUTING.md) covers layout, build, test, and conventions.

## Status

Released on the [App Store](https://apps.apple.com/us/app/id6797263135).
It is not yet available in every country or region; where it is missing, the
[TestFlight](https://testflight.apple.com/join/aXSxRn4r) build stays available.
Built for personal use first and shaped by daily driving, so expect rough edges and
fast iteration. Not affiliated with the Herdr project.
