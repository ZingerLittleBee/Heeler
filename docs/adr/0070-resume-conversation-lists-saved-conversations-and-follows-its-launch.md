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

A Host can hold thousands of them across several Accounts. On Herdr TUI,
herdr reports a Codex or Antigravity CLI Agent's conversation only after its
first prompt, so a just-resumed Agent's Chat would wait for a conversation
that is already on screen in its terminal (Codex 0.172.0 and herdr 0.9.5,
[herdr compatibility](../agents/herdr-compatibility.md)).

## Decision

- **Read through Chat's file reach.** The list reads the Host's files through
  `ChatHostFiles`, SFTP on the Host's live connection, with no exec and no
  Host Helper. It lists only programs Chat already reads on that Host and
  platform, and otherwise says why it can't.
- **Bounded.** At most 20 conversations per program per Host, from the last
  30 days, newest first, with a fixed budget of listings and head reads per
  Account: the 40 newest Claude Code project folders, the window's Codex day
  folders with up to 40 rollout heads, and up to 40 Antigravity CLI
  transcript heads.
- **Titles.** A harness's own title or thread name first. Otherwise each
  visible row reads its transcript's last 64 KB and shows the latest prompt,
  the same rule a Conversation Switch uses
  ([ADR 0071](0071-switch-a-running-agents-conversation-in-place-by-command.md)).
- **Where it starts.** Claude Code and Codex start in the Workspace already
  open at the conversation's directory: its launch directory, its checkout,
  or the directory of its first Pane, compared relative to the Host's home.
  Otherwise in a new Workspace there. Antigravity CLI starts in a Workspace
  the user picks, because it records no directory.
- **Never twice.** A conversation already open in a live Agent opens that
  Agent. Heeler knows it from herdr's report, the conversation Chat follows,
  the device's cached binding, or its own resume, below.
- **Codex without the shared server.** Codex resumes as
  `codex --no-daemon resume <id>`, since Chat shows nothing for a Codex on
  the shared server
  ([ADR 0068](0068-herdr-tui-codex-chat-follows-only-a-thread-its-codex-holds.md)).
- **Follow the launch until herdr speaks.** When Heeler resumes a
  conversation, it records the Agent's Pane and conversation as a resume seed.
  On Herdr TUI, while herdr has reported no conversation for that Agent,
  Chat treats the seed as herdr's report. ADR 0068's hold check still runs on
  it. The first conversation herdr reports for the Agent replaces the seed for
  good, and the seed goes when the Agent leaves the list. On Herdr TUI Heeler
  also writes the seed on the device, with the process group whose arguments
  name the conversation, for up to 30 minutes. After an app restart it uses
  the seed only while herdr still reports no conversation for the Agent, the
  Agent keeps its terminal, the same process group leads the pane, and, for
  Codex, the pane's Codex holds that conversation or no thread at all. On
  herdr-core, tmux and Rex, process evidence binds as before
  ([ADR 0034](0034-herdr-core-chat-binds-sessions-from-host-evidence.md)); the seed
  only marks the conversation as held.

## Considered options

- List from a process on the Host, such as the Host Helper. It would see
  more, but needs a Helper on every Host kind for a read SFTP already does.
- Rank every transcript on the Host by its last write. It finds old
  conversations that are active again, at a cost that grows with the Host.
- Write the seed into the device's Chat cache, so it outlives the app. The
  cache keeps what herdr reported for a Terminal, and a seed there would read
  as a report after the Terminal's program changed while the app was closed.
  Heeler keeps its own record instead and checks it against the pane's
  foreground process group before using it, so a program started since then
  never takes the seed.

## Consequences

- The list opens in a bounded number of round trips. A conversation started
  before the window, or in a quiet Claude Code project folder behind 40
  busier ones, can be missing.
- A resumed Agent's Chat shows its conversation at once on Herdr TUI, and
  still does after an app restart within 30 minutes, with the list marking it
  as held. Later, or when the pane's process can't be read, Chat waits for the
  first prompt as before.
- A conversation the user changes from the terminal while the app is closed,
  in the same process and before any prompt, still reads as the resumed one.
  For Codex, the seed goes only if Codex holds another thread.
- A Workspace whose first Pane has moved to another directory is not reused.
