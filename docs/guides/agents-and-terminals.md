# Browse Agents and Terminals

Heeler's **Agents** and **Terminals** tabs list everything running on your Hosts. Group, filter, and search each list, pin what matters to the top, and open **Overview** to see every screen at once.

## Agents

**Agents** lists the coding Agents on your Hosts with the ones that need you first: **Blocked** and **Error**, then **Done**, **Working**, and **Idle**. The order holds still while you scroll.

Each row leads with the program's icon inside a status ring: open and turning for **Working**, closed and colored for **Done**, **Blocked**, and **Error**, thin and gray for **Idle**. Choose the text beside it per Host in **Settings > Agent List Fields**, such as the Agent's title, Workspace, Host, and changed lines (`+48 −3`).

- Tap a row to open the Agent in [Chat](chat.md#open-chat) or its terminal.
- Swipe right to pin it, or left for **Close**.
- Touch and hold for **Pin Agent**, **Bookmark Conversation**, **Rename**, **Rename Tab**, **New Agent**, [**Hand Off**](chat.md#hand-work-to-another-agent), **Move to Workspace**, **Copy Pane ID**, and close actions. Available actions depend on your Host's backend and OS.

## Arrange a list

Each list remembers your arrangement at the top, and Host filters apply to both tabs.

- **Filter Agents** (the circle with three lines) narrows by Host and status; **All Hosts** and **All Status** reset it. In **Terminals**, this button is **Filter by Host** once you have multiple Hosts.
- The grouping button switches between **All Agents**, **By Host**, **By Workspace** (one card per Workspace, with a repository's worktrees grouped together), and [**By Group**](#browse-by-group). Tap a Host or Workspace header to collapse it.
- **+** starts a **New Agent** or **New Terminal**, or opens [**Resume**](chat.md#resume-a-conversation) on macOS and Linux Hosts.
- Pull the list down for **Search Agents** or **Search Terminals**.

| The grouping menu | By Workspace |
| --- | --- |
| <a href="images/agents/grouping-menu.png"><img src="images/agents/grouping-menu.png" width="260" alt="Agents list with the grouping menu open on All Agents, By Host, By Workspace, and By Group"></a> | <a href="images/agents/by-workspace.png"><img src="images/agents/by-workspace.png" width="260" alt="Agents grouped By Workspace, one card per Workspace with its Agent, Host, and changed lines"></a> |

## Browse by Group

Choose **By Group** from the grouping button (Heeler 0.1.31+) to see one Workspace at a time. The rail on the left lists your Workspaces by Host. The page beside it holds the open one, with its Agents and terminals under the main checkout and each worktree.

| One Workspace | Names shown |
| --- | --- |
| <a href="images/agents/by-group.png"><img src="images/agents/by-group.png" width="260" alt="By Group with the Workspace rail on the left and the open Workspace's Agents and terminals beside it"></a> | <a href="images/agents/by-group-names.png"><img src="images/agents/by-group-names.png" width="260" alt="The Workspace rail expanded to show each Workspace's name and status"></a> |

- Tap an icon to open its Workspace, or pull the page past its top or bottom to reach the next one. **All** lists every Agent.
- Swipe right on the rail, or on empty space in the page, to show the names. Swipe left to hide them.
- Drag one icon onto another to make a group, or tap **New Group**. Tap a group to fold it, and touch and hold it to edit or delete it.
- A helper Workspace joins its lead's group by itself when whatever started it names the lead, on [Herdr TUI](herdr-tui.md#group-helper-workspaces-under-a-lead), [Tmux](tmux.md), or [Rex](rex.md). A group you made always wins, and a group made this way can't be edited.
- Tap **+** beside a checkout to start a **New Agent** or **New Terminal** there. The main checkout also offers **New Worktree…**.
- Heeler looks for each repository's own icon. Touch and hold an icon, then tap **Choose Icon…** to pick another image.
- On iPhone, the tab bar folds into the button at the bottom of the rail. Tap it to switch tabs.

## Overview

Tap **Overview** (the four squares) in either tab for a live grid of every Agent and terminal screen, refreshed every few seconds.

<a href="images/agents/overview.png"><img src="images/agents/overview.png" width="300" alt="Overview set to Agents, a grid of live previews, each with a Chat mark and the Agent's title, status, and program"></a>

- Switch between **All**, **Agents**, and **Terminals** at the top. Active filters and searches apply to Overview too.
- Each preview shows its name, status or running command, and a **Chat** mark when it opens in Chat.
- Tap a card to open it, or **Close** (**✕**) to go back. Opened from **Terminals**, **+** starts a **New Terminal**.

## Pin what matters

Pins stay at the top and are stored separately on each iPhone or iPad.

| Pin | Where | What it does |
| --- | --- | --- |
| **Pin Agent** | Swipe an Agent right, or touch and hold it. | Keeps it above unpinned Agents in the list and in the [Live Activity](notifications.md#live-activity). |
| **Pin Workspace** | Swipe a Workspace header right, or touch and hold it, in **Terminals** or **By Workspace**. In **By Group**, touch and hold its icon. | Moves the Workspace to the top in both tabs. |
| **Pin Terminal** | Touch and hold a terminal. | Moves it to the top of its Workspace, and that Workspace above unpinned ones. |

Repeat the same action to unpin.

## Terminals

**Terminals** lists shells and non-Agent programs, grouped **By Workspace** by default (with **By Host**, **By Group**, and **All Terminals** options).

- Each row shows the terminal's name, directory, and running command.
- Tap to open, swipe left to **Close**, and touch and hold for **Pin Terminal**, **Pin Workspace**, **Copy Path**, **Rename Tab**, and **Move to Workspace** where supported by the backend.
- Tap **New Terminal** at the bottom of a card to open a shell in that Workspace, or **+** at the top to pick the Host and Workspace first.

<details>
<summary>How each backend maps Workspaces, Tabs, and Panes</summary>

Heeler groups every Host into Workspaces, Tabs, and Panes. Each backend maps those concepts as follows:

| Backend | Workspace | Tab | Pane |
| --- | --- | --- | --- |
| [Herdr TUI](herdr-tui.md) | Herdr Workspace | Herdr Tab | Herdr Pane |
| [Herdr Core](herdr-core.md) | Directory or git checkout (or Herdr Desktop space) | Tab in a Herdr Desktop space | Core Terminal |
| [Tmux](tmux.md) | Tmux Session | Tmux Window | Tmux Pane |
| [Rex](rex.md) | Rex Session | Rex Window | Rex Block |

</details>

## On iPad

Choose a **Layout** under **iPad** in **Settings > Appearance**:

- **Sidebar** (default) keeps the list beside the open Agent or Terminal. Tap the list's title at the top to switch between **Agents** and **Terminals**; **Hosts**, **Settings**, filters, grouping, and **Overview** sit along the bottom.
- **Full Screen** keeps the tab bar, lays out cards in multiple columns, and opens items full screen. Use touch and hold to pin or close cards.

Touch and hold an Agent for **Open in New Window** (unavailable on Rex Hosts). A narrow window behaves like iPhone. See [Heeler on iPad](https://heelerapp.com/ipad) for screenshots and workflows.

## Open from a link

Open a specific Agent or the Console from another app or shortcut with the `heeler://agent` URL scheme:

```text
heeler://agent?host=my-mac&session=work&pane=w1%3Ap1
```

- `host`: a saved Host's address or name (case-insensitive).
- `session`: optional backend session or socket name. Leave it out for the default session or socket, and leave it out on **Rex** (Rex has one server per Host with no top-level server session or socket selector, and already carries its session ID inside `pane`).
- `pane`: optional pane ID (leave it out to open the Console). Percent-encode each value using `%20` for spaces rather than `+`.

Heeler routes `pane` by format: a Tmux pane ID (`%` followed by digits) matches Tmux Hosts (`session` is the Tmux socket name); a Rex pane ID (`<session id>/<block id>`) matches Rex Hosts without `session`; any other pane ID checks Herdr TUI Hosts first and falls back to Herdr Core Hosts (`session` is the Herdr TUI or Herdr Core session name). A link matching zero or multiple saved Hosts opens the Console.
