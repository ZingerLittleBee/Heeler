# Browse Agents and Terminals

Heeler's **Agents** and **Terminals** tabs list everything running on your Hosts. Group, filter, and search each list, pin what matters to the top, and open **Overview** to see every screen at once.

## Agents

**Agents** lists the coding Agents on your Hosts, those that need you first: **Blocked** and **Error**, then **Done**, **Working**, and **Idle**. The order holds still while you scroll.

Each row leads with the program's icon in a status ring: open and turning for **Working**, closed and colored for **Done**, **Blocked**, and **Error**, thin and gray for **Idle**. Choose the text beside it for each Host in **Settings > Agent List Fields**, such as the Agent's title, Workspace, Host, and its Checkout's changed lines (`+48 −3`).

- Tap a row to open the Agent in [Chat](chat.md#open-chat) or its terminal.
- Swipe right to pin it, or left for **Close**.
- Touch and hold for **Pin Agent**, **Bookmark Conversation**, **Rename**, **Rename Tab**, **New Agent**, [**Hand Off**](chat.md#hand-work-to-another-agent), **Move to Workspace**, **Copy Pane ID** (or **Copy Block ID** on Rex), and a close action. Which actions appear depends on what the Host's backend and OS support (for example, renaming existing tabs is unavailable on Herdr Core, and some actions on Rex require a newer server revision).

## Arrange a list

Each list remembers how you arrange it with the buttons at the top. The Hosts you check apply to both tabs.

- **Filter Agents** (the circle with three lines) keeps only the Hosts and statuses you check. **All Hosts** and **All Status** bring the rest back. In **Terminals** it is **Filter by Host**, shown once you have more than one Host.
- The button beside it groups the list: **All Agents**, **By Host**, or **By Workspace**, one card per Workspace with a repository's worktrees on the same card. Tap a Host's name or a Workspace's header to collapse it.
- **+** starts a **New Agent** or **New Terminal**, or opens [**Resume**](chat.md#resume-a-conversation) for an earlier conversation (all four backends on macOS and Linux; unavailable on native Windows).
- Pull the list down for **Search Agents** or **Search Terminals**.

| The grouping menu | By Workspace |
| --- | --- |
| <a href="images/agents/grouping-menu.png"><img src="images/agents/grouping-menu.png" width="260" alt="Agents list with the grouping menu open on All Agents, By Host, and By Workspace"></a> | <a href="images/agents/by-workspace.png"><img src="images/agents/by-workspace.png" width="260" alt="Agents grouped By Workspace, one card per Workspace with its Agent, Host, and changed lines"></a> |

## Overview

Tap **Overview** (the four squares) in either tab for a grid of live previews: every Agent's and terminal's screen as it is now, refreshed every few seconds.

<a href="images/agents/overview.png"><img src="images/agents/overview.png" width="300" alt="Overview set to Agents, a grid of live previews, each with a Chat mark and the Agent's title, status, and program"></a>

- **All**, **Agents**, and **Terminals** at the top choose what the grid holds.
- Each preview has its name under it, with an Agent's status or the command a terminal is running. A **Chat** mark means the Agent opens in Chat.
- Tap a card to open it, or **Close** (**✕**) to go back. Opened from **Terminals**, **+** starts a **New Terminal**.

A filter or a search in the list narrows Overview too.

## Pin what matters

A pin keeps something at the top and marks it with a pin. Each iPhone or iPad keeps its own.

| Pin | Where | What it does |
| --- | --- | --- |
| **Pin Agent** | Swipe an Agent right, or touch and hold it. | Keeps it above unpinned Agents, in the list and in the [Live Activity](notifications.md#live-activity). |
| **Pin Workspace** | Swipe a Workspace's header right, or touch and hold it, in **Terminals** or in **Agents** set to **By Workspace**. | Moves the Workspace to the top in both tabs. |
| **Pin Terminal** | Touch and hold a terminal. | Moves it to the top of its Workspace, and that Workspace above unpinned ones. |

Do the same again for **Unpin Agent**, **Unpin Workspace**, or **Unpin Terminal**.

## Terminals

**Terminals** lists the shells and other programs on your Hosts that are not Agents. It opens **By Workspace**; the grouping button also has **By Host** and **All Terminals**.

- A row shows the terminal's name, its directory, and the command it is running.
- Tap a terminal to open it, swipe left for **Close**, and touch and hold for **Pin Terminal**, **Pin Workspace**, **Copy Path**, **Rename Tab**, and **Move to Workspace**, where the Host's backend supports them.
- **New Terminal** at the end of a card opens a shell in that Workspace. **+** at the top lets you pick the Host and Workspace first.

## How each backend maps

Heeler groups every Host into Workspaces, Tabs, and Panes. What each term maps to depends on the backend:

| Backend | Workspace | Tab | Pane |
| --- | --- | --- | --- |
| [Herdr TUI](herdr-tui.md) | Herdr Workspace | Herdr Tab | Herdr Pane |
| [Herdr Core](herdr-core.md) | Directory or git checkout (or Herdr Desktop space) | Tab in a Herdr Desktop space | Core Terminal |
| [Tmux](tmux.md) | Tmux Session | Tmux Window | Tmux Pane |
| [Rex](rex.md) | Rex Session | Rex Window | Rex Block |

## On iPad

Choose a **Layout** under **iPad** in **Settings > Appearance**:

- **Sidebar**, the default, keeps the list beside the Agent or Terminal you open. Tap the list's name at the top to switch between **Agents** and **Terminals**. **Hosts**, **Settings**, the filter, the grouping button, and **Overview** are along the bottom.
- **Full Screen** keeps the tab bar, lays each list out as cards in several columns, and opens an Agent or Terminal over the whole screen. Cards do not swipe, so pin and close from the touch-and-hold menu.

Touch and hold an Agent for **Open in New Window** (not on a Rex Host). A narrow window works as on iPhone. See [Heeler on iPad](https://heelerapp.com/ipad) for iPad screenshots and workflow highlights.
