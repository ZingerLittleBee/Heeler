---
status: accepted
---

# Native Chat from the Agent's own transcript

A Claude Code, Codex, Pi, Oh My Pi, Grok Build, OpenCode or Antigravity CLI
Agent's detail can show Chat in its terminal's place: the Agent's
conversation as native rows, read from the transcript its program writes on
the Host. Heeler reads that file read-only over SFTP on the Host's existing
SSH connection, with one adapter per program: Claude Code's project JSONL,
with its subagent transcripts under `<session>/subagents/`; Codex's rollout
in its paginated and legacy forms; Pi/Oh My Pi's v2-v3 tree JSONL; Grok
Build's `updates.jsonl`; and Antigravity CLI's `transcript_full.jsonl`.
OpenCode 2.x writes no transcript file, so Chat reads its
session's rows from OpenCode's own SQLite database with a bounded read-only
query on the Host instead;
[ADR 0025](0025-opencode-chat-reads-its-session-store.md) records that read
path and how Chat tells when OpenCode has left the conversation herdr reports.
Nothing is installed on the Host
and herdr is unchanged. herdr still owns the Agent's identity and Agent
Status, submission through `agent.prompt`, and keys through `agent.send_keys`;
its `agent_session` names the transcript by a Claude Code session id, a
Codex thread id or a Grok Build session id, or Pi/OMP's exact absolute JSONL
path (with UUID lookup for older integrations), or an OpenCode `ses_` id,
or an Antigravity CLI conversation id.
Other Agents, and every Agent on a native Windows Host, hide the entry.

The formats as observed are recorded in
[Claude Code transcripts](../research/claude-code-transcript-format.md) and
[Codex rollouts](../research/codex-rollout-format.md); the herdr behavior Chat
relies on is in the
[versioned compatibility notes](../agents/herdr-compatibility.md).

Pi/OMP observations are in [Pi transcripts](../research/pi-transcript-format.md).
Their adapter follows `parentId` from the latest selected leaf, including
invisible state records. A live Pi/OMP window never prepends unproven cached
history: that prefix may belong to a branch the user abandoned. Offline cached
conversations still restore; online earlier history is loaded from the file.
Custom session directories work when herdr reports the file path. UUID-only
lookup stays within `.pi/agent/sessions` or `.omp/agent/sessions`.
Pi and OMP report a new session's path at startup but write the file with
its first reply, so a reported path with no file, or an empty one, is a new
conversation: Chat shows it as empty, looks again on every poll without
backing off, and keeps a sent message's echo waiting rather than overdue.
Claude Code reports a new session's id at startup and writes the file with
its first message, and herdr does not pass on the path. A Claude session
with no file in any project directory is new when
`~/.claude/session-env/<id>/` exists: Claude Code makes it before running
the SessionStart hook that reports the session. Chat shows it as empty too,
and looks again on every poll under the Agent's directories alone, searching
every project directory again only when herdr reports another status, as a
prompt brings. Claude Code records a message as it takes it, so that echo
still times out, and a session that leaves a message from Chat unrecorded
past that timeout saves nothing: Chat shows it as Not Found. Once a file was
followed or saved on the device, its absence is Not Found.
OMP sometimes rewrites its file atomically, filling in the session header,
so a Pi/OMP file is identified by its header's session id rather than its
first bytes, and Chat's sends are confirmed by entry: a rewrite neither
drops the saved conversation nor confirms a send twice.
A message that steers a running turn (Oh My Pi's `steering` flag, or a Pi
prompt written within moments of the turn's tool results) shows inside that
turn instead of interrupting it, and still confirms Chat's send. Once
delivered it carries no mark, as in the program's own terminal; only a
prompt the program records as waiting and not yet delivered (Claude Code's
enqueue, an OpenCode inbox row) is marked Queued until its delivery
replaces it.
A prompt typed after resuming a turn whose process died opens a turn of its
own.

Pi's stock rule editor and OMP's rounded box require a visible software cursor.
Pi's empty editor is one row between its rules, directly above a footer whose
working-directory row is followed by a context-usage stats row; any row
between the editor and that footer is a completion list. While a turn runs,
Pi sets a braille spinner and label into the top rule (`── ⠸ Working ───`);
that editor still takes a message, which steers the turn.
OMP's status-band composer is recognized by its filled header, percentage
gauge and `╰─` prompt even when herdr omits the hardware cursor. Only the
header's idle glyph (`π > ` in the 18.10.4 unicode preset, `π-<profile> > `
under a profile in 18.13.3, U+F0D57 in the 18.11.1 nerd preset) lets Chat
send. A braille spinner there means a turn is running, so Chat holds the
message rather than steer it; an approval or ask panel resting on the band
also holds it. The italic first-message hint on the prompt row, with the icons
before it (⇧⇥ in the unicode preset), is not a draft.
Drafts, completion popups and other editor shapes stay in the terminal.
OMP's tool approval and single-select question get Blocked cards (see Blocked
cards); any other titled OMP panel ending the screen or resting on the band,
such as the plan review, holds sending, and Pi's extension dialogs stay in
the terminal. Neither program reuses Claude/Codex option digit bindings.
Their `/` menu and shell-command refusals use the same Chat send rules as the
existing adapters.

Grok Build observations are in
[Grok Build transcripts](../research/grok-build-transcript-format.md).
herdr reports a Grok Build session by the lowercase UUIDv7 that names its
folder, and Chat reads only that form, as given. The adapter looks for
`<group>/<id>/updates.jsonl` under `~/.grok/sessions`, where the group is the
Agent's directory percent-encoded as Grok Build names it or, past 255 bytes,
a slug whose `.cwd` file holds the directory. A session forked into a
worktree files under the worktree's group while herdr still reports the
pane's directory, so the other groups follow, worktrees first, up to 200; a
file counts only when its first record names the session. Entries are keyed
by byte offset, never by Grok Build's event ids, which a fork copies. Ctrl+C
before a turn's first output puts the prompt back in Grok Build's input box
and writes no end, so once herdr reports the Agent idle, a turn that holds
only its prompt ends as stopped before a reply; the next prompt is recorded
under the same index, joined with the text put back, and takes that turn
over. A `rewind_marker` hides the turns from its target prompt on, even when
the loaded lines start after that prompt. Grok Build writes a prompt sent
while it works only when that prompt's turn starts, and herdr reports it
Working for a whole `/compact`, so a sent message's 10 seconds count only
while herdr reports the Agent neither Working nor Blocked.

Grok Build's input box is the bottom-most rounded box whose first row starts
with its `❯` prompt. Chat sends only when the box holds no typed text and the
footer shows it has focus (`Shift+Tab:mode` or `accept suggestion`), or from
the Welcome screen; the italic suggestion Grok Build draws is not a draft.
At 20 rows or fewer, as on a phone with the keyboard up, Grok Build's compact
footer is only `Ctrl+.:shortcuts` whatever has focus, so there an empty box
without the `Build anything` placeholder, which it draws only without focus,
counts as focused. The same holds in the dashboard's view of one agent, whose
own hints come first and stop before `Shift+Tab:mode` at a phone's 62 columns;
its box is read like the conversation's own, and the session check below
decides whose agent it shows.
Its dashboard, where a message starts a new agent, its pickers, popups and
`/btw` panel, a pending second key press, `/multiline`, a queued message being
edited, shell and remember modes, minimal mode, and a wait on a subagent or
background task, which a message would cancel, all hold the message. A card
the dashboard's view shows stays generic. Stop presses nothing in that view,
which stays until Grok Build restarts. Where Ctrl+C there would confirm a
pending quit, quit while a cancel is pending, or only clear a draft, Stop
says so as it does on the conversation's own view; otherwise it says to stop
the turn with Ctrl+C in the terminal. Grok Build can put a stashed draft
back in the box right after it takes a message, so only text the message
contains marks it Not delivered; other text holds the next send.

