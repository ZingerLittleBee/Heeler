---
status: proposed
---

# Rex Chat reads and types on the control connection

A Rex terminal running Claude Code or Codex is an Agent (ADR 0054), and Chat
can already bind it to its conversation from what the Host's own SSH
connection reads (`RexHostReads`, `HerdrCoreSessionBinder`). Chat's Send, Stop
and Blocked Card answers, and Composer Send, still need to read the Agent's
screen and reach its program. herdr-core Hosts type through the open Attach
(ADR 0035) and tmux Hosts through an Attach of Chat's own (ADR 0045). On Rex
an open terminal is a `session.attach`, a data connection and the block's size
taken for the view that shows it (ADRs 0051 and 0053). Chat shows no terminal:
taking the size for it would reshape a block another client shows, and the
data connection exists only to paint a view.

Against Rex 0.1.0-preview.14 (API revision 12), a control client that had
only called `session.attach_all` could read a block's foreground, modes, grid
and text, and could write and paste into it, without the block's size or
owner moving. Rex answers those reads and takes that input on the control
connection Heeler already holds (ADR 0050).

Amended by [ADR 0056](0056-rex-agents-open-the-agent-detail-with-chat.md):
Chat and the Composer are offered on Rex Hosts, in the Agent detail, and the
terminal Composer offers Stop. Since its update of 2026-11-17, images and
files are attached as well: staged over the Host's SSH connection, their
paths typed with the message.

## Decision

- **Requests to one block on the control connection.** Chat's reads and input
  go through `RexBlockRequests`, which `RexHostSession.blockRequests(at:readDeadline:)`
  hands out pinned to the server instance, the SSH connection and the control
  client the Host holds now. A request made once any of them changed is not
  sent; another server instance is refused as `rexServerGone`. It reads the
  foreground (`process`), the modes, the grid and the text, writes text and
  sends paste events. It never calls `session.attach`, opens no data
  connection, asks for no size and never takes or gives back a block.
- **One lane per block.** Input to a block waits its turn in that block's lane
  (`RexBlockLanes`), which the input of a terminal view open on the same block
  shares, so ADR 0052's one request at a time holds across Chat and the view.
  The last check before Chat's input runs in the lane too, so nothing the view
  sends falls between that check and the input. Screen reads stay outside the
  lane, except the read a Blocked Card answer makes just before its keys.
- **Each request once.** A request that got no answer may have reached the
  program and is never sent again. A failure before the first request of a
  step left means nothing was sent; one after it is reported as an unknown
  outcome, which for Chat's keys and pastes is the Host not confirming the
  action, never that nothing was pressed. A Composer Send whose last request
  went unanswered warns once that the message may still be in the Agent's
  input, as on herdr-core.
- **The holder.** Typing goes only to the known Agent that leads the
  foreground (`RexAgentHolder`, read with `RexAgentRule`): read before
  anything is encoded, and again once the lane is held. A Blocked Card's
  answer goes only while the process read with its screen still holds the
  terminal. Rex names no start time, so a process that took the same process
  id under the same program reads as the same holder.
- **The screen, only where its shape is certain.** `RexChatScreen` reads the
  grid, then the `vt` text with soft wraps kept as rows and the kitty keyboard
  flags appended, then the grid again, which must not have changed. A short
  answer comes in its first page of 1 KiB; a longer one is read from its last
  16 KiB, then 64 KiB, then 128 KiB, each in at most eight pages, so a long
  history never costs more than that. The screen is the answer's last `rows`
  lines. Each line may hold only the SGR codes the lab saw, `CSI n C` for
  blank cells, `CSI n X` followed by the same `CSI n C` for cells blanked in
  a background color, and hyperlinks in the forms Rex writes, which change no
  cell and are passed over; it must close its style, though a link may stay
  open into the next line. Any other sequence or control character, a cut
  character, a style left open, too few lines or a row wider than the grid
  makes the read fail, which Chat shows as the terminal's screen not being
  readable through Rex, and nothing is answered over it.
