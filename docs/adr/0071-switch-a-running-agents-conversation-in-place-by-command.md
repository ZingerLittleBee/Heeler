---
status: accepted
---

# Switch a running Agent's conversation in place by command

Claude Code 2.1.334, Codex 0.172.0, Antigravity CLI 1.5.21, Oh My Pi 19.4.1,
Grok Build 1.0.92, Droid 1.25.0 and Devin CLI 3000.16.11 each switch
conversations in place with `/resume <id>`. Pi 1.5.2's `/resume` opens its
own picker and takes no id: typed with one, the line goes to the model as a
prompt. OpenCode 2.0.32's `/sessions` and Amp's thread switch only open a
picker too. Grok Build answers an id it doesn't have by opening its picker
on `No matches`; Droid prints `Session not found`; Devin CLI prints
`Session not found`, or asks which directory to use or whether to take the
session from another process. Restarting the program would lose its process state, and on
herdr-core, tmux and Rex, Chat's binding assumes one process per Agent
([ADR 0034](0034-herdr-core-chat-binds-sessions-from-host-evidence.md)).
herdr keeps reporting the old Codex or Antigravity CLI conversation until the
next prompt.

## Decision

- **Type the program's own command.** Chat's `/resume` opens Heeler's list of
  the Agent's conversations: its directory's, or the Host's recent ones for
  Antigravity CLI. Choosing one types `/resume <id>` through the same
  screen-checked path a Composer send uses; on Rex, Antigravity CLI's goes on
  the control link with write verification
  ([ADR 0055](0055-rex-chat-types-on-the-control-connection.md)). Heeler
  refuses unless the Agent is idle and the screen shows an empty input box,
  and when another Agent holds the target it offers to open that Agent.
  Devin CLI lists its completions below the box while the command is in it;
  the box above them shows the line Enter sends, so Heeler checks that line.
- **Switch Hold on Herdr TUI.** Heeler keeps its own record of the switch and
  reads herdr's report of the left conversation as the target, until herdr
  reports anything else. It also writes the record on the device with the
  process group leading the pane at the switch, for up to 30 minutes. After an
  app restart it uses the record only while herdr still reports what it did at
  the switch, the Agent keeps its terminal, and the same process group leads
  the pane, and, for Codex, while the pane's Codex holds the target or no
  thread at all; otherwise it drops it. ADR 0068's hold check still runs on
  the target. While the hold lasts, Resume and the switch list show the left
  conversation as free.
- **Not for Pi, OpenCode or Amp.** Chat offers no `/resume` for them, so
  their own pickers stay in their terminals.
- **Failures by their own words.** Heeler reads each program's failure from
  the lines the command adds, as above. A Grok Build picker or a Devin CLI
  question left open reads as a failure, and stays in the terminal for the
  user.
- **Say when it can't confirm.** If Chat hasn't followed the target 22 seconds
  after the switch, when its last follow check is done, the banner stops
  spinning. It says Chat couldn't confirm the switch and offers the Agent's
  terminal. On Herdr TUI Heeler also lets go of the Switch Hold and its
  record, so Chat shows what herdr reports again.
- **Picks on process-bound Hosts.** On herdr-core, tmux and Rex, Heeler
  writes a pick for Codex, Antigravity CLI, Oh My Pi and Grok Build, whose
  process then holds two sessions, then checks the evidence again. Claude
  Code needs none: its session registry follows the switch. Neither do
  Droid and Devin CLI, whose evidence names the session their process has
  open on every Host kind, so their list is the directory's recent sessions
  rather than the process's candidates.
- **No restart path.** Native Windows Hosts are not offered the switch until
  it has been run there.

## Considered options

- Exit and restart the program on the chosen conversation. It loses the
  program's state and, on process-bound Hosts, the binding.
- Wait for herdr to report the new conversation. Chat would show the old one
  until the next prompt.

## Consequences

- Switching never kills a process. An in-place command that fails leaves the
  old conversation running.
- A failure the program prints after Heeler's 4-second watch, or in words
  Heeler doesn't know, reads as a switch Chat can't confirm: the banner says
  so after 22 seconds, and Chat goes back to herdr's report. A switch that did
  happen then shows once herdr reports it, at the next prompt.
- An app restart before herdr catches up keeps the target for 30 minutes.
  After that, or when the pane's process can't be read, Chat shows the old
  conversation until the next prompt.
- A conversation changed from the terminal while the app was closed, in the
  same process, still reads as the target until the next prompt. For Codex,
  the record goes only if Codex holds another thread; Antigravity CLI has no
  such check on Herdr TUI.