herdr follows Grok Build's `/new`, `/clear` and a message sent from its
dashboard, but keeps the earlier session after `/resume`, `/fork` and going
back from the dashboard, and Chat follows herdr. At Grok Build's start a
message from the Welcome screen went to the session herdr reported, but on
the Welcome screen `/welcome` opens later, text sent there started a new
session first, which herdr then reported (1.0.62): a message then ran in it,
and a `/resume` left herdr on it, empty, while the screen showed the resumed
session. The Welcome screen's Resume session picker (Ctrl+R) started no
session, so the hold there names it as the way back. The screen read that
checks the input box before a send therefore also holds the message when it
shows a `Session <id>` line for another session, a newest message the
conversation doesn't have (only once herdr reports the Agent idle and a
transcript read since then has landed), or the Welcome screen of a
conversation that already has messages. A conversation with no message yet
has none of its own on screen, so there any message shown, a command or a
chip aside, holds the send; herdr can report a new session before Grok Build
writes its first prompt, and a send in between holds until a read finds that
prompt. Once the dashboard opened an agent, Grok Build kept the dashboard's
view of one agent, also after `/resume` and leaving the dashboard, until it
restarted (1.0.62); that view takes a message only when the check finds this
conversation's newest message there, and holds it otherwise, also while
herdr reports no session. Such a hold reads the Agent's record again, so a
`/new` herdr has just reported is followed. Nothing is read from the Host
between that screen read and the prompt. At 20 rows or fewer Grok Build
draws the user's messages without their `❯`, so there the screen shows no
newest message, and unless a `Session <id>` line for another session shows,
only the read after a send catches a message another session took. In the
dashboard's view of one agent nothing on screen can then prove the
conversation, so Chat holds every send there whenever it recognizes that
view at that size, even while it shows this conversation; no capture shows
whether the view keeps its `‹ i/n ›` header and `Ctrl+\:dashboard` footer at
20 rows. The way out is to show the terminal with the keyboard down, which
gives the pane more than 20 rows (41 rows on the phone, as measured), or to
restart Grok Build. After a send, Chat reads what Grok Build added to the
folder's `prompt_history.jsonl` since just before the send, up to 64 KiB:
two seconds after a message delivered while herdr reported the Agent neither
Working nor Blocked, and again when the message would go overdue. When no line
with the message's text names this session and exactly one names another, the
message reads "Sent, but the Agent recorded it in another session.", and every
later send is held until this conversation records a prompt, a send's screen
check finds this conversation's newest message (not one that reads the same as
a message recorded elsewhere), that message is recorded here after all, or
herdr reports another session. That message's echo leaves when this
conversation records a later prompt, usually at the read that also ends the
hold, rather than stay below the turns after it. A prompt with the same text
recorded here is matched to that message only when no other message from Chat
takes it, so the text sent again from Chat is matched to the new message. A
`/resume` to a session already open writes nothing until its next prompt, so
only that read tells, after the send. A session filed under another
directory's group, such as a worktree fork, records its prompts in that
group's file, so a message sent to it only goes overdue. Chat doesn't watch
the screen between sends.

Antigravity CLI (`agy`) observations are in
[Antigravity CLI transcripts](../research/antigravity-cli-transcript-format.md).
herdr reports an agy conversation by the lowercase UUIDv4 that names its
folder, and only from a prompt: a fresh launch, and one resumed with
`--conversation` or `-c`, reports none until its next prompt, and after
`/clear` herdr keeps the earlier conversation until the next prompt, so Chat
shows that one until then. Chat reads only a UUID, lowercased. The adapter
follows `brain/<id>/.system_generated/logs/transcript_full.jsonl` under
`~/.gemini/antigravity-cli`, then under each added Account's directory; a
folder without that file is a conversation still to start, as `/clear`
leaves one. agy writes the same steps to `transcript.jsonl` beside it, but
that file encodes every tool argument as a JSON string and cuts a long field
or argument to its ends around a `<truncated N bytes>` marker, which can
leave an argument unreadable. The full file keeps arguments as JSON values
and cuts nothing, so Chat reads it, though it runs about twice the size (1
to 4.4 times in a census of 28 conversations). A turn of large reads can
fill several MB, so a request the list makes by itself reads at most 4 MiB
there, as in Grok Build.

agy's tool calls carry no id. Their results follow the planner response that
made them, one step each in call order, so the reducer pairs each result
with the oldest call still waiting for one, as all 1,917 results in the
census pair across 305 batches of several calls. A call the next planner
response finds without a result never gets one. No step marks a turn's end,
and Esc or Ctrl+C writes nothing, so a prompt that follows a turn with no
reply ends that turn as interrupted, along with a call it left open. A
step's `created_at` is when it started, so agy turns show no time worked. A
command sent to the background writes one `RUNNING` result and ends with a
later system message from its task, and the notice agy adds when a
conversation resumes marks a task still running as stopped. That result is
agy's instructions to the model, so the row reads no output from it. A
`schedule` wait's result reads the same, but no end ever comes, so a wait
is no task: its row reads done once agy goes on past it, and a restart
neither stops it nor adds a notice. A `/compact` checkpoint a window starts
at counts as its turn's reply, since the prompt above it is cut off and agy
writes nothing after it. agy writes a
prompt sent while it works only when it takes that prompt, so a sent
message's 10 seconds count only while herdr reports the Agent neither
Working nor Blocked, as for Grok Build. After a send, Chat reads what agy
appended to the data root's `history.jsonl` since just before the send, up
to 64 KiB, and a line with the message's text under another conversation's
id raises the same hold as Grok Build's prompt log (above). Every agy on the
data root writes to that log, a fresh launch's first prompt carries no id
there, and a queued prompt is logged at Enter, so it can only tell that
another conversation took a message.

