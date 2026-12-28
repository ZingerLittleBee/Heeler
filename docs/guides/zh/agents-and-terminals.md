<!-- Translated from docs/guides/agents-and-terminals.md at c09eb4b4f -->
# 浏览 Agents 与 Terminals

Heeler 的 **Agents** 和 **Terminals** 标签页汇总了所有 Host 上运行的任务。你可以分组、筛选、搜索、置顶重要项，也可以打开 **Overview** 一览所有实时画面。

## Agents

**Agents** 按处理优先级列出所有编程 Agent：**Blocked** 和 **Error** 排在最前，随后是 **Done**、**Working** 和 **Idle**。滚动列表时顺序保持稳定，不会跳动。

每一行左侧是程序图标和状态环：**Working** 为旋转的开口环，**Done**、**Blocked**、**Error** 为彩色闭合环，**Idle** 为灰色细环。右侧展示的字段可在 **Settings > Agent List Fields** 中按 Host 自定义，例如标题、Workspace、Host 和代码改动行数（`+48 −3`）。

- 轻点一行，在 [Chat](chat.md#打开-chat) 或实时终端中打开该 Agent。
- 向右轻扫置顶，向左轻扫 **Close**。
- 长按可使用 **Pin Agent**、**Bookmark Conversation**、**Rename**、**Rename Tab**、**New Agent**、[**Hand Off**](chat.md#把工作交给另一个-agent)、**Move to Workspace**、**Copy Pane ID** 及关闭操作。具体可用项取决于 Host 后端与系统支持。

## 整理列表

两个标签页各自记住顶部的视图设置，勾选的 Host 筛选则同时对两个标签页生效。

- **Filter Agents**（圆圈内三条横线）按 Host 与状态筛选，轻点 **All Hosts** 和 **All Status** 可恢复全部；有多台 Host 时，**Terminals** 中对应按钮为 **Filter by Host**。
- 分组按钮可在 **All Agents**、**By Host**、**By Workspace**（每个 Workspace 一张卡片，同一仓库的 worktree 归在同一张卡内）与 [**By Group**](#按分组浏览) 之间切换。轻点 Host 或 Workspace 标题可折叠。
- **+** 可新建 **New Agent**、**New Terminal**，或在 macOS 和 Linux Host 上打开 [**Resume**](chat.md#恢复对话)。
- 下拉列表即可呼出 **Search Agents** 或 **Search Terminals**。

| 分组菜单 | By Workspace |
| --- | --- |
| <a href="../images/agents/grouping-menu.png"><img src="../images/agents/grouping-menu.png" width="260" alt="Agents 列表，分组菜单已打开，列出 All Agents、By Host、By Workspace 和 By Group"></a> | <a href="../images/agents/by-workspace.png"><img src="../images/agents/by-workspace.png" width="260" alt="按 By Workspace 分组的 Agents，每个 Workspace 一张卡片，显示其中的 Agent、Host 和改动的行数"></a> |

## 按分组浏览

在分组按钮中选择 **By Group**（Heeler 0.1.31+），每次只看一个 Workspace。左侧边栏按 Host 列出所有 Workspace，右侧页面显示当前打开的那个，其中的 Agent 和终端按主检出目录与各个 worktree 分段排列。

| 一个 Workspace | 显示名称 |
| --- | --- |
| <a href="../images/agents/by-group.png"><img src="../images/agents/by-group.png" width="260" alt="By Group 视图，左侧是 Workspace 边栏，右侧是当前 Workspace 的 Agent 和终端"></a> | <a href="../images/agents/by-group-names.png"><img src="../images/agents/by-group-names.png" width="260" alt="展开后的 Workspace 边栏，显示每个 Workspace 的名称和状态"></a> |

- 轻点图标打开对应的 Workspace，也可以把页面拉过顶部或底部，切换到相邻的一个。**All** 列出全部 Agent。
- 在边栏或页面空白处向右轻扫可显示名称，向左轻扫收起。
- 把一个图标拖到另一个上即可建立分组，也可以轻点 **New Group**。轻点分组可折叠，长按可编辑或删除。
- 启动辅助 Workspace 的一方指明负责人后，辅助 Workspace 会自动加入负责人的分组，支持 [Herdr TUI](herdr-tui.md#让辅助-workspace-跟随负责人分组)、[Tmux](tmux.md) 和 [Rex](rex.md)。你自己建的分组始终优先，自动形成的分组不能编辑。
- 轻点检出目录旁的 **+**，在该处新建 **New Agent** 或 **New Terminal**；主检出目录还可以新建 **New Worktree…**。
- Heeler 会自动查找仓库自带的图标。长按图标并轻点 **Choose Icon…**，可换成其他图片。
- 在 iPhone 上，标签栏会收成边栏底部的一个按钮，轻点即可切换标签页。

## Overview

在任一标签页轻点 **Overview**（四个方块图标），即可查看所有 Agent 与终端的实时缩略图网格，每几秒自动刷新。

<a href="../images/agents/overview.png"><img src="../images/agents/overview.png" width="300" alt="设为 Agents 的 Overview，一组实时预览，每个预览带有 Chat 标记以及 Agent 的标题、状态和程序"></a>

- 顶部可在 **All**、**Agents** 和 **Terminals** 之间切换；列表中的筛选与搜索条件同样生效。
- 每张预览下方显示名称、状态或运行中的命令，带 **Chat** 标记的会在 Chat 中打开。
- 轻点预览即可进入，轻点 **Close**（**✕**）返回；从 **Terminals** 进入时，**+** 可新建 **New Terminal**。

## 置顶重要的项目

置顶项会固定在列表最上方，每台 iPhone 或 iPad 独立保存。

| 置顶方式 | 操作位置 | 效果 |
| --- | --- | --- |
| **Pin Agent** | 向右轻扫或长按某个 Agent。 | 在列表和 [Live Activity](notifications.md#live-activity) 中始终排在未置顶 Agent 之前。 |
| **Pin Workspace** | 在 **Terminals** 或 **By Workspace** 视图中向右轻扫或长按 Workspace 标题；在 **By Group** 中长按图标。 | 在两个标签页中都将该 Workspace 置顶。 |
| **Pin Terminal** | 长按某个终端。 | 将该终端置顶至所属 Workspace 顶部，并把该 Workspace 提至未置顶项之前。 |

重复相同操作即可取消置顶。

## Terminals

**Terminals** 列出非 Agent 的 Shell 与命令行程序，默认按 **By Workspace** 分组，也可切换为 **By Host**、**By Group** 或 **All Terminals**。

- 每行显示终端名称、当前目录与运行中的命令。
- 轻点进入终端，左滑 **Close**，长按可使用后端支持的 **Pin Terminal**、**Pin Workspace**、**Copy Path**、**Rename Tab** 和 **Move to Workspace**。
- 卡片底部的 **New Terminal** 会直接在该 Workspace 新开 Shell；顶部的 **+** 允许先选择 Host 和 Workspace。

<details>
<summary>各后端的 Workspace、Tab 与 Pane 对应关系</summary>

Heeler 将每台 Host 统一组织为 Workspace、Tab 和 Pane，各后端对应如下：

| 后端 | Workspace | Tab | Pane |
| --- | --- | --- | --- |
| [Herdr TUI](herdr-tui.md) | Herdr Workspace | Herdr Tab | Herdr Pane |
| [Herdr Core](herdr-core.md) | 目录或 Git 检出目录（或 Herdr 桌面端 space） | Herdr 桌面端 space 中的 Tab | Core Terminal |
| [Tmux](tmux.md) | Tmux Session | Tmux Window | Tmux Pane |
| [Rex](rex.md) | Rex Session | Rex Window | Rex Block |

</details>

## 在 iPad 上

在 **Settings > Appearance** 的 **iPad** 下选择 **Layout**：

- **Sidebar**（默认）：将列表常驻在所打开 Agent 或终端的侧边。轻点列表顶部名称可切换 **Agents** 与 **Terminals**，底部放置 **Hosts**、**Settings**、筛选、分组与 **Overview**。
- **Full Screen**：保留底部标签栏，以多列卡片排布列表并全屏打开内容。卡片不支持轻扫，置顶和关闭请使用长按菜单。

长按 Agent 可选择 **Open in New Window**（Rex Host 除外）。窄窗口布局与 iPhone 一致。更多界面与用法见 [Heeler on iPad](https://heelerapp.com/ipad)。

## 通过链接打开

可以使用 `heeler://agent` 链接从其他应用或快捷指令直接打开指定 Agent 或 Console：

```text
heeler://agent?host=my-mac&session=work&pane=w1%3Ap1
```

- `host`：已保存 Host 的地址或名称（不区分大小写）。
- `session`：可选的后端会话或套接字名称。使用默认会话或套接字时省略；在 **Rex** 上也应省略（每台 Host 只有一个 Rex 服务端，没有顶层服务端会话或套接字选择器，且 Rex 会话 ID 已包含在 `pane` 中）。
- `pane`：可选的窗格 ID（省略则直接打开 Console）。各参数值须使用百分号编码，空格写成 `%20` 而不是 `+`。

Heeler 会按 `pane` 格式路由：Tmux 窗格 ID（`%` 加数字）仅匹配 Tmux Host（此时 `session` 为 Tmux 套接字名）；Rex 窗格 ID（`<session id>/<block id>`）仅匹配 Rex Host 且省略 `session`；其他窗格 ID 先匹配 Herdr TUI Host，无匹配时再查找 Herdr Core Host（此时 `session` 为 Herdr TUI 或 Herdr Core 会话名）。匹配不到已保存 Host 或匹配到多个时，链接会打开 Console。
