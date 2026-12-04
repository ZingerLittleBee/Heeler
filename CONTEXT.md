# Heeler

A native iOS agent console for Herdr TUI, herdr-core, tmux and Rex. One context: the app. Unqualified "herdr" here means Herdr TUI. Terms owned by a server keep that server's meaning; this glossary pins how we use them client-side.

## Language

**Host**:
A remote machine reachable over SSH. The unit a user adds, names, and authenticates against. It is reached on one or more Routes, and its host key is trusted once for all of them. A Host lists its Servers, and the ones switched on are what this device connects to; a Host may have none on (ADR 0047). Host detail is the Host's page: its Servers with a switch each, its Routes with the state of its connection and its Reconnect, and its account.
_Avoid_: server, machine, connection

**Server**:
One thing on a Host that holds Agents or Terminals: a Herdr TUI session, a
herdr-core session, a tmux server, or a Rex server (one per Host at most). Each
is on or off on this device, by its switch in Host detail. One that is on has
its own connection, on the Route its Host's connections share (ADR 0058), its
own Agents, Terminals, notifications and settings, and its own page under Host
detail, which says nothing of the connection. A look at the Host finds its
Servers; ones found after the Host was added arrive off. In code, and wherever
this glossary says "a herdr-core Host", "a tmux Host" or "a Rex Host", the
thing meant is one Server that is on: the catalog still stores one `Host` record for each (ADR
0047).
_Avoid_: service, backend, instance

