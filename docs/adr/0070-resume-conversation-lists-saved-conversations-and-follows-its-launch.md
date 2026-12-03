---
status: accepted
---

# Resume Conversation lists saved conversations and follows its own launch

The maintainer asked on 2026-12-02 for a way to continue a Claude Code, Codex
or Antigravity CLI conversation saved on a Host. Each harness resumes by id:
`claude --resume <id>`, `codex resume <id>` and `agy --conversation <id>`.
Each keeps its conversations differently:

- Claude Code: one folder per project directory.
- Codex: day folders of rollouts, plus `session_index.jsonl` for names.
- Antigravity CLI: an id-keyed store, with no directory recorded.
- Pi and Oh My Pi, added on 2026-12-03: one folder per project directory
  under the agent folder's `sessions`, each file named for its id and
  opening with a session record that names the directory, after a title slot
  in Oh My Pi. Pi 1.5.2 resumes with `pi --session <id>` and Oh My Pi 19.4.1
  with `omp --resume <id>`. Pi opens an id saved under another directory
  only after asking whether to fork it into the current one.

A Host can hold thousands of them across several Accounts. On Herdr TUI,
herdr reports a Codex or Antigravity CLI Agent's conversation only after its
first prompt, so a just-resumed Agent's Chat would wait for a conversation
that is already on screen in its terminal (Codex 0.172.0 and herdr 0.9.5,
[herdr compatibility](../agents/herdr-compatibility.md)).

The first build read the list over SFTP alone, and on a phone it never
finished. Measured on 2026-12-02 against one macOS Host: about 200 SFTP
operations (Claude Code 84, Codex 61, Antigravity CLI 56) share the Host's one
SFTP channel and run one at a time, each an open, reads, a stat and a close.
Over a 120 ms link the list took 105 to 148 seconds, against under 3 seconds
on loopback, on every Server Kind.

## Decision

- **One scan on the Host.** On a macOS or Linux Host the list is one bounded
  exec of a POSIX script on the Host's live connection: 30 seconds, with a
  20-second watchdog on the Host, like Chat's process read
  ([ADR 0034](0034-herdr-core-chat-binds-sessions-from-host-evidence.md)). It
  finds each Account's conversations from the window, keeps the newest, and
  sends back only the lines the list parses: a Claude Code transcript's
  first record and its latest title lines, a Codex rollout's first line and
  the matching `session_index.jsonl` names, an Antigravity CLI transcript's
  opening system messages and annotation, and a Pi or Oh My Pi session
  file's first two lines. Long JSON strings are emptied on the Host, and the
  output stops at 1 MiB. Heeler parses these lines with Chat's own decoders.
  The list shows only programs Chat already reads on that Host and platform,
  and otherwise says why it can't.
- **SFTP otherwise.** On native Windows, or when the scan fails, runs out of
  time or finds a program's folder unreadable, that program's list reads the
  Host's files through `ChatHostFiles` over SFTP, with no Host Helper.
- **Bounded.** At most 20 conversations per program per Host, from the last
  30 days, newest first. The scan ranks every Claude Code transcript, Codex
  rollout and Pi or Oh My Pi session file in the window by its last write,
  and reads up to 40 Codex and 40 Antigravity CLI heads per Account. SFTP
  keeps a fixed budget of listings and head reads per Account: the 40 newest
  Claude Code, Pi or Oh My Pi project folders and the 20 newest files' heads
  in them, the window's Codex day folders with up to 40 rollout heads, and
  up to 40 Antigravity CLI transcript heads.
- **Titles.** A harness's own title or thread name first, such as Oh My Pi's
  title slot. Otherwise each visible row reads its transcript's last 64 KB
  and shows the latest prompt, the same rule a Conversation Switch uses
  ([ADR 0071](0071-switch-a-running-agents-conversation-in-place-by-command.md)).
