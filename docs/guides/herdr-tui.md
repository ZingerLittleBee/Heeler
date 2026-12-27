# Connect Herdr TUI

Herdr TUI is the terminal app you start with `herdr`. Heeler connects to it over SSH and shows its Workspaces, Agents, and terminals on your iPhone or iPad.

A Host can run Herdr TUI alongside [Herdr Core](herdr-core.md) (including the Herdr desktop app), [Tmux](tmux.md), and [Rex](rex.md), each as its own Server of the same Host. On macOS and Linux, the [Heeler plugin](#the-heeler-plugin) adds Agent Notifications, Live Activity, Usage, and Claude Code Answers.

## Before you start

- [Heeler](https://apps.apple.com/app/id6797263135) installed on your iPhone or iPad (see [Herdr on iPhone and iPad](https://heelerapp.com/herdr) for an overview and how Heeler compares with the official Herdr app).
- SSH enabled on the Host: [Prepare the Host](overlay-networks.md#prepare-the-host) for macOS or Linux, or [Windows setup](windows-setup.md#1-enable-ssh) for Windows.
- Herdr TUI 0.7.5 or newer installed and running, or 0.9.3 or newer on native Windows (see [Install and start Herdr TUI](#install-and-start-herdr-tui) below).
- Optional: [Node.js](https://nodejs.org/) 20 or newer (plus `npm` for building the [Heeler plugin](#the-heeler-plugin)) on macOS or Linux for QR pairing or the plugin. On Ubuntu 24.04 and Debian 12, `sudo apt install nodejs` installs Node 18, which is too old; install Node 20+ via [NodeSource](https://nodesource.com/), `fnm`, `nvm`, or Homebrew.
- A way for your phone to reach the Host: directly on the same network, over an [overlay network](overlay-networks.md), or through a [Jump Host](vps-jump-host-setup.md). A Host can have [multiple routes](host-routes.md).

## Install and start Herdr TUI

Install Herdr TUI from [herdr.dev/tui](https://herdr.dev/tui/) (`herdr.dev` itself leads to the Herdr desktop app). Then start it as the account Heeler signs in to:

```sh
herdr
```

`herdr --version` prints the version. A named session, started with `herdr --session work`, keeps its own Workspaces, and Heeler lists it as a Server of its own.

On Windows, follow [Windows setup](windows-setup.md), which also covers starting Herdr TUI automatically at boot.

## Add a Host

Start Herdr first. On macOS and Linux, the quickest way is to [scan a Pairing Code](pairing.md) with `npx -y heeler-pair@latest` (or [from Herdr TUI's plugin](pairing.md#pair-from-herdr-tuis-plugin)): it adds the Host with its key and fingerprint and goes straight to [choosing the Servers](#2-choose-the-servers). Otherwise add the Host by hand.

### 1. Connect

1. In **Hosts**, tap **+**, or **Add Manually** when empty.
2. Enter the **Address** and your SSH **User**. **More Options** has the port, a Jump Host and an overlay network.
3. Pick **Device Key**, **RSA Key**, or **Password**. For **Device Key**, copy the public-key line into `~/.ssh/authorized_keys` on macOS or Linux (`chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys`). On Windows, follow [Set up Device Key on Windows](windows-setup.md#set-up-device-key-on-windows).
4. Tap **Connect**, check the Host's key fingerprint, and tap **Trust and Continue**.

If the Host asks for a second step after your key or password, such as a Duo push or a one-time code, Heeler shows its question in a **Sign In** sheet: type the answer and tap **Continue**. When the answer isn't hidden as you type, such as `1` for a Duo push, turn on **Remember Answer** to have Heeler give it the next time; **Forget Sign-In Answer** on the Host's page clears it.

| Connect | Trust |
| --- | --- |
| <a href="images/hosts/add-host-connect.png"><img src="images/hosts/add-host-connect.png" width="260" alt="New Host sheet on the Connect step with Address, User, More Options, and the Connect button"></a> | <a href="images/hosts/add-host-trust.png"><img src="images/hosts/add-host-trust.png" width="260" alt="New Host sheet on the Trust step showing Trust this Host?, the key fingerprint, Copy the Command That Prints It, and Trust and Continue"></a> |

### 2. Choose the Servers

Heeler looks once without starting anything and lists what the machine runs:

<a href="images/hosts/add-host-servers.png"><img src="images/hosts/add-host-servers.png" width="300" alt="New Host sheet on the Servers step listing Herdr TUI, Herdr Core, and Tmux as checked and Rex as not running, an optional Name field, and Add Host with 3 Servers"></a>

| Heeler found | What to do |
| --- | --- |
| Herdr TUI | Leave it checked and tap **Add Host with 1 Server**. |
| Herdr TUI beside Herdr Core, Tmux, or Rex | Check each one you want in Heeler. They are all Servers of this one Host. |
| No Herdr TUI | Add the Host anyway. Start `herdr`, open the Host, tap **Scan Again**, and turn on **Herdr TUI**. |
| A named session | While it runs, it is listed as **Herdr TUI · name**: check each one you want. For one that is stopped, add the Host, open it, tap **Add by Name…**, choose **Herdr TUI**, type the name, and tap **Turn On**. |

Each Server has a switch on the Host's page. Tap a Server that is on to open its own page, with its checks and **Heeler Plugin** row; the Host's page also shows **Plugin & Helper** directly. The connection is the Host's, under **Routes**.

<a href="images/hosts/host-page.png"><img src="images/hosts/host-page.png" width="300" alt="Host page for Studio Mac showing Herdr TUI, Herdr Core, and Tmux running with their switches on, Rex not running, Scan Again, Add by Name…, Routes with the route in use, and Plugin & Helper"></a>

**It worked if** the Host's row in **Hosts** shows a green **Herdr TUI** tag and its Agents and terminals load. [Agents and Terminals](agents-and-terminals.md) covers what you can do from there.

## When it does not connect

Open the Host and tap **Herdr TUI**. **Preflight** runs five checks in order and stops at the first one that fails, with a line that says what to fix. Tap **Run Checks Again** after each fix.

| Check that fails | What to do |
| --- | --- |
| **SSH connection** | Heeler could not reach the Host or sign in. Fix what the line names: the address, the port, or the key or password. |
| **remote environment** | Heeler could not read a usable absolute home directory from the account's login shell. Fix shell startup errors or check the account's home directory on the Host, then tap **Run Checks Again**. |
| **Herdr installed**, with **No Herdr socket at …** | Herdr isn't installed, has never run as this account, or runs under another session name. Install and start Herdr, or add the named session with **Add by Name…**. |
| **Herdr server running**, with **Could not open the Herdr socket at …** | Start `herdr` on the Host. If it is running, set `AllowStreamLocalForwarding yes` in `sshd_config` and reload `sshd`. On Fedora, RHEL, and their rebuilds, see [SELinux on a Fedora or RHEL Host](selinux.md). |
| **protocol compatible** | Update Herdr on the Host. |

## The Console

Heeler maps your Herdr TUI session directly into the Console:

- **Workspaces, Tabs, and Panes:** Each Herdr Workspace is a Workspace card, each Herdr Tab is a Tab, and each pane is a Pane. With [Heeler plugin](#the-heeler-plugin) 0.4.0 or newer, you can also sync sidebar layout preferences from the plugin.
- **Agents and Terminals:** Recognized coding Agents appear in **Agents** with the status Herdr reports. Shells and other programs appear in **Terminals**.

| Status | What it means |
| --- | --- |
| **Working** | Running a turn. |
| **Idle** | Waiting at its prompt. |
| **Blocked** | Waiting for your answer. |
| **Error** | Reported an error and sorts with **Blocked**. |
| **Done** | Finished a turn while closed here. Opening the Agent clears **Done** on this device only. |
| **Unknown** | No status reported yet. Check `herdr integration status` on the Host if the program should report status. |

## Starting things

- **New Agent:** Tap **New Agent**, choose a Workspace, and pick an Agent from your login shell's `PATH` or a **Preset** from **Settings > Agents & Accounts**. Heeler starts Codex with `--no-daemon` unless your arguments set a session.
- **New Terminal:** Opens a shell pane in the chosen Workspace.
- **New Workspace:** Creates a new Workspace in Herdr TUI.
- **Rename, Move, and Copy Pane ID:** Use **Rename Agent**, **Rename Workspace**, **Rename Tab**, **Move to Workspace**, **Close Tab**, and **Copy Pane ID** from a row or **More** menu.
- **Worktrees:** On macOS and Linux, turn on **Start in a new worktree** in **New Agent** to check out a worktree in its own Workspace. Worktrees are not available on native Windows.

## Working with an Agent

Open an Agent to use [Chat](#chat) or its live terminal, with Direct Input or the Composer:

- **Take Over:** Unlike Herdr Core, Tmux, and Rex, a Herdr TUI terminal has one active viewer at a time. Opening a live terminal prompts to **Take Over** when another client holds it, and leaving the terminal detaches immediately so your desktop client is not held back.
- **Send and Stop:** **Send** pastes your draft and presses Enter once it verifies the same Agent holds the pane. While **Working** with an empty draft, **Send** becomes **Stop** (while **Blocked**, answer the prompt from the card or terminal).
- **Add:** Tap **Add** in the Composer or Direct Input, then **Add Image**, **Take Photo**, **Paste Image**, or **Add File**, to upload over SFTP (up to 16 MiB for images and 64 MiB for files, on macOS, Linux, and native Windows) and insert its path.
- **Files, Changes, and Skills:** **Files**, **Changes**, and **Skills** work on macOS and Linux; on native Windows, the **Files** browser, **Changes**, and **Skills** are unavailable.
- **Close:** Closing a Tab or Pane ends it in Herdr TUI.
- **Slow connection:** While a connection check waits on a slow link, an open Agent's title reads **Connection slow…** and input pauses until the Host answers or Heeler reconnects.

## The Heeler plugin

The Heeler plugin runs inside Herdr TUI on macOS and Linux. Connecting, terminals, and Chat work without it. With it you also get:

- [Agent Notifications and Live Activity](notifications.md), also with Heeler closed, including **Detailed Alerts** (tab and folder details, unique to Herdr TUI).
- [Usage](usage.md): Token Usage and Usage Limits.
- [Claude Code Answers](chat.md#claude-code-answers) in Chat (plugin 0.16.0 or newer).
- Optional [pairing directly from Herdr TUI](pairing.md#pair-from-herdr-tuis-plugin) and sidebar layout sync (plugin 0.4.0 or newer).

Install it on the Host. Building the plugin needs Node.js 20 or newer and `npm` (on Ubuntu 24.04 and Debian 12, avoid `apt`'s Node 18):

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

Or install it from Heeler: open the Host in **Hosts**, scroll to **Plugin & Helper** (or tap the **Herdr TUI** Server), tap **Heeler Plugin**, and tap **Install Plugin**.

**It worked if** the **Heeler Plugin** row shows a version. When a newer plugin is out, the same row (and the **Updates** card in **Hosts**) offers **Update Plugin**: see [Update the Heeler plugin and Host Helper](updates.md).

The plugin doesn't run on native Windows, where the row reads **Not supported on Windows**. [Herdr Core](herdr-core.md), [Tmux](tmux.md), and [Rex](rex.md) Hosts use the shared [Host Helper](host-helper.md) instead.

## Chat

**Run on: Mac or Linux**

On Herdr TUI, Chat follows each Agent through Herdr's integration for its program. Check them:

```sh
herdr integration status
```

If a program doesn't read `current`, install its integration, then restart that Agent:

```sh
herdr integration install claude
```

Replace `claude` with `codex`, `pi`, `omp`, `grok`, `opencode`, `antigravity-cli`, or `droid` as needed.

| Program | Session notes |
| --- | --- |
| Claude Code | Supported on macOS, Linux, and native Windows. With [Heeler plugin](#the-heeler-plugin) 0.16.0+ on macOS and Linux, Chat uses the Claude Answer Hook to send answers directly instead of terminal keypresses ([Claude Code Answers](chat.md#claude-code-answers)). |
| Codex | Supported on macOS, Linux, and native Windows. Start with `codex --no-daemon`: see [Codex](chat.md#codex). |
| Pi | Supported on macOS, Linux, and native Windows. Install Herdr's `pi` integration on macOS and Linux. |
| Oh My Pi | Supported on macOS, Linux, and native Windows. Install Herdr's `omp` integration on macOS and Linux. |
| Grok Build | Supported on macOS, Linux, and native Windows. Install Herdr's `grok` integration on macOS and Linux. |
| OpenCode | Supported on macOS and Linux. Requires OpenCode 2.x plus `sqlite3` or `python3` on the Host. For a custom launcher or database, see [OpenCode under another name](chat.md#opencode-under-another-name). |
| Antigravity CLI | Supported on macOS, Linux, and native Windows. Install Herdr's `antigravity-cli` integration on macOS and Linux. |
| Amp | Supported on macOS and Linux. Uses Heeler's Amp plugin: see [Antigravity CLI and Amp](chat.md#antigravity-cli-and-amp). |
| Droid | Supported on macOS, Linux, and native Windows. Install Herdr's `droid` integration on macOS and Linux: see [Droid](chat.md#droid). |
| Devin CLI | Supported on macOS and Linux. Requires a local Devin session and Python 3 on the Host: see [Devin CLI](chat.md#devin-cli). |

- **Native Windows (Heeler 0.1.25+):** 7 programs (Claude Code, Codex, Grok Build, Pi, Oh My Pi, Antigravity CLI, and Droid) work over SFTP; OpenCode, Amp, and Devin CLI open on their terminal. See [Windows setup](windows-setup.md#supported-features-and-further-checks).

**It worked if** opening the Agent shows **Show Chat** and its conversation. If Chat reads **Waiting for Conversation**, see [Chat troubleshooting](chat-troubleshooting.md#waiting-for-conversation).

## Known limits

- The Heeler plugin, and with it Agent Notifications, Live Activity, Usage, and Claude Code Answers, needs macOS or Linux.
- QR pairing needs macOS or Linux. Add a Windows Host by hand.
- On native Windows, the **Files** browser, **Changes**, **Skills**, **Worktrees**, and **Resume** are unavailable (Composer uploads over SFTP and 7-program Chat still work).

Last checked on 2026-12-27 against Herdr 0.9.5 and Heeler plugin 0.16.0.
