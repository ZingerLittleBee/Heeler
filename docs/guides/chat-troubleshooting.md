# Chat troubleshooting

Fixes for the problems you are most likely to meet in [Chat](chat.md). Most other messages in Chat say what to do. If Chat can't do something, tap **Show Agent Terminal** and continue there.

## There is no Show Chat

**Show Chat** appears after the Host connects, for the programs your backend supports on that system:

- **Herdr TUI:** on macOS and Linux, Claude Code, Codex, Pi, Oh My Pi, Grok Build, OpenCode, Antigravity CLI, Amp, Factory Droid, and local Devin CLI. On native Windows (Heeler 0.1.25+), Claude Code, Codex, Grok Build, Pi, Oh My Pi, Antigravity CLI, and Droid (see [Windows setup](windows-setup.md)).
- **Herdr Core, Tmux, and Rex:** see the program notes in [Connect Herdr Core](herdr-core.md#chat), [Connect Tmux](tmux.md#chat), and [Connect Rex](rex.md#chat), native Windows included for Herdr Core and Rex.

Amp requires Heeler 0.1.24 or newer; install Heeler's Amp plugin from Chat and reload it in Amp.

## Waiting for Conversation

On a Herdr TUI Host, Herdr hasn't told Heeler which conversation the Agent is in yet. On Herdr Core, Tmux, and Rex Hosts, Chat usually reads [Can't Tell the Conversation](#cant-tell-the-conversation) instead.

1. For Codex, send a first prompt; it needs one after every start or resume. For OpenCode, open a conversation in the terminal or send a first message there. For Droid, check the Host and full directory on the folder trust card. If Chat directs you to the terminal, finish trust in that Agent’s terminal.
2. On a Herdr TUI Host, run `herdr integration status` and install the program's integration if it isn't `current` ([Chat on Herdr TUI](herdr-tui.md#chat)), then restart the Agent.
3. Tap **Check Again**.

For an externally started Droid on Herdr Core, Tmux or Rex, use **Install Droid Hook…** if Chat reports a missing hook, then resume Droid in that terminal. [Droid setup](chat.md#droid)

If Codex still waits after you have sent prompts, it was probably started without `--no-daemon`: see the next section.

## Codex Started Without --no-daemon

Codex was started without `--no-daemon` while its background server runs, so nothing on the Host can tell which terminal its conversation is in ([Codex](chat.md#codex)). Agents that Herdr TUI or Herdr Core (`keep` terminals) bring back after a restart also start without it, unless you use the alias described there. Exit Codex and run `codex --no-daemon resume` to continue the same conversation. If Codex says the conversation is open in another app, the background server still holds it: run `codex app-server daemon stop`, which also ends any other Codex on that server, then resume again. Chat shows a Codex conversation only when the Agent's own Codex has it open, so on a Herdr TUI Host this page replaces any conversation Herdr TUI reports for a Codex on that server. Where Heeler can't read the Agent's processes, Chat shows the reported conversation, which may be another terminal's.

If Chat on a Herdr TUI Host shows **Another Terminal's Conversation**, the Agent runs `codex --no-daemon`, but a background server started earlier in the same terminal still reports other terminals' conversations there. Chat follows this Codex again once Herdr reports one of its conversations, which Codex does at the first prompt of a conversation, for example after `/new`. To stop the reports, run `codex app-server daemon stop`, which also ends any other Codex on that server.

Codex tracks the cause in [openai/codex#48500](https://github.com/openai/codex/issues/48500): its background server runs Herdr's integration with the settings of the terminal that started the server. [openai/codex#44902](https://github.com/openai/codex/issues/44902) proposes a fix, and Herdr follows it in [herdrdev/herdr#4649](https://github.com/herdrdev/herdr/issues/4649).

## Can't Tell the Conversation

On [Herdr Core](herdr-core.md#chat), [Tmux](tmux.md#chat), and [Rex](rex.md#chat) Hosts, Chat identifies an Agent's conversation from what the Host shows about its running process and never guesses. Chat checks again automatically when the Agent's status changes, or whenever you tap **Check Again**. On macOS and Linux, you can also tap **Choose a Conversation** to pick the conversation yourself. While Chat still shows the conversation's saved messages, it says it can't tell in a row above the message field: tap the row for the fix and these buttons.

| Program or situation | Why Chat can't tell and what to do |
| --- | --- |
| **Codex** | A fresh `--no-daemon` Codex starts its conversation with the first message (sent from Chat or the terminal). If Chat still can't tell—for example after `/new`, when Codex keeps more than one thread open—exit Codex, run `codex resume --no-daemon`, and pick the conversation. If Codex started without `--no-daemon`, see [Codex Started Without --no-daemon](#codex-started-without---no-daemon). |
| **Claude Code** | Claude Code registers its session once it reaches its prompt. Finish signing in or answer any trust or startup prompt in the terminal. |
| **Grok Build** | Grok Build lists its active conversation while it runs. After `/new`, it lists both conversations for the same process, so restart Grok Build, or tap the row above the message field and use **Choose a Conversation**. |
| **Pi and Oh My Pi** | Pi and Oh My Pi name their conversation through Heeler's extension (`heeler-session.js`). On macOS and Linux Herdr Core, Tmux, and Rex Hosts, install the [Host Helper](host-helper.md) from the Host's details and restart the Agent. On a [Rex](rex.md#pi-and-oh-my-pi) Host without the Helper, which includes native Windows Rex, and on a [native Windows Herdr Core](herdr-core.md#chat) Host, tap **Add Heeler's Extension…** in Chat and restart the Agent. If the extension is already installed, the Agent started before it was added or with `--no-extensions`—restart it with extensions enabled. Without the extension, Oh My Pi still binds after its first message. |
| **Antigravity CLI** | Antigravity CLI creates its conversation on its first message, which you can send from Chat. A conversation already open in another terminal is not locked by a second `agy` opened on it with `--conversation`, `--resume`, `-r`, `--continue` or `-c`, so Chat can't tell which conversation that one shows; close the other terminal first. |
| **OpenCode** | OpenCode reports its conversation when started from **New Agent** (version 2.1 or later) or through Heeler's plugin (**Let Chat Follow OpenCode…**). |
| **Droid** | On macOS and Linux Herdr Core, Tmux, and Rex Hosts, a Droid started outside **New Agent** needs Heeler's Droid hook: tap **Install Droid Hook…** in Chat (requires Python 3 on the Host), then restart or resume Droid in its terminal. See [Droid](chat.md#droid). |
| **Devin CLI** | Requires Python 3 with SQLite on macOS or Linux and a local in-process client. If the terminal uses a shared daemon, open a local client with `devin --process-model=in-process --resume SESSION`. See [Devin CLI](chat.md#devin-cli). |
| **Amp** | Requires Heeler's Amp plugin installed from Chat and reloaded in Amp (macOS and Linux only). See [Antigravity CLI and Amp](chat.md#antigravity-cli-and-amp). |
| **Windows process read failed** | Heeler couldn't inspect the Agent's process on the Host. Run `herdr-core` or `rex` and your SSH session at the same elevation (both non-administrator), and avoid PowerShell Constrained Language Mode. |

## Conversation Not Found

- If an Agent was started with a custom configuration directory (such as `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, or `GROK_HOME`), add that directory as an Account in **Settings > Agents & Accounts** so Chat searches it for Transcripts, then tap **Check Again**.
- A Rex Host without the [Host Helper](host-helper.md), which includes native Windows Rex, has no Accounts file, so Chat searches only the default directories. An OpenCode Agent using another database (such as `OPENCODE_DB`) is not found unless, on a Herdr TUI Host, it [tells Herdr where the database is](chat.md#opencode-under-another-name)—otherwise Chat reads only OpenCode's default database.

## Chat says the terminal shows another conversation

Chat holds a message while the Agent's terminal shows a different conversation. This happens after `/resume` or `/fork` in Grok Build, or after switching to another session in OpenCode. Go back to the conversation in the terminal, then send again. To send to the conversation the terminal shows now, tap **Send Anyway**.

## Chat shows an earlier Codex conversation

Chat learns about a Codex conversation only when you send it a prompt. After `/new` or `/resume` in the terminal, send a prompt there and Chat follows. After `/fork`, or after going back to a conversation you opened earlier, Chat can stay on the old one: exit Codex, run `codex --no-daemon resume`, pick the conversation, and send a prompt.

## The Agent's input box already has text

Chat only types into an empty input box. Tap **Open in Terminal**, send or delete the text there, then tap **Send** again. Your message is kept.

To send now instead, tap **Send Anyway**. Your message is added to the text in the box, and both go as one message.

## A question card's options are greyed out

Claude Code is asking a question while its input box holds text you haven't sent, so a key from the card would be typed into that text. Tap **Open in Terminal** on the card, send or clear the text there, then answer on the card. **Stop** still works.

## Chat holds a message for another reason

Before typing, Chat checks that the Agent's input box is on screen, empty and not in shell mode, and that no dialog or menu covers it. It also holds text that would do something else, such as a message starting with `!` or a word that exits the Agent. Fix what the note names in the terminal and tap **Send** again, or tap **Send Anyway** to send the message as the terminal would. It then goes in as typed: in shell mode it runs as a shell command, and with a dialog open its Enter answers the dialog.

## Not delivered. The text is still in the Agent's input box

Your message is in the Agent's input box but wasn't sent, for example because a popup caught the Enter or **Stop** put it back. Tap **Show Agent Terminal**, then press Enter to send it, or clear it. Don't send it again from Chat.

## Stop didn't stop the Agent

Subagents and background tasks can keep an Agent working after **Stop**. Check the Agent's terminal, and tap **Stop** again if the turn is still running.

## Waiting for Input

Heeler doesn't recognize this question, for example a Pi prompt other than its folder trust prompt and its question add-on. Use the card's keys to press Esc, Tab, the arrows, or Enter (tap **Keys** first if they're hidden), or tap **Open in Terminal** and answer there.

## Reading OpenCode's conversations needs sqlite3 or python3 on the Host

Install `sqlite3` or Python 3 on the Host, then tap **Check Again**. If Chat says it can't list OpenCode's 1.x conversations, add Heeler's plugin with **Let Chat Follow OpenCode…** or upgrade OpenCode to 2.x.

## SFTP is unavailable on this Host

**Add Image** and **Add File** upload over SFTP on all four backends on macOS and Linux, and on native Windows Herdr TUI and Rex (up to 16 MiB for images and 64 MiB for files). Turn on SFTP in the Host's SSH server settings, then add the file again.

Native Windows **Herdr Core** does not use SFTP for uploads: it transfers files through `terminal.put` instead, up to **8 MiB** for both images and files.

Last checked on 2026-12-27 across Herdr TUI, Herdr Core, Tmux, and Rex.
