# Chat with an Agent

Use your coding Agent in Heeler's native Chat on iPhone or iPad. Read conversations and reply over SSH while your Agents keep running on the Host.

You need a Host running [Herdr TUI](herdr-tui.md#chat), [Herdr Core](herdr-core.md#chat), [Tmux](tmux.md#chat), or [Rex](rex.md#chat), and one of the 10 supported coding Agents running there (Claude Code, Codex, Pi, Oh My Pi, Grok Build, OpenCode, Antigravity CLI, Amp, Droid, or local Devin CLI). The available controls depend on the foreground evidence each backend provides.

## Set up the Host

All 10 programs work across all four backends on macOS and Linux; native Windows supports a subset depending on the backend (see [Windows setup](windows-setup.md)):

| OS and backend | Supported Chat programs |
| --- | --- |
| macOS and Linux ([Herdr TUI](herdr-tui.md#chat), [Herdr Core](herdr-core.md#chat), [Tmux](tmux.md#chat), [Rex](rex.md#chat)) | All 10: Claude Code, Codex, Pi, Oh My Pi, Grok Build, OpenCode, Antigravity CLI, Amp, Droid, and local Devin CLI |
| Native Windows ([Herdr TUI](windows-setup.md)) | 7: Claude Code, Codex, Grok Build, Pi, Oh My Pi, Antigravity CLI, and Droid |
| Native Windows ([Herdr Core](windows-setup.md) and [Rex](windows-setup.md)) | 4: Claude Code, Grok Build, Pi, and Oh My Pi |
| Native Windows (Tmux) | Not supported (use WSL over SSH) |

What Chat needs on the Host depends on its backend:

| Backend | What to set up |
| --- | --- |
| Herdr TUI | Herdr TUI's integration for each program you use: [Chat on Herdr TUI](herdr-tui.md#chat). |
| Herdr Core, Tmux, or Rex | No integration to install. Chat says when a program needs an add-on, such as the [Host Helper](host-helper.md) for Pi: see the program notes for [Herdr Core](herdr-core.md#chat), [Tmux](tmux.md#chat), and [Rex](rex.md#chat). |

### Codex

**Run on: Mac or Linux**

On every backend, start Codex with `--no-daemon`, and continue a conversation with `codex --no-daemon resume`:

```sh
codex --no-daemon
```

Codex's shared background server holds the conversation instead of the Codex in your terminal, so nothing on the Host can tell which terminal a conversation is in, and Chat shows no conversation for a Codex started without `--no-daemon`. Turning off `daemon_auto_start` in Codex's settings isn't enough.

Until Codex fixes this, add an alias to your shell's startup file (such as `~/.zshrc`, `~/.bashrc`, or `~/.config/fish/config.fish`). It also covers Agents that Herdr TUI or Herdr Core (`keep` terminals) bring back after a restart:

```sh
alias codex='codex --no-daemon'
```

With the alias, run plain `codex` and `codex resume`: Codex refuses `--no-daemon` given twice.

### Antigravity CLI and Amp

Antigravity CLI Chat works on all four backends on macOS and Linux, plus native Windows Herdr TUI. You can answer its folder trust prompt and send the first message from Chat, and use Chat for history, messages, attachments, approvals, and **Stop**, which also ends the background commands the turn started. Open the same Agent's Terminal for commands. On a macOS or Linux **Rex** Host specifically, Heeler automatically checks whether the foreground `agy` matches its official conversation (or has no conversation yet): while Heeler checks, an Agent you last viewed in Chat stays in Chat and shows that it is looking for the conversation; if no conversation matches, it shows the Terminal.

On macOS and Linux, Amp Chat reads and sends messages in the thread selected in that terminal through Heeler's Amp plugin on [Herdr TUI](herdr-tui.md#chat), [Herdr Core](herdr-core.md#chat), [Tmux](tmux.md#chat), and [Rex](rex.md#chat) Hosts. Use the terminal for attachments, commands, and approvals.

### OpenCode under another name

On a Herdr TUI Host, Chat also works with a launcher that runs an unmodified OpenCode 2.x under its own name or with its own database (`OPENCODE_DB`). The launcher [reports itself to Herdr](https://herdr.dev/docs/add-herdr-support/) and adds three tokens to its Pane:

```sh
herdr pane report-agent "$HERDR_PANE_ID" --source my-agent --agent my-agent --state idle
herdr pane report-metadata "$HERDR_PANE_ID" --source my-agent \
  --token heeler_opencode_agent=my-agent \
  --token heeler_opencode_session=ses_... \
  --token 'heeler_opencode_db=~/.local/share/my-agent/opencode.db'
```

- `heeler_opencode_agent` is the Agent's name as Herdr lists it. Heeler ignores the tokens for any other Agent, so they do no harm once the launcher exits.
- `heeler_opencode_session` is the session OpenCode shows. Send it again when you switch sessions.
- `heeler_opencode_db` is the database, as an absolute path or one starting with `~/`. Leave it out for OpenCode's default database. Herdr cuts a token at 80 characters.

Herdr forgets tokens when its server restarts, so send them each time the launcher starts. For plain OpenCode with `OPENCODE_DB`, use `opencode` as the Agent's name and leave out the session. **Resume Conversation** lists only conversations in OpenCode's default database.

## Open Chat

1. Open an Agent from **Agents**.
2. Tap **Show Chat** (the text bubble) at the top right. To go back to the terminal, tap the same button, now **Show Agent Terminal**.

Heeler remembers your choice, so Agents keep opening on Chat until you switch back. Your draft carries over between the two.

If there is no **Show Chat**, or Chat shows **Waiting for Conversation**, see [Chat troubleshooting](chat-troubleshooting.md).

## Read the conversation

- Your messages are on the right. The Agent's answers, reasoning, and tool steps are on the left.
- When a turn finishes, its steps fold behind a **Worked for …** line. Tap it to see them, and tap a tool card to see its output or file changes.
- A command you ran, such as `/context`, shows its output below it. Tap output that ends in "…" to see all of it, and tap it again to shorten it.
- Claude Code's notices, such as a plugin's messages, show as small gray lines.
- Touch and hold a message to copy it.
- Tap the copy button at the top right of a code block to copy the block. The button turns into a checkmark.
- Tap a file path to open the file, or a folder path to open **Files** at that folder.
- Tap an image under a tool step, or a path to an image in a message (shown after a photo symbol, or in color on a line of its own in a code block), to open it with zoom.
- After scrolling up, tap the round button with a down chevron at the bottom right to jump back to the newest message.
- Pull down past the top to load earlier messages.

To change the font or text size, go to **Settings > Appearance**.

## Send a message

Type in **Message Agent** and tap **Send**. Chat types the message into the Agent's terminal and presses Enter for you, and never sends a message twice.

- **While the Agent works**, Chat sends your message right away so the Agent can queue or steer it, as long as its terminal input box is empty. When your draft is empty, the button shows **Stop**; typing switches it back to **Send**.
- **Stop.** While the Agent works and your message is empty, **Send** becomes **Stop**. Tap it to interrupt the turn.
- **Commands.** Type `/` to pick `/compact` or one of the Agent's skills. Other commands go in the terminal.
- **Buttons.** A folded message field shows only **+** and the microphone: tap it to show the rest. To move, hide or show a button, go to **Settings > Composer Buttons**, open a Host and tap the button.
- **Shell commands.** Tap **Command Mode** (the **!** button) and type the command without the `!`. It works with Claude Code, Codex, Antigravity CLI, Pi, Oh My Pi, Grok Build and OpenCode. A command sent while the Agent works can show **Queued** until the turn ends.
- **Model and effort.** With Claude Code, Codex, and Antigravity CLI, tap the title at the top of the Agent and choose **Model** or **Effort**. The **Model** and **Effort** buttons, hidden until you show them in **Settings > Composer Buttons**, also work with Pi and Oh My Pi on macOS and Linux when Heeler's `heeler-session.js` extension is installed on the Host (via [Host Helper](host-helper.md) on Herdr Core, Tmux, and Rex, or via the in-app **Add Heeler's Extension…** sheet on macOS or Linux Rex without the Helper). A Herdr-TUI-only Host without `heeler-session.js` cannot use these buttons, and on native Windows **Add Heeler's Extension…** handles session binding only and does not enable Model and Effort switching. A choice made while the Agent works applies once it is idle.
- **Images and files.** On all four backends on macOS and Linux, and on native Windows Herdr TUI, Herdr Core, and Rex, tap **+**, then **Add Image**, **Take Photo**, **Paste Image**, or **Add File**. Take Photo opens the camera: take up to 10 photos and tap **Done**. They are not saved to your photo library. Paste Image takes the image on your clipboard, as does pasting one into the message. Heeler uploads it to the Host and adds its path to your message. SFTP uploads support up to **16 MiB for images** and **64 MiB for files** (all four backends on macOS and Linux, plus native Windows Herdr TUI and Rex); native Windows **Herdr Core** uploads through `terminal.put` with an **8 MiB** limit for both images and files.

### Devin CLI

Open a running local Devin on a macOS or Linux Host. The session name in the title identifies the conversation that owns the Composer. Chat checks the foreground client, its ACP process and that process’s open session lock. The Host needs Python 3 with SQLite. Heeler reads Devin’s own store over SSH and does not install a plugin or change the user’s Devin configuration.

On macOS and Linux, New Agent starts an uncustomized Devin with its own writer. Presets and explicit arguments keep their settings. If the terminal uses a shared daemon, open a local client with `devin --process-model=in-process --resume SESSION`. A blocked sign-in belongs in the terminal. A recognized trust card shows the Host, full path and both choices before a session exists. A Rex block with Unknown status opens its terminal for trust and approvals.

- **Messages.** Send from the empty message field, whether Devin is idle or working. A desktop draft, an active picker, or Bash input holds delivery until you tap **Send Anyway**. Enable terminal colors so Heeler can distinguish Devin’s placeholder from identical typed text. A session move parks the old draft. Returning to that session restores it.
- **Permissions.** Check the path or full command and scope before answering. The command chooser can offer Once, Session, Project and Always. A write permission can offer a change to Accept edits or Bypass mode. A partial screen, an unsupported tool or a proposal with additional execution settings stays in the terminal.
- **Questions and plans.** Answer a choice or type an Other response in its card. Devin advances to the next question and submits the final answer. Plan mode can ask to switch to Accept edits, switch to Bypass or decline. After a decline, send revisions through the plan feedback field.
- **Background work.** Open the task strip for each reported shell or subagent. Chat ties output to the shell ID or child agent ID in this session. A parent reply can arrive first. When Devin has not recorded an exit, the task keeps its last known state. Open the terminal’s task panel to manage active work.

### Droid

On macOS and Linux, **New Agent** on Herdr Core, Tmux and Rex supplies a hook through Droid’s process-only `--settings`. If you supply your own `--settings`, Heeler keeps it. For a manually started Droid on Herdr Core, Tmux, or Rex, choose **Install Droid Hook…** in Chat, then restart or resume Droid in its terminal. Installing requires Python 3 on the Host. Heeler adds its handlers to `~/.factory/settings.json` alongside existing hooks. The installation sheet also offers **Remove Hook from Droid Settings**. Herdr TUI uses its built-in Droid integration. If the terminal is ready and the UUID is missing, run `herdr integration status` on that Host and check the Droid entry. Heeler also checks Factory’s foreground process and session lifecycle on the Host. With Herdr 0.9.5 the reported ID can survive a desktop session switch. If the foreground UUID cannot be verified, open that Agent’s terminal. Enabling a hook in settings takes effect when Droid starts or resumes.

Droid Chat shows the foreground session UUID in its title. When a running session asks to change directories, declining the folder keeps the current session open. A verified folder trust card shows the Host, full directory, and both of Droid’s choices before there is a session. On a Rex block whose status is Unknown, finish trust in that block’s terminal. Factory sign-in also happens in the terminal.

Review the command, file changes, permission scope, or proposal in the card before choosing a response. A shortened command is verified against Droid’s approval details before the key goes to the terminal. Chat shows the complete patch for a single literal file passed to `git apply`, including quoted filenames with spaces. Open the Agent’s terminal for compound patch commands, multiple operands, or an unreadable patch. Chat rereads the displayed file before answering. A two-question AskUser form has a review step. A single question submits when selected. AskUser answers and Spec feedback have separate fields. If the desktop already answered, wait for the next card. An unrecognized request or an unreadable patch has a terminal entry.

Send while Droid’s message box is empty, whether Droid is idle or working. After waiting for the terminal writer, Chat checks the displayed session and its input again. On Herdr Core, Tmux, and Rex it also checks its pasted text before Enter. A desktop draft, a menu, Bash mode, or a different foreground session holds Send until you tap **Send Anyway**. Return to the original UUID to recover its draft. A lost acknowledgement stays in the timeline for reconciliation. **Stop** rechecks the displayed session, its active transcript turn and Droid’s interrupt prompt before sending Esc. Use the terminal for queue editing, selectors, side chats and Mission Control.

Open the task bar for background commands and sub-Droids. A parent reply can arrive while a task is running. A recorded completion carries its own output. A running command with a verified PID and complete command line can be inspected and stopped from its details. When a narrow terminal also clips the command in the details, Chat returns to the previous screen and offers the terminal. When Droid has supplied only its last report, Chat shows that report. An interactive `/fork` leaves the original conversation open. Resume the copy in the terminal to switch Chat to its UUID.

When Chat holds a message, such as one starting with `!`, it keeps your text and says why under the message box. Tap **Send Anyway** to send it as the terminal would, or **Open in Terminal** to sort it out there.

> [!TIP]
> On an iPad with a keyboard, press **Return** to send and **Shift-Return** for a new line.

## Ask a side question

**Side Chat** asks the Agent about its task without interrupting the turn. It works with Antigravity CLI, Grok Build, and Oh My Pi on any backend that supports Chat for those programs, once the conversation has its first message.

1. Tap **Side Chat**, the two speech bubbles at the bottom left of the conversation.
2. Type your question and send it. The microphone and **+** work as in the message field.
3. Read the answer in the panel. It stays out of the main conversation.

Tap **Full Screen** in the panel's title row for more room, and pull the panel down to fold it away. Chat holds a `/btw` typed in **Message Agent**: ask it in **Side Chat**.

## Message another Agent

Send a message to another Agent on the same Host without leaving this Chat. Typed delivery works across every backend that supports Chat input (Herdr TUI, Herdr Core, Tmux, and Rex on macOS and Linux, plus native Windows Herdr TUI, Herdr Core, and Rex), while Claude Code's native delivery (`python3`) requires macOS or Linux.

1. Tap the message field, then **Send To** (the curved arrow), and pick an Agent. **To …** appears above the message field.
2. Type the message and tap **Send**. Chat shows **Sent to …**, and your next message goes to this Agent again.

A Claude Code Agent (2.1.224 or later, with `python3` on a macOS or Linux Host) receives it as **Message from @…**. Any other Agent gets your text typed in, with a line naming the sending and receiving targets (Pane IDs on Herdr TUI and Tmux, terminal addresses on Herdr Core, or block IDs on Rex). If Claude Code holds the message for approval, tap **Open terminal** and approve it there within 5 minutes.

Typing `@` lists the Host's Agents and adds the one you pick by name. The sent message carries its target ID too (Pane ID, terminal address, or block ID). It sends that Agent nothing.

## Hand work to another Agent

When an Agent is stuck or out of usage, or you want another opinion, give its conversation to another Agent on the same Host.

1. Long-press the Agent in **Agents**, or open the **More** menu at the top of the Agent, and tap **Hand Off**.
2. Choose **Take Over** to have the other Agent carry the work on, or **Second Opinion** to have it review the work.
3. Pick an Agent, or **New Agent…** to start one in the same directory.

Heeler writes the conversation to a file on the Host, without tool output, and opens the other Agent with a message about that file in its message box. Nothing is sent until you tap **Send**, so you can reword it first.

Hand Off needs an Agent whose conversation Chat can show and a Host that takes files, the same Hosts as **Add File** (all four backends on macOS and Linux, plus Herdr TUI, Herdr Core, and Rex on native Windows, subject to each backend's upload limit).

## Answer a Blocked Agent

When the Agent asks for permission or asks a question, a card takes the place of the message box, with a button for each answer. A tap answers right away, just like pressing the key in the terminal, and can't be undone. A form with several questions, such as Claude Code's, shows one at a time with **Back** and **Next**, and sends nothing until you tap **Submit Answers**.

Answer in the terminal when Codex asks "Implement this plan?", or to type your own answer in Grok Build or OpenCode. Pi has cards for its folder trust prompt and, with Heeler's extension on the Host, for its question add-on (`@juicesharp/rpiv-ask-user-question`). For Pi's other prompts, the card shows keys to press instead of buttons.

### Claude Code Answers

On a **Herdr TUI** Host only, Chat can hand your answers to Claude Code directly through a hook instead of pressing keys in its terminal. The Host needs [Heeler plugin](herdr-tui.md#the-heeler-plugin) 0.16.0 or later. On **Herdr Core**, **Tmux**, and **Rex** Hosts, answering a Blocked card sends terminal keypresses directly (Tmux's separate [Claude Code hooks](tmux.md#claude-code-hooks) report Agent status only, not Chat answers).

1. In **Hosts**, open the Host, then its **Herdr TUI** Server.
2. Under **Claude Code Answers**, tap **Add Hooks**. Heeler shows what it adds to Claude Code's `settings.json`.
3. Tap **Apply This Change**.

**It worked if** the row reads **On**. To undo it, tap **Remove Hooks**.

## Resume a conversation

Pick up an earlier conversation in a new Agent across all four backends (Herdr TUI, Herdr Core, Tmux, and Rex) on macOS and Linux Hosts. Resume is unavailable on native Windows.

1. In **Agents**, tap **+**, then **Resume**.
2. In **Resume Conversation**, choose the Host at the top, then search for the conversation or filter by program.
3. Tap the conversation to read it, then tap **Resume in …** at the bottom, which names the Workspace it opens in.

The list covers the last 30 days. To keep a conversation longer, touch and hold its Agent in **Agents** and choose **Bookmark Conversation**, or swipe its row in **Resume Conversation** and tap **Bookmark**. It stays under **Bookmarked** at the top of the list, on this device only.

## When the Host is offline

Heeler keeps recent conversations on your device, so you can still read them when the Host can't be reached. Their Agents stay in **Agents** with a **Saved** badge. Tool output and sending come back once the Host connects.

On macOS and Linux Hosts, Herdr Core, Tmux, and Rex included, Heeler also reads each Agent's conversation in the background after it connects, so an Agent you haven't opened on this device gets a saved conversation too. It reads only a conversation it can tell the Agent is in, or one you chose, and reads OpenCode, Amp, and Devin CLI conversations only while their Chat is open. On native Windows Hosts, Heeler doesn't read conversations in the background.

Last checked on 2026-12-27 across Herdr TUI, Herdr Core, Tmux, and Rex.