- **The read rhythm.** The Blocked Card keeps the watch every Server Kind
  uses: a read each second, and reads every 150 ms only in the short windows
  after the user answers. Each read is serial, bounded as above and usually
  four requests, runs on the control connection outside the lane so it never
  delays typing, and gives up after 5 seconds of silence or 10 seconds in all.
  In the lab, over a link of about 50 ms each way and 10 Mbit/s, a tail read
  each second left typing and events at their usual pace, where whole reads
  held both back. Each read leaves the rest of the answer on the server
  behind an id, as does the short read for a key's kitty flags; Rex
  0.1.0-preview.14 kept only the latest few, and a watch of a 10,000-line
  history once a second for five and a half minutes held the server's
  footprint at most 15 MB up, flat, until it ended.
- **Keys and pastes.** Heeler encodes the keys for the modes and kitty
  keyboard flags Rex reports, with the encoder herdr-core Chat uses, and sends
  them in one `write`, so keys that must arrive together do. A paste goes whole
  as Rex's paste event and must fit in one message. Text with a line break is
  pasted only while the program has bracketed paste on, read in the lane just
  before the paste, since otherwise the server would turn each line break
  into a carriage return that submits.
- **Composer Send in tmux's order of checks** (ADRs 0035 and 0045), from the
  terminal and from Chat alike: a known Agent holds the foreground, its status
  is not Blocked, bracketed paste is on (for any draft, as on tmux), and the
  draft fits; the paste, after the holder and bracketed paste are read again
  in the lane; then Enter, after the holder and status are read again in the
  lane, within the two-second submit window. If the foreground changes after
  the paste, the Composer retains the draft and sends no further keys. The
  user can open the terminal to inspect any text still present. A Send from an open terminal
  view adds what it submitted to that view's message index, as on the other
  Server Kinds.
- **Stop.** Chat's Stop presses the keys of the program's Stop plan through
  these key presses, screen checks included, as on herdr-core Hosts (ADR
  0024). The terminal Composer offers no Stop on a Rex Host. (Amended by ADR
  0056: the Agent detail's terminal Composer offers Stop while the Agent is
  Working, and presses one Esc as these key presses do, holder check
  included.)
- **Status decides Stop and the Blocked Card.** Both follow the Agent Status
  read from Rex's Program Status (ADR 0054). An Agent whose status is Unknown,
  because its program reported none, gets no Stop and no Blocked Card.
- **Nothing is recorded on the Host.** A Blocked Card's answers are not
  written anywhere on the machine, and a confirmed conversation is kept on the
  device (`HerdrCoreHostMemory`), not in an option or file on the Host. (A
  file the user attaches is staged there since ADR 0056's update of
  2026-11-17; that is the user's own file, not a record of Heeler's.)
- **Attachments.** Images and files in a message need a file written on the
  Host. On the other Server Kinds the stagers write it over SFTP through the
  Host services, which a Rex Host keeps closed
  (`RexConsoleProjection.withHostServices` throws), and `RexHostReads` can
  write nothing, so this change left Rex's `imageStager` and `fileStager`
  throwing. (Amended by ADR 0056's update of 2026-11-17: they stage through
  `RexHostStaging`, a seam of the Host's SSH connection that can do nothing
  else. A staged path is part of the message's text, so it reaches the
  program in Composer Send's one paste, in the block's lane, once.)
