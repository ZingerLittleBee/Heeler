---
status: proposed
---

# tmux Hosts poll their inventory and attach through control mode

On a tmux Host (ADR 0044) the Console needs the server's sessions, windows and
panes, which program each pane runs, a live terminal for the Pane a device
opens, and input into it. tmux offers one-shot commands and control-mode
clients. A control-mode client receives the output of only the session it is
attached to, its format subscriptions cover only that session, and once it asks
for any size it takes part in sizing every window of that session.

## Decision

- Organization: a tmux session is a Workspace, a window a Tab, and a pane a
  Pane, named and ordered as tmux shows them. Heeler keeps no organization of
  its own. A window that several sessions share, grouped or linked, shows once,
  under the one with the lowest id, so its Panes and Agents are not doubled.
  Heeler's own sessions (below) never show. Rename Workspace runs
  `rename-session`, a Tab's name is its window's name, and Rename Agent is not
  offered, since programs set their own pane titles. (Amended 2026-11-27:
  Rename Agent is offered and sets the Agent's management name in the Pane's
  `@heeler-agent-name`; it never changes the pane title.)
- Inventory: one exec per connection runs a POSIX loop that asks
  `list-panes -a -F <format>` once a second and prints only when the answer
  changed, plus a heartbeat. It adds the argv of a Pane whose foreground program
  changed, by its command or by the program its `@heeler-status` names. The
  format it asks each second holds only fields that change when something
  happens: ids, names, indexes, the foreground command, the current directory,
  the size, `#{pane_dead}`, `#{pane_pipe}`, the window's `#{automatic-rename}`,
  and the `@heeler-*` options of the pane and its session. It never holds a
  cursor position or an activity time, which change on their own. A pane
  title changes on its own too, as a program's spinner turns, so a snapshot's
  rows come from a second `list-panes` whose format adds `#{pane_title}`,
  asked when the first answer changed and every five asks: any other change
  prints at once with the titles of that moment, and titles alone print at
  most once every five seconds. The title tmux gives a new pane, the host name
  (`#{host}`), reads as none. Agents and Terminals read the title as on
  herdr-core, with leading status glyphs stripped, and an Agent with no title
  reads as its program. A window's name leads its Terminal rows, as a named
  Herdr TUI Tab does, only while `automatic-rename` is off, as tmux leaves it
  once `new-window -n`, `rename-window` or a program's rename sequence named
  the window. A window tmux names after its command reads as an unnamed Tab,
  so its rows show the title, else the command, and keep the window's name as
  their Tab. The loop runs while the app is in the foreground and connected,
  and the app converges its snapshots as it does Herdr TUI's. It takes one of
  ADR 0017's four ordinary SSH sessions while it runs, leaving three for
  one-shot commands, so a connection still opens at most nine.
- Agents: a Pane is an Agent while its foreground program is a known agent
  program, read after ADR 0032's unwrapping of launch wrappers, `sh -c`,
  interpreters and `npx`; a shell in the foreground ends it, and a dead Pane
  (`remain-on-exit`) hosts none. An unknown program is never an Agent on tmux,
  since every Program Status there comes from Heeler's integrations for known
  programs (ADR 0046).
- Attach: each Attach is a session of Heeler's own, marked `@heeler-attach`,
  holding a link to the window of the Pane it shows (`link-window`), with one
  control-mode client attached to it, so that client's output and size reach
  that window alone. The session is opened around a placeholder window that
  closes once the link is in, sets `destroy-unattached off` and
  `detach-on-destroy on` so neither unattached teardown nor window exit destroys
  the session behind its client or switches the client onto a user session, and
  ends when its Attach closes or retention (ADR 0017) lets it go. When the
  window's last other link goes, as when the user ends its session, Heeler
  closes the window, which would otherwise live on in Heeler's session. The
  client runs with `pause-after`, so a slow link pauses the Pane rather than
  growing tmux's buffer, and a paused Pane resumes with a new first paint.
  Closing an Attach writes `kill-session -t "=<session>"` (`server_destroy_session`
  clears `c->session` before setting `CLIENT_EXIT` and before destroying the
  session) and keeps reading until `%exit` or the channel ends, then closes the
  channel; what was already queued is written first. On the Host, the script
  first creates the detached session with `new-session -d -E -s "$n" -P -F
  '#{session_id}'` and sets `@heeler-attach`, `destroy-unattached off` and
  `detach-on-destroy on` in one command queue, proceeding only when `new-session`
  prints a `session_id` so a failed creation (such as a duplicate session name)
  starts no feeder and kills nothing, and ending that `session_id` (never the
  name) on every later setup failure path. `tmux -C` then attaches to that
  `session_id`, links the Pane's window and closes the placeholder; its standard
  input comes through a POSIX `IFS= read -r` line-only feeder that forwards only
  newline-terminated lines, drops any trailing partial line whatever its quote
  state, and writes `kill-session -t '<session_id>'` on EOF while holding the
  pipe open until tmux exits (when tmux exits first, the pipeline terminates that
  feeder at once); its standard output goes through `{ cat; cat >/dev/null; }`,
  a fallback `kill-session -t "$id"` runs after the pipeline for that same
  created session, and the shell traps `SIGHUP` and exits in that same parsed
  group, so a dropped channel still ends the session cleanly and later input is
  never a shell command. Once per connection and server instance on success (with
  a small retry bound on later inventories when a cleanup exec fails), Heeler
  also ends any leftover unattached session carrying `@heeler-attach` (`if-shell
  -F` on the session id checking the server instance, `#{session_attached} == 0`,
  and non-empty `@heeler-attach`, never by name prefix alone).
