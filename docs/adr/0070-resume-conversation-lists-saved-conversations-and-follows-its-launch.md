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
- The rest, added the same day. Grok Build 1.0.92 (`grok --resume <id>`):
  one folder per session under a folder per directory, with a
  `summary.json` naming its id, directory, title and whether it is a
  subagent's. Droid 1.25.0 (`droid --resume <id>`): one folder per project
  directory, each file named for its id and opening with a `session_start`
  record that names the directory and title, and the calling session for a
  subagent's. OpenCode 2.0.32 (`opencode -s <id>`) and Devin CLI 3000.16.11
  (`devin --resume <id>`): one SQLite database each, which Chat already
  reads on the Host. OpenCode opens a missing id as a new session, and Devin
  answers one with a new session too, so only listed ids are offered. Amp
  0.0.1796256079 (`amp threads continue <id>`): threads on Amp's servers,
  listed by `amp threads list --json`, which also lists other machines'
  threads unless given this Host's installation id.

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
  opening system messages and annotation, a Pi or Oh My Pi session
  file's first two lines, a Grok Build `summary.json` and the first line of
  a Droid session the user has prompted. Long JSON strings are emptied on the Host, and the
  output stops at 1 MiB. Heeler parses these lines with Chat's own decoders.
  The list shows only programs Chat already reads on that Host and platform,
  and otherwise says why it can't.
- **SFTP otherwise.** On native Windows, or when the scan fails, runs out of
  time or finds a program's folder unreadable, that program's list reads the
  Host's files through `ChatHostFiles` over SFTP, with no Host Helper.
- **Databases through Chat's reads.** OpenCode and Devin CLI keep SQLite
  databases, so their lists are one more query on the exec each already has
  for Chat ([ADR 0025](0025-opencode-chat-reads-its-session-store.md)
  for OpenCode). An OpenCode store with neither side file, which OpenCode
  leaves after it exits on Linux, is read as immutable rather than refused,
  for the list and a conversation's preview, as is a Devin database without
  its `-wal`.
- **Amp by running it.** The scan runs `amp threads list --json` with the
  installation id in Amp's `device-id.json`, so only this Host's threads
  list, and kills it after 10 seconds. It looks for `amp` where agent
  discovery does. It needs Amp's servers, so a Host offline or signed out
  shows Amp's own error, and there is nothing to fall back to. Amp threads
  are not previewed, since Chat reads one only through the Amp that has it
  open.
- **Bounded.** At most 20 conversations per program per Host, from the last
  30 days, newest first. The scan ranks every Claude Code transcript, Codex
  rollout and Pi or Oh My Pi session file in the window by its last write,
  and reads up to 40 Codex, Antigravity CLI, Grok Build and Droid heads per
  Account, which leaves room for the subagents' sessions it drops. SFTP
  keeps a fixed budget of listings and head reads per Account: the 40 newest
  Claude Code, Pi or Oh My Pi project folders and the 20 newest files' heads
  in them, the window's Codex day folders with up to 40 rollout heads, up
  to 40 Antigravity CLI transcript heads, and the 40 newest Grok Build or
  Droid project folders with up to 40 heads in them.
- **Only conversations with a prompt.** Droid saves a session for every
  start, so a Droid session lists only once it holds a prompt of the user's
  (`"role":"user","content":[{`, which hook records and system notices lack).
  Over SFTP, a session whose first 16 KB lack one is left out only when those
  bytes are the whole file.
- **Titles.** A harness's own title or thread name first, such as Oh My Pi's
  title slot, Grok Build's generated title or Droid's session title once it
  is more than Droid's placeholder. Otherwise each visible row reads its transcript's last 64 KB
  and shows the latest prompt, the same rule a Conversation Switch uses
  ([ADR 0071](0071-switch-a-running-agents-conversation-in-place-by-command.md)).
  A search reads the rest, four at a time, so it can match them, and shows
  progress instead of no results until they are read.
- **Where it starts.** Every program but Antigravity CLI starts in the
  Workspace already open at the conversation's directory (Droid's last one,
  Amp's thread tree): its launch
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
  the device's cached binding, or its own resume, below. While a Switch Hold
  ([ADR 0071](0071-switch-a-running-agents-conversation-in-place-by-command.md))
  reads herdr's report as the conversation Chat switched to, the
  conversation herdr still names, and the cached binding of it, read as free.
  On herdr-core, tmux and Rex the cached binding counts only while Chat
  follows nothing for the Agent: Rex keeps no picked conversation in the
  cache, so after a switch there it still names the one left.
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
  conversation or no thread at all. A resumed OpenCode on herdr-core carries
  its `-s` id as the launch label, as a new one does, so the core's evidence
  binds it. On herdr-core, tmux and Rex, process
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
- List every Amp thread of the signed-in account. It includes other
  machines' threads and Amp's cloud sandboxes', whose directories aren't on
  this Host.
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
- Amp's list costs a request to Amp's servers, about a second, inside the
  scan. It is empty on a Host where Amp never ran, and says why when Heeler
  can't find `amp` on its PATH additions. A thread whose tree isn't where it
  started opens in the tree.
- A Workspace whose first Pane has moved to another directory is not reused.
- A conversation resumed in a directory made again finds none of the files it
  had. Resuming it in another directory, by copying its transcript into that
  directory's project folder, is not offered.
