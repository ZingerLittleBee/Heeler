# Chat with an Agent

Read your coding Agent's conversation as native messages and reply over SSH on iPhone or iPad. Chat supports 10 Agents across all four backends on macOS and Linux (and a subset on Windows): see [Chat Agents](chat-agents.md) and [Windows setup](windows-setup.md).

On every backend, start Codex with `codex --no-daemon` (or alias it in your shell profile) so Chat can follow its session.

## Open Chat

1. Open an Agent from **Agents**.
2. Tap **Show Chat** (the speech bubble) at the top right. Tap it again (**Show Agent Terminal**) to return to the live terminal.

Heeler remembers your choice across Agents, and your draft stays intact when you switch between Chat and the terminal. If **Show Chat** is missing or Chat reads **Waiting for Conversation** or **Can't Tell the Conversation**, see [Chat troubleshooting](chat-troubleshooting.md).

## Read the conversation

- Your messages appear on the right; the Agent's replies, reasoning, and tool steps appear on the left.
- Finished turns fold their steps behind **Worked for …**. Tap to expand, and tap any tool card for its output or file diff.
- Slash-command output (such as `/context`) appears under your command; tap truncated output ending in `…` to toggle the full text.
- LaTeX math in replies (`$…$`, `$$…$$`, `\(…\)`, `\[…\]`) is drawn as equations; swipe a wide one sideways. Unfinished or unsupported formulas show as source.
- Touch and hold a message to copy it, or tap the copy icon on a code block.
- Tap a file path to preview the file, a folder path to open **Files**, or an image path to view and zoom.
- Pull down at the top for earlier messages, or tap the bottom-right chevron to jump back to the latest message. Change font and text size in **Settings > Appearance**.

## Send and stop

Type in **Message Agent** and tap **Send**. Chat types the message into the Agent's terminal and presses Enter, and never sends a message twice.

- **While working & Stop:** While the Agent works, Chat sends immediately when the terminal's input box is empty so the Agent can queue or steer the turn. When your draft is empty, **Send** turns into **Stop** to interrupt the turn.
- **Commands & shell mode:** Type `/` for `/compact` or the Agent's skills. Tap **Command Mode** (**!**) to run a shell command without typing `!` (Claude Code, Codex, Antigravity CLI, Pi, Oh My Pi, Grok Build, and OpenCode).
- **Images and files:** Tap **+** for **Add Image**, **Take Photo** (up to 10 photos, not saved to your photo library), **Paste Image**, or **Add File**. Heeler uploads the file to the Host and inserts its path into your draft; see [attachment limits](chat-agents.md#attachments-and-upload-limits).
- **Model and Effort:** Tap the Agent's title to switch **Model** or **Effort** (Claude Code, Codex, and Antigravity CLI), or enable the **Model** and **Effort** buttons in **Settings > Composer Buttons** for Pi and Oh My Pi ([details](chat-agents.md#pi-and-oh-my-pi)). Changes made while working apply once the Agent is idle.
- **Composer buttons & held messages:** A collapsed field shows only **+** and the microphone; tap it to expand, or reorder and hide buttons in **Settings > Composer Buttons**. When Chat holds a message (such as one starting with `!`), tap **Send Anyway** to submit as typed or **Open in Terminal** to handle it there.

> [!TIP]
> On an iPad with a hardware keyboard, press **Return** to send and **Shift-Return** for a new line.

## Answer a Blocked Agent

When an Agent asks for permission or asks a question, an interactive card replaces the message box. Tapping a button answers right away (just like pressing the key in the terminal) and cannot be undone. Multi-question forms step through with **Back** and **Next** and send nothing until you tap **Submit Answers**.

On a **Herdr TUI** Host with the Heeler plugin, you can turn on [Claude Code Answers](herdr-tui.md#claude-code-answers) so Chat delivers answers to Claude Code through a hook instead of terminal keypresses. Open the terminal when Codex asks "Implement this plan?", when typing a custom answer in Grok Build or OpenCode, or when a prompt shows keys instead of buttons.

### After I answer

The button at the left end of the Agent strip, below the message box, chooses what happens after you answer a card. **Stay on this screen** is the default and leaves you on the Agent you answered. **Go to the next Agent that needs you** opens the next one a moment after the answer. Tap the button to switch, or set it in **Settings > Appearance > Chat > After I answer**. A label shows the choice for a moment.

The next Agent comes from a fixed order: pinned Agents first, then the Agents list in its usual order. Go opens a Blocked or Error Agent on a connected Host, with the Host filter applied. Turn on **Go to finished Agents too** (just below, off by default, and used only when After I answer is Go) to include a Done Agent as well; these are the same three statuses an in-app banner appears for. The order wraps around without returning to the Agent you just answered. A form with several questions goes after **Submit Answers** on its last step. Declining, pressing Esc and answering in the terminal never move you. After Go the label names the Agent and its status when it is not Blocked. When no other Agent is waiting you stay, and the label says so.

## More workflows

### Side Chat

Ask a side question without interrupting the current turn (supported for Antigravity CLI, Grok Build, and Oh My Pi after the first message):

1. Tap **Side Chat** (the two speech bubbles at the bottom left).
2. Send your question (voice input and **+** work as usual).
3. Read the reply in the panel, tap **Full Screen** for more room, or pull down to dismiss. Use **Side Chat** instead of typing `/btw` in **Message Agent**.

### Send To

Message another Agent on the same Host without leaving this Chat. Typed delivery works across every backend that supports Chat input (including native Windows), while Claude Code's native **Message from @…** delivery (`python3`) requires macOS or Linux.

1. Tap the message field, tap **Send To** (the curved arrow), and pick the target Agent.
2. Send your message; your next message returns to the current Agent. If Claude Code holds it for approval, the line above the message field says **Approve on … within 5 min**; tap **Open** beside it and approve it there.
3. To mention an Agent without messaging it, type `@` to insert its name and target ID.

### Hand work to another Agent

Pass a stuck or limit-capped Agent's conversation to another Agent on the same Host (requires a Host that accepts file uploads):

1. Touch and hold the Agent in **Agents** (or open its **More** menu) and tap **Hand Off**.
2. Pick **Take Over** or **Second Opinion**, then choose an existing Agent or **New Agent…** in the same directory.
3. Heeler writes the transcript (without tool output) to a file on the Host and prefills the target Agent's message box so you can edit before tapping **Send**.

### Resume a conversation

Continue an earlier conversation from the last 30 days in a new Agent on macOS and Linux across all four backends (unavailable on native Windows):

1. In **Agents**, tap **+**, then **Resume**.
2. Choose the Host, filter or search, tap a conversation to preview it, and tap **Resume in …**.
3. To keep a conversation past 30 days on this device, long-press its Agent and tap **Bookmark Conversation**, or swipe it in **Resume Conversation** and tap **Bookmark**.

### When the Host is offline

Heeler caches recent conversations on your device so you can keep reading offline (their Agents stay in **Agents** with a **Saved** badge). Sending and tool output return when the Host reconnects.

On macOS and Linux Hosts, Heeler also reads identifiable conversations in the background after connecting, so Agents you have not opened yet get a saved copy too (OpenCode, Amp, and Devin CLI read only while their Chat is open; native Windows does not read in the background).

Last checked on 2026-12-27 across Herdr TUI, Herdr Core, Tmux, and Rex.
