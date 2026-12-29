# Chat troubleshooting

Fixes for the problems you are most likely to meet in [Chat](chat.md). If Chat cannot handle a screen, tap **Show Agent Terminal** and continue there.

## There is no Show Chat

**Show Chat** appears after the Host connects for programs supported by your Host's backend and OS. See [Chat Agents and compatibility](chat-agents.md#supported-programs) and [Windows setup](windows-setup.md) for the supported list.

Amp requires Heeler's Amp plugin installed from Chat and reloaded inside Amp (macOS and Linux only).

## Waiting for Conversation

On a Herdr TUI Host, Herdr has not reported which conversation the Agent is in yet. On Herdr Core, Tmux, and Rex Hosts, Chat usually reads [Can't Tell the Conversation](#cant-tell-the-conversation) instead.

1. For Codex, send a first prompt after every start or resume. For OpenCode, open a conversation or send a first message in the terminal. For Droid, confirm the folder trust card (or finish trust in the terminal if directed).
2. On a Herdr TUI Host, run `herdr integration status`, install any integration that does not read `current` ([Herdr TUI Chat](herdr-tui.md#chat)), and restart the Agent.
3. Tap **Check Again**.

For a manually started Droid on macOS or Linux Herdr Core, Tmux, or Rex, tap **Install Droid Hook…** if Chat reports a missing hook, then resume Droid in that terminal ([Droid setup](chat-agents.md#droid)). If Codex still waits after you send a prompt, see the next section.

## Codex Started Without --no-daemon

Codex started without `--no-daemon` while its shared background server runs, so nothing on the Host can tell which terminal holds the conversation ([Codex setup](chat-agents.md#codex)). Restored Agents on Herdr TUI or Herdr Core (`keep` terminals) also start without it unless you add the shell alias.

1. Exit Codex and run `codex --no-daemon resume` to continue the same conversation.
2. If Codex says the conversation is open in another app, stop the background server with `codex app-server daemon stop` (this also ends any other Codex on that server), then resume again.

<details>
<summary>Another Terminal's Conversation and upstream Codex tracking</summary>

Chat shows a Codex conversation only when the Agent's own Codex process holds it open; on a Herdr TUI Host, this page replaces any conversation Herdr TUI reports for a Codex running on the shared server (if Heeler cannot read the Agent's processes, Chat shows the reported conversation, which may belong to another terminal).

If Chat on a Herdr TUI Host reads **Another Terminal's Conversation**, the Agent runs `codex --no-daemon`, but a background server started earlier in the same terminal still reports other terminals' conversations there. Chat follows this Codex again at the first prompt of a conversation (for example after `/new`), or stop the reports with `codex app-server daemon stop`.

Upstream tracking: [openai/codex#48500](https://github.com/openai/codex/issues/48500), [openai/codex#44902](https://github.com/openai/codex/issues/44902), and [herdrdev/herdr#4649](https://github.com/herdrdev/herdr/issues/4649).

</details>

## Can't Tell the Conversation

On [Herdr Core](herdr-core.md#chat), [Tmux](tmux.md#chat), and [Rex](rex.md#chat) Hosts, Chat identifies a conversation from the Host's running process and never guesses. It rechecks automatically on status changes or when you tap **Check Again**. On macOS and Linux, you can also tap **Choose a Conversation** (when Chat still shows saved messages, tap the notice row above the message field for these buttons).

| Program or situation | Why Chat can't tell and what to do |
| --- | --- |
| **Codex** | A fresh `--no-daemon` Codex binds on the first message. If multiple threads stay open after `/new`, exit Codex, run `codex --no-daemon resume`, and pick the conversation. Without `--no-daemon`, see [Codex Started Without --no-daemon](#codex-started-without---no-daemon). |
| **Claude Code** | Registers its session once it reaches its prompt. Finish signing in or answer startup/trust prompts in the terminal. When several terminals each show a background session, such as one opened with `claude attach`, tap **Choose a Conversation**. |
| **Grok Build** | After `/new`, Grok Build lists both conversations for the same process. Restart Grok Build or use **Choose a Conversation**. |
| **Pi and Oh My Pi** | Require Heeler's extension (`heeler-session.js`) via [Host Helper](host-helper.md) or **Add Heeler's Extension…**, then restart the Agent with extensions enabled (without it, Oh My Pi binds after its first message). See [Pi and Oh My Pi](chat-agents.md#pi-and-oh-my-pi). |
| **Antigravity CLI** | Creates its conversation on the first message (you can send it from Chat). A conversation already open in another terminal is not locked by a second `agy`, so close the other terminal first. |
| **OpenCode** | Binds when started from **New Agent** (2.1+) or via Heeler's plugin (**Let Chat Follow OpenCode…**). See [OpenCode](chat-agents.md#opencode). |
| **Droid** | On macOS and Linux Herdr Core, Tmux, and Rex, a Droid started outside **New Agent** needs **Install Droid Hook…** (Python 3), then restart or resume Droid. On native Windows, finish signing in or answer any prompt in the terminal. See [Droid](chat-agents.md#droid). |
| **Devin CLI** | Needs Python 3 with SQLite on macOS or Linux and a local in-process client (`devin --process-model=in-process --resume SESSION`). See [Devin CLI](chat-agents.md#devin-cli). |
| **Amp** | Needs Heeler's Amp plugin installed from Chat and reloaded in Amp (macOS and Linux only). See [Antigravity CLI and Amp](chat-agents.md#antigravity-cli-and-amp). |
| **Windows process read failed** | Run `herdr-core` or `rex` and your SSH session at the same elevation (both non-administrator), and avoid PowerShell Constrained Language Mode. |

## Conversation Not Found

- For an Agent started with a custom config directory (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, or `GROK_HOME`), add that directory as an Account in **Settings > Agents & Accounts** and tap **Check Again**.
- A Rex Host without [Host Helper](host-helper.md) (including native Windows Rex) has no Accounts file and searches default directories only. An OpenCode Agent using `OPENCODE_DB` requires reporting its database on Herdr TUI ([OpenCode](chat-agents.md#opencode)).

## Message held or not delivered

- **The Agent's input box already has text:** Chat only types into an empty input box. Tap **Open in Terminal** to send or clear the existing text, then tap **Send** again—or tap **Send Anyway** to append and submit both together.
- **Chat holds a message for another reason:** Chat checks that the input box is visible, empty, and unobstructed, and holds special text (such as a leading `!` or exit words). Fix it in the terminal or tap **Send Anyway** to type it as-is.
- **Not delivered. The text is still in the Agent's input box:** A popup caught Enter or **Stop** restored the draft. Tap **Show Agent Terminal** and press Enter or clear it; do not resend from Chat.

## Stop didn't stop the Agent

Subagents and background tasks can keep an Agent working after **Stop**. Check the Agent's terminal and tap **Stop** again if the turn is still running.

## Waiting for Input

Heeler does not recognize this prompt (for example, a Pi prompt outside folder trust and its question add-on). Use the card's keys (tap **Keys** if hidden) for Esc, Tab, arrows, or Enter, or tap **Open in Terminal** to answer there.

## SFTP is unavailable on this Host

**Add Image** and **Add File** upload over SFTP on macOS, Linux, and native Windows Herdr TUI and Rex (native Windows Herdr Core uploads via `terminal.put` instead; see [attachment limits](chat-agents.md#attachments-and-upload-limits)). Enable SFTP in the Host's SSH server configuration, then try again.

<details>
<summary>More agent-specific diagnostics (Codex, Claude Code, Grok Build, OpenCode)</summary>

- **Chat says the terminal shows another conversation:** Happens after `/resume` or `/fork` in Grok Build, or after switching sessions in OpenCode. Return to the original conversation in the terminal and send again, or tap **Send Anyway** to send to the conversation currently on screen.
- **Chat shows an earlier Codex conversation:** Chat learns about a Codex conversation when you send it a prompt. After `/new` or `/resume` in the terminal, send a prompt there so Chat follows. After `/fork` or switching back to an earlier conversation, exit Codex, run `codex --no-daemon resume`, pick the conversation, and send a prompt.
- **A question card's options are greyed out (Claude Code):** Claude Code is asking a question while its input box still holds unsent text. Tap **Open in Terminal**, send or clear that text, then answer on the card (**Stop** still works).
- **Reading OpenCode's conversations needs `sqlite3` or `python3` on the Host** (or **Grok Build 2.0's**)**:** Install `sqlite3` or Python 3 on the Host, then tap **Check Again**. If Chat cannot list OpenCode 1.x conversations, install Heeler's plugin with **Let Chat Follow OpenCode…** or upgrade OpenCode to 2.x.

</details>

Last checked on 2026-12-27 across Herdr TUI, Herdr Core, Tmux, and Rex.