- **Claude Code and Codex only**, as `HostCapabilities.rexChatPrograms` says.
  (Amended by ADR 0056's update of 2026-11-18: Pi and Oh My Pi as well. A
  Chat check now also reads the foreground on the control link, as typing
  does, before it reads the Host's processes.)
- **Built, not offered.** `RexConsoleProjection` answers `readAgentScreen`,
  `sendAgentKeys`, `pasteIntoAgent`, `checkedChatTyping` and
  `checkedComposerSend` this way, while `HostCapabilities` still offers a Rex
  Host no Chat and no Composer. Opening them is a separate change. (Opened by
  ADR 0056: a Rex Host whose server named a Linux or macOS kernel offers Chat
  for Claude Code and Codex, and every Rex Host offers Composer Send and
  Stop.)

## Why

- **The control connection, not an Attach of Chat's own.** An Attach would
  either take the block's size, reshaping a terminal the desktop app or
  another device shows, or paint at a grid it does not own. The control
  connection is already open, and the lab showed input on it moves neither
  size nor owner.
- **One lane, not one connection per caller.** Rex may apply requests sent
  without waiting out of order (ADR 0052). A second queue for Chat beside the
  view's would let Chat's Enter overtake the view's last keys, or the reverse.
- **Fail closed on the screen.** A Blocked Card answers by pressing keys over
  what it read. Rex's `vt` text is a redraw, not a screen dump, and only the
  sequences the lab saw are known to mean what the decoder takes them to; a
  misread dialog would be answered wrongly, so an unexpected shape is no
  screen.
- **Heeler's own key encoding.** Rex's key events would leave the encoding to
  the server, which the lab did not check against every key Chat presses, and
  could not carry two keys in one request.

## Consequences

- An Agent with Unknown status cannot be stopped or answered from Chat; the
  user turns to its Terminal surface (ADR 0056).
- A program with bracketed paste off gets no Composer Send.
- A screen the decoder does not know, as after a Rex update that writes
  another sequence, stops Blocked Card answers, Stop and Send until the
  decoder learns it. A real Codex's hyperlinks did so before the decoder
  took them.
- A hyperlink whose URI holds a byte that is not UTF-8 makes Rex count the
  answer's length two ways, so every read of that terminal that takes more
  than one page fails, the short kitty flags read included. While the link
  stays in the answer, its history included, that terminal gets no Blocked
  Card answers, Stop or Send, from Chat or the Composer.
- A process that replaced the Agent under the same process id and program is
  not told apart.

## Update 2026-11-27: a Stop belongs to its recorded turn

Codex 0.172.0 with its private process and Grok Build 1.0.92 each kept
two sessions open after a desktop /new on the macOS preview.25 Host. For
Codex the same PID held both rollout writers. For Grok the two registry
entries matched the same process start. A PID check can pass for the wrong
conversation. An active Program Status also spans multiple turns in one
process.

A conversation selected from matching history can be read. It supplies no authority to type into the active terminal. The Composer repeats the independent binding check in its block lane immediately before paste and Enter. A card for that history cannot answer the active screen. When the active conversation is ambiguous, the picker opens the transcript for reading and the user can continue in the terminal. (Superseded 2026-11-29 by the update below: a chosen conversation takes Chat's input and card answers under the lane checks and ADR 0034's pick guard. Stop still needs the independent binding described next.)

A native Stop captures the independently bound conversation and the first
entry of its open foreground turn. Immediately before the key in the
existing block input queue, Heeler compares that identity with fresh
harness evidence and the current root Working record, checks its owner
and the program-specific Stop screen where applicable, and sends once.
A finished turn, an ambiguous binding, an Unknown status or a changed
server sends the user to the terminal. An uncertain receipt leaves the
result pending for the user to inspect. The same controls and
protocol range continue to work for a verified current turn.
[Harness evidence](../agents/rex-chat-parity.md) · [Owner and lifecycle](0054-rex-terminals-running-a-known-agent-are-agents.md).

### Drafts and repeated permission prompts

A second tap after a desktop session switch builds a new Composer policy. The previous policy's refusal cannot protect that tap. Rex Chat binds a draft and its staged files to the retained Rex server identity, program and conversation. Moving to another verified conversation parks the old draft. Returning to the original conversation restores it. A process with no conversation yet can start its own first prompt. A manual history selection is read-only. (Superseded 2026-11-29 by the update below: a draft binds to a chosen conversation as to a bound one.) The existing server continuity check determines whether a reconnection can reuse those identities.

A real Claude Code 2.1.332 Bash prompt and a Codex 0.172.0 command prompt on Debian each had a unique open call in the foreground conversation's official record. Repeating the same command produced an identical visible request with a different call ID. The action keeps the call that generated its button, checks the current conversation and screen, then reads the record to its current end inside the block input queue. Each step of a question form repeats the check. Heeler holds the call after an uncertain acknowledgement. When it cannot identify one open request, the card opens the terminal. The same rule applies after a desktop answer. Droid and Devin retain their own target checks.

These are client-side observations on revision 19. Rex terminal input has no condition on the displayed dialog or harness call ID. A program can change between the last read and processing a key. A protocol-level guarantee across independent desktop writers would require Rex or the harness to accept an input together with its expected foreground and prompt identity, then check and consume both atomically.

### Foreground changes after a terminal Composer paste (2026-11-27)

The original revision 19 client sent Ctrl-C to a replacement shell to discard
an unsubmitted paste. A desktop user can already have typed a different line
into that shell. The process check identifies the shell but cannot distinguish
the two input buffers. The Terminal Composer now stops at the same ownership
boundary as Chat and preserves the draft for the user. This changes no Rex
wire requirement and applies to all supported revisions.

For Factory Droid and Devin on Rex, the checked input box already needs a
fresh full foreground target, including the server, process birth, directory
and official session. Each paste and each Enter takes this reading independently.
The write also compares it with the displayed conversation and the owner of
the current draft. Reading the same process tree a second time inside a single
write consumed part of the two-second submit window on both POSIX Hosts.
The deadline and the separate read before the next key still apply.

## Update 2026-11-28: Claude questions answer under the record's end

Claude Code 2.1.330 and 2.1.332 write an AskUserQuestion call, and the
assistant message that carries it, only once the question is answered.
On a Rex Host the record therefore never held one open request for the
question on screen, and every Claude question fell back to the terminal.

A Claude question page or its review page that no open call in the record
can be asking about now answers under the end of the fully read record
instead of a call ID. The card keeps the end Chat had read when it showed.
Before each key the input lane reads the record to its end again and
requires the same end, the same independently bound conversation and the
same screen. An answer from any client makes Claude append the call and its
result, so the end moves and the card goes back to the terminal, as a new
call ID would. Heeler holds the end after an uncertain acknowledgement, a
submitted review page or a dismissal, as it holds a call. Turning a page of
several questions appends nothing, so the next page keeps the same end.

Any other append while the question shows, such as a desktop client queueing
a message, also moves the end. The card then rebinds to the new end and asks
for the tap again. A program that records a call before its dialog shows
keeps the call ID, and a record with an open call that could be the
question keeps the existing rule. Without a call, the form cannot list
every question, so the card answers one page at a time as it does on a
Herdr TUI Host.

## Update 2026-11-29: a chosen conversation takes Chat's input

The reasons in the 2026-11-27 update for a read-only history choice belong
to the programs, not to Rex. A Codex or Grok Build process that keeps both
sessions open after /new does so whatever terminal runs it, and a repeated
command shows the same prompt with a new call ID on every Server Kind.
herdr-core and tmux Hosts already let a confirmed pick take Chat's input
under ADR 0034, with the same binder rule and the same guard. Rex Hosts now
do the same.

- A conversation chosen with Choose a Conversation takes Chat's Send, the
  Composer's Send from Chat and the Blocked Card's answers. The pick stays on
  this device (`HerdrCoreHostMemory.rexChatPicks`). The binder keeps it only
  while the foreground's process ID and start match it and the Host shows no
  exact evidence.
- Every write keeps the checks a bound conversation gets, in the block lane:
  the holder, and a foreground whose process ID is still the pick's
  (`RexConsoleProjection.holdsChatPickForeground`). Each paste, Enter and
  card key on a recognized dialog then compares one fresh check with the
  conversation Chat shows, which names the chosen session only while the
  binder keeps the pick. Keys with no conversation check of their own still
  get the full `RexConsoleProjection.admitsPickedChatInput`. A paste or Enter
  that made both checks read the process tree twice inside the submit
  window. A card answers one verified, unanswered request in the chosen
  record, or a Claude question under the record's end (update of
  2026-11-28).
