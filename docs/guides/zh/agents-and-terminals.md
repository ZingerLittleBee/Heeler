<!-- Translated from docs/guides/agents-and-terminals.md at f2dc44852 -->
# 浏览 Agents 与 Terminals

Heeler 的 **Agents** 和 **Terminals** 标签页列出你的 Host 上正在运行的一切。你可以对列表分组、筛选和搜索，把重要的项目置顶，还可以打开 **Overview** 一次看到所有屏幕。

## Agents

**Agents** 列出你的 Host 上的编程 Agent，需要你处理的排在前面：先是 **Blocked** 和 **Error**，然后是 **Done**、**Working** 和 **Idle**。滚动列表时，顺序保持不动。

每一行开头是程序的图标，外面有一圈状态环：**Working** 是转动的开口环，**Done**、**Blocked** 和 **Error** 是带颜色的闭合环，**Idle** 是灰色细环。图标旁边的文字可以在 **Settings > Agent List Fields** 中为每台 Host 选择，例如 Agent 的标题、Workspace、Host，以及它的检出目录中改动的行数（`+48 −3`）。

- 轻点一行，在 [Chat](chat.md#打开-chat) 或它的终端中打开这个 Agent。
- 向右轻扫可置顶，向左轻扫可 **Close**。
- 按住可使用 **Pin Agent**、**Bookmark Conversation**、**Rename**、**Rename Tab**、**New Agent**、[**Hand Off**](chat.md#把工作交给另一个-agent)、**Move to Workspace**、**Copy Pane ID**（在 Rex 上为 **Copy Block ID**）和关闭操作。具体显示哪些操作取决于 Host 的后端与操作系统是否支持（例如 Herdr Core 不支持重命名已有标签页，Rex 上的部分操作需要较新的服务端版本）。

## 整理列表

用顶部的按钮整理列表，每个列表都会记住你的选择。勾选的 Host 对两个标签页都生效。

- **Filter Agents**（圆圈里的三条横线）只保留你勾选的 Host 和状态。**All Hosts** 和 **All Status** 恢复显示全部。在 **Terminals** 中它叫 **Filter by Host**，有多台 Host 时才会出现。
- 它旁边的按钮用来分组：**All Agents**、**By Host** 或 **By Workspace**。**By Workspace** 中每个 Workspace 一张卡片，同一仓库的 worktree 在同一张卡片上。轻点 Host 的名称或 Workspace 的标题行可以折叠它。
- **+** 可以新建 **New Agent** 或 **New Terminal**，或打开 [**Resume**](chat.md#恢复对话) 恢复之前的对话（支持 macOS 和 Linux 上的全部四种后端；原生 Windows 上不可用）。
- 下拉列表即可使用 **Search Agents** 或 **Search Terminals**。

| 分组菜单 | By Workspace |
| --- | --- |
| <a href="../images/agents/grouping-menu.png"><img src="../images/agents/grouping-menu.png" width="260" alt="Agents 列表，分组菜单已打开，列出 All Agents、By Host 和 By Workspace"></a> | <a href="../images/agents/by-workspace.png"><img src="../images/agents/by-workspace.png" width="260" alt="按 By Workspace 分组的 Agents，每个 Workspace 一张卡片，显示其中的 Agent、Host 和改动的行数"></a> |

## Overview

在任一标签页轻点 **Overview**（四个方块），可以看到一组实时预览：每个 Agent 和终端当前的屏幕，每隔几秒刷新一次。

<a href="../images/agents/overview.png"><img src="../images/agents/overview.png" width="300" alt="设为 Agents 的 Overview，一组实时预览，每个预览带有 Chat 标记以及 Agent 的标题、状态和程序"></a>

- 顶部的 **All**、**Agents** 和 **Terminals** 决定网格中显示什么。
- 每个预览下方是它的名称，以及 Agent 的状态或终端正在运行的命令。带 **Chat** 标记的 Agent 会在 Chat 中打开。
- 轻点卡片打开它，或轻点 **Close**（**✕**）返回。从 **Terminals** 打开时，**+** 可以新建 **New Terminal**。

列表中的筛选和搜索同样会缩小 Overview 的范围。

## 置顶重要的项目

置顶的项目会留在最上面，并带有图钉标记。每台 iPhone 或 iPad 各自保存自己的置顶。

| 置顶 | 位置 | 效果 |
| --- | --- | --- |
| **Pin Agent** | 向右轻扫某个 Agent，或按住它。 | 让它排在未置顶的 Agent 之前，在列表和 [Live Activity](notifications.md#live-activity) 中都是如此。 |
| **Pin Workspace** | 在 **Terminals** 中，或在设为 **By Workspace** 的 **Agents** 中，向右轻扫 Workspace 的标题行，或按住它。 | 在两个标签页中都把这个 Workspace 移到最上面。 |
| **Pin Terminal** | 按住某个终端。 | 把它移到所在 Workspace 的最上面，这个 Workspace 也排到未置顶的 Workspace 前面。 |

再做一次同样的操作，即可 **Unpin Agent**、**Unpin Workspace** 或 **Unpin Terminal**。

## Terminals

**Terminals** 列出你的 Host 上不是 Agent 的 Shell 和其他程序。它默认使用 **By Workspace**；分组按钮中还有 **By Host** 和 **All Terminals**。

- 每一行显示终端的名称、所在目录和正在运行的命令。
- 轻点终端打开它，向左轻扫可 **Close**，按住可使用 **Pin Terminal**、**Pin Workspace**、**Copy Path**、**Rename Tab** 和 **Move to Workspace**，具体有哪些取决于 Host 的后端是否支持。
- 卡片末尾的 **New Terminal** 会在这个 Workspace 中打开一个 Shell。顶部的 **+** 可以先选择 Host 和 Workspace。

## 各后端的对应关系

Heeler 将每台 Host 组织为 Workspace、Tab 和 Pane。它们在各后端中分别对应：

| 后端 | Workspace | Tab | Pane |
| --- | --- | --- | --- |
| [Herdr TUI](herdr-tui.md) | Herdr Workspace | Herdr Tab | Herdr Pane |
| [Herdr Core](herdr-core.md) | 目录或 Git 检出目录（或 Herdr 桌面端 space） | Herdr 桌面端 space 中的 Tab | Core Terminal |
| [Tmux](tmux.md) | Tmux Session | Tmux Window | Tmux Pane |
| [Rex](rex.md) | Rex Session | Rex Window | Rex Block |

## 在 iPad 上

在 **Settings > Appearance** 的 **iPad** 下选择 **Layout**：

- **Sidebar** 是默认布局，列表留在你打开的 Agent 或终端旁边。轻点顶部的列表名称，在 **Agents** 和 **Terminals** 之间切换。**Hosts**、**Settings**、筛选按钮、分组按钮和 **Overview** 在底部。
- **Full Screen** 保留标签栏，把每个列表排成多列卡片，并全屏打开 Agent 或终端。卡片不能轻扫，置顶和关闭请使用按住后出现的菜单。

按住某个 Agent 可以选择 **Open in New Window**（Rex Host 除外）。窗口较窄时，与在 iPhone 上相同。iPad 界面截图与功能展示参见 [Heeler on iPad](https://heelerapp.com/ipad)。
