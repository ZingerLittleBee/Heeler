# Connect Herdr Core

Connect Heeler over SSH to Herdr Core (the server behind the Herdr desktop app) on macOS, headless Linux, or [native Windows](#native-windows).

Herdr Core is separate from [Herdr TUI](herdr-tui.md) and runs alongside Herdr TUI, [Tmux](tmux.md), and [Rex](rex.md) as its own Server (see [Herdr on iPhone and iPad](https://heelerapp.com/herdr)).

## Install and start Herdr Core

You do not need Herdr TUI to use Herdr Core:

- **macOS (Herdr desktop app):** Download and open the desktop app from [herdr.dev/download](https://herdr.dev/download/). Opening it starts Herdr Core automatically.
- **Linux (standalone Herdr Core):** Install the static binary from [herdr.dev/core](https://herdr.dev/core/) and start the server (Heeler finds `~/.local/bin/herdr-core` automatically over SSH):

  ```sh
  curl -fsSL https://releases.herdr.dev/core/install.sh | sh
  ~/.local/bin/herdr-core server start
  ```

- **Windows:** Install from [herdr.dev/download](https://herdr.dev/download/) or [herdr.dev/core](https://herdr.dev/core/), then see [Native Windows](#native-windows).

## Connect

Heeler never starts Herdr Core when connecting or checking. Start the desktop app or `herdr-core` first:

- **macOS or Linux (fastest):** [Scan a Pairing Code](pairing.md) with `npx -y heeler-pair@latest`.
- **Manual setup (or Windows):** Follow [Add a Host manually](add-a-host-manually.md) (or [Windows setup](windows-setup.md#1-enable-ssh)).
- **Named sessions (`HC_SESSION=<name>`):** Running sessions on macOS/Linux appear as **Herdr Core · name**. For a stopped core, or on Windows, open the Host, tap **Add by Name…**, choose **Herdr Core**, enter the name, and tap **Turn On**. On Linux, you can also tap **Start Herdr Core** under the Server's checks to launch via your login shell and turn on systemd linger.

**It worked if** the Host's row shows a green **Herdr Core** tag, the Host's page lists Herdr Core as **Running** with its version, and the Server's page shows **Herdr Core running** passing. See [Agents and Terminals](agents-and-terminals.md) for everyday use.

## When it does not connect

While the core is stopped, Heeler rechecks on its own, or you can tap **Run Checks Again**:

| Host reads | What to do |
| --- | --- |
| **Herdr Core is not running** | Start the Herdr desktop app or Herdr Core. A core started under another name is a Server of its own: tap **Scan Again** on the Host's page and turn it on, or use **Add by Name…** on Windows. If a crash left a socket file, start the core or allow stream-local forwarding. |
| **Herdr Core is not installed** | Install Herdr Core on the SSH `PATH`, at `~/.local/bin/herdr-core`, or with its Windows installer, then tap **Run Checks Again**. |
| **Herdr Core needs an update** | Run the update command on the Server's page, then tap **Run Checks Again**. |
| **The SSH server refuses socket forwarding** | Set `AllowStreamLocalForwarding yes` in `sshd_config`, reload `sshd`, and tap **Run Checks Again**. On Fedora, RHEL, and their rebuilds with enforcing SELinux, see [SELinux on a Fedora or RHEL Host](selinux.md). |
| **The Herdr Core socket path is too long** | Use a shorter session name or socket path. |

On Linux when the core is stopped, tap **Start Herdr Core** under the checks and confirm **Start** to launch the session via your login shell and turn on systemd linger. On macOS and Windows, the Server's page shows the command to run there.

## What is unique to Herdr Core

- **Desktop spaces and tabs:** Each Herdr desktop space appears as a Workspace card in the desktop app's order (**Tab “name”** or **Tab N**; child Terminals join their parent's card, and others group by git checkout or launch folder). **Move to Workspace** works with or without the desktop app. **Rename Workspace** requires a running Herdr desktop app on macOS or Linux (derived folder Workspaces cannot be renamed or used as move destinations, and existing tabs cannot be renamed from Heeler).
- **Templates:** Roles in `~/.config/herdr-core/templates` or `$XDG_CONFIG_HOME/herdr-core/templates` appear under **Templates** in **New Agent** and run directly.
- **Grok Build status toggle:** On macOS and Linux, when Grok Build shows **Unknown**, tap **Unknown > Turn On Grok Build's Status > Apply This Change** to set `program_status = "on"` in `$GROK_HOME/config.toml` or `~/.grok/config.toml` (revert anytime with **Undo** or under **Harness Edits** on the Server's page).
- **Concurrent terminals, Worktrees, and slow links:** Any viewer can type without a Take Over step (on Grok Build, press **Control-C** to stop). Opening an Agent clears **Done** on this device only. **Start in a new worktree** (macOS/Linux only) checks out `~/.herdr/worktrees/<repository>/<branch>` and removes it via **Worktree Details > Remove Worktree**. While a check waits > 15s, an open Agent's title reads **Connection slow…** and input pauses; 20s silent or 30s unanswered triggers reconnect (5s check on returning to foreground).

> [!NOTE]
> **Core Environment:** If Herdr Core inherited variables such as `CLAUDECODE` or `TMUX`, the Server's page shows **Core Environment** naming each variable and its effect. Restart the core from a clean terminal to clear them.

If the Host does not answer a **Send** step, Heeler never resends and offers **Edit Draft** so you can check the terminal first.

<details>
<summary>Send/Stop recovery notices and known limits</summary>

When **Send** or **Stop** cannot finish cleanly, the Composer keeps your draft and shows a notice:

| Notice | What to do |
| --- | --- |
| **stayed in the Agent's input unsubmitted** | Submit or clear the text in the terminal before sending again. |
| **may still be in the terminal** | The Agent exited before submit. Check the terminal first. |
| **not accepting a paste** | Wait for the prompt, or type with Direct Input. |
| **waiting on its question on screen** | Answer the **Blocked** prompt first, then send again. |
| **still shows Working** | Tap **Stop** again if you still want it to stop. |
| **may or may not have reached the Agent** | Heeler does not resend **Stop**. Look at the terminal first. |

**Known limits:**

- **Starting `/new`:** After `/new` in Codex, use the terminal until you exit and run `codex --no-daemon resume`. In Pi without Host Helper, `/new` is noticed only after a Chat message fails to appear in the old conversation.
- **Federated Terminals:** Omitted; add the other machine as its own Host.
- **Wrapper scripts:** Scripts that spawn an Agent as a child stay in **Terminals**; use `exec` (for example `exec claude "$@"`) so it appears in **Agents**.
- **Running as `root` on Linux:** Basic terminals and linger work, but OSC 7577 resume is disabled (`herdr-core` requires an unelevated user).
- **First-time `zsh` without `~/.zshrc`:** `zsh` opens its wizard and a new Agent waits until you finish it or create `~/.zshrc`.

</details>

## Host Helper

Everyday terminals and Chat work without it. On macOS and Linux, install the shared [Host Helper](host-helper.md) once per Host (from **Plugin & Helper** on the Host page or from the **Herdr Core** Server page) to add [Agent Notifications](notifications.md), Live Activity, [Usage](usage.md), and automatic Pi/Oh My Pi Chat extensions: see [Install the Helper](host-helper.md#install-the-helper) and [Check or repair](host-helper.md#check-or-repair).

## Native Windows

Follow [Windows setup](windows-setup.md) for OpenSSH, Device Key, and the full Windows capability matrix. Herdr Core specifics on Windows:

- **Start and path:** Heeler looks for `%LOCALAPPDATA%\Programs\herdr-core\herdr-core.exe` and connects when its named pipe exists. Start the desktop app or run the Server page's command in a non-administrator PowerShell window. **New Agent** runs through Windows PowerShell and reads its profile (not PowerShell 7's).
- **Uploads and limits:** Composer **Add Image / Add File** uploads through `terminal.put` into `%LOCALAPPDATA%\herdr-core\<session>\files\<terminal>\` with an **8 MiB** cap for both images and files. **Chat** supports 8 programs (Claude Code, Grok Build, Pi, and Oh My Pi, plus Codex, Antigravity CLI, OpenCode, and Droid in Heeler 0.1.31+). **Rename Workspace**, **Worktrees**, **Changes**, **Skills**, **Choose a Conversation**, automatic config edits (except **Let Chat Follow OpenCode…**), and **Host Helper** are unavailable on Windows.

## Chat

Herdr Core needs no integration installed on the Host and supports all 10 Chat programs on macOS and Linux (8 on native Windows): see [Chat](chat.md) and [Chat agents](chat-agents.md) for the full matrix and per-agent setup.

- **Background reading & fallback:** On macOS and Linux, Heeler reads identified conversations in the background (except OpenCode, Amp, and Devin CLI, which read while open) and offers **Choose a Conversation** when Chat cannot prove the session.
- **Pi and Oh My Pi:** Install [Host Helper](host-helper.md) on macOS/Linux, or use **Add Heeler's Extension…** in Chat on Windows to write `heeler-session.js` and restart the Agent (see [Pi and Oh My Pi](chat-agents.md#pi-and-oh-my-pi)).

Last checked on 2026-12-27 against Herdr Core 0.1.23, the Herdr desktop app 0.1.13, and Host Helper 0.5.28.