- **Where it starts.** Claude Code, Codex, Pi and Oh My Pi start in the
  Workspace already open at the conversation's directory: its launch
  directory, its checkout, or the directory of its first Pane, compared
  relative to the Host's home. Otherwise in a new Workspace there.
  Antigravity CLI starts in a Workspace the user picks, because it records
  no directory.
- **A deleted directory is made again only on request.** Claude Code finds a
  conversation only from the directory it ran in (2.1.334 answers
  `No conversation found` from any other), and no program starts in a
  directory that is gone. So before it starts, Heeler stats the directory
  over SFTP. When the Host says it is gone, as after a worktree is removed,
  Heeler asks, and only on **Recreate and Resume** makes it again, empty,
  with any missing parents, over SFTP. This is the one write a Rex Host's
  browsing makes. A stat that fails starts as before.
- **Never twice.** A conversation already open in a live Agent opens that
  Agent. Heeler knows it from herdr's report, the conversation Chat follows,
  the device's cached binding, or its own resume, below.
- **Codex without the shared server.** Codex resumes as
  `codex --no-daemon resume <id>`, since Chat shows nothing for a Codex on
  the shared server
  ([ADR 0068](0068-herdr-tui-codex-chat-follows-only-a-thread-its-codex-holds.md)).
- **Follow the launch until herdr speaks.** When Heeler resumes a
  conversation, it records the Agent's Pane and conversation as a resume
  seed. On Herdr TUI, while herdr has reported no conversation for that
  Agent (Pi and Oh My Pi report theirs as they start, so for them only
  briefly), Chat treats the seed as herdr's report. ADR 0068's hold check
  still runs on it. The first conversation herdr reports for the Agent
  replaces the seed for good. The seed goes when Chat switches the Agent to
  another conversation or the Agent leaves the list, and it marks its
  conversation as held only while herdr reports none and Chat follows none,
  so a conversation the Agent left from its terminal reads as free. On Herdr
  TUI Heeler also writes the seed on the device, with the process group
  whose arguments name the conversation, for up to 30 minutes.
  After an app restart it uses the seed only while herdr still reports no
  conversation for the Agent, the Agent keeps its terminal, the same process
  group leads the pane, and, for Codex, the pane's Codex holds that
  conversation or no thread at all. On herdr-core, tmux and Rex, process
  evidence binds as before
  ([ADR 0034](0034-herdr-core-chat-binds-sessions-from-host-evidence.md)); the
  seed only marks the conversation as held.

## Considered options

- SFTP alone, as first built. It runs no command on the Host, but its
  operations queue on one channel, so a mobile link waits minutes.
- More SFTP channels. They share the Host's link and channel admission, and
  each file still costs a chain of round trips.
- List through the Host Helper. It would need a Helper on every Host kind for
  a script the read can send itself.
- Write the seed into the device's Chat cache, so it outlives the app. The
  cache keeps what herdr reported for a Terminal, and a seed there would read
  as a report after the Terminal's program changed while the app was closed.
  Heeler keeps its own record instead and checks it against the pane's
  foreground process group before using it, so a program started since then
  never takes the seed.

## Consequences

- On a macOS or Linux Host the list opens in one round trip plus the Host's
  own scan, a few seconds on a mobile link. A conversation started before the
  window can be missing.
- The scan needs `find`, `stat`, `head`, `tail`, `awk` and `od` on the Host.
  Without them, on native Windows, or when it fails, the list takes SFTP's
  many round trips, and can also miss a quiet Claude Code project folder
  behind 40 busier ones.
- A resumed Agent's Chat shows its conversation at once on Herdr TUI, and
  still does after an app restart within 30 minutes, with the list marking it
  as held. Later, or when the pane's process can't be read, Chat waits for the
  first prompt as before.
- A conversation the user changes from the terminal while the app is closed,
  in the same process and before any prompt, still reads as the resumed one.
  For Codex, the seed goes only if Codex holds another thread.
- A Workspace whose first Pane has moved to another directory is not reused.
- A conversation resumed in a directory made again finds none of the files it
  had. Resuming it in another directory, by copying its transcript into that
  directory's project folder, is not offered.