- A Send whose own check finds the terminal in another conversation moves
  Chat there and is refused, as on herdr-core and tmux. Its text comes back
  in the Composer on screen, the new conversation's, with the reason, rather
  than being parked with the conversation Chat left. An Enter refused after
  the paste says the text may still be in the Agent's input.
- ADR 0034's pick guard applies. If a message sent on the pick is missing
  from the chosen record once the next reported turn has ended, the pick is
  dropped and Chat asks again. A message that reached another conversation
  before the drop is the cost core and tmux already accept.
- Stop is unchanged. It still needs an independently bound conversation and
  its open recorded turn, so on a pick it sends the user to the terminal.
  (herdr-core and tmux Hosts check the same turn since ADR 0034's update of
  2026-11-29, but take a pick there.)
- A dialog Heeler does not recognize gets the generic card, and a Blocked
  screen with no dialog gets the key pad, as on the other Server Kinds. Their
  keys answer the screen, not a record, so they take the holder and pick
  foreground checks and a screen read in the lane that still shows the same
  unrecognized dialog, or still none, but no check of Chat's conversation,
  as on herdr-core and tmux. That check could only fail while Chat followed
  no conversation, and it failed on a stale one though the prompt had not
  changed. A recognized dialog never takes these keys. One without a single
  verified request still opens the terminal, with no key pad, and so does a
  screen that cannot be read through Rex.