**Server Kind**:
Which kind a Server is: Herdr TUI (the original herdr server), herdr-core (the
vendor's headless terminal runtime, `hc`), a tmux server, or a Rex server. Rex
is offered in every build (ADR 0049). They
share no Agents. A herdr-core Server whose core also serves the Herdr desktop
app is still herdr-core; the app's organization is data it carries, not
another kind. A Server keeps its kind: neither a connection nor an edit
changes it, and turning it off and on again makes a new record (ADRs 0031 and
0047). A Pairing Code always adds a Herdr TUI Server; herdr-core and tmux
Servers are found by a look or turned on by name, and a Rex Server only by a
look.
_Avoid_: backend, server type, flavor

**Rex Host**:
A Host's Rex Server that is on: one Rex server on macOS or Linux, found by the
Unix socket it listens on and stored with that socket's path, or on native
Windows, found by its named pipe and stored with the pipe's address, which
each channel reaches through Rex's stdio bridge. A look lists it
running where the socket is there, and not running where Rex is installed
without one; turned on then, it connects once the user starts Rex, since
Heeler never starts the server and never runs the `rex` command-line tool to
find it. A terminal running a known agent program is an Agent with its Agent
Status, and the others are Terminals (ADR 0054). Its Agents open the Agent
detail, with Chat for the programs its Host system can verify. An Agent
whose program reports no owned status reads Unknown. Open its terminal to
interrupt or answer a prompt. Attachments are staged over the Host's SSH
connection. Pi and Oh My Pi identify their conversations through Heeler's
extension in the Agent's extension folder. The user can install the Droid
hook for a running Droid from Chat (ADR 0056).
New Terminal starts a shell in a background window or a new session. New
Agent can start a named block in an existing Workspace or a new Workspace,
and on macOS and Linux in a new linked Git worktree. A Workspace name is a Rex
session label. An Agent management name is its block label. The terminal's
title and the conversation's title belong to the running program.
Every build offers it (ADR 0049). One control connection follows the whole server: every session's
terminals, kept current by Rex's events and read again after any new
connection. Another server instance on the socket is another server, as
with tmux, unless it restored the last one's sessions: one that sees the same
files and lists one of them continues the server (ADR 0050). A Rex Host's
terminals open from the server's own redraw, and their size is asked for
(ADR 0051). They take input from their
first paint, one request at a time on the control connection, never sent
twice (ADR 0052). A terminal Heeler shows takes its size for this screen on
its own, once per showing, and gives it back once the view stops showing it;
one whose size another device took meanwhile, or whose take did not go
through, says so and fits only when the user taps to fit it to the screen
(ADR 0053).
_Avoid_: Rex session (for the Host), Rex app (for the server)

**Detached Tab**:
The Tab, named Detached, that a Rex session's detached terminals share: the
terminal blocks that belong to the session but to none of its windows. They
are still the user's terminals, so the Console lists them after the session's
windows instead of leaving them out (ADR 0050).
_Avoid_: Detached Terminal, hidden terminal, orphan

**tmux server**:
The tmux server a tmux Host targets, on macOS or Linux, named by its socket
name (`default` unless the user names another). Connecting reaches only a
server that is already running. On a Linux Host with none, New Workspace starts
one as the user's own login shell would; a macOS Host waits for the user to
start tmux on the Mac. Never called a session: on tmux a session is a
Workspace.
_Avoid_: session, tmux session (for the server), socket (alone)

**Herdr desktop app**:
The vendor's desktop client that runs on herdr-core. It shows a core's
Terminals in its own spaces, tabs and panes, and shows any Terminal labeled
into one of them. Not to be confused with a desktop app that bundles its own
Herdr TUI, which is a Herdr Endpoint.
_Avoid_: herdr-app (its executable), desktop (alone)

**Route**:
One way to reach a Host: an address and port, optionally resolved from a Jump
Host, with the first hop optionally carried by an Overlay Network. A Host lists
its Routes in order; the first is its primary Route, the address shown for it.
A Host's connections hold one Route. The first to dial races the Host's Routes
and keeps the first that reaches the Host, Routes over the device's own network
a moment ahead of the rest, and the Host's other Servers follow it. No rule
picks a Route by Wi-Fi name or location (ADR 0022). A Host on a Route through
an Overlay Network or a Jump Host moves to a direct Route that comes into
reach, when the device's network changes or the app returns (ADR 0058). A Route
that reaches a machine presenting another key fails; it is not the Host.
_Avoid_: path, connection, profile

**Jump Host**:
An SSH endpoint that forwards a Host connection when the Host is not directly
reachable from the device. The Host's address and port are resolved from the
Jump Host, normally through a loopback-only reverse tunnel. The app authenticates
and verifies host keys independently at both hops. A Jump Host belongs to one
Route; other Routes of the same Host may reach it without one.
_Avoid_: bastion, proxy server

**Overlay Network**:
A Tailscale, ZeroTier, or EasyTier network, or a tailcat tunnel, the user
configures in Settings, which Heeler joins with a node running inside the
app. It is not a system VPN and carries nothing but Heeler's own
connections. A Route that names one dials
its first hop through it: the Host itself, or its Jump Host when one is set,
addressed by its overlay IP or name. Only the byte stream changes; SSH
authentication, host-key trust, and every channel are the same as a direct
connection (ADR 0021). Its secrets stay in the Keychain, and its node runs
only while the app does. EasyTier networks each run as an instance of their
own, side by side; ZeroTier networks share one device identity. A tailcat
tunnel is the one kind with a single peer, the machine running
`tailcat serve`: its address is the whole configuration and the credential,
and a Route names that machine by a label Heeler derives from the network
(ADR 0061).
_Avoid_: VPN, tunnel, tailnet (for the general term)

**Config Server**:
An EasyTier web console that assigns EasyTier networks to a device instead
of the user typing each network's name, secret, and peers. The device
identifies itself with the console's user name and a Machine ID Heeler
keeps; the server knows the network secrets and chooses the peers. One
Config Server is one Overlay Network however many networks it assigns (up
to eight); a Host on it reaches the assigned network its address or name is
on.
_Avoid_: web client, cloud config

**Planet** and **Moon**:
ZeroTier root definitions. A ZeroTier Overlay Network's Planet is the set of
root servers it relies on — ZeroTier's own unless the user imports a custom
planet file for that network's self-hosted roots. Each network has its own;
networks with different planets run side by side (the node joins every
network's roots, so lookups may reach any of them). A Moon is an extra root a
single ZeroTier network orbits, named by its world ID and seed.
_Avoid_: root server (for the setting), orbit (as a noun)

**Device Key**:
The device's SSH identity: an Ed25519 keypair generated on this device. The private key never leaves the Keychain; the public half is what a Host authorizes.
_Avoid_: app key, client key

**RSA Key**:
The device's alternative SSH identity for a Host that requires RSA-SHA2-512:
one 3072-bit RSA keypair generated on this device and shared by every Host
configured for this method. Its private half stays in the Keychain; the user
registers its OpenSSH public-key line wherever each Host accepts SSH identities.
Rotating it requires updating every such Host, including both machines when a
Jump Host is configured.
_Avoid_: gateway key, provider key, legacy RSA

**Pairing**:
The full new-device ceremony: scan a Pairing Code, connect with its Bootstrap Key, complete Enrollment, then reconnect with the Device Key. Success ends on Add Host's last step, which lists the machine's Servers and saves the Host with the ones the user checks; nothing is persisted before that. A code with a Herdr Endpoint names its one Server instead, and its Host is persisted by the ceremony.
_Avoid_: scan to connect, binding

**Pairing Code**:
The versioned pairing payload (candidate addresses, host key fingerprint, Bootstrap Key, expiry). The pairing plugin produces version 1, or version 2 for a herdr outside the user's config home; version 2, also produced by an app that bundles its own herdr, carries a Herdr Endpoint. `heeler-pair`, the command for a machine without herdr, produces version 3, a machine code: a version 1 payload that names no Server. The QR image is just its rendering.
_Avoid_: QR code, invite

**Machine code**:
A Pairing Code version 3, shown by `heeler-pair` outside any server. It says nothing of what the machine runs, where a code from the pairing plugin vouches for a running Herdr TUI.
_Avoid_: CLI code, generic code

**Herdr Endpoint**:
A Host's own herdr instance outside the user's config home, such as one bundled in a desktop app: the absolute path of its API socket and of a launcher that behaves as `herdr` for it. Carried by a Pairing Code v2 and stored on the Host; a Host with one never uses the home-relative session socket or the `herdr` on the SSH PATH.
_Avoid_: custom socket, herdr path

**Bootstrap Key**:
A single-use, TTL-bound Ed25519 keypair carried inside a Pairing Code. Its authorized_keys line is restricted to a forced command that can only perform Enrollment; it is destroyed on success or expiry.
_Avoid_: temp key, one-time password

**Enrollment**:
The server-side step of Pairing: the forced command appends the Device Key's public key to authorized_keys. Distinct from Pairing as a whole — failure copy must say which step failed.
_Avoid_: install key, authorization

**Agent**:
A coding agent process (claude, codex, ...) running in a Pane or a Terminal. The primary object of the app. On Herdr TUI it is what herdr's detection reports. On herdr-core it is the foreground program of a Terminal while that program is a known agent program, or any program but a shell while the Terminal carries a Program Status from a program Heeler does not know. A status from a known program counts only while that program holds the foreground, and a shell in the foreground ends the Agent, whatever was reported last. On native Windows, whose foreground stays the Terminal's first process, a `-NoExit` PowerShell counts as that shell while the Terminal's title is that PowerShell's own path. On tmux it is the foreground program of a Pane while that program is a known agent program; a shell in the foreground ends the Agent, and a Pane whose program has exited hosts none. On Rex it is the foreground program of a terminal while that program is a known agent program, read by the same rule; a report alone never makes one (ADR 0054).
_Avoid_: bot, task, session

**Staged Image**:
A user-selected image that exists on a Host at a remote path, whether or not the Agent has accepted it into a prompt.
_Avoid_: attachment, uploaded image

**Staged File**:
A user-selected file, or the conversation record of a Hand Off, that exists on a Host at a remote path, whether or not the Agent has used it from a prompt.
_Avoid_: attachment, uploaded file

**Image Attachment**:
A Staged Image that the Agent has accepted into its current prompt as image input.
_Avoid_: staged image, image path

**Add**:
The Composer action that prepares one selected image or file, creates a Staged
Image or Staged File, and inserts its Host path into the local draft without
submitting it. The action does not assert that the Agent accepted an Image
Attachment or used a Staged File.
_Avoid_: attach image, send image, upload image

**Agent Status**:
The state of an Agent: Idle, Working, Blocked, Done, Error, or Unknown. On Herdr TUI it is herdr's detection, and Done is herdr's unseen completion. On herdr-core it follows the Agent's Program Status, Unknown until the Agent reports one, except Done: the Agent finished a turn this device was not showing, since it last opened it, and now reports idle or done; opening it clears Done on this device only. A turn finishes when the Agent goes from working to done, or, for a program not known to report done, from working to idle (ADR 0033). On tmux it follows the Program Status recorded on the Agent's Pane the same way, Done included; whatever records it also counts finished turns, so a turn that starts and finishes between two looks is still a finished turn. For Antigravity CLI (whose `PreInvocation` hook reports Idle once a foreground turn replies or parks on `swarm_wait` even while Subagents, Workflows, Swarm task workers, or non-daemon background commands continue running) and Claude Code (whose Host status reports Idle or Done once a foreground turn finishes even while Subagents, teammates, Workflows, background commands, or Monitors continue running), Heeler presents Idle or Done as Working while a live connected read (backed by the Transcript and its side files or screen checks) confirms non-stale running work, without replacing Chat's underlying foreground activity. On Rex it follows the terminal's Program Status while the foreground that held the terminal when it was reported still holds it, and is Unknown otherwise, Done included; Rex keeps no turn count, so a finished turn is the report that ended it, and the connection that hears the reports counts the turns that end (ADR 0054). A Claude Code there keeps reporting working after its turn ended while commands it put in the background still run; Heeler reads that report as done, so the turn counts as finished. Blocked means the agent is waiting for human input; Error, herdr-core, tmux and Rex only, shares Blocked's place in sort order and notifications.
_Avoid_: agent state, activity

**Program Status**:
What a program reports about itself: idle, working, done, blocked or error,
with optional detail. It is never inferred from the screen, and a program that
never reports has none. In a herdr-core Terminal it arrives through OSC 7501,
and the core keeps a program's last report after that program exits, for as
long as its Terminal runs on. On tmux, Heeler records it on the Pane in the
same words, from its Claude Code hooks, its Pi and Oh My Pi extensions, or the
OSC 7501 reports other programs make in their output. A Rex server keeps it
per terminal from OSC 7501 too, with the terminal's foreground process at the
time of the report, and keeps idle, done and error reports after their program
exits.
_Avoid_: detected status, agent state

**Status Badge**:
The Agent Status in its colored capsule, a field (`status_badge`) only a Row
Slot's right side holds. The Status Ring already shows the status, so a row
shows the capsule only where its layout adds it. The `status` field is the
same status as plain text.
_Avoid_: status chip, status pill

**Pane**:
The unit of terminal real estate in a Tab. A Pane hosts either an Agent or an
ordinary shell — a workspace's root pane starts as a shell. Used as an address
(`pane_id`), never as a layout concept in this app. On Herdr TUI it is herdr's
pane; on herdr-core each Terminal is one Pane, addressed by the Terminal's
address; on tmux it is tmux's pane, whose address holds for one run of the tmux
server: after a restart its Panes are new, even where tmux reuses an id. On
Rex it is a terminal block, addressed by its session and block; blocks that
are not terminals are not Panes.
_Avoid_: window, tile

**Tab**:
An ordered member of a Workspace that holds one or more Panes. On Herdr TUI it
is herdr's tab. On herdr-core it is a Herdr desktop tab, or, in a derived
Workspace, one Terminal's own Tab. A Terminal without desktop labels started
from inside another, such as a subagent, joins that Terminal's Tab as another
Pane. On tmux it is a tmux window. On Rex it is a Rex window, its Panes in
reading order, tiled before floating; a session's detached terminals share
its Detached Tab.
_Avoid_: window, page

**Terminal**:
herdr-core's unit: one program the core runs in its own pseudo-terminal and
keeps alive with or without viewers. The app shows each Terminal as a Pane. A
Terminal hosts either an Agent or an ordinary program. Its address is an opaque
string the core never reuses. A Terminal whose program has exited stays in the
core until removed; the Console hides it, and an Agent detail open on it says
it ended. A kept Terminal is one the core restores when its program is lost
rather than exited, as when the machine restarts: it comes back as a fresh
shell at the same address, and until then shows as restarting and hosts no
Agent. Closing a Terminal ends it for good, kept or not. Only the Host's own core's Terminals are shown, not those it reaches on
other machines. An Agent Heeler starts on herdr-core ends its Terminal when it
exits, instead of leaving a shell (ADR 0032).
_Avoid_: pane (for the core's record), session

**Template**:
An agent role saved on a herdr-core Host: a command, an optional first
message, and optionally the keys that submit a message to it and stop it. New
Agent there offers the Host's Templates beside Heeler's agent list, and a
Terminal started from a Template keeps its keys.
_Avoid_: preset, profile

**Workspace**:
The unit that groups Tabs and Panes around one working directory. On Herdr TUI
it is herdr's workspace. herdr-core has none of its own: a Terminal labeled
into a Herdr desktop space belongs to that space, named and ordered as the
desktop app shows it, or, before any desktop app has named it, after its first
Terminal's checkout folder as the desktop app would; any other Terminal belongs
to a derived Workspace of the Terminals launched in its directory. A Terminal
without desktop labels started from inside another joins that Terminal's
Workspace. Heeler keeps no organization of its own: a Workspace it creates on
herdr-core, and a Tab it adds to a desktop space, carry the desktop app's
labels, while a Terminal it opens in a derived Workspace carries none (ADR
0032). On herdr-core only a Workspace the desktop app shows can be renamed, and
only while that app runs on the Host; a derived Workspace has no name of its
own. On tmux it is a tmux session, named and ordered as tmux shows it, and
Heeler keeps no organization of its own there either; a window several
sessions share, grouped or linked, shows once, under the one with the lowest
id, and the sessions Heeler keeps for showing Panes are not Workspaces. On
Rex it is a Rex session, named and ordered as Rex shows it; one with no
terminal is not listed. New
Agent can start in an existing Workspace, a new Worktree of one, a new
Worktree of a remote directory's repository, or a
new Workspace opened at a remote directory. The id is an opaque string.
_Avoid_: project, folder, window, space (the desktop app's word)

**Worktree**:
A fresh git checkout of a workspace's repository, opened as its own workspace
so a new Agent starts on a clean copy of the code. On Herdr TUI herdr creates
it, opened as a new Workspace named after the branch; the branch defaults to
herdr's generated `worktree/<name>` off HEAD;
removing the Worktree deletes the checkout and closes its workspace, but the
branch survives. Snapshot worktree metadata also describes the main checkout;
only `is_linked_worktree` makes a workspace eligible for linked-Worktree
removal. On herdr-core Heeler creates it as the Herdr desktop app does, on a
branch the user names, at `~/.herdr/worktrees/<repository>/<branch>`, and
opens a new Workspace there; removing it first ends that Workspace's
Terminals, and the branch survives. On tmux Heeler creates it the same way at
`~/.heeler/worktrees/<repository>/<branch>`, opened as a new Workspace named
after the branch, numbered when that name is taken; removing it first ends that
Workspace's Panes, never those of a Workspace that only shares its name.
A new branch starts from the Workspace's HEAD, except when New Agent opens from
a pull request or an issue: then it starts from the pull request's head commit,
or the repository's default branch, fetched first, and a pull request's own
branch is made or moved forward to it.
_Avoid_: sandbox, branch copy, checkout folder

**Checkout**:
A git working tree on a Host: a repository's main checkout or one of its linked
Worktrees. An Agent's Checkout is the one containing the Agent's directory; a
directory outside any repository has none, even when repositories sit below it.
_Avoid_: repository, repo, project

**Changes**:
A Checkout's uncommitted difference against its HEAD (staged, unstaged, and
untracked files) as last read from the Host, beside the Checkout's latest
commit. Opened from an Agent but owned by the Checkout, so every Agent in the
same Checkout shows the same Changes, never "what this Agent changed". Viewing
Changes never modifies the Checkout.
_Avoid_: diff, source control, Agent's changes, project changes

**Commit History**:
The commits reachable from a Checkout's HEAD, newest first, as read from the
Host and shown beside its Changes. Heeler lists at most the latest 500. A
commit opens to its message and the files it changed against its first
parent. Reading Commit History never modifies the Checkout.
_Avoid_: log, timeline, Agent's commits

**Files**:
A read-only look at the folders and files on an Agent's Host, opened from
Agent detail and starting in the Agent's directory. It belongs to the Host, as
Changes belongs to the Checkout: it shows whatever the Host's account can
read, never "the files this Agent made", and marks an item changed in the last
ten minutes without saying who changed it. Viewing Files never changes the
Host. A file opened in a viewer, shared or saved is first copied to this
device, and the copy is kept so the same version of the file opens again
without a download, for up to 7 days since last opened, until every Agent
that opened it is closed or its saved Chat removed (ADR 0059).
_Avoid_: file manager, SFTP browser, downloads, Agent's files

**Port Preview**:
A sheet that shows a page a program serves on a Host's own loopback interface,
its `localhost`, opened from a link to such a page in Chat or a terminal, or
from Ports. It belongs to the Host, as Files does: it reaches any loopback
port the Host's account can connect to, never "this Agent's server". Its
pages travel over an SSH connection the preview dials for itself. While the
sheet is open, Heeler listens on a page's port on this device, where the
page's web view looks for `localhost`, and carries each connection to the
same port on the Host. Nothing is installed or left listening on the Host,
and the connection and the pages' website data go when the sheet closes
(ADR 0062).
_Avoid_: port forwarding, tunnel, port mapping, in-app browser

**Ports**:
The list in Port Preview of the TCP ports that programs on the Host listen on
where its `localhost` reaches them, the ports of programs working in the
Agent's or terminal's directory first. Read when the list is shown and again
when asked, never watched (ADR 0062).
_Avoid_: port scan, forwarded ports, services

**Console**:
The native dashboard surface, split into Agents, Terminals, GitHub, Usage, Hosts, and Settings tabs. GitHub and Usage each have a switch in Settings, Usage's on its own page beside a page per Host that can leave that Host out; with both on, Settings leaves the tab bar and opens from the Hosts tab (ADR 0065). The two lists share one Host filter, which an open Agent's switcher follows while keeping that Agent's own chip, and each hides its own search field until pulled down. Agents lists Agents across Hosts as a flat list or collapsible sections By Host or By Workspace, opening Agent detail. Both lists name a row's, a card's and a section's Host alone, never its Server; By Host has one section per Host, in the Hosts tab's order, holding all its Servers' items, and leaves out a Host with nothing to list, say or offer, as a connected Rex Host can be (ADR 0047). Workspace sections are scoped to their Server, under its Host's name, and ordered by their first Agent in the existing priority order; Agents keep their relative order within each section. A linked-worktree Workspace nests under the first main-checkout Workspace of the same repository on its Host (a collapsed parent counts its worktrees' Agents), and stays top-level when that Host has no such Workspace with Agents. Until a snapshot proves a Host's Agents, its saved Chat entries are placed by the Workspace structure its last snapshot reported, so its cards keep the shape they had. By Workspace draws each top-level Workspace as a card: a repository's card titles its main checkout by the branch its Agents' Changes reads found (until a read of the launch lands, the branch the last one found, saved with the Workspace structure) and each worktree by its Workspace, and rows leave the Workspace, Host, and checkout directory to the card. Presentation and collapse choices persist, and search opens matching sections without changing those choices. Terminals lists ordinary shell Panes as one card per Workspace, By Workspace or nested By Host, opening Shell Terminal. Hosts is Host management. The Console reopens the list tab it last showed. On an iPad beside its sidebar the tabs give way to the sidebar: a switch at its top between the two lists and the GitHub List and Usage when they are on, Hosts and Settings as sheets from its foot, and each list's search behind a button there.
_Avoid_: dashboard, home

**Agent Row Layout**:
The ordered rows of fields that identify an Agent in the Console and its
switcher. Each Herdr TUI Host follows its herdr plugin's fields until the user
saves that Host's own layout, which may start from a Sync from plugin copy or
from another Host's layout, applied to every Host from that Host's page; when
no plugin snapshot is available, it falls back to Heeler's own two-row default.
A Host without a plugin (herdr-core, tmux, or Rex) starts from Heeler's own
two-row default: `terminal_title_stripped` with `host` on the right on Row 1,
then `workspace` with `changes` on the right on Row 2. Fields only herdr's
plugin supplies, such as its tokens, do not apply there, and on herdr-core the
Terminal's labels are offered as fields. The Console shows at most three rows, as
three fixed Row Slots, and every Agent on a Host shares them: herdr's
per-kind `rows_by_agent` overrides are decoded but never applied. herdr's
`state_icon` never appears as a field; the Status Badge field or the Status
Ring shows the status. Heeler Pin remains independent chrome; choosing
status as a field shows it as text in the row.
_Avoid_: card template, sidebar format

**Conversation Title**:
The name owned and persisted by the Agent's current conversation, reported through
its terminal title. Rename in the More menu or Agent list edits this title through
the Agent's native controls. It is separate from herdr's restricted Agent alias.
Native generation is offered only for programs with a supported generation flow.
See [ADR 0040](docs/adr/0040-conversation-titles-use-native-agent-commands.md).

**Agent Mark**:
The mark of the program an Agent runs (its kind), which leads the Agent's row
in the Console: the program's own logo where Heeler ships one, else the first
letter of its name. A logo names the program, so beside it an Agent field that
only spells out the kind leaves a row with other fields, and rows sharing a
title get no program name after it; an initial does neither. A renamed Agent
keeps its name.
_Avoid_: harness icon, avatar, logo

**Status Ring**:
The ring around every Agent Mark in the Console, which is the Agent Status:
Working's open arc turns, Done, Blocked and Error close it in their colors, and
Idle keeps a hairline. The Status Badge and the `status` field add the status in
words only where the Agent List Fields place them.
_Avoid_: row style, status avatar

**Row Slot**:
One of the three fixed positions in an Agent Row Layout. On Herdr TUI, Row 1
and Row 2 are herdr rows: they start from herdr's sidebar fields and are what
Sync from plugin refills. On Hosts without a plugin (herdr-core, tmux, and
Rex), or when no plugin snapshot is available, Row 1 starts from
`terminal_title_stripped` and Row 2 from `workspace`; herdr-core slots also
accept the Terminal's labels.
Row 3 is Heeler's row, empty until configured, which Sync keeps.
Every slot accepts herdr fields and the Heeler-only fields herdr does not define (Host name,
Server backend `core` / `tui` / `rex` / `tmux`, Agent Status as text, working directory name, working directory path). Each slot also has a right side
that ends its line, Heeler's own, which Sync keeps and which alone can hold
the Status Badge and the Checkout's Changes totals; a field sits on one side
of a slot at most. Until a Host's layout chooses its right sides, Row 1 ends
with the Host name and Row 2 with the Changes totals.
Titles, the switcher, and Live Activities read only the left sides. Slots are
never added, moved, or deleted; an empty slot renders nothing.
_Avoid_: extra row, custom row

**Pin**:
A user-chosen Console marker on an Agent's pane slot (`hostID` + `paneID`).
Pinned agents float to the top of the Console list and the Live Activity
by recency. Pins persist locally. Herdr TUI Pins are never pruned, so a pane
id that returns after a herdr restart stays pinned. herdr-core addresses are
never reused, so a Pin goes when its Terminal is removed, and all of a Host's Pins go
when its core's identity changes.
_Avoid_: favorite, star, bookmark

**Composer**:
The local input control below the Agent's live terminal: a native draft field
that composes a message on device and delivers it in one piece. Only Voice
Input with a speech service sends anything elsewhere before delivery, and only
a recording. Its
tools keyboard sends explicit keys, including characters on its Terminal page,
directly to the Agent without editing the draft, while its Snippet and Skill
tools insert into that draft. A draft insertion edits the draft and nothing
more; delivery is a separate,
explicit act.
Authored delivery is one `agent.prompt` request, except when Agent Status is
Blocked: Send then inserts the draft into Attach without Enter, and the tools
keyboard submits or cancels. Delivered means the Host accepted the text into
the pane — whether the Agent queues or acts on it is the Agent's business,
and the Composer never claims otherwise.
On herdr-core, Send submits only while the same Agent still holds the
terminal; otherwise it submits nothing, a shell that received the text drops
it, and the Composer keeps the draft and says so. While Agent Status is
Blocked it sends nothing and says so, unlike Herdr TUI, since the dialog
would take its Enter: the tools keyboard answers first. It sends nothing to a
Terminal that has ended either. It pastes only into a terminal that
accepts a bracketed paste, and otherwise says so. A Send with no answer has an
unknown outcome and is never repeated. Stop there presses the Terminal's own
stop key. On native Windows Send pastes nothing into a Terminal whose shell can
outlive its Agent, because its foreground would not show the Agent leaving
(ADR 0035). On Rex, Send keeps those checks, in tmux's order, as requests to
the terminal's block on the control connection, one at a time with the open
terminal's input, and Stop is one Esc (ADRs 0055 and 0056).
While Agent Status is Working and the draft is blank, Send becomes Stop: the
program's Stop keys (one Esc; in Chat, two for OpenCode, whose first Esc only
arms its interrupt, or Ctrl+C in Grok Build, whose turns Esc doesn't stop),
then a wait of up to three seconds for the status to leave Working rather
than another press. The wait is per Agent, shared by Chat and the terminal.
On Herdr TUI only Chat's Stop presses Ctrl+C, after reading Grok Build's
screen; the terminal's Composer keeps Send for Grok Build. With text, Send
still delivers, so a prompt can queue behind the turn.
Composer remains the default authored-input path on Agent detail. Direct Input
is an explicit, opt-in alternative that hides the Composer card without
clearing or submitting the draft.
Chat shows the same Composer, draft and staging below the conversation. There
Send follows Chat's rules instead, while Agent Status is Blocked a Blocked
Card takes the Composer's place, and with the keyboard down the Composer folds
to its input row.
An unsent draft, and text typed into a Blocked Card's answer, stays on the
device across a relaunch or crash until it is sent, for 30 days at most. An
answer comes back only on the same question. Staged images do not.
_Avoid_: reply bar, compose bar (the shelved predecessors), input box, message box

**Attach**:
The realtime PTY stream behind Agent detail, Agent-specific. In Composer mode
it is display-only: libghostty renders the complete TUI, owns local scrollback,
and reports its grid size so the remote PTY resizes with the view, while
authored input belongs to Composer. Direct Input is the scoped exception that
lets the system keyboard type that same Attach PTY.
Delivery is one `agent.prompt` request, except when Agent Status is Blocked, in
which case Composer Send inserts the draft into Attach without Enter and the
tools keyboard submits or cancels. On herdr-core, Composer Send writes into the
Attach itself, in the checked steps the Composer describes. Only Composer's
explicit tools-keyboard controls and its Stop (and Direct Input's shortcut row
/ system Return, and on herdr-core Send's paste, its submit, and the Ctrl+C
that drops text a shell received) send terminal control sequences. The
directly interactive surface on an ordinary shell is the Shell Terminal, never
unqualified "Attach".
Chat holds no Attach: while Chat shows in its place, the Agent's Attach is
retained like any terminal the user has left, and nothing types into or
resizes it.
_Avoid_: takeover (that's herdr's flag, not our surface), connect

**Attach Link**:
An ordinary web URL observed in the terminal during one Agent detail session. It remains
available after scrolling or reconnecting, but is forgotten when the user
leaves the detail; a later session discovers whatever its terminal shows anew.
_Avoid_: recent link, visible link, link history

**Chat**:
The native conversation a Claude Code, Codex, Pi, Oh My Pi, Grok Build,
OpenCode, Antigravity CLI, Amp, Droid or Devin CLI Agent's detail can show in its terminal's place.
Most programs read from the Agent's Transcript. On POSIX Herdr TUI Hosts, Droid
follows the session UUID herdr's Droid integration reports for the pane. On macOS
and Linux herdr-core, tmux and Rex Hosts, Droid's hook identifies the session and transcript
of the foreground Droid by PID and process start. On POSIX Hosts of every
Server Kind, Amp Chat reads the thread selected in the foreground Amp terminal
through Heeler's Amp plugin. Confirm its installation in Chat, then reload
plugins in Amp. Chat sends plain text to that thread through the plugin (ADR
0066). Chat holds no Attach; its Composer and draft are the
terminal's. For transcript-backed Chat on Herdr TUI, Send is one `agent.prompt` request, made only after a screen read
shows the program's input box empty, and refused for text the program would
run rather than read. Its `/` menu offers the Agent's skills and `/compact`;
for OpenCode, only `/compact`. Chat never resends: text left in the box after
sending marks the message Not delivered. Stop presses the program's Stop keys
through `agent.send_keys`: Esc, or for OpenCode Esc twice after checking the
screen, or Ctrl+C in Grok Build once its screen shows the turn running. For
Grok Build, Chat holds a message when the Agent shows another session, and
marks one Grok Build recorded elsewhere. When OpenCode leaves the
conversation herdr reported, as after its `/new`, Chat says so and shows no
conversation. For Codex, Chat follows a conversation herdr reports only once a
Codex process in the Agent's pane holds that thread; one on Codex's shared
server holds none, so there Chat shows no conversation (ADR 0068).
On herdr-core no server names the conversation. Chat takes it from what the
Host shows about the Agent's own process, or from the user's one-time choice
among the candidates it lists, and when it can do neither it says so and how to
fix it; it never guesses (ADR 0034). There its Send, Stop and Blocked Card
answers keep the rules above, but type through an attach of Chat's own, open
only for that action, that keeps the Terminal's size, with the Composer's checked
steps, and read the
screen from an observing attach's first paint (ADR 0035).
On Rex, for every program above on macOS and Linux (on native Windows, Claude
Code, Grok Build, Pi and Oh My Pi), Chat binds the conversation as on herdr-core, from what
the Host's SSH connection reads
about the foreground process Rex names, and keeps a choice on this device. A
Pi or Oh My Pi there is bound from a file Heeler's extension keeps for its
process, where a label holds it on herdr-core. Its Send, Stop and
Blocked Card answers are requests to the terminal's block on the control
connection, never a terminal of Chat's own, and it reads the screen from the
server's text of it, treating one whose shape is not certain as no screen
(ADRs 0055 and 0056).
The choice between Chat and the terminal is app-wide, Terminal by default. Not
offered on native Windows Herdr TUI Hosts; on native Windows herdr-core Hosts,
only for the programs tested there.
_Avoid_: chat mode, conversation view, Monitor (ADR 0012's removed surface)

**Transcript**:
What an Agent's program writes on its Host as its record of the
conversation: Claude Code's session JSONL, with its subagents' files, or a
Codex rollout, or a Pi/Oh My Pi v2-v3 tree JSONL, or Grok Build's
`updates.jsonl`, or Antigravity CLI's `transcript_full.jsonl`, or, for
OpenCode, the session's rows in OpenCode's own SQLite
database, which Heeler reads with a bounded read-only query on the Host (ADR
0025). For Pi and Oh My Pi, herdr
normally names the exact absolute file path; a UUID can also locate a session
under that program's default sessions directory. For Grok Build, herdr names
the session id, whose folder Chat finds under `~/.grok/sessions`. For
Antigravity CLI, herdr names the conversation id, whose folder Chat finds
under `~/.gemini/antigravity-cli/brain`. The session
herdr reports names it; on herdr-core, the session Chat bound (ADR 0034). Heeler only reads it: the app over SFTP, or for
OpenCode by that query, keeping decoded entries, never tool output, in an
on-device cache; and the Heeler plugin on the Host itself, or on herdr-core,
tmux and Rex the Host Helper, to total Claude Code, Codex, and Antigravity CLI Token Usage (ADR 0028).
_Avoid_: log, history file, session file

**Hand Off**:
Giving one Agent's conversation to another Agent on the same Server, or to a
new one, to carry the work on (**Take Over**) or to review it (**Second
Opinion**). Heeler writes a conversation record from what Chat read of the
Transcript, without tool output or reasoning, stages it for the receiving
Agent as a Staged File, and puts a message that asks for it to be read in that
Agent's Composer. Nothing is sent: the user sends the draft. Offered for a
live Agent whose program Chat reads, on a Host that takes uploads (ADR 0060).
_Avoid_: Handoff (Apple's name for continuing a task on another device),
transfer, fork, catch-up

**Saved Conversation**:
A conversation Claude Code, Codex, Antigravity CLI, Pi, Oh My Pi, Grok Build,
OpenCode, Droid or Devin CLI recorded on a Host, in the Default Account or an
added Account, or an Amp thread this Host's Amp started, whether or not an
Agent runs it now. Its record names the directory it ran in, except
Antigravity CLI's, which keeps conversations by id alone. Amp keeps its
threads on Amp's servers. One that a live Agent on the Host already has open
is **held** by that Agent, as herdr reports, as Chat follows, or as Heeler
just resumed it until either says otherwise: Heeler opens that Agent instead
of a second one on it.
_Avoid_: session, history

**Resume Conversation**:
Starting a new Agent that continues a Saved Conversation:
`claude --resume <id>`, `codex --no-daemon resume <id>`,
`agy --conversation <id>`, `pi --session <id>`, `omp --resume <id>`,
`grok --resume <id>`, `opencode -s <id>`, `droid --resume <id>`,
`devin --process-model=in-process --resume <id>` or
`amp threads continue <id>`. Heeler lists a Host's recent Saved Conversations by
directory, at most 20 per program from the last 30 days, and starts the Agent
in the Workspace already open at the conversation's directory, or in a new
Workspace there; for Antigravity CLI, in a Workspace the user picks. Chat
follows the resumed conversation from the start, before the program reports it
(ADR 0070).
_Avoid_: restore, reopen

**Conversation Switch**:
Moving a running Agent to another of its program's conversations from Chat,
by typing the program's `/resume <id>` into a terminal whose screen shows an
empty input box. The Agent stays the same and the conversation it leaves stays
saved. Refused while the Agent works or waits on the user, or when another
Agent holds the target; not offered for Pi, OpenCode or Amp, whose own
commands only open a picker, or on native Windows Hosts (ADR 0071).
_Avoid_: resume (Resume Conversation starts a new Agent)

**Account**:
One sign-in of a harness on a Host, identified by the config directory where
that harness keeps its sign-in and Transcripts. Each Host has one **Default
Account** per harness: the directory the harness uses in herdr's own
environment, or on herdr-core in the core's. The user may add more Accounts for any harness by choosing their
directories in Settings › Agents & Accounts, the one place Accounts are kept;
Heeler may suggest directories that look like one, but counts none until the
user adds it. Usage reads the Accounts of Claude Code, Codex, and Antigravity CLI, Chat searches
every harness's Accounts for a Transcript, and Launch Presets start an Agent
in one. A harness's **Folder Variable** (such as `CLAUDE_CONFIG_DIR` or
`CODEX_HOME`) is what points it at an Account; Heeler knows some and the user
names the rest. A Host's Accounts are shared by every device. Two directories
signed in to the same login are still two Accounts, and switching logins
inside one directory stays one Account (ADR 0030, ADR 0037).
_Avoid_: profile, login, user, config dir (the directory identifies an Account;
it is not its name)

**Launch Preset**:
A named way to start an Agent, kept on the device: a harness, optionally an
Account's folder, arguments placed before the ones typed in New Agent, and
environment variables. The Account is kept as a folder, so a preset works on
every Host that has that folder and is untouched when an Account is removed
(ADR 0037).
_Avoid_: alias, profile, template

**Usage Limits**:
The windows a Claude Code, Codex, or Antigravity CLI Account may use before the service slows
or stops it, such as five hours or a week, each with the share used and when
it resets, as the service reports them for each Account on a Host. They
describe the Account, not the Host or an Agent, and are never merged across
Accounts. Claude Code's are read only when the user turns them on for that
Host; Codex's and Antigravity CLI's are on by default per Host and can be turned off (ADR 0028).
_Avoid_: quota, rate limit (in copy), plan usage, billing

**Token Usage**:
The tokens a Host's Claude Code, Codex, and Antigravity CLI Transcripts record over at most the
last 30 days, by program, Account, day, model and working directory, with the
estimated cost of those tokens at API list prices. It counts only what the
Transcripts of the Host's Accounts still hold, and is never an Account's Usage
Limits or a bill.
_Avoid_: spend, cost (alone), usage (unqualified), credits

**GitHub List**:
The pull requests, or the issues, that GitHub finds for the account gh is
signed in to on one Host, across repositories, as one list under a row of
filters: State, Person, Repository and Label, kept for each of the two on the
device. At their defaults it holds the open ones that involve the account:
pull requests the user opened or whose review is asked of them, issues
assigned to the user or opened by them. With a Repository chosen, Person
defaults to Anyone: everyone's open items there. Heeler reads it by running gh over the
Host's connection and never holds the account's token; on a Mac whose SSH
session cannot read the login keychain, gh runs once in the desktop session
instead. It is read for one Host at a time, a Host and not a Server, kept on
the device for display only at the filters' defaults, and read again when
shown stale, when a filter changes, when pulled, and on Check Again, never in
the background (ADR 0065).
_Avoid_: inbox, notifications, feed, dashboard

**GitHub Detail**:
One pull request or issue from the GitHub List, read again on its own when it
opens and on a pull: its description and newest comments, and a pull request's
branches, checks, review, changes and comment count, or an issue's labels,
assignees and comment count.
Kept in memory only; its row replaces the list's copy. Its "⋯" offers
Comment, Approve, Merge and Close, each one run of gh's own command on the
Host, sent once, between a read of the item before, which can stop it, and
one after, which says what came of it (ADR 0065).
_Avoid_: item page, PR view

**Send to Agent**:
Putting a message about a GitHub Detail's pull request or issue in a running
Agent's Composer: one sentence asking it to review, fix failing checks,
address review comments, work on, investigate or just read the item, and the
item's address. Agents of the item's Host in a checkout of its repository come
first, marked On this branch or This repository from what git says there.
Nothing is sent: the user sends the draft, as with Hand Off (ADR 0065).
_Avoid_: assign, dispatch, delegate

**Blocked Card**:
Chat's native answer to the dialog on a Blocked Agent's screen, shown in the
Composer's place. Its options come from the screen and the request's details
from the Transcript; answers go through `agent.send_keys` and
`pane.send_input`, never Attach, on herdr-core through Chat's own
attach, and on Rex through requests on the control connection (ADR 0055).
A card sends nothing once the dialog has
changed and never resends. A dialog it cannot read gets a generic card with
the Agent controls. OpenCode Blocked with no dialog on screen gets a card that
says why instead, since its prompt would act on those keys.
_Avoid_: approval sheet, permission prompt (the program's own dialog), alert

**Background Work**:
The Subagents, Workflows and background commands an Agent runs in the
background (Claude Code Subagents, teammates, Workflows, background commands
and Monitors; Antigravity CLI Subagents, Workflows and non-daemon background
commands), which Chat lists over the Composer from their launch and end
records in the Transcript and, for a Claude Code Workflow, its journal and run
file beside it, and for a teammate, its own transcript there. Claude Code records nothing that tells a server from a command
that will end, so each of its background commands is listed. Running work comes first; finished work
stays listed until the user's next prompt, and the strip over the Composer hides
once both the foreground turn and all Background Work have ended. Chat only
shows it and stops none of it. A Subagent is one background agent; a teammate
is one Claude Code spawned with a name, which waits on its mailbox when a turn
of its own ends and runs again when the Agent or another teammate messages
it, so its row reads
done between runs and running again with a fresh clock; a Workflow is
a script that runs many and is listed as one row with its agents done when its
journal records them. An Antigravity CLI native **Swarm** (`brain/<id>/.system_generated/swarm`)
leads that strip with a row of its own, the Swarm Live Bar, and opens a three-tab sheet
(Board, Members and Overview) with read-only worker sub-conversation peeks.
_Avoid_: background task, task list, jobs

**Turn**:
One prompt, command or notification and everything the Agent did in answer,
as its program records it. Chat folds a finished turn's steps behind a
"Worked for" row above its final answer, and shows two or more consecutive
tool calls as one group row; a running turn shows how long it has worked.
_Avoid_: exchange, round, step (one row within a turn)

**Shell Terminal**:
The full interactive terminal on an ordinary shell Pane, opened by Agent
detail's edge-docked Workspace drawer, the Console's Terminals list, or Open
Terminal. Open Terminal prefers an existing shell in the Workspace and creates
a tab in the Agent's launch directory only as a fallback or explicit choice.
On Herdr TUI, existing shells use direct terminal attach without takeover, and
Take Over is an explicit action when another client owns the terminal.
herdr-core has no Take Over: any viewer that is not only observing may type,
and the last one to type, resize or come into focus sets the size. tmux has no
Take Over either: while a device shows a Pane, its window takes the device's
size, no larger than a terminal of the user's showing the same window, and once
the device stops showing it tmux sizes the window by its other terminals
again. Rex has no Take Over: any viewer may type, and a terminal the device
shows takes the device's size, before its first paint as it opens and again
each time it is shown, until the view stops showing it. One whose size another
device takes while it is shown keeps that size, its lines wider than the view
wrapping at the view's width, under a notice whose Fit to Screen takes the
size back (ADR 0053). libghostty renders it, and direct keyboard
input and PTY resize go straight to the remote terminal — no Composer, no
Agent semantics, no notification routing. Where the detail is pushed over the
list (iPhone, or a compact iPad window), Open Terminal pushes it over Agent
detail, so Back returns to the Agent; otherwise it replaces Agent detail while
open.
Like Agent detail it has no title bar: the terminal runs up to the status bar,
and Back and Close Terminal sit behind the More button on its always-present
input row, headed by the terminal's title.
Loaded terminals share a limit of five connections per Host, retained for five
minutes after leaving the view. The least recently viewed idle terminal is
detached when another needs its slot; remote panes stay alive. Its Keys mode reuses the
full Terminal keyboard from Agent tools, including characters, modifiers,
symbols, and function keys, inside the measured iOS keyboard footprint.
In Text mode the input row can also show Direct Input's shortcut row (keys
only: the input row already holds Paste and More), toggled by a button
with Direct Input's glyph. It is its own app-wide preference, default
off, separate from Agent detail's input mode.
_Avoid_: Attach (that's the Agent-specific display surface), shell console,
terminal pane view

**Workspace Terminal**:
A Pane listed with its Host, Workspace, Tab title and current directory.
Includes Agent panes, which open Agent detail, and ordinary panes, which open
Shell Terminal. A detail's edge handle and the Terminals item in its top More
menu open every Tab in the current Workspace as a full-screen grid of screen
previews, read only while the grid is open, with a New Terminal button that
opens a fresh shell tab in the current pane's directory (in a herdr-core
derived Workspace, the Workspace's own directory, so the new Terminal stays in
it); the handle, like the message-jump buttons, is long-pressed to slide it
along the terminal's edge and rests where it was left;
the Console's Terminals tab shows the ordinary panes of the same inventory as
Workspace cards, By Workspace or By Host, with New Terminal on each card.
Discovery is independent of loading: only selecting a terminal opens its PTY.
_Avoid_: SSH session, tab (a Tab can contain several Workspace Terminals)

**Running Command**:
The program holding an ordinary shell Pane's foreground instead of its shell,
shown on the shell's Terminals row in the Agent's Working colors, and counted
on a collapsed Workspace or Host. The foreground is read as the Agent rule
reads it: a shell, `login` and a known agent program are none, and a command
shows once it has held the foreground for a second, so one that ends at once
never does. herdr-core and tmux word it with its arguments; Rex gives only the
program's first argument and an interpreter's script, so `make test` there
reads `make`. A Herdr TUI Host's inventory names no foreground, so its shells
show none.
_Avoid_: busy, job, process (for the row's label)

**Direct Input**:
The opt-in Agent-detail mode that hides the Composer card and routes the
system keyboard plus a compact app-owned shortcut row (Esc, Tab, Shift-Tab,
Enter) into the live Attach PTY. Its tools keyboard also exposes Skills and
Snippets, inserting their text into Attach without adding Enter. The draft
stays in `AgentComposerStore` untouched. Mode preference is app-wide, default off. Distinct from Shell
Terminal (ordinary shell, no Agent semantics) and from Terminal Keyboard (the
iOS/tools swap under Composer).
_Avoid_: Keys mode, terminal mode, raw input, Attach mode

**Terminal Keyboard**:
The two keyboard modes below Composer, swapped in place at one shared measured
height. The standard iOS keyboard edits the draft with composition,
autocorrection, dictation, and language switching. The tools keyboard replaces
it with a tabbed pad. Its controls tab pages horizontally between large Agent
controls and a full Terminal keyboard (characters, Ctrl/Alt/Shift, and function
keys), both sending directly to the pane without changing the Composer draft.
Paging and key layers always share the measured iOS keyboard height;
they never resize the dock or the Composer. Skills and Snippets insert into the
Composer draft or directly into Attach in Direct Input, without adding Enter.
The Appearance tab's font and text size change only the terminal rendering;
its theme is the app's theme for the mode in force, so Chat and the rest of
the app change with it (ADR 0042). Direct Input shows only the
full Terminal keyboard in the controls tab, without the Agent page or pager.
It reuses the same measured footprint for an optional tools dock, but its
primary shortcuts persist in an app-content
row above the Agent switcher strip rather than replacing the system keyboard.
Chat's tools dock keeps the Agent page, whose keys reach the Agent's program
through `agent.send_keys` in the order pressed, and the Skills and Snippets
tabs, which insert into the draft. It has no Terminal keyboard and no
Appearance tab.
_Avoid_: desktop keyboard, reply keyboard, Keys mode (the direct-input predecessor)

**Snippet**:
A phrase the user writes once and reuses, kept in one global set independent of
any Host or Agent. Tapping one inserts its text into the Composer draft and
nothing more; the user still delivers it. A Snippet may carry a Title: a short
name the user gives it, shown above its text wherever Snippets are listed.
_Avoid_: macro, template, shortcut, quick reply, tip

**Voice Input**:
The Composer's mic. A service that streams (On Device on iOS 26 and later,
or Volcengine's As You Speak) turns speech into text as it is heard: a
recorder outlined in red takes the input's place and shows the text after the
draft, and its Stop adds the text to the end of the draft the recording
started in, while its Send does that and sends the draft. Otherwise
a tap records and a second tap stops; the recording goes to the speech service
the user chose with their own API key, a built-in service or a Custom URL that
speaks OpenAI's `audio/transcriptions` request, and the text lands once at
that caret, with nothing sent. From the first tap until that text lands, a
recording bar with Cancel, the microphone's level, and the time covers the
controls before the mic, and Send or Stop hides, so a stray tap cannot send or
interrupt the Agent.
It is not the system keyboard's dictation, which stays available in the
standard keyboard, and its text is not a Transcript.
_Avoid_: dictation, transcription (for the feature), speech mode

**Agent Notification**:
A notification telling the user an Agent crossed a notify-worthy status boundary (Blocked, Done, and Error on herdr-core, tmux and Rex): an APNs push while backgrounded or killed, an in-app banner off the live event stream while foregrounded. Deep-links to the Agent's detail surface. By default it names the workspace, Agent kind, and status. On a Herdr TUI Host, the opt-in Detailed Alerts setting also names the tab and launch directory, which only the herdr plugin sends. Neither form uses terminal titles.
_Avoid_: alert, push message, task notification

**Push Relay**:
The developer-hosted, stateless forwarder that holds the APNs credentials and relays encrypted notification payloads from Hosts to Apple. It sees device tokens and ciphertext, never content.
_Avoid_: server, backend, push service

**Host Helper**:
Heeler's own background service on a macOS or Linux herdr-core, tmux or Rex
Host, standing in for the Heeler plugin, which none of those servers can run.
It follows the core's events, the tmux server's Panes, or the Rex server's
terminals over its control connection, to deliver Agent Notifications and
Live Activity updates through the Push Relay while the app is not running, and
serves Usage reads. It never starts a core, a tmux server or a Rex server. On tmux it also
reads the Program Status of the programs that report one only in their output. The app installs it from its own bundle over SSH, and replaces
it only with a newer version or when it is missing or damaged. With it come
Heeler's extensions for Pi and Oh My Pi, which tell Chat their session, placed
in those programs' own extension folders and removed with it (ADR 0033).
_Avoid_: daemon, plugin (on herdr-core), agent

**Updates**:
The page that lists, Host by Host, the Heeler plugin on each Herdr TUI Server
and the Host Helper wherever the app carries a newer version than the Host
holds. A card above the Hosts list, a badge on the Hosts tab and a tag on the
Host's row count them. Each Server is asked what it holds once as it connects.
Update All starts every listed update at once without the sheets a first
install goes through, and only for what is already installed. A failed update
stays listed with why: nothing changed, the Host gave no answer and was read
again, or the Helper needs Repair (ADR 0048).
_Avoid_: upgrades, app update (the App Store's), sync

**Notification Key**:
The symmetric key generated on device and stored on a Host during Notification Registration; encrypts Agent Notification content end to end so the Push Relay cannot read it.
_Avoid_: shared secret, push key

**Notification Registration**:
The act of writing the device's push token and Notification Key to a Host over SSH, as one entry scoped to the herdr session the Host targets. Per host, repeatable, and independent of Pairing; removing it disables Agent Notifications from that Host. Hosts that resolve to the same remote plugin config directory (one SSH user's config home, whatever the address or herdr session) share one registration file: a Host owns only the entry carrying its own Notification Key, and the plugin delivers an entry only to hooks of that entry's session (session names compare exactly). Two Hosts that target the same herdr session share one entry per device, and the one that registered last receives the notifications. On herdr-core the Host Helper keeps the registrations in its own directory, never in the plugin's, one entry per device for the core session the Host targets, on tmux one
entry per device for the tmux server the Host targets, and on Rex one entry
per device for the Host's Rex server.
_Avoid_: subscribe, enable push

**Transport**:
The app-side abstraction that executes herdr API requests and delivers event streams over SSH. UI code talks to Transport, never to SSH primitives.
Unix Hosts use direct-streamlocal channels. Native Windows Hosts use herdr's
official API bridge over SSH exec; their live terminals use its framed terminal
controller. Both remain behind the same Transport abstraction (ADR 0018).
herdr-core Hosts have a Transport of their own in the same role, speaking the
core's framed protocol: over a direct-streamlocal channel to its socket on
Unix, and over SSH exec of `herdr-core connect` on native Windows once the
core's pipe exists. Heeler never starts a core by connecting (ADR 0031).
_Avoid_: client, bridge, tunnel

**Host Connection Status**:
Where one Host's events session stands, as the user is entitled to see it. Five
connection conditions, plus one ownership terminal. Connecting, Reconnecting
and Connected say connection work is under way or done; Suspended and Failed
say none is. Ended is not a connection condition at all: it retires the events
session for good, and belongs to whoever owns that session.
Connecting means a new activation is establishing its first usable events path
— the SSH connection, the herdr ping, the events subscription — outside the
automatic retry loop. Every activation announces it, synchronously, before its
run begins: a first dial, a return from Suspended, and a Reconnect Request from
Connected, Reconnecting or Failed alike. Automatic iterations inside one
activation stay Reconnecting.
Reconnecting is automatic recovery after a retryable failure, and covers its
announced backoff as well as the dial that follows. It is observable only while
that cycle is still the current one. Failed means automatic recovery stopped
because retrying without user intervention cannot repair the failure. It is
observable only while no connection work is running; an explicit retry or
foreground re-proof starts a new Connecting activation and carries the prior
explanation as Standing Failure.
Connected means the session established a usable events path and is maintaining
it on a trusted Transport; a deliberate same-Transport subscription reinstall
stays Connected through its brief stream gap. Suspended means lifecycle
teardown deliberately stopped everything until the app is active again. A
foreground return that finds the connection still believed live proves it with
a ping and stays Connected while that ping is in flight, so a healthy trip out
of the app costs the user no churn.
The status never claims that stopped work is running, and never hides running
work behind a stopped condition. Whatever a surface then chooses to say is a
presentation question, answered by Standing Failure and Transport Error
Presentation.
_Avoid_: Agent Status, Reconnect Request, loading, syncing

**Agent Inventory**:
The Agents the Console believes a Host has. It is replaced wholesale when a
snapshot lands, never merged, because herdr replays no state on subscribe.
It becomes unknown when a Host Connection Status transition invalidates the
prior snapshot — so an empty Console during a connection problem means unknown
rather than none, and the window between a fresh Connected and its first
snapshot is loading rather than empty. A same-Transport subscription reinstall
is not such a transition and may keep the current inventory until its refresh
lands.
Readiness is a data condition and not a Host Connection Status: a Host is
Connected while its inventory is still unknown. Surfaces say the Agents are
loading there. They must not say the Host is connecting, and must never say a
pane is gone, which is answerable only once the inventory is known.
_Avoid_: agent list, snapshot state, syncing

**Standing Failure**:
The failure that last stopped automatic recovery on a Host, kept after the next
activation begins and discarded only when that activation resolves — by
connecting, by entering automatic recovery, or by failing again, which replaces
it.
It exists so Host Connection Status can report running work honestly without
the app withdrawing the explanation at the moment the user is reading it: a
Host re-proved on a foreground return is Connecting, and every status-derived
surface but Host detail's Routes keeps presenting the Standing Failure until the
activation answers. Host detail's Routes, where the user asks for Reconnect, show
only that the Host is connecting once the activation begins, since there the old
failure read as the new attempt's own. The failure remains stored and continues to render on Agent
detail, the Console, and the Hosts list.
Only a failure that reached Failed becomes standing. A retryable failure inside
a recovery cycle does not, because nothing stopped and Reconnecting already
says what happened.
_Avoid_: last error, cached failure, sticky error

**Transport Error Presentation**:
What one `TransportError` is allowed to say to the user: a Summary naming what
happened, an optional Detail carrying the error's own interpolated text, and an
optional Recovery Suggestion naming something the user can do about it. It is
total over the error set and is therefore not only about connections — a
rejected herdr request means the connection worked — so it serves failed
one-off requests as readily as a stopped Host.
The Suggestion is optional because most errors do not support one: of the
errors automatic retry accepts, only an unreachable Host does. An API total
over the set may not promise that every case is actionable. Detail is the
error's own words, never authored instruction: a transport's failure string, or
herdr's own code and message.
Which parts a surface shows is decided by whether anything but the user can
change the outcome. A Failed Host shows the whole presentation, and so does a
failed one-off request wherever the surface has no more specific words of its
own, because in both cases nothing changes until the user acts. While
automatic recovery is running, no surface shows the Recovery Suggestion — an
instruction misstates who has to act and invites a restart that discards the
attempt already running — so Reconnecting shows the Summary, and, where the
surface is about one Host's connection health rather than about the Agents, the
Detail with it. A Hosts list row names a problem by its Summary alone, beside
Retry once the Host stops; Host detail names a failure of the connection under its Routes, each Route with its own reason, and a Server's own failure against that Server, whose checks show the rest (ADR 0058). A first-hop failure is presented against the Jump Host; where no
Jump-Host-directed text exists, the Suggestion is dropped rather than aimed at
the wrong machine.
This replaces Connection Guidance, whose name promised an instruction that the
retryable errors never carried.
_Avoid_: Connection Guidance, error message, connection error, retry hint,
actionable error

**Reconnect Request**:
A user's explicit Reconnect press in Host detail, which dials every Server of
the Host that is on, and the brief window in which the app shows that press
being served. It is feedback about a request, not a Host Connection Status: it
is never derived from the status and never changes it, an automatic
Reconnecting is not a Reconnect Request, and a press in flight suppresses the
Routes' marks and failure footer while driving the header's own progress
(#160, ADR 0058).
_Avoid_: retry, reconnecting, manual reconnect state

**Background Grace Period**:
The window after backgrounding during which the app keeps running under an iOS background-execution assertion and holds its Host connections, so a short trip out of the app costs nothing on return. Only when it elapses does the app suspend and tear the connections down. Bounded by what iOS grants (tens of seconds); staying reachable for longer is what Agent Notifications are for.
_Avoid_: background mode, keep alive (that's the events session's ping)
