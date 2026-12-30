<!-- Translated from docs/guides/tmux.md at d5cf30e7e -->
# 连接 Tmux

通过 SSH 将 Heeler 连接到 macOS 或 Linux 上运行的 Tmux 服务端（**Tmux 3.3 或更新版本**），与 [Herdr TUI](herdr-tui.md)、[Herdr Core](herdr-core.md) 和 [Rex](rex.md) 并列使用。每个 Tmux socket 在 Heeler 中都是该 Host 的独立 Server。原生 Windows 不支持 Tmux（请在 WSL 中通过 SSH 运行）。

## 安装或升级 Tmux

先运行 `tmux -V` 检查版本。Heeler 要求 **Tmux 3.3 或更新版本**（3.5+ 支持 `extended-keys` 与 **Shift-Return**）：

- **macOS（Homebrew）：** `brew install tmux`
- **Ubuntu 24.04+ / Debian 12+：** `sudo apt update && sudo apt install tmux`（自带 3.3a / 3.4）

<details>
<summary>Ubuntu 22.04、AlmaLinux 9 或 Rocky Linux 9（系统软件源为 3.2a）</summary>

Ubuntu 22.04、AlmaLinux 9 和 Rocky Linux 9 系统源自带的 Tmux 3.2a 版本过旧。请通过 [Linux 版 Homebrew](https://brew.sh/)（`brew install tmux`）、`conda`/`pixi`（`conda install -c conda-forge tmux`）、[tmux-builds 静态构建](https://github.com/tmux/tmux-builds/releases)或[源码编译](https://github.com/tmux/tmux/wiki/Installing)安装更新版本，并确保位于登录 shell 的 `PATH` 中。

</details>

## 连接

Heeler 在连接或检查时绝不会启动 Tmux。在 macOS 上请先启动 `tmux`（或 `tmux -L <name>`）；在 Linux 上可提前启动、在 Server 页面轻点 **启动 Tmux**，或稍后通过 **新建工作区** 启动：

- **最快方式：** 用 `npx -y heeler-pair@latest` [扫码配对](pairing.md)。
- **手动添加：** 按[手动添加 Host](add-a-host-manually.md) 操作。
- **多个 socket（`tmux -L <name>`）：** 每个 socket 按名称显示为 **Tmux · name**。如需提前添加尚未运行的 socket，打开 Host，轻点 **按名称添加…**，选择 **Tmux**，输入 `-L` 的 socket 名称（留空表示 `default`）并轻点 **开启**。不支持自定义 socket 路径（`tmux -S <path>`）。

**成功的标志是** Host 行显示绿色 **Tmux** 标签，Host 页面将其列为带版本号的 **运行中**，且 Server 页面上 **Tmux 服务器运行中** 通过。日常使用见[浏览 Agents 与 Terminals](agents-and-terminals.md)。

## 无法连接时

当 Tmux 服务端停止运行时，Heeler 会自动重新检查，你也可以轻点 **重新检查**：

| Host 显示 | 操作方法 |
| --- | --- |
| **没有 Tmux 服务器在运行** | 在 Host 上启动 `tmux`（或 `tmux -L <name>`），或在 Linux 上轻点 Server 页面的 **启动 Tmux**，或通过 **新建 Agent** / **新建终端** 中的 **新建工作区** 启动。 |
| **请先在 Mac 上启动 Tmux** | 在 macOS 上无服务端运行时执行 **新建工作区** 会显示此提示，因为通过 SSH 启动的服务端缺少 Mac 登录会话和钥匙串。请在 Mac 的“终端”中启动 `tmux`。 |
| **未安装 Tmux** | 在登录 shell 的 `PATH` 中安装 Tmux 3.3 或更新版本，然后轻点 **重新检查**。 |
| **需要更新** | 将 Host 上的 Tmux 升级到 3.3 或更新版本，然后轻点 **重新检查**。 |

在 Linux 上无 Tmux 服务端运行时，可在检查项下轻点 **启动 Tmux** 并确认 **启动**，或在 **新建 Agent** / **新建终端** 中选择 **新建工作区**，通过交互式登录 shell 启动服务端以继承你的 shell 配置。

> [!NOTE]
> 如果某个 Agent 会话的环境变量泄漏到了 Tmux 中，Server 页面会发出提醒并说明清理方法。

## Tmux 专属特性

- **布局、标题与操作：** 每个 Tmux 会话对应 Workspace、窗口对应 Tab（多会话共享窗口只显示一次）、窗格对应 Pane，不改动原有 Tmux 配置与快捷键。显式命名的窗口（**重命名标签页** 或 **标签页名称**）会在终端行优先显示窗口名。**新建 Agent** 在后台新建窗口，不抢占桌面端焦点；**工作树** 在独立 Tmux 会话中检出 `~/.heeler/worktrees/<repository>/<branch>`；**移到工作区** 会将分屏中的单个窗格拆为独立窗口或移动单窗格窗口（若其他会话也持有该窗口会说明冲突）。Grok Build 显示 **未知** 时，轻点 **未知 > 开启 Grok Build 状态 > 应用此更改** 并安装 [Host Helper](host-helper.md)（可随时通过 **撤销** 或 **Agent 配置修改** 还原）。
- **辅助会话：** Tmux 不会记录是哪个会话启动了另一个。把辅助会话的 `@heeler-lead` 选项设为负责人的 id，即会话 id（`#{session_id}`，例如 `$0`），Heeler 就会在 **按分组** 中把辅助会话放进负责人的分组：`tmux set-option -t <helper session> @heeler-lead '<lead session id>'`。Heeler 只读取该选项，不会设置它。如果同一会话的各个 pane 指向不同的负责人，该会话保持原位。辅助会话放在哪里的规则见[让辅助 Workspace 跟随负责人分组](herdr-tui.md#让辅助-workspace-跟随负责人分组)。
- **窗口尺寸与多端并发：** 查看 Pane 时，Heeler 会临时为同一窗口上的其他非控制模式客户端设置 `ignore-size`，将该窗口调整为适合手机屏幕的大小（此时桌面终端在该窗口上可能会显示裁切或留白，且该桌面客户端在离开前切换到的其他窗口也会暂保持当前尺寸），并在你离开、隐藏或断开连接后清除 `ignore-size` 交还尺寸。任何查看者无需接管即可输入；不支持模板和窗格缩放。
- **滚动与退出复制模式：** 在跟踪鼠标的程序中，拖动即可滚动、轻点作为点击，不受 Tmux `mouse` 设置影响（处于复制模式时请先在桌面端退出）。在终端或 Chat 中输入、粘贴、**发送**、**停止** 或轻点 **待处理** 卡片按钮时，Heeler 会自动先退出 Tmux 复制模式及其他模式。
- **待处理状态下停止：** 处于 **工作中** 或 **待处理** 且草稿为空时，所有受支持的 Agent（包括 Grok Build）的 **发送** 都会变为 **停止**。当 **发送** 或 **停止** 无法干净完成时，Composer 会保留草稿并显示恢复提示（与 [Herdr Core](herdr-core.md) 相同）。

### Direct Input 中的换行键

在 Tmux 默认的 `extended-keys off` 下，Tmux 不会转发带修饰键的回车；Heeler 会扣留未启用的扩展键，避免将键名当作文本输入：

| 按键 | 在 Tmux 中的行为 |
| --- | --- |
| **Control-J** | 无需修改 Tmux 设置，即可在 Claude Code、Codex、Grok Build、OpenCode、Pi 和 Oh My Pi 中换行。 |
| **Option-Return** | 可在 Claude Code、Codex、Grok Build、OpenCode 和 Oh My Pi 中换行；在 Pi 中会直接提交。 |
| **Shift-Return** | 在 Tmux 3.5+ 且 `~/.tmux.conf` 设置了 `set -g extended-keys on` 时，可在 Claude Code、OpenCode、Pi 和 Oh My Pi 中换行。在 Codex 和 Grok Build 中请改用 **Control-J** 或 **Option-Return**。 |

<details>
<summary>Tmux 上的已知限制</summary>

- **早于 3.5 的 Tmux：** **Shift-Return** 不会送达 Agent；请改用 **Control-J**（或在 Pi 之外使用 **Option-Return**）。
- **`window-size manual` 与读取客户端失败：** 在 `window-size manual` 下，Tmux 不跟随客户端尺寸，因此 Heeler 会保持窗口原有的手动尺寸；读取客户端列表失败时也会保持窗口尺寸不变。
- **暂无“连接缓慢…”提示：** 与 Herdr TUI、Herdr Core 和 Rex 不同，Tmux Host 暂不在已打开的 Agent 标题中显示 **连接缓慢…**。
- **Pi 与 Oh My Pi 扩展：** 上报 **空闲**、**工作中**、**已完成** 与 **错误**（不上报 **待处理**）；通过 `npx` 启动的 Pi 不加载扩展。
- **已重定向输出的窗格：** Heeler 不会改动已自行重定向输出的窗格，其中的 Codex、Grok Build、OpenCode、Oh My Pi 与 Antigravity CLI 会保持 **未知**。
- **包装脚本：** 以子进程启动 Agent 的脚本会留在 **终端** 中；请在脚本末尾使用 `exec`（如 `exec claude "$@"`）让 Agent 主导窗格。

</details>

## Claude Code hooks

通过 **新建 Agent** 启动的 Claude Code Agent 会自动上报 **工作中**、**待处理**、**已完成**、**错误** 及会话，无需修改 `~/.claude/settings.json`。

如需让你在 Tmux 终端中手动启动的 Claude Code 也获得同样的状态与 [Chat](#chat) 会话提示：

1. 在 **主机** 中打开该 Host，轻点它的 **Tmux** Server，找到 **Claude Code Hook**。
2. 在 **默认**（`~/.claude/settings.json`）或任意已添加的 [Claude Code 账号](usage.md#添加用于用量限额的账号)上轻点 **添加 Hook**。
3. 检查设置差异与脚本文件，然后轻点 **应用此更改**。

**成功的标志是**该行显示为 **开启**。

- 这些 hooks 不依赖 [Host Helper](host-helper.md)，且 Claude Code 在 Tmux 外运行（包括 Herdr TUI 或 Herdr Core）时不会执行任何操作。
- 未信任的目录在同意信任提示前会显示 **未知**。批准耗时工具后 Agent 可能保持 **待处理**（仍可使用 **停止**）；在桌面端按 Esc 中断可能保持 **工作中** 直到下一次事件。
- 随时可在 **Claude Code Hook > 移除 Hook > 应用此更改** 中移除。

## Chat

Tmux 支持全部 10 个程序的 Chat，且全程不会改变你的 Tmux 窗口尺寸：完整矩阵与各 Agent 配置见 [Chat](chat.md) 与 [Chat Agent 说明](chat-agents.md)。

- **Claude Code：** 通过 **新建 Agent** 或配置 [Claude Code hooks](#claude-code-hooks) 后自动跟随 `/clear` 与 `/resume`；否则使用 **选择对话**。
- **手动选择与后台读取：** 无法证实会话时，**选择对话** 会为该 Pane 记住选择直至 Agent 或 Tmux 服务端结束。连接后 Heeler 会在后台读取已识别的对话（OpenCode、Amp 和 Devin CLI 仅在打开时读取）。

## Host Helper

日常终端和 Chat 不需要它。每台 Host 安装一次共享的 [Host Helper](host-helper.md)（[安装 Helper](host-helper.md#安装-helper)、[检查与修复](host-helper.md#检查与修复)）即可增加[通知](notifications.md)、Live Activity、[Usage](usage.md)、Codex / Grok Build / OpenCode / Oh My Pi / Antigravity CLI 的 OSC 7501 状态、Pi / Oh My Pi 聊天扩展以及 Claude Code 桌面端 Esc 清理。移除 Host Helper 不会影响已添加的 [Claude Code hooks](#claude-code-hooks)。

最后核对于 2026-12-27，核对依据为搭载 Tmux 3.3、3.3a、3.4 与 3.7b 的 macOS、Debian 12 和 Ubuntu 24.04 Host 以及 Host Helper 0.5.28。