## Update 2026-12-01: Antigravity CLI opens Chat before its first conversation

The maintainer asked that an Antigravity CLI Agent on a macOS or Linux Rex
Host answer its folder trust prompt and take its first message from Chat, as
it does on a Herdr TUI Host. Until now its Chat opened only once a held
presence lock named a conversation whose transcript was published, Blocked
sent the detail back to the terminal, and no dialog of it took a card's keys.

- **When Chat opens.** The detail's foreground check opens Chat while the
  terminal's foreground is the agy process Rex names, reporting a status of
  its own, Blocked included, and the check finds its conversation or finds
  none started yet. A check that cannot tell, or another foreground, keeps
  the terminal.
- **None started yet.** Rex names no argv, so on a Rex Host the binder reads
  the agy process's own argument vector, words redacted on the Host as for
  Claude Code's permission launch, and takes a bare `agy` holding no
  conversation file as none started yet. A held lock whose transcript is not
  published, after a first message or a `/clear`, reads the same.
- **The trust prompt.** A recognized dialog still needs one verified,
  unanswered request, except Antigravity CLI's folder trust prompt, which no
  record holds. Chat answers it while it follows no conversation. Each key
  goes in the block's lane only while the same foreground holds the
  terminal, the screen still shows the same prompt with the same focus, and
  a fresh check still finds no conversation started, the check the first
  Composer Send makes. An answer sent is not offered again in the same Chat.
- **Approvals** of a bound conversation take the rule above: a card answers
  the one unanswered call in the record.
- Commands, Skills and the agent keys still use the terminal.

## Update 2026-12-03: only agy's conversation flags count

[ADR 0034's update of the same day](0034-herdr-core-chat-binds-sessions-from-host-evidence.md#update-2026-12-03-only-agys-conversation-flags-keep-the-terminal)
drops the rule that only an agy started with nothing after its name has no
conversation yet; only the flags that open a conversation agy already has
still keep it at cannot tell. On a Rex Host the process read asks for every
spelling of those flags alone, so an agy that New Agent started with a launch
preset's arguments opens Chat at its trust prompt like a bare one. The Host's
ordered argument read now keeps an asked option's name before `=` for a
single-dash option too (`-r=`), still never its value.
