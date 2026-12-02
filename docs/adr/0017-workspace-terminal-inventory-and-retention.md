---
status: accepted
---

# Workspace terminals share a bounded attach lifetime

## Current routing

The original Agent-only Console navigation below has been superseded by the
Agents and Terminals lists defined in [CONTEXT.md](../../CONTEXT.md).
`ConsoleView` exposes both lists; on iPad they share the sidebar's list switch.
The five-terminal retention, inventory, and explicit-takeover contracts in this
ADR remain current. Native Windows extends the channel/platform path through
[ADR 0018](0018-native-windows-hosts.md).

For implementation owners and tests, follow the
[source map](../agents/navigation.md#connection-input-and-terminals).

## Original navigation decision

Issue #333 makes every Pane discoverable as a Workspace Terminal, including
panes running Agents. Agent detail has a Workspace drawer docked to the
terminal's trailing edge: a handle that expands in place, so navigation
costs the output neither width nor height.
The drawer lists the inventory grouped by Host, then Workspace. The Console
home keeps its Agent list only: a Terminals switch there was built and then
removed, because the Console is the Agent overview and the inventory belongs
next to the terminal being read. Agent panes route to Agent detail, preserving
Composer, notification and Agent actions; ordinary panes route to the
interactive Shell Terminal. Listing never opens a PTY.

The authoritative inventory comes from `session.snapshot.panes`, joined with
its tabs and workspaces. Membership events refresh it; `pane.updated` applies
title and directory changes locally instead of making terminal-title traffic
an RPC resnapshot loop. A reconnect discards the old inventory and reconciles
against a snapshot from the new connection. Pane ids remain opaque.

## Five retained terminals per Host

The user explicitly requested lazy connections that survive switching, with
a five-minute idle expiry and a bounded number of terminal connections per
Host. This supersedes ADR 0011 and ADR 0015's single live terminal
constraint. The bound started at three and was raised to five once switching
among a Workspace's Agents and shells kept evicting the one just left: a
retained attach shares the Host's single SSH connection, so it costs no
extra radio wakeups, its offscreen surface is not drawn, and an
alternate-screen Agent keeps no scrollback, which leaves sshd's session
budget as the binding limit.

Agent and shell owners share one retention budget, keyed by Host and terminal
id. Admission evicts the least recently viewed idle terminal and awaits its
channel teardown before opening the next. A terminal displayed in a window
is protected from eviction; if all five are displayed, opening another fails
with an actionable message. Idle expiry only detaches the client. It never
closes the remote Pane or terminates its processes.

Update (2026-11-30, #918): Herdr TUI direct attach (`herdr agent attach`,
`herdr terminal attach`, and native Windows `herdr terminal session control`)
holds the server's `direct_attach_resize_locks` and `terminal_attach_owners`
until the client disconnects, with no protocol message to yield sizing while
attached (verified against herdr `v0.9.5`). Retaining an off-screen Herdr TUI
attach therefore kept the phone's viewport size on the remote pane and cut off
desktop clients for up to five minutes. Herdr TUI Hosts now set
`HostCapabilities.retainsHiddenTerminals = false`: leaving an Agent or Shell
Terminal (including switching to Chat, opening Changes, or stepping back to the
list) detaches the direct attach immediately instead of waiting for idle expiry,
while serializing any immediate reopen behind its teardown. herdr-core, tmux,
and Rex release focus or size ownership when hidden and keep off-screen
retention unchanged.

Each retained connection keeps its Ghostty surface, so output arriving while
offscreen updates the same emulator and scrollback. Deselecting clears input,
paste and view callbacks; showing it again rebinds them. A replacement feed
gets a new surface. Suspension, Host removal and obsolete connection
generations reclaim retained work. UI ownership prevents one UIKit surface
being displayed in two windows simultaneously.

The SSH session admission budget allows five attach PTYs and four ordinary
exec/SFTP sessions, leaving headroom under sshd's default ten session
channels; ordinary sessions are one-shot commands that rarely overlap.
Forwarding retains its separate eight ordinary channels plus one events
channel. EventsSession serializes attaches to the same target but admits
different targets concurrently. The SSH driver and its native continuation
serialization remain unchanged.

## Existing terminals and explicit takeover

Open Terminal prefers existing shell panes in the Agent's Workspace: one
opens directly, multiple offer a choice, and creation is the fallback. A
successful creation is remembered before inventory refresh, so a failed
refresh retries discovery without creating another tab.
Where the detail is pushed over the list (iPhone, or a compact iPad
window), the terminal Open Terminal opens is pushed over the Agent, so Back
returns to its Chat or terminal; beside a list, the list selects it. The Agent's surface
leaves and rejoins its Attach around that push as it does around Changes.
The pushed terminal does not count as presenting the Agent: its in-app
banners show, and a notification landing on it pops back to the Agent.
The Console holds the pushed route, so a detail remounted by a size-class
change keeps it, and a detail that comes to stand beside its list hands the
terminal to the list.

Existing ordinary terminals attach without `--takeover`. If an attach ends,
the user can reattach or explicitly Take Over another client's attachment.
Agent attaches preserve their existing takeover behavior. Back detaches only
after retention expires or admission evicts the idle connection. Close Terminal
is a separate confirmed `pane.close` action, affecting that Pane, not its
siblings in the same tab.

## Verification boundary

Behavior tests cover inventory convergence, lazy admission, mixed Agent/shell
LRU eviction, cancellation, idle expiry and renderer reuse. UI hosting tests
cover the drawer and list controls. Real SSH and physical-device behavior require
their own runs; these tests do not constitute live herdr or device evidence.