- Everything for one Attach goes through its control client, in order: first
  paint, keys, text, pastes, Send's steps and Stop. First paint is built from
  `capture-pane -e -p` with history, of both screens when the Pane is on the
  alternate one, and the mode formats (cursor, alternate screen, scroll region,
  keypad, mouse, and from tmux 3.7 `bracket_paste_flag`), followed by the Pane's
  `%output`. Output from the window's other Panes is dropped. Every viewer may
  type: there is no Take Over, as on herdr-core.
- Size: while a device shows a Pane, Heeler asks for a size for its window
  (`refresh-client -C @<window>:<columns>x<rows>`), scaled from the Pane's share
  of the window, reads back the Pane's size, and corrects the request until the
  Pane fits the device's grid. Because under `window-size latest` the last
  client to attach is the latest client until another client types, and under
  `largest` tmux takes Heeler's larger request, tmux does not clamp the request
  to a desktop client on its own: Heeler caps its request at the smallest window
  area (`client_width` by `client_height` minus status lines, read from
  `list-clients -F`) among non-control, non-`ignore-size` clients whose
  session's current window is that window, with no ceiling when none shows it.
  It re-reads the ceiling on every placement sync and on `%layout-change` for
  that window, `%client-session-changed`, `%client-detached` and
  `%session-window-changed`. A window a terminal of the user's also shows stays
  no larger than that terminal, so the Pane can come out smaller than the
  device's grid, and the view shows it at its own size with the rest blank. When
  the device stops showing the Pane, including while ADR 0017 retains the
  Attach, the client turns on `ignore-size` and tmux sizes the window by its
  other clients again; a window no other client shows keeps the size it had.
  Heeler never zooms a pane.
- Input: Direct Input and the tools keyboard send tmux key names with
  `send-keys` and text with `send-keys -l`, so tmux encodes each key for the
  mode the Pane's program set, as it does a desktop terminal's keys. Direct
  Input's keys arrive as the bytes the terminal view encodes, so Heeler reads
  them back into keys, whichever keyboard protocol the view is in. A bracketed
  paste the view writes in parts is held until its end marker, or sent in parts
  of 1 MiB when longer, each as one `set-buffer` into a buffer named for the
  Attach and `paste-buffer -p -r -d`; if the paste fails, Heeler deletes that
  buffer by its name. Shift+Tab is `BTab`. A key with no legacy encoding (Shift
  with Enter, Space or Escape, Ctrl with Enter, Tab, Backspace or Escape,
  Ctrl+Shift with Tab or a letter, Ctrl with a digit or with punctuation other
  than `@ [ \ ] ^ _ ? /`) is sent only while `#{pane_key_mode}` reads `Ext 1`
  or `Ext 2`, and never before tmux 3.5, which has no such format, because tmux
  types the name of a key it cannot encode into the Pane as text.
  Ctrl+Shift+Tab then goes as `C-BTab`, and Ctrl+Shift with a letter names the
  capital (`C-S-A`), as these encode the way a desktop terminal's keys do.
  Ctrl+Space and Ctrl with `@ [ \ ] ^ _ ? /` are legacy keys, sent in every
  mode: each has a control byte for its legacy encoding (Ctrl+/ shares Ctrl+_'s
  `0x1F`), and on tmux 3.3a and 3.7b a program read Heeler's key as it read a
  desktop terminal's in every mode. Ctrl+@, Ctrl+[ and Ctrl+?, whose bytes are
  Ctrl+Space's, Escape's and Backspace's, go as `C-Space`, `Escape` and
  `BSpace` in whichever form the view encodes them, because the desktop's bytes
  read that way in every mode, while on 3.7b tmux's own `C-@`, `C-[` and `C-?`
  encode as extended keys in an extended mode. Text never carries a
  control character: Enter, Tab and the rest go as key names. Every argument is
  written in tmux's double-quoted form, with `"`, `\`, `$`, `~`, `#`, `{`, `}`
  and `;` escaped and control characters as `\n`, `\r`, `\t` or `\ooo`; an
  argument of a one-shot command also escapes a trailing `;`, which tmux would
  otherwise take as a command separator. (Amended 2026-11-29: the mouse
  reports the view writes, in SGR, X10, UTF-8 or urxvt form, and its focus
  reports `ESC [ I` and `ESC [ O` are not keys. Heeler sends them to the Pane
  as written with `send-keys -H`, whatever the user's `mouse` and
  `focus-events` settings, inside `if-shell -F` on `#{pane_in_mode}`, so a Pane
  in copy mode or another tmux mode gets none of them. A wheel report past the
  Pane's last column or row, from a view larger than the Pane, goes to the
  Pane's middle column or row instead, by the size the last paint read.)
- Composer Send keeps ADR 0035's checked steps. Its paste is one `set-buffer`
  into a buffer Heeler names, pasted with `paste-buffer -p -r -d`, so line feeds
  stay line feeds as in a herdr-core Send, and only while bracketed paste is on:
  from tmux 3.7 that is read from `#{bracket_paste_flag}`; before 3.7 a known
  agent program at its prompt is taken to have it on, unless this Attach saw the
  program turn it off. Send reads the foreground itself, as the process leading
  the foreground process group of `#{pane_tty}`, with `ps` before the paste and
  again once the control client has acknowledged it, in place of the core's
  sampling period. Submit is `send-keys Enter`. Stop presses the keys Chat's
  Stop presses in the Agent's program, screen checks included (ADR 0024), so the
  Composer stops Grok Build too, and is offered while the Agent reads Working or
  Blocked, since a Blocked Claude Code can be running a tool the user approved
  (ADR 0046). This amends the Working-only Stop of ADRs 0013 and 0035 for tmux
  Hosts.
- Chat's Send, Stop and Blocked Card answers keep ADR 0035's rules and type
  through an Attach of Chat's own, which asks for no size and closes after the
  action. Chat's screen checks read `capture-pane -e -p`. (Amended by ADR
  0034's update of 2026-11-29: while Chat shows a turn, its Stop also needs
  that turn still open in the conversation Chat shows.)
