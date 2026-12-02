---
status: accepted
---

# Switch a running Agent's conversation in place by command

Claude Code 2.1.334, Codex 0.172.0 and Antigravity CLI 1.5.21 each switch
conversations in place with `/resume <id>`. Restarting the program would lose
its process state, and on herdr-core, tmux and Rex, Chat's binding assumes one
process per Agent ([ADR 0034](0034-herdr-core-chat-binds-sessions-from-host-evidence.md)).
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
- **Switch Hold on Herdr TUI.** Heeler keeps its own record of the switch and
  reads herdr's report of the left conversation as the target, until herdr
  reports anything else.
- **Picks on process-bound Hosts.** On herdr-core, tmux and Rex, Heeler
  writes a pick for Codex and Antigravity CLI, then checks the evidence
  again. Claude Code needs none: its session registry follows the switch.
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
- A failure the program prints after Heeler's 4-second watch reads as a
  switch Chat can't confirm.
- The Switch Hold lives in memory, so an app restart before herdr catches up
  shows the old conversation.
