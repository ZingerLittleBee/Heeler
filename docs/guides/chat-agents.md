# Chat Agents and Compatibility

Per-program setup, compatibility, and behavior notes for [Chat](chat.md) across Herdr TUI, Herdr Core, Tmux, and Rex.

## Supported programs

All 10 supported coding Agents work in Chat across all four backends on macOS and Linux: **Claude Code**, **Codex**, **Pi**, **Oh My Pi**, **Grok Build**, **OpenCode**, **Antigravity CLI**, **Amp**, **Droid**, and local **Devin CLI**. For native Windows support counts per backend, see [Windows setup](windows-setup.md).

- **Herdr TUI:** Install Herdr's integration for each program you use (`herdr integration status` / `herdr integration install <program>`). On macOS and Linux with the Heeler plugin, you can also enable [Claude Code Answers](herdr-tui.md#claude-code-answers) so Chat submits Blocked answers through a hook instead of terminal keypresses. See [Herdr TUI Chat](herdr-tui.md#chat).
- **Herdr Core, Tmux, and Rex:** No integration to install upfront. Chat prompts you if a program needs an add-on such as [Host Helper](host-helper.md), Heeler's Pi extension, or a program plugin. See [Herdr Core](herdr-core.md#chat), [Tmux](tmux.md#chat), and [Rex](rex.md#chat).

## Codex

**Run on: Mac, Linux, or Windows**

On every backend, start Codex with `--no-daemon`, and continue a conversation with `codex --no-daemon resume`:

```sh
codex --no-daemon
```

Codex's shared background server holds the conversation instead of the Codex process in your terminal, so Chat cannot tell which terminal owns it unless you pass `--no-daemon`. Turning off `daemon_auto_start` in Codex's settings is not enough.

On macOS and Linux, add an alias to your shell startup file (`~/.zshrc`, `~/.bashrc`, or `~/.config/fish/config.fish`) so new sessions and restored Agents on Herdr TUI or Herdr Core (`keep` terminals) include the flag automatically:

```sh
alias codex='codex --no-daemon'
```

On native Windows, open your PowerShell profile:

```powershell
if (-not (Test-Path $PROFILE)) { New-Item -ItemType File -Path $PROFILE -Force }
notepad $PROFILE
```

Add this function, save the file, and open a new PowerShell window:

```powershell
function codex {
    $codex = (Get-Command codex -CommandType Application | Select-Object -First 1).Source
    if ($args -contains '--no-daemon') { & $codex @args } else { & $codex --no-daemon @args }
}
```

Keep the `--no-daemon` check: **New Agent** on Herdr Core and Rex already passes the flag and loads this profile. Windows PowerShell and PowerShell 7 use separate profiles, so add the function in each one you use. If PowerShell says running scripts is disabled, allow local scripts for your account with `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`.

With the alias or function set, run plain `codex` and `codex resume` (Codex rejects `--no-daemon` passed twice).