- Launches: New Agent in a Workspace opens a window in its session with
  `new-window -d` at the chosen directory, leaving the session's current window
  as it was; New Workspace opens a session with the name the user typed, or
  tmux's numbering, starting the server as ADR 0044 allows; New Terminal opens
  a window running the user's shell. An Agent starts as on herdr-core, through
  the user's interactive shell replacing itself with the agent (ADR 0032),
  with ADR 0034's session flags, so its Pane, and a window it had alone, ends
  when it exits.
- Chat binds as ADR 0034 describes, finding a Pane's processes by their
  `TMUX_PANE` together with the socket path and server pid in their `TMUX`,
  which must name the Host's server instance, in place of `HC_SCOPE`. A
  confirmed candidate is written by Heeler to the Pane's `@heeler-chat` option,
  in place of `heeler.chat`, holding that label's JSON (the session id, its
  file when the program goes by file, and the process's pid and start), gated
  to the server instance so it lives and ends with that one instance.
- Worktrees: a branch the user names is checked out at
  `~/.heeler/worktrees/<repository>/<branch>`, with ADR 0032's branch slug and
  git commands, and opens as a new session named after the branch, numbered
  when that name is taken, carrying `@heeler-worktree` set to the checkout's
  path. Removing one ends the Panes of the session carrying that path, never a
  session that only shares its name, then runs `git worktree remove` under
  ADR 0032's risk checks and force rule. A new branch starts at the
  Workspace's HEAD, or at a GitHub item's commit (ADR 0065).
- The leaked-environment check (ADR 0034) reads tmux's global environment
  (`show-environment -g -s`), which new panes inherit, and each user session's
  (`show-environment -t <session> -s`), which overrides it for that session's
  new panes, stripping values in POSIX `awk` on the Host so only POSIX variable
  names and session `-NAME` removals cross SSH. Usage's runtime and Account
  variables (ADR 0033) are read locally on the Host by the Host Helper through
  `show-environment -g -s <name>` for each named variable in
  `ENVIRONMENT_NAMES` only, so unnamed secrets are never dumped there either.

## Why

- Format subscriptions do not cross sessions and `%output` follows only the
  attached session, so tracking every Pane's foreground program needs polling
  either way. A shell loop that prints only changes costs the Host a little more
  than a control client the app polls, but sends nothing while nothing changes,
  where the control client would send the whole snapshot every second for the
  app to compare. It also leaves the user's tmux untouched: no client in
  `list-clients`. Reading process groups each second would catch every
  foreground change, but `ps` costs a Mac with many processes more than the
  whole loop; the agents worth telling apart all name themselves in their
  status.
- A working Agent's spinner retitles its pane several times a second, and a
  snapshot is the whole inventory (about 10 KB for 60 panes, below) that the
  app reads and rebuilds its rows from, so printing every title change would
  send one each second while any Agent works. Five asks, the heartbeat's
  period, cost one more `list-panes` per heartbeat and at most one snapshot
  every five seconds for titles. The title a row shows drops the spinner's
  glyphs, so it changes far less often than the pane's, and a change waits
  five seconds at most.
- Agent detail shows one Agent, and tmux users often split a window between an
  agent and a shell, so a per-pane control-mode view beats attaching a real
  tmux client, which draws the whole window.