agy's input box is two full-width grey rules with a `>` row between them,
drawn inline on the normal screen; under `NO_COLOR` agy 1.5.3 draws no
colors but keeps bold, dim, italic and underline, so the rules and the `>`
are plain and Chat reads a box only when its rules and marker share one
palette. Chat sends only into an empty box with nothing under it and an
idle or running-turn footer it knows (`? for shortcuts`, nothing at the
left, an armed exit, `esc to cancel`, or `Press up to edit queued
messages`); a mode's hint is not a draft, and an armed exit does not hold,
since the paste disarms it. A draft, bash mode, a popup or panel under the
box, another footer, an exited agy and any screen without the
box hold the message, whatever herdr reports. Vim mode (`/settings` >
Editor Mode) draws `-- INSERT --` or `-- VISUAL --` before the footer's
hint, a footer Chat doesn't know, and nothing in Normal mode, whose box
reads as idle. herdr 0.9.5's `agent.prompt` into Normal mode was submitted
as typed and started a turn (2026-11-08), so Chat need not tell Normal
mode from idle. Every agy dialog takes the box's place, and herdr
0.9.5 reports some of them done or idle (see Blocked cards), where the
prompt's Enter answers the dialog: an `agent.prompt` sent into a file edit
dialog was swallowed, and its Enter accepted the edit (1.5.3). Because a
dialog draws no box, the screen check holds whenever one is open, while a
turn with an empty box queues the message until the turn ends, and
Stop's Esc puts an untaken queued message back in the box. agy takes `exit`,
`quit`, `:q`, a leading `?` or `:` and a `/btw` after the start as text, so
Chat refuses none of them. The `/` menu offers agy's skills as `/name`,
except one named like a built-in command or alias, since which of the two
runs is not known, and one whose `SKILL.md` frontmatter says
`disable-slash-command: true`, which agy hides from `/` and `/name`.
`/compact` goes with its trailing space, which agy trims. Stop presses one
Esc, which stops a running turn and puts a queued message back in the box;
Ctrl+C is never sent, since on an idle box it arms exit. Esc in bash mode
leaves it and drops the command typed there (captured idle), so Stop reads
the screen first and presses nothing while bash mode holds a command.
A command still running when its `WaitMsBeforeAsync` passes (10 s on every
call seen, even when the prompt asks for the foreground) becomes a
background task, which Esc and Ctrl+C leave running; only `k` in agy's
`/tasks` panel ends one, with no confirmation. So Chat's Stop follows its Esc
through when the stopped turn has such a command running: once the screen
shows the turn ended, it types `/tasks` into the empty idle box, presses
Enter while the `/` popup selects `/tasks`, presses `k` in the panel on each
of the turn's running commands, moving one row at a time, and closes it with
Esc. The panel lists the conversation's tasks newest first with the Host's
local start times, so its top rows must name the turn's background commands
in order, matched by command. A daemon (`IsDaemon`), which agy's own
headless runs leave running, and a task from an earlier turn are never
selected. Each key goes only after the latest read passes its check, which
herdr-core's typing makes again. That read is the one its step waited for
when it shows what the key needs, else a fresh one: a second herdr TUI read
before every key made each step 3 to 4.5 s live. A step gives agy 3 s,
reading once more after them whatever a read takes, and a read that fails is
tried again within it. A failed check takes back only what the follow-through
typed: Esc closes the panel, and in the box six Backspaces in one send erase
its own `/tasks` and close the popup, since Esc there closes the popup but
keeps the text and a second Esc opens it again; any other draft stays.
Chat then says what still runs and how to end it in the terminal, with
Open in Terminal. The commands are the transcript's open turn's as Stop is
tapped, since agy writes nothing on Esc, and none while a send of Chat's
waits for its record, when the open turn it shows may be the one before.
An overdue send does not count: its echo clock stops while agy works, so
it ran out on a send no turn began with. A prompt from elsewhere (the
terminal, another client) starts a turn Chat reads seconds later, while a
turn an Esc ended still reads as open with its commands running. So unless
a transcript read that reached its end began after herdr last reported the
turn starting, Chat reads again first, and follows through only once such
a read shows the tapped turn still open; a turn it cannot place gets
nothing pressed and a notice of what may still run. agy names a command's
task only in the step it writes 10 s after the command starts, and a
transcript read bringing that step took up to 5.8 s live, so a tap can
come before Chat knows the command. When it knows none, the follow-through
reads the screen after the Esc and, unless that read shows no task (its
row under the box or the footer's task count), wakes the transcript read
and waits up to 8 s for the tapped turn's commands, never another turn's,
ending the wait once such a read shows another turn open. When no read in
that time places the open turn, as over a stalled link, nothing is pressed
and Chat says a command may still run. A Composer send,
from Chat or the terminal page in any window, is held while the
follow-through reads and types, since it would land between two of its
keys: the keys queue is the Agent's, as the Composer is. The draft stays
and nothing resends it. The follow-through ends as its last step returns,
so a send just after goes. Its hold's notice, if still shown, then gives
way to one saying Stop has finished and nothing was sent, which ends as
any notice does: agy is Idle by then, so no status change would end the
hold's, and ending it with the follow-through hid a send held at its end
(live). agy records a kill only with the next prompt, so the row reads
Started until then (1.5.3, live). It writes the kill just after that
prompt, but Chat shows its notice at the end of the stopped turn, where a
finish agy held falls (written before the prompt), not at the top of the
next turn. A task that ends during a later turn's work still shows there.
agy's model sometimes ends a turn itself seconds after sending a command
to the background or starting a Subagent, saying it waits for it. Because
agy's `PreInvocation` hook reports the Agent Idle as soon as that foreground
turn finishes, `ConsoleStore` promotes an Idle or Done Antigravity CLI Agent's
displayed Agent Status to Working while a live connected read confirms
non-stale running Background Work (Subagents, Workflows, or non-daemon
background commands), and `AgentChatStore` keeps polling gently at its idle
interval even while Chat is hidden until that Background Work finishes so the
Console returns to Idle on time. Because Antigravity CLI writes nothing to the
main transcript while a background task or Subagent runs silently for hours —
nor when a task is killed in `/tasks`, a Subagent finishes after an interrupted
parent turn, or `agy` exits before the next prompt — `AgentChatStore` also
follows SFTP `tasks/task-<N>.log` stats and each Subagent's own
`transcript_full.jsonl` (`AgyBackgroundWorkFollower`) and checks `AgyScreen`
(the running-task strip and footer count, `/tasks` panel rows, an unobstructed
idle input box with no running tasks, or `agy`'s exit line, re-polling the
transcript once before retiring an item as stopped so a concurrent completion
record wins). `AgentChatStore` itself still tracks the Host's underlying
reported status so idle permission dialogs, echo clocks, and turn headers stay
accurate; Chat's `/tasks` Stop follow-through runs only when a foreground turn
was actually Working at the tap, so background work after a completed turn runs
to its end unless the user ends a command in the terminal with `/tasks` and
`k`. The terminal's own Stop stays one Esc.

## Entry and the terminal

A button for the surface not showing, sharing the detail header's More-menu
capsule whether the header is folded or not, and Show Chat and Show Agent
Terminal in the Composer's More menu, swap the two surfaces in place. The
button keeps the switch out of the Agent switcher row, whose chips and
keyboard buttons fill a phone's width. The surfaces are never mounted
together. Terminal is the default, and a choice is remembered app-wide. Each
detail copies it when it opens, so a choice in one window does not swap
another window's screen. Chat holds no Attach. Switching to it releases the
Agent's terminal to ADR 0017's retention, where the PTY keeps feeding the
retained surface and nothing resizes it; switching back shows that terminal,
or attaches again if it was evicted. Direct Input stays on the terminal, and
⌘E is disabled while Chat shows.

When Chat cannot show a conversation it says why and keeps the terminal one tap away: herdr reports no session ID, the transcript is not found or holds another session, or it is in a form Chat does not read. A missing session ID does not establish whether the integration is installed, so Chat waits for the identity and offers Check Again without an installation command. A failed Agent query appears as a read failure, preserves any messages already shown, and retries; a successful query clears only its own failure, leaving transcript read failures visible. A read that times out never redials: Chat says the Host is slow to answer and when it reads next, waits 5, 10, 20, then every 30 seconds between tries until one works, and reads at once on Retry Now, when Chat shows again or when the Host reconnects, still counting the timeouts in a row. Without messages to show, the timeout takes the conversation's place; after three in a row it says the Host may be under heavy load and leads with the Agent's terminal.

## Reading and caching

Chat follows only the session herdr reports, and only the conversation's
current branch. It opens on the last 1 MiB of the file, reads older pages as
the user scrolls up, and reads what the program appends: every second while
the Agent is Working or Blocked, while a live read shows Background Work
running, and for 15 seconds after a change, a send or a status change, every
4 seconds otherwise. Compaction keeps the history above a
separator, which previews the program's Markdown summary as plain lines and
reads only its three preview lines aloud; rolled-back turns are hidden. When a
sent message has not appeared after 10 seconds, Chat reads the Agent's record
again, because the program may have moved to a session herdr reports later. A
Pi or Oh My Pi `/compact` waits for one screen read first, and keeps waiting
while that read shows its compaction running ("Compacting context..."), which
herdr reports as idle; the 10 seconds then count from the last read that saw
it. While Chat shows an idle Agent,
it reads the record at its idle poll, at least 5 seconds apart (about every
8 seconds at the 4-second pace): Claude Code's `/clear`, Pi's and Oh My
Pi's `/new` and `/resume`, and Grok Build's `/new` and `/clear` typed in the
terminal move the Agent to another session, and no event says so. Codex
reports a new thread only with its
first prompt, when the Agent is working again. Hidden and working Chats
don't read it on that pace. A status change reads the record again and
looks for a Codex thread's file again, which an undo moves, except a
dialog opening inside a turn or its answer. So on Herdr TUI, Chat's only
request beside the card's screen read is then its transcript read; the
Console still takes a `session.snapshot` for the status change over the
same SSH connection. The
list is a `UICollectionView`
of hosted SwiftUI rows with its own single-column layout: it opens at the
newest row and keeps the reader's place while rows above it measure, which
needs anchoring in the same main-thread turn.

Earlier history loads by itself as the reader nears the top of the list. Each
request reads pages until it brings the start of a turn not shown before,
since a page that ends inside a turn adds only steps its fold hides, or until
it reaches the start of the file or has read 32 MiB. Each page shows as it
comes, and Chat looks for what the Agent wrote between pages, because a search
that long over a phone's connection otherwise leaves the list short and stale
until it ends. Leaving Chat keeps the request, which goes on when Chat returns.
Reopened, the live window starts at the tail below rows the cache shows, and
the reducer needs those records to walk further up, so a request reads them
again. They spend none of its 32 MiB: it would otherwise end with nothing new.
A request the list makes by itself reads as one from Load Earlier Messages does, except in Grok Build,
where it reads at most 4 MiB. Grok Build records each `read_file` result in
full, so one turn can fill tens of MB: a turn that read 21 files of 99,000
bytes and compacted automatically three times wrote result lines of about
402 KB and grew its file from 62 KB to 34.2 MB. When those 4 MiB end inside
one turn, the list stops asking, and Load Earlier Messages reads on with the
32 MiB search. The list loads by itself again once a tap brings a turn's
start or the conversation opens again.

Tool activity is one row per call, and two or more calls in a row share a
group row (see Turns and tool groups). Decoding keeps a preview of at most
40 lines or 8 KiB; expanding a row reads its record again, at most 1 MiB, and
shows up to 1,000 lines or 64 KiB. A spilled Claude Code output is read only
from `<session>/tool-results/` beside the transcript, and a Workflow's journal
only from `<session>/subagents/workflows/<runId>/journal.jsonl`, with the run
id checked to be one `wf_` path component. Chat reads no other path a
transcript names. Beside a Grok Build session's folder it reads one more
file, the group's `prompt_history.jsonl`, and only what it gained since
just before a send, at most 64 KiB. Those lines can hold prompts from other
Grok Build sessions in the same directory; Chat compares them with the sent
message in memory and discards them, never caching, logging or showing
them.

Claude Code's file changes show as its terminal shows them, in the Changes
view's colors with one column of line numbers. An Edit or Write row expands to
its diff. A Bash row lists the files its command changed, from the
`bashEditDiff` Claude Code records in some permission modes: a line per file
with its path relative to the record's working directory and its counts, whose
diff opens in place up to 40 lines, with View All for the rest. A row holds at
most 40 diff lines or 32 KiB; opening more reads the record again, up to
2,000 lines or 512 KiB. Claude Code's notes stay: files named without a diff,
a skipped or unavailable diff, a command that ran beside another, and a git
step that can move the working tree. Chat looks for that step in more of a
command than the terminal does, so it may note one the terminal doesn't
rather than miss one. The terminal hides that command's hunks until its view
is expanded; Chat's diffs are closed until tapped, so it lists them under the
note.

Pi and Oh My Pi edits list the files their results record, shown the same
way: Oh My Pi's numbered diff without hunk headers, one per file under
`perFileResults` when an edit changed several, and Pi's unified patch, whose
path comes from the call.

Conversations persist in Caches with Complete file protection: decoded entries
and read cursors, never tool output or diff lines, which an expanded row
fetches again. The cache is limited to 300 MB, pruned least recently used,
drops documents unused for 30 days, forgets a Host's documents when the Host
is deleted, and can be cleared in Settings. A cached conversation opens at
once, stays readable offline, and survives the remote file's removal.

Each Host also keeps its Chat entry points: the Agents last seen and the
conversation each was bound to, so an offline Console still lists them and a
live Agent that has not reported its session reopens the right one. An entry
listed while its Host is unproven is removed on the device, with its cached
conversation and pin, never through a close request; a later snapshot lists
the Agent again if it still runs. Those bindings belong to one machine and herdr session. The machine is the host
key the device trusts for the Host (ADR 0022), not a route: routes may be
added, reordered, or edited freely, but a replaced key, a changed account, or
another herdr session drops them. So does another Herdr Endpoint socket,
which names another herdr server; a changed launcher keeps them. Because
trusting a replaced key leaves the Host record unchanged, every new
connection re-proves the saved bindings before live Agents can use them. A
Host the device holds no key for yet, and directories saved before the Host
had one, compare the primary route instead.

Image tool rows with a recorded Host file path show the image as a thumbnail
under their title, and a tap on it opens a zoomable sheet; a long press
previews the sheet. Every program records the path: a Claude Code Read whose
result is an image, Codex's image views and generated images, a Grok Build
`read_file` whose result holds an image, a Pi or Oh My Pi `read` whose result
says it read an image file (Oh My Pi names the resolved file in
`details.mediaPath`), an OpenCode 2 read whose result returns an image (named
as the path it read), an OpenCode 1.x read of a file with an image
extension, and an Antigravity CLI read whose result attaches an image as
`media` (agy's copy, named by a `file:` URL or an absolute path). Paths come
from transcript metadata, resolving relative paths only
against the recorded working directory; display titles are never treated as
paths. An OpenCode session records only the folder it is in now, so a read
before a move resolves against the folder that move left, and against none
when the move does not name it. A row
whose image shows is never folded into a tool group, so the image stays in
view while its turn is open.

A user message's images show as a count, never as thumbnails. When the
program recorded the file each came from (Claude Code's
`[Image: source: …]` records, Codex's `local_images`) and there is one file
for every `[Image #N]` placeholder, each placeholder is a link that opens its
file in the same sheet, as an image path in a message does; a long press
lists them too. Nothing is read before the tap. A staged image's file lives
in the Host's temporary storage (ADR 0005), so an old message's image may be
gone, and the sheet says so. Other programs keep a sent path in the message's
text, where it opens as a link.

Reads use the existing read-only SFTP connection on demand and stop at
20 MiB. A thumbnail is read only while its row is on screen, one file at a
time per Agent, and a row that leaves the screen cancels its read; files over
8 MiB wait for a tap. Amended 2026-12-01: before each piece it reads, a
thumbnail waits while a Chat on screen reads its Host's transcripts, so a turn
of many images shows its text first. A tap on a thumbnail still loading opens
the sheet, whose read goes before every thumbnail of its Chat; the tapped
thumbnail, like one tapped to load or try again, then goes first without
waiting for the text. It decodes off the main actor to at most 1,024 pixels on
the long edge, the sheet to 4,096. Its height is fixed and only its width
follows the image, so an image arriving never changes a row's measured height.
Decoded thumbnails stay in memory only, in one cache bounded by pixel memory,
keyed by the file's size and modification time: a file written again at the
same path, as Agents do with screenshots, reads again. Every row naming that
path then shows its current file, not the one the Agent saw at the time.
Offline, a copy kept from this run still shows. Image bytes are not cached
with transcripts. Amended 2026-11-26: a file read whole, for a thumbnail or
the sheet, is kept in Files' cache ([ADR 0059](0059-files-reads-a-hosts-folders-and-changes-nothing.md)),
and the same version of it, by size and modification time, is read from
there the next time, after a relaunch too. Missing, changed, unsupported or disconnected files show a
short, retryable explanation in the thumbnail's place, and a thumbnail waiting
for the Host loads once it connects.

## Sending

Chat shares the terminal's Composer and its draft. Send is one `agent.prompt`
request, under rules that stand in for the screen the user cannot see:

- A draft the program would run rather than read is never sent: a leading
  `!`, control bytes, and Claude Code's and Grok Build's whole-message
  `exit`, `quit`, `:q`, `:q!`, `:wq` and `:wq!`. Oh My Pi also refuses its
  whole-message `exit`, `quit` and `q` in any case, a leading `$` or `$$`
  and whitespace (Python), a whole `.` or `c` (Continue), a leading `->` or
  `=>` (its queue shorthand), and 100 lines or more, which open its paste
  menu. For Grok Build, a `/btw` or `/goal` after the message's start is
  refused too: Grok Build would make the message a side question kept out
  of the conversation, or refuse it and leave it in its input box. OpenCode
  refuses Claude Code's words, which cover its own `exit`, `quit` and `:q`,
  and a draft that is only file paths, which OpenCode can take as
  attachments instead of text; a few words before the path send it as text.
  The refusal says to start with them: with words only after an absolute
  path, as Add Image and Add File leave one, the draft is refused as a
  command path (below).
- A leading `/` must name an entry of Chat's `/` menu: the Agent's skills from
  the existing Skills probe, and `/compact` while the Agent is idle. The menu
  offers no interactive or destructive program command. Every program shows
  `/name`; a Codex skill is sent as `$name`. For Pi and Oh My Pi the menu, and
  Chat's Skills list, hold only `/skill:` skills, sent as `/skill:name` (typed
  that way too); prompt templates stay out because one named like a built-in
  runs the built-in. A Claude Code skill whose `SKILL.md` frontmatter says
  `user-invocable: false` stays out too: Claude Code 2.1.302 answers
  "Unknown command" when it is typed. Codex's `allow_implicit_invocation` and
  Pi's `disable-model-invocation` limit only the model, so their skills stay.
  Grok Build runs its built-in command when a skill shares its name, so the
  menu leaves such skills out there, and a Grok Build `/compact` with a
  focus is refused.
  OpenCode's menu holds only `/compact`: its skills have no form a message
  can invoke, and its server and custom commands are not offered.
  A leading path is text, and any other leading `/word` is refused with a
  pointer to the menu or the terminal. OpenCode names a custom command by its
  file's path (`/git/commit`) and runs a message that starts with one, so
  there a leading `/word` with a slash in it is refused too.
  That refusal also offers Send Anyway, which sends the same draft once as
  typed, for a command the program runs without a picker, such as Claude
  Code's `/clear`, or `/restart` while an update is ready. Only the menu
  check is skipped: every other rule here, the screen read and the delivery
  check still apply, so a command that opens a menu holds the next send
  until the terminal closes it. The menu still offers no such command, so
  Chat keeps no list of built-ins that goes stale with each program.
- Invisible characters are removed and exactly one trailing space is appended,
  so a final `/name` or `@path` cannot leave a completion popup open when
  Enter arrives. Oh My Pi's and OpenCode's `/compact` are the exceptions:
  they go without the space, which Oh My Pi would complete to
  `/compact soft` instead of running it and OpenCode would send to the model
  as a message, and with a focus or instructions they are refused.
- Before sending, `agent.read` of the visible screen must show the program's
  input box empty, with nothing over the box that would take the keys.
  Anything else, an unreadable screen included, sends nothing and says why.
  Chat never clears the box. Amended 2026-11-29: except for the message
  Claude Code's Stop has just put back, and only while the box shows exactly
  that message (below).
- herdr does not report OpenCode's `/new` or `/clear`, so before an OpenCode
  send Chat also reads the Agent's record again and compares the terminal
  title with the conversation's title (ADR 0025). It sends nothing, and says
  why, when herdr now reports another conversation, which Chat then switches
  to, when Chat already shows that OpenCode is on its home screen, when the
  title names another conversation, or when the check itself fails. Right
  after `/new`, before Chat shows that, the screen read above finds the home
  screen and holds the send instead.
- Three seconds after the acknowledgement the screen is read again. Text left
  in the box marks the message Not delivered. Chat never resends.

A sent message shows at once as a local echo, matched conservatively against
the transcript.

While Agent Status is Working and the draft is blank, Send becomes Stop, in
system red. In Chat, Stop presses the program's Stop keys in one
`agent.send_keys` request, in line with the Agent page's keys: Esc, except in
Grok Build (below), or Esc twice for OpenCode, whose first Esc only arms its
interrupt. Before OpenCode's, Chat reads the screen and presses nothing unless
it shows the conversation's prompt with a turn running and no dialog, menu or
shell mode over it, where Esc would do something else; before Antigravity
CLI's, it presses nothing while bash mode holds a command. The terminal's
Composer sends one Esc on the Attach PTY (ADR 0013). Then Stop waits. The
acknowledgement means only that the keys reached the PTY, and an Esc that
lands after the turn ended can open the program's own history menus, so Stop
shows a spinner until Agent Status leaves Working. After three seconds it
works again and says the Agent still shows Working; background agents and
shells, which Esc does not end, can keep it there. Amended 2026-11-29: where
the Working comes only from Background Work Chat adds to an idle or done
report (Claude Code and Antigravity CLI), the button stays Send and Stop's
wait ends, because Esc has no turn to stop. Antigravity CLI's
background commands are the exception: Chat's Stop ends the stopped turn's
own after its Esc (Antigravity CLI above), and says which still run when it
could not, a notice that stays after the status leaves Working, until the
next tap or turn. OpenCode's interrupt
resumes with a message that waited during the turn: OpenCode records the
stopped turn as interrupted and starts that message within milliseconds, and
herdr 0.9.5 reports idle for about 105 ms before Working again. That idle
ends Stop's wait, so Stop is ready again at once, and a second tap stops the
resumed run. OpenCode's notice, which mentions such a message, remains for a
stop that does not take effect. A failed request may still have pressed the
keys, so Stop then says so and works
again at once. The wait belongs to the Agent's Composer, not to a surface:
switching between Chat and the terminal, or a rebuilt detail, keeps it. With
text in the draft the button stays Send, so a prompt still queues behind the
running turn (Pi and Codex 0.162.1 steer the turn with it), and ⌘↩ only
ever sends. Oh My Pi and
OpenCode are the exceptions. A steer in Oh My Pi can
move a running command to the background, and herdr writes Enter 300 ms
after the paste whatever OpenCode shows by then, so a
permission or question it raises in between would take it as its answer
(ADR 0025). While Oh My Pi's status band or
OpenCode's footer shows a turn
running, Chat holds the message and says to send once it is idle or steer
from the terminal. A reported Working holds it the same way before Chat
reads the screen: on a herdr-core Host the session check and screen read
wait for an exec and an attach's first paint, and the message otherwise
showed as Sending before the screen's hold took it back. Esc in
Pi, Oh My Pi or Antigravity CLI puts a steer or queued message the turn has not taken back into the input box,
and Esc in Codex 0.162.1 does the same with a follow-up queued with Tab, so
a draft found there says Stop may have left it. Amended 2026-11-29: Claude
Code 2.1.332's Esc before the turn's first output withdraws the prompt
instead: it goes back into the input box, and the transcript keeps its
record, unanswered and later off the chain. After Chat's Stop on Claude
Code, while the latest Chat message is still in flight, Chat reads the
screen for up to two seconds. Only if the box shows that message, compared
without whitespace or as the paste placeholder with its line count, does
Chat press Esc, and only if the screen then shows the box still holding it
with `esc again to clear` does it press Esc again, which empties the box in
one go. Each Esc is pressed only over that screen, so none lands on an empty
box, where two would open Rewind; Ctrl+U clears one line and Ctrl+C arms
quit. Once the box reads empty, the message returns to the draft with its
images, and its record and turn leave Chat's transcript. Anything else,
including a box that does not empty, leaves the box and the message alone,
and the hold that box causes says Stop may have put a message back. A send that empties the draft keeps Stop
back for a second, so the second tap of a double tap cannot interrupt the turn
the prompt was meant to queue behind. Stop is not offered while Blocked, where
Esc answers the dialog and, on Claude Code's folder trust dialog, exits the
program.

Grok Build cancels a turn only with Ctrl+C; Esc there shows a toast. Ctrl+C
also clears a draft, cancels a permission, skips a question, and on an idle,
empty input box arms quit, which a second press within a second carries out.
So Chat's Stop reads Grok Build's screen first, inside the same key queue
after any key pressed before it, and presses Ctrl+C only when herdr reports
Working and the screen shows the turn's spinner row or its `Ctrl+c:cancel`
hint, with the input box empty and focused and no card, menu, pending cancel
or pending second press; otherwise it presses nothing and says why. Two of
its presses are at least 1.5 seconds apart, even across status changes, so
they never fall in one quit window. Ctrl+C with messages queued starts the
next one, so Stop may then say the Agent still shows Working. The terminal's
Composer keeps Send for Grok Build, since Esc wouldn't stop it.

With the keyboard down, Chat folds the Composer: the actions row goes, and Add
and Send or Stop sit beside a one-line input, a longer draft truncated after
its first line. Failure, refusal and Stop notices stay below it, and so does
the line saying Send waits for a dropped image. A tap into the input, or the
switcher row's keyboard button, opens it in full, with the caret where the
draft was left; it stays open while the tools dock is up. The status row and
the Agent switcher row stay in both.

## Blocked cards

While Agent Status is Blocked, Chat answers the dialog on the Agent's screen
with a native card in the Composer's place instead of sending the user to the
terminal. The Composer gives way as herdr reports Blocked, since a Blocked
Agent takes no message, and a progress indicator holds its place until the
first read decides the card. The screen decides what a card offers. Chat
reads the visible screen through `agent.read` with its ANSI colors, which
also tell a narrow pane's leftover text apart, and joins it with the main
conversation's pending request in the transcript; a subagent's dialog is
read from the screen alone.
Labels are the program's own text. herdr reports Claude Code idle on some of
its question pages, the review page of a question form and a question with
previews, so while the transcript holds an open AskUserQuestion call, an idle
Claude Code's screen is read for a card as a Blocked one is, though a screen
with no dialog then shows no card rather than the unreadable one. Claude
Code 2.1.330 writes a call to the transcript only once it is answered, so no
open call says to read there, and herdr 0.9.5 reports its question with
previews idle once the footer wraps, as on a phone's grid. An idle Claude
Code is therefore also read once as herdr moves it to idle, or as Chat comes
to show it idle, and on while a read names a dialog. A dialog's card stays
through the change to idle for that read, so a pane made narrower keeps it;
a screen Heeler cannot name shows no card while idle.

Claude Code draws a single-select question whose options carry previews in a
layout of its own: the options keep to the left of a box that holds the
focused one's preview, the question's notes field sits under the box, and
`Chat about this` has no number. A digit there only moves the focus, Enter
answers with the focused option and the notes, and `n` opens the notes
field, which then takes every key but Enter and Esc. The card lists the
answers as a choice of one that follows the terminal's focus. Choosing an
answer gives none, as in the terminal: it sends that option's digit with a
focus check (arrow keys from `Chat about this`, where digits do nothing),
the box draws that option's preview, and the card shows it under the answers
as the box has it, in lines that scroll sideways rather than wrap. The box
wraps a preview at its own width and cuts a long one to fit the screen
(`✂ N lines hidden`), which no key shows, so the card quotes what the box
says it left out. Where the transcript has the open call, as before Claude
Code 2.1.330, the preview comes from the call instead, whole and as written,
with each option's description, which that layout leaves out. Submit presses
Enter after the same focus check, or with notes `n`, a check that the field
opened, the pasted text, a check that the field shows it, and Enter. Notes
the terminal already holds go with the answer, so the card shows them in
place of its own field and adds none. While the terminal's notes field is
open the card answers only the option it is on, closing a blank field with
Enter first, moves no focus, and Stop presses Esc twice, the first to close
the field. A form's page with previews is such a card of its own, whose
button reads Next; in the question form Chat builds from an open call, that
page shows the chosen option's preview and waits for Next rather than
turning on a choice, and its notes stay in the terminal. A read that finds
the notes hint but not this layout keeps the generic card with its key pad
and no option buttons, since a button's digit would not answer.

An answer compares a fingerprint of the dialog first and sends nothing if it
changed, waits until the dialog has shown for 150 ms, presses keys through
`agent.send_keys`, and types text answers (feedback, a plan note, a custom
answer) through `pane.send_input`. The answer is confirmed when the dialog on
screen changes, when Claude Code's transcript shows the matching tool result,
or when Codex, Oh My Pi, Grok Build or OpenCode leaves Blocked. Staying
Blocked proves nothing, because herdr stays Blocked while the next queued
approval takes the screen.
Three seconds without effect shows a hint, and nothing is resent: the card's
answers stay disabled while the same dialog shows and no call that waited
has resolved, so a second tap cannot send the key again, and Stop and the
terminal stay available (the open card shows Stop then, even beside a
decline option). Grok Build draws identical cards for parallel subagents
with one description, with herdr Blocked between them, so there only a call
the card could be answering that waited when the keys went out brings the
answers back, once it starts or resolves, and it also drops the hint: Grok
Build writes a call's start only once it runs, while the other programs read
an open call as waiting or running from herdr's status alone. A command,
file or question card could be answering the calls it matches, and a
subagent's card the spawns its `Allow <description>?` names, whole or cut
at the card's edge; a card that matches none, any call that waited. Another
call starting or resolving, such as the previous card's call read late or a
call that needs no approval, which also reads as waiting while herdr reports
Blocked, shows nothing about the answer. Codex
0.160.1 holds an answer to its asynchronous question until its next tool call,
so the card confirms it by Codex's queued-messages notice and shows it as
Queued. Codex 0.162.1 delivers the answer at once (a waiting `write_stdin`
returns early) and draws no notice, so the question leaving the screen
confirms the answer too, and it still joins the history as Queued. Chat
never works around herdr's
`agent_blocked` while such a question waits. Oh My
Pi's tool approval binds no digits and ignores its approve key for 500 ms
after it draws, a span that starts before Chat first sees it: Approve presses
ctrl+q once the panel has shown for 650 ms, and Deny presses Esc, after which
Oh My Pi goes on with the turn. ctrl+enter is never sent, since without kitty
keys it reads as Enter. Oh My Pi 18.12 also lists Approve, `Approve <tool> for
this session` and Deny under the details. When the panel lists the session
row, the card offers it as a third button with a caption saying Oh My Pi won't
ask again for that tool in the session. The row has no key of its own, so the
card reads the list's pointer, moves one arrow key per row with a focus check
after each, as on a question, and presses Enter, which shares the 500 ms arm;
a pointer it can't read, or one that doesn't move, stops it before Enter.
While Oh My Pi's prompt holds a draft the pointer marks Deny and the arrow keys
edit the draft, so the session button sends nothing and says to clear it;
Approve and Deny keep their keys. Oh My Pi's single-select question ignores
digits, so its card moves one arrow key per row, checks the focus after each,
and presses
Enter. Several questions are answered page by page, each page its own card,
then the review page's Submit; an answer is confirmed by the `ask` result or
by the next page. While Oh My Pi's prompt holds a draft, keys would go into
it, so the card answers nothing but Stop and says to queue or clear the draft
in the terminal. Stop on an Oh My Pi question presses Esc, which cancels the
question and ends the turn, and the card says so. Grok Build's permission
card, its single question, `/fork`'s worktree question and the stop panel
Ctrl+C opens while subagents run get cards. Each answer presses its row's
own key, a digit or a question's letter, which selects and submits at once;
Esc, Ctrl+C and letters on a permission card, which open the reject row's
feedback field, are never pressed. The permission card offers Yes, proceed
(Yes on an edit), `Always allow: <command>` and Yes, allow all edits during
this session, each persistent row with a caption saying what Grok Build
keeps, and Deny, which presses the reject row and ends the turn; the
always-approve mode and Never allow rows stay in the terminal. So does a
lasting rule Grok Build cut to fit with `…`, as at 40 columns, since the cut
hides how far it reaches; the card then says to widen the terminal to see
it. Grok Build asks the same way before a subagent starts, under the card's
own question, `Allow <description>?`, and there Yes, send once approves that
subagent alone. The Agent wrote that question, so the card's title shows
all of the question Grok Build drew, with no line limit, and the card does
not repeat it, also where Grok Build cut it with `…`. The stop panel offers
Stop running and Continue to run,
which ends the turn while the subagents go on; Always stop and Always
continue write the config and stay out. The worktree question `/fork` asks
gets its own card: Yes and No, each of which forks; Always worktree and
Never worktree, which save the choice, stay in the terminal. The card says
that Chat stays with this conversation and holds messages until `/resume`
switches back to it, since herdr keeps the parent session. A card too
narrow to show No, as at 40 columns, stays generic with its key pad, and
says that every answer forks and that the rows out of view save a lasting
choice. Neither the questions nor the stop panel offers Stop, since Esc
there only moves Grok Build's focus or keeps the turn running. After Esc,
Grok Build's focus rests in its scrollback, where keys miss the card, so the
card then answers nothing and says to answer in the terminal. Grok Build's
other cards, such as the rewind confirmation, get the generic card without
numbered answers. Multi-select questions, option notes and typed answers
stay in the terminal. A dialog the parsers do not know gets a generic card
with the Agent controls. Answers the transcript does not record join the
history as Allowed, Declined, Stopped and Answered rows.

OpenCode draws a permission or question in its input box's place. A
permission's options sit in a row: Allow once has focus and takes Enter,
Always allow, when offered, is one checked Right step and Enter, and Reject
presses Esc. Always allow saves a project rule that can reach past the
request (every read, or every command starting with the same words), and
the card says so. A shell command's permission has no action row and a
subagent's names only the agent, so the fingerprint also covers the lines
about the request (`$ git status`). While Always allow has focus OpenCode
shows the rule in their place, so a card answers only a screen showing the
lines it shows, and the checks between and after its keys accept either
set. OpenCode draws its subagents' requests there too, and Esc on one
of them asks what to do differently instead of rejecting, so the card
rejects only a request it matches to a pending call of the conversation it
follows and otherwise says to reject in the terminal, where that feedback
page stays. A single question's digit picks its answer and submits it, and
Dismiss presses Esc for a matched call. The card names Esc there as
OpenCode's footer does (`esc dismiss`), open or folded, though dismissing
also ends OpenCode's turn, as it does in the terminal. Several questions,
multi-select questions and typed answers stay in the terminal. herdr also reports
OpenCode Blocked with no dialog on screen, as for a failed turn, and there
the generic card's keys would act on OpenCode's prompt: Up recalls the last
prompt for Enter to send again, Down opens the subagent panel, and Enter on
an empty box sends a queued prompt. OpenCode's card for a screen with no
dialog therefore shows no keys. It says why OpenCode is Blocked, the subagent
panel covering the request, the turn's error, or a likely failed model
request, and points to the terminal.

Antigravity CLI draws each dialog in its input box's place: a command's, a
file edit's or a file creation's permission, single and multi-select
questions, and the trust prompt at start. herdr 0.9.5 reports the command
dialog and the questions Blocked, but the file dialogs, a command's Amend
field, the `Write-in...` answer field and a multi-select page whose cut hint
row lost `esc Skip` done or idle, and the trust prompt idle once its
question wraps at 40 columns. agy writes a call that asks the user as its
dialog opens and its result only once answered. So, as Claude Code's open
AskUserQuestion call does, an open call of a tool agy asks about
(`run_command`, `ask_question`, and the edit and write tools) in the open
turn stands in for Blocked: an idle agy's screen is read for a card then.
The reducer offers every open call to the card whatever herdr reports,
since an idle command row reads as without a result while its Amend field
shows; a command sent to the background has its result and keeps no card.
The transcript shows such a call only a poll after herdr's idle, so an agy
that herdr has just moved from Working to idle is read once too, and a read
that names no dialog ends it. An idle agy that has reported no session is
read for the trust prompt alone, as Codex is, and so is one herdr reports
no status for yet: herdr 0.9.5 keeps a new agy without one for about 3 s
past its drawn prompt. That agy is read at once, with the progress indicator
in the Composer's place until the read decides; a read that finds no
prompt, fails or runs past 5 s gives the Composer back. That includes a
read made before agy has drawn its prompt, as a Chat New Agent opens at
once can make: the Composer then shows until the next read, a second after
that one ends, finds the prompt, or herdr reports Blocked. On Herdr TUI,
where a read takes 0.8 to 1.65 s, that is about 1.8 to 2.7 s. The card matches a
command or a file by the whole command or path the screen shows, or by its
start where the screen cut it
(a command then ends in `…`, a path reaches the screen's edge), and a
question by its text. It shows the command, the path and the changed lines
as the screen draws them, and takes from the call only what the screen cut:
the command or path, and for a changed line cut at the edge the call's
change, a line diff of its target and replacement that can draw
differently (agy draws the whole target removed and the whole replacement
added). agy can draw the next dialog, such as a second edit of the same
file, before Chat reads the first call's result, wherever the first was
answered. So until the transcript resolves it, a call a confirmed answer
went to matches no later card, and a call whose dialog a card showed
matches only a read of that dialog, so one answered in the terminal or
another client doesn't take the next card either. A read that fails, or
shows no dialog or one Heeler can't read, changes nothing, and the dialog
read again at another width, its path or a changed line cut at the new
edge, keeps its call. After an answer outside the card, a next dialog just
like the answered one still goes to the first call, since the screen can't
tell them apart. Whether agy shortens a tall diff is not captured. A
permission's option presses its digit, which picks and confirms at once; the two `always
allow` rows carry captions saying whether the rule lasts for the
conversation or is saved in agy's settings, and No ends the turn, so the card then focuses the Composer. A note with
the command's Yes or No moves to that row, opens Amend with Tab, pastes the
note and presses Enter, checking the screen after each step. Stop on a
permission presses Esc, which stops the whole turn and joins the history
as Stopped, since agy records nothing. A single answer presses its digit,
a multi-select set toggles each answer whose check must change and then
presses Enter, and a written answer opens `Write-in...` by its digit and
pastes into the field. On a multi-select question the field keeps the
checks and its Enter submits them with the text, so the card and a form's
multi-select page take a written answer beside the checks; several
questions fill in on one card, page by page, and the last page's key
submits them all. Skip presses Esc, which agy
records as `User Skipped`, never while the answer field is open, where Esc
goes back. Esc skips the question on screen, which stays the first while
the card turns its pages, so a form's Skip marks the page the card shows and
presses Esc when that page's turn comes. While a field is open no digit is pressed, since it would be
typed there. The trust prompt is answered with arrows, each checked, then
Enter, and offers no Stop. Every answer is confirmed only by the dialog
leaving the screen, since herdr reports the fields idle and no record shows
an approval; an answer that showed no effect waits for its call's result.

## Background Work

Claude Code's terminal lists background agents, Workflows and shells under
its input box while they run, and Antigravity CLI runs Subagents, Workflows and
non-daemon background commands past the end of a turn while its prompt sits
Idle. Chat lists that Background Work over the Composer: for Claude Code, a
Subagent the Agent tool started in the background and a Workflow, from their
launch results in the transcript and the `<task-notification>`, `TaskStop`,
`agents_killed`, `turn_duration` pending counts, or Workflow `<runId>.json`
state file that reports each one's end; a teammate, which an Agent call with
a name spawns (`teammate_spawned`), from the messages it and the lead
exchange; and a background command: a Bash or
PowerShell call whose result names a `backgroundTaskId` (asked to run there,
timed out, or moved there while it ran) and a Monitor, ended by its
`<task-notification>`, a `TaskStop`, or for a Monitor the closing event the
program writes in place of an end (`[Monitor expired after …]`, or any event
at its deadline). Claude Code records no flag that tells a server meant to
outlive the turn from a command that will end, so every background command
is listed, and `agents_killed` and the `turn_duration` counts, which speak of
agents and Workflows, end none; for Antigravity CLI, an `invoke_subagent` Subagent (ended by
the Subagent's `[Message]` reply, a `system` error message, `manage_subagents`
kill or a server-restart notice, and resumed when `send_message` revives it)
and a non-daemon `run_command` or `run_workflow` background task (ended by its
`Task id` notification, `manage_task` kill or a server-restart notice;
`schedule` waits and `IsDaemon` servers stay out). A row shows the work's
name, its Subagent type, `"Command"` or the phase its Workflow is in, how long
it has run, and for a Claude Code Workflow the agents done of those started.
Agent counts come from the Workflow's journal while it runs, read beside the
transcript a few journals per poll, and from its notification once it ends. A
Claude Code Subagent writes nothing Chat follows beyond status checks recorded
in the transcript, so it shows its time until it ends. A Claude Code
background command writes its output to a file the launch result names
(`<tasks>/<task id>.output`), which Chat stats, never reads, at most once
every 30 seconds while the command runs, so one that still writes after hours
keeps reading as running; a Monitor's events in the transcript are the same
sign. Neither says a command ended, which only the transcript does. A teammate
writes no task notification and no end: it waits on its mailbox once a turn
of its own ends, and the lead's next message starts another, so its row
follows its runs. Its `<teammate-message>` `idle_notification` ends a run
(done, or failed or stopped by its `idleReason`), as do `shutdown_approved`,
`teammate_terminated` and `agents_killed`; a text `SendMessage` to its name,
or to `*`, starts the next one, and the row's clock counts from that message.
A teammate reads its mailbox only between turns, so a message sent while it
runs starts the next turn once that one ends, and that turn counts from the
end. An idle notification carries the time the teammate went idle, and Claude
Code records it only once the lead's own turn ends, often after the lead has
sent the next message, so a teammate's records are followed in the order they
happened rather than the order they were written. While any teammate lives,
Claude Code holds the lead's `turn_duration` until none runs, so no pending
count speaks of teammates. Chat also follows each teammate in its own
transcript, `subagents/agent-<agentId>.jsonl` beside the session's, whose
`.meta.json` says it is one (`taskKind` `in_process_teammate`) and gives its
task: it lists that folder once a minute, reads a new meta once, and stats a
few transcripts a read, a running teammate's every 10 seconds and an idle
one's every 30, reading the last 64 KiB of one that grew. A turn there opens
with a prompt, its first or one from its mailbox, and ends with an answer
that calls no tool, failed by an API error, or stopped by an interrupt or by
its approval of a shutdown request, after which it exits. So a row ends when
the teammate's turn does rather than when the lead's turn ends, and runs
again when another teammate's message, which the lead never records, starts
one. A teammate the Host shows running whose launch is above the window
joins the list without it, if its transcript changed in the last 30 minutes:
one whose Claude Code stopped mid-turn leaves a turn there that never ends.
Such a row is not saved; each open looks for it on the Host again. For
Antigravity CLI,
Chat also stats `tasks/task-<N>.log`, follows each Subagent's own
`transcript_full.jsonl` (settling a Subagent whose parent turn was interrupted
once its own turn has stayed idle for five seconds), and reads `AgyScreen` to
keep multi-hour live tasks ticking and retire killed or exited work without
waiting for the next prompt.

Running work comes first. Unfinished rows that are paused or quiet (`Not
updating` or `No updates since …`) sit in a separate `Not updating` section of
the sheet rather than under `Running`. Finished work stays in the list, with its
time and the counts its notification reported, until the user's next prompt,
while the strip over the Composer hides once both the foreground turn and all
Background Work have ended. The strip
shows three rows and "+N more". Two rows or more stand under a line that counts
them by state ("2 running · 1 failed · 1 done") and folds them into itself: the
user's choice, kept for every Agent's Chat, and a failure only turns its count
red rather than unfolding them. Whatever that choice, the strip condenses to
that one line while the Composer is open or a Blocked card stands in its place,
where the line opens the sheet, so the conversation keeps its room.
Every row opens a sheet listing all of it as structured activity cards in
`AgentStatusPalette` colors (leading with the human summary alongside status
and kind badges, placing commands in a recessed two-line terminal box that
expands on tap, and opening a Workflow to its agents by the labels its program
gave them). Nothing here stops work: the
terminal's own commands do that, and a stop the user cannot see confirmed
would claim more than Chat knows.

A row claims only what a read shows. With the Host away or the read failing,
running Background Work rows stop their clocks and say they are not updating.
Running work
with no sign of it for longer than such work runs, two hours since a
Workflow started or its journal last changed, or three hours since a Subagent
started or a background command started or last wrote, or 30 minutes since
a teammate's own transcript last changed, says when it was last seen instead
of running, and no longer holds the faster reads. Times use the Host's clock, so a Host running ahead of the
phone reads zero.

The list is rebuilt from the loaded lines on every read, but a launch can sit
far above the tail window a later open reads. The saved conversation keeps
the list it last showed, and every teammate, which a message can run again
after its row has left the list, and when its entries join the live window, work
launched above the window comes back with it: a notification or stop among
the loaded lines ends it, a teammate follows the messages among them, and
otherwise it still runs. Nothing saved shows
before a live read, and a saved launch never joins a window it does not
continue, since its end could sit in the gap.

## Turns and tool groups

A long turn of tool calls is hard to read back, so Chat folds what a finished
turn did behind one row and keeps its answer in view. A turn runs from the prompt, command or
notification that opened it to the next one, as the program records it:
Claude Code from its user records, or a local command or visible message
between turns, to its `turn_duration` or interrupt marker, Codex from its
turn events. A Claude Code turn whose last reply is an API error failed.
The newest turn runs while a live read backs it, herdr reports the Agent
Working, Blocked or unknown, and no record has closed it; every other turn is
finished. A message
sent from Chat opens no turn of its own, since the program may hold it until
the running turn ends, and shows after every turn. When the loaded lines
start inside a turn, the saved record of that turn takes the end they give
it. A running turn shows "Working for 1:05" under its prompt, counted
from its first record on the Host's clock.

Timeline rows read as last seen while nothing live backs them: with the Host
away or the conversation read from the cache, the newest turn stops running
(it stays open, without a clock, while listed Background Work runs), and a
running tool, Agent or Workflow row says Running when last seen instead of
spinning. A failed read alone keeps them live.

A finished turn keeps its prompt, the rows it pins and its final answer, the
model's text at its end. Everything between folds behind one "Worked for 35s"
row above the answer, wall time from the record that opened the turn to the
one that closed it (Claude Code's `turn_duration` or interrupt marker,
Codex's turn-complete event), or "Details" when the records give none. Pinned rows stay above that row: plans,
questions, messages sent while working, compaction separators, task notifications,
interruptions, stops, errors, calls waiting on the user, and Subagent
launches. A turn with nothing before its answer, with no answer, or that was
interrupted or failed does not fold, and neither does the newest one while
Background Work runs. A Codex call recorded after its turn completed, a
command left running as a background terminal, folds with the steps above
the answer rather than unfolding the turn. Opening a fold opens none of the rows or groups inside
it; the model's text there reads in the secondary color. Fold Finished
Turns in Settings turns folding off.

Rows above the first loaded turn belong to a turn whose start is further up,
and show as they load while earlier history still loads by itself. Once it
waits for Load Earlier Messages, which only Grok Build's does (see Reading and
caching), they read as a finished turn as far as they are loaded: the end the
loaded lines record closes it, and its header shows the time that end gives
(`elapsed_ms`), or "Details" without one.

Two or more consecutive tool calls show as one group row: the first call's
symbol, what the calls did ("Ran 2 commands, Edited 2 files", files counted
once per path, a write over an existing file as an edit, a write that records
no diff as written, a path changed more than once under its first change while
reads count apart), their lines changed, and a spinner or a count of failures.
Reasoning between calls joins the group; reasoning with no text shows
nowhere. Subagent launches, questions, calls waiting on the user, Codex's
user shell commands and calls whose image the row shows are never grouped.
While a turn runs, its last group
keeps its newest call as its own row below the group, so its status and
output stay in reach, and settles into one row, under a new identity and
closed, once anything else follows. A call waiting on the user after the
group keeps it live, with every call inside, so the group keeps its identity
through the dialog.

Codex collaboration events with the same full Subagent path share one pinned card within a turn, stopping at a user message or divider. The card keeps its first row identity, shows a Lucide Bot icon beside its title and identifies the Subagent to VoiceOver, and opens to the full path and recorded history. Consecutive repeated events show a count. The latest event describes recorded activity, not live worker status: a message exchange is never shown as completed work. Missing identities stay separate, and copying a card includes its path and history.

Folding is a projection of the built rows, made on the main actor each time
rows or an open header change, so a header opens or closes in the same
main-thread turn as the tap. The header keeps its top edge, even while the
list follows its end; a row folded away under the reader puts its header
where the row was. Nothing about what is open is saved, and folded rows keep
their measured heights and what they have open.

A floating Collapse Steps control is available when the reading viewport
intersects a turn with open reasoning, tools, file diffs or group headers.
It closes that turn's disclosures together, including remembered child
disclosures, and leaves other turns alone. A finished turn folds behind its
header; a running or interrupted turn keeps its narration and compact rows.
The collapsed header replaces the reader's position where content permits;
near the end, the offset clamps to the natural content boundary so no artificial
blank space follows the last row. Jump to Latest resumes following. This action changes
only presentation; it never stops the Agent.

While the control shows, the list reserves its height as bottom inset. A list
that rests with its end under the control, or past the bottom edge by no more
than that reserve (a short last turn just opened), moves to its end so the
newest rows sit above the control and take taps. Further from the end the
reader is scrolling a long turn, and the reserve lets its last row scroll
clear.

Markdown tables retain their original source for selection and use Foundation's
parsed row and column coordinates for display, including empty cells and column
alignment. Inline formatting and the existing link policy apply inside cells.
Columns share widths across rows and cells wrap; only a table wider than the
available space scrolls horizontally within the message.

## Staging and the tools dock

Image and file staging moves from the Attach to the Agent's
`AgentComposerSession`, which the Console keeps per Agent above the detail, so
Chat and the terminal share an upload as they share the draft. This updates
ADR 0006's owner. An upload now survives pushing Changes, opening a Shell
Terminal in the detail, terminal eviction and reconnect. The last detail
leaving the Agent cancels it, and suspension ends it interrupted, with Retry.

Chat's tools dock keeps the Skills and Snippets panes, which insert into the
draft. Its Agent page presses Esc, Tab, Backspace, the arrows and Enter in the
program through `agent.send_keys`, one request at a time in the order pressed.
It has no Appearance tab and no Terminal keyboard, and a Blocked card taking
the Composer's place puts it away.

## Rationale

The transcript is the program's own record of the conversation, with structure
no screen has: message boundaries, tool calls and their results, reasoning,
subagents. It is already on the Host and readable over the connection Heeler
holds. Each alternative adds to the Host: an Agent SDK or app server runs a
second process the user did not start, and herdr serves no transcripts, so
serving them would take a change to herdr, which is not this project's, or a
plugin on every Host. Rebuilding a conversation from screen reads is what
ADR 0013 replaced with the live terminal.

Off the PTY, Chat cannot type into the TUI by accident or resize the pane under
the terminal's other clients, and its requests are the ones the terminal's
Composer already makes. A user at the terminal sees the input box and the
dialog before acting; Chat does not. It therefore reads the screen before and
after sending, refuses what it cannot check, and never resends, because a
duplicate prompt or answer does more harm than a missing one.

Staging moved because the Attach was the wrong owner. SwiftUI builds a detail
value, with a placeholder Attach, on every evaluation, and the placeholder
rebound the Composer to its own staging: a drop after a re-render, after
returning to a retained terminal, or on a first appear never started. Chat has
no Attach at all.

## Consequences

- The adapters read formats their programs do not document, and both change
  often. Unknown records are skipped, so a format change hides content until
  an adapter learns it rather than breaking Chat. The research notes record
  what each version wrote.
- Claude Code and Codex transcripts are looked for only in `~/.claude` and
  `~/.codex`. herdr learns the session from integration hooks in the
  program's config directory, so an Agent run with
  `CLAUDE_CONFIG_DIR` or `CODEX_HOME` elsewhere reports none without them
  there, and Chat shows Waiting for Conversation; with them installed there,
  Chat shows Conversation Not Found.
  Compressed (`.zst`) and pre-envelope Codex rollouts are not read.
  Grok Build sessions are looked for only under `~/.grok/sessions`: a
  custom `GROK_HOME` lives in the Agent's environment, which herdr does not
  report, so a session there is not found.
- Claude Code writes no transcript before the first message. Chat tells a
  new session by its `session-env` directory under `~/.claude`, so a Claude
  Code that makes none shows Conversation Not Found until then; one run with
  `CLAUDE_CONFIG_DIR` elsewhere is not found at all, as above. A Claude Code
  that saves no transcript, such as with `CLAUDE_CODE_SKIP_PROMPT_HISTORY`,
  shows No Messages Yet until a message sent from Chat goes unrecorded.
  Codex reports no session to herdr
  until after its first prompt, also after a resume, by id or by name, or a
  restart in its pane. The Composer works in all these states.
- Following makes SFTP requests on the Host's connection at every poll, or,
  for OpenCode, one exec per poll (ADR 0025). While
  a Workflow is listed, each poll also looks at up to two journals: a stat
  each, and for one that grew, reads of what it added, up to 128 KiB.
- So that cached conversations open at once, after each connect the Console
  reads every listed Agent's transcript once, with its Chat hidden, and again
  when the Agent's status changes; OpenCode's, which would cost an exec each
  time, is read only by an open Chat. A missing one is looked for a few times,
  then not again until the Agent's status or session changes or the Host
  reconnects; an open Chat keeps looking on its own.
- Stop interrupts the running turn, unlike the Blocked card's Stop, which
  answers a dialog and leaves a Stopped row. Codex 0.162.1 records a Chat
  send during a turn at once, as a steer, so Esc only aborts the turn and the
  steer goes unanswered; a follow-up queued with Tab in the terminal goes
  back into the composer, where Chat's next send holds on it.
- Chat never resizes the pane, and herdr keeps the last attached client's
  size, so cards are parsed at the phone's last grid, usually 40 to
  64 columns, where Claude Code leaves stale text.
- Folding trusts the programs' turn records. A turn no record closes, such as
  one Claude Code wrote no `turn_duration` for, finishes only when herdr
  reports the Agent idle or nothing live backs it, and Chat takes no turn times from Codex's legacy
  rollouts, whose turns fold under "Details". Claude Code's own `durationMs` can be far
  shorter than a turn's wall time, so "Worked for" can read longer than the
  program's figure.
- In Grok Build, earlier history loads by itself at most 4 MiB a request.
  Inside a longer turn, or at a line longer than 2 MiB, it waits for Load
  Earlier Messages, and the loaded part of that turn folds under the time its
  end record gives, or "Details" without one. The other programs' lists keep
  loading by themselves as Load Earlier Messages does.
- Antigravity CLI reports no session to herdr until its first prompt, also
  after a resume, and keeps the earlier one after `/clear` until the next
  prompt. Its earlier history loads by itself at most 4 MiB a request, as
  Grok Build's does, and its turns show no time worked, since no record
  says when one ended.
- Conversation text now rests on the device, in the protected cache that
  [PRIVACY.md](../../PRIVACY.md) describes.
- Not in this version:
  - Chat on native Windows Hosts, and keyboard operation of cards and menus.
  - Oh My Pi's multi-select questions, option notes and typed answers, a
    one-form answer to several questions, and steering a running Oh My Pi
    turn from Chat. Pi's extension dialogs, and Oh My Pi skills in a
    project's ancestor directories.
  - Grok Build's Background Work, a Stop on the terminal's Composer for
    Grok Build, its questions beyond one single-choice question (several
    questions, multi-select, a typed answer) and skipping one, Keep Running
    on its subagent stop panel, and its minimal mode, where Chat holds every
    message and Stop presses nothing. Skills named like a Grok Build
    built-in command, which Grok Build offers only as `/local:<name>` or
    `/user:<name>`.
  - For OpenCode: its skills and server and custom commands in the `/` menu;
    paths and images sent as attachments; steering a running turn from Chat,
    or starting a conversation from OpenCode's home screen; several
    questions, multi-select questions and typed answers, and a rejection
    with feedback; subagent progress and Background Work; a terminal
    Composer Stop that presses the second Esc; and, as ADR 0025 records,
    stores other than the default one and tool output OpenCode moved to a
    file of its own.
  - For Antigravity CLI: browsing its subagents' own conversations; its
    working directory, so the absolute paths it records are shown as they are; its plan artifacts, shown as a file write;
    `/rewind`; the dialogs no capture shows that the card refuses (Tab on
    an `always allow` row, Esc on the trust prompt), which stay in the
    terminal;
    `multi_replace_file_content`'s edit, which no capture shows either and
    the card answers as any edit, on the inference that it asks in the same
    `Pending edit` dialog; and
    Chat on Windows herdr-core Hosts. Linux and macOS ones offer it, binding
    its conversation from its presence lock, or waiting for its first
    message (ADR 0034).
  - The segment before a Codex undo. After one, Chat shows only the turns
    written since; the reducer accepts the earlier segment, but nothing loads
    it yet.
  - Claude Code's session registry (`~/.claude/sessions/<pid>.json`) as a
    second Blocked signal. Cards follow herdr's Blocked, and an open
    AskUserQuestion call or a read as Claude Code turns idle for the
    question pages herdr reports idle. Its `status` also reads `shell`
    while the session sits idle with a background command still running,
    and `idle` once none is, which would confirm or retire a listed
    command; a Herdr TUI Host names no pid to read the file by, and the
    folder is never listed.
  - Skill sources the Skills probe misses: Claude Code's `.claude/commands`,
    Codex's built-in, `/etc/codex/skills`, plugin and nested `.agents/skills`
    skills. Claude Code's built-in skills are compiled into the program and
    not on disk.
  - Chat's send rules and `/` menu on the terminal's Composer, which still
    sends text as typed while the user watches the terminal.
  - Search, export, a usage meter, a command palette, a model picker, and
    editing, resending, rewinding or forking a conversation.
  - Codex's file changes beyond their counts, and a summary of the files a
    turn changed.
  - Background Work launched above the tail window of a conversation this
    device never read that far, until the user loads earlier messages past
    the launch, except a teammate the Host shows running.
  - Background Work for Codex; stopping Background Work from Chat; a running
    Subagent's or teammate's progress; and a Claude Code Subagent resumed
    through SendMessage, which stays listed as finished while it runs again
    and takes its next end's counts when that arrives.
  - A Claude Code background command whose end the transcript never
    records, which stays listed as not updating; the commands a Subagent
    put in the background, which its own file shows as finished calls; and
    a persistent Monitor's end other than by its notification or a
    `TaskStop`.
