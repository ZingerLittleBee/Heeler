---
status: accepted
---

# Resume an ended Agent in its shell, or as a new Agent

When an Agent's program exits, the Agent leaves the Host's inventory and its
open detail showed **Agent Gone**, though the conversation is saved and the
user was reading it in Chat. Herdr TUI and tmux keep no departed Agent at all,
herdr-core keeps one only for its own Terminals, and Rex keeps the block. A
pane left at its shell can take the program again, but typing into a shell
can't be taken back, and only POSIX shells take the line Heeler would type.

## Decision

- **Hold the departure.** When the program of an Agent whose Chat is on
  screen exits, and Chat knows its conversation and has shown some of it,
  `ConsoleStore` keeps the Agent as departed itself on Hosts whose inventory
  keeps none: Herdr TUI, tmux, and herdr-core Agents back at a shell. The
  detail and its Chat stay, with the Resume Card in the Composer's place.
  Without those conditions, or when the pane closed, the detail shows the
  departure as before.
- **Decide before acting.** Resume picks its path from `HostCapabilities`
  and what the Host shows, never by trying one path after another fails.
- **In place, only at a checked shell.** Where the Terminal's shell is back,
  Heeler starts the program there:
  - Herdr TUI with the Default Account: herdr `agent.start` on the pane.
  - Otherwise on POSIX Hosts, one line,
    `env VAR=dir <program> <resume arguments>`, quoted for sh, bash, zsh and
    fish, typed only after the Host shows a shell leading the pane's
    foreground. herdr-core and Rex read the foreground again right before
    typing; tmux checks it inside the same command pinned to its server.
- **Else a new Agent.** On a finished Terminal, a closed tmux window or Rex
  block, and every native Windows shell, Heeler starts a new Agent on the
  conversation in the same Workspace
  ([ADR 0070](0070-resume-conversation-lists-saved-conversations-and-follows-its-launch.md))
  and moves the detail to it.
- **Same conversation on screen.** Either way, Heeler seeds the resumed
  conversation as ADR 0070 does, so Chat keeps the timeline and marks where
  the new run begins with a **Resumed** divider.
- **Never twice.** If another Agent already holds the conversation, Resume
  opens that Agent.

## Considered options

- Always start a new Agent. Simplest, but leaves the old shell pane behind
  and moves the user to another Terminal for every resume.
- Type into native Windows shells too. PowerShell and cmd quote differently,
  and no path has been tried on a Windows Host.
- Hold every departure, Chat on screen or not. An Agent nobody was reading
  would linger in the list as departed.

## Consequences

- A user reading Chat when the program exits keeps reading and resumes with
  one tap, usually in the same Terminal.
- An Agent that exits while its terminal shows still reads **Agent Gone** on
  Herdr TUI and tmux.
- On native Windows, Resume leaves the old shell open beside the new Agent.
- The **Resumed** divider lives in memory, so a restarted app no longer shows
  it.
- If a typed line runs but the program doesn't appear within 30 seconds, the
  card says it didn't start; **Try Again** first looks for an Agent already on
  the conversation.