- A control client attached to the user's session shrinks that session's
  current window to the client's own 80x24 the moment it asks for any size, and
  under `aggressive-resize` cannot size a window that is not current. A session
  of Heeler's holding only the shown window keeps the client's size away from
  every other window, under every `window-size` and `aggressive-resize` setting
  tried, with or without a desktop client, and limits its output to that
  window. A grouped session would hold every window of the group, and its
  client would size all of them under `smallest` or when no desktop client is
  attached.
- A ceiling only ever makes the Pane smaller than the device asked for, which a
  view can show with blank space, so a terminal view whose grid the remote side
  fixes is still not needed. Turning on `ignore-size` hands the window back at
  once without closing the Attach.
- Key names reach the program as a desktop terminal's keys do, encoded by tmux
  for the Pane's mode and the user's `extended-keys` setting. `send-keys -H`
  writes its bytes unchanged, so Heeler would have to encode each key itself,
  for modes no tmux format shows before 3.5 and none shows for kitty's protocol,
  and would hand programs keys the user's tmux withholds from their desktop.
  Separate one-shot execs have no order between them, so keys go through the
  Attach's client, as does first paint, which only lines up with `%output`
  there.
- A mouse or focus report is already in the form the program asked for, since
  the view follows the program's mouse modes from the Pane's paint and output,
  so its bytes unchanged are what a terminal attached to the program would
  send. tmux encodes a desktop terminal's mouse for a Pane only while `mouse`
  is on, and a phone has no other way to scroll a program that tracks the
  mouse. In a mode, tmux looks `send-keys -H` bytes up in the mode's key table
  or hands them to the mode: a report would run copy-mode bindings, leave the
  mode or, under vi keys, type a count whose prompt a control client cannot
  answer, after which that client answers nothing. The test runs on the
  server, in order with the keys, so a mode that starts between a report and
  its delivery is still caught. It always gives two replies, the second one an
  error when the Pane is gone, so the client takes it as two.

## Evidence

Live on 2026-11-10 with tmux 3.7b on macOS 27.0 (Apple M3 Max), against private
servers that were killed afterwards:

- A control client attached to session `a` got no `%output` from a pane of
  session `b`; after `switch-client -t b` it did. It still got
  `%unlinked-window-add`, `%unlinked-window-renamed`, `%unlinked-window-close`,
  `%sessions-changed` and `%session-renamed` for the other sessions.
- A subscription on `%*` reported only session `a`'s panes, and one naming a
  pane of session `b` reported nothing.
- With session `b` the most recent, a targetless `display -p` named `b`; once a
  control client attached to `a` it named `a`, and `a` counted one attached
  client.
- With 60 panes in 10 sessions, one `list-panes -a` with the inventory format
  took 6.8 ms of wall time (4.1 ms of client and 1.7 ms of server CPU). The
  shell loop used 536 ms of CPU over 30 seconds, about 1.8% of one core, and
  printed one 10 KB snapshot, then nothing. One control client polled the same
  way used about 0.7% of a core and read 300 KB in those 30 seconds. With 2,342
  processes running, one `ps -A -o tpgid=,tty=` cost about 57 ms of CPU, and one
  limited to 60 terminals about 29 ms.
- A 160x49 desktop client showed window 0 of session `a`, and a control client
  attached to `a` asked for window 1 at 60x30. Window 1 became 60x30 and window
  0 80x24, whether or not the desktop had typed; under `window-size latest` the
  desktop's next keystroke restored window 0, under `smallest` it stayed. With
  `aggressive-resize` on, window 1 kept its size and window 0 still became
  80x24. With no desktop client, windows 0 and 1 became 80x24 and 60x30 and kept
  those sizes after the control client left.
- Under `window-size latest`, once the 160x49 desktop showing the same window
  had typed to become the latest client, requests of 60x30, 45x60 and 200x80
  gave 60x30, 45x49 and 160x49, and further typing by the desktop changed none
  of them. A client-wide `refresh-client -C 50x20` was taken back by the
  desktop's next keystroke. A window split 80/79 became 45/44 at 90 columns and
  90/89 at 180.
- Live on 2026-11-11 on both tmux 3.7b and 3.3a, with a 160x50 desktop client
  attached first to window 0 (`status` on, so 160x49) and a control client
  attaching after it to send `refresh-client -C @0:<W>x<H>` (identical on both
  versions): under `latest`, with or without `aggressive-resize`, requesting
  200x80 gave a 200x80 window because the newly attached control client was the
  latest client, dropped to 160x49 only after the desktop typed, clamped a
  later 199x79 request to 160x49, and moved to 120x40 when the desktop resized
  to 120x41; under `smallest`, the window stayed capped at the desktop; under
  `largest`, requesting 200x80 gave 200x80, stayed 200x80 after the desktop
  typed, became 199x79 on that next request after the desktop shrank to 120x41,
  and stayed larger than the desktop for as long as the control client asked.
- A grouped session with its current window on window 1 kept window 0 at
  160x49 under `latest`, `largest` and with `aggressive-resize`, but its control
  client shrank window 0 to 80x24 under `smallest`, and with no desktop client.
  While it was attached, a bare `tmux attach` chose an unattached session of
  the user's.
