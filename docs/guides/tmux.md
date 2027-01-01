# Connect Tmux

Connect Heeler over SSH to a Tmux server (**Tmux 3.3 or newer**) running on macOS or Linux, alongside [Herdr TUI](herdr-tui.md), [Herdr Core](herdr-core.md), and [Rex](rex.md). Each Tmux socket is a Server of its Host in Heeler. Native Windows is not supported (run Tmux inside WSL over SSH instead).

## Install or upgrade Tmux

Check your installed version with `tmux -V`. Heeler requires **Tmux 3.3 or newer** (3.5+ adds `extended-keys` support for **Shift-Return**):

- **macOS (Homebrew):** `brew install tmux`
- **Ubuntu 24.04+ / Debian 12+:** `sudo apt update && sudo apt install tmux` (ships 3.3a / 3.4)

<details>
<summary>Ubuntu 22.04, AlmaLinux 9, or Rocky Linux 9 (system package is 3.2a)</summary>

System packages on Ubuntu 22.04, AlmaLinux 9, and Rocky Linux 9 ship Tmux 3.2a, which is too old. Install a newer build via [Homebrew on Linux](https://brew.sh/) (`brew install tmux`), `conda`/`pixi` (`conda install -c conda-forge tmux`), a static build from [tmux-builds](https://github.com/tmux/tmux-builds/releases), or [building from source](https://github.com/tmux/tmux/wiki/Installing), and ensure it is on your login shell's `PATH`.

</details>

## Connect

Heeler never starts Tmux when connecting or checking. On macOS, start `tmux` (or `tmux -L <name>`) first; on Linux, you can start it ahead of time, tap **Start Tmux** on the Server's page, or let **New Workspace** start it later:

- **Fastest:** [Scan a Pairing Code](pairing.md) with `npx -y heeler-pair@latest`.
- **Manual setup:** Follow [Add a Host manually](add-a-host-manually.md).
- **Multiple sockets (`tmux -L <name>`):** Each socket appears as **Tmux · name**. To pre-add a stopped socket, open the Host, tap **Add by Name…**, choose **Tmux**, enter the `-L` socket name (blank for `default`), and tap **Turn On**. Custom socket file paths (`tmux -S <path>`) are not supported.

**It worked if** the Host's row shows a green **Tmux** tag, the Host's page lists Tmux as **Running** with its version, and the Server's page shows **Tmux server running** passing. See [Agents and Terminals](agents-and-terminals.md) for everyday use.

## When it does not connect

While the Tmux server is stopped, Heeler rechecks on its own, or you can tap **Run Checks Again**:

| Host reads | What to do |
| --- | --- |
| **No Tmux server running** | Start `tmux` (or `tmux -L <name>`) on the Host, or on Linux tap **Start Tmux** on the Server's page or use **New Workspace** in **New Agent** or **New Terminal**. |
| **Start Tmux on the Mac first** | Shown on macOS when **New Workspace** runs with no server, because a server started over SSH would lack your Mac login session and keychain. Start `tmux` in Terminal on the Mac. |
| **Tmux is not installed** | Install Tmux 3.3 or newer on your login shell's `PATH`, then tap **Run Checks Again**. |
| **Update required** | Upgrade Tmux on the Host to 3.3 or newer, then tap **Run Checks Again**. |

On Linux when no Tmux server is running, tap **Start Tmux** under the checks and confirm **Start**, or choose **New Workspace** in **New Agent** or **New Terminal** to start Tmux via your interactive login shell so new windows inherit your shell setup.

> [!NOTE]
> The Server's page warns if variables from an agent session leaked into Tmux and shows how to clear them.

## What is unique to Tmux

- **Layout, titles, and actions:** Each Tmux session is a Workspace, each window is a Tab (multi-session linked windows appear once), and each pane is a Pane without altering your Tmux options or key bindings. Explicitly named windows (**Rename Tab** or **Tab Name**) lead their Terminal rows. **New Agent** opens a new window in the background without stealing your desktop client's active window; **Worktrees** check out `~/.heeler/worktrees/<repository>/<branch>` in their own Tmux session; **Move to Workspace** detaches one pane from a split or moves a single-pane window (explaining any conflict if another session also holds it). When Grok Build shows **Unknown**, tap **Unknown > Turn On Grok Build's Status > Apply This Change** and install [Host Helper](host-helper.md) (revert anytime via **Undo** or **Harness Edits**).
- **Helper sessions:** Tmux does not record which session started another. Set the `@heeler-lead` option on the helper session to the lead's id, a session id (`#{session_id}`, for example `$0`), and Heeler shows the helper in its lead's group in **By Group**: `tmux set-option -t <helper session> @heeler-lead '<lead session id>'`. Heeler only reads the option and never sets it. A session whose panes name different leads is left alone. The rules for where a helper goes are in [Group helper Workspaces under a lead](herdr-tui.md#group-helper-workspaces-under-a-lead).
- **Window sizing and concurrent viewers:** While you view a Pane, Heeler sizes that window to fit your screen by temporarily setting `ignore-size` on other non-control clients on the same window (a desktop terminal on that window may appear clipped or padded, and other windows on that client also stay at their current size until you leave), then clears `ignore-size` and hands sizing back when you leave, hide, or disconnect. Any viewer can type without a Take Over step; Templates and pane zoom are unavailable.
- **Scrolling and copy-mode exit:** In mouse-tracking apps, dragging scrolls and taps click regardless of Tmux's `mouse` setting (exit Tmux copy mode on the desktop first for scrolling/taps). Typing, pasting, **Send**, **Stop**, and tapping **Blocked** prompt buttons in the terminal or Chat automatically exit Tmux copy mode or any other Tmux mode first.
- **Stop while Blocked:** While **Working** or **Blocked** with an empty draft, **Send** becomes **Stop** for every supported Agent, Grok Build included. When **Send** or **Stop** cannot finish cleanly, the Composer keeps your draft and shows recovery notices (the same notices listed in [Herdr Core](herdr-core.md)).

### Newline keys in Direct Input

Under Tmux's default `extended-keys off`, Tmux does not pass modified Return keys through as distinct keys, and Heeler withholds disabled keys so their names are never typed as text:

| Key | Behavior in Tmux |
| --- | --- |
| **Control-J** | Inserts a new line in Claude Code, Codex, Grok Build, OpenCode, Pi, and Oh My Pi without changing Tmux settings. |
| **Option-Return** | Inserts a new line in Claude Code, Codex, Grok Build, OpenCode, and Oh My Pi; submits in Pi. |
| **Shift-Return** | Inserts a new line in Claude Code, OpenCode, Pi, and Oh My Pi on Tmux 3.5+ when `~/.tmux.conf` sets `set -g extended-keys on`. In Codex and Grok Build, use **Control-J** or **Option-Return**. |

<details>
<summary>Known limits on Tmux</summary>

- **Tmux older than 3.5:** **Shift-Return** never reaches the Agent; use **Control-J** (or **Option-Return** outside Pi).
- **`window-size manual` and unreadable clients:** Under `window-size manual`, Tmux ignores client sizes so Heeler leaves the window at its manual size; if reading the client list fails, Heeler leaves window size alone.
- **No `Connection slow…` indicator yet:** Unlike Herdr TUI, Herdr Core, and Rex, Tmux Hosts do not yet show **Connection slow…** in an open Agent's title.
- **Pi and Oh My Pi extensions:** Report **Idle**, **Working**, **Done**, and **Error** (not **Blocked**); starting Pi via `npx` does not load the extension.
- **Already-redirected pane output:** Heeler leaves panes whose output you already redirect alone, so Codex, Grok Build, OpenCode, Oh My Pi, and Antigravity CLI stay **Unknown** there.
- **Wrapper scripts:** Scripts that spawn an Agent as a child stay in **Terminals**; end with `exec` (for example `exec claude "$@"`) so the Agent leads the pane.

</details>

## Claude Code hooks

Claude Code Agents launched from **New Agent** report **Working**, **Blocked**, **Done**, **Error**, and their session automatically without editing `~/.claude/settings.json`.

To get the same status and [Chat](#chat) session hint for Claude Code Agents you start yourself in a Tmux terminal:

1. Open the Host in **Hosts**, tap its **Tmux** Server, and find **Claude Code Hooks**.
2. On **Default** (`~/.claude/settings.json`), or any added [Claude Code Account](usage.md#add-accounts-for-usage-limits), tap **Add Hooks**.
3. Review the settings diff and script files, then tap **Apply This Change**.

**It worked if** that root's row reads **On**.

- The hooks work without [Host Helper](host-helper.md) and do nothing when Claude Code runs outside Tmux (including under Herdr TUI or Herdr Core).
- Untrusted folders read **Unknown** until you accept Claude Code's trust prompt. After approving a long tool, an Agent can stay **Blocked** while it runs (**Stop** stays available); interrupting with Esc on desktop can leave it **Working** until its next event.
- Remove anytime via **Claude Code Hooks > Remove Hooks > Apply This Change**.

## Chat

Chat works for all 10 programs on Tmux without resizing your Tmux window: see [Chat](chat.md) and [Chat agents](chat-agents.md) for the full matrix and per-agent setup.

- **Claude Code:** Follows `/clear` and `/resume` automatically when launched via **New Agent** or with [Claude Code hooks](#claude-code-hooks); otherwise use **Choose a Conversation**.
- **Fallback & background reading:** When Chat cannot prove the session, **Choose a Conversation** remembers your pick for that Pane until the Agent or Tmux server ends. Heeler reads identified conversations in the background after connecting (OpenCode, Amp, and Devin CLI read while open).

## Host Helper

Everyday terminals and Chat work without it. Install the shared [Host Helper](host-helper.md) once per Host ([Install the Helper](host-helper.md#install-the-helper), [Check or repair](host-helper.md#check-or-repair)) to add [Notifications](notifications.md), Live Activity, [Usage](usage.md), OSC 7501 status for Codex, Grok Build, OpenCode, Oh My Pi, and Antigravity CLI, Pi/Oh My Pi Chat extensions, and desktop Esc cleanup for Claude Code. Removing Host Helper leaves any [Claude Code hooks](#claude-code-hooks) working.

Last checked on 2026-12-27 against macOS, Debian 12, and Ubuntu 24.04 Hosts with Tmux 3.3, 3.3a, 3.4, and 3.7b, and Host Helper 0.5.28.