- **Session files:** Chat binds once Codex writes its conversation file after the first message. If Chat stays on an earlier session after `/new` or `/fork`, exit Codex and run `codex --no-daemon resume`. See [Chat troubleshooting](chat-troubleshooting.md#codex-started-without---no-daemon).
- **Stopping a chosen conversation:** On Herdr Core and Tmux, **Stop** verifies the active turn even on a conversation you picked with **Choose a Conversation**—except Codex, because Codex can run a side chat's turn in the same terminal. Stop a manually chosen Codex conversation in its terminal.
- **Plan approval:** Answer in the terminal when Codex asks "Implement this plan?".

## Devin CLI

Devin CLI Chat works on macOS and Linux across all four backends and requires Python 3 with SQLite on the Host. Heeler reads Devin's local store over SSH without installing a plugin or modifying your Devin configuration.

- **Start a local session:** **New Agent** launches an uncustomized local in-process Devin (saved presets and explicit arguments keep their settings). If a terminal uses a shared daemon, switch to a local client with `devin --process-model=in-process --resume SESSION`.
- **Sign-in and trust:** Complete sign-in in the terminal. Folder trust cards appear in Chat before a session starts, except on a Rex block with **Unknown** status, which opens its terminal for trust and approvals.
- **Messages and permissions:** Send while Devin is idle or working; a desktop draft, active picker, or Bash input holds delivery until you tap **Send Anyway**. Enable terminal colors so Heeler can tell Devin's placeholder from identical typed text. Review paths, commands, and permission scopes before answering; unsupported tools, partial screens, or proposals with extra execution settings stay in the terminal.
- **Questions, plans, and background work:** Answer question and plan cards inline, and send plan revisions through the feedback field after declining. Open the task strip to inspect background shells and subagents; use the terminal's task panel to manage active tasks.

## Droid

Droid Chat works on macOS and Linux across all four backends, plus native Windows Herdr TUI, Herdr Core, and Rex.

- **Setup:** On macOS and Linux Herdr TUI, install Herdr's `droid` integration (`herdr integration status`). On macOS and Linux Herdr Core, Tmux, and Rex, **New Agent** supplies Heeler's hook automatically (preserving any custom `--settings` you pass). For a manually started Droid on those three backends, tap **Install Droid Hook…** in Chat (requires Python 3 on the Host), then restart or resume Droid in its terminal. Heeler adds its handlers alongside existing hooks in `~/.factory/settings.json` and offers **Remove Hook from Droid Settings** in the same sheet. Native Windows needs no hook: Heeler reads Droid's own log over Windows PowerShell and follows `/new`, `/clear`, and `/resume`.
- **Sign-in and trust:** The title shows the active session UUID. Folder trust cards work before a session starts (except on Rex blocks with **Unknown** status). Complete Factory sign-in in the terminal.
- **Approvals and messages:** Review commands, file changes, and permission scopes before answering. Single-file patches preview in the card; compound, multi-file, or unreadable patches open the terminal. Send while Droid is idle or working; a desktop draft, menu, or Bash mode holds delivery until **Send Anyway**.
- **Tasks and limits:** Open the task bar to inspect background commands and sub-Droids (a running command with verified details can be stopped from its detail view). Use the terminal for queue editing, selectors, side chats, Mission Control, and resuming the copy created by `/fork`. On native Windows Herdr Core, Droid stays **Unknown** in **Agents**, and Chat shows its turns, cards, and **Stop** from the conversation.

## Antigravity CLI and Amp

**Antigravity CLI** works across all four backends on macOS and Linux, plus native Windows Herdr TUI, Herdr Core, and Rex. You can answer its folder trust prompt and send the first message directly from Chat, and use Chat for history, messages, attachments, approvals, and **Stop** (which also ends background commands started by that turn). Use the Agent's terminal for slash commands. On native Windows Herdr Core, **New Agent** has `agy` report its status; one you start yourself stays **Unknown** unless `AGY_CLI_OSC7501` is `on` when it starts. On **Rex** Hosts, Heeler checks whether the foreground `agy` matches its official conversation (or has none yet): while checking, an Agent you last viewed in Chat stays in Chat showing it is looking for the conversation; if none matches, it switches to the terminal.

**Amp** works across all four backends on macOS and Linux through Heeler's Amp plugin. Open Chat in a running Amp terminal, confirm **Install on This Host** (or **Update on This Host**) if offered, then reload plugins inside Amp (**Ctrl+O** → **plugins › reload**). Chat reads and sends in the terminal's active thread; use the terminal for attachments, commands, and approvals.

## Pi and Oh My Pi

Pi and Oh My Pi tell Chat which conversation they are in through Heeler's extension (`heeler-session.js`) in their extension folder (such as `~/.pi/agent/extensions`).

- **Herdr TUI:** Install Herdr's `pi` or `omp` integration (`herdr integration install pi` / `omp`).
- **Herdr Core, Tmux, and Rex on macOS and Linux:** Installing [Host Helper](host-helper.md) places `heeler-session.js` in every Pi and Oh My Pi extension folder automatically.
- **Without Host Helper (macOS/Linux Rex) or on native Windows (Herdr Core and Rex):** Open the Agent in Chat, tap **Add Heeler's Extension…**, confirm the detected folder(s) with **Add to This Folder** (or **Add to … Folders** on Windows), and restart the Agent so it loads the extension. Without the extension, Oh My Pi still binds after its first message.
- **Model and Effort switching:** Showing the **Model** and **Effort** buttons in **Settings > Composer Buttons** works for Pi and Oh My Pi when `heeler-session.js` is installed on the Host (via Host Helper, or via **Add Heeler's Extension…** on macOS or Linux Rex and on native Windows Herdr Core). A Herdr-TUI-only Host without `heeler-session.js` cannot switch models or effort with those buttons. If the buttons ask you to update the extension on native Windows, delete `heeler-session.js` from the extension folder, restart the Agent, and add the extension again.
- **Prompts:** Pi shows cards for its folder trust prompt and, with `heeler-session.js`, for `@juicesharp/rpiv-ask-user-question`. Other Pi prompts show keys to press instead of buttons.

<details>
<summary>Extension behavior, troubleshooting, and removal</summary>

- **Still Can't Tell the Conversation:** If Chat says the Agent has not loaded the extension, the Agent was started before you added it or with `--no-extensions` (on Tmux, starting Pi via `npx` also skips the extension). Restart the Agent with extensions enabled.
- **Pi stays Unknown on native Windows Herdr Core:** An extension that an earlier Heeler version added does not turn on Pi's status there. Delete `heeler-session.js` from the extension folder, restart the Agent, and add the extension again.
- **What `heeler-session.js` does:** Under Herdr Core, Tmux, and Rex, it keeps one small file per running Agent in a sibling `heeler-session` folder naming the active conversation and removes it on exit. Outside those backends it skips session reporting while keeping its question, form, and model-switch bridges loaded.
- **Remove the extension:** Delete `heeler-session.js` from the extension folder and the `heeler-session` folder beside it (or remove Host Helper if it installed them).

</details>

## Grok Build

Grok Build Chat works on macOS and Linux across all four backends, plus native Windows Herdr TUI, Herdr Core, and Rex. It reads both Grok Build 1.x and 2.0.

- **Grok Build 2.0:** Conversations live in a database on the Host instead of a transcript file. On macOS and Linux, reading them needs `sqlite3` or `python3` on the Host. A 1.x conversation you resume in 2.0 moves to the new database, and Chat follows it there.
- **After `/rewind`:** Grok Build 2.0 saves the rewind with your next message, so Chat keeps showing the later turns until you send one.

## OpenCode

OpenCode Chat works on macOS and Linux across all four backends, plus native Windows Herdr TUI, Herdr Core, and Rex. It requires OpenCode 2.x plus, on macOS and Linux, `sqlite3` or `python3` on the Host. Chat binds through Herdr TUI's `opencode` integration, when started from **New Agent** (OpenCode 2.1 or later), or through Heeler's OpenCode plugin (**Let Chat Follow OpenCode…** in Chat).

<details>
<summary>Run OpenCode under a custom launcher name or database (Herdr TUI)</summary>

On a Herdr TUI Host, Chat also works with a launcher that runs unmodified OpenCode 2.x under its own name or with a custom database (`OPENCODE_DB`). Have the launcher [report itself to Herdr](https://herdr.dev/docs/add-herdr-support/) and attach three metadata tokens to its Pane:

```sh
herdr pane report-agent "$HERDR_PANE_ID" --source my-agent --agent my-agent --state idle
herdr pane report-metadata "$HERDR_PANE_ID" --source my-agent \
  --token heeler_opencode_agent=my-agent \
  --token heeler_opencode_session=ses_... \
  --token 'heeler_opencode_db=~/.local/share/my-agent/opencode.db'
```

- `heeler_opencode_agent`: the Agent name as Herdr lists it. Heeler ignores the tokens for any other Agent.
- `heeler_opencode_session`: the active OpenCode session ID. Send it again when you switch sessions.
- `heeler_opencode_db`: an absolute or `~/` path to the SQLite database (omit for OpenCode's default database). Herdr truncates tokens at 80 characters.

Herdr drops metadata tokens on server restart, so send them each time the launcher starts. For plain OpenCode with `OPENCODE_DB`, set `heeler_opencode_agent=opencode` and omit the session token. **Resume Conversation** lists only OpenCode's default database.

</details>

## Attachments and upload limits

- **SFTP uploads** (all four backends on macOS and Linux, plus native Windows Herdr TUI and Rex): up to **16 MiB for images** (JPEG or PNG) and **64 MiB for files**.
- **Native Windows Herdr Core:** uploads through `terminal.put` with an **8 MiB** limit for both images and files.
- Heeler uploads attachments into a temporary folder on the Host and adds the path to your message; it does not delete uploaded files automatically.

Last checked on 2026-12-28 across Herdr TUI, Herdr Core, Tmux, and Rex.