- A session holding only a link to window 1, its control client asking for
  60x30, gave window 1 60x30 and left windows 0 and 2 at their sizes under
  `latest`, `latest` with `aggressive-resize`, `smallest`, `largest`, and with
  no desktop client under `latest` and `smallest`. Its client got `%output` from
  window 1's pane only. `refresh-client -f ignore-size` handed window 1 back to
  the desktop's 160x49 at once; turning it off took 60x30 again. After
  `kill-session -t a`, window 1 lived on in that session with `#{window_linked}`
  0, and the client got `%sessions-changed` and `%unlinked-window-close`.
- `destroy-unattached` set on a session before its client attached ended the
  session at once; set after, it ended the session when the client left.
- On tmux 3.3a and 3.7b, closing a control client's channel while it still had
  output queued left that client in the server after its session was gone, and
  the next command that looked up a client's pane crashed the server
  (`server_client_get_pane`). The repro is
  `closingAnAttachWhileItsPaneStreamsLeavesTheServerAnswering` and
  `aDroppedAttachChannelLeavesTheServerAnswering`.
- Live on 2026-11-12 across tmux 3.3a and 3.7b on macOS 27.0 and tmux 3.3a, 3.4
  and 3.7b on Ubuntu 24.04 Linux, verified against the 3.3a and 3.7b C sources,
  draining stdout and sending `detach-client` under `destroy-unattached on`
  still crashed the server on two upstream teardown paths:
  1. `server_check_unattached` (`server-fn.c`) is the only caller of
     `session_destroy` (`s->curw = NULL`) that does not call
     `server_destroy_session` (`c->session = NULL`) first. Whenever a control
     client `c` sets `CLIENT_EXIT` while `c->session == s` (both on
     `detach-client` in `server_client_detach` and on stdin EOF in
     `control_error_callback`, and while queued `%output` delays
     `control_all_done(c)` and `MSG_EXIT`), `recalculate_sizes` skips `c`
     (`CLIENT_UNATTACHEDFLAGS`), leaving `s->attached == 0`; under
     `destroy-unattached on` (or inherited global `keep-group`),
     `server_check_unattached` sets `s->curw = NULL` while `c->session` still
     points to `s` (`notify_session("session-closed", s)` holds a reference).
     Any concurrent command or disconnect hook that resolves a client's pane
     (`cmd_find_best_client` → `cmd_find_from_client` →
     `server_client_get_pane(c)` from `display-message`, `list-panes`,
     `list-clients` or `set-option` when an unattached user session is newer
     than an attached desktop session, or `server_client_lost` →
     `notify_client("client-disconnected", c)`) dereferences
     `c->session->curw->window` at `0x10` (`SIGSEGV`). A single-session replay
     survived when `cmd_find_best_client` picked the attached desktop client.
  2. Even with `destroy-unattached off`, setting `CLIENT_EXIT` while
     `c->session != NULL` (from `detach-client` or raw stdin EOF) while
     `cp->blocks` still holds queued `%output` causes `control_write_output`
     (`control.c`) to take its `CONTROL_IGNORE_FLAGS` branch and advance
     `cp->offset` to `SIZE_MAX` without `control_discard_pane`; when the pane
     writes again before the client exits, `server_client_check_backoff` drains
     input and `control_write_pending` calls `control_append_data`, aborting the
     server with `fatalx("not enough data: ...")`.
  All five builds crashed deterministically under abrupt channel drop while
  retaining Attaches, polite `detach-client` close on a streaming Pane, and Stop
  ending a streaming window (`remain-on-exit off`) or repainting under
  concurrent format reads. Setting `destroy-unattached off` and
  `detach-on-destroy on` in the detached `new-session` queue before attaching
  `tmux -C`, and ending the created session via `kill-session` (both on polite
  close and from the Host-side `IFS= read -r` line-only stdin feeder on channel
  drop, which drops any trailing partial line instead of appending a
  quote-toggling suffix that would execute one of the three quote states)
  prevented every crash across all five builds, because `cmd_kill_session_exec`
  calls `server_destroy_session`, clearing `c->session` synchronously before
  `CLIENT_EXIT` and before `session_destroy`. Measured with `LC_ALL=C`, the
  byte-by-byte pipe `read` loop forwarded 1,000 typing lines in 21 ms
  (`0.021 ms/line`) and a 1.1 MB `set-buffer` paste line in 267 ms under macOS
  `/bin/sh`, and in 14.5 ms (`0.015 ms/line`) and 527 ms under Ubuntu 24.04
  `dash`. The E2E tests are
  `closingOrDroppingStreamingAttachesUnderConcurrentReadsKeepsTheServerAlive`,
  `aPartialControlLineInAnyQuoteStateIsNeverExecuted`,
  `aPreExistingSessionWithTheAttachNameSurvives`,
  `aFailedAttachSetupEndsOnlyTheSessionItCreated` and
  `connectingCleansUpUnattachedMarkedAttachSessionsOnly`.

