<!-- Translated from docs/guides/chat-troubleshooting.md at f2dc44852 -->
# Chat 疑难排解

这里是 [Chat](chat.md) 中最常见问题的处理方法。Chat 里的其他提示大多会直接说明该怎么做。如果 Chat 做不到某件事，轻点 **Show Agent Terminal**，在终端中继续。

## 没有 Show Chat

Host 连接后才会出现 **Show Chat**，并且只对后端在该系统上支持的程序出现：

- **Herdr TUI：** 在 macOS 和 Linux 上支持 Claude Code、Codex、Pi、Oh My Pi、Grok Build、OpenCode、Antigravity CLI、Amp、Factory Droid 与本地 Devin CLI。在原生 Windows（Heeler 0.1.25+）上支持 Claude Code、Codex、Grok Build、Pi、Oh My Pi、Antigravity CLI 和 Droid（参见 [Windows 配置](windows-setup.md)）。
- **Herdr Core、Tmux 和 Rex：** 参见[连接 Herdr Core](herdr-core.md#chat)、[连接 Tmux](tmux.md#chat) 和[连接 Rex](rex.md#chat) 中的程序说明，其中包括 Herdr Core 和 Rex 的原生 Windows。

Amp 需要 Heeler 0.1.24 或更新版本，请从 Chat 安装 Heeler 的 Amp 插件并在 Amp 中重新加载。

## Waiting for Conversation

在 Herdr TUI Host 上，这表示 Herdr 还没有告诉 Heeler 这个 Agent 正在哪个对话中。在 Herdr Core、Tmux 和 Rex Host 上，Chat 通常显示的是 [Can't Tell the Conversation](#cant-tell-the-conversation)。

1. 对于 Codex，发送第一条提示；每次启动或恢复（resume）后都需要发送一条。对于 OpenCode，在终端中打开一个对话，或在那里发送第一条消息。对于 Droid，请在文件夹信任卡片上核对 Host 和完整目录。如果 Chat 引导你到终端，请在该 Agent 的终端中完成信任。
2. 在 Herdr TUI Host 上运行 `herdr integration status`，如果该程序的集成不是 `current`，安装它（参见 [Herdr TUI 上的 Chat](herdr-tui.md#chat)），然后重启 Agent。
3. 轻点 **Check Again**。

对于在 Herdr Core、Tmux 或 Rex 上自行启动的 Droid，如果 Chat 提示缺少 hook，请使用 **Install Droid Hook…**，然后在该终端中恢复 Droid。[Droid 设置](chat.md#droid)

如果已经发送过提示，Codex 仍在等待，很可能是启动时没有加 `--no-daemon`：参见下一节。

## Codex Started Without --no-daemon

Codex 启动时没有加 `--no-daemon`，而它的后台服务正在运行，所以 Host 上没有任何东西能判断它的对话在哪个终端里（参见 [Codex](chat.md#codex)）。Herdr TUI 或 Herdr Core（`keep` 终端）重启后恢复的 Agent 也不带这个参数，除非你用了那里介绍的别名。请退出 Codex，然后运行 `codex --no-daemon resume` 继续原来的对话。如果 Codex 提示这个对话已在另一个应用中打开，说明后台服务仍占着它：运行 `codex app-server daemon stop`（这也会结束该服务上的其他 Codex），再恢复一次。只有 Agent 自己的 Codex 打开着某个对话时，Chat 才显示它，所以在 Herdr TUI Host 上，对于跑在这个服务上的 Codex，Herdr TUI 上报的任何对话都会被这一页取代。如果 Heeler 读不到 Agent 的进程，Chat 仍会显示上报的对话，但它可能属于另一个终端。

如果 Herdr TUI Host 上的 Chat 显示 **Another Terminal's Conversation**，说明 Agent 运行的是 `codex --no-daemon`，但之前在同一个终端里启动的后台服务仍在把其他终端的对话报到这里。等 Herdr 报来这个 Codex 自己的对话，Chat 就会重新跟上；Codex 在一个对话的第一条提示时上报，例如执行 `/new` 之后。要停止这些上报，运行 `codex app-server daemon stop`（这也会结束该服务上的其他 Codex）。

Codex 在 [openai/codex#48500](https://github.com/openai/codex/issues/48500) 中跟踪这个问题的原因：它的后台服务运行 Herdr 集成时，使用的是启动该服务的那个终端的设置。[openai/codex#44902](https://github.com/openai/codex/issues/44902) 提出了修复方案，Herdr 在 [herdrdev/herdr#4649](https://github.com/herdrdev/herdr/issues/4649) 中跟进。

## Can't Tell the Conversation

在 [Herdr Core](herdr-core.md#chat)、[Tmux](tmux.md#chat) 和 [Rex](rex.md#chat) Host 上，Chat 通过检查 Host 上正在运行的 Agent 进程来确定当前对话，绝不猜测。当 Agent 的状态变化时，Chat 会自动重新检查，你也可以随时轻点 **Check Again**。在 macOS 和 Linux 上，还可以轻点 **Choose a Conversation** 手动选择对话。如果 Chat 仍在显示该对话已保存的消息，它会在输入框上方用一行说明无法确定对话：轻点这一行即可看到解决方法和这些按钮。

| 程序或情况 | 原因与处理方式 |
| --- | --- |
| **Codex** | 新启动的 `--no-daemon` Codex 会在收到第一条消息（在 Chat 或终端发送均可）后开始对话。如果 Chat 仍无法确定——例如执行 `/new` 后 Codex 同时保持多个会话打开——请退出 Codex，运行 `codex resume --no-daemon` 并选择对应对话。如果 Codex 启动时未带 `--no-daemon`，参见 [Codex Started Without --no-daemon](#codex-started-without---no-daemon)。 |
| **Claude Code** | Claude Code 在到达输入提示符后才会登记会话。请在终端完成登录，或回答信任目录等启动提示。 |
| **Grok Build** | Grok Build 运行时会列出当前活跃对话。执行 `/new` 后，同一个进程会同时列出新旧两个对话，请重启 Grok Build，或轻点输入框上方的那一行后使用 **Choose a Conversation**。 |
| **Pi 与 Oh My Pi** | Pi 和 Oh My Pi 通过 Heeler 的扩展（`heeler-session.js`）上报当前对话。在 macOS 和 Linux 的 Herdr Core、Tmux 与 Rex Host 上，请在该 Host 的详情页安装 [Host Helper](host-helper.md) 并重启 Agent。在没有安装 Helper 的 [Rex](rex.md#pi-与-oh-my-pi) Host 上（原生 Windows 上的 Rex 都属于这种情况），以及[原生 Windows 上的 Herdr Core](herdr-core.md#chat) Host 上，请在 Chat 中轻点 **Add Heeler's Extension…** 并重启 Agent。如果扩展已经安装，说明该 Agent 是在安装前启动的，或启动时带了 `--no-extensions`——请启用扩展后重启。未装扩展时，Oh My Pi 仍会在首条消息之后跟上对话。 |
| **Antigravity CLI** | Antigravity CLI 在发送首条消息时才创建对话，首条消息可以直接在 Chat 中发送。如果该对话已在另一个终端打开，使用 `--conversation`、`--resume`、`-r`、`--continue` 或 `-c` 打开的第二个 `agy` 不会持有它的锁，Chat 因此无法判断它显示的是哪个对话；请先关闭另一个终端。 |
| **OpenCode** | 从 **New Agent** 启动的 OpenCode 2.1 及以上版本，或配置了 Heeler 插件（**Let Chat Follow OpenCode…**）的 OpenCode 会上报当前对话。 |
| **Droid** | 在 macOS 和 Linux 的 Herdr Core、Tmux 和 Rex Host 上，非通过 **New Agent** 启动的 Droid 需要安装 Heeler 的 Droid hook：在 Chat 中轻点 **Install Droid Hook…**（需要 Host 上有 Python 3），然后在其终端中重启或恢复 Droid。参见 [Droid](chat.md#droid)。 |
| **Devin CLI** | 在 macOS 或 Linux 上需要带 SQLite 的 Python 3，且终端需运行本地进程内客户端。如果终端使用的是共享 daemon，请运行 `devin --process-model=in-process --resume SESSION` 打开本地客户端。参见 [Devin CLI](chat.md#devin-cli)。 |
| **Amp** | 需要从 Chat 安装 Heeler 的 Amp 插件并在 Amp 中重新加载（仅支持 macOS 和 Linux）。参见 [Antigravity CLI 和 Amp](chat.md#antigravity-cli-和-amp)。 |
| **Windows 无法读取进程** | Heeler 无法在 Host 上读取该 Agent 的进程信息。请让 `herdr-core` 或 `rex` 与 SSH 会话以相同权限运行（均使用非管理员权限），并避免 PowerShell 处于受限语言模式（Constrained Language Mode）。 |

## Conversation Not Found

- 如果 Agent 是用自定义配置目录启动的（例如 `CLAUDE_CONFIG_DIR`、`CODEX_HOME` 或 `GROK_HOME`），请在 **Settings > Agents & Accounts** 中将该目录添加为 Account，这样 Chat 就会在其中查找 Transcript，然后轻点 **Check Again**。
- 没有安装 [Host Helper](host-helper.md) 的 Rex Host（原生 Windows 上的 Rex 都属于这种情况）没有 Accounts 文件，Chat 只在默认目录中查找。此外，使用其他数据库（例如 `OPENCODE_DB`）的 OpenCode Agent 也无法被找到，除非它在 Herdr TUI Host 上[告诉 Herdr 数据库的位置](chat.md#以其他名称运行的-opencode)；否则 Chat 只读取 OpenCode 的默认数据库。

## Chat 提示终端显示的是另一个对话

Agent 的终端显示的是另一个对话时，Chat 会暂缓发送消息。在 Grok Build 中执行 `/resume` 或 `/fork` 之后，或在 OpenCode 中切换到另一个会话之后，就会出现这种情况。请在终端中回到原来的对话，然后重新发送。如果想发给终端现在显示的对话，轻点 **Send Anyway**。

## Chat 显示的是之前的 Codex 对话

只有在你给 Codex 对话发送提示时，Chat 才会得知这个对话。在终端中执行 `/new` 或 `/resume` 后，在那里发送一条提示，Chat 就会跟上。执行 `/fork` 之后，或回到之前打开过的对话之后，Chat 可能停留在旧对话上：请退出 Codex，运行 `codex --no-daemon resume`，选择该对话，然后发送一条提示。

## The Agent's input box already has text

Chat 只会在 Agent 的输入框为空时输入消息。轻点 **Open in Terminal**，在那里发送或删除这些文字，然后再轻点 **Send**。你的消息会保留。

如果想现在就发，轻点 **Send Anyway**。你的消息会加到输入框里已有的文字中，两者合成一条消息发出。

## 问题卡片上的选项是灰色的

Claude Code 提问时，它的输入框里还有你没发出去的文字，这时从卡片按下的键会被输入到这段文字里。轻点卡片上的 **Open in Terminal**，在终端里发送或清空这段文字，然后回到卡片上作答。**Stop** 仍然可用。

## Chat 因为其他原因暂缓发送

输入之前，Chat 会确认 Agent 的输入框在屏幕上、是空的、不在 shell 模式，并且没有被对话框或菜单挡住。它也会暂缓那些会起别的作用的文字，例如以 `!` 开头的消息，或会让 Agent 退出的词。按提示在终端里处理好，再轻点 **Send**；或者轻点 **Send Anyway**，像在终端里那样把消息发出去。消息会原样输入：在 shell 模式下它会作为 shell 命令运行，有对话框时它的 Enter 会回答这个对话框。

## Not delivered. The text is still in the Agent's input box

你的消息已经在 Agent 的输入框里，但没有发出去，例如弹出窗口吞掉了 Enter，或者 **Stop** 把它放了回去。轻点 **Show Agent Terminal**，按 Enter 发送，或者把它清空。不要从 Chat 再发送一次。

## Stop 没有停下 Agent

点了 **Stop** 之后，Subagent 和后台任务仍可能让 Agent 保持工作状态。查看 Agent 的终端，如果这一轮仍在运行，再轻点一次 **Stop**。

## Waiting for Input

Heeler 不认识这个问题，例如 Pi 在文件夹信任提示和提问插件之外的其他提示。用卡片上的键按 Esc、Tab、方向键或 Enter（如果键被隐藏，先轻点 **Keys**），或者轻点 **Open in Terminal** 到终端中回答。

## Reading OpenCode's conversations needs sqlite3 or python3 on the Host

在 Host 上安装 `sqlite3` 或 Python 3，然后轻点 **Check Again**。如果 Chat 提示无法列出 OpenCode 1.x 的对话，请通过 **Let Chat Follow OpenCode…** 添加 Heeler 的插件，或把 OpenCode 升级到 2.x。

## SFTP is unavailable on this Host

在 macOS 和 Linux 的全部四种后端，以及原生 Windows 的 Herdr TUI 和 Rex Host 上，**Add Image** 和 **Add File** 通过 SFTP 上传（图片最大 16 MiB，文件最大 64 MiB）。请在 Host 的 SSH 服务器设置中开启 SFTP，然后重新添加文件。

原生 Windows 上的 **Herdr Core** 不通过 SFTP 上传文件，而是使用 `terminal.put`，图片和文件上限均为 **8 MiB**。

最后核对于 2026-12-27，涵盖 Herdr TUI、Herdr Core、Tmux 与 Rex。
