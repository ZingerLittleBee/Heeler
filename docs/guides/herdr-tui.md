# Connect Herdr TUI

Connect Heeler over SSH to Herdr TUI (`herdr`) on macOS, Linux (Herdr 0.7.5+), or native Windows (Herdr 0.9.3+).

A Host can run Herdr TUI alongside [Herdr Core](herdr-core.md), [Tmux](tmux.md), and [Rex](rex.md), each as its own Server (see [Herdr on iPhone and iPad](https://heelerapp.com/herdr) for how Heeler compares with the official Herdr app).

## Install and start Herdr TUI

Install Herdr TUI from [herdr.dev/tui](https://herdr.dev/tui/) (`herdr.dev` leads to the Herdr desktop app) and start it as the SSH account Heeler signs in with:

```sh
herdr
```

Check your version with `herdr --version`. A named session (`herdr --session work`) keeps its own Workspaces and appears in Heeler as a separate Server. On Windows, follow [Windows setup](windows-setup.md) (which also covers starting Herdr TUI at boot).

## Connect

Start `herdr` before connecting:

- **macOS or Linux (fastest):** [Scan a Pairing Code](pairing.md) with `npx -y heeler-pair@latest`, or [pair from Herdr TUI's plugin](pairing.md#pair-from-herdr-tuis-plugin).
- **Manual setup (or Windows):** Follow [Add a Host manually](add-a-host-manually.md) (or [Windows setup](windows-setup.md#1-enable-ssh)).
- **Named sessions:** Running sessions appear as **Herdr TUI · name**. To pre-add a stopped session, open the Host, tap **Add by Name…**, choose **Herdr TUI**, enter the name, and tap **Turn On**.

**It worked if** the Host's row in **Hosts** shows a green **Herdr TUI** tag and its Agents and terminals load in [Agents and Terminals](agents-and-terminals.md).

## When it does not connect

Open the Host and tap **Herdr TUI**. **Preflight** runs five checks in order and stops at the first failure. Tap **Run Checks Again** after each fix.

| Check that fails | What to do |
| --- | --- |
| **SSH connection** | Heeler could not reach the Host or sign in. Fix what the line names: the address, the port, or the key or password. |
| **remote environment** | Heeler could not read a usable absolute home directory from the account's login shell. Fix shell startup errors or check the account's home directory on the Host, then tap **Run Checks Again**. |
| **Herdr installed**, with **No Herdr socket at …** | Herdr isn't installed, has never run as this account, or runs under another session name. Install and start Herdr, or add the named session with **Add by Name…**. |
| **Herdr server running**, with **Could not open the Herdr socket at …** | Start `herdr` on the Host. If it is running, set `AllowStreamLocalForwarding yes` in `sshd_config` and reload `sshd`. On Fedora, RHEL, and their rebuilds, see [SELinux on a Fedora or RHEL Host](selinux.md). |
| **protocol compatible** | Update Herdr on the Host. |

## What is unique to Herdr TUI

- **Take Over:** Unlike Herdr Core, Tmux, and Rex, a Herdr TUI terminal has one active viewer at a time. Opening an Agent's live terminal takes over automatically without prompting and detaches immediately when you leave so your desktop client isn't held back. Shell terminals opened from **Terminals** prompt to **Take Over** when another client holds them.
- **Status reporting:** Herdr TUI reports **Working**, **Idle**, **Blocked**, **Done**, and **Unknown** (no **Error** status). Opening an Agent clears **Done** on the Herdr TUI server. If an Agent shows **Unknown**, check `herdr integration status` on the Host.
- **Worktrees and native Windows:** **Start in a new worktree** in **New Agent** works on macOS, Linux, and native Windows. **Files**, **Changes**, **Skills**, and **Resume** are macOS and Linux only (Composer SFTP uploads up to 16 MiB images / 64 MiB files work on all three platforms). See [Windows setup](windows-setup.md#supported-features-and-further-checks).
- **Layout, actions, and slow links:** Workspaces, Tabs, and Panes map 1:1 to Herdr TUI; **Rename**, **Move to Workspace**, **Close Tab**, and **Copy Pane ID** act directly on Herdr. With [Heeler plugin](#the-heeler-plugin) 0.4.0+, sidebar layout preferences sync too. While a connection check waits on a slow link, an open Agent's title reads **Connection slow…** and input pauses until it answers or reconnects.

## Group helper Workspaces under a lead

Herdr does not record which Workspace started another. When whatever starts a helper Workspace (a lead Agent, a tool's own configuration, or a script of yours) names the lead, Heeler shows the helper in its lead's group in [**By Group**](agents-and-terminals.md#browse-by-group), in the rail and in the Agents list.

Name the lead by setting the `heeler_lead` token on the helper Workspace. Its value is the lead's id: a Workspace id on Herdr, the one `herdr workspace list` shows (a session id on [Tmux](tmux.md) and [Rex](rex.md)):

```sh
herdr workspace report-metadata <helper workspace id> --source <name> --token "heeler_lead=<lead workspace id>"
```

`<name>` is any name for what sets the token. Heeler only reads the token. It never sets or changes one, it installs no hook, and a token only places a card: it never lets anything act on a Workspace.

- **Where a helper goes:** If you put the lead in one of your groups, the helper joins that group. Otherwise the lead and its helpers share an automatic group named for the lead. A helper of a helper joins the same group as its lead.
- **Your groups win:** A Workspace you put in a group stays there, whatever its token says. An automatic group is worked out again at every refresh and is never saved as a group, so it cannot be renamed, moved, or deleted. A Workspace that names a lead cannot be taken out of its lead's group; drag it into a group of your own to keep it somewhere else.
- **In By Workspace:** The helper's card follows its lead's card, with the helpers in the Host's order, and the group ranks with its most urgent Agent. Pinning a lead or a helper moves the whole group, and only the pinned card shows as pinned. Your own groups do not apply there. A helper whose lead has no Agent card follows the nearest lead that has one.
- **When nothing is grouped:** A token that names a Workspace that is not on the Host is ignored. A Workspace whose repository's worktrees name two different leads, or whose leads form a loop, is left where it was; a lead in one of your groups ends a loop, and its helpers follow it there. A lead is only looked up on the Host the token is on, so Workspaces on different Hosts never join.

## The Heeler plugin

The Heeler plugin runs inside Herdr TUI on macOS and Linux. Connecting, terminals, and Chat work without it; installing it adds:

- [Agent Notifications and Live Activity](notifications.md) even with Heeler closed, including **Detailed Alerts** (tab and folder details, unique to Herdr TUI).
- [Usage](usage.md) (Token Usage, Usage Limits, and widgets).
- [Claude Code Answers](#claude-code-answers) in Chat (plugin 0.16.0+).
- Optional [pairing from Herdr TUI](pairing.md#pair-from-herdr-tuis-plugin) and sidebar layout sync (plugin 0.4.0+).

Install it from the Host (needs Node.js 20+ and `npm`; see [Pairing](pairing.md) for Node 20+ setup on Ubuntu/Debian):

```sh
herdr plugin install ZingerLittleBee/Heeler --ref plugin --yes
```

Or install from Heeler under **Plugin & Helper** on the Host's page (**Herdr TUI > Heeler Plugin > Install Plugin**).

**It worked if** the **Heeler Plugin** row shows a version. Update it anytime from the same row or the **Updates** card: see [Update the Heeler plugin and Host Helper](updates.md).

The plugin does not run on native Windows (where the row reads **Not supported on Windows**). [Herdr Core](herdr-core.md), [Tmux](tmux.md), and [Rex](rex.md) Hosts use [Host Helper](host-helper.md) instead.

## Claude Code Answers

On a **Herdr TUI** Host only (with [Heeler plugin](#the-heeler-plugin) 0.16.0+), Chat can send your answers to Claude Code directly through a hook instead of pressing keys in its terminal. On **Herdr Core**, **Tmux**, and **Rex** Hosts, answering a **Blocked** card sends terminal keypresses directly (Tmux's separate [Claude Code hooks](tmux.md#claude-code-hooks) report Agent status only, not Chat answers).

1. In **Hosts**, open the Host, then its **Herdr TUI** Server.
2. Under **Claude Code Answers**, tap **Add Hooks** and review the addition to Claude Code's `settings.json`.
3. Tap **Apply This Change**.

**It worked if** the row reads **On**. To undo it, tap **Remove Hooks**.

## Chat

**Run on: Mac, Linux, or Windows**

On Herdr TUI, Chat follows each Agent through Herdr's integration for that program. Check them on the Host:

```sh
herdr integration status
```

If a program does not read `current`, install its integration and restart that Agent (replace `claude` with `codex`, `pi`, `omp`, `grok`, `opencode`, `antigravity-cli`, or `droid`):

```sh
herdr integration install claude
```

- **Supported programs & per-agent setup:** All 10 programs work on macOS and Linux; see [Chat](chat.md) and [Chat agents](chat-agents.md) for details, including `codex --no-daemon`, Amp's plugin, and [OpenCode custom launchers](chat-agents.md#opencode).
- **Native Windows:** 6 programs (Claude Code, Codex, Grok Build, Pi, Oh My Pi, and Antigravity CLI) work over SFTP (Heeler 0.1.25+), and OpenCode and Droid work through Windows PowerShell (Heeler 0.1.31+); Amp and Devin CLI open on their terminal. See [Windows setup](windows-setup.md#supported-features-and-further-checks).

**It worked if** opening the Agent shows **Show Chat** and its conversation. If Chat reads **Waiting for Conversation**, see [Chat troubleshooting](chat-troubleshooting.md#waiting-for-conversation).

Last checked on 2026-12-27 against Herdr 0.9.5 and Heeler plugin 0.16.0.