Input, live on 2026-11-10 on the same Mac with tmux 3.7b and with 3.3a built
from its release tarball. A probe in a pane asked for each keyboard mode in
turn (none, modifyOtherKeys 1 and 2, kitty's protocol) and logged what it read.
For 64 keys under every `extended-keys` setting, and both
`extended-keys-format` values on 3.7b, it compared a key typed through a pty
standing in for the desktop terminal, which wrote xterm's encoding of the key,
with the same key sent by `send-keys` name:

- On 3.7b the two matched except that `C-S-Tab` gave a Tab, or an extended
  Ctrl+Shift+Tab, where the desktop gave `ESC [ Z`, which `C-BTab` matched in
  every mode; under modifyOtherKeys 2, `C-S-a` encoded the lowercase letter
  where the desktop encoded the capital, which `C-S-A` matched; and with no
  extended mode in effect, `C-BSpace` was typed into the pane as the text
  `C-BSpace` where the desktop sent nothing. There, Shift+Enter arrived as a
  bare CR on both paths. `#{pane_key_mode}` read `VT10x` under
  `extended-keys off`; under `on`, `Ext 1` or `Ext 2` once the program asked for
  modifyOtherKeys 1 or 2, and `VT10x` otherwise; and under `always`, `Ext 2` for
  a program that asked for it and `Ext 1` for any other.
- On 3.3a they matched except that, with no extended mode in effect, `S-Enter`,
  `S-Space`, `C-S-Tab`, `C-S-a` and `C-S-v` were typed into the pane as their
  names where the desktop sent nothing. With `extended-keys off`, a program's
  modifyOtherKeys request still took effect: Shift+Enter arrived as
  `ESC [ 13 ; 2 u`. `C-BTab` sent nothing with no extended mode in effect and
  `ESC [ 1106343 ; 5 u`, a key code internal to tmux, with one.
- On both, asking for kitty's protocol changed no key from what a program that
  asked for nothing got, and `send-keys -H` wrote its bytes unchanged in every
  mode.
- Measured the same way on 2026-11-11, Ctrl with `@`, `[`, `\`, `]`, `^` and
  `?`, which the desktop typed as its control byte, reached the program on both
  versions as `C-Space`, `Escape`, `C-\`, `C-]`, `C-^` and `BSpace` sent by name
  did, in every mode. On 3.7b tmux's own `C-@` and `C-[` encoded in `Ext 2`, and
  `C-?` in `Ext 1` and `Ext 2`, as the key's modifyOtherKeys or CSI u form
  (`ESC [ 27 ; 5 ; 64 ~` for `C-@`), which is what the desktop's
  modifyOtherKeys form of the key gave, where its control byte gave Ctrl+Space,
  Escape and Backspace.
- Text through `send-keys -l`, in the double-quoted form, kept quotes, `$`, `~`,
  `#{}`, `;`, CJK, emoji with skin tones and joiners, and a trailing backslash
  exactly on both versions. A line feed inside it arrived on 3.3a, and on 3.7b
  was dropped while `extended-keys` was `on` or `always`. As a one-shot
  command's argument, `abc ;` arrived as `abc ` and `abc \;` as `abc ;`.
- `paste-buffer -p` turned each line feed into a CR, so CRLF became two CRs;
  `-p -r` pasted the buffer exactly, between `ESC [ 200 ~` and `ESC [ 201 ~`
  while the program had bracketed paste on, the same bytes as a herdr-core Send.
  On 3.7b `-S` changed nothing for this text. A 1 MB `set-buffer` on one
  control-mode line took 0.1 seconds and pasted exactly.

Six agent programs, Claude Code 2.1.322, Codex 0.167.0, Pi 1.4.0, OMP 18.12.3,
OpenCode 2.0.32 and Grok Build 1.0.77, ran on a mock model in a 3.7b pane, each
with `extended-keys` `off` and then `on`, and got their input through one
control client:

- A Send of `SEND1 alpha`, a line feed, and `beta 中文 $HOME 'q' "dq" ;` through
  `set-buffer`, `paste-buffer -p -r -d` and `send-keys Enter` reached the model
  exactly, as one message, from every program.
- `C-j` started a new line in every program and `M-Enter` in all but Pi, which
  submitted. `S-Enter` started one in Claude Code, Pi, OMP and OpenCode only
  with `extended-keys on`, and submitted in Codex and Grok Build either way,
  as the byte comparison above has a desktop terminal's Shift+Enter do.
- One second into a reply the mock held for five, Chat's Stop keys ended the
  turn before the reply showed in every program: Esc in Claude Code, Codex, Pi
  and OMP, Esc twice in OpenCode, and Ctrl+C in Grok Build, which put the
  prompt back in its input. One Esc left OpenCode at "esc again to interrupt"
  and Grok Build working, and both showed the reply when it came. OMP and Grok
  Build also show a suggested next prompt, here the mock's reply text, so a
  turn's end was read from the program's working indicator.

From the 2026-11-10 review of this ADR, on the same tmux: a window of 121
columns split in two gave panes of 61 and 59; `remain-on-exit` left a dead pane
listed with `#{pane_dead}` 1; a window linked into two sessions without a group
appeared twice in `list-panes -a`; and `new-window` without `-d` changed the
session's current window.

Live on 2026-11-29 with tmux 3.7b on macOS 27.0, against a private server
killed afterwards: a new pane's `#{pane_title}` was the host name, equal to
`#{host}`, for which `#{?#{==:#{pane_title},#{host}},,#{q:pane_title}}` printed
nothing, while a title holding a comma, `#{`, `$`, quotes and a braille glyph
printed in full and read back unchanged. `select-pane -T` with a tab and a
newline left the title as it was, and an OSC 2 title holding a tab arrived
without it. Under the loop, with a pane that retitled itself every 200 ms,
snapshots came at 0, 5, 8 and 13 seconds: a `rename-window` at 7.5 seconds
printed at once with that moment's title, and the next title came five asks
after it. The loop read the same rows under `/bin/sh`, dash, ksh and bash.
On the same day and tmux, `#{automatic-rename}` printed `1` for a window tmux
named and `0` for one named by `new-window -n` or `rename-window`, and `0` for
every window under `set -wg automatic-rename off`. The `format.c` and
`options.c` of 3.3, 3.3a, 3.4, 3.5a, 3.6, 3.7 and 3.8 look a name up as an
option before any other format and print a flag as a number.

Reports, live on 2026-11-29 on the same Mac with tmux 3.7b and 3.8, against
private servers killed afterwards, with a pane program logging the bytes it
read:

- Outside a mode, `send-keys -H` delivered SGR wheel reports, an X10 report
  with UTF-8 coordinates and `ESC [ I` `ESC [ O` byte for byte, with `mouse`
  off and on and `focus-events` off.
- In copy mode the same bytes reached the program not at all. Under emacs keys
  they left copy mode; under vi keys the control client answered nothing after
  them. Behind the `if-shell` test, nothing reached a Pane in copy mode under
  either keys or in clock mode, the mode stayed, and the client kept answering.
  Three reports and a key on one line reached a Pane outside a mode in order.
- Each test gave two replies flagged as the client's, also when its target Pane
  did not exist, the second then an error. A Pane whose input
  `select-pane -d` turned off got nothing.

The `cmd-send-keys.c`, `cmd-if-shell.c` and `window.c` of 3.3, 3.3a, 3.4, 3.5a,
3.6, 3.7 and 3.8 look a literal key up in a mode's key table, give a format
test's command its own reply, and copy a key sent to a Pane to the window's
other Panes under `synchronize-panes`, where tmux's own mouse events are not
copied.

## Considered options

- One control-mode client for inventory, with structural notifications pushed
  at once. Foreground changes still need polling; it either sends the whole
  snapshot every second or makes the app compare them, and it shows in the
  user's tmux.
- A control client attached to the user's session, sizing one window. It
  shrinks the session's current window and fails under `aggressive-resize`.
- A grouped session per Attach. Its client sizes every window of the group
  under `smallest` or when no desktop client is attached, and its output covers
  all of them.
- A real tmux client over a PTY, attached to a hidden grouped session with its
  status line off. tmux would encode input exactly as for a desktop terminal,
  but a split window shows whole, so the Agent gets a fraction of the screen.
- Showing the window at the desktop's size (`ignore-size`) and letting the
  device scale and pan it. It leaves the desktop alone but needs a terminal view
  with a grid fixed by the remote side, which no other Attach has.
- An Agent that leaves a shell behind when it exits, as tmux users often have
  it. A tmux Agent would then end differently from a herdr-core one.
- Passing the terminal view's bytes through with `send-keys -H`. No decoding,
  but the view's keyboard mode would have to follow the Pane's. An Attach
  opened after the program asked for its mode never sees the request, tmux
  shows the mode only from 3.5, and programs would get keys the user's
  `extended-keys` setting withholds.
- Sending a key tmux cannot encode as its nearest legacy key, such as
  Shift+Enter as Enter. It matches what a 3.7 desktop terminal sends, but
  submits a prompt the user meant to continue.

## Consequences

- A title a program sets can reach the Console up to five seconds late,
  unless something else changes first. A pane whose title is the host name,
  whoever set it, reads as untitled. tmux gives a pane the host name only when
  it creates the pane, so after the Host's name changes, a pane made before
  keeps the old name as its title and shows it until a program sets another.
- Under `set -wg automatic-rename off` every window reads as named, so each
  Terminal row leads with its window's name, the command it started with.
- While a device shows a Pane, the desktop sees that window at the device's
  size where its own terminal is larger, and a window no other client shows
  keeps the device's size until one does. Because tmux sends no control-mode
  notification when another client's terminal resizes, under `window-size
  largest` a desktop client that shrinks below the window without detaching or
  changing windows is not re-clamped until the next `%layout-change` on that
  window, `%client-session-changed`, `%client-detached`,
  `%session-window-changed` or device placement sync.
- Heeler's sessions, one per Attach with one window each, show in `tmux ls`,
  in `choose-tree` and to tools that save and restore sessions, and its control
  clients show in `list-clients`. While every `heeler-attach-*` session has its
  control client attached, the user's own sessions read as before and a bare
  `tmux attach` picks one of the user's unattached sessions. With
  `destroy-unattached off`, however, a Host-side `SIGKILL` of the wrapper shell,
  the feeder and `tmux -C` together leaves an unattached `heeler-attach-*`
  session (keeping the server alive): that leftover stays in `tmux ls` until it
  is killed, and while it exists a bare `tmux attach` may pick it (stories 85
  and 86). Cleanup runs once per connection and server instance once it succeeds
  (retrying a failed cleanup exec on later inventories up to a small bound so it
  never loops), so leftovers created later during that connection by another
  device's `SIGKILL` wait for the next connection. Each cleanup kill re-checks at
  run time with `if-shell -F` on the session id (`$n`), gating on the server
  instance (`#{pid}:#{start_time}`), `#{session_attached} == 0`, and non-empty
  `@heeler-attach` (never by session name prefix alone). After the brief
  pre-cleanup pause, one narrow race remains: another device's Attach session is
  unattached for tens of milliseconds between `new-session` and `tmux -C`
  attaching; a cleanup kill landing in that window ends that Attach session, so
  that device's Attach fails and is retried, and no user session or window is
  lost. Upstream tmux 3.3a–3.7b can
  still crash or abort the server if a Host-local signal kills only the stdin
  feeder so `tmux -C` sees raw stdin EOF while remaining alive on a streaming
  pane with queued output blocks, or if a non-Heeler `tmux -C` client detaches
  under `destroy-unattached on`.
- (Updated 2026-11-29.) The loop's lines are the connection's heartbeat.
  While it follows the server, the health check, which is the keepalive's ask
  of the server and the one on a return to the foreground or when another
  Server of the Host loses its connection (ADR 0058), lets the stored paths'
  probe answer within 30 seconds instead of its own 14. Unanswered after 15
  seconds it reads Connection slow… and pauses input, and an answer that
  comes later returns without a reconnect. Once 12 seconds pass with no line
  from the loop, counted from the later of the last line and the check's
  start, the check fails as timed out and the SSH connection is dialled
  again. The loop prints at least every five asks, about five seconds, so the
  window is two of those periods with two seconds to spare, and a dead link
  drops sooner than under the probe's own bound. Counting from the check's
  start keeps a return to the foreground, whose last line can be old, from
  failing at once. A snapshot counts as a line once its end arrives, so a
  link too slow to bring one within 12 seconds of the last line during a
  check is dropped. Without a running loop there is no heartbeat, so the
  check keeps the probe's own bound and never reads Connection slow…, and
  once the loop ends during a check, the check waits on the probe's deadline
  alone. A check after a network
  change gives up after three seconds whatever arrives, and a second network
  change joins a check that already ends sooner.
- Inventory lags by up to a second. The Host spends about 1.8% of one core per
  60 Panes on macOS while the app is in the foreground, and more Panes cost
  more; Linux has not been measured.
- One agent that replaces another in a Pane within a second, without a status
  naming it, keeps the first one's identity until its foreground command
  changes.
- Before tmux 3.7, a multi-line Send to an agent that turned bracketed paste off
  before the Attach began can submit its lines one by one.
- A key with no legacy encoding, such as Shift+Enter, Ctrl+Tab or Ctrl with a
  digit, does nothing from Heeler while `#{pane_key_mode}` reads `VT10x`:
  always under tmux's default `extended-keys off`, and under `on` until the
  program asks for modifyOtherKeys, which Codex and Grok Build never do. It does
  nothing at all before tmux 3.5, where a desktop terminal's can still reach a
  program that asked for it. A new line in an agent's prompt then takes Ctrl+J,
  or Option+Enter outside Pi. Ctrl+Space and Ctrl with `@ [ \ ] ^ _ ? /` are
  legacy keys and work in every mode, but Ctrl+@, Ctrl+[ and Ctrl+? reach the
  program as Ctrl+Space, Escape and Backspace even where it asked for a
  protocol that tells them apart, as a desktop terminal's control bytes do.
- While a Pane is in a tmux mode, a drag or Message Jump sends nothing, and
  Message Jump's Newer can show though the Pane did not scroll. A report goes
  to the Pane whatever `mouse` and `focus-events` say, where a desktop terminal
  reaches the program only with `mouse` on and focus only with `focus-events`
  on. Under `synchronize-panes` it is copied to the window's other Panes, as
  keys are. A wheel report is aimed by the size of the last paint, so one sent
  while the desktop shrinks the Pane, before the repaint that follows, can land
  past the new edge.
  Only wheel reports are aimed: a tap past the Pane's edge, and SGR reports in
  pixels, go as the view wrote them.
- A bracketed paste whose end marker never comes takes what is typed after it
  as pasted text, sent once 1 MiB has gathered; what is held when the Attach
  ends is dropped.
- Input was measured on macOS only, against tmux 3.3a and 3.7b, with a pty
  writing xterm's encodings in place of a real desktop terminal, and with agent
  programs on a mock model under 3.7b. tmux 3.4 to 3.6, Linux, and reading the
  terminal view's bytes back into keys are untested.
